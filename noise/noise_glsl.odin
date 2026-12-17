package noise

// The GPU alternative: the tree written out as a GLSL fragment shader (GLSL 330 / ES 300 integer arithmetic). One function per node and axis count, so what a node does with its sources is
// the code of the CPU evaluator with the numbers of the node baked in; change a variable and generate again.
//
//     source: [65536]u8
//     text, ok := noise.NoiseGlsl(&tree, root, 2, source[:])
//
// The shader reads `uniform vec2 u_offset` (the position of the pixel (0, 0)), `uniform vec2 u_step` (the distance between pixels), `uniform vec2 u_zw` (the other two axes), `uniform int u_seed` and writes the value packed in 24 bits of the
// red, green and blue channels (`NoiseUnpack` is the inverse): the value is clamped to [PACK_MIN, PACK_MAX], a picture of 8 bit channels would lose most of it.

import "core:fmt"
import "core:strings"

// Which shader: one that writes the value packed into 24 bits of the colour (to read it back from an 8 bit target), one that writes it as a float into the red channel of a 32 bit float target
// (no clamping, no packing), the same for GLSL ES 3.00 (WebGL 2, OpenGL ES 3: `#version 300 es`; the code needs nothing else of the ES dialect), or one that draws the picture (grey, scaled by `u_range`) for Karl2D, which cannot read a picture back
GlslFlavor :: enum {PACKED, IMAGE_KARL2D, FLOAT_TARGET, FLOAT_TARGET_ES}

PACK_MIN :: f32(-8)
PACK_MAX :: f32(8)
GLSL_MAX_NODES :: 64

// The value a pixel of the shader holds (the bytes of a read back picture)
NoiseUnpack :: proc(r, g, b: u8) -> f32 {
    packed: f32 = f32(u32(r) << 16 | u32(g) << 8 | u32(b)) / 16777215
    return PACK_MIN + packed * (PACK_MAX - PACK_MIN)
}

@(private="file")
GLSL_HEADER_ES :: `#version 300 es
precision highp float;
precision highp int;
uniform vec2 u_offset;
uniform vec2 u_step;
uniform vec2 u_zw;
uniform int u_seed;
out vec4 finalColor;
`

@(private="file")
GLSL_HEADER_PACKED :: `#version 330
precision highp float;
precision highp int;
uniform vec2 u_offset;
uniform vec2 u_step;
uniform vec2 u_zw;
uniform int u_seed;
out vec4 finalColor;
`

// The shader of a Karl2D draw: no version line (its compiler adds it), the picture's size and value range as uniforms, the position from the texture coordinates of the rectangle drawn
@(private="file")
GLSL_HEADER_IMAGE :: `uniform vec2 u_offset;
uniform vec2 u_step;
uniform vec2 u_zw;
uniform vec2 u_size;
uniform vec2 u_range;
uniform float u_seed;
in vec2 frag_texcoord;
in vec4 frag_color;
out vec4 final_color;
`

@(private="file")
GLSL_PRELUDE :: `const uint NZ_PRIMES[4] = uint[4](0xF797C5C7u, 0x6C060C89u, 0x465FD04Fu, 0xF7A62279u);
const uint NZ_MULT = 0xB7E0A5F5u;
// the sign of v flipped when bit 0 of h is set (the shaders of Karl2D have no bit casts of floats)
float nzSign(float v, uint h) { return (h & 1u) != 0u ? -v : v; }
float nzRoundEven(float x) {
    float r = floor(x);
    float d = x - r;
    if (d > 0.5 || (d == 0.5 && mod(r, 2.0) != 0.0)) { r += 1.0; }
    return r;
}
float nzGradient2(uint h, float fx, float fy) {
    float x = nzSign(fx, h), y = nzSign(fy, h >> 1);
    bool b = (h & 4u) != 0u;
    return 2.41421356 * (b ? y : x) + (b ? x : y);
}
float nzGradient3(uint h, float fx, float fy, float fz) {
    uint a = h & 13u;
    float u = a > 7u ? fy : fx;
    float v = a == 12u ? fx : fz;
    if (a < 2u) { v = fy; }
    return nzSign(u, h) + nzSign(v, h >> 1);
}
float nzGradient4(uint h, float fx, float fy, float fz, float fw) {
    uint p = h & 24u;
    float a = p > 0u ? fx : fy;
    float b = (h & 16u) != 0u ? fy : fz;
    float c = p > 16u ? fz : fw;
    return nzSign(a, h) + nzSign(b, h >> 1) + nzSign(c, h >> 2);
}
// Value noise (perlin false) and Perlin noise (true) on the grid of dims axes, in the native range of each
float nzCoherent(vec4 q, int dims, uint seed, bool perlin) {
    vec4 fl = floor(q);
    vec4 f0 = q - fl;
    vec4 s = perlin ? f0 * f0 * f0 * (f0 * (f0 * 6.0 - 15.0) + 10.0) : f0 * f0 * (3.0 - 2.0 * f0);
    ivec4 cell = ivec4(fl);
    float v[16];
    int n = 1 << dims;
    for (int k = 0; k < n; k++) {
        uint h = seed;
        vec4 f = f0;
        for (int i = 0; i < dims; i++) {
            bool far = ((k >> i) & 1) != 0;
            h ^= uint(cell[i] + (far ? 1 : 0)) * NZ_PRIMES[i];
            if (far) { f[i] -= 1.0; }
        }
        if (perlin) {
            h *= NZ_MULT;
            h = (h >> 15) ^ h;
            v[k] = dims == 2 ? nzGradient2(h, f.x, f.y) : (dims == 3 ? nzGradient3(h, f.x, f.y, f.z) : nzGradient4(h, f.x, f.y, f.z, f.w));
        } else {
            h *= h * NZ_MULT;
            v[k] = float(int(h));
        }
    }
    for (int axis = 0; axis < dims; axis++) {
        n >>= 1;
        for (int j = 0; j < n; j++) { v[j] = mix(v[2 * j], v[2 * j + 1], s[axis]); }
    }
    return v[0];
}
float nzScaleOutput(float v, float nmin, float nmax, float omin, float omax) {
    return (1.0 / (nmax - nmin)) * (omax - omin) * (v - nmin) + omin;
}
float nzValueBits(uint h) { return float(int(h)); }
float nzMod(float a, float b) { return a - trunc(a / b) * b; }
float nzTerrace(float source, float steps, float smoothness) {
    source *= steps;
    float rounded = nzRoundEven(source);
    if (smoothness != 0.0) {
        float diff = rounded - source;
        bool negative = diff < 0.0;
        diff = 0.5 - abs(diff);
        diff *= 1.0 + 1.0 / smoothness;
        diff = min(diff, 0.5);
        diff = negative ? 0.5 - diff : diff - 0.5;
        rounded += diff;
    }
    return rounded / steps;
}
`

Generator :: struct {
    out:     strings.Builder,
    noise:   ^Noise,
    done:    [GLSL_MAX_NODES][5]bool,    // per node and axis count, the function was written
    failed:  bool,
    flavor:  GlslFlavor,
}

lit :: proc(value: f32) -> string {
    text: string = fmt.tprintf("%.9g", value)
    if !strings.contains_any(text, ".en") { text = fmt.tprintf("%s.0", text) }
    return text
}

name :: proc(node: i32, dims: int) -> string {
    return fmt.tprintf("n%d_%d", node, dims)
}

// The code of a hybrid source at the positions `p`: a call or a constant
hybridCode :: proc(g: ^Generator, node: ^Node, index: int, dims: int, p: string = "p", seed: string = "seed") -> string {
    source: Hybrid = node.hybrids[index]
    if source.node == NONE { return lit(source.value) }
    emit(g, source.node, dims)
    return fmt.tprintf("%s(%s, %s)", name(source.node, dims), p, seed)
}

lookupCode :: proc(g: ^Generator, node: ^Node, index: int, dims: int, p: string = "p", seed: string = "seed") -> string {
    source: i32 = node.lookups[index]
    if source == NONE { return "0.0" }
    emit(g, source, dims)
    return fmt.tprintf("%s(%s, %s)", name(source, dims), p, seed)
}

// Writes the function of a node (after those of its sources)
emit :: proc(g: ^Generator, id: i32, dims: int) {
    if g.done[id][dims] { return }
    g.done[id][dims] = true
    node: ^Node = &g.noise.nodes[id]
    // the body is made first: it asks for the functions of the sources, which must come before this one
    body: string = glslBody(g, node, dims)
    fmt.sbprintf(&g.out, "float %s(vec4 p, uint seed) {{\n%s}}\n", name(id, dims), body)
}

@(private="file")
glslBody :: proc(g: ^Generator, node: ^Node, dims: int) -> string {
    b: strings.Builder
    strings.builder_init(&b, context.temp_allocator)
    v: ^[MAX_VARS]Var = &node.vars
    d: ^[12]f32 = &node.derived
    switch node.kind {
    case .Constant: fmt.sbprintf(&b, "    return %s;\n", lit(v[0].f))
    case .White:
        // Karl2D shaders have no bit casts of floats: White and ConvertRGBA8 are made of those
        if g.flavor == .IMAGE_KARL2D { g.failed = true }
        fmt.sbprintf(&b, "    uint s = seed + uint(%d);\n    uint h = s;\n", v[0].i)
        for i in 0 ..< dims { fmt.sbprintf(&b, "    h ^= (floatBitsToUint(p[%d]) ^ (floatBitsToUint(p[%d]) >> 16)) * NZ_PRIMES[%d];\n", i, i, i) }
        fmt.sbprintf(&b, "    h *= h * NZ_MULT;\n    return nzScaleOutput(float(int(h)), -2147483648.0, 2147483648.0, %s, %s);\n", lit(v[1].f), lit(v[2].f))
    case .Checkerboard:
        fmt.sbprintf(&b, "    int c = int(nzRoundEven(p[0] * %s))", lit(d[0]))
        for i in 1 ..< dims { fmt.sbprintf(&b, " ^ int(nzRoundEven(p[%d] * %s))", i, lit(d[0])) }
        fmt.sbprintf(&b, ";\n    return nzScaleOutput(float(c & 1) * 2.0, 0.0, 2.0, %s, %s);\n", lit(v[1].f), lit(v[2].f))
    case .SineWave:
        fmt.sbprintf(&b, "    float s = sin(p[0] * %s)", lit(d[0]))
        for i in 1 ..< dims { fmt.sbprintf(&b, " * sin(p[%d] * %s)", i, lit(d[0])) }
        fmt.sbprintf(&b, ";\n    return nzScaleOutput(s, -1.0, 1.0, %s, %s);\n", lit(v[1].f), lit(v[2].f))
    case .Gradient:
        fmt.sbprintf(&b, "    return 0.0")
        for i in 0 ..< dims { fmt.sbprintf(&b, " + (p[%d] + %s) * %s", i, hybridCode(g, node, i, dims), lit(v[i].f)) }
        fmt.sbprintf(&b, ";\n")
    case .DistanceToPoint: glslDistance(g, node, dims, &b)
    case .Value:
        fmt.sbprintf(&b, "    return nzScaleOutput(nzCoherent(p * %s, %d, seed + uint(%d), false), -2147483648.0, 2147483648.0, %s, %s);\n", lit(d[0]), dims, v[1].i, lit(v[2].f), lit(v[3].f))
    case .Perlin:
        bounds: f32 = 1.726796627044677734375 if dims == 2 else (1.0363423824310302734375 if dims == 3 else 1.33858621120452880859375)
        fmt.sbprintf(&b, "    return nzScaleOutput(nzCoherent(p * %s, %d, seed + uint(%d), true), %s, %s, %s, %s);\n", lit(d[0]), dims, v[1].i, lit(-bounds), lit(bounds), lit(v[2].f), lit(v[3].f))
    case .FractalFBm, .FractalRidged: glslFractal(g, node, dims, &b)
    case .PingPong:
        fmt.sbprintf(&b, "    float t = %s * %s;\n    t -= floor(t * 0.5) * 2.0;\n    return t < 1.0 ? t : 2.0 - t;\n", lookupCode(g, node, 0, dims), hybridCode(g, node, 0, dims))
    case .Add: fmt.sbprintf(&b, "    return %s + %s;\n", lookupCode(g, node, 0, dims), hybridCode(g, node, 0, dims))
    case .Subtract: fmt.sbprintf(&b, "    return %s - %s;\n", hybridCode(g, node, 0, dims), hybridCode(g, node, 1, dims))
    case .Multiply: fmt.sbprintf(&b, "    return %s * %s;\n", lookupCode(g, node, 0, dims), hybridCode(g, node, 0, dims))
    case .Divide: fmt.sbprintf(&b, "    return %s / %s;\n", hybridCode(g, node, 0, dims), hybridCode(g, node, 1, dims))
    case .Abs: fmt.sbprintf(&b, "    return abs(%s);\n", lookupCode(g, node, 0, dims))
    case .Min: fmt.sbprintf(&b, "    return min(%s, %s);\n", lookupCode(g, node, 0, dims), hybridCode(g, node, 0, dims))
    case .Max: fmt.sbprintf(&b, "    return max(%s, %s);\n", lookupCode(g, node, 0, dims), hybridCode(g, node, 0, dims))
    case .MinSmooth, .MaxSmooth:
        sign: string = "" if node.kind == .MinSmooth else "-"
        fmt.sbprintf(&b, "    float a = %s%s, c = %s%s;\n", sign, lookupCode(g, node, 0, dims), sign, hybridCode(g, node, 0, dims))
        fmt.sbprintf(&b, "    float k = max(1.17549435e-38, abs(%s));\n    float h = max(k - abs(a - c), 0.0) * (1.0 / k);\n", hybridCode(g, node, 1, dims))
        fmt.sbprintf(&b, "    return %s(min(a, c) - h * h * h * k * (1.0 / 6.0));\n", "-" if node.kind == .MaxSmooth else "")
    case .SignedSquareRoot: fmt.sbprintf(&b, "    float s = %s;\n    return sign(s) * sqrt(abs(s));\n", lookupCode(g, node, 0, dims))
    case .PowFloat:
        fmt.sbprintf(&b, "    float a = abs(%s), e = %s;\n    return a > 0.0 ? pow(a, e) : 0.0;\n", hybridCode(g, node, 0, dims), hybridCode(g, node, 1, dims))
    case .PowInt:
        fmt.sbprintf(&b, "    float s = %s;\n    float r = s * s;\n    for (int i = 2; i < %d; i++) {{ r *= s; }}\n    return r;\n", lookupCode(g, node, 0, dims), v[0].i)
    case .DomainScale: fmt.sbprintf(&b, "    return %s;\n", lookupCode(g, node, 0, dims, fmt.tprintf("p * %s", lit(v[0].f))))
    case .DomainOffset:
        fmt.sbprintf(&b, "    vec4 q = p;\n")
        for i in 0 ..< dims { fmt.sbprintf(&b, "    q[%d] += %s;\n", i, hybridCode(g, node, i, dims)) }
        fmt.sbprintf(&b, "    return %s;\n", lookupCode(g, node, 0, dims, "q"))
    case .DomainAxisScale:
        fmt.sbprintf(&b, "    vec4 q = p;\n")
        for i in 0 ..< dims { fmt.sbprintf(&b, "    q[%d] *= %s;\n", i, lit(v[i].f)) }
        fmt.sbprintf(&b, "    return %s;\n", lookupCode(g, node, 0, dims, "q"))
    case .DomainRotate: glslRotate(g, node, dims, &b)
    case .DomainRotatePlane: glslRotatePlane(g, node, dims, &b)
    case .SeedOffset: fmt.sbprintf(&b, "    return %s;\n", lookupCode(g, node, 0, dims, "p", fmt.tprintf("seed + uint(%d)", v[0].i)))
    case .GeneratorCache: fmt.sbprintf(&b, "    return %s;\n", lookupCode(g, node, 0, dims))
    case .ConvertRGBA8:
        if g.flavor == .IMAGE_KARL2D { g.failed = true }
        fmt.sbprintf(&b, "    float s = clamp(%s, %s, %s) - %s;\n    uint c = uint(nzRoundEven(s * (255.0 / (%s - %s))));\n", lookupCode(g, node, 0, dims), lit(v[0].f), lit(v[1].f), lit(v[0].f), lit(v[1].f), lit(v[0].f))
        fmt.sbprintf(&b, "    return uintBitsToFloat(0xFF000000u | c | (c << 8) | (c << 16));\n")
    case .Fade:
        fmt.sbprintf(&b, "    float lo = %s, hi = %s, range = hi - lo;\n    float t = clamp((%s - lo) / range, 0.0, 1.0);\n", hybridCode(g, node, 1, dims), hybridCode(g, node, 2, dims), hybridCode(g, node, 0, dims))
        switch Interpolation(v[0].i) {
        case .LINEAR:
        case .HERMITE: fmt.sbprintf(&b, "    t = t * t * (3.0 - 2.0 * t);\n")
        case .QUINTIC: fmt.sbprintf(&b, "    t = t * t * t * (t * (t * 6.0 - 15.0) + 10.0);\n")
        }
        fmt.sbprintf(&b, "    if (range == 0.0) {{ t = 0.5; }}\n    return mix(%s, %s, t);\n", lookupCode(g, node, 0, dims), lookupCode(g, node, 1, dims))
    case .Remap:
        fmt.sbprintf(&b, "    float s = %s, a = %s, c = %s, x = %s, y = %s;\n", lookupCode(g, node, 0, dims), hybridCode(g, node, 0, dims), hybridCode(g, node, 1, dims), hybridCode(g, node, 2, dims), hybridCode(g, node, 3, dims))
        fmt.sbprintf(&b, "    float r = x + ((s - a) / (c - a) * (y - x));\n")
        if v[0].i == 1 { fmt.sbprintf(&b, "    r = min(max(r, x), y);\n") }
        fmt.sbprintf(&b, "    return r;\n")
    case .Terrace:
        fmt.sbprintf(&b, "    return nzTerrace(%s, %s, %s);\n", lookupCode(g, node, 0, dims), lit(v[0].f), hybridCode(g, node, 0, dims))
    case .AddDimension:
        if dims == 4 {
            fmt.sbprintf(&b, "    return %s;\n", lookupCode(g, node, 0, 4))
        } else {
            fmt.sbprintf(&b, "    vec4 q = p;\n    q[%d] = %s;\n    return %s;\n", dims, hybridCode(g, node, 0, dims), lookupCode(g, node, 0, dims + 1, "q"))
        }
    case .RemoveDimension:
        removed: int = int(v[0].i)
        if dims == 2 || removed >= dims {
            fmt.sbprintf(&b, "    return %s;\n", lookupCode(g, node, 0, dims))
        } else {
            fmt.sbprintf(&b, "    vec4 q = vec4(0.0);\n")
            n: int
            for i in 0 ..< dims {
                if i == removed { continue }
                fmt.sbprintf(&b, "    q[%d] = p[%d];\n", n, i)
                n += 1
            }
            fmt.sbprintf(&b, "    return %s;\n", lookupCode(g, node, 0, dims - 1, "q"))
        }
    case .Modulus: fmt.sbprintf(&b, "    return nzMod(%s, %s);\n", hybridCode(g, node, 0, dims), hybridCode(g, node, 1, dims))
    case .Simplex, .SuperSimplex: glslSimplex(g, node, dims, &b)
    case .CellularValue, .CellularDistance, .CellularLookup: glslCellular(g, node, dims, &b)
    case .DomainWarpSimplex, .DomainWarpSuperSimplex, .DomainWarpGradient, .DomainWarpFractalProgressive, .DomainWarpFractalIndependent: glslWarp(g, node, dims, &b)
    }
    return strings.to_string(b)
}

@(private="file")
glslDistance :: proc(g: ^Generator, node: ^Node, dims: int, b: ^strings.Builder) {
    function: DistanceFunction = DistanceFunction(node.vars[0].i)
    fmt.sbprintf(b, "    float o[4];\n")
    for i in 0 ..< dims { fmt.sbprintf(b, "    o[%d] = p[%d] - %s;\n", i, i, hybridCode(g, node, i, dims)) }
    sum :: proc(b: ^strings.Builder, dims: int, term: string) {
        fmt.sbprintf(b, "    float r = 0.0;\n    for (int i = 0; i < %d; i++) {{ %s }}\n", dims, term)
    }
    switch function {
    case .EUCLIDEAN: sum(b, dims, "r += o[i] * o[i];"); fmt.sbprintf(b, "    return sqrt(r);\n")
    case .EUCLIDEAN_SQUARED: sum(b, dims, "r += o[i] * o[i];"); fmt.sbprintf(b, "    return r;\n")
    case .MANHATTAN: sum(b, dims, "r += abs(o[i]);"); fmt.sbprintf(b, "    return r;\n")
    case .HYBRID: sum(b, dims, "r += abs(o[i]) + o[i] * o[i];"); fmt.sbprintf(b, "    return r;\n")
    case .MAX_AXIS: sum(b, dims, "r = max(r, abs(o[i]));"); fmt.sbprintf(b, "    return r;\n")
    case .MINKOWSKI:
        fmt.sbprintf(b, "    float e = %s;\n", hybridCode(g, node, 4, dims))
        sum(b, dims, "r += pow(abs(o[i]), e);")
        fmt.sbprintf(b, "    return pow(r, 1.0 / e);\n")
    }
}

@(private="file")
glslFractal :: proc(g: ^Generator, node: ^Node, dims: int, b: ^strings.Builder) {
    ridged: bool = node.kind == .FractalRidged
    fmt.sbprintf(b, "    uint s = seed;\n    vec4 q = p;\n    float gain = %s, weighted = %s;\n    float amp = 1.0;\n", hybridCode(g, node, 0, dims), hybridCode(g, node, 1, dims))
    fmt.sbprintf(b, "    float value = %s;\n", fmt.tprintf("abs(%s)", lookupCode(g, node, 0, dims, "q", "s")) if ridged else lookupCode(g, node, 0, dims, "q", "s"))
    fmt.sbprintf(b, "    float sum = %s * amp;\n", "(value * -2.0 + 1.0)" if ridged else "value")
    fmt.sbprintf(b, "    for (int i = 1; i < %d; i++) {{\n        s += 1u;\n", node.vars[0].i)
    fmt.sbprintf(b, "        amp *= mix(1.0, %s, weighted);\n        amp *= gain;\n        q *= %s;\n", "1.0 - value" if ridged else "(value + 1.0) * 0.5", lit(node.vars[1].f))
    fmt.sbprintf(b, "        value = %s;\n        sum += %s * amp;\n    }}\n    return sum;\n", fmt.tprintf("abs(%s)", lookupCode(g, node, 0, dims, "q", "s")) if ridged else lookupCode(g, node, 0, dims, "q", "s"), "(value * -2.0 + 1.0)" if ridged else "value")
}

@(private="file")
glslRotate :: proc(g: ^Generator, node: ^Node, dims: int, b: ^strings.Builder) {
    d: ^[12]f32 = &node.derived
    switch {
    case dims == 4: fmt.sbprintf(b, "    return %s;\n", lookupCode(g, node, 0, 4))
    case dims == 2 && d[11] == 0:
        fmt.sbprintf(b, "    vec4 q = vec4(p.x * %s - p.y * %s, p.x * %s + p.y * %s, 0.0, 0.0);\n    return %s;\n", lit(d[9]), lit(d[10]), lit(d[10]), lit(d[9]), lookupCode(g, node, 0, 2, "q"))
    case:
        // the axes the input does not have are 0 (the shader's z and w are those of the 3D and 4D picture)
        if dims == 2 { fmt.sbprintf(b, "    p.z = 0.0;\n") }
        fmt.sbprintf(b, "    vec4 q = vec4(0.0);\n")
        for row in 0 ..< 3 {
            fmt.sbprintf(b, "    q[%d] = p.x * %s + p.y * %s + p.z * %s;\n", row, lit(d[row * 3]), lit(d[row * 3 + 1]), lit(d[row * 3 + 2]))
        }
        fmt.sbprintf(b, "    return %s;\n", lookupCode(g, node, 0, 3, "q"))
    }
}

@(private="file")
glslRotatePlane :: proc(g: ^Generator, node: ^Node, dims: int, b: ^strings.Builder) {
    kind: PlaneRotationType = .IMPROVE_XY if dims == 2 else PlaneRotationType(node.vars[0].i)
    out_dims: int = 3 if dims < 4 else 4
    if dims == 2 { fmt.sbprintf(b, "    p.z = 0.0;\n") }
    if kind == .IMPROVE_XY {
        fmt.sbprintf(b, "    float xy = p.x + p.y;\n    float s2 = xy * -0.211324865405187;\n    float nz = p.z * 0.577350269189626;\n")
        fmt.sbprintf(b, "    vec4 q = vec4(p.x + s2 - nz, p.y + s2 - nz, nz + xy * 0.577350269189626, p.w);\n")
    } else {
        fmt.sbprintf(b, "    float xz = p.x + p.z;\n    float s2 = xz * -0.211324865405187;\n    float ny = p.y * 0.577350269189626;\n")
        fmt.sbprintf(b, "    vec4 q = vec4(p.x + s2 - ny, ny + xz * 0.577350269189626, p.z + s2 - ny, p.w);\n")
    }
    fmt.sbprintf(b, "    return %s;\n", lookupCode(g, node, 0, out_dims, "q"))
}

// The shader of the tree `root` for `dims` axes (the pixel is at (x, y), z and w come from the uniform u_zw) written into `buffer`. ok is false when a node has no GLSL yet
// (the kinds in the list of `NoiseGlslSupported`) or the buffer is too small.
NoiseGlsl :: proc(noise: ^Noise, root: i32, dims: int, buffer: []u8, flavor: GlslFlavor = .PACKED) -> (text: string, ok: bool) {
    assert(dims >= 2 && dims <= 4 && noise.count <= GLSL_MAX_NODES)
    g: Generator = {noise = noise, flavor = flavor}
    strings.builder_init_none(&g.out, context.temp_allocator)
    header: string = GLSL_HEADER_PACKED
    #partial switch flavor {
    case .IMAGE_KARL2D: header = GLSL_HEADER_IMAGE
    case .FLOAT_TARGET_ES: header = GLSL_HEADER_ES
    }
    fmt.sbprintf(&g.out, "%s%s%s%s%s", header, GLSL_PRELUDE, GLSL_SIMPLEX, GLSL_CELLULAR, GLSL_WARP)
    emit(&g, root, dims)
    if flavor == .IMAGE_KARL2D {
        fmt.sbprintf(&g.out, "void main() {{\n    vec2 pixel = frag_texcoord * u_size;\n    vec4 p = vec4(u_offset + pixel * u_step, u_zw);\n")
        fmt.sbprintf(&g.out, "    float v = %s(p, uint(int(u_seed)));\n    float shade = clamp((v - u_range.x) / max(u_range.y - u_range.x, 0.000001), 0.0, 1.0);\n    final_color = vec4(shade, shade, shade, 1.0) * frag_color;\n}}\n", name(root, dims))
    } else if flavor == .FLOAT_TARGET || flavor == .FLOAT_TARGET_ES {
        fmt.sbprintf(&g.out, "void main() {{\n    vec2 pixel = vec2(gl_FragCoord.x - 0.5, gl_FragCoord.y - 0.5);\n    vec4 p = vec4(u_offset + pixel * u_step, u_zw);\n")
        fmt.sbprintf(&g.out, "    finalColor = vec4(%s(p, uint(u_seed)), 0.0, 0.0, 1.0);\n}}\n", name(root, dims))
    } else {
        fmt.sbprintf(&g.out, "void main() {{\n    vec2 pixel = vec2(gl_FragCoord.x - 0.5, gl_FragCoord.y - 0.5);\n    vec4 p = vec4(u_offset + pixel * u_step, u_zw);\n")
        fmt.sbprintf(&g.out, "    float v = clamp(%s(p, uint(u_seed)), %s, %s);\n", name(root, dims), lit(PACK_MIN), lit(PACK_MAX))
        fmt.sbprintf(&g.out, "    uint bits = min(uint((v - %s) / (%s - %s) * 16777215.0 + 0.5), 16777215u);\n", lit(PACK_MIN), lit(PACK_MAX), lit(PACK_MIN))
        fmt.sbprintf(&g.out, "    finalColor = vec4(float((bits >> 16) & 255u), float((bits >> 8) & 255u), float(bits & 255u), 255.0) / 255.0;\n}}\n")
    }
    result: string = strings.to_string(g.out)
    if g.failed || len(result) > len(buffer) { return "", false }
    copy(buffer, result)
    return string(buffer[:len(result)]), true
}
