// The NTSC effect (openfx/example_ntsc) for Godot, without anything of Godot in it: a look (the control values), the exact picture on the CPU and the numbers the shaders of the addon need.
package godot_ntsc

import "core:math"
import "core:strings"
import "core:testing"
import ntsc "../../openfx/example_ntsc"

// The parts of the effect, each with a switch of its own. `gpu`: the shaders of the addon draw it too (the others run only in `ProcessorProcess`).
Stage :: struct {
    name: string,
    control: ntsc.Control,
    gpu: bool,
}

STAGES :: [?]Stage{
    {"signal", .SIGNAL, true},
    {"vcr", .VCR_DECK, true},
    {"resolution", .RESOLUTION, true},
    {"crt", .CRT, true},
    {"rf", .RF, false},
    {"tv", .TV, false},
    {"camera", .CAMERA, false},
    {"compression", .COMPRESSION, false},
}

// Numbers of the shaders, the order of `p[]` in addons/ntsc/shaders/ntsc_core.gdshaderinc (vec4 each)
GPU_PARAMETER_FLOATS :: 11 * 4

MAX_SIZE :: 4096            // pixels a side that `ProcessorProcess` takes

Processor :: struct {
    values: ntsc.ControlValues,
    settings: ntsc.Settings,
    dirty: bool,                    // `values` changed since `settings` was made
    threads: int,
    pool: ntsc.Pool,
    pool_made: bool,
    // buffers of the CPU path, remade only when the size changes
    width, height: int,
    capture: ntsc.CaptureSpec,
    storage, small_storage, row: []f32,
    workspace, small: ntsc.Workspace,
}

ProcessorInit :: proc(processor: ^Processor, threads: int = 4) {
    processor.values = ntsc.ControlDefaults()
    processor.threads = clamp(threads, 1, ntsc.POOL_MAX)
    processor.dirty = true
}

ProcessorDestroy :: proc(processor: ^Processor) {
    if processor.pool_made { ntsc.PoolDestroy(&processor.pool) }
    delete(processor.storage)
    delete(processor.small_storage)
    delete(processor.row)
    processor^ = {}
}

ProcessorSetThreads :: proc(processor: ^Processor, threads: int) {
    wanted: int = clamp(threads, 1, ntsc.POOL_MAX)
    if wanted == processor.threads { return }
    if processor.pool_made { ntsc.PoolDestroy(&processor.pool) }
    processor.pool_made = false
    processor.threads = wanted
}

// The threads are made at the first use and kept
@(private="file")
processorRunner :: proc(processor: ^Processor) -> ntsc.Runner {
    if !processor.pool_made {
        ntsc.PoolInit(&processor.pool, processor.threads)
        processor.pool_made = true
    }
    return ntsc.PoolRunner(&processor.pool)
}

ControlFind :: proc(name: string) -> (control: ntsc.Control, found: bool) {
    for info, candidate in ntsc.CONTROLS {
        if string(info.name) == name { return candidate, true }
    }
    return {}, false
}

ProcessorSet :: proc(processor: ^Processor, name: string, value: f64) -> bool {
    control: ntsc.Control = ControlFind(name) or_return
    processor.values[control] = ntsc.ControlClamp(control, value)
    processor.dirty = true
    return true
}

ProcessorReset :: proc(processor: ^Processor) {
    processor.values = ntsc.ControlDefaults()
    processor.dirty = true
}

// A preset of ntsc-rs or a look of NTSCRT (its JSON text); returns the number of controls it named, -1 when it is neither
ProcessorLoadLook :: proc(processor: ^Processor, text: string) -> int {
    values: ntsc.ControlValues = ntsc.ControlDefaults()
    named, ok := ntsc.PresetRead(text, &values)
    if !ok { return -1 }
    processor.values = values
    processor.dirty = true
    return named
}

ProcessorStageSet :: proc(processor: ^Processor, stage: string, on: bool) -> bool {
    for s in STAGES {
        if s.name != stage { continue }
        processor.values[s.control] = 1 if on else 0
        processor.dirty = true
        return true
    }
    return false
}

ProcessorStageOn :: proc(processor: ^Processor, stage: string) -> bool {
    for s in STAGES {
        if s.name == stage { return processor.values[s.control] >= 0.5 }
    }
    return false
}

ProcessorSettings :: proc(processor: ^Processor) -> ^ntsc.Settings {
    if processor.dirty {
        processor.settings = ntsc.SettingsFromValues(processor.values)
        processor.dirty = false
    }
    return &processor.settings
}

// The exact effect on a picture of RGBA bytes (sRGB, rows from the top), in place; alpha is kept. `frame` moves the noise, the tape and the television.
// Keyframes and datamosh (compression over several frames) are not applied: they need the frames before.
ProcessorProcess :: proc(processor: ^Processor, rgba: []u8, width, height, frame: int) -> bool {
    if width < 8 || height < 8 || width > MAX_SIZE || height > MAX_SIZE || len(rgba) != width * height * 4 || frame < 0 { return false }
    settings: ^ntsc.Settings = ProcessorSettings(processor)
    runner: ntsc.Runner = processorRunner(processor)
    // the planes are made once for a size and a kind of capture
    capture: ntsc.CaptureSpec = ntsc.CaptureSpecMake(settings, width, height)
    alias: bool = ntsc.AliasWanted(settings.resolution) && !capture.wanted
    if width != processor.width || height != processor.height || capture != processor.capture {
        delete(processor.storage)
        delete(processor.small_storage)
        delete(processor.row)
        processor.small_storage = nil
        processor.small = {}
        processor.width, processor.height, processor.capture = width, height, capture
        processor.storage = make([]f32, ntsc.WorkspaceFloats(width, height, false, false, true))
        processor.row = make([]f32, width * 4)
        if capture.wanted {
            processor.small_storage = make([]f32, ntsc.WorkspaceFloats(capture.width, capture.height))
            processor.small = ntsc.WorkspaceMake(processor.small_storage, capture.width, capture.height)
        }
    }
    processor.workspace = ntsc.WorkspaceMake(processor.storage, width, height, alias)
    workspace: ^ntsc.Workspace = &processor.workspace
    field: ntsc.Field = ntsc.FieldOf(settings.use_field, frame)
    interleaved: bool = field == .INTERLEAVED_UPPER || field == .INTERLEAVED_LOWER
    if capture.wanted && interleaved { field = .BOTH }
    for y in 0 ..< height {
        source: []u8 = rgba[y * width * 4:][:width * 4]
        for &value, k in processor.row { value = f32(source[k]) / 255 }
        ntsc.FieldLoadRow(workspace, ntsc.Field.BOTH if capture.wanted else field, y, processor.row)
    }
    if capture.wanted {
        small: ^ntsc.Workspace = &processor.small
        ntsc.CaptureFromYiq({workspace.y, workspace.i, workspace.q}, width, height, {small.y, small.i, small.q}, capture.width, capture.height, workspace.scratch, capture.aliasing, capture.one_chip, capture.one_field, runner)
        ntsc.EffectRunCaptured(workspace, small, settings, field, frame, {1, 1}, runner)
    } else {
        ntsc.EffectRun(workspace, settings, field, frame, {1, 1}, runner)
    }
    for y in 0 ..< height {
        ntsc.FieldStoreRow(workspace, y, processor.row)
        target: []u8 = rgba[y * width * 4:][:width * 4]
        for x in 0 ..< width {
            for k in 0 ..< 3 { target[x * 4 + k] = u8(clamp(processor.row[x * 4 + k] * 255 + 0.5, 0, 255)) }
        }
    }
    return true
}

// The numbers of the look for a shader that draws `width` x `height` pixels. Everything that is a length is a share of the picture, so a look is the same at any size.
// The signal stage is an approximation (a shader cannot afford the composite signal): blur, delay, noise and sharpening of the same sizes.
ProcessorGpuParameters :: proc(processor: ^Processor, width, height, frame: int, p: []f32) {
    assert(len(p) >= GPU_PARAMETER_FLOATS && width > 0 && height > 0)
    s: ^ntsc.Settings = ProcessorSettings(processor)
    for &value in p { value = 0 }
    // p0: the low resolution picture (0: none), the frame, the cassette
    if s.resolution.enabled {
        dw: int = clamp(s.resolution.width, 2, width)
        dh: int = clamp(2 * int(math.round(f32(height) * f32(dw) / f32(width) / 2)), 2, height)       // as `resolutionSize`
        p[0], p[1] = f32(dw), f32(dh)
    }
    p[2], p[3] = f32(frame), f32(s.random_seed)
    // p1, p2: the signal. The chroma is band limited by the composite signal and much further by a tape
    chroma_blur: f32 = 0.0025
    luma_blur: f32 = 0
    if s.chroma_lowpass_in != .NONE || s.chroma_lowpass_out != .NONE { chroma_blur = 0.006 }
    if s.vhs.enabled {
        switch s.vhs.tape_speed {
        case .NONE:
        case .SP: chroma_blur, luma_blur = 0.011, 0.0016
        case .LP: chroma_blur, luma_blur = 0.013, 0.0022
        case .EP: chroma_blur, luma_blur = 0.016, 0.0028
        }
    }
    p[4] = chroma_blur
    p[5] = s.chroma_delay_horizontal / 640
    // the noise of the CPU is fractal noise times a quarter of the intensity: 0.4 of the intensity as the span of the shader's smooth noise gives the same deviation
    // (composite noise is in the signal before it is taken apart: it ends up in the brightness and, half as much, in the colour)
    composite: f32 = s.composite_noise.intensity if s.composite_noise.enabled else 0
    // the sharpening of a tape raises the noise that is already in the signal with the detail
    raised: f32 = 1 + (s.vhs.sharpen_intensity if s.vhs.enabled && s.vhs.sharpen else 0) * 1.5
    p[6] = 0.4 * ((s.luma_noise.intensity if s.luma_noise.enabled else 0) + composite * raised)
    p[7] = 0.4 * ((s.chroma_noise.intensity if s.chroma_noise.enabled else 0) + 0.5 * composite * raised)
    p[8] = s.composite_sharpening + (0.5 * s.vhs.sharpen_intensity if s.vhs.enabled && s.vhs.sharpen else 0)
    p[9] = 0.012 if s.chroma_demodulation == .BOX || s.chroma_demodulation == .NOTCH else 0.004           // dot crawl: what a weak filter leaves of the carrier
    p[10] = s.snow_intensity
    p[11] = luma_blur
    // p3: the tape
    if s.vcr.enabled {
        p[12] = ntsc.VCR_BANDWIDTH_SIGMA[clamp(s.vcr.generation, 0, 3)]
    }
    p[14] = 1 if s.crt.beam == .SMOOTH else 0
    p[15] = max(640 * s.chroma_noise.frequency, 4)           // cells of the colour noise across the picture
    // p8: the hue of every line jitters, and all of them are turned a little; where the beam of a scanline sits
    p[32], p[33], p[34] = s.chroma_phase_noise, s.chroma_phase_error, s.crt.scan_phase
    // p9, p10: the rows that a tape moves in the signal stage of ntsc-rs (not the deck of NTSCRT): edge wave, head switching, tracking noise
    if s.vhs.enabled && s.vhs.edge_wave {
        p[36], p[37], p[38] = s.vhs.edge_wave_intensity / 640, s.vhs.edge_wave_frequency, s.vhs.edge_wave_speed
    }
    if s.head_switching.enabled {
        p[39], p[40] = f32(max(s.head_switching.height - s.head_switching.offset, 0)) / 480, s.head_switching.horizontal_shift / 640
    }
    if s.tracking_noise.enabled {
        p[41], p[42], p[43] = f32(s.tracking_noise.height) / 480, s.tracking_noise.wave_intensity / 640, s.tracking_noise.noise_intensity
    }
    // p4 .. p7: the tube
    crt: ntsc.Crt = s.crt
    lines: int = crt.lines
    if lines <= 0 { lines = int(p[1]) if s.resolution.enabled else height }
    p[16], p[17], p[18], p[19] = crt.input_gamma, crt.output_gamma, crt.boost, f32(clamp(lines, 1, height))
    p[20], p[21], p[22], p[23] = crt.scan_min, crt.scan_max, f32(int(crt.mask)), crt.mask_dark
    p[24] = crt.mask_light
    if crt.curvature { p[25], p[26], p[27] = crt.warp_x, crt.warp_y, crt.corner_size }
    p[28], p[29], p[30], p[31] = crt.glow, crt.glow_radius, crt.corner_smooth, f32(max(crt.mask_size, 1))
}

// The tape of a frame for a shader: `rows * ntsc.VCR_GPU_ROW_FLOATS` numbers (ntsc.VcrGpuRows)
ProcessorTapeRows :: proc(processor: ^Processor, rows, frame: int, out: []f32) {
    vcr: ntsc.Vcr = ProcessorSettings(processor).vcr
    runner: ntsc.Runner
    // the table is made every frame of a game: shared over the threads. A deck that is off needs none.
    if vcr.enabled && processor.threads > 1 { runner = processorRunner(processor) }
    ntsc.VcrGpuRows(vcr, frame, rows, out, runner)
}

// One line a control, for a host that builds its own controls: "name|label|group|kind|min|max|default"
ControlLine :: proc(control: ntsc.Control, builder: ^strings.Builder) -> string {
    info: ntsc.ControlInfo = ntsc.CONTROLS[control]
    kinds: [ntsc.ControlKind]string
    for &name, kind in kinds { name = "int" if kind != .DOUBLE else "float" }
    strings.builder_reset(builder)
    strings.write_string(builder, string(info.name))
    strings.write_byte(builder, '|')
    strings.write_string(builder, string(info.label))
    strings.write_byte(builder, '|')
    strings.write_string(builder, string(info.group))
    strings.write_byte(builder, '|')
    strings.write_string(builder, kinds[info.kind])
    for value in ([3]f64{info.min, info.max, info.default}) {
        strings.write_byte(builder, '|')
        strings.write_f64(builder, value, 'g')
    }
    return strings.to_string(builder^)
}

@(private="file")
testPicture :: proc(width, height: int) -> []u8 {
    rgba: []u8 = make([]u8, width * height * 4, context.temp_allocator)
    for y in 0 ..< height {
        for x in 0 ..< width {
            k: int = (y * width + x) * 4
            rgba[k], rgba[k + 1], rgba[k + 2], rgba[k + 3] = u8(x * 255 / width), u8(y * 255 / height), 128, u8(x)
        }
    }
    return rgba
}

@(test)
test_a_look_changes_the_picture_keeps_alpha_and_is_the_same_on_any_number_of_threads :: proc(t: ^testing.T) {
    width, height :: 160, 120
    results: [2][]u8
    for threads, k in ([2]int{1, 5}) {
        processor: Processor
        ProcessorInit(&processor, threads)
        defer ProcessorDestroy(&processor)
        testing.expect(t, ProcessorSet(&processor, "vcr_deck", 1) && ProcessorSet(&processor, "vcr_wear", 0.6) && ProcessorStageSet(&processor, "crt", true))
        testing.expect(t, !ProcessorSet(&processor, "no_such_control", 1) && !ProcessorStageSet(&processor, "nothing", true))
        results[k] = testPicture(width, height)
        testing.expect(t, ProcessorProcess(&processor, results[k], width, height, 4))
        testing.expect(t, !ProcessorProcess(&processor, results[k], width, height + 1, 4), "a size that does not match is refused")
    }
    source: []u8 = testPicture(width, height)
    changed, alpha, differ: int
    for value, k in results[0] {
        if k % 4 == 3 { if value != source[k] { alpha += 1 } } else if value != source[k] { changed += 1 }
        if value != results[1][k] { differ += 1 }
    }
    testing.expectf(t, changed > width * height && alpha == 0 && differ == 0, "changed %d, alpha %d, differ %d", changed, alpha, differ)
}

@(test)
test_switched_off_stages_leave_the_picture_and_the_shaders_get_nothing_for_them :: proc(t: ^testing.T) {
    width, height :: 64, 48
    processor: Processor
    ProcessorInit(&processor, 1)
    defer ProcessorDestroy(&processor)
    for stage in STAGES { ProcessorStageSet(&processor, stage.name, false) }
    rgba: []u8 = testPicture(width, height)
    testing.expect(t, ProcessorProcess(&processor, rgba, width, height, 0))
    source: []u8 = testPicture(width, height)
    worst: int
    for value, k in rgba { worst = max(worst, abs(int(value) - int(source[k]))) }
    testing.expectf(t, worst <= 1, "nothing on: the picture stays (worst %d)", worst)
    p: [GPU_PARAMETER_FLOATS]f32
    ProcessorGpuParameters(&processor, width, height, 0, p[:])
    testing.expect(t, p[0] == 0 && p[12] == 0, "no low resolution, no tape")
}

@(test)
test_an_ntscrt_look_loads :: proc(t: ^testing.T) {
    processor: Processor
    ProcessorInit(&processor)
    defer ProcessorDestroy(&processor)
    look: string = #load("../../openfx/example_ntsc/presets/ntscrt/dirty_vcr.json", string)
    testing.expect(t, ProcessorLoadLook(&processor, look) > 10)
    testing.expect(t, ProcessorStageOn(&processor, "vcr") && ProcessorStageOn(&processor, "crt"))
    testing.expect_value(t, ProcessorLoadLook(&processor, "not json"), -1)
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    testing.expect(t, strings.has_prefix(ControlLine(.VCR_DECK, &builder), "vcr_deck|VCR deck|"))
}
