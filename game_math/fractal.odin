package game_math
// Escape time fractals: the Mandelbrot set and its Julia sets, the Multibrot powers, the Burning Ship, the Tricorn and the Celtic.
// The controls follow the FractalX explorer (position, scale, angle, iterations, escape radius, julia seed, power, leafs, symmetry,
// smoothing, colour) and add a few of their own (the family, a start point for the orbit, a cosine palette, the distance estimate).
// Everything is computed in f64 on the CPU: no hidden allocations, the caller gives the pixel buffer. A view stays sharp down to a
// scale of about 1e-13, where the pixels of f64 run out (a float shader runs out near 1e-5).

import "core:math"

FractalKind :: enum u8 {
    MANDELBROT,      // z -> z^p + c, the orbit starts at `start`
    BURNING_SHIP,    // the same with |re| and |im| of z taken first
    TRICORN,         // the conjugate of z is taken first (Mandelbar)
    CELTIC,          // |re| of z^p is taken (the real part only), the imaginary part stays
    NEWTON,          // Newton's method on z^p - 1 from the pixel; `relax` and `julia` give the Nova variants. Coloured by the root the orbit settles on
}

FractalSmoothing :: enum u8 {
    NONE,
    LINEAR,              // FractalX: the colour darkens toward the edge of the escape circle by (|z| - r) / (r^2 - r)
    DOUBLE_EXPONENTIAL,  // FractalX: log2(log|z| / log r), the same darkening with a flatter curve
    CONTINUOUS,          // the normalised iteration count: no bands in the colour at all
}

FractalSymmetry :: enum u8 {
    NONE,
    X4,                  // mirrored on both axes of the view
    X8,                  // x4 and mirrored on the diagonal of the view
}

// Everything that decides a picture. FractalDefaults() is the plain Mandelbrot set.
Fractal :: struct {
    kind: FractalKind,
    julia: bool,                     // c is `seed` for every pixel and the pixel is where the orbit starts
    seed: [2]f64,                    // FractalX: JuliaSeedX, JuliaSeedY
    start: [2]f64,                   // where a Mandelbrot orbit starts (0, 0 is the set; elsewhere a sibling of it)
    power: int,                      // 2 to 16, the exponent of z
    relax: f64,                      // Newton only: the step is multiplied by it (1 is Newton's method, other values bend the basins; Nova uses 1.5 to 2)
    centre: [2]f64,                  // the middle of the view in the complex plane
    scale: f64,                      // the width of the view in the complex plane (4 shows the whole set)
    angle: f64,                      // the view turned around the centre, radians
    iterations: int,
    escape_radius: f64,
    leafs: bool,                     // FractalX: stop when dot(z, z of the step before turned by leaf_angle) passes the radius squared
    leaf_angle: f64,
    symmetry: FractalSymmetry,
    symmetry_mix: f32,               // 0 the view as it is, 1 fully folded
    smoothing: FractalSmoothing,
    palette: FractalPalette,
    colour_repeat: f32,              // how many times the palette runs over the escape times (FractalX: ColorRepeat)
    colour_speed: f32,               // palette turns per second (ColorSpeed)
    colour_shift: f32,               // added to the palette position (the row of FractalX's texture)
    shade_strength: f32,             // FractalX's 1 + sin(angle of z * 2) * 0.2, the strength of the 0.2
    shade_phase: f32,                // turns the shade, radians (animate it for FractalX's shade speed)
    interior: [3]u8,                 // the colour of points that never escape
    outline: f32,                    // 0 off, else the width in pixels of a dark line along the set, from the distance estimate
}

// A cosine palette (Inigo Quilez): colour(t) = a + b * cos(2 pi (c * t + d)) for each of red, green and blue
FractalPalette :: struct {
    a, b, c, d: [3]f32,
}

FRACTAL_PALETTE_FIRE: FractalPalette = {a = {0.5, 0.35, 0.2}, b = {0.5, 0.4, 0.3}, c = {1.0, 1.0, 1.0}, d = {0.0, 0.1, 0.2}}
FRACTAL_PALETTE_OCEAN: FractalPalette = {a = {0.2, 0.5, 0.6}, b = {0.3, 0.4, 0.4}, c = {1.0, 1.0, 1.0}, d = {0.5, 0.6, 0.7}}
FRACTAL_PALETTE_RAINBOW: FractalPalette = {a = {0.5, 0.5, 0.5}, b = {0.5, 0.5, 0.5}, c = {1.0, 1.0, 1.0}, d = {0.0, 0.33, 0.67}}
FRACTAL_PALETTE_GRAY: FractalPalette = {a = {0.5, 0.5, 0.5}, b = {0.5, 0.5, 0.5}, c = {1.0, 1.0, 1.0}, d = {0.0, 0.0, 0.0}}

FractalDefaults::proc()->Fractal {
    return Fractal{
        kind = .MANDELBROT, seed = {-0.79, 0.15}, power = 2, relax = 1, centre = {-0.5, 0}, scale = 3.5, iterations = 255, escape_radius = 2,
        symmetry_mix = 1, smoothing = .CONTINUOUS, palette = FRACTAL_PALETTE_FIRE, colour_repeat = 3, shade_strength = 0.2,
        interior = {0, 0, 0},
    }
}

// What one point of the plane came to
FractalSample :: struct {
    escaped: bool,                   // left the escape circle (Newton: settled on a root)
    root: int,                       // Newton: which of the `power` roots of unity it settled on, counted from 1 counter clockwise
    steps: int,                      // iterations done when it left the escape circle (the limit when it did not)
    smooth_steps: f32,               // steps with the fraction that the continuous count adds
    z: [2]f64,                       // the orbit where it stopped
    distance: f32,                   // estimated distance to the set in the complex plane, only with `outline` on (0 for what has no estimate: ship, tricorn, celtic, leafs)
}

@(private="file")
complexMul::#force_inline proc(a, b: [2]f64)->[2]f64 {
    return {a.x * b.x - a.y * b.y, a.x * b.y + a.y * b.x}
}

@(private="file")
complexPower::proc(z: [2]f64, power: int)->[2]f64 {
    // by squaring: the exact integer power, no polar angle to wrap
    result: [2]f64 = {1, 0}
    base: [2]f64 = z
    n: int = power
    for n > 0 {
        if n & 1 == 1 { result = complexMul(result, base) }
        base = complexMul(base, base)
        n >>= 1
    }
    return result
}

// Newton's method z -> z - relax (z^p - 1) / (p z^(p-1)) (+ the julia seed, as the Nova fractal does): done when a step is shorter than NEWTON_TOLERANCE.
// A point that never settles (relax or the seed push it around) stays an interior point.
NEWTON_TOLERANCE :: 1e-7

@(private="file")
fractalNewton::proc(f: Fractal, at: [2]f64)->FractalSample {
    power: int = clamp(f.power, 2, 16)
    z: [2]f64 = at
    c: [2]f64 = f.julia ? f.seed : {0, 0}
    sample: FractalSample
    for step in 0 ..< f.iterations {
        pw1: [2]f64 = complexPower(z, power - 1)
        pw: [2]f64 = complexMul(pw1, z)
        top: [2]f64 = {pw.x - 1, pw.y}
        bottom: [2]f64 = {f64(power) * pw1.x, f64(power) * pw1.y}
        d: f64 = bottom.x * bottom.x + bottom.y * bottom.y
        if d < 1e-300 { break }       // a flat spot: the step would be infinite
        quotient: [2]f64 = {(top.x * bottom.x + top.y * bottom.y) / d, (top.y * bottom.x - top.x * bottom.y) / d}
        move: [2]f64 = {f.relax * quotient.x, f.relax * quotient.y}
        z = {z.x - move.x + c.x, z.y - move.y + c.y}
        sample.steps = step + 1
        length: f64 = math.sqrt(move.x * move.x + move.y * move.y)
        if length < NEWTON_TOLERANCE && f.relax == 1 && c == {0, 0} || length < NEWTON_TOLERANCE * 0.01 {
            sample.escaped = true
            sample.smooth_steps = f32(step + 1)
            if f.smoothing == .CONTINUOUS && length > 0 {
                // the error squares each step: log(log step / log tolerance) / log 2 is the fraction of a step that was not needed
                sample.smooth_steps = f32(f64(step + 1) - math.log2_f64(math.ln_f64(length) / math.ln_f64(NEWTON_TOLERANCE)))
            }
            turns: f64 = math.atan2(z.y, z.x) / (2 * math.PI)
            sample.root = int(math.round(turns * f64(power) + f64(power))) % power + 1
            break
        }
    }
    sample.z = z
    return sample
}

// One orbit from the point `at` of the complex plane (no view, symmetry or rotation: FractalView does those)
FractalPoint::proc(f: Fractal, at: [2]f64)->FractalSample {
    if f.kind == .NEWTON { return fractalNewton(f, at) }
    power: int = clamp(f.power, 2, 16)
    radius: f64 = max(f.escape_radius, 1.0000001)
    radius2: f64 = radius * radius
    c: [2]f64 = f.julia ? f.seed : at
    z: [2]f64 = f.julia ? at : f.start
    dz: [2]f64                          // the derivative of z by c (by z for a Julia set), for the distance estimate
    estimate: bool = f.kind == .MANDELBROT && !f.leafs && f.outline > 0   // the distance costs a derivative every step: only for the outline
    dz = f.julia ? [2]f64{1, 0} : [2]f64{0, 0}
    turn: [2]f64 = {math.cos(f.leaf_angle), math.sin(f.leaf_angle)}
    sample: FractalSample
    for step in 0 ..< f.iterations {
        previous: [2]f64 = z
        base: [2]f64 = z
        switch f.kind {
        case .MANDELBROT:
        case .BURNING_SHIP:
            base = {abs(z.x), abs(z.y)}
        case .TRICORN:
            base = {z.x, -z.y}
        case .CELTIC:
            base = z
        case .NEWTON:
        }
        if estimate {
            // d/dz of z^p is p z^(p-1): the derivative is multiplied by it and, for the set, 1 is added
            slope: [2]f64 = complexMul({f64(power), 0}, complexPower(z, power - 1))
            dz = complexMul(slope, dz)
            if !f.julia { dz.x += 1 }
        }
        z = complexPower(base, power)
        if f.kind == .CELTIC { z.x = abs(z.x) }
        z += c
        sample.steps = step + 1
        out: bool
        if f.leafs {
            rotated: [2]f64 = {previous.x * turn.x - previous.y * turn.y, previous.x * turn.y + previous.y * turn.x}
            out = z.x * rotated.x + z.y * rotated.y > radius2
        } else {
            out = z.x * z.x + z.y * z.y > radius2
        }
        if out {
            sample.escaped = true
            break
        }
    }
    sample.z = z
    sample.smooth_steps = f32(sample.steps)
    if sample.escaped {
        length: f64 = math.sqrt(z.x * z.x + z.y * z.y)
        if f.smoothing == .CONTINUOUS && length > 1 && radius > 1 {
            // the fraction of an iteration that the orbit went past the radius: log(log|z| / log R) / log p
            sample.smooth_steps = f32(f64(sample.steps) + 1 - math.ln_f64(math.ln_f64(length) / math.ln_f64(radius)) / math.ln_f64(f64(power)))
        }
        if estimate {
            dlength: f64 = math.sqrt(dz.x * dz.x + dz.y * dz.y)
            if dlength > 0 && length > 0 { sample.distance = f32(0.5 * length * math.ln_f64(length) / dlength) }
        }
    }
    return sample
}

// Where pixel (x, y) of a picture of width x height is in the complex plane: the view's symmetry, then its turn around the centre
FractalView::proc(f: Fractal, x, y: f64, width, height: int)->[2]f64 {
    aspect: f64 = f64(width) / f64(height)
    // -0.5 .. 0.5 across the width, the height by the aspect, y upward as on paper
    uv: [2]f64 = {x / f64(width) - 0.5, (0.5 - y / f64(height)) / aspect}
    folded: [2]f64 = uv
    switch f.symmetry {
    case .NONE:
    case .X4:
        folded = {abs(uv.x), abs(uv.y)}
    case .X8:
        folded = {abs(uv.x), abs(uv.y)}
        folded = {folded.x * 0.70710678118 - folded.y * 0.70710678118, folded.x * 0.70710678118 + folded.y * 0.70710678118}
        folded = {abs(folded.x), abs(folded.y)}
    }
    mix: f64 = f64(f.symmetry_mix)
    uv = {uv.x + (folded.x - uv.x) * mix, uv.y + (folded.y - uv.y) * mix}
    point: [2]f64 = {uv.x * f.scale, uv.y * f.scale}
    s: f64 = math.sin(f.angle)
    k: f64 = math.cos(f.angle)
    return {f.centre.x + point.x * k - point.y * s, f.centre.y + point.x * s + point.y * k}
}

// The colour of a sample; `time` in seconds moves the palette by colour_speed
FractalColour::proc(f: Fractal, sample: FractalSample, time: f32)->[4]u8 {
    if !sample.escaped { return {f.interior.r, f.interior.g, f.interior.b, 255} }
    if f.kind == .NEWTON {
        // each root has its own place on the palette, the colour fades the longer the orbit needed
        power: f32 = f32(clamp(f.power, 2, 16))
        position: f32 = (f32(sample.root) - 1) / power + time * f.colour_speed + f.colour_shift
        rgb: [3]f32
        for k in 0 ..< 3 {
            rgb[k] = f.palette.a[k] + f.palette.b[k] * math.cos(2 * math.PI * (f.palette.c[k] * position + f.palette.d[k]))
        }
        light: f32 = clamp(1.1 - 0.9 * math.sqrt(max(sample.smooth_steps, 0) / max(f32(f.iterations), 1)), 0.15, 1)
        return {u8(clamp(rgb.r * light, 0, 1) * 255 + 0.5), u8(clamp(rgb.g * light, 0, 1) * 255 + 0.5), u8(clamp(rgb.b * light, 0, 1) * 255 + 0.5), 255}
    }
    limit: f32 = max(f32(f.iterations), 1)
    // FractalX's sqrt(iter / max): the first steps spread out, the long ones bunch up
    t: f32 = math.sqrt(max(sample.smooth_steps, 0) / limit)
    position: f32 = t * f.colour_repeat + time * f.colour_speed + f.colour_shift
    rgb: [3]f32
    for k in 0 ..< 3 {
        rgb[k] = f.palette.a[k] + f.palette.b[k] * math.cos(2 * math.PI * (f.palette.c[k] * position + f.palette.d[k]))
    }
    if f.smoothing == .LINEAR || f.smoothing == .DOUBLE_EXPONENTIAL {
        radius: f64 = max(f.escape_radius, 1.0000001)
        length: f64 = math.sqrt(sample.z.x * sample.z.x + sample.z.y * sample.z.y)
        edge: f64 = f.smoothing == .LINEAR ? (length - radius) / (radius * radius - radius) : math.log2_f64(math.ln_f64(max(length, 1.0000001)) / math.ln_f64(radius))
        // smoothstep(3, 0, edge)
        u: f32 = clamp((f32(edge) - 3) / (0 - 3), 0, 1)
        shade: f32 = u * u * (3 - 2 * u)
        for k in 0 ..< 3 { rgb[k] *= shade }
    }
    if f.shade_strength != 0 {
        // the angle of the end point (FractalX uses atan2(x, y))
        angle: f32 = f32(math.atan2(sample.z.x, sample.z.y))
        shade: f32 = 1 + math.sin(angle * 2 + f.shade_phase) * f.shade_strength
        for k in 0 ..< 3 { rgb[k] *= shade }
    }
    return {u8(clamp(rgb.r, 0, 1) * 255 + 0.5), u8(clamp(rgb.g, 0, 1) * 255 + 0.5), u8(clamp(rgb.b, 0, 1) * 255 + 0.5), 255}
}

// Rows first ..< last of an RGBA picture (4 bytes a pixel, row after row, width x height): split the rows over threads, nothing is shared
FractalRenderRows::proc(f: Fractal, pixels: []u8, width, height, first, last: int, time: f32 = 0) {
    assert(len(pixels) >= width * height * 4, "FractalRenderRows: the buffer is too small")
    // the width of a pixel in the complex plane, to turn the estimate into pixels for the outline
    pixel: f64 = f.scale / f64(width)
    for y in first ..< min(last, height) {
        for x in 0 ..< width {
            at: [2]f64 = FractalView(f, f64(x) + 0.5, f64(y) + 0.5, width, height)
            sample: FractalSample = FractalPoint(f, at)
            colour: [4]u8 = FractalColour(f, sample, time)
            if f.outline > 0 && sample.escaped && sample.distance > 0 {
                // the closer to the set in pixels, the darker, from the estimate (it is a fraction of a pixel at the edge)
                near: f32 = clamp(sample.distance / f32(pixel) / f.outline, 0, 1)
                colour = {u8(f32(colour.r) * near), u8(f32(colour.g) * near), u8(f32(colour.b) * near), 255}
            }
            index: int = (y * width + x) * 4
            pixels[index], pixels[index + 1], pixels[index + 2], pixels[index + 3] = colour.r, colour.g, colour.b, colour.a
        }
    }
}

FractalRender::proc(f: Fractal, pixels: []u8, width, height: int, time: f32 = 0) {
    FractalRenderRows(f, pixels, width, height, 0, height, time)
}

// Zoom by `factor` (below 1 zooms in) so that the point under pixel (x, y) stays where it is. Symmetry is switched off for the move: a folded view has no single point under a pixel.
FractalZoomAt::proc(f: ^Fractal, x, y: f64, width, height: int, factor: f64) {
    saved: FractalSymmetry = f.symmetry
    f.symmetry = .NONE
    before: [2]f64 = FractalView(f^, x, y, width, height)
    f.scale *= factor
    after: [2]f64 = FractalView(f^, x, y, width, height)
    f.centre += before - after
    f.symmetry = saved
}

// Move the view by a number of pixels as the picture shows it (the picture follows the mouse)
FractalPan::proc(f: ^Fractal, dx, dy: f64, width, height: int) {
    saved: FractalSymmetry = f.symmetry
    f.symmetry = .NONE
    a: [2]f64 = FractalView(f^, f64(width) * 0.5, f64(height) * 0.5, width, height)
    b: [2]f64 = FractalView(f^, f64(width) * 0.5 - dx, f64(height) * 0.5 - dy, width, height)
    f.centre += b - a
    f.symmetry = saved
}

// A seed that circles `middle` at `radius`: one turn per `period` seconds. Julia sets change shape continuously along it (a circle of radius 0.7885 around 0 is the classic ride)
FractalSeedOrbit::proc(middle: [2]f64, radius: f64, period: f64, time: f64)->[2]f64 {
    turn: f64 = 2 * math.PI * time / period
    return {middle.x + radius * math.cos(turn), middle.y + radius * math.sin(turn)}
}

// More iterations for a deeper view: a starting value that keeps the edge detailed when the scale shrinks (about 50 per factor of ten)
FractalIterationsFor::proc(scale: f64, base: int = 128)->int {
    if scale >= 4 { return base }
    return base + int(50 * math.log10_f64(4 / scale))
}
