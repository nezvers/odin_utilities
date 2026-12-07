package ntsc

// The picture on a cathode ray tube: the last stage of NTSCRT's pipeline, which there is a RetroArch shader (glow_gauss, aperture, royale, ...). The shaders themselves are GPL licensed code
// that this does not copy: it is a CRT of our own with the same knobs by name and meaning, so the numbers of a look map, but the picture is not the shader's.
//
// In the order the light takes: the picture is put in linear light (the input gamma), the bright parts bleed into their neighbors (glow), the beam draws it in scanlines (a line is thicker where the
// picture is bright), the glass is barrel shaped (curvature, rounded corners), the phosphor mask is in front of it (stripes, slots or dots of the three colours, fixed on the screen), a gain (boost)
// and a little noise, and the display gamma takes it back. The planes of the workspace hold R, G and B while the stage runs and YIQ again when it is done, so the stages in front and behind do
// not know. The scanlines follow the number of lines of the picture: with Low resolution on a line is a block of rows, and the beam leaves gaps between them (more lines, finer scanlines;
// with every row a line there is nothing to see).

import "base:intrinsics"
import "core:math"
import "core:simd"
import "core:testing"

CrtMask :: enum u8 {
    NONE,
    GRILLE,         // vertical stripes of red, green and blue (aperture grille)
    SLOT,           // stripes broken into slots, every second column of slots staggered
    DOTS,           // dot triads, every second row shifted
    COUPLED,        // stripes with a gain of their own for every channel of every pixel column of the triad (`triad`)
    PAIR,           // two pixel columns: magenta (red and blue lit), green (green lit); the mask of crt-aperture and crt-hyllian at the output resolution
    ALTERNATE,      // red lit on the even pixel columns, blue on the odd ones, green never: the mask of crtsim at the output resolution (its mask picture tiles a source pixel)
    COUPLED_PAIR,   // the coupled triad over two pixel columns: the gains of the first two rows of the table (what the NTSCRT engine draws for crt-aperture: red and blue swap, green stays)
    SUPER,          // stripes of red, green and blue one internal pixel wide, averaged over the output pixel (the engine draws the shader at 1920 wide and averages down): mask dark is the gain of the other channels, mask light of the lit one
}

CrtBeam :: enum u8 {
    ROWS,           // each row is weighed by its distance to the middle of the scanline it belongs to
    TWO_LINES,      // each row takes the light of the two scanlines around it (Hyllian's model)
    SMOOTH,         // the weight of crt-aperture (EasyMode): smoothstep of the distance, per channel, divided by the beam size; the neighbour scanlines add nothing
}

Crt :: struct {
    enabled: bool,
    input_gamma, output_gamma, boost: f32,
    lines: int,                         // scanlines of the picture; 0: the rows of the low resolution picture, or all rows
    columns: int,                       // columns of the picture the CRT reads (the shader samples its source texture, not the enlarged picture); 0: the Low resolution width, or all columns
    beam: CrtBeam,
    scan_phase: f32,                    // the middle of a scanline, moved by this share of a line
    scan_min, scan_max, scan_shape: f32,// the beam's size on a dark and on a bright picture, its shape (1: a Gaussian, more: flatter with sharper edges)
    glow, glow_radius: f32,             // how much light bleeds, and how far (a share of the width)
    mask: CrtMask,
    mask_dark, mask_light: f32,         // the gain behind a phosphor that is not lit and behind the one that is
    tint: [9]f32,                     // the colour matrix in linear light: output o takes matrix[3 * o + i] of input i (identity: no change)
    bloom: f32,                         // the share of the light that the mask amplifies past white which is spread sideways instead of lost (0: clipped)
    bloom_sigma: f32,                   // the spread, in pixels
    triad: [9]f32,                      // COUPLED: the gain of channel c on a pixel column of phosphor p at [3 * p + c]
    mask_size: int,                     // pixels of one phosphor
    curvature: bool,
    warp_x, warp_y: f32,                // how much the glass bends
    corner_size, corner_smooth: f32,    // how round the corners are, how sharp their edge is
    noise: f32,
    anti_alias: bool,                   // scanlines: the beam averaged over the height of a row (4 samples), not taken at its middle
    lut: bool,                          // the colours go through the measured colour table (`CRT_LUT`, crt-hyllian's Sony Wega look) before the input gamma
    glow_late: bool,                    // the glow is added after the beam and the mask (what crt-royale's diffusion does): its skirt carries no scanline gaps and no mask pattern
    fast_glow: bool,                    // the glow as three box blurs: the cost does not depend on the radius, the shape is near the Gaussian
    fast: bool,                         // tables with interpolation for the powers: faster, within a level of 8 bits of the exact picture
}

// A look: the settings that make our CRT resemble one of the RetroArch shaders of NTSCRT, fitted to its renders of a probe picture (CRT_REFERENCE.md; the same numbers as `presets/*.json`, a test keeps
// them equal). It sets the gammas, the boost, the beam (two lines), the glow and the mask; the lines, the size of a phosphor, the glass and the noise stay the user's.
CrtLook :: struct {
    input_gamma, output_gamma, boost: f32,
    scan_min, scan_max, scan_shape, scan_phase: f32,
    glow, glow_radius: f32,
    mask: CrtMask,
    mask_dark, mask_light: f32,
    triad: [9]f32,                      // the nine gains of the coupled triad mask
    bloom, bloom_sigma: f32,
    glow_late: bool,
    lut: bool,
    smooth: bool,                       // the beam of crt-aperture (smoothstep) instead of Hyllian's two lines
    flat: bool,                         // no scanlines at all (crtsim draws none), whatever the Scanlines control says
    tint: [9]f32,                     // the colour matrix (zeros: the identity)
}

CRT_LOOKS :: [?]CrtLook{
    {input_gamma = 1.9988, output_gamma = 1.8509, boost = 1.188, scan_min = 0.612, scan_max = 1.5393, scan_shape = 1.0, scan_phase = 0, glow = 0.2053, glow_radius = 0.0011, mask = .GRILLE, mask_dark = 0.6905, mask_light = 1.062},      // crt_easymode
    {input_gamma = 2.0274, output_gamma = 2.0821, boost = 1.5264, scan_min = 0.4863, scan_max = 1.558, scan_shape = 1.0, scan_phase = 0, glow = 0.3314, glow_radius = 0.004, mask = .NONE, mask_dark = 0.7, mask_light = 1.0, glow_late = true},      // crt_glow_gauss
    {input_gamma = 1.8979, output_gamma = 2.0378, boost = 1.5003, scan_min = 0.4692, scan_max = 1.5905, scan_shape = 1.0, scan_phase = 0, glow = 0.3496, glow_radius = 0.004, mask = .NONE, mask_dark = 0.7, mask_light = 1.0, glow_late = true},      // crt_glow_lanczos
    {input_gamma = 1.464, output_gamma = 1.797, boost = 1.36, scan_min = 0.5, scan_max = 1.5, scan_shape = 1, glow = 0.00725, glow_radius = 0.01775, mask = .ALTERNATE, mask_dark = 0.9743, mask_light = 1.051, flat = true},      // crt_sim
    {input_gamma = 1.522, output_gamma = 1.849, boost = 1.014, scan_min = 0.525, scan_max = 1.469, scan_shape = 1.0, scan_phase = 0.125, glow = 0, glow_radius = 0.01, mask = .PAIR, mask_dark = 0.823, mask_light = 1.29},      // crt_aperture
    {input_gamma = 1.854, output_gamma = 1.803, boost = 0.8, scan_min = 0.4, scan_max = 1.7015, scan_shape = 0.8, scan_phase = -0.0018, glow = 0.2203, glow_radius = 0.006, mask = .COUPLED, triad = {2.335, 1.155, 1.083, 0.373, 1.069, 1.091, 0.498, 0.837, 0.946}, bloom = 0.8535, bloom_sigma = 0.6345, glow_late = true},      // crt_royale
    {input_gamma = 2.0287, output_gamma = 2.1341, boost = 1.383, scan_min = 0.526, scan_max = 1.5302, scan_shape = 1.0, scan_phase = -0.0133, glow = 0, glow_radius = 0.01, mask = .PAIR, mask_dark = 0.7732, mask_light = 1.0052, lut = true},      // crt_hyllian
    // the next three are the shaders as the NTSCRT app draws them (its default parameters, not those of the .slangp files), fitted to renders of its command line at 1280 x 960 from 320 x 240 (CRT_REFERENCE.md)
    {input_gamma = 2.3024, output_gamma = 2.1571, boost = 1.5514, scan_min = 0.5238, scan_max = 1.258, scan_shape = 0.8, scan_phase = 0, glow = 0.2127, glow_radius = 0.00275, mask = .NONE, mask_dark = 0.7, mask_light = 1.0, glow_late = true},      // NTSCRT glow_gauss
    {input_gamma = 2.2479, output_gamma = 2.1628, boost = 1.3503, scan_min = 0.4942, scan_max = 1.2905, scan_shape = 0.8, scan_phase = 0, glow = 0.3996, glow_radius = 0.00175, mask = .NONE, mask_dark = 0.7, mask_light = 1.0, glow_late = true},      // NTSCRT glow_lanczos
    {input_gamma = 2.6, output_gamma = 2.4, boost = 1.5, scan_min = 0.7333, scan_max = 1.6102, scan_shape = 0.8926, scan_phase = 0.075, glow = 0.14, glow_radius = 0.003, mask = .SUPER, mask_dark = 0.6321, mask_light = 1.2117, smooth = true},      // NTSCRT aperture: smoothstep beam and stripes averaged over the row and the pixel, fitted at the source size, 4 times it and with a Downscale
}

crtLookApply :: proc(crt: ^Crt, look: int) {
    looks: [len(CRT_LOOKS)]CrtLook = CRT_LOOKS
    if look < 1 || look > len(looks) { return }
    l: CrtLook = looks[look - 1]
    crt.input_gamma, crt.output_gamma, crt.boost, crt.beam = l.input_gamma, l.output_gamma, l.boost, .SMOOTH if l.smooth else .TWO_LINES
    crt.scan_min, crt.scan_max, crt.scan_shape, crt.scan_phase = l.scan_min, l.scan_max, l.scan_shape, l.scan_phase
    crt.glow, crt.glow_radius, crt.mask, crt.mask_dark, crt.mask_light = l.glow, l.glow_radius, l.mask, l.mask_dark, l.mask_light
    if l.mask == .COUPLED { crt.triad = l.triad }
    crt.bloom, crt.bloom_sigma, crt.glow_late = l.bloom, l.bloom_sigma, l.glow_late
    crt.lut = l.lut
    if l.flat { crt.lines = 1 << 20 }          // more lines than rows: the beam has no gaps
    crt.tint = l.tint if l.tint != [9]f32{} else [9]f32{1, 0, 0, 0, 1, 0, 0, 0, 1}
}

CRT_GLOW_RADIUS_MAX :: 64               // samples a side of the glow blur: the weights are on the stack

// The number of scanlines of a picture of `count` rows. With the camera's One field every line is shown twice: the CRT draws a scanline for each pair, twice as tall (the 240p look), unless the
// number of lines is set
crtLines :: proc(crt: Crt, res: Resolution, width, count: int, one_field: bool = false) -> int {
    if crt.lines > 0 { return clamp(crt.lines, 1, count) }
    lines: int = count
    if res.enabled { _, lines = resolutionSize(res, width, count) }
    return max(lines / 2, 1) if one_field else lines
}

// The columns of the picture that the shader reads: it samples a texture of the source's size at the output size, so one source pixel is a soft spot of several output pixels
crtColumns :: proc(crt: Crt, res: Resolution, width, count: int) -> int {
    if crt.columns > 0 { return clamp(crt.columns, 2, width) }
    if res.enabled { dw, _ := resolutionSize(res, width, count); return dw }
    return width
}

CRT_LANCZOS_TABLE :: 1024       // entries of the kernel over -2 .. 2

// The picture as `columns` samples (the pixel at the middle of each block of the enlarged picture) interpolated again at the output width with the Lanczos kernel of two lobes that crt-aperture and the
// other EasyMode shaders use, in linear light: the soft spot of a source pixel
passCrtColumns :: proc(rows: ^Rows, crt: Crt, columns: int) {
    width: int = rows.width
    if columns >= width { return }
    kernel: [CRT_LANCZOS_TABLE + 1]f32
    for k in 0 ..= CRT_LANCZOS_TABLE {
        t: f32 = f32(k) * 4 / CRT_LANCZOS_TABLE - 2
        kernel[k] = 1 if abs(t) < 1e-6 else (2 * math.sin(math.PI * t) * math.sin(math.PI * t * 0.5)) / (math.PI * math.PI * t * t)
    }
    scale: f32 = f32(columns) / f32(width)
    first: [8192]i32
    weights: [8192][4]f32
    if width > len(first) { return }
    for x in 0 ..< width {
        u: f32 = (f32(x) + 0.5) * scale - 0.5
        t0: int = int(math.floor(u))
        d: f32 = u - f32(t0)
        first[x] = i32(t0 - 1)
        sum: f32
        for k in 0 ..< 4 {
            at: f32 = (f32(k - 1) - d + 2) * (CRT_LANCZOS_TABLE / 4)          // the kernel at the distance of tap k - 1
            i: int = clamp(int(at), 0, CRT_LANCZOS_TABLE - 1)
            w: f32 = kernel[i] + (kernel[i + 1] - kernel[i]) * (at - f32(i))
            weights[x][k] = w
            sum += w
        }
        for k in 0 ..< 4 { weights[x][k] /= sum }
    }
    for plane in 0 ..< 3 {
        data: []f32 = workPlane(rows^, plane)
        for row in 0 ..< rows.count {
            line: []f32 = data[row * width:(row + 1) * width]
            samples: []f32 = rows.scratch[row * width:(row + 1) * width]
            for t in 0 ..< columns { samples[t] = line[min(width - 1, int((f32(t) + 0.5) / scale))] }
            for x in 0 ..< width {
                v: f32
                for k in 0 ..< 4 { v += weights[x][k] * samples[clamp(int(first[x]) + k, 0, columns - 1)] }
                line[x] = v
            }
        }
    }
}

// x^exponent for x in 0 .. 1 through a table over the square root of x (v^g is steep at 0 for g below 1, but as a function of sqrt(v) the slope is finite for any exponent of 0.5 and more), with linear
// interpolation: the error is below 1e-4. Outside of 0 .. 1 (colour overshoot) the power itself.
CRT_TABLE :: 4096
CRT_BEAM_TABLE :: 1024
CRT_AA_TABLE :: 128
CRT_SMOOTH_SAMPLES :: 16

CrtPower :: struct {
    exponent: f32,
    values: [CRT_TABLE + 1]f32,
}

crtPowerMake :: proc(power: ^CrtPower, exponent: f32) {
    power.exponent = exponent
    for k in 0 ..= CRT_TABLE { power.values[k] = math.pow(f32(k) * f32(k) / (CRT_TABLE * CRT_TABLE), exponent) }
}

crtPower :: proc(power: ^CrtPower, v: f32) -> f32 {
    if !(v < 1) { return math.pow(max(v, 0), power.exponent) }
    at: f32 = math.sqrt(max(v, 0)) * CRT_TABLE
    k: int = min(int(at), CRT_TABLE - 1)
    return power.values[k] + (power.values[k + 1] - power.values[k]) * (at - f32(k))
}

// RGB in linear light (the planes hold R, G, B from here until `passCrtFinish`)
crtTintIdentity :: proc(m: [9]f32) -> bool { return m == [9]f32{1, 0, 0, 0, 1, 0, 0, 0, 1} }

passCrtLinear :: proc(rows: ^Rows, crt: Crt) {
    n: int = rows.count * rows.width
    defer if !crtTintIdentity(crt.tint) {
        m: [9]f32 = crt.tint
        for k in 0 ..< n {
            r, g, b: f32 = rows.y[k], rows.i[k], rows.q[k]
            rows.y[k], rows.i[k], rows.q[k] = m[0] * r + m[1] * g + m[2] * b, m[3] * r + m[4] * g + m[5] * b, m[6] * r + m[7] * g + m[8] * b
        }
    }
    if crt.fast {
        power: CrtPower
        crtPowerMake(&power, crt.input_gamma)
        for k in 0 ..< n {
            r, g, b := YiqToRgb(rows.y[k], rows.i[k], rows.q[k])
            r, g, b = clamp(r, 0, 1), clamp(g, 0, 1), clamp(b, 0, 1)         // the shader reads a texture of the engine: 8 bit, nothing outside 0 .. 1
            if crt.lut { r, g, b = crtLut(r, g, b) }
            rows.y[k], rows.i[k], rows.q[k] = crtPower(&power, r), crtPower(&power, g), crtPower(&power, b)
        }
        return
    }
    for k in 0 ..< n {
        r, g, b := YiqToRgb(rows.y[k], rows.i[k], rows.q[k])
        r, g, b = clamp(r, 0, 1), clamp(g, 0, 1), clamp(b, 0, 1)
        if crt.lut { r, g, b = crtLut(r, g, b) }
        rows.y[k] = math.pow(max(r, 0), crt.input_gamma)
        rows.i[k] = math.pow(max(g, 0), crt.input_gamma)
        rows.q[k] = math.pow(max(b, 0), crt.input_gamma)
    }
}

@(private="file")
glowKernel :: proc(sigma: f32, weights: ^[2 * CRT_GLOW_RADIUS_MAX + 1]f32) -> (radius: int) {
    radius = min(int(math.ceil(3 * sigma)), CRT_GLOW_RADIUS_MAX)
    sum: f32
    for k in -radius ..= radius {
        w: f32 = math.exp(-0.5 * f32(k * k) / (sigma * sigma))
        weights[k + radius] = w
        sum += w
    }
    for k in 0 ..= 2 * radius { weights[k] /= sum }
    return
}

// The glow, columns first: the scratch gets the plane blurred along its rows
// The glow works on tiles of GLOW_TILE outputs: for every tap the tile is one multiply and add along x, which the compiler runs on a vector; the sum of an output is still added in the order of the taps,
// from the first, so the numbers are the ones of the plain loop over the taps
GLOW_TILE :: 256

// The Gaussian taps are cut at CRT_GLOW_RADIUS_MAX samples a side (3 sigma up to that): a wider glow is made by the box blurs, which have no such cut and cost the same at any radius
glowFast :: proc(crt: Crt, sigma: f32) -> bool { return crt.fast_glow || int(math.ceil(3 * sigma)) > CRT_GLOW_RADIUS_MAX }

passCrtGlowColumns :: proc(rows: ^Rows, crt: Crt, plane: int) {
    width: int = rows.width
    sigma: f32 = crt.glow_radius * f32(width)
    if sigma < 0.3 { return }
    if glowFast(crt, sigma) { glowColumnsFast(rows, sigma, plane); return }
    weights: [2 * CRT_GLOW_RADIUS_MAX + 1]f32
    radius: int = glowKernel(sigma, &weights)
    data: []f32 = workPlane(rows^, plane)
    for row in 0 ..< rows.count {
        line: []f32 = data[row * width:(row + 1) * width]
        out: []f32 = rows.scratch[row * width:(row + 1) * width]
        for x0 := 0; x0 < width; x0 += GLOW_TILE {
            n: int = min(GLOW_TILE, width - x0)
            // the inputs of the tile with the edge pixels repeated past the picture
            window: [GLOW_TILE + 2 * CRT_GLOW_RADIUS_MAX]f32
            for i in 0 ..< n + 2 * radius { window[i] = line[clamp(x0 + i - radius, 0, width - 1)] }
            acc: [GLOW_TILE]f32
            for k in 0 ..= 2 * radius {
                weight: f32 = weights[k]
                for i in 0 ..< n { acc[i] += window[i + k] * weight }
            }
            copy(out[x0:x0 + n], acc[:n])
        }
    }
}

// ... then rows: the plane gets the light of the blur added, `whole` is the field with the scratch every band wrote
passCrtGlowRows :: proc(whole: Rows, rows: ^Rows, crt: Crt, plane: int) {
    width, count: int = rows.width, whole.count
    sigma: f32 = crt.glow_radius * f32(width)
    if sigma < 0.3 { return }
    if glowFast(crt, sigma) { glowRowsFast(whole, rows, crt.glow, sigma, plane); return }
    weights: [2 * CRT_GLOW_RADIUS_MAX + 1]f32
    radius: int = glowKernel(sigma, &weights)
    data: []f32 = workPlane(rows^, plane)
    for row in 0 ..< rows.count {
        at: int = rows.first + row
        for x0 := 0; x0 < width; x0 += GLOW_TILE {
            n: int = min(GLOW_TILE, width - x0)
            acc: [GLOW_TILE]f32
            // four taps for each trip through the accumulator (a trip loads and stores it, as much work as the arithmetic); the sum of an output is still added tap by tap in the same order
            line :: proc(whole: Rows, at, k, radius, count, width, x0, n: int) -> []f32 {
                return whole.scratch[clamp(at + k - radius, 0, count - 1) * width + x0:][:n]
            }
            k: int
            for ; k + 4 <= 2 * radius + 1; k += 4 {
                w0, w1, w2, w3: f32 = weights[k], weights[k + 1], weights[k + 2], weights[k + 3]
                s0, s1, s2, s3: []f32 = line(whole, at, k, radius, count, width, x0, n), line(whole, at, k + 1, radius, count, width, x0, n), line(whole, at, k + 2, radius, count, width, x0, n), line(whole, at, k + 3, radius, count, width, x0, n)
                for i in 0 ..< n {
                    v: f32 = acc[i]
                    v += s0[i] * w0
                    v += s1[i] * w1
                    v += s2[i] * w2
                    v += s3[i] * w3
                    acc[i] = v
                }
            }
            for ; k <= 2 * radius; k += 1 {
                weight: f32 = weights[k]
                source: []f32 = line(whole, at, k, radius, count, width, x0, n)
                for i in 0 ..< n { acc[i] += source[i] * weight }
            }
            for i in 0 ..< n { data[row * width + x0 + i] += crt.glow * acc[i] }
        }
    }
}

// The fast glow: three box blurs of the same width are close to a Gaussian (the variance of a box of width w is (w^2 - 1) / 12, three of them (w^2 - 1) / 4), and a box blur is a running sum: a few
// operations a pixel whatever the radius. Each box repeats the edge pixel past the picture.
GLOW_FAST_TILE :: 16                      // f64 sums: the rings keep the size in bytes they had
GLOW_BOX_MAX :: 256                       // half width of a box: a sigma up to 256 samples
GLOW_RING :: 2 * GLOW_BOX_MAX + 1

@(private="file")
glowBoxHalf :: proc(sigma: f32) -> int { return clamp(int(math.round((math.sqrt(4 * sigma * sigma + 1) - 1) * 0.5)), 0, GLOW_BOX_MAX) }

// One box blur of a line, `dst` may be `src`: the inputs that are still to leave the window are kept in a ring
@(private="file")
glowBoxLine :: proc(src, dst: []f32, half: int) {
    width: int = len(src)
    size: int = 2 * half + 1
    ring: [GLOW_RING]f32
    scale: f32 = 1 / f32(size)
    acc: f32
    for i in -half ..= half {
        v: f32 = src[clamp(i, 0, width - 1)]
        ring[(i + half) % size] = v
        acc += v
    }
    for x in 0 ..< width {
        dst[x] = acc * scale
        next: f32 = src[min(x + half + 1, width - 1)]
        slot: int = (x + half) % size                          // the input x - half leaves, x + half + 1 takes its place
        acc += next - ring[slot]
        ring[slot] = next
    }
}

@(private="file")
glowColumnsFast :: proc(rows: ^Rows, sigma: f32, plane: int) {
    width: int = rows.width
    half: int = glowBoxHalf(sigma)
    data: []f32 = workPlane(rows^, plane)
    for row in 0 ..< rows.count {
        out: []f32 = rows.scratch[row * width:(row + 1) * width]
        if half == 0 { copy(out, data[row * width:(row + 1) * width]); continue }
        glowBoxLine(data[row * width:(row + 1) * width], out, half)
        glowBoxLine(out, out, half)
        glowBoxLine(out, out, half)
    }
}

// The three boxes down the columns, a tile of columns at a time: f1 is the first box of the scratch rows, f2 the box of f1, the glow the box of f2. Each is a running sum along the rows; two rings of
// the last 2 * half + 1 rows of f1 and f2 hold what leaves the window. The inputs are rounded to multiples of 2^-20 and the sums run in f64: integers below 2^53 add without rounding, so a running sum is the same number wherever a band starts it, and any number of threads gives the same picture bit for bit (a sum in f32 depended on where it began).
@(private="file")
GlowTile :: struct {
    whole: ^Rows,
    x0, n, width, half, size, u: int,
    sum1: [GLOW_FAST_TILE]f64,
    ring1: [GLOW_RING][GLOW_FAST_TILE]f64,
}

@(private="file")
glowInput :: proc(g: ^GlowTile, r: int) -> []f32 { return g.whole.scratch[clamp(r, 0, g.whole.count - 1) * g.width + g.x0:][:g.n] }

@(private="file")
glowSlot :: proc(r, size: int) -> int { return ((r % size) + size) % size }

// The input of a sum: the value in units of 2^-20. Adding 2^23 and taking it away rounds a float32 to a whole number (nearest even), exactly the same on every row and band
@(private="file")
glowQuantum :: #force_inline proc(v: f32) -> f64 { return f64((v * 1048576 + 8388608) - 8388608) }

// f1 of the next row: the window of the scratch rows moves one row down
@(private="file")
glowAdvance :: proc(g: ^GlowTile) {
    g.u += 1
    add, drop := glowInput(g, g.u + g.half), glowInput(g, g.u - g.half - 1)
    slot: int = glowSlot(g.u, g.size)
    for i in 0 ..< g.n { g.sum1[i] += glowQuantum(add[i]) - glowQuantum(drop[i]); g.ring1[slot][i] = g.sum1[i] }
}

@(private="file")
glowRowsFast :: proc(whole: Rows, rows: ^Rows, glow, sigma: f32, plane: int) {
    width: int = rows.width
    half: int = glowBoxHalf(sigma)
    data: []f32 = workPlane(rows^, plane)
    first: int = rows.first
    if half == 0 {
        for row in 0 ..< rows.count { for x in 0 ..< width { data[row * width + x] += glow * whole.scratch[(first + row) * width + x] } }
        return
    }
    size: int = 2 * half + 1
    scale: f32 = glow / (f32(size * size * size) * 1048576)
    whole_rows: Rows = whole
    g: GlowTile = {whole = &whole_rows, width = width, half = half, size = size}
    ring2: [GLOW_RING][GLOW_FAST_TILE]f64
    for x0 := 0; x0 < width; x0 += GLOW_FAST_TILE {
        n: int = min(GLOW_FAST_TILE, width - x0)
        g.x0, g.n = x0, n
        g.sum1 = {}
        // f1 of the row first - 2 half directly, then the rows up to `first` by the running sum
        g.u = first - 2 * half
        for j in -half ..= half { row: []f32 = glowInput(&g, g.u + j); for i in 0 ..< n { g.sum1[i] += glowQuantum(row[i]) } }
        for i in 0 ..< n { g.ring1[glowSlot(g.u, size)][i] = g.sum1[i] }
        for g.u < first { glowAdvance(&g) }
        // f2 of the row first - half is the sum of the ring, the next ones by the running sum up to first + half; the glow of `first` is the sum of f2 over them
        sum2, out: [GLOW_FAST_TILE]f64
        for k in 0 ..< size { for i in 0 ..< n { sum2[i] += g.ring1[k][i] } }
        r: int = first - half
        for i in 0 ..< n { ring2[glowSlot(r, size)][i] = sum2[i] }
        for r += 1; r <= first + half; r += 1 {
            old: [GLOW_FAST_TILE]f64 = g.ring1[glowSlot(r + half, size)]
            glowAdvance(&g)
            for i in 0 ..< n { sum2[i] += g.ring1[glowSlot(r + half, size)][i] - old[i] }
            for i in 0 ..< n { ring2[glowSlot(r, size)][i] = sum2[i] }
        }
        for k in 0 ..< size { for i in 0 ..< n { out[i] += ring2[k][i] } }
        for i in 0 ..< n { data[x0 + i] += scale * f32(out[i]) }
        for row in 1 ..< rows.count {
            r = first + row + half
            old1: [GLOW_FAST_TILE]f64 = g.ring1[glowSlot(r + half, size)]
            glowAdvance(&g)
            for i in 0 ..< n { sum2[i] += g.ring1[glowSlot(r + half, size)][i] - old1[i] }
            slot2: int = glowSlot(r, size)
            for i in 0 ..< n { out[i] += sum2[i] - ring2[slot2][i]; ring2[slot2][i] = sum2[i] }
            for i in 0 ..< n { data[row * width + x0 + i] += scale * f32(out[i]) }
        }
    }
}

// The beam of Hyllian's CRT shader (MIT licence), on the rows of the picture: the scanlines are the lines of the picture, a row at the fraction `fp` between the middles of two of them is lit by both,
// each through a Gaussian of its distance (scaled by strength over the square of the beam width, which grows with the line's colour): a bright line is wide, a dark one thin and leaves a gap.
// The knobs map so that the defaults are the shader's: min width = beam dark * 1.44 (0.72), max width = beam bright / 1.5 (1.0); a shape below 1 takes the shader's soft (smoothstep) profile.
// The lines are read from the rows nearest their middles (the whole plane: a band reads the rows of the others), the result goes to the scratch (`passResolutionStore` puts it back).
CRT_TWO_LINES_STRENGTH :: 0.56          // 0.72 of the shader's default minus 0.16 for its Gaussian shape
CRT_LINE_WEIGHTS :: 2048
CRT_LINE_WEIGHT_RANGE :: 1.5            // exp(-16 d^2) is 1e-16 there

crtLineWeight :: proc(table: ^[CRT_LINE_WEIGHTS + 1]f32, d: f32) -> f32 {
    at: f32 = d * (CRT_LINE_WEIGHTS / CRT_LINE_WEIGHT_RANGE)
    if at >= CRT_LINE_WEIGHTS { return 0 }
    k: int = int(at)
    return table[k] + (table[k + 1] - table[k]) * (at - f32(k))
}

passCrtScanlinesTwoLines :: proc(whole: Rows, rows: ^Rows, crt: Crt, lines: int, plane: int) {
    width, total: int = rows.width, whole.count
    data: []f32 = workPlane(whole, plane)
    out: []f32 = rows.scratch
    period: f32 = max(f32(total) / f32(max(lines, 1)), 1)
    // The engine draws the shader at CRT_INTERNAL_WIDTH and averages down: a row is the mean of the internal rows it covers (about 1.5 of them at 1280 wide, 6 at 320), which also keeps the
    // brightness of a picture with a line to every row (a single sample at the middle of a row would see the peak of the beam only)
    samples: int = clamp(int(math.round(f32(CRT_INTERNAL_WIDTH) * 0.75 / f32(max(total, 1)))), 1, 8)
    // lines under two rows tall need several samples whatever the size: one at the middle of a row sits on the peak of the beam and the picture comes out a third too bright
    if period < 2 { samples = max(samples, 4) }
    table: [CRT_LINE_WEIGHTS + 1]f32
    soft: bool = crt.scan_shape < 1
    for k in 0 ..= CRT_LINE_WEIGHTS {
        d: f32 = f32(k) * (CRT_LINE_WEIGHT_RANGE / CRT_LINE_WEIGHTS)
        if soft {
            s: f32 = clamp(d / 0.5, 0, 1)
            table[k] = 1 - s * s * (3 - 2 * s)
        } else {
            table[k] = math.exp(-16 * d * d)
        }
    }
    min_width, max_width: f32 = crt.scan_min * 1.44, crt.scan_max / 1.5
    for row in 0 ..< rows.count {
        for x in 0 ..< width { out[row * width + x] = 0 }
        for sample in 0 ..< samples {
            at: f32 = f32(rows.first + row) + 0.5 + ((f32(sample) + 0.5) / f32(samples) - 0.5)
            v: f32 = at / period - 0.5 - crt.scan_phase                                  // the position in lines, a line's middle at a whole number
            first: int = int(math.floor(v))
            fp: f32 = v - f32(first)
            // the rows of the two lines (clamped to the picture: the edge lines repeat)
            r0: int = clamp(int(math.floor((f32(clamp(first, 0, lines - 1)) + 0.5) * period)), 0, total - 1)
            r1: int = clamp(int(math.floor((f32(clamp(first + 1, 0, lines - 1)) + 0.5) * period)), 0, total - 1)
            line0, line1: []f32 = data[r0 * width:][:width], data[r1 * width:][:width]
            share: f32 = 1 / f32(samples)
            for x in 0 ..< width {
                c0, c1: f32 = line0[x], line1[x]
                lum0: f32 = min_width + (max_width - min_width) * clamp(c0, 0, 1)
                lum1: f32 = min_width + (max_width - min_width) * clamp(c1, 0, 1)
                w0: f32 = crtLineWeight(&table, CRT_TWO_LINES_STRENGTH * fp / (lum0 * lum0 + 1e-7))
                w1: f32 = crtLineWeight(&table, CRT_TWO_LINES_STRENGTH * (1 - fp) / (lum1 * lum1 + 1e-7))
                out[row * width + x] += (c0 * w0 + c1 * w1) * share
            }
        }
    }
}

// The beam: every row is weighed by its distance to the middle of the scanline it belongs to; the beam is wider where the colour is bright
passCrtScanlines :: proc(rows: ^Rows, crt: Crt, lines, total: int) {
    width: int = rows.width
    period: f32 = max(f32(total) / f32(max(lines, 1)), 1)
    if period <= 1.0001 && crt.beam != .SMOOTH { return }       // the smoothstep beam also weighs a picture with a line to every row (the mean of its weight is a half, not 1)
    beam: [CRT_BEAM_TABLE + 1]f32
    beam_d: f32 = -1
    for row in 0 ..< rows.count {
        at: f32 = f32(rows.first + row) + 0.5 - crt.scan_phase * period
        if crt.anti_alias {
            // a row covers the beam from at - 0.5 to at + 0.5: four samples of it, one table over the colour (the rows of one line differ, so one for every row)
            for k in 0 ..= CRT_AA_TABLE {
                size: f32 = max(crt.scan_min + (crt.scan_max - crt.scan_min) * f32(k) / CRT_AA_TABLE, 0.05)
                sum: f32
                for sample in 0 ..< 4 {
                    place: f32 = at - 0.5 + (f32(sample) + 0.5) * 0.25
                    middle: f32 = (math.floor(place / period) + 0.5) * period
                    sum += math.exp(-math.pow(abs(place - middle) / period / (0.35 * size), 2 * crt.scan_shape))
                }
                beam[k] = sum * 0.25
            }
            for plane in 0 ..< 3 {
                data: []f32 = workPlane(rows^, plane)
                for x in row * width ..< (row + 1) * width {
                    at_value: f32 = clamp(data[x], 0, 1) * CRT_AA_TABLE
                    k: int = min(int(at_value), CRT_AA_TABLE - 1)
                    data[x] *= beam[k] + (beam[k + 1] - beam[k]) * (at_value - f32(k))
                }
            }
            continue
        }
        line: f32 = math.floor(at / period)
        d: f32 = abs(at - (line + 0.5) * period) / period            // 0 at the middle of the scanline, 0.5 halfway to the next
        if crt.beam == .SMOOTH {
            // The engine renders the shader finer than the output and averages, so a row takes the mean of the weight over its own extent: the weight integrates to one half of a line for any beam
            // size up to a line, which keeps the brightness of the picture the same at every output size (at a line per row the mean of the whole line, no gaps and no peak)
            for k in 0 ..= CRT_AA_TABLE {
                size: f32 = max(crt.scan_min + (crt.scan_max - crt.scan_min) * math.pow(f32(k) / CRT_AA_TABLE, 1 / crt.scan_shape), 0.05)
                sum: f32
                for sample in 0 ..< CRT_SMOOTH_SAMPLES {
                    place: f32 = at - 0.5 + (f32(sample) + 0.5) / CRT_SMOOTH_SAMPLES
                    t: f32 = clamp(1 - 2 * abs(place - (math.floor(place / period) + 0.5) * period) / period / size, 0, 1)
                    sum += t * t * (3 - 2 * t) / size
                }
                beam[k] = sum / CRT_SMOOTH_SAMPLES
            }
            for plane in 0 ..< 3 {
                data: []f32 = workPlane(rows^, plane)
                for x in row * width ..< (row + 1) * width {
                    at_value: f32 = clamp(data[x], 0, 1) * CRT_AA_TABLE
                    k: int = min(int(at_value), CRT_AA_TABLE - 1)
                    data[x] *= beam[k] + (beam[k + 1] - beam[k]) * (at_value - f32(k))
                }
            }
            continue
        }
        if crt.fast {
            // the gain of a row depends only on the colour and on d: a table over the colour for every distinct d (the rows of a scanline repeat theirs)
            if d != beam_d {
                for k in 0 ..= CRT_BEAM_TABLE {
                    size: f32 = crt.scan_min + (crt.scan_max - crt.scan_min) * f32(k) / CRT_BEAM_TABLE
                    beam[k] = math.exp(-math.pow(d / (0.35 * max(size, 0.05)), 2 * crt.scan_shape))
                }
                beam_d = d
            }
            for plane in 0 ..< 3 {
                data: []f32 = workPlane(rows^, plane)
                for x in row * width ..< (row + 1) * width {
                    at_value: f32 = clamp(data[x], 0, 1) * CRT_BEAM_TABLE
                    k: int = min(int(at_value), CRT_BEAM_TABLE - 1)
                    data[x] *= beam[k] + (beam[k + 1] - beam[k]) * (at_value - f32(k))
                }
            }
            continue
        }
        for plane in 0 ..< 3 {
            data: []f32 = workPlane(rows^, plane)
            for x in row * width ..< (row + 1) * width {
                value: f32 = clamp(data[x], 0, 1)
                size: f32 = crt.scan_min + (crt.scan_max - crt.scan_min) * value
                data[x] *= math.exp(-math.pow(d / (0.35 * max(size, 0.05)), 2 * crt.scan_shape))
            }
        }
    }
}

// Where the screen point (u, v) (0 .. 1) takes its colour from: the glass is barrel shaped, the picture fills it
crtWarp :: proc(crt: Crt, u, v: f32) -> (su, sv: f32) {
    cx, cy: f32 = u * 2 - 1, v * 2 - 1
    sx: f32 = cx * (1 + cy * cy * crt.warp_x) / (1 + crt.warp_x)
    sy: f32 = cy * (1 + cx * cx * crt.warp_y) / (1 + crt.warp_y)
    return (sx + 1) * 0.5, (sy + 1) * 0.5
}

// The curvature of one plane: the scratch gets the plane taken from the warped places (bilinear), the result is stored by `passResolutionStore`
passCrtWarpCompute :: proc(whole: Rows, rows: ^Rows, crt: Crt, plane: int, total: int) {
    width, count: int = rows.width, whole.count
    data: []f32 = workPlane(whole, plane)
    for row in 0 ..< rows.count {
        v: f32 = (f32(rows.first + row) + 0.5) / f32(total)
        for x in 0 ..< width {
            su, sv := crtWarp(crt, (f32(x) + 0.5) / f32(width), v)
            fx, fy: f32 = clamp(su * f32(width) - 0.5, 0, f32(width - 1)), clamp(sv * f32(count) - 0.5, 0, f32(count - 1))
            x0, y0: int = int(fx), int(fy)
            x1, y1: int = min(x0 + 1, width - 1), min(y0 + 1, count - 1)
            ax, ay: f32 = fx - f32(x0), fy - f32(y0)
            top: f32 = data[y0 * width + x0] * (1 - ax) + data[y0 * width + x1] * ax
            bottom: f32 = data[y1 * width + x0] * (1 - ax) + data[y1 * width + x1] * ax
            rows.scratch[row * width + x] = top * (1 - ay) + bottom * ay
        }
    }
}

// The gain of the phosphor of colour `channel` (0 R, 1 G, 2 B) at the screen pixel (x, y)
// The gains of one picture row for every channel: the pattern repeats every 6 phosphor widths at most (two and three column masks both divide it), so one table of 48 pixels serves the
// whole row and the per pixel work is a table read instead of the switch with its divisions
CrtMaskRow :: struct {
    gain:   [48][3]f32,
    period: int,
    steps:  f32,                        // supersampled stripes: table entries a pixel advances (of 48 a period of three internal pixels); 0: the table repeats every `period` pixels
}

// The table entry of pixel x
crtMaskIndex :: #force_inline proc(m: CrtMaskRow, x: int) -> int {
    if m.steps == 0 { return x % m.period }
    at: f32 = f32(x) * m.steps
    return int(at - 48 * math.floor(at / 48)) % 48
}

CRT_INTERNAL_WIDTH :: 1920              // the width the NTSCRT engine draws the shader at before it averages down to the output (a flat grey shows it: the stripes of 960, 1280 and 1920 wide pictures follow it)

crtMaskRowMake :: proc(crt: Crt, y: int, width: int) -> CrtMaskRow {
    row: CrtMaskRow
    if crt.mask == .SUPER {
        // an output pixel covers `across` internal pixels of stripes of three; entry k is the mean over the pixel whose start is k / 16 internal pixels into a period
        across: f32 = f32(CRT_INTERNAL_WIDTH) / f32(max(width, 1))
        row.period, row.steps = 48, across * 16
        for k in 0 ..< 48 {
            start: f32 = f32(k) / 16
            for p in 0 ..< 3 { row.gain[k][p] = crt.mask_dark + (crt.mask_light - crt.mask_dark) * crtStripeShare(start, start + across, p) }
        }
        return row
    }
    row.period = 6 * max(crt.mask_size, 1)
    for x in 0 ..< row.period { for p in 0 ..< 3 { row.gain[x][p] = crtMaskGain(crt, x, y, p) } }
    return row
}

// The share of [a, b) (internal pixels) that stripe `channel` of the repeating red, green, blue covers
crtStripeShare :: proc(a, b: f32, channel: int) -> f32 {
    below :: proc(t: f32, channel: int) -> f32 {          // the length of the stripe before t
        whole: f32 = math.floor(t / 3)
        return whole + clamp(t - 3 * whole - f32(channel), 0, 1)
    }
    return (below(b, channel) - below(a, channel)) / (b - a)
}

crtMaskGain :: proc(crt: Crt, x, y, channel: int) -> f32 {
    size: int = max(crt.mask_size, 1)
    column: int = x / size
    switch crt.mask {
    case .NONE: return 1
    case .ALTERNATE: return crt.mask_light if (channel == 0 && column % 2 == 0) || (channel == 2 && column % 2 == 1) else crt.mask_dark
    case .PAIR: return crt.mask_light if (column % 2 == 0) == (channel != 1) else crt.mask_dark
    case .SUPER: return 1
    case .COUPLED_PAIR: return crt.triad[3 * (column % 2) + channel]
    case .COUPLED: return crt.triad[3 * (column % 3) + channel]
    case .GRILLE:
    case .SLOT:
        cell: int = y / (4 * size)
        if y % (4 * size) >= 3 * size { return crt.mask_dark }          // the gap between two slots
        column += (cell & 1) * 2
    case .DOTS:
        column += ((y / size) & 1) * 2
    }
    return crt.mask_light if column % 3 == channel else crt.mask_dark
}

BLOOM_BLOCK :: 8

// The gaussian of the eight pixels x0 .. x0 + 7 at once (the neighbourhood must lie inside the row: x0 >= radius and x0 + 8 + radius <= width); the loads are unaligned
@(private="file")
bloomBlur8 :: #force_inline proc(data: []f32, weights: ^[33]f32, radius, x0: int) -> [BLOOM_BLOCK]f32 {
    Lanes :: #simd[BLOOM_BLOCK]f32
    load :: #force_inline proc(p: ^f32) -> Lanes { return intrinsics.unaligned_load((^Lanes)(p)) }
    acc: Lanes = load(&data[x0]) * weights[radius]
    for k in 1 ..= radius { acc += (load(&data[x0 - k]) + load(&data[x0 + k])) * weights[radius + k] }
    return transmute([BLOOM_BLOCK]f32)acc
}

// The gaussian (symmetric weights, `weights[radius]` the middle) of a row at x; the edges repeat the outermost pixel
@(private="file")
bloomBlur :: #force_inline proc(data: []f32, weights: ^[33]f32, radius, x, width: int) -> f32 {
    sum: f32 = weights[radius] * data[x]
    if x >= radius && x + radius < width {
        for k in 1 ..= radius { sum += weights[radius + k] * (data[x - k] + data[x + k]) }
    } else {
        for k in 1 ..= radius { sum += weights[radius + k] * (data[max(x - k, 0)] + data[min(x + k, width - 1)]) }
    }
    return sum
}

// Bloom of one row, the idea of crt-royale's bright pass: the mask and the boost amplify the lit phosphors, past white where a screen clips them. A share of the light of every pixel is
// spread over its neighbours with a gaussian, the share growing with how much the pixel would clip (`ratio`: zero while the pixel and the light its neighbours spill on it stay below white,
// one where it is far above): the energy is kept and a bright area loses the fringe of the mask. `bloom` is the share of the pixel's light that is assumed to count when deciding (0.8 in
// the shader; 0 is off). The planes get the light minus its blurred share plus the blur of the shares; `rows.scratch` holds the shares of one row.
@(private="file")
passCrtBloomRow :: proc(rows: ^Rows, crt: Crt, row, at, total: int) {
    width: int = rows.width
    v: f32 = (f32(at) + 0.5) / f32(total) * 2 - 1
    radius: int = clamp(int(math.ceil(3 * crt.bloom_sigma)), 1, 16)
    weights: [33]f32
    sum: f32
    for k in -radius ..= radius {
        w: f32 = math.exp(-0.5 * f32(k * k) / (crt.bloom_sigma * crt.bloom_sigma))
        weights[k + radius] = w
        sum += w
    }
    for k in 0 ..= 2 * radius { weights[k] /= sum }
    centre: f32 = weights[radius]
    shares: []f32 = rows.scratch[row * width:(row + 1) * width]
    planes: [3][]f32 = {rows.y, rows.i, rows.q}
    mask: CrtMaskRow = crtMaskRowMake(crt, at, width)
    for p in 0 ..< 3 {
        data: []f32 = planes[p][row * width:(row + 1) * width]
        phase: int = 0
        for x in 0 ..< width {
            round_edge: f32 = 1
            if crt.curvature {
                u: f32 = (f32(x) + 0.5) / f32(width) * 2 - 1
                qx, qy: f32 = max(abs(u) - (1 - crt.corner_size), 0), max(abs(v) - (1 - crt.corner_size), 0)
                round_edge = clamp((crt.corner_size - math.sqrt(qx * qx + qy * qy)) * crt.corner_smooth, 0, 1)
            }
            data[x] = data[x] * mask.gain[phase][p] * crt.boost * round_edge
            phase = crtMaskIndex(mask, x + 1)
        }
        // Blocks of pixels: most of a picture stays below white, and a block whose neighbourhood cannot reach it (the light of the pixel plus the brightest light within the blur radius, times the
        // bloom, stays below white: the spill is a weighted mean of that light, so ratio is 0) needs no blur at all
        for x0 := 0; x0 < width; x0 += BLOOM_BLOCK {
            x1: int = min(x0 + BLOOM_BLOCK, width)
            reach: f32
            for k in max(x0 - radius, 0) ..< min(x1 + radius, width) { reach = max(reach, data[k]) }
            inside: bool = x1 - x0 == BLOOM_BLOCK && x0 >= radius && x1 + radius <= width
            blurs: [BLOOM_BLOCK]f32
            if inside && crt.bloom * 2 * reach > 1 {
                // the whole block at once: the same arithmetic as the scalar path below, with the pixels that need nothing (dark, or no bloom reaching white) selected out
                Lanes :: #simd[BLOOM_BLOCK]f32
                blurred: Lanes = transmute(Lanes)bloomBlur8(data, &weights, radius, x0)
                light: Lanes = intrinsics.unaligned_load((^Lanes)(&data[x0]))
                bloom: Lanes = crt.bloom
                spill: Lanes = bloom * simd.max(blurred - centre * light, Lanes(0))
                ratio: Lanes = simd.clamp(((Lanes(1) - spill) / (bloom * light) - Lanes(1)) * (1 / (centre - 1)), Lanes(0), Lanes(1))
                live: Lanes = simd.select(simd.lanes_gt(light, Lanes(1e-6)) & simd.lanes_gt(bloom * (light + Lanes(reach)), Lanes(1)), Lanes(1), Lanes(0))
                out: [BLOOM_BLOCK]f32 = transmute([BLOOM_BLOCK]f32)(light * ratio * live)
                for x in x0 ..< x1 { shares[x] = out[x - x0] }
                continue
            }
            inside = false
            for x in x0 ..< x1 {
                light: f32 = data[x]
                shares[x] = 0
                if crt.bloom * (light + reach) <= 1 || light <= 1e-6 { continue }
                blurred: f32 = blurs[x - x0] if inside else bloomBlur(data, &weights, radius, x, width)
                spill: f32 = crt.bloom * max(blurred - centre * light, 0)          // what the neighbours are expected to put on this pixel
                ratio: f32 = clamp(((1 - spill) / (crt.bloom * light) - 1) / (centre - 1), 0, 1)
                shares[x] = light * ratio
            }
        }
        for x0 := 0; x0 < width; x0 += BLOOM_BLOCK {
            x1: int = min(x0 + BLOOM_BLOCK, width)
            active: bool
            for k in max(x0 - radius, 0) ..< min(x1 + radius, width) { if shares[k] != 0 { active = true; break } }
            if !active {                                                             // nothing is spread into this block, nothing leaves it
                for x in x0 ..< x1 { data[x] = min(data[x], 1) }
                continue
            }
            if x1 - x0 == BLOOM_BLOCK && x0 >= radius && x1 + radius <= width {
                added: [BLOOM_BLOCK]f32 = bloomBlur8(shares, &weights, radius, x0)
                for x in x0 ..< x1 { data[x] = min(data[x] - shares[x] + added[x - x0], 1) }
            } else {
                for x in x0 ..< x1 { data[x] = min(data[x] - shares[x] + bloomBlur(shares, &weights, radius, x, width), 1) }
            }
        }
    }
}

// With a late glow the mask, the boost and the bloom are applied before it, in their own stage (the planes stay in linear light)
passCrtMask :: proc(rows: ^Rows, crt: Crt, total: int) {
    width: int = rows.width
    for row in 0 ..< rows.count {
        at: int = rows.first + row
        if crt.bloom > 0 && crt.bloom_sigma > 0 {
            passCrtBloomRow(rows, crt, row, at, total)
            continue
        }
        v: f32 = (f32(at) + 0.5) / f32(total) * 2 - 1
        planes: [3][]f32 = {rows.y, rows.i, rows.q}
        mask: CrtMaskRow = crtMaskRowMake(crt, at, width)
        phase: int = 0
        for x in 0 ..< width {
            round_edge: f32 = 1
            if crt.curvature {
                u: f32 = (f32(x) + 0.5) / f32(width) * 2 - 1
                qx, qy: f32 = max(abs(u) - (1 - crt.corner_size), 0), max(abs(v) - (1 - crt.corner_size), 0)
                round_edge = clamp((crt.corner_size - math.sqrt(qx * qx + qy * qy)) * crt.corner_smooth, 0, 1)
            }
            for p in 0 ..< 3 { planes[p][row * width + x] *= mask.gain[phase][p] * crt.boost * round_edge }
            phase = crtMaskIndex(mask, x + 1)
        }
    }
}

// The mask, the gain, the corners, the noise and the display gamma; back to YIQ
passCrtFinish :: proc(ctx: ^Context, rows: ^Rows, crt: Crt, total: int) {
    width: int = rows.width
    inverse_gamma: f32 = 1 / crt.output_gamma
    power: CrtPower
    if crt.fast { crtPowerMake(&power, inverse_gamma) }
    for row in 0 ..< rows.count {
        at: int = rows.first + row
        rng: Rng = RngMix(RngForPass(ctx, .CRT), u64(at))
        late: bool = crt.glow_late && crt.glow > 0 && crt.glow_radius > 0       // the mask stage already ran
        bloom: bool = crt.bloom > 0 && crt.bloom_sigma > 0
        if bloom && !late { passCrtBloomRow(rows, crt, row, at, total) }
        masked: bool = bloom || late
        v: f32 = (f32(at) + 0.5) / f32(total) * 2 - 1
        mask: CrtMaskRow = crtMaskRowMake(crt, at, width)
        phase: int = 0
        for x in 0 ..< width {
            k: int = row * width + x
            c: [3]f32 = {rows.y[k], rows.i[k], rows.q[k]}
            round_edge: f32 = 1
            if crt.curvature && !masked {
                u: f32 = (f32(x) + 0.5) / f32(width) * 2 - 1
                qx, qy: f32 = max(abs(u) - (1 - crt.corner_size), 0), max(abs(v) - (1 - crt.corner_size), 0)
                round_edge = clamp((crt.corner_size - math.sqrt(qx * qx + qy * qy)) * crt.corner_smooth, 0, 1)
            }
            for p in 0 ..< 3 {
                if !masked { c[p] *= mask.gain[phase][p] * crt.boost * round_edge }
                c[p] = crtPower(&power, c[p]) if crt.fast else math.pow(max(c[p], 0), inverse_gamma)
                if crt.noise > 0 { c[p] += crt.noise * (RngFloat(&rng) - 0.5) }
                c[p] = clamp(c[p], 0, 1)
            }
            rows.y[k], rows.i[k], rows.q[k] = RgbToYiq(c[0], c[1], c[2])
            phase = crtMaskIndex(mask, x + 1)
        }
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(private="file")
crtRows :: proc(storage: []f32, width, count: int) -> Rows {
    plane: int = width * count
    return {width = width, count = count, y = storage[0:plane], i = storage[plane:2 * plane], q = storage[2 * plane:3 * plane], scratch = storage[3 * plane:4 * plane]}
}

@(test)
test_the_scanlines_leave_the_middle_of_a_line_and_darken_between_lines :: proc(t: ^testing.T) {
    width, count :: 2, 8
    storage: [4 * width * count]f32
    rows: Rows = crtRows(storage[:], width, count)
    for k in 0 ..< width * count { rows.y[k], rows.i[k], rows.q[k] = 0.5, 0.5, 0.5 }
    crt: Crt = SettingsDefault().crt
    passCrtScanlines(&rows, crt, 2, count)                                      // two scanlines of four rows
    middle, edge: f32 = rows.y[1 * width], rows.y[3 * width]                    // rows 1 and 3 of the first scanline: near the middle and at its edge
    testing.expect(t, middle > edge, "the rows at the middle of a line are brighter than those at its edge")
    for k in 0 ..< width * count { rows.y[k] = 0.5 }
    passCrtScanlines(&rows, crt, count, count)                                  // a line to every row: no scanlines
    testing.expect_value(t, rows.y[0], f32(0.5))
    testing.expect_value(t, rows.y[3 * width], f32(0.5))
}

@(test)
test_the_phosphor_masks_light_one_colour_at_a_time_and_the_glow_spreads_light :: proc(t: ^testing.T) {
    crt: Crt = SettingsDefault().crt
    crt.mask, crt.mask_size, crt.mask_dark, crt.mask_light = .GRILLE, 1, 0.5, 1.5
    testing.expect_value(t, crtMaskGain(crt, 0, 0, 0), f32(1.5))
    testing.expect_value(t, crtMaskGain(crt, 0, 0, 1), f32(0.5))
    testing.expect_value(t, crtMaskGain(crt, 1, 0, 1), f32(1.5))
    testing.expect_value(t, crtMaskGain(crt, 3, 0, 0), f32(1.5))
    crt.mask = .NONE
    testing.expect_value(t, crtMaskGain(crt, 1, 1, 1), f32(1))

    width, count :: 16, 16
    storage: [4 * width * count]f32
    rows: Rows = crtRows(storage[:], width, count)
    rows.y[8 * width + 8] = 1
    crt.glow, crt.glow_radius = 0.5, 0.1
    passCrtGlowColumns(&rows, crt, 0)
    whole: Rows = rows
    passCrtGlowRows(whole, &rows, crt, 0)
    testing.expect(t, rows.y[8 * width + 8] > 1 && rows.y[8 * width + 9] > 0 && rows.y[9 * width + 8] > 0, "the light bleeds into the neighbors, along both directions")
}

@(test)
test_the_glass_bends_the_picture_keeps_the_middle_and_the_corners :: proc(t: ^testing.T) {
    crt: Crt = SettingsDefault().crt
    crt.curvature, crt.warp_x, crt.warp_y = true, 0.1, 0.1
    su, sv := crtWarp(crt, 0.5, 0.5)
    testing.expect_value(t, su, f32(0.5))
    testing.expect_value(t, sv, f32(0.5))
    cu, cv := crtWarp(crt, 1, 1)                                                // the corner of the screen shows the corner of the picture
    testing.expect(t, abs(cu - 1) < 1e-5 && abs(cv - 1) < 1e-5, "the picture fills the glass")
    eu, _ := crtWarp(crt, 1, 0.5)                                               // the middle of an edge shows a place inside of the picture
    testing.expect(t, eu < 0.99, "the edges of the picture bulge out of the glass at their middle")
}

@(test)
test_a_crt_round_trip_with_everything_neutral_keeps_the_colour :: proc(t: ^testing.T) {
    width, count :: 4, 4
    storage: [4 * width * count]f32
    rows: Rows = crtRows(storage[:], width, count)
    for k in 0 ..< width * count { rows.y[k], rows.i[k], rows.q[k] = RgbToYiq(0.25, 0.5, 0.75) }
    crt: Crt = SettingsDefault().crt
    crt.enabled, crt.boost, crt.output_gamma, crt.input_gamma, crt.noise, crt.glow, crt.mask = true, 1, 2.4, 2.4, 0, 0, .NONE
    ctx: Context = {}
    passCrtLinear(&rows, crt)
    passCrtFinish(&ctx, &rows, crt, count)
    r, g, b := YiqToRgb(rows.y[5], rows.i[5], rows.q[5])
    testing.expectf(t, abs(r - 0.25) < 1e-3 && abs(g - 0.5) < 1e-3 && abs(b - 0.75) < 1e-3, "gamma in and out of the same value is the identity: %v %v %v", r, g, b)
}

@(test)
test_one_field_halves_the_automatic_scanlines :: proc(t: ^testing.T) {
    crt: Crt
    res: Resolution
    testing.expect_value(t, crtLines(crt, res, 64, 480), 480)
    testing.expect_value(t, crtLines(crt, res, 64, 480, true), 240)
    crt.lines = 100
    testing.expect_value(t, crtLines(crt, res, 64, 480, true), 100)         // a number the user set is kept
}

@(test)
test_the_tiled_glow_is_the_plain_sum_of_the_taps :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    width, count :: 300, 20                                 // not a multiple of the tile
    storage: []f32 = make([]f32, 4 * width * count)
    rows: Rows = {width = width, count = count, y = storage[0:width * count], i = storage[width * count:2 * width * count], q = storage[2 * width * count:3 * width * count], scratch = storage[3 * width * count:]}
    state: u32 = 5
    for k in 0 ..< width * count {
        state = state * 1664525 + 1013904223
        rows.y[k] = f32(state >> 8) / f32(1 << 24)
    }
    crt: Crt
    crt.glow, crt.glow_radius = 0.5, 0.03
    original: []f32 = make([]f32, width * count)
    copy(original, rows.y)
    // the plain loops: every output a sum over the taps, in the order of the taps
    weights: [2 * CRT_GLOW_RADIUS_MAX + 1]f32
    radius: int = glowKernel(crt.glow_radius * f32(width), &weights)
    horizontal: []f32 = make([]f32, width * count)
    for row in 0 ..< count { for x in 0 ..< width {
        sum: f32
        for k in -radius ..= radius { sum += original[row * width + clamp(x + k, 0, width - 1)] * weights[k + radius] }
        horizontal[row * width + x] = sum
    } }
    expected: []f32 = make([]f32, width * count)
    for row in 0 ..< count { for x in 0 ..< width {
        sum: f32
        for k in -radius ..= radius { sum += horizontal[clamp(row + k, 0, count - 1) * width + x] * weights[k + radius] }
        expected[row * width + x] = original[row * width + x] + crt.glow * sum
    } }
    passCrtGlowColumns(&rows, crt, 0)
    passCrtGlowRows(rows, &rows, crt, 0)
    same: bool = true
    for k in 0 ..< width * count { same = same && rows.y[k] == expected[k] }
    testing.expect(t, same, "the tiled glow gives the numbers of the plain loops, bit for bit")
}

@(test)
test_the_fast_curves_stay_within_a_level_of_the_exact_picture :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    width, count :: 64, 24
    exact, fast: [3][]f32
    for variant in 0 ..< 2 {
        storage: []f32 = make([]f32, 4 * width * count)
        rows: Rows = crtRows(storage, width, count)
        state: u32 = 21
        for k in 0 ..< width * count {
            state = state * 1664525 + 1013904223
            v: f32 = f32(state >> 8) / f32(1 << 24)
            rows.y[k], rows.i[k], rows.q[k] = v, 0.3 * (v - 0.5), 0.2 * (0.5 - v)
        }
        crt: Crt = SettingsDefault().crt
        crt.fast, crt.noise, crt.glow = variant == 1, 0, 0
        ctx: Context = {}
        passCrtLinear(&rows, crt)
        passCrtScanlines(&rows, crt, 6, count)
        passCrtFinish(&ctx, &rows, crt, count)
        planes: [3][]f32 = {make([]f32, width * count), make([]f32, width * count), make([]f32, width * count)}
        copy(planes[0], rows.y); copy(planes[1], rows.i); copy(planes[2], rows.q)
        if variant == 0 { exact = planes } else { fast = planes }
    }
    worst: f32
    for p in 0 ..< 3 { for k in 0 ..< width * count { worst = max(worst, abs(exact[p][k] - fast[p][k])) } }
    testing.expectf(t, worst < 1.0 / 255, "the fast curves differ by %v", worst)
}

@(test)
test_the_fast_glow_is_close_to_the_gaussian_and_a_band_to_the_whole :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    width, count :: 150, 90
    crt: Crt = SettingsDefault().crt
    crt.glow, crt.glow_radius = 0.5, 0.04
    results: [3][]f32
    for variant in 0 ..< 3 {                                    // the Gaussian, the fast glow, the fast glow in two bands
        storage: []f32 = make([]f32, 4 * width * count)
        rows: Rows = crtRows(storage, width, count)
        for r in 0 ..< count { for x in 0 ..< width {
            blob: f32 = math.exp(-(f32((x - 60) * (x - 60) + (r - 40) * (r - 40))) / 900) + 0.6 * math.exp(-(f32((x - 130) * (x - 130) + (r - 80) * (r - 80))) / 400)
            rows.y[r * width + x] = blob
        } }
        crt.fast_glow = variant > 0
        passCrtGlowColumns(&rows, crt, 0)
        whole: Rows = rows
        if variant < 2 {
            passCrtGlowRows(whole, &rows, crt, 0)
        } else {
            for band in 0 ..< 2 {
                part: Rows = RowsBand(whole, band * 37, 37 if band == 0 else 53)
                passCrtGlowRows(whole, &part, crt, 0)
            }
        }
        results[variant] = make([]f32, width * count)
        copy(results[variant], rows.y)
    }
    near, split: f32
    for k in 0 ..< width * count {
        near = max(near, abs(results[0][k] - results[1][k]))
        split = max(split, abs(results[1][k] - results[2][k]))
    }
    testing.expectf(t, near < 0.03, "the fast glow differs from the Gaussian by %v", near)
    testing.expectf(t, split < 1e-4, "two bands differ from one by %v", split)
}

@(test)
test_a_glow_wider_than_the_taps_falls_off_with_the_distance_past_them :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    width, count :: 400, 9
    storage: []f32 = make([]f32, 4 * width * count)
    rows: Rows = crtRows(storage, width, count)
    rows.y[4 * width + 200] = 64                                         // a lone point: the far tail is a few millionths of it, which the sums of the fast glow (units of 2^-20) keep
    crt: Crt = SettingsDefault().crt
    crt.glow, crt.glow_radius = 1, 0.08                                   // sigma 32: 3 sigma is 96 samples, past the 64 of the taps
    testing.expect(t, glowFast(crt, 0.08 * width), "the box blurs take over")
    passCrtGlowColumns(&rows, crt, 0)
    whole: Rows = rows
    passCrtGlowRows(whole, &rows, crt, 0)
    near, middle, far: f32 = rows.y[4 * width + 200 + 8], rows.y[4 * width + 200 + 64], rows.y[4 * width + 200 + 90]
    testing.expectf(t, near > middle && middle > far && far > 0, "falls off with the distance past the taps too: %v %v %v", near, middle, far)
}

@(test)
test_anti_aliased_lines_keep_a_beam_thinner_than_a_row_that_the_middle_of_a_row_misses :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    width, count :: 4, 90
    crt: Crt = SettingsDefault().crt
    crt.scan_min, crt.scan_max, crt.scan_shape = 0.08, 0.08, 3                 // a beam much thinner than a row: its value at the middle of a row says nothing of the row
    brightest: [2]f32
    for variant in 0 ..< 2 {
        storage: []f32 = make([]f32, 4 * width * count)
        rows: Rows = crtRows(storage, width, count)
        for k in 0 ..< width * count { rows.y[k] = 0.6 }
        crt.anti_alias = variant == 1
        passCrtScanlines(&rows, crt, 20, count)                                   // 4.5 rows to a line
        // the light a line gets over its rows: the dimmest line against the others
        sums: [20]f32
        for r in 0 ..< count { sums[int(f32(r) / 4.5)] += rows.y[r * width] }
        dimmest: f32 = 1e9
        for line in 0 ..< 20 { dimmest = min(dimmest, sums[line]) }
        brightest[variant] = dimmest
    }
    testing.expectf(t, brightest[1] > brightest[0], "the dimmest line has %v with anti-aliasing, %v without", brightest[1], brightest[0])
}

@(test)
test_the_two_line_beam_lets_a_bright_line_bleed_into_the_gap_and_bands_agree_with_the_whole :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    width, count, lines :: 4, 32, 8                  // a line is four rows; the line 3 (rows 12 .. 15) is bright, the others dark
    crt: Crt = SettingsDefault().crt
    storage: []f32 = make([]f32, 4 * width * count)
    whole: Rows = WorkspaceRows(&{}, 0, 0)
    workspace: Workspace = WorkspaceMake(storage, width, count)
    for row in 0 ..< count { for x in 0 ..< width { workspace.y[row * width + x] = 1 if row / 4 == 3 else 0 } }
    whole = WorkspaceRows(&workspace, 0, count)
    passCrtScanlinesTwoLines(whole, &whole, crt, lines, 0)
    result: []f32 = make([]f32, width * count)
    copy(result, workspace.scratch)
    middle, edge, gap, far: f32 = result[13 * width], result[12 * width], result[16 * width], result[24 * width]
    testing.expectf(t, middle > 0.9, "the middle of the bright line is lit: %v", middle)
    testing.expectf(t, edge > 0 && edge < middle, "the edge of the line is dimmer: %v", edge)
    testing.expectf(t, gap > 0 && gap < edge, "the light reaches into the gap below the bright line: %v", gap)
    testing.expectf(t, far == 0, "a dark line stays dark: %v", far)
    // a band reads the rows of the others: the same rows as the whole
    for from in ([]int{0, 10, 21}) {
        to: int = min(from + 11, count)
        band: Rows = RowsBand(whole, from, to - from)
        passCrtScanlinesTwoLines(whole, &band, crt, lines, 0)
        for row in from ..< to { for x in 0 ..< width { testing.expect(t, workspace.scratch[row * width + x] == result[row * width + x], "a band gives the rows of the whole") } }
    }
}

@(test)
test_the_beam_position_moves_the_middle_of_a_scanline :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    width, count :: 4, 16                           // four lines of four rows
    crt: Crt = SettingsDefault().crt
    rows_of :: proc(crt: Crt, width, count: int) -> [4]f32 {
        storage: []f32 = make([]f32, 4 * width * count)
        workspace: Workspace = WorkspaceMake(storage, width, count)
        for k in 0 ..< width * count { workspace.y[k] = 0.5 }
        rows: Rows = WorkspaceRows(&workspace, 0, count)
        passCrtScanlines(&rows, crt, 4, count)
        return {workspace.y[4 * width], workspace.y[5 * width], workspace.y[6 * width], workspace.y[7 * width]}
    }
    centred: [4]f32 = rows_of(crt, width, count)
    testing.expect(t, abs(centred[0] - centred[3]) < 1e-5 && abs(centred[1] - centred[2]) < 1e-5 && centred[1] > centred[0], "by default the beam is between two rows: the profile is symmetric")
    crt.scan_phase = 0.125                          // half a row of four
    moved: [4]f32 = rows_of(crt, width, count)
    testing.expect(t, abs(moved[1] - moved[3]) < 1e-5 && moved[2] > moved[1] && moved[2] > moved[0], "a position of 0.125 puts the middle of the beam on the third row")
}

@(test)
test_the_coupled_triad_gives_every_channel_of_every_column_its_own_gain :: proc(t: ^testing.T) {
    crt: Crt = SettingsDefault().crt
    crt.mask, crt.mask_size = .COUPLED, 1
    for k in 0 ..< 9 { crt.triad[k] = f32(k + 1) }
    testing.expect_value(t, crtMaskGain(crt, 0, 0, 0), f32(1))       // column of the red phosphor, red channel
    testing.expect_value(t, crtMaskGain(crt, 0, 0, 2), f32(3))
    testing.expect_value(t, crtMaskGain(crt, 1, 5, 1), f32(5))       // green column, green channel (rows do not matter)
    testing.expect_value(t, crtMaskGain(crt, 5, 0, 0), f32(7))       // x = 5 is a blue column
    crt.mask_size = 2
    testing.expect_value(t, crtMaskGain(crt, 3, 0, 1), f32(5))       // phosphors two pixels wide: x = 3 is the second column
}

@(test)
test_the_pair_mask_alternates_magenta_and_green_every_pixel :: proc(t: ^testing.T) {
    crt: Crt = SettingsDefault().crt
    crt.mask, crt.mask_light, crt.mask_dark, crt.mask_size = .PAIR, 2, 0.5, 1
    testing.expect_value(t, crtMaskGain(crt, 0, 0, 0), f32(2))       // even pixel: red and blue lit
    testing.expect_value(t, crtMaskGain(crt, 0, 0, 1), f32(0.5))
    testing.expect_value(t, crtMaskGain(crt, 0, 0, 2), f32(2))
    testing.expect_value(t, crtMaskGain(crt, 1, 0, 1), f32(2))       // odd pixel: green lit
    testing.expect_value(t, crtMaskGain(crt, 1, 0, 0), f32(0.5))
}

@(test)
test_the_bloom_spreads_the_light_of_a_pixel_that_would_clip_and_keeps_its_energy :: proc(t: ^testing.T) {
    width, count :: 31, 1
    crt: Crt = SettingsDefault().crt
    crt.enabled, crt.boost, crt.output_gamma, crt.input_gamma, crt.noise, crt.glow, crt.mask = true, 3, 1, 1, 0, 0, .NONE
    total :: proc(crt: Crt, level: f32) -> (sum: f32, middle: f32, side: f32) {
        storage: [4 * width * count]f32
        rows: Rows = crtRows(storage[:], width, count)
        for k in 0 ..< width * count { rows.y[k], rows.i[k], rows.q[k] = RgbToYiq(0, 0, 0) }
        rows.y[15], rows.i[15], rows.q[15] = RgbToYiq(level, level, level)
        ctx: Context = {}
        passCrtFinish(&ctx, &rows, crt, count)
        for x in 0 ..< width { r, _, _ := YiqToRgb(rows.y[x], rows.i[x], rows.q[x]); sum += r }
        r, _, _ := YiqToRgb(rows.y[15], rows.i[15], rows.q[15])
        s, _, _ := YiqToRgb(rows.y[17], rows.i[17], rows.q[17])
        return sum, r, s
    }
    clipped, centre, _ := total(crt, 0.5)
    testing.expectf(t, abs(clipped - 1) < 1e-3 && abs(centre - 1) < 1e-3, "without bloom the 1.5 of light clips to 1: %v %v", clipped, centre)
    crt.bloom, crt.bloom_sigma = 2, 1.5        // counts the whole light of the pixel twice: it blurs enough for nothing to clip
    spread, centre2, side := total(crt, 0.5)
    testing.expectf(t, abs(spread - 1.5) < 5e-3, "with bloom the light is spread, none is lost: %v", spread)
    testing.expectf(t, centre2 <= 1.001 && side > 0.05, "the neighbours carry what the pixel could not show: %v %v", centre2, side)
    dim, _, dim_side := total(crt, 0.1)     // 0.3 of light stays below white: nothing is spread
    testing.expectf(t, abs(dim - 0.3) < 1e-3 && dim_side < 1e-3, "a pixel that does not clip stays as it is: %v %v", dim, dim_side)
}

@(test)
test_the_source_columns_make_a_soft_spot_of_a_pixel_and_keep_a_flat_picture :: proc(t: ^testing.T) {
    width, columns :: 32, 8                                 // the picture is the source enlarged by 4
    storage: [4 * width]f32
    rows: Rows = crtRows(storage[:], width, 1)
    crt: Crt
    for x in 0 ..< width {
        rows.y[x], rows.i[x], rows.q[x] = 0.5, 0.25, 0.75                // flat: stays flat (the weights add up to one)
    }
    passCrtColumns(&rows, crt, columns)
    for x in 0 ..< width { testing.expectf(t, abs(rows.y[x] - 0.5) < 1e-5 && abs(rows.q[x] - 0.75) < 1e-5, "x %d: %v %v", x, rows.y[x], rows.q[x]) }
    for x in 0 ..< width { rows.y[x] = 1 if x / 4 == 3 else 0 }       // one source pixel (columns 12 .. 15)
    passCrtColumns(&rows, crt, columns)
    testing.expect(t, rows.y[10] > 0.01 && rows.y[17] > 0.01, "the spot is wider than the pixel")
    testing.expect(t, rows.y[14] > rows.y[10] && rows.y[14] > rows.y[17], "and brightest in its middle")
    testing.expect_value(t, crtColumns(Crt{}, Resolution{}, 1280, 960), 1280)
    testing.expect_value(t, crtColumns(Crt{columns = 320}, Resolution{}, 1280, 960), 320)
    testing.expect_value(t, crtColumns(Crt{}, Resolution{enabled = true, width = 128}, 1280, 960), 128)
}

@(test)
test_the_supersampled_stripes_average_the_internal_pixels_a_pixel_covers :: proc(t: ^testing.T) {
    testing.expect_value(t, crtStripeShare(0, 1, 0), f32(1))                     // one internal pixel: the stripe itself
    testing.expect_value(t, crtStripeShare(0, 1, 1), f32(0))
    testing.expect(t, abs(crtStripeShare(0, 3, 2) - 1.0 / 3) < 1e-6, "a whole period: a third for every stripe")
    testing.expect(t, abs(crtStripeShare(0, 1.5, 0) - 2.0 / 3) < 1e-6, "one and a half internal pixels")
    crt: Crt
    crt.mask, crt.mask_dark, crt.mask_light = .SUPER, 0.5, 1.5
    flat: CrtMaskRow = crtMaskRowMake(crt, 0, 640)                                // three internal pixels a pixel: the same gain everywhere
    for k in 0 ..< 48 { testing.expectf(t, abs(flat.gain[k][0] - 0.8333333) < 1e-4, "entry %d: %v", k, flat.gain[k][0]) }
    wide: CrtMaskRow = crtMaskRowMake(crt, 0, 1920)                               // one internal pixel a pixel: red lit on every third
    testing.expect(t, wide.gain[crtMaskIndex(wide, 0)][0] > wide.gain[crtMaskIndex(wide, 1)][0], "red is lit on the first pixel of three")
    testing.expect_value(t, crtMaskIndex(wide, 3), crtMaskIndex(wide, 0))
}

@(test)
test_a_line_to_a_row_is_as_bright_at_any_height :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    crt: Crt = SettingsDefault().crt
    width :: 2
    level: [2]f32
    for count, k in ([2]int{426, 1706}) {
        storage: []f32 = make([]f32, 4 * width * count)
        workspace: Workspace = WorkspaceMake(storage, width, count)
        for &value in workspace.y { value = 0.5 }
        whole: Rows = WorkspaceRows(&workspace, 0, count)
        passCrtScanlinesTwoLines(whole, &whole, crt, count, 0)
        level[k] = workspace.scratch[count / 2 * width]
    }
    testing.expectf(t, abs(level[0] - level[1]) < 0.02 * level[0], "a short and a tall picture: %v and %v", level[0], level[1])
}

