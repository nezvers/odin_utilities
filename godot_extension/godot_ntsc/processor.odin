// The NTSC effect (openfx/example_ntsc) for Godot, without anything of Godot in it: a look (the control values), the exact picture on the CPU and the numbers the shaders of the addon need.
package godot_ntsc

import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import ntsc "../../openfx/example_ntsc"

// The parts of the effect, each with a switch of its own. `gpu`: the shaders of the addon draw it too (the others run only in `ProcessorProcess`; of rf the shaders draw the ghost alone, of camera and
// compression only the compositor draws them).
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
    {"tv", .TV, true},
    {"camera", .CAMERA, true},
    {"compression", .COMPRESSION, true},
}

// Numbers of the shaders, the order of `p[]` in addons/ntsc/shaders/ntsc_core.gdshaderinc (vec4 each)
GPU_PARAMETER_FLOATS :: 26 * 4
TABLE_ROW_FLOATS :: ntsc.VCR_GPU_ROW_FLOATS + ntsc.TV_GPU_ROW_FLOATS     // the tape, then the television: four texels a row
LUMA_TAPS :: 12
CHROMA_TAPS :: 6

MAX_SIZE :: 4096            // pixels a side that `ProcessorProcess` takes

SIGNAL_SIZES :: 4

// The measurements of the signal for one size of picture
ShaderSignal :: struct {
    size: [2]int,                                   // {0, 0}: empty
    taps: [(LUMA_TAPS / 2 + CHROMA_TAPS) * 4]f32,
    noise_luma, noise_color, noise_cells: f32,      // amplitudes of the shader's noise and cells of its luma noise across the picture
    ghost: Ghost,
    leak: [2]f32,                                   // of the filtered colour: Q into I, I into Q
}

Processor :: struct {
    values: ntsc.ControlValues,
    settings: ntsc.Settings,
    dirty: bool,                    // `values` changed since `settings` was made
    threads: int,
    pool: ntsc.Pool,
    pool_made: bool,
    // what the signal does, for the shaders, at the sizes asked for lately (a screen effect and a television in the world can share a look): measured again when the settings change
    signals: [SIGNAL_SIZES]ShaderSignal,
    signal_next: int,
    // buffers of the CPU path, remade only when the size changes
    width, height: int,
    capture: ntsc.CaptureSpec,
    storage, small_storage, row: []f32,
    workspace, small: ntsc.Workspace,
    history: History,                   // the pictures given before (history.odin)
    // the datamosh hold of the game (ProcessorSetHold): not a control, so a look and a reset leave it alone
    hold: bool,
    hold_from, hold_until: int,
    hold_base: []u8,                    // RGBA8 picture of the screen the hold starts from (ProcessorSetHoldBase), at the size it was taken
    hold_base_size: [2]int,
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
    HistoryDestroy(&processor.history)
    processor^ = {}
}

ProcessorSetThreads :: proc(processor: ^Processor, threads: int) {
    wanted: int = clamp(threads, 1, ntsc.POOL_MAX)
    if wanted == processor.threads { return }
    if processor.pool_made { ntsc.PoolDestroy(&processor.pool) }
    processor.pool_made = false
    processor.threads = wanted
}

@(private="file")
processorSignal :: proc(processor: ^Processor, width, height: int) -> ^ShaderSignal {
    for &known in processor.signals {
        if known.size == {width, height} { return &known }
    }
    signal: ^ShaderSignal = &processor.signals[processor.signal_next]
    processor.signal_next = (processor.signal_next + 1) % SIGNAL_SIZES
    s: ^ntsc.Settings = ProcessorSettings(processor)
    luma, i, q: Response
    signal.leak.x, signal.leak.y = SignalResponse(s, height, &luma, &i, &q)
    // the blur of the deck of NTSCRT, when it is on, is in the same taps: a Gaussian along the row with the spread of its filters
    if s.vcr.enabled {
        sigma: f32 = math.sqrt(ntsc.VcrLumaSpread(s.vcr, width))
        if sigma > 0.3 {
            kernel: [33]f32
            sum: f32
            reach: int = min(int(2.5 * sigma + 0.5), 16)
            for k in -reach ..= reach {
                kernel[k + 16] = math.exp(-0.5 * f32(k * k) / (sigma * sigma))
                sum += kernel[k + 16]
            }
            narrow: Response = luma
            for &v, at in luma {
                v = 0
                for k in -reach ..= reach { v += narrow[clamp(at + k, 0, RESPONSE_LENGTH - 1)] * kernel[k + 16] / sum }
            }
        }
    }
    // and the running mean of the deck over the colour: out[x] = the mean of in[x - n / 2 ..< x - n / 2 + n], so a spike arrives n / 2 - n + 1 .. n / 2 samples late
    if s.vcr.enabled {
        n: int = ntsc.VcrChromaBlur(s.vcr)
        if n > 1 {
            for plane in ([2]^Response{&i, &q}) {
                narrow: Response = plane^
                for &v, at in plane {
                    v = 0
                    for delay in n / 2 - n + 1 ..= n / 2 { v += narrow[clamp(at - delay, 0, RESPONSE_LENGTH - 1)] / f32(n) }
                }
            }
        }
    }
    offsets, weights: [LUMA_TAPS]f32
    ResponseTaps({&luma}, offsets[:], {weights[:]})
    for t in 0 ..< LUMA_TAPS { signal.taps[2 * t], signal.taps[2 * t + 1] = offsets[t], weights[t] }
    places, of_i, of_q: [CHROMA_TAPS]f32
    ResponseTaps({&i, &q}, places[:], {of_i[:], of_q[:]})
    for t in 0 ..< CHROMA_TAPS {
        v: []f32 = signal.taps[2 * LUMA_TAPS + 4 * t:][:4]
        v[0], v[1], v[2], v[3] = places[t], of_i[t], of_q[t], 0
    }
    // the smooth noise of the shader has a standard deviation of 0.248 of its amplitude; its cells grow with the correlation, never to a whole pixel (every sample would sit at the same place of a cell)
    luma_std, color_std, alike := SignalNoise(s, height)
    signal.noise_luma, signal.noise_color = luma_std / 0.248, color_std / 0.248
    signal.noise_cells = f32(width) / (1.37 + 2 * alike)
    signal.ghost, _ = SignalGhost(s, height)
    signal.size = {width, height}
    return signal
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
        processor.signals = {}
    }
    processor.settings.compression.hold, processor.settings.compression.hold_from, processor.settings.compression.hold_until = processor.hold, processor.hold_from, processor.hold_until
    return &processor.settings
}

// The picture of the screen a hold starts from (RGBA8, `width` x `height`); empty ends its use. Used by the exact effect when the size of the picture is the same.
ProcessorSetHoldBase :: proc(processor: ^Processor, rgba: []u8, width, height: int) {
    delete(processor.hold_base)
    processor.hold_base = nil
    if len(rgba) == width * height * 4 && width > 0 { processor.hold_base = slice.clone(rgba) }
    processor.hold_base_size = {width, height}
    processor.history.mosh = {}
}

// The decoder holds from `from` on: it shows the picture of that frame dragged by the motion of the frames after it, until a whole picture arrives at `until` (0: it goes on). `from` below 0
// ends it. The history of the frames is kept while it is on.
ProcessorSetHold :: proc(processor: ^Processor, from, until: int) {
    processor.hold = from >= 0
    processor.hold_from = max(from, 0)
    processor.hold_until = until if until > from else 0
}

// The exact effect on a picture of RGBA bytes (sRGB, rows from the top), in place; alpha is kept. `frame` moves the noise, the tape and the television.
// What needs the frames before (keyframes and datamosh, lost blocks that show the last picture, the buffer of the bitrate limit, woven fields, a slow camera) works on the pictures of the calls
// before: give the frames of a clip in order (history.odin). `source_rate`: frames a second of the clip.
ProcessorProcess :: proc(processor: ^Processor, rgba: []u8, width, height, frame: int, source_rate: f32 = 30) -> bool {
    if width < 8 || height < 8 || width > MAX_SIZE || height > MAX_SIZE || len(rgba) != width * height * 4 || frame < 0 { return false }
    // a copy: the frame decides some of the compression's numbers
    settings: ntsc.Settings = ProcessorSettings(processor)^
    runner: ntsc.Runner = processorRunner(processor)
    temporal: Temporal = TemporalOf(&settings, frame, source_rate)
    settings.compression.key_frame = temporal.comp.key_frame
    settings.compression.buffer_frames = temporal.comp.buffer_frames
    history: ^History = &processor.history
    HistoryRemember(history, temporal, rgba, width, height, frame)
    field: ntsc.Field = ntsc.FieldOf(settings.use_field, frame)
    interleaved: bool = field == .INTERLEAVED_UPPER || field == .INTERLEAVED_LOWER
    // the camera and the codec work on the capture picture when it is smaller (the same exceptions as the plug-in's)
    capture: ntsc.CaptureSpec = ntsc.CaptureSpecMake(&settings, width, height)
    capture.wanted = capture.wanted && !temporal.woven && !(interleaved && settings.signal) && !temporal.rate && !temporal.video
    if capture.wanted && interleaved { field = .BOTH }
    alias: bool = ntsc.AliasWanted(settings.resolution) && !capture.wanted
    replays: bool = temporal.mosh || temporal.rate || temporal.video
    sense_first: bool = temporal.woven && settings.camera.sensor != .THREE_CHIPS && field == .BOTH && height >= ntsc.SENSOR_MIN_ROWS
    // the planes are made once for a size and a kind of capture
    floats: int = ntsc.WorkspaceFloats(width, height, temporal.previous || sense_first || capture.wanted, replays && !capture.wanted, true)
    small_floats: int = ntsc.WorkspaceFloats(capture.width, capture.height, temporal.previous, temporal.mosh) if capture.wanted else 0
    if width != processor.width || height != processor.height || capture != processor.capture || floats != len(processor.storage) || small_floats != len(processor.small_storage) {
        delete(processor.storage)
        delete(processor.small_storage)
        delete(processor.row)
        processor.small_storage = nil
        processor.small = {}
        processor.width, processor.height, processor.capture = width, height, capture
        processor.storage = make([]f32, floats)
        processor.row = make([]f32, width * 4)
        if capture.wanted { processor.small_storage = make([]f32, small_floats) }
        history.mosh, history.rate, history.video = {}, {}, {}
    }
    processor.workspace = ntsc.WorkspaceMake(processor.storage, width, height, alias)
    workspace: ^ntsc.Workspace = &processor.workspace
    if capture.wanted { processor.small = ntsc.WorkspaceMake(processor.small_storage, capture.width, capture.height) }
    small: ^ntsc.Workspace = &processor.small

    // a slow camera shows the picture it took last, when that one was given
    at: sourceAt = {history = history, row = processor.row, width = width, height = height, field = field, capture = capture, settings = &settings, rate = temporal.source_rate,
                    workspace = workspace, runner = runner, base = processor.hold_base if processor.hold else nil}
    source: []u8 = rgba
    if held, found := HistoryFind(history, sourceHeld(&at, frame)); found { source = held }
    load: ntsc.Field = .BOTH if capture.wanted else field
    PictureLoad(source, width, height, load, {workspace.y, workspace.i, workspace.q}, processor.row)
    if temporal.woven { processorWeave(processor, &at, frame, sense_first) }
    if temporal.rate {
        planes: ntsc.MoshPlanes = workspace.mosh
        fill, shown, ok := ntsc.RateReplay(settings.compression, temporal.interval, frame, width, ntsc.FieldRows(field, height), &planes, sourceLoad, &at, runner,
                                           &history.rate, HistoryKey(&processor.values, 1))
        if ok {
            settings.compression.fill = f32(fill)
            if shown != frame {
                // the codec sent nothing: the decoder shows the frame it had
                if held, found := HistoryFind(history, sourceHeld(&at, shown)); found {
                    PictureLoad(held, width, height, load, {workspace.y, workspace.i, workspace.q}, processor.row)
                    workspace.sensed = false
                }
            }
        }
    }
    seed: u64 = u64(u32(settings.random_seed))
    if capture.wanted {
        // the picture itself is scaled first: the room `previous` holds the frame before while the replays load
        ntsc.CaptureFromYiq({workspace.y, workspace.i, workspace.q}, width, height, {small.y, small.i, small.q}, capture.width, capture.height, workspace.scratch, capture.aliasing,
                            capture.one_chip, capture.one_field, runner)
        if temporal.previous && !(HistoryHasBefore(history, frame) && sourceLoad(&at, frame - 1, small.previous)) { small.previous = {} }
        history.mosh = {}
        if temporal.mosh {
            planes: ntsc.MoshPlanes = small.mosh
            if ntsc.MoshReplay(temporal.comp, temporal.interval, frame, capture.width, capture.height, &planes, small.scratch, small.previous, seed, 1, sourceLoad, &at, runner, load_base = baseLoad) {
                small.mosh = planes
                small.mosh.active = true
            }
        }
        ntsc.EffectRunCaptured(workspace, small, &settings, field, frame, {1, 1}, runner)
    } else {
        if temporal.previous && !(HistoryHasBefore(history, frame) && sourceLoad(&at, frame - 1, workspace.previous)) { workspace.previous = {} }
        if temporal.mosh {
            planes: ntsc.MoshPlanes = workspace.mosh
            frame_mul: int = 2 if interleaved else 1
            if ntsc.MoshReplay(temporal.comp, temporal.interval, frame, width, height, &planes, workspace.scratch, workspace.previous, seed, frame_mul, sourceLoad, &at, runner,
                               &history.mosh, HistoryKey(&processor.values, frame_mul, settings.compression), baseLoad) {
                workspace.mosh = planes
                workspace.mosh.active = true
            }
        }
        if temporal.video {
            planes: ntsc.MoshPlanes = workspace.mosh
            if ntsc.Video1Replay(settings.compression, temporal.interval, frame, width, ntsc.FieldRows(field, height), &planes, sourceLoad, &at, runner,
                                 &history.video, HistoryKey(&processor.values, 1)) {
                workspace.mosh.reference = true
            }
        }
        ntsc.EffectRun(workspace, &settings, field, frame, {1, 1}, runner)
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

// What loading a picture of an earlier frame needs
@(private="file")
sourceAt :: struct {
    history: ^History,
    row: []f32,
    width, height: int,
    field: ntsc.Field,
    capture: ntsc.CaptureSpec,      // when wanted, the pictures of the replays are scaled to the capture picture (through the planes `previous` of the picture, which are the room of that)
    settings: ^ntsc.Settings,
    rate: f32,
    workspace: ^ntsc.Workspace,
    runner: ntsc.Runner,
    base: []u8,                     // the picture a hold from the screen starts from (RGBA8 at this size), else empty
}

// The picture a hold from the screen starts from, as the source is loaded (a callback of MoshReplay); false when there is none at this size
@(private="file")
baseLoad :: proc(user: rawptr, frame: int, into: [3][]f32) -> bool {
    at: ^sourceAt = cast(^sourceAt)user
    if len(at.base) != at.width * at.height * 4 { return false }
    if !at.capture.wanted {
        PictureLoad(at.base, at.width, at.height, at.field, into, at.row)
        return true
    }
    full: ^ntsc.Workspace = at.workspace
    PictureLoad(at.base, at.width, at.height, .BOTH, full.previous, at.row)
    c: ntsc.CaptureSpec = at.capture
    ntsc.CaptureFromYiq(full.previous, at.width, at.height, into, c.width, c.height, full.scratch, c.aliasing, c.one_chip, c.one_field, at.runner)
    return true
}

// The frame a slow camera shows at `frame`
@(private="file")
sourceHeld :: proc(at: ^sourceAt, frame: int) -> int {
    camera: ^ntsc.Camera = &at.settings.camera
    if !camera.enabled || camera.frame_rate <= 0 { return frame }
    return int(ntsc.FrameHoldTime(f64(frame), f64(camera.frame_rate), f64(at.rate)))
}

@(private="file")
sourceLoad :: proc(user: rawptr, frame: int, into: [3][]f32) -> bool {
    at: ^sourceAt = cast(^sourceAt)user
    pixels, found := HistoryFind(at.history, sourceHeld(at, frame))
    if !found { return false }
    if !at.capture.wanted {
        PictureLoad(pixels, at.width, at.height, at.field, into, at.row)
        return true
    }
    full: ^ntsc.Workspace = at.workspace
    PictureLoad(pixels, at.width, at.height, .BOTH, full.previous, at.row)
    c: ntsc.CaptureSpec = at.capture
    ntsc.CaptureFromYiq(full.previous, at.width, at.height, into, c.width, c.height, full.scratch, c.aliasing, c.one_chip, c.one_field, at.runner)
    return true
}

// An interlaced camera: the odd lines come from the frame before. A one chip sensor reads each frame first.
@(private="file")
processorWeave :: proc(processor: ^Processor, at: ^sourceAt, frame: int, sense_first: bool) {
    workspace: ^ntsc.Workspace = at.workspace
    camera: ntsc.Camera = at.settings.camera
    pixels, found := HistoryFind(at.history, sourceHeld(at, frame) - 1)    // the plug-in asks for the frame before the one the camera took
    if !found { return }
    plane: int = at.width * at.height
    // without the room for a picture before, one is made for this frame
    earlier: [3][]f32 = workspace.previous
    if earlier[0] == nil {
        room: []f32 = make([]f32, 3 * plane, context.temp_allocator)
        earlier = {room[:plane], room[plane:2 * plane], room[2 * plane:]}
    }
    PictureLoad(pixels, at.width, at.height, at.field, earlier, at.row)
    if sense_first {
        now: ntsc.Rows = ntsc.WorkspaceRows(workspace, 0, workspace.height)
        ntsc.passCameraSensor(&now, camera.sensor, at.runner)
        sensed: ntsc.Rows = now
        sensed.y, sensed.i, sensed.q = earlier[0], earlier[1], earlier[2]
        ntsc.passCameraSensor(&sensed, camera.sensor, at.runner)
        workspace.sensed = true
    }
    planes: [3][]f32 = {workspace.y, workspace.i, workspace.q}
    for channel, p in planes {
        ntsc.CameraWeave(channel, earlier[p], workspace.scratch, at.width, at.height, camera.fields)
        copy(channel, workspace.scratch)
    }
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
    // p1, p2: noise of the signal (its filters are p11 on)
    p[10] = s.snow_intensity
    p[100] = s.snow_anisotropy
    // p3: the tape
    if s.vcr.enabled {
        // without the signal's taps the shader blurs with three samples (1 2 1) this far apart: their spread is half the distance squared
        p[12] = math.sqrt(2 * ntsc.VcrLumaSpread(s.vcr, width)) / f32(width)
        // 0.2487 is the standard deviation of the smooth noise of the shaders, added for two rows
        p[4] = ntsc.VcrColorGrain(s.vcr, frame) / 0.2487
        // p23.w: the samples the deck averages the colour over (with the signal its taps have it already)
        p[95] = f32(ntsc.VcrChromaBlur(s.vcr))
    }
    p[14] = 1 if s.crt.beam == .SMOOTH else 0
    p[15] = max(640 * s.chroma_noise.frequency, 4)           // cells of the colour noise across the picture
    // p8: the hue of every line jitters, and all of them are turned a little; where the beam of a scanline sits
    p[32], p[33], p[34] = s.chroma_phase_noise, s.chroma_phase_error, s.crt.scan_phase
    if s.chroma_vert_blend { p[32] *= 0.707 }      // two rows with their own jitter, averaged
    if s.tv.enabled && s.tv.simulate { p[35] = 1 }       // p8.w: a shifted row wraps around (else black comes in)
    // p9, p10: the rows that a tape moves in the signal stage of ntsc-rs (not the deck of NTSCRT): edge wave, head switching, tracking noise
    if s.vhs.enabled && s.vhs.edge_wave {
        // 0.83: the smooth noise of the shader reaches further than the exact one (fitted)
        p[36], p[37], p[38] = s.vhs.edge_wave_intensity * 0.83 / 640, s.vhs.edge_wave_frequency, s.vhs.edge_wave_speed
    }
    if s.head_switching.enabled {
        p[39], p[40] = f32(max(s.head_switching.height - s.head_switching.offset, 0)) / 480, s.head_switching.horizontal_shift / 640
        // p25.w: the share of the artifact that is off screen (the shift at the bottom row is not zero)
        if s.head_switching.height > 0 { p[103] = f32(s.head_switching.offset) / f32(s.head_switching.height) }
    }
    if s.tracking_noise.enabled {
        // the wave is a quarter of its intensity in samples at the bottom
        p[41], p[42], p[43] = f32(s.tracking_noise.height) / 480, s.tracking_noise.wave_intensity * 0.25 / 640, s.tracking_noise.noise_intensity
        p[101], p[102] = s.tracking_noise.snow_intensity, s.tracking_noise.snow_anisotropy
    }
    // p11 .. p16: the luma, two samples a vector (offset in samples, weight); p17 .. p22: the colour, one a vector (offset, weight of I, weight of Q)
    if s.signal {
        signal: ^ShaderSignal = processorSignal(processor, width, height)
        copy(p[44:92], signal.taps[:])
        // p23, p24: the ghost of the aerial
        p[92], p[93], p[94] = signal.ghost.offset, signal.ghost.luma, signal.ghost.direct
        copy(p[96:100], signal.ghost.color[:])
        p[6], p[7], p[8] = signal.noise_luma, signal.noise_color, signal.noise_cells
        p[9], p[11] = signal.leak.x, signal.leak.y
        processorRows(s, height, p)
        // the low resolution picture is made of the signal: a method that averages a block takes noise and jitter with it, nearest keeps them (the shader reads them once a block)
        if s.resolution.enabled && s.resolution.method != .NEAREST && s.resolution.method != .NEAREST_AA {
            wide, tall: f32 = f32(width) / max(p[0], 1), f32(height) / max(p[1], 1)
            rows: f32 = 1 / math.sqrt(max(tall, 1))
            p[6] *= rows / math.sqrt(max(wide / (f32(width) / signal.noise_cells), 1))
            p[7] *= rows
            p[32] *= rows
        }
    }
    // p4 .. p7: the tube
    crt: ntsc.Crt = s.crt
    lines: int = crt.lines
    if lines <= 0 { lines = int(p[1]) if s.resolution.enabled else height }
    p[16], p[17], p[18], p[19] = crt.input_gamma, crt.output_gamma, crt.boost, f32(clamp(lines, 1, height))
    p[20], p[21], p[22], p[23] = crt.scan_min, crt.scan_max, f32(int(crt.mask)), crt.mask_dark
    p[24] = crt.mask_light
    p[13] = crt.scan_shape          // of the tube's style when one is chosen, not of the control
    if crt.curvature { p[25], p[26], p[27] = crt.warp_x, crt.warp_y, crt.corner_size }
    p[28], p[29], p[30], p[31] = crt.glow, crt.glow_radius, crt.corner_smooth, f32(max(crt.mask_size, 1))
    // p1.y: a late glow is the glow of the masked picture, so the shader needs how much light the mask leaves on average
    if crt.glow_late { p[5] = maskMean(crt, width) }
}

// What the signal stage does from row to row, in the free fourth numbers of the colour's samples (p17.w on): the shaders read other rows for it. Lengths are shares of the height.
@(private="file")
processorRows :: proc(s: ^ntsc.Settings, height: int, p: []f32) {
    // with fields the chain sees every other row of the picture
    step: f32 = (1 if s.use_field == .BOTH else 2) / f32(height)
    down: int = int(math.round(f32(s.chroma_delay_vertical) * ntsc.ContextMake(s, height, 0, {1, 1}).vertical_scale))
    p[71] = f32(down) * step                                        // the colour comes from this far above
    // a row averaged with the one above it is read halfway between them
    if s.chroma_vert_blend { p[75] += 0.5 * step }
    #partial switch s.chroma_demodulation {
    case .ONE_LINE_COMB:                                            // the colour carrier cancels against the row above, which blurs both downwards
        p[75] += 0.5 * step
        p[79] = 0.5 * step
    case .TWO_LINE_COMB:                                            // 1 2 1 with the rows above and below: two reads half a row to each side
        p[83] = 0.5 * step
    }
    if s.vhs.enabled { p[87] = s.vhs.chroma_loss }                  // the chance that a row loses its colour
}

// The mean gain of the phosphor mask over the screen (its patterns repeat within 24 x 24 pixels of a phosphor)
@(private="file")
maskMean :: proc(crt: ntsc.Crt, width: int) -> f32 {
    sum: f32
    count: int
    for y in 0 ..< 24 * max(crt.mask_size, 1) {
        row := ntsc.crtMaskRowMake(crt, y, width)
        for x in 0 ..< row.period {
            for channel in 0 ..< 3 {
                sum += row.gain[x][channel]
                count += 1
            }
        }
    }
    return sum / f32(max(count, 1))
}

// The rows of a frame for a shader: `rows * TABLE_ROW_FLOATS` numbers, the tape (ntsc.VcrGpuRows) then the television (ntsc.TvGpuRows) of each
ProcessorTapeRows :: proc(processor: ^Processor, rows, frame: int, out: []f32) {
    settings: ^ntsc.Settings = ProcessorSettings(processor)
    runner: ntsc.Runner
    // the table is made every frame of a game: shared over the threads. A deck that is off needs none.
    if settings.vcr.enabled && processor.threads > 1 { runner = processorRunner(processor) }
    ntsc.VcrGpuRows(settings.vcr, frame, rows, out, runner, TABLE_ROW_FLOATS)
    ntsc.TvGpuRows(settings, frame, rows, rows, out[ntsc.VCR_GPU_ROW_FLOATS:], TABLE_ROW_FLOATS)
}

// The capture of a frame for the compositor (ntsc.CaptureGpuData): false when the look has neither camera nor codec
ProcessorCapture :: proc(processor: ^Processor, width, height, frame: int, source_rate: f32, out: []f32) -> bool {
    return ntsc.CaptureGpuData(ProcessorSettings(processor), width, height, frame, source_rate, out)
}

// The numbers `ProcessorCompression` writes for a frame of this size, 0 when the look has no codec
ProcessorCompressionFloats :: proc(processor: ^Processor, width, height, frame: int, source_rate: f32 = 30) -> int {
    settings: ^ntsc.Settings = ProcessorSettings(processor)
    if !settings.compression.enabled || width <= 0 || height <= 0 { return 0 }
    cw, ch, _ := ntsc.CaptureSize(settings, width, height)
    comp, interval := processorCompressionAt(settings.compression, frame, source_rate)
    return ntsc.CompGpuFloats(comp, frame, cw, ch, interval)
}

// The codec of a frame for the compute shaders of the compositor (ntsc.CompGpuData). As in the exact effect, the codec works on the small picture of the downscale (ntsc.CaptureSize), whose size
// is in the data.
ProcessorCompression :: proc(processor: ^Processor, width, height, frame: int, out: []f32, source_rate: f32 = 30) {
    settings: ^ntsc.Settings = ProcessorSettings(processor)
    cw, ch, _ := ntsc.CaptureSize(settings, width, height)
    comp, interval := processorCompressionAt(settings.compression, frame, source_rate)
    ntsc.CompGpuData(comp, frame, cw, ch, out, interval)
}

// The compression of one frame: a keyframe arrives whole, as in the exact effect
@(private="file")
processorCompressionAt :: proc(compression: ntsc.Compression, frame: int, source_rate: f32) -> (comp: ntsc.Compression, interval: int) {
    comp = compression
    interval = ntsc.MoshInterval(comp.keyframes, f64(source_rate))
    comp.key_frame = ntsc.MoshIsKeyFrame(interval, frame) || (comp.hold && comp.hold_until == frame)
    comp.buffer_frames = ntsc.rateBufferFrames(comp.buffer, source_rate, interval)
    return
}

// One line a control, for a host that builds its own controls: "name|label|group|kind|min|max|default|logarithmic|options|hint". The kind is int, float, bool or choice; the options of a choice are
// separated by ';' (their names may have commas), its value is the number of the option.
ControlLine :: proc(control: ntsc.Control, builder: ^strings.Builder) -> string {
    info: ntsc.ControlInfo = ntsc.CONTROLS[control]
    kinds: [ntsc.ControlKind]string = {.INT = "int", .DOUBLE = "float", .BOOL = "bool", .CHOICE = "choice"}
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
    strings.write_string(builder, "|1|" if info.logarithmic else "|0|")
    options: ntsc.Options = info.options
    for option, k in options {
        if option == nil { break }
        if k > 0 { strings.write_byte(builder, ';') }
        strings.write_string(builder, string(option))
    }
    // last, so it can stay empty; no hint has a '|' (the test below)
    strings.write_byte(builder, '|')
    strings.write_string(builder, string(info.hint))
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
test_the_colour_blur_of_a_copy_is_in_both_ways_of_drawing :: proc(t: ^testing.T) {
    processor: ^Processor = new(Processor)
    defer free(processor)
    ProcessorInit(processor, 1)
    defer ProcessorDestroy(processor)
    // how wide the colour taps of I spread
    spread :: proc(p: []f32) -> f32 {
        sum, mean, square: f32
        for t in 0 ..< CHROMA_TAPS {
            offset, weight: f32 = p[68 + 4 * t], p[68 + 4 * t + 1]
            sum += weight
            mean += weight * offset
            square += weight * offset * offset
        }
        return square / sum - (mean / sum) * (mean / sum)
    }
    plain, copied: [GPU_PARAMETER_FLOATS]f32
    ProcessorSet(processor, "vcr_deck", 1)
    ProcessorGpuParameters(processor, 640, 480, 0, plain[:])
    ProcessorSet(processor, "vcr_generation", 3)
    ProcessorSet(processor, "vcr_speed", 2)
    ProcessorGpuParameters(processor, 640, 480, 0, copied[:])
    testing.expect_value(t, plain[95], 1)
    testing.expect_value(t, copied[95], 12)
    // a running mean of 12 samples has a variance of about 12
    testing.expectf(t, spread(copied[:]) > spread(plain[:]) + 6, "the colour of the signal is spread further: %.1f against %.1f", spread(copied[:]), spread(plain[:]))
}

@(test)
test_the_shaders_are_told_what_happens_from_row_to_row :: proc(t: ^testing.T) {
    processor: ^Processor = new(Processor)
    defer free(processor)
    ProcessorInit(processor, 1)
    defer ProcessorDestroy(processor)
    p: [GPU_PARAMETER_FLOATS]f32
    set :: proc(processor: ^Processor, p: []f32, demodulation: f64) {
        ProcessorSet(processor, "chroma_demodulation", demodulation)
        ProcessorGpuParameters(processor, 640, 480, 0, p)
    }
    ProcessorSet(processor, "use_field", 3)
    ProcessorSet(processor, "chroma_delay_vertical", 4)
    set(processor, p[:], 1)
    testing.expect(t, p[71] == 4.0 / 480 && p[75] == 0 && p[79] == 0 && p[83] == 0, "the colour comes from four rows up")
    ProcessorSet(processor, "use_field", 4)
    ProcessorSet(processor, "chroma_vert_blend", 1)
    set(processor, p[:], 2)
    // with fields a row of the chain is two of the picture: blend and one line comb each read half of that further up
    testing.expect(t, p[71] == 8.0 / 480 && p[75] == 2.0 / 480 && p[79] == 1.0 / 480 && p[83] == 0)
    set(processor, p[:], 3)
    testing.expect(t, p[75] == 1.0 / 480 && p[79] == 0 && p[83] == 1.0 / 480, "a two line comb reads to both sides")
    ProcessorSet(processor, "vhs", 1)
    ProcessorSet(processor, "vhs_chroma_loss", 0.25)
    set(processor, p[:], 1)
    testing.expect_value(t, p[87], 0.25)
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
    // an inspector splits the lines: ten parts each, and a choice names all its options
    for control in ntsc.Control {
        line: string = ControlLine(control, &builder)
        testing.expectf(t, strings.count(line, "|") == 9, "%s", line)
        info: ntsc.ControlInfo = ntsc.CONTROLS[control]
        if info.kind == .CHOICE { testing.expectf(t, strings.count(line[:len(line) - len(info.hint)], ";") == int(info.max), "%s", line) }
    }
}

@(test)
test_the_shader_numbers_of_the_signal_are_kept_for_several_sizes_and_forgotten_when_a_control_changes :: proc(t: ^testing.T) {
    processor: ^Processor = new(Processor)
    defer free(processor)
    ProcessorInit(processor, 1)
    defer ProcessorDestroy(processor)
    first, second, again: [GPU_PARAMETER_FLOATS]f32
    ProcessorGpuParameters(processor, 640, 480, 0, first[:])
    ProcessorGpuParameters(processor, 1920, 1080, 0, second[:])
    ProcessorGpuParameters(processor, 640, 480, 0, again[:])
    testing.expect(t, first == again && processor.signal_next == 2, "each size is measured once")
    testing.expect(t, ProcessorSet(processor, "composite_sharpening", 1.5))
    ProcessorGpuParameters(processor, 640, 480, 0, again[:])
    testing.expect(t, first != again, "a changed control is measured again")
}

@(test)
test_the_codec_works_on_the_small_picture_of_the_downscale :: proc(t: ^testing.T) {
    processor: ^Processor = new(Processor)
    defer free(processor)
    ProcessorInit(processor, 1)
    defer ProcessorDestroy(processor)
    testing.expect_value(t, ProcessorCompressionFloats(processor, 640, 480, 3), 0)
    testing.expect(t, ProcessorStageSet(processor, "compression", true) && ProcessorStageSet(processor, "resolution", true) && ProcessorSet(processor, "resolution_width", 320))
    data: []f32 = make([]f32, ProcessorCompressionFloats(processor, 1280, 960, 3), context.temp_allocator)
    ProcessorCompression(processor, 1280, 960, 3, data)
    testing.expect(t, data[58] == 320 && data[59] == 240, "the capture picture")
}
