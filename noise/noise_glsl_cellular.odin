package noise

import "core:fmt"
import "core:strings"

// GLSL for cellular: the 3^N cells around the position hold one jittered point each (`noise_cellular.odin`). `GLSL_CELLULAR` is added to the shader before the node functions;
// `glslCellular` writes the body of the node function, with the numbers of the node baked in. The search is one helper for the three kinds (mode 0 value, 1 distance, 2 lookup).

GLSL_CELLULAR :: `
float nzCellMeasure(int fn, float mp, float o[4], int dims) {
    float r = 0.0;
    if (fn == 0 || fn == 1) {
        r = o[0] * o[0];
        for (int i = 1; i < dims; i++) { r = o[i] * o[i] + r; }
        return fn == 0 ? sqrt(r) : r;
    }
    if (fn == 2) {
        r = abs(o[0]);
        for (int i = 1; i < dims; i++) { r += abs(o[i]); }
        return r;
    }
    if (fn == 3) {
        r = o[0] * o[0] + abs(o[0]);
        for (int i = 1; i < dims; i++) { r += o[i] * o[i] + abs(o[i]); }
        return r;
    }
    if (fn == 4) {
        r = abs(o[0]);
        for (int i = 1; i < dims; i++) { r = max(abs(o[i]), r); }
        return r;
    }
    for (int i = 0; i < dims; i++) {
        float a = abs(o[i]);
        r += a > 0.0 ? pow(a, mp) : 0.0;
    }
    return r > 0.0 ? pow(r, 1.0 / mp) : 0.0;
}
void nzCellSearch(vec4 q, int dims, uint seeded, float jitter, bool sized, float sizeStep, int fn, float mp, int mode, int valueIndex,
        out float dist[4], out uint vh[4], out vec4 cell) {
    // (a ternary on arrays is not allowed in WebGL)
    uint shifts[4] = uint[4](0u, 8u, 16u, 24u);
    if (dims == 2) { shifts = uint[4](0u, 21u, 0u, 0u); } else if (dims == 3) { shifts = uint[4](0u, 11u, 22u, 0u); }
    int maskBits = dims == 2 ? 0x7ff : (dims == 3 ? 0x3ff : 0xff);
    uint mask = uint(maskBits);
    float half_ = float(maskBits) / 2.0;
    ivec4 bc = ivec4(0);
    vec4 bf = vec4(0.0);
    for (int a = 0; a < dims; a++) {
        bc[a] = int(nzRoundEven(q[a])) - 1;
        bf[a] = float(bc[a]);
        if (mode == 0) { bf[a] -= q[a]; }
    }
    for (int i = 0; i < 4; i++) { dist[i] = 3.0e38; vh[i] = 0u; }
    float nearest = 3.0e38;
    cell = vec4(0.0);
    int cells = dims == 2 ? 9 : (dims == 3 ? 27 : 81);
    for (int k = 0; k < cells; k++) {
        vec4 f = vec4(0.0);
        uint hash = seeded;
        for (int a = 0; a < dims; a++) {
            int stride = 1;
            for (int j = a + 1; j < dims; j++) { stride *= 3; }
            int digit = (k / stride) % 3;
            f[a] = bf[a];
            for (int j = 0; j < digit; j++) { f[a] += 1.0; }
            hash ^= uint(bc[a]) * NZ_PRIMES[a] + uint(digit) * NZ_PRIMES[a];
        }
        hash *= NZ_MULT;
        float d[4];
        for (int a = 0; a < dims; a++) { d[a] = float(int((hash >> shifts[a]) & mask)) - half_; }
        float sum = d[dims - 1] * d[dims - 1];
        for (int a = dims - 2; a >= 0; a--) { sum = d[a] * d[a] + sum; }
        float invMag = jitter * (1.0 / sqrt(sum));
        float o[4];
        vec4 local = vec4(0.0);
        for (int a = 0; a < dims; a++) {
            if (mode == 0) { o[a] = d[a] * invMag + f[a]; }
            else if (mode == 1) { o[a] = d[a] * invMag + (f[a] - q[a]); }
            else { local[a] = d[a] * invMag + f[a]; o[a] = local[a] - q[a]; }
        }
        float nd = nzCellMeasure(fn, mp, o, dims);
        if (sized) {
            uint bits = dims == 2 ? ((hash >> 11) & 0x3ffu) : (dims == 3 ? (hash & 0xffffu) : (hash & 0xfffffu));
            nd *= -sizeStep * float(int(bits)) + 1.0;
        }
        if (mode == 0) {
            uint nh = hash;
            for (int i = 0; i < 4; i++) {
                bool closer = nd < dist[i];
                float ld = dist[i];
                uint lh = vh[i];
                if (closer) { dist[i] = nd; vh[i] = nh; }
                if (i >= valueIndex) { break; }
                if (closer) { nd = ld; nh = lh; }
            }
        } else if (mode == 1) {
            for (int i = 3; i > 0; i--) { dist[i] = max(min(dist[i], nd), dist[i - 1]); }
            dist[0] = min(dist[0], nd);
        } else {
            if (nd < nearest) { cell = local; }
            nearest = min(nd, nearest);
        }
    }
}
`

glslCellular :: proc(g: ^Generator, node: ^Node, dims: int, b: ^strings.Builder) {
    v: ^[MAX_VARS]Var = &node.vars
    mode: int = 0 if node.kind == .CellularValue else (1 if node.kind == .CellularDistance else 2)
    function: DistanceFunction = DistanceFunction(v[2 if mode == 2 else 4].i)
    measure: DistanceFunction = .EUCLIDEAN_SQUARED if function == .EUCLIDEAN else function
    jitter_scale: f32 = 0.437016 if dims == 2 else (0.396144 if dims == 3 else 0.366025)
    size_step: f32 = f32(-1) / f32(0x3ff) if dims == 2 else (f32(-1) / f32(0xffff) if dims == 3 else f32(-1) / f32(0xfffff))
    size_active: bool = node.hybrids[2].node != NONE || node.hybrids[2].value != 0

    // the Minkowski exponent is asked at the input position, only for that function
    mp: string = "0.0"
    if function == .MINKOWSKI { mp = hybridCode(g, node, 0, dims) }
    fmt.sbprintf(b, "    float mp = %s;\n", mp)
    fmt.sbprintf(b, "    float jitter = %s * %s;\n", lit(jitter_scale), hybridCode(g, node, 1, dims))
    if size_active {
        fmt.sbprintf(b, "    float sizeStep = %s * %s;\n", hybridCode(g, node, 2, dims), lit(size_step))
    } else {
        fmt.sbprintf(b, "    float sizeStep = 0.0;\n")
    }
    index0: int = clamp(int(v[5].i), 0, CELLS_MAX - 1)
    fmt.sbprintf(b, "    vec4 q = p * %s;\n    float dist[4];\n    uint vh[4];\n    vec4 cell;\n", lit(node.derived[0]))
    fmt.sbprintf(b, "    nzCellSearch(q, %d, seed + uint(%d), jitter, %v, sizeStep, %d, mp, %d, %d, dist, vh, cell);\n",
        dims, v[1].i, size_active, int(measure), mode, index0 if mode == 0 else 0)

    switch mode {
    case 0:
        fmt.sbprintf(b, "    return nzScaleOutput(float(int(vh[%d])), -2147483648.0, 2147483648.0, %s, %s);\n", index0, lit(v[2].f), lit(v[3].f))
    case 1:
        index1: int = clamp(int(v[6].i), 0, CELLS_MAX - 1)
        reach: f32 = 1 + jitter_scale
        max_distance: f32 = reach * reach
        if function == .EUCLIDEAN {
            fmt.sbprintf(b, "    dist[%d] = sqrt(dist[%d]);\n", index0, index0)
            if index1 != index0 { fmt.sbprintf(b, "    dist[%d] = sqrt(dist[%d]);\n", index1, index1) }
        }
        fmt.sbprintf(b, "    float d0 = dist[%d], d1 = dist[%d];\n", index0, index1)
        lo, hi: f32 = v[2].f, v[3].f
        switch CellularReturnType(v[7].i) {
        case .INDEX0: fmt.sbprintf(b, "    return nzScaleOutput(d0, 0.0, %s, %s, %s);\n", lit(max_distance), lit(lo), lit(hi))
        case .INDEX0_ADD1: fmt.sbprintf(b, "    return nzScaleOutput(d0 + d1, 0.0, %s, %s, %s);\n", lit(max_distance * 2), lit(lo), lit(hi))
        case .INDEX0_SUB1: fmt.sbprintf(b, "    return nzScaleOutput(abs(d0 - d1), 0.0, %s, %s, %s);\n", lit(max_distance), lit(lo), lit(hi))
        case .INDEX0_MUL1: fmt.sbprintf(b, "    return nzScaleOutput(d0 * d1, 0.0, %s, %s, %s);\n", lit(max_distance * max_distance), lit(lo), lit(hi))
        case .INDEX0_DIV1: fmt.sbprintf(b, "    return nzScaleOutput(d0 * (1.0 / d1), 0.0, %s, %s, %s);\n", lit(max_distance), lit(lo), lit(hi))
        }
    case 2:
        fmt.sbprintf(b, "    vec4 at = vec4(0.0);\n")
        for i in 0 ..< dims { fmt.sbprintf(b, "    at[%d] = cell[%d] * %s;\n", i, i, lit(v[0].f)) }
        fmt.sbprintf(b, "    return %s;\n", lookupCode(g, node, 0, dims, "at", "seed + 1u"))
    }
}
