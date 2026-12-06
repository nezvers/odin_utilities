package ntsc

// The capture of NTSCRT: its camera and codec do not work on the picture at its size but on a smaller one, the camera's resolution (`DigitalVideoRenderer.capture_size`: the width of the
// Downscale, the height in the shape of the picture, even, at least 16; without a Downscale the picture's own size up to 1280 wide). The picture is scaled down with a Lanczos filter,
// the camera and the codec work on that, and the result is drawn back with hard pixels (`upscale`: the nearest sample), so that the analog stages and the Downscale after them see big
// square blocks of what the codec made, not blocks the size of the pixels of a large picture.
//
// Here that is two phases on two workspaces: the capture workspace (the size of the capture picture) runs the camera and the compression (`Phase.CAPTURE`), `CaptureExpand` puts its planes into
// the workspace of the picture, and that one runs the rest (`Phase.ANALOG`). Aliasing is a part of the scaling there (the sensor takes point samples), so it is done here too, from the
// picture before the scaling (`captureAlias`). Everything is on caller memory: the scaling needs a scratch plane of the picture's size, the tap weights live on the stack.

import "core:math"
import "core:testing"

// Which stages a run of the effect does: all of them in one workspace, or one of the two halves of the capture
Phase :: enum u8 {
    ALL,
    CAPTURE,        // the camera and the compression, on the capture picture
    ANALOG,         // everything else, on the picture
    FIELD,          // one field of an interleaved frame: the signal, the camera and the compression; the rest sees the whole frame afterwards
    POST,           // the resolution, the tape and the TV on the whole woven frame (after the fields)
    CRT,            // the CRT alone, on the whole frame in the order of the picture
}

CAPTURE_MAX_WIDTH :: 1280       // the capture of a picture without a Downscale is as wide as the picture, at most this
CAPTURE_MIN :: 16               // the least width and height of a capture picture
CAPTURE_LOBES :: 5              // the Lanczos kernel of the scaling (vImage's high quality one, see port/codec/src/resample.rs)
CAPTURE_REDUCTION_MAX :: 256    // the taps of one output sample are 2 * lobes * reduction + 1: a 4096 wide picture to 16 is the most
CAPTURE_TAPS_MAX :: 2 * CAPTURE_LOBES * CAPTURE_REDUCTION_MAX + 4

// The size of the capture picture for a picture of `width` x `height`, and whether the camera and the codec work on it at all: they are on and the size is not the picture's own (an odd
// picture height that the even capture height differs from by one counts as the picture's own)
CaptureSize :: proc(settings: ^Settings, width, height: int) -> (cw, ch: int, wanted: bool) {
    cw, ch = width, height
    if !(settings.camera.enabled || settings.compression.enabled) || width < CAPTURE_MIN || height < CAPTURE_MIN { return }
    asked: int = settings.resolution.width if settings.resolution.enabled else min(width, CAPTURE_MAX_WIDTH)
    cw = max(CAPTURE_MIN, min(asked, width))
    aspect: f64 = max(0.05, f64(width) / f64(max(height, 1)))
    ch = max(CAPTURE_MIN, 2 * int(math.round(f64(cw) / aspect / 2)))
    cw = max(cw, (width + CAPTURE_REDUCTION_MAX - 1) / CAPTURE_REDUCTION_MAX)
    wanted = cw != width || abs(ch - height) > 1
    if !wanted { cw, ch = width, height }
    return
}

// What a front end needs to run the camera and the codec on the capture picture
CaptureSpec :: struct {
    wanted: bool,
    width, height: int,
    aliasing: f32,
    one_chip: bool,         // the sensor of the camera has one chip: red and blue are read where green is
    one_field: bool,        // the camera repeats the even lines
}

CaptureSpecMake :: proc(settings: ^Settings, width, height: int) -> CaptureSpec {
    cw, ch, wanted := CaptureSize(settings, width, height)
    spec: CaptureSpec = {wanted = wanted, width = cw, height = ch}
    spec.aliasing = settings.resolution.aliasing if AliasWanted(settings.resolution) else 0
    spec.one_chip = settings.camera.enabled && settings.camera.sensor != .THREE_CHIPS
    spec.one_field = settings.camera.enabled && settings.camera.fields == .ONE_FIELD
    return spec
}

@(private="file")
lanczos :: proc(x: f32) -> f32 {
    a: f32 = CAPTURE_LOBES
    if abs(x) >= a { return 0 }
    if x == 0 { return 1 }
    p: f32 = math.PI * x
    return math.sin(p) / p * (math.sin(p / a) / (p / a))
}

// The taps of output sample `i` of `n_dst` taken from `n_src`: the first source index (not clamped) and the weights, which add up to one. The centre is at (i + 0.5) * n_src / n_dst - 0.5 and
// the kernel is widened by the reduction, so that it averages over the whole footprint of the output sample (area aware).
@(private="file")
captureTaps :: proc(taps: ^[CAPTURE_TAPS_MAX]f32, n_src, n_dst, i: int) -> (first, count: int) {
    ratio: f32 = f32(n_src) / f32(n_dst)
    scale: f32 = max(1, ratio)
    centre: f32 = (f32(i) + 0.5) * ratio - 0.5
    support: f32 = CAPTURE_LOBES * scale
    first = int(math.ceil(centre - support))
    last: int = int(math.floor(centre + support))
    count = min(last - first + 1, CAPTURE_TAPS_MAX)
    sum: f32
    for k in 0 ..< count {
        w: f32 = lanczos((f32(first + k) - centre) / scale)
        taps[k] = w
        sum += w
    }
    if abs(sum) < 1e-6 {
        for k in 0 ..< count { taps[k] = 0 }
        taps[min(max(int(math.round(centre)) - first, 0), count - 1)] = 1
        return
    }
    for k in 0 ..< count { taps[k] /= sum }
    return
}

@(private="file")
CaptureAxis :: struct {
    src, dst: []f32,
    width, height: int,         // of the source plane
    cw, ch: int,                // of the result
    vertical: bool,             // the vertical pass (width x height -> width x ch), else the horizontal one (width x ch -> cw x ch)
}

@(private="file")
captureAxisBody :: proc(part, parts: int, arg: rawptr) {
    job: ^CaptureAxis = cast(^CaptureAxis)arg
    taps: [CAPTURE_TAPS_MAX]f32
    if job.vertical {
        first_out: int = job.ch * part / parts
        last_out: int = job.ch * (part + 1) / parts
        for i in first_out ..< last_out {
            first, count := captureTaps(&taps, job.height, job.ch, i)
            out: []f32 = job.dst[i * job.width:(i + 1) * job.width]
            for x in 0 ..< job.width { out[x] = 0 }
            for k in 0 ..< count {
                line: []f32 = job.src[clamp(first + k, 0, job.height - 1) * job.width:][:job.width]
                w: f32 = taps[k]
                for x in 0 ..< job.width { out[x] += w * line[x] }
            }
        }
        return
    }
    first_out: int = job.cw * part / parts
    last_out: int = job.cw * (part + 1) / parts
    for i in first_out ..< last_out {
        first, count := captureTaps(&taps, job.width, job.cw, i)
        for y in 0 ..< job.ch {
            line: []f32 = job.src[y * job.width:][:job.width]
            sum: f32
            for k in 0 ..< count { sum += taps[k] * line[clamp(first + k, 0, job.width - 1)] }
            job.dst[y * job.cw + i] = sum
        }
    }
}

@(private="file")
captureRun :: proc(runner: Runner, parts: int, body: proc(part, parts: int, arg: rawptr), arg: rawptr) {
    if runner.run == nil || parts <= 1 {
        body(0, 1, arg)
        return
    }
    runner.run(runner.user, parts, body, arg)
}

// One plane of `width` x `height` to `cw` x `ch`: the vertical pass first into the scratch (width x ch), then the horizontal one
CaptureScalePlane :: proc(src: []f32, width, height: int, dst: []f32, cw, ch: int, scratch: []f32, runner: Runner = {}) {
    assert(len(scratch) >= width * ch, "the scratch is smaller than the picture")
    vertical: CaptureAxis = {src = src, dst = scratch, width = width, height = height, cw = cw, ch = ch, vertical = true}
    captureRun(runner, min(max(runner.parts, 1), ch), captureAxisBody, &vertical)
    horizontal: CaptureAxis = {src = scratch, dst = dst, width = width, height = ch, cw = cw, ch = ch}
    captureRun(runner, min(max(runner.parts, 1), cw), captureAxisBody, &horizontal)
}

@(private="file")
CaptureRgb :: struct {
    planes: [3][]f32,
    width, height: int,
    to_rgb: bool,
}

@(private="file")
captureRgbBody :: proc(part, parts: int, arg: rawptr) {
    job: ^CaptureRgb = cast(^CaptureRgb)arg
    first: int = job.height * part / parts * job.width
    last: int = job.height * (part + 1) / parts * job.width
    for k in first ..< last {
        if job.to_rgb {
            job.planes[0][k], job.planes[1][k], job.planes[2][k] = YiqToRgb(job.planes[0][k], job.planes[1][k], job.planes[2][k])
        } else {
            job.planes[0][k], job.planes[1][k], job.planes[2][k] = RgbToYiq(job.planes[0][k], job.planes[1][k], job.planes[2][k])
        }
    }
}

@(private="file")
CaptureAliasJob :: struct {
    full, small: [3][]f32,          // R, G, B
    width, height, cw, ch: int,
    mix, boost: f32,
    one_chip: bool,
}

// The detail of the pixel `sx` of the row `sy` of a full plane boosted by `boost` times its difference from the mean of the 3 x 3 pixels around it (NTSCRT `sense`)
@(private="file")
captureAliasRead :: proc(plane: []f32, width, height, sx, sy: int, boost: f32) -> f32 {
    v: f32 = plane[sy * width + sx]
    if !(boost > 0) { return v }
    sum: f32
    for dy in -1 ..= 1 {
        line: []f32 = plane[clamp(sy + dy, 0, height - 1) * width:][:width]
        for dx in -1 ..= 1 { sum += line[clamp(sx + dx, 0, width - 1)] }
    }
    return clamp(v + boost * (v - sum / 9), 0, 1)
}

@(private="file")
captureAliasBody :: proc(part, parts: int, arg: rawptr) {
    job: ^CaptureAliasJob = cast(^CaptureAliasJob)arg
    kx, ky: f32 = f32(job.width) / f32(job.cw), f32(job.height) / f32(job.ch)
    first: int = job.ch * part / parts
    last: int = job.ch * (part + 1) / parts
    for y in first ..< last {
        sy: int = min(job.height - 1, int((f32(y) + 0.5) * ky))
        for x in 0 ..< job.cw {
            centre: f32 = (f32(x) + 0.5) * kx
            xg: int = min(job.width - 1, int(centre))
            xr, xb: int = xg, xg
            if !job.one_chip { xr, xb = clamp(int(centre - kx / 3), 0, job.width - 1), min(job.width - 1, int(centre + kx / 3)) }
            point: [3]f32 = {captureAliasRead(job.full[0], job.width, job.height, xr, sy, job.boost), captureAliasRead(job.full[1], job.width, job.height, xg, sy, job.boost), captureAliasRead(job.full[2], job.width, job.height, xb, sy, job.boost)}
            k: int = y * job.cw + x
            for c in 0 ..< 3 { job.small[c][k] += (point[c] - job.small[c][k]) * job.mix }
        }
    }
}

// The picture of `width` x `height` (planes Y, I, Q, spoilt: they are made R, G, B and kept so) as the camera sees it: the planes of `cw` x `ch` in Y, I, Q. Lanczos scaling, then Aliasing (the
// sensor takes point samples instead of areas, red and blue a third of a capture pixel off green unless it has one chip, above one half the detail boosted), as NTSCRT's `sense`. The result is
// clamped to the range of a picture, as the 8 bit one of NTSCRT is; `one_field` repeats the even lines. `scratch` holds `width` x `ch` floats.
CaptureFromYiq :: proc(full: [3][]f32, width, height: int, small: [3][]f32, cw, ch: int, scratch: []f32, aliasing: f32, one_chip, one_field: bool, runner: Runner = {}) {
    to_rgb: CaptureRgb = {planes = full, width = width, height = height, to_rgb = true}
    captureRun(runner, min(max(runner.parts, 1), height), captureRgbBody, &to_rgb)
    for plane in 0 ..< 3 {
        CaptureScalePlane(full[plane], width, height, small[plane], cw, ch, scratch, runner)
        for k in 0 ..< cw * ch { small[plane][k] = clamp(small[plane][k], 0, 1) }
    }
    if aliasing > 0 {
        mix, boost: f32 = aliasShare(aliasing)
        job: CaptureAliasJob = {full = full, small = small, width = width, height = height, cw = cw, ch = ch, mix = mix, boost = boost, one_chip = one_chip}
        captureRun(runner, min(max(runner.parts, 1), ch), captureAliasBody, &job)
    }
    back: CaptureRgb = {planes = small, width = cw, height = ch}
    captureRgbBody(0, 1, &back)
    if one_field {
        // NTSCRT's `fields` for One field: the even lines, each shown twice
        for plane in small { for y := 1; y < ch; y += 2 { copy(plane[y * cw:(y + 1) * cw], plane[(y - 1) * cw:y * cw]) } }
    }
}

@(private="file")
CaptureExpandJob :: struct {
    small, full: [3][]f32,
    cw, ch, width, height: int,
    field: Field,
}

@(private="file")
captureExpandBody :: proc(part, parts: int, arg: rawptr) {
    job: ^CaptureExpandJob = cast(^CaptureExpandJob)arg
    first: int = job.height * part / parts
    last: int = job.height * (part + 1) / parts
    for py in first ..< last {
        row, used := FieldRowOf(job.field, job.height, py)
        if !used { continue }
        sy: int = min(job.ch - 1, int((f64(py) + 0.5) * f64(job.ch) / f64(job.height)))
        for x in 0 ..< job.width {
            sx: int = min(job.cw - 1, int((f64(x) + 0.5) * f64(job.cw) / f64(job.width)))
            for c in 0 ..< 3 { job.full[c][row * job.width + x] = job.small[c][sy * job.cw + sx] }
        }
    }
}

// The capture picture into the planes of the picture with hard pixels (the nearest sample), in the rows of `field` as `FieldLoadRow` would put them
CaptureExpand :: proc(small: [3][]f32, cw, ch: int, full: [3][]f32, width, height: int, field: Field, runner: Runner = {}) {
    job: CaptureExpandJob = {small = small, full = full, cw = cw, ch = ch, width = width, height = height, field = field}
    captureRun(runner, min(max(runner.parts, 1), height), captureExpandBody, &job)
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(test)
test_the_capture_picture_has_the_shape_of_the_picture_and_the_width_of_the_downscale :: proc(t: ^testing.T) {
    settings: Settings
    settings.camera.enabled = true
    settings.resolution = {enabled = true, width = 256}
    cw, ch, wanted := CaptureSize(&settings, 320, 240)
    testing.expect(t, wanted)
    testing.expect_value(t, cw, 256)
    testing.expect_value(t, ch, 192)                    // the case of NTSCRT's "256 wide, 4:3"
    cw, ch, wanted = CaptureSize(&settings, 1920, 1080)
    testing.expect_value(t, cw, 256)
    testing.expect_value(t, ch, 144)
    settings.resolution.enabled = false
    cw, ch, wanted = CaptureSize(&settings, 1920, 1080)
    testing.expect(t, wanted)
    testing.expect_value(t, cw, 1280)                   // without a Downscale the capture is capped at 1280 wide
    testing.expect_value(t, ch, 720)
    cw, ch, wanted = CaptureSize(&settings, 640, 480)
    testing.expect(t, !wanted, "a picture the capture would not shrink runs in one phase")
    testing.expect_value(t, cw, 640)
    settings.camera.enabled = false
    settings.resolution = {enabled = true, width = 256}
    _, _, wanted = CaptureSize(&settings, 640, 480)
    testing.expect(t, !wanted, "without the camera and the compression there is no capture")
}

@(test)
test_scaling_keeps_a_flat_picture_flat_and_averages_a_checker :: proc(t: ^testing.T) {
    width, height, cw, ch :: 64, 48, 16, 12
    full: [3][width * height]f32
    small: [3][cw * ch]f32
    scratch: [width * ch]f32
    for k in 0 ..< width * height { full[0][k], full[1][k], full[2][k] = 0.5, 0, 0 }
    CaptureFromYiq({full[0][:], full[1][:], full[2][:]}, width, height, {small[0][:], small[1][:], small[2][:]}, cw, ch, scratch[:], 0, false, false)
    for k in 0 ..< cw * ch { testing.expectf(t, abs(small[0][k] - 0.5) < 1e-3 && abs(small[1][k]) < 1e-3, "flat at %d: %v %v", k, small[0][k], small[1][k]) }
    // a checker of one pixel cells (white and black Y) averages to mid grey in every capture pixel
    for y in 0 ..< height { for x in 0 ..< width { full[0][y * width + x] = 1 if (x + y) % 2 == 0 else 0; full[1][y * width + x], full[2][y * width + x] = 0, 0 } }
    CaptureFromYiq({full[0][:], full[1][:], full[2][:]}, width, height, {small[0][:], small[1][:], small[2][:]}, cw, ch, scratch[:], 0, false, false)
    for y in 2 ..< ch - 2 { for x in 2 ..< cw - 2 { testing.expectf(t, abs(small[0][y * cw + x] - 0.5) < 0.05, "checker at (%d, %d): %v", x, y, small[0][y * cw + x]) } }
}

@(test)
test_the_capture_picture_comes_back_with_hard_pixels_in_the_rows_of_the_field :: proc(t: ^testing.T) {
    width, height, cw, ch :: 8, 4, 2, 2
    small: [3][cw * ch]f32
    for k in 0 ..< cw * ch { small[0][k] = f32(k + 1) }
    full: [3][width * height]f32
    CaptureExpand({small[0][:], small[1][:], small[2][:]}, cw, ch, {full[0][:], full[1][:], full[2][:]}, width, height, .BOTH)
    for y in 0 ..< height { for x in 0 ..< width {
        expected: f32 = f32((y / 2) * cw + x / 4 + 1)
        testing.expectf(t, full[0][y * width + x] == expected, "(%d, %d): %v, wanted %v", x, y, full[0][y * width + x], expected)
    } }
    other: [3][width * height]f32
    CaptureExpand({small[0][:], small[1][:], small[2][:]}, cw, ch, {other[0][:], other[1][:], other[2][:]}, width, height, .UPPER)
    testing.expect_value(t, other[0][0], 1)                         // picture row 0 is row 0 of the upper field
    testing.expect_value(t, other[0][width], 3)                     // picture row 2 is row 1 of it
}

@(test)
test_a_captured_run_keeps_a_flat_picture_and_draws_the_capture_with_hard_pixels :: proc(t: ^testing.T) {
    width, height :: 128, 96
    settings: Settings = SettingsDefault()
    settings.signal = false
    settings.camera = {enabled = true, saturation = 1, halo = 1}
    settings.compression.enabled = true
    settings.resolution = {enabled = true, width = 32, method = .NEAREST}
    spec: CaptureSpec = CaptureSpecMake(&settings, width, height)
    testing.expect(t, spec.wanted)
    full_storage: [4 * width * height]f32
    small_storage: [4 * 32 * 24]f32
    full: Workspace = WorkspaceMake(full_storage[:], width, height)
    small: Workspace = WorkspaceMake(small_storage[:], spec.width, spec.height)
    for k in 0 ..< width * height { full.y[k], full.i[k], full.q[k] = 0.5, 0, 0 }
    CaptureFromYiq({full.y, full.i, full.q}, width, height, {small.y, small.i, small.q}, spec.width, spec.height, full.scratch, spec.aliasing, spec.one_chip, spec.one_field)
    EffectRunCaptured(&full, &small, &settings, .BOTH, 0, {1, 1})
    for y in 0 ..< height { for x in 0 ..< width {
        r, g, b := YiqToRgb(full.y[y * width + x], full.i[y * width + x], full.q[y * width + x])
        testing.expectf(t, abs(r - 0.5) < 0.1 && abs(g - 0.5) < 0.1 && abs(b - 0.5) < 0.1, "(%d, %d) is %v %v %v", x, y, r, g, b)
        if x % 4 != 0 { testing.expectf(t, full.y[y * width + x] == full.y[y * width + x - 1], "(%d, %d) is not the pixel of its capture cell", x, y) }
    } }
}
