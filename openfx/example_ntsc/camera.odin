package ntsc

// The camera that took the picture: the capture half of the Digital video stage of NTSCRT (there a small video codec run for real, with a camera in front of it; the compression half is a separate
// stage, see compression.odin when it exists). It comes first in the chain, before the signal is made. The knobs have the ids and meaning of NTSCRT's, the arithmetic is that of its source (see below):
//   - sensor noise: grain that changes every frame, much stronger in the colour than in the brightness; low-light noise grows it in dark parts (the camera turns up its gain); noise reduction
//     smooths it away again and with it fine detail
//   - vertical smear: light from a very bright spot leaks into its whole column as a CCD is read out
//   - white balance, tint, saturation: gains of the colour channels and of the chroma
//   - CCD response: the tone of a camcorder: more gain and a soft knee that rolls the highlights off before they clip
//   - sharpening: the detail circuit, bright and dark halos at edges, `halo` pixels wide (a box blur both ways)
// The sensor is in sensor.odin; the aliasing of NTSCRT is in resolution.odin (it needs the capture resolution).

import "core:math"
import "core:testing"

// What becomes of an interlaced camera's two fields (the lines of a frame taken a moment apart); the earlier field comes from the frame before
CameraFields :: enum { PROGRESSIVE, ONE_FIELD, WOVEN, BLENDED }

// The picture of an interlaced camera from the planes of two frames (each already through the sensor, as NTSCRT senses a frame and then puts the fields together): the odd lines come
// from `earlier`, the even ones from `now`; Blended mixes every line 1-2-1 with the lines beside it (the top and bottom line count twice). The result goes to `out`.
CameraWeave :: proc(now, earlier, out: []f32, width, height: int, fields: CameraFields) {
    assert(fields == .WOVEN || fields == .BLENDED)
    line :: proc(now, earlier: []f32, width, y: int) -> []f32 {
        return earlier[y * width:(y + 1) * width] if y % 2 == 1 else now[y * width:(y + 1) * width]
    }
    for y in 0 ..< height {
        row: []f32 = out[y * width:(y + 1) * width]
        if fields == .WOVEN {
            copy(row, line(now, earlier, width, y))
            continue
        }
        above, here, below: []f32 = line(now, earlier, width, max(y - 1, 0)), line(now, earlier, width, y), line(now, earlier, width, min(y + 1, height - 1))
        for x in 0 ..< width { row[x] = (above[x] + 2 * here[x] + below[x]) * 0.25 }
    }
}

Camera :: struct {
    enabled: bool,
    noise, low_light, reduction: f32,   // 0 .. 1
    smear: f32,                         // 0 .. 1
    response: f32,                      // 0 .. 1
    white_balance, tint: f32,           // -1 .. 1
    saturation: f32,                    // 0 .. 2
    sharpen: f32,                       // 0 .. 1
    halo: f32,                          // pixels
    frame_rate: f32,                    // frames a second the camera takes (0: every frame of the source); acts through the time the host fetches the source at, see FrameHoldTime
    fields: CameraFields,               // acts while the picture is read, see convertRows
    sensor: CameraSensor,               // three chips, a mosaic of filters (webcam) or the complementary filters of a camcorder, see sensor.odin
}


// The time of the source frame a camera of `rate` frames a second shows at `time` when the source has `source_rate`: the frame it took last, held until its next one. 0 or a rate at or above the
// source's keeps every frame. The plug-in fetches the source at this time, so a host that caches or renders ahead has to be told (the frames needed action).
FrameHoldTime :: proc(time: f64, rate, source_rate: f64) -> f64 {
    if rate <= 0 || source_rate <= 0 || rate >= source_rate { return time }
    step: f64 = source_rate / rate
    return math.floor(math.floor(time / step + 1e-6) * step + 0.5)
}

// The camera of NTSCRT (`DigitalVideoRenderer.capture`, `CcdResponse`, `sense`'s smear; `port/codec/src/renderer.rs`), written again with the same constants. It works in sRGB code values 0 .. 255 there; the picture here is
// 0 .. 1, the same numbers divided by 255. What differs from there: the sensor (webcam, camcorder) comes after the noise here (the grain goes through the reconstruction, as there), and a fractional halo width
// blends the kernels of the two radii, not the two pictures (the second picture would need another plane).

CAMERA_PHOTO_LIGHT_TARGET :: 0.40       // auto exposure meters the picture to this mean of linear light
CAMERA_TOP_GAIN :: 8                    // the most gain the camera has (+18 dB)
CAMERA_KNEE_POINT :: 0.72               // the knee of the highlights, a share of white

// One value of every 256 steps of an sRGB code value in linear light, and back (the way back through the square root of the light: the curve is steep at 0 but not as a function of its root)
CAMERA_TABLE :: 4096

CameraCurves :: struct {
    linear: [256]f32,
    srgb: [CAMERA_TABLE + 1]f32,        // code value 0 .. 255 of the light (k / CAMERA_TABLE)^2
}

cameraCurves :: proc(curves: ^CameraCurves) {
    for k in 0 ..< 256 {
        c: f32 = f32(k) / 255
        curves.linear[k] = c / 12.92 if c <= 0.04045 else math.pow((c + 0.055) / 1.055, 2.4)
    }
    for k in 0 ..= CAMERA_TABLE { curves.srgb[k] = cameraToSrgb(f32(k) * f32(k) / (CAMERA_TABLE * CAMERA_TABLE)) }
}

// Light to a code value 0 .. 255, not clipped above white (the knee sees how far over a channel is)
cameraToSrgb :: proc(l: f32) -> f32 {
    c: f32 = l * 12.92 if l <= 0.0031308 else 1.055 * math.pow(l, 1.0 / 2.4) - 0.055
    return c * 255
}

@(private="file")
cameraToLinear :: proc(curves: ^CameraCurves, c: f32) -> f32 {
    at: f32 = clamp(c, 0, 255)
    k: int = min(int(at), 254)
    return curves.linear[k] + (curves.linear[k + 1] - curves.linear[k]) * (at - f32(k))
}

@(private="file")
cameraSrgb :: proc(curves: ^CameraCurves, l: f32) -> f32 {
    if !(l < 1) { return cameraToSrgb(l) }
    at: f32 = math.sqrt(max(l, 0)) * CAMERA_TABLE
    k: int = min(int(at), CAMERA_TABLE - 1)
    return curves.srgb[k] + (curves.srgb[k + 1] - curves.srgb[k]) * (at - f32(k))
}

// What the camera works out from the whole picture before any pixel is touched
CameraMeter :: struct {
    gain: [3]f32,                       // the light gain of red, green and blue: the white balance and tint, and the auto exposure
    flare: f32,                         // veiling flare, in linear light
    noise: f32,                         // the sensor noise with the low-light gain
    smear: bool,                        // the streaks are in the first row of the scratch of the whole picture (linear light)
    linear: bool,                       // the pixels go through linear light (a gain, flare, smear or the highlights)
}

// The sensor gain a camera would have needed for a scene as dark as its median: none down to sRGB 100, then up to 8
@(private="file")
cameraSensorGain :: proc(curves: ^CameraCurves, median: f32) -> f32 {
    return min(CAMERA_TOP_GAIN, max(1, curves.linear[100] / max(median, 1e-4)))
}

// The median of the brightness (every other pixel each way) as linear light
@(private="file")
cameraMedian :: proc(rows: ^Rows, curves: ^CameraCurves) -> f32 {
    counts: [256]int
    n: int
    width: int = rows.width
    for y := 0; y < rows.count; y += 2 {
        for x := 0; x < width; x += 2 {
            k: int = y * width + x
            r, g, b := YiqToRgb(rows.y[k], rows.i[k], rows.q[k])
            ri, gi, bi: int = int(math.round(clamp(r, 0, 1) * 255)), int(math.round(clamp(g, 0, 1) * 255)), int(math.round(clamp(b, 0, 1) * 255))
            counts[min(255, (306 * ri + 601 * gi + 117 * bi) >> 10)] += 1
            n += 1
        }
    }
    seen: int
    for v in 0 ..< 256 {
        seen += counts[v]
        if seen * 2 >= n { return curves.linear[v] }
    }
    return 1
}

// The mean of linear luminance with the middle counting most, as a camcorder's auto exposure meters
@(private="file")
cameraMetered :: proc(rows: ^Rows, curves: ^CameraCurves, gain: [3]f32) -> f32 {
    sum, weight: f32
    width, count: int = rows.width, rows.count
    for y := 0; y < count; y += 2 {
        dy: f32 = (f32(y) + 0.5) / f32(count) * 2 - 1
        for x := 0; x < width; x += 2 {
            dx: f32 = (f32(x) + 0.5) / f32(width) * 2 - 1
            wt: f32 = max(0.15, 1 - 0.6 * (dx * dx + dy * dy))
            k: int = y * width + x
            r, g, b := YiqToRgb(rows.y[k], rows.i[k], rows.q[k])
            l: f32 = 0.2126 * curves.linear[int(math.round(clamp(r, 0, 1) * 255))] * gain[0] + 0.7152 * curves.linear[int(math.round(clamp(g, 0, 1) * 255))] * gain[1] + 0.0722 * curves.linear[int(math.round(clamp(b, 0, 1) * 255))] * gain[2]
            sum += l * wt
            weight += wt
        }
    }
    return sum / weight if weight > 0 else 0.18
}

// The camera's view of the whole field: the exposure, the flare, the noise gain and the streaks of the smear (made into the first row of the scratch). Serial: it reads every other pixel, the smear every one
passCameraMeter :: proc(rows: ^Rows, camera: Camera) -> (meter: CameraMeter) {
    if rows.count == 0 || rows.width == 0 { return }
    curves: CameraCurves
    cameraCurves(&curves)
    meter.noise = camera.noise
    meter.gain = {1 + 0.25 * camera.white_balance, 1 - 0.15 * camera.tint, 1 - 0.25 * camera.white_balance}
    sensor_gain: f32 = 1
    if (camera.low_light > 0 && camera.noise > 0) || camera.response > 0 { sensor_gain = cameraSensorGain(&curves, cameraMedian(rows, &curves)) }
    if camera.low_light > 0 && camera.noise > 0 { meter.noise *= 1 + camera.low_light * (sensor_gain - 1) }
    if camera.response > 0 {
        // auto exposure: bring the metered mean to the target (stopping down always, opening up only with the gain the camera has left)
        full: f32 = min(4, max(0.5, CAMERA_PHOTO_LIGHT_TARGET / max(cameraMetered(rows, &curves, meter.gain), 1e-4)))
        if full > 1 { full = max(1, min(full, CAMERA_TOP_GAIN / max(1, sensor_gain))) }
        exposure: f32 = math.pow(full, camera.response)
        for c in 0 ..< 3 { meter.gain[c] *= exposure }
        meter.flare = 0.03 * camera.response * cameraMetered(rows, &curves, meter.gain)
    }
    if camera.smear > 0 {
        // the light each column's brightest pixels leak into the whole column on its way off the chip: how far over 235 the brightest channel of a pixel is, summed down the column
        width: int = rows.width
        share: []f32 = rows.scratch[:width]
        for x in 0 ..< width { share[x] = 0 }
        for y in 0 ..< rows.count {
            for x in 0 ..< width {
                k: int = y * width + x
                r, g, b := YiqToRgb(rows.y[k], rows.i[k], rows.q[k])
                top: int = int(math.round(clamp(max(r, g, b), 0, 1) * 255))
                if top >= 235 { share[x] += f32(top - 234) / 21 }
            }
        }
        if camera.response <= 0 && !((camera.low_light > 0 && camera.noise > 0)) { sensor_gain = cameraSensorGain(&curves, cameraMedian(rows, &curves)) }
        scale: f32 = camera.smear * 1.25 * math.sqrt(sensor_gain / 8)
        // the streak of a column is blended with its neighbours (1 2 1), kept in the row above the sums: the sums are read left to right, so the left one is carried
        left, here: f32 = share[0], share[0]
        for x in 0 ..< width {
            right: f32 = share[min(width - 1, x + 1)]
            here = share[x]
            part: f32 = (left + 2 * here + right) / 4 / f32(rows.count)
            left = here
            streak: f32 = min(1, math.sqrt(part) * scale)
            share[x] = streak
            if streak > 0 { meter.smear = true }
        }
    }
    meter.linear = meter.gain[0] != 1 || meter.gain[1] != 1 || meter.gain[2] != 1 || meter.flare > 0 || meter.smear || camera.response > 0
    return
}

// The width of the box of the detail circuit in pixels (1 .. 4), the halo width of the settings scaled to the pixels of this picture
cameraHalo :: proc(ctx: ^Context, camera: Camera) -> f32 { return clamp(camera.halo / ctx.horizontal_scale, 1, 4) }

// The pixels: the gains of light, flare and smear, the noise, and the knee of the highlights, in code values 0 .. 255. `streak` is the first row of the scratch of the whole picture.
passCameraPixels :: proc(ctx: ^Context, rows: ^Rows, camera: Camera, meter: CameraMeter, streak: []f32, height: int) {
    if !meter.linear && meter.noise <= 0 { return }
    width: int = rows.width
    curves: CameraCurves
    cameraCurves(&curves)
    // the knee: above it each channel is compressed, then it clips at white; the light at which that is (the camera clips there, a lamp is taken to be as far over)
    knee_point: f32 = CAMERA_KNEE_POINT * 255
    slope: f32 = 1 - 0.62 * camera.response
    clip: f32
    if camera.response > 0 {
        v: f32 = (knee_point + (255 - knee_point) / slope) / 255
        clip = math.pow((v + 0.055) / 1.055, 2.4)
    }
    grain_state: GrainState = grainStateNew()
    for row in 0 ..< rows.count {
        // The row's seed is hashed first (see grainNoise); the numbers are NTSCRT's. A one-chip sensor's grain comes through its colour reconstruction instead (when the scratch has room for it).
        seeder: SplitMix = {(u64(ctx.frame) * 0x2545F4914F6CDD1D) ~ (u64(rows.first + row) * 0x9E3779B97F4A7C15)}
        rng: SplitMix = {splitNext(&seeder)}
        gauss :: proc(rng: ^SplitMix) -> f32 {
            a, b: f64 = splitUnit(rng), splitUnit(rng)
            return f32(a + b - 1) * 2.449
        }
        grain: [3][]f32
        has_grain: bool
        if meter.noise > 0 && camera.sensor != .THREE_CHIPS && height >= grainMinRows(width) && grainFits(rows) { grain, has_grain = grainRow(rows, &grain_state, camera.sensor, ctx.frame, rows.first + row, height) }
        for x in 0 ..< width {
            k: int = row * width + x
            rf, gf, bf := YiqToRgb(rows.y[k], rows.i[k], rows.q[k])
            c: [3]f32 = {clamp(rf, 0, 1) * 255, clamp(gf, 0, 1) * 255, clamp(bf, 0, 1) * 255}
            if meter.linear {
                veil: f32 = meter.flare
                if meter.smear { veil += streak[x] }
                over: f32 = 1
                top, low: f32 = max(c[0], c[1], c[2]), min(c[0], c[1], c[2])
                if camera.response > 0 && top >= 235 {
                    t: f32 = min(1, (top - 234) / 21)
                    white: f32 = low / top
                    over = 1 + (clip - 1) * t * t * white * white
                }
                for p in 0 ..< 3 { c[p] = cameraSrgb(&curves, cameraToLinear(&curves, c[p]) * meter.gain[p] * over + veil) }
            }
            if meter.noise > 0 {
                // gain noise: worst in the shadows, and under the clip (a blown sky is clean): luma noise plus colour noise along Cb and Cr
                shade: f32 = 1.3 - 0.6 * min(255, 0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2]) / 255
                if has_grain {
                    amount: f32 = PHOTOSITE_NOISE * meter.noise * shade
                    for p in 0 ..< 3 { c[p] += amount * grain[p][x] }
                } else {
                    n: f32 = gauss(&rng) * 7 * meter.noise * shade
                    nb: f32 = gauss(&rng) * 11 * meter.noise * shade
                    nc: f32 = gauss(&rng) * 11 * meter.noise * shade
                    c[0] += n + 1.402 * nc
                    c[1] += n - 0.344136 * nb - 0.714136 * nc
                    c[2] += n + 1.772 * nb
                }
            }
            if camera.response > 0 {
                for p in 0 ..< 3 { if c[p] > knee_point { c[p] = min(255, knee_point + (c[p] - knee_point) * slope) } }
            }
            for p in 0 ..< 3 { c[p] = clamp(c[p], 0, 255) / 255 }
            rows.y[k], rows.i[k], rows.q[k] = RgbToYiq(c[0], c[1], c[2])
        }
    }
}

// Edge preserving smoothing of the brightness (a camera's noise reduction): every pixel moves towards the pixels of its 3 x 3 that are within the threshold of it, into the scratch
passCameraSigma :: proc(whole: Rows, rows: ^Rows, camera: Camera) {
    width, count: int = rows.width, whole.count
    threshold: f32 = (4 + 26 * camera.reduction) / 255
    mix: f32 = min(1, camera.reduction * 1.2)
    SIGMA_TILE :: 128
    for row in 0 ..< rows.count {
        at: int = rows.first + row
        lines: [3][]f32
        for dy in 0 ..< 3 { lines[dy] = whole.y[clamp(at + dy - 1, 0, count - 1) * width:][:width] }
        out: []f32 = rows.scratch[row * width:(row + 1) * width]
        // the columns that have both neighbours go through in tiles with no branch (so that the compiler can use vectors), the sums in the order of the taps; the two at the edges clamp
        for x0 := 1; x0 < width - 1; x0 += SIGMA_TILE {
            n: int = min(SIGMA_TILE, width - 1 - x0)
            sum, taken: [SIGMA_TILE]f32
            centre: []f32 = lines[1][x0:][:n]
            for dy in 0 ..< 3 {
                for dx in 0 ..< 3 {
                    line: []f32 = lines[dy][x0 + dx - 1:][:n]
                    for i in 0 ..< n {
                        near: bool = abs(line[i] - centre[i]) < threshold
                        sum[i] += line[i] if near else 0
                        taken[i] += 1 if near else 0
                    }
                }
            }
            for i in 0 ..< n { out[x0 + i] = centre[i] + (sum[i] / taken[i] - centre[i]) * mix }
        }
        for x in ([2]int{0, width - 1}) {
            if width < 2 && x != 0 { continue }
            c: f32 = lines[1][x]
            sum, n: f32
            for dy in 0 ..< 3 {
                for dx in -1 ..= 1 {
                    v: f32 = lines[dy][clamp(x + dx, 0, width - 1)]
                    if abs(v - c) < threshold { sum += v; n += 1 }
                }
            }
            out[x] = c + (sum / n - c) * mix
        }
    }
}

// A box blur of a plane, along the rows into the scratch: `size` pixels wide on each side, a fraction takes the kernel between the two whole radii
passCameraBlurRows :: proc(rows: ^Rows, plane: int, size: f32) {
    width: int = rows.width
    radius: int = int(size)
    share: f32 = size - f32(radius)
    data: []f32 = workPlane(rows^, plane)
    for row in 0 ..< rows.count {
        line: []f32 = data[row * width:(row + 1) * width]
        out: []f32 = rows.scratch[row * width:(row + 1) * width]
        for x in 0 ..< width {
            sum: f32
            for d in -radius ..= radius { sum += line[clamp(x + d, 0, width - 1)] }
            soft: f32 = sum / f32(2 * radius + 1)
            if share > 0 {
                wider: f32 = (sum + line[clamp(x - radius - 1, 0, width - 1)] + line[clamp(x + radius + 1, 0, width - 1)]) / f32(2 * radius + 3)
                soft += (wider - soft) * share
            }
            out[x] = soft
        }
    }
}

// ... and down the columns from the whole scratch: the noise reduction moves the plane `mix` of the way to the blur, the detail circuit (`amount` not 0) adds back its difference from it, both in place
passCameraBlurColumns :: proc(whole: Rows, rows: ^Rows, plane: int, size, mix, amount: f32) {
    width, count: int = rows.width, whole.count
    radius: int = int(size)
    share: f32 = size - f32(radius)
    data: []f32 = workPlane(rows^, plane)
    for row in 0 ..< rows.count {
        at: int = rows.first + row
        for x0 := 0; x0 < width; x0 += GLOW_TILE {
            n: int = min(GLOW_TILE, width - x0)
            sum: [GLOW_TILE]f32
            for d in -radius ..= radius {
                line: []f32 = whole.scratch[clamp(at + d, 0, count - 1) * width + x0:][:n]
                for i in 0 ..< n { sum[i] += line[i] }
            }
            above, below: []f32 = whole.scratch[clamp(at - radius - 1, 0, count - 1) * width + x0:][:n], whole.scratch[clamp(at + radius + 1, 0, count - 1) * width + x0:][:n]
            for i in 0 ..< n {
                soft: f32 = sum[i] / f32(2 * radius + 1)
                if share > 0 { soft += ((sum[i] + above[i] + below[i]) / f32(2 * radius + 3) - soft) * share }
                p: f32 = data[row * width + x0 + i]
                if amount > 0 { data[row * width + x0 + i] = clamp(p + amount * (p - soft), 0, 1) } else { data[row * width + x0 + i] = p + (soft - p) * mix }
            }
        }
    }
}

// The levels and the saturation last: DV stores black at 16 and white at 235 and the camera records on to 255 (the CCD response puts its picture on those levels), and the saturation scales the colour
passCameraLevels :: proc(rows: ^Rows, camera: Camera) {
    black: f32 = 16.0 / 255 * camera.response
    luma_scale: f32 = 1 - camera.response * 16.0 / 255
    saturation: f32 = camera.saturation * (1 - camera.response * (1 - 1.09 * 224.0 / 255))
    if black <= 0 && saturation == 1 { return }
    for k in 0 ..< rows.count * rows.width {
        rows.y[k] = black + rows.y[k] * luma_scale
        rows.i[k] *= saturation
        rows.q[k] *= saturation
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(private="file")
cameraRows :: proc(storage: []f32, width, count: int) -> Rows {
    plane: int = width * count
    return {width = width, count = count, y = storage[0:plane], i = storage[plane:2 * plane], q = storage[2 * plane:3 * plane], scratch = storage[3 * plane:4 * plane]}
}

@(private="file")
neutralCamera :: proc() -> Camera {
    return {enabled = true, saturation = 1, halo = 1}
}

// The whole camera on one field in one piece (the plug-in runs the same passes in bands)
@(private="file")
cameraWhole :: proc(ctx: ^Context, rows: ^Rows, camera: Camera) {
    meter: CameraMeter = passCameraMeter(rows, camera)
    streak: [256]f32
    if meter.smear { copy(streak[:rows.width], rows.scratch[:rows.width]) }
    passCameraPixels(ctx, rows, camera, meter, streak[:], rows.count)
    if camera.reduction > 0 {
        passCameraSigma(rows^, rows, camera)
        passResolutionStore(rows, 0)
        for plane in 1 ..< 3 {
            passCameraBlurRows(rows, plane, 2)
            passCameraBlurColumns(rows^, rows, plane, 2, min(1, camera.reduction), 0)
        }
    }
    if camera.sharpen > 0 {
        passCameraBlurRows(rows, 0, cameraHalo(ctx, camera))
        passCameraBlurColumns(rows^, rows, 0, cameraHalo(ctx, camera), 0, 2.2 * camera.sharpen)
    }
    passCameraLevels(rows, camera)
}

@(test)
test_the_camera_keeps_a_picture_it_has_no_setting_for_and_scales_colour_and_balance :: proc(t: ^testing.T) {
    width, count :: 8, 8
    storage: [4 * width * count]f32
    rows: Rows = cameraRows(storage[:], width, count)
    ctx: Context = {horizontal_scale = 1}
    for k in 0 ..< width * count { rows.y[k], rows.i[k], rows.q[k] = RgbToYiq(0.5, 0.4, 0.3) }
    y0, i0, q0 := rows.y[3], rows.i[3], rows.q[3]
    cameraWhole(&ctx, &rows, neutralCamera())
    testing.expect(t, abs(rows.y[3] - y0) < 1e-6 && abs(rows.i[3] - i0) < 1e-6 && abs(rows.q[3] - q0) < 1e-6, "a neutral camera leaves the picture")
    camera: Camera = neutralCamera()
    camera.saturation = 0
    cameraWhole(&ctx, &rows, camera)
    testing.expect(t, abs(rows.i[3]) < 1e-3 && abs(rows.q[3]) < 1e-3 && abs(rows.y[3] - y0) < 1e-3, "no saturation is grey of the same brightness")
    for k in 0 ..< width * count { rows.y[k], rows.i[k], rows.q[k] = RgbToYiq(0.5, 0.5, 0.5) }
    camera = neutralCamera()
    camera.white_balance = 1
    cameraWhole(&ctx, &rows, camera)
    r, _, b := YiqToRgb(rows.y[3], rows.i[3], rows.q[3])
    testing.expect(t, r > 0.55 && b < 0.45, "a warm balance moves red up and blue down")
}

@(test)
test_sensor_noise_changes_every_frame_and_grows_in_the_dark :: proc(t: ^testing.T) {
    width, count :: 64, 8
    storage: [4 * width * count]f32
    rows: Rows = cameraRows(storage[:], width, count)
    camera: Camera = neutralCamera()
    camera.noise = 1
    spread :: proc(rows: ^Rows, camera: Camera, frame: int, level: f32) -> (deviation: f32, first: f32) {
        ctx: Context = {horizontal_scale = 1, frame = frame}
        for k in 0 ..< len(rows.y) { rows.y[k], rows.i[k], rows.q[k] = level, 0, 0 }
        cameraWhole(&ctx, rows, camera)
        sum: f32
        for v in rows.y { sum += (v - level) * (v - level) }
        return math.sqrt(sum / f32(len(rows.y))), rows.y[0]
    }
    bright, first_a := spread(&rows, camera, 1, 0.8)
    _, first_b := spread(&rows, camera, 2, 0.8)
    testing.expect(t, bright > 0.01 && bright < 0.1, "grain of a few percent")
    testing.expect(t, first_a != first_b, "the grain is different in the next frame")
    camera.low_light = 1
    dark, _ := spread(&rows, camera, 1, 0.1)
    bright_low, _ := spread(&rows, camera, 1, 0.9)
    testing.expect(t, dark > 3 * bright_low, "the same grain is much stronger in a dark part with low-light noise (the camera turned its gain up for the dark scene)")
}

@(test)
test_sharpening_makes_halos_reduction_smooths_and_the_smear_streaks_a_column :: proc(t: ^testing.T) {
    width, count :: 16, 16
    storage: [4 * width * count]f32
    rows: Rows = cameraRows(storage[:], width, count)
    ctx: Context = {horizontal_scale = 1}
    for k in 0 ..< width * count { rows.y[k] = 0.3 if k % width < 8 else 0.7 }
    camera: Camera = neutralCamera()
    camera.sharpen = 1
    cameraWhole(&ctx, &rows, camera)
    testing.expect(t, rows.y[8 * width + 7] < 0.3 && rows.y[8 * width + 8] > 0.7, "the edge gets a dark and a bright halo")
    for k in 0 ..< width * count { rows.y[k] = 0.3 if k % width < 8 else 0.7 }
    camera = neutralCamera()
    camera.reduction = 1
    cameraWhole(&ctx, &rows, camera)
    testing.expect(t, abs(rows.y[8 * width + 7] - 0.3) < 1e-4 && abs(rows.y[8 * width + 8] - 0.7) < 1e-4, "reduction keeps a real edge (the sigma filter only joins what is close)")
    for k in 0 ..< width * count { rows.y[k] = 0.5 + (0.04 if (k + k / width) % 2 == 0 else -0.04) }      // grain within the threshold
    cameraWhole(&ctx, &rows, camera)
    testing.expect(t, abs(rows.y[8 * width + 8] - 0.5) < 0.03, "reduction smooths grain")
    // a bright spot (235 and over) leaks into its column; the other columns stay
    for k in 0 ..< width * count { rows.y[k], rows.i[k], rows.q[k] = 0.2, 0, 0 }
    rows.y[5] = 1
    camera = neutralCamera()
    camera.smear = 1
    cameraWhole(&ctx, &rows, camera)
    testing.expect(t, rows.y[8 * width + 5] > 0.2 + 0.03, "the bright spot leaks into the rest of its column")
    testing.expect(t, abs(rows.y[8 * width + 9] - 0.2) < 1e-3, "other columns stay")
}

@(test)
test_the_ccd_response_exposes_for_the_scene_lifts_the_black_and_squeezes_the_highlights :: proc(t: ^testing.T) {
    width, count :: 16, 16
    storage: [4 * width * count]f32
    rows: Rows = cameraRows(storage[:], width, count)
    ctx: Context = {horizontal_scale = 1}
    camera: Camera = neutralCamera()
    camera.response = 1
    // a dark scene (the median at 0.2 of white) is exposed up, but within the gain the camera has left
    for k in 0 ..< width * count { rows.y[k], rows.i[k], rows.q[k] = 0.35, 0, 0 }
    cameraWhole(&ctx, &rows, camera)
    testing.expect(t, rows.y[8 * width + 8] > 0.35, "a dim scene is exposed up")
    // black is lifted to 16 of 255
    for k in 0 ..< width * count { rows.y[k], rows.i[k], rows.q[k] = 0, 0, 0 }
    cameraWhole(&ctx, &rows, camera)
    testing.expectf(t, abs(rows.y[0] - 16.0 / 255) < 2e-3, "black sits at 16: %v", rows.y[0] * 255)
    // a very bright scene is stopped down and the picture never clips below its knee line
    for k in 0 ..< width * count { rows.y[k], rows.i[k], rows.q[k] = 0.9, 0, 0 }
    cameraWhole(&ctx, &rows, camera)
    testing.expect(t, rows.y[8 * width + 8] < 0.9 + 0.1 && rows.y[8 * width + 8] > 0.4, "a bright scene stays inside the picture")
}

@(test)
test_a_slow_camera_holds_the_source_frame_until_its_next_one :: proc(t: ^testing.T) {
    testing.expect_value(t, FrameHoldTime(7, 0, 24), 7)                         // 0 keeps every frame
    testing.expect_value(t, FrameHoldTime(7, 24, 24), 7)
    testing.expect_value(t, FrameHoldTime(7, 60, 24), 7)                        // a camera faster than the source adds nothing
    for time in ([]f64{0, 1}) { testing.expect_value(t, FrameHoldTime(time, 12, 24), 0) }        // every second frame
    for time in ([]f64{2, 3}) { testing.expect_value(t, FrameHoldTime(time, 12, 24), 2) }
    testing.expect_value(t, FrameHoldTime(8, 8, 24), 6)                         // every third
    testing.expect_value(t, FrameHoldTime(5, 8, 24), 3)
}

@(test)
testCameraWeave :: proc(t: ^testing.T) {
    now, earlier, out: [4 * 4]f32
    for k in 0 ..< len(now) { now[k], earlier[k] = 0.8, 0.2 }
    CameraWeave(now[:], earlier[:], out[:], 4, 4, .WOVEN)
    testing.expect(t, out[0] == 0.8 && out[4] == 0.2 && out[8] == 0.8 && out[12] == 0.2, "woven: even lines the frame, odd lines the frame before")
    CameraWeave(now[:], earlier[:], out[:], 4, 4, .BLENDED)
    testing.expect(t, abs(out[4] - 0.5) < 1e-6 && abs(out[0] - 0.65) < 1e-6 && abs(out[12] - 0.35) < 1e-6, "blended: 1-2-1, the edge lines count twice")
}
