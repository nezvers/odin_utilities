package ntsc

// The camera that took the picture: the capture half of the Digital video stage of NTSCRT (there a small video codec run for real, with a camera in front of it; the compression half is a separate
// stage, see compression.odin when it exists). It comes first in the chain, before the signal is made. The knobs have the ids and meaning of NTSCRT's, the arithmetic is ours:
//   - sensor noise: grain that changes every frame, much stronger in the colour than in the brightness; low-light noise grows it in dark parts (the camera turns up its gain); noise reduction
//     smooths it away again and with it fine detail
//   - vertical smear: light from a very bright spot leaks into its whole column as a CCD is read out
//   - white balance, tint, saturation: gains of the colour channels and of the chroma
//   - CCD response: the tone of a camcorder: more gain and a soft knee that rolls the highlights off before they clip
//   - sharpening: the detail circuit, bright and dark halos at edges, `halo` pixels wide (along the rows)
// The sensor is in sensor.odin; the aliasing of NTSCRT needs the capture resolution the plug-in does not resample to, so it is not here.

import "core:math"
import "core:testing"

// What becomes of an interlaced camera's two fields (the lines of a frame taken a moment apart); the earlier field comes from the frame before
CameraFields :: enum { PROGRESSIVE, ONE_FIELD, WOVEN, BLENDED }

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

CAMERA_NOISE_LUMA :: 0.03               // the standard deviation of the noise at 100%, in the units of the picture (0 .. 1)
CAMERA_NOISE_CHROMA :: 0.09
CAMERA_LOW_LIGHT_GAIN :: 7              // the grain of a dark part at 100% low-light noise is 8 times as strong
CAMERA_SMEAR_THRESHOLD :: 0.8
CAMERA_SMEAR_GAIN :: 2
CAMERA_WB_RANGE :: 0.25                 // the red and blue gain a white balance of 100% moves by
CAMERA_TINT_RANGE :: 0.2
CAMERA_SHARPEN_AMOUNT :: 1.5

// The time of the source frame a camera of `rate` frames a second shows at `time` when the source has `source_rate`: the frame it took last, held until its next one. 0 or a rate at or above the
// source's keeps every frame. The plug-in fetches the source at this time, so a host that caches or renders ahead has to be told (the frames needed action).
FrameHoldTime :: proc(time: f64, rate, source_rate: f64) -> f64 {
    if rate <= 0 || source_rate <= 0 || rate >= source_rate { return time }
    step: f64 = source_rate / rate
    return math.floor(math.floor(time / step + 1e-6) * step + 0.5)
}

// The sum of the light above the threshold of every column of the whole picture, divided by the rows: the streak of every column, in the first row of the scratch
passCameraSmearSum :: proc(rows: ^Rows, camera: Camera) {
    if camera.smear <= 0 || rows.count == 0 { return }
    width: int = rows.width
    for x in 0 ..< width { rows.scratch[x] = 0 }
    // the scratch is used as a plane: the picture rows are read from y, the sums go to the first row of the scratch
    for row in 0 ..< rows.count {
        for x in 0 ..< width { rows.scratch[x] += max(rows.y[row * width + x] - CAMERA_SMEAR_THRESHOLD, 0) }
    }
    for x in 0 ..< width { rows.scratch[x] /= f32(rows.count) }
}

// The pixels: smear, noise, white balance, tint, saturation, tone. `streak` is the sums of `passCameraSmearSum` (the first row of the scratch of the whole picture).
passCameraPixels :: proc(ctx: ^Context, rows: ^Rows, camera: Camera, streak: []f32) {
    width: int = rows.width
    for row in 0 ..< rows.count {
        rng: Rng = RngMix(RngForPass(ctx, .CAMERA), u64(rows.first + row))
        for x in 0 ..< width {
            k: int = row * width + x
            y, i, q: f32 = rows.y[k], rows.i[k], rows.q[k]
            if camera.smear > 0 { y += camera.smear * CAMERA_SMEAR_GAIN * streak[x] }
            if camera.noise > 0 {
                // a dark part has the gain turned up: the grain with it
                gain: f32 = 1 + CAMERA_LOW_LIGHT_GAIN * camera.low_light * (1 - clamp(y, 0, 1))
                s: f32 = camera.noise * gain
                y += CAMERA_NOISE_LUMA * s * (RngFloat(&rng) + RngFloat(&rng) - 1)
                i += CAMERA_NOISE_CHROMA * s * (RngFloat(&rng) + RngFloat(&rng) - 1)
                q += CAMERA_NOISE_CHROMA * s * (RngFloat(&rng) + RngFloat(&rng) - 1)
            }
            i, q = i * camera.saturation, q * camera.saturation
            r, g, b := YiqToRgb(y, i, q)
            if camera.white_balance != 0 { r *= 1 + CAMERA_WB_RANGE * camera.white_balance; b *= 1 - CAMERA_WB_RANGE * camera.white_balance }
            if camera.tint != 0 { g *= 1 - CAMERA_TINT_RANGE * camera.tint }
            if camera.response > 0 {
                knee: f32 = 0.75 - 0.25 * camera.response
                gain: f32 = 1 + 0.25 * camera.response
                r, g, b = cameraTone(r * gain, knee), cameraTone(g * gain, knee), cameraTone(b * gain, knee)
            }
            rows.y[k], rows.i[k], rows.q[k] = RgbToYiq(r, g, b)
        }
    }
}

// A highlight above the knee is rolled towards 1 instead of clipping; black stays
cameraTone :: proc(c, knee: f32) -> f32 {
    if c <= knee { return c }
    return knee + (1 - knee) * (1 - math.exp(-(c - knee) / (1 - knee)))
}

// Noise reduction and sharpening along the rows
passCameraFilters :: proc(ctx: ^Context, rows: ^Rows, camera: Camera) {
    width: int = rows.width
    if width < 3 { return }
    halo: int = max(int(camera.halo / ctx.horizontal_scale + 0.5), 1)
    for row in 0 ..< rows.count {
        line: []f32 = rows.scratch[row * width:(row + 1) * width]
        for plane in 0 ..< 3 {
            data: []f32 = workPlane(rows^, plane)[row * width:(row + 1) * width]
            if camera.reduction > 0 {
                // the chroma is smoothed twice as hard: the camera's own grain is mostly there
                share: f32 = camera.reduction * (0.7 if plane == 0 else 0.95)
                copy(line, data)
                for x in 0 ..< width {
                    smooth: f32 = (line[max(x - 1, 0)] + 2 * line[x] + line[min(x + 1, width - 1)]) * 0.25
                    data[x] = line[x] + share * (smooth - line[x])
                }
            }
            if camera.sharpen > 0 && plane == 0 {
                copy(line, data)
                for x in 0 ..< width {
                    sum: f32
                    for d in -halo ..= halo { sum += line[clamp(x + d, 0, width - 1)] }
                    data[x] = line[x] + CAMERA_SHARPEN_AMOUNT * camera.sharpen * (line[x] - sum / f32(2 * halo + 1))
                }
            }
        }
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

@(test)
test_the_camera_keeps_a_picture_it_has_no_setting_for_and_scales_colour_and_balance :: proc(t: ^testing.T) {
    width, count :: 8, 2
    storage: [4 * width * count]f32
    rows: Rows = cameraRows(storage[:], width, count)
    ctx: Context = {horizontal_scale = 1}
    for k in 0 ..< width * count { rows.y[k], rows.i[k], rows.q[k] = RgbToYiq(0.5, 0.4, 0.3) }
    y0, i0, q0 := rows.y[3], rows.i[3], rows.q[3]
    passCameraPixels(&ctx, &rows, neutralCamera(), nil)
    testing.expect(t, abs(rows.y[3] - y0) < 1e-3 && abs(rows.i[3] - i0) < 1e-3 && abs(rows.q[3] - q0) < 1e-3, "a neutral camera leaves the picture")
    camera: Camera = neutralCamera()
    camera.saturation = 0
    passCameraPixels(&ctx, &rows, camera, nil)
    testing.expect(t, abs(rows.i[3]) < 1e-3 && abs(rows.q[3]) < 1e-3 && abs(rows.y[3] - y0) < 1e-3, "no saturation is grey of the same brightness")
    for k in 0 ..< width * count { rows.y[k], rows.i[k], rows.q[k] = RgbToYiq(0.5, 0.5, 0.5) }
    camera = neutralCamera()
    camera.white_balance = 1
    passCameraPixels(&ctx, &rows, camera, nil)
    r, _, b := YiqToRgb(rows.y[3], rows.i[3], rows.q[3])
    testing.expect(t, r > 0.55 && b < 0.45, "a warm balance moves red up and blue down")
}

@(test)
test_sensor_noise_changes_every_frame_and_grows_in_the_dark :: proc(t: ^testing.T) {
    width, count :: 64, 4
    storage: [4 * width * count]f32
    rows: Rows = cameraRows(storage[:], width, count)
    camera: Camera = neutralCamera()
    camera.noise = 1
    spread :: proc(rows: ^Rows, camera: Camera, frame: int, level: f32) -> (deviation: f32, first: f32) {
        ctx: Context = {horizontal_scale = 1, frame = frame}
        for k in 0 ..< len(rows.y) { rows.y[k], rows.i[k], rows.q[k] = level, 0, 0 }
        passCameraPixels(&ctx, rows, camera, nil)
        sum: f32
        for v in rows.y { sum += (v - level) * (v - level) }
        return math.sqrt(sum / f32(len(rows.y))), rows.y[0]
    }
    bright, first_a := spread(&rows, camera, 1, 0.8)
    _, first_b := spread(&rows, camera, 2, 0.8)
    testing.expect(t, bright > 0.008 && bright < 0.05, "grain of a few percent")
    testing.expect(t, first_a != first_b, "the grain is different in the next frame")
    camera.low_light = 1
    dark, _ := spread(&rows, camera, 1, 0.1)
    bright_low, _ := spread(&rows, camera, 1, 0.9)
    testing.expect(t, dark > 3 * bright_low, "the same grain is much stronger in a dark part with low-light noise")
}

@(test)
test_sharpening_makes_halos_reduction_smooths_and_the_smear_streaks_a_column :: proc(t: ^testing.T) {
    width, count :: 16, 4
    storage: [4 * width * count]f32
    rows: Rows = cameraRows(storage[:], width, count)
    ctx: Context = {horizontal_scale = 1}
    for k in 0 ..< width * count { rows.y[k] = 0.3 if k % width < 8 else 0.7 }
    camera: Camera = neutralCamera()
    camera.sharpen = 1
    passCameraFilters(&ctx, &rows, camera)
    testing.expect(t, rows.y[7] < 0.3 && rows.y[8] > 0.7, "the edge gets a dark and a bright halo")
    for k in 0 ..< width * count { rows.y[k] = 0.3 if k % width < 8 else 0.7 }
    camera = neutralCamera()
    camera.reduction = 1
    passCameraFilters(&ctx, &rows, camera)
    testing.expect(t, rows.y[7] > 0.3 && rows.y[8] < 0.7, "reduction rounds the edge")
    for k in 0 ..< width * count { rows.y[k] = 0.2 }
    rows.y[5] = 1
    camera = neutralCamera()
    camera.smear = 1
    passCameraSmearSum(&rows, camera)
    streak: [width]f32
    copy(streak[:], rows.scratch[:width])
    passCameraPixels(&ctx, &rows, camera, streak[:])
    testing.expect(t, rows.y[2 * width + 5] > 0.2 + 0.05, "the bright spot leaks into the rest of its column")
    testing.expect(t, abs(rows.y[2 * width + 9] - 0.2) < 1e-3, "other columns stay")
}

@(test)
test_the_tone_curve_rolls_the_highlights_off_instead_of_clipping :: proc(t: ^testing.T) {
    testing.expect_value(t, cameraTone(0.4, 0.6), f32(0.4))
    testing.expect(t, cameraTone(1.5, 0.6) < 1 && cameraTone(1.5, 0.6) > cameraTone(1.0, 0.6), "brighter stays brighter but below 1")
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
