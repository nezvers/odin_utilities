#+private file
package demo_common

// An editor for the NTSC plug-in, the shape of the ntsc-rs program: the picture with the effect on the left, every control of the plug-in on the right in folds (one per section), presets
// above them. The host is the mock host of the library, the same way the effects demo hosts it: the plug-in is built into a bundle, loaded, described, its parameters become widgets, and
// every change is written to the plug-in followed by "instance changed" and a render of the whole picture (the host's clips are buffers of this demo, sized like the picture).
//   - the picture: a test card made in memory, or a file opened with the file browser (png, jpg, bmp; a picture over 1920 x 1080 is averaged down by a whole number)
//   - the result is shown at once, "Show original" swaps the two textures, "Play" renders a new frame of the noise every frame
//   - presets: the looks of the CRT section (the files of example_ntsc/presets), a preset file opened or saved (the JSON of ntsc-rs, with our control names), Reset
//   - the result is saved as a PNG

import "core:fmt"
import "core:hash"
import "core:image"
import _ "core:image/bmp"
import _ "core:image/jpeg"
import "core:image/png"
import "core:math"
import "core:mem"
import "core:strings"
import "core:time"
import "core:encoding/json"
import fb "../../file_browser"
import kit "../../demo_kit"
import ofx ".."
import ui "../../ui"
import ui_default "../../ui/default_style"
import ui_kit "../../ui/kit"

@(private="package")
demo_ntsc_editor: kit.Demo = {
    name = "ntsc editor",
    init = editorInit,
    finit = editorFinit,
    draw = editorDraw,
    script = editorScript,
}

EDITOR_MAX_WIDTH  :: 1920
EDITOR_MAX_HEIGHT :: 1080
EDITOR_CARD_WIDTH  :: 640
EDITOR_CARD_HEIGHT :: 480
EDITOR_PANEL_WIDTH :: 440
EDITOR_FILE_CAPACITY :: 8 * 1024 * 1024        // the biggest picture file the editor opens
EDITOR_TEXT_CAPACITY :: 64 * 1024              // a preset file

EditorPreset :: struct {
    name: string,
    json: string,
}

// The looks of the CRT section: the files the plug-in's own test keeps equal to its look table
EDITOR_PRESETS := [?]EditorPreset{
    {"Defaults of the plug-in", ""},
    {"CRT easymode", #load("../example_ntsc/presets/crt_easymode.json", string)},
    {"CRT glow gauss", #load("../example_ntsc/presets/crt_glow_gauss.json", string)},
    {"CRT glow lanczos", #load("../example_ntsc/presets/crt_glow_lanczos.json", string)},
    {"CRT sim", #load("../example_ntsc/presets/crt_sim.json", string)},
    {"CRT aperture", #load("../example_ntsc/presets/crt_aperture.json", string)},
    {"CRT royale", #load("../example_ntsc/presets/crt_royale.json", string)},
    {"CRT hyllian", #load("../example_ntsc/presets/crt_hyllian.json", string)},
}

// The plug-in, its host (a mock, a few hundred KB: the state lives on the heap) and the values the widgets edit
EditorSlot :: struct {
    mock:    ofx.OfxMockHost,
    library: ofx.OfxLibrary,
    plugin:  ^ofx.OfxPlugin,
    label:   string,
    values:  [ofx.OFX_MOCK_PARAMS][4]f32,
    choices: [ofx.OFX_MOCK_PARAMS]i32,
}

EDITOR_GROUPS  :: 16                        // folds of the controls; a parameter of a group past that is listed in a fold "other"
EDITOR_OPTIONS :: 8

EditorRequest :: enum {
    NONE,
    OPEN_PICTURE,
    SAVE_PICTURE,
    OPEN_PRESET,
    SAVE_PRESET,
}

EDITOR_ZOOMS := [?]string{"Fit", "1:1", "2:1", "4:1"}

EditorState :: struct {
    storage: ui.Storage(512, 1024, 128, 16384),     // the controls of a plug-in with sections (NTSC has 207 and 16 sections) are ui widgets too
    ctx: ui.Context,
    painter: ui_default.Painter,
    style: ui.Style,

    slot: EditorSlot,                                     // the plug-in, its host and the values of its parameters
    loaded: bool,
    status: [320]u8,
    defaults_values: [ofx.OFX_MOCK_PARAMS][4]f32,
    defaults_choices: [ofx.OFX_MOCK_PARAMS]i32,

    source: []f32,                                  // the picture in float RGBA, width * height * 4 (the capacity is the biggest picture)
    output: []f32,
    pixels: []u8,                                   // 8 bit RGBA of a picture for a texture or a file
    width, height: int,
    source_texture, result_texture: kit.Texture,
    card: bool,                                     // the picture is the test card

    rendered_key: u64,                              // what the last render was made of
    renders: int,
    render_ms: f32,
    show_original: bool,
    play: bool,
    frame: int,                                     // the frame time sent to the plug-in (the noise of a frame is its own)
    threads: int,
    zoom: int,
    preset: int,

    browser: fb.FileBrowser,
    entries: [256]fb.Entry,
    names: [16384]u8,
    fs: fb.MemoryFs,                                // the files of a scripted run
    fs_files: [16]fb.MemoryFile,
    fs_storage: [64 * 1024]u8,
    request: EditorRequest,
    file_bytes: []u8,                               // the picture file as it was opened
    saved: [dynamic]u8,                             // the PNG the browser saves (kept until the next save), in the arena
    encode_memory: []u8,                            // the room the PNG encoder works in: made at the first save
    encode_arena: mem.Arena,
    picture_name: [fb.NAME_MAX]u8,
    picture_name_length: int,
    notice: [200]u8,
    notice_length: int,
    preset_text: [EDITOR_TEXT_CAPACITY]u8,
    open_filters: [1]fb.Filter,
}

editor: ^EditorState

editorSay :: proc(format: string, args: ..any) {
    editor.notice_length = len(fmt.bprintf(editor.notice[:], format, ..args))
}

editorInit :: proc(ctx: ^kit.Context) {
    editor = new(EditorState)
    s: ^EditorState = editor
    ui_kit.PainterInit(&s.painter)
    s.style = ui_default.StyleMake()
    ui.UiInit(&s.ctx, &s.storage, ui_default.Measure, &s.painter)
    ctx.background = {17, 19, 21, 255}
    s.source = make([]f32, EDITOR_MAX_WIDTH * EDITOR_MAX_HEIGHT * 4)
    s.output = make([]f32, EDITOR_MAX_WIDTH * EDITOR_MAX_HEIGHT * 4)
    s.pixels = make([]u8, EDITOR_MAX_WIDTH * EDITOR_MAX_HEIGHT * 4)
    s.file_bytes = make([]u8, EDITOR_FILE_CAPACITY)
    s.threads = 8
    s.zoom = 0
    ofx.OfxMockThreadsReset()
    ofx.OfxMockMemoryUseHeap(true)             // the plug-in asks the host for the planes of the picture: more than the arena of the mock

    io: fb.Io
    memory: bool = ctx.backend.headless || kit.DEMO_TEST
    if memory {
        // a scripted run: a file system in memory, the same files on every machine
        fb.MemoryFsInit(&s.fs, s.fs_files[:], s.fs_storage[:])
        fb.MemoryFsDirectory(&s.fs, "/demo/saved")
        io = fb.IoMemory(&s.fs)
    } else {
        io = fb.IoPlatform()
    }
    fb.FileBrowserInit(&s.browser, io, s.entries[:], s.names[:])
    if memory { fb.FileBrowserSetDirectories(&s.browser, "/demo/saved", "/demo/saved") }

    editorMakeCard(s)
    editorLoadPlugin(s)
    editorUploadSource(ctx, s)
}

editorFinit :: proc(ctx: ^kit.Context) {
    s: ^EditorState = editor
    if s.source_texture != kit.TEXTURE_NONE { kit.TextureUnload(ctx, s.source_texture) }
    if s.result_texture != kit.TEXTURE_NONE { kit.TextureUnload(ctx, s.result_texture) }
    if s.loaded {
        ofx.OfxPluginAction(s.slot.plugin, ofx.OFX_ACTION_UNLOAD)
        ofx.OfxLibraryUnload(&s.slot.library)
    }
    delete(s.source)
    delete(s.output)
    delete(s.pixels)
    delete(s.file_bytes)
    delete(s.encode_memory)
    ofx.OfxMockThreadsReset()
    free(s)
    editor = nil
}

// The plug-in is built into a bundle of its own folder (the effects demo and the console demo build bundles in the openfx folder at the same time when packages run side by side)
editorLoadPlugin :: proc(s: ^EditorState) {
    folder: string = strings.trim_suffix(#directory, "demo_common/")
    log: string
    binary: string
    for _ in 0 ..< 3 {
        binary = ofx.OfxBuildPluginBundle(fmt.tprintf("%sexample_ntsc", folder), fmt.tprintf("%sbundles_editor/Ntsc.ofx.bundle", folder), &log)
        if binary != "" { break }
    }
    if binary == "" {
        editorStatus("building the plug-in failed: %s", log)
        return
    }
    defer delete(binary)
    if !editorSlotLoad(&s.slot, binary) {
        editorStatus("the plug-in did not load")
        return
    }
    s.loaded = true
    s.defaults_values, s.defaults_choices = s.slot.values, s.slot.choices
    editorStatus("%s loaded, %d parameters", s.slot.label, s.slot.mock.params_used)
}

editorStatus :: proc(format: string, args: ..any) {
    editor.status[0] = 0
    _ = fmt.bprintf(editor.status[:len(editor.status) - 1], format, ..args)
}

editorStatusText :: proc(s: ^EditorState) -> string {
    return string(cstring(raw_data(s.status[:])))
}

// ------------------------------------------------------------------------------------------------------------------------
// The picture

// A test card: colour bars, a grey ramp, a gradient, a circle, a checkerboard and fine diagonal lines (what the effect does to detail, colour and edges shows on it)
editorMakeCard :: proc(s: ^EditorState) {
    s.width, s.height = EDITOR_CARD_WIDTH, EDITOR_CARD_HEIGHT
    s.card = true
    bars: [8][3]f32 = {{0.75, 0.75, 0.75}, {0.75, 0.75, 0}, {0, 0.75, 0.75}, {0, 0.75, 0}, {0.75, 0, 0.75}, {0.75, 0, 0}, {0, 0, 0.75}, {0.08, 0.08, 0.08}}
    for y in 0 ..< s.height {
        for x in 0 ..< s.width {
            u, v: f32 = f32(x) / f32(s.width), f32(y) / f32(s.height)
            c: [3]f32
            switch {
            case v < 0.55: c = bars[int(u * 8)]
            case v < 0.65: c = {u, u, u}
            case:
                third: int = int(u * 3)
                switch third {
                case 0: c = {u * 3, 0.5, 1 - u * 3}
                case 1:
                    dx, dy: f32 = (u - 0.5) * f32(s.width), (v - 0.82) * f32(s.height)
                    c = {0.9, 0.9, 0.9} if dx * dx + dy * dy < 45 * 45 else {0.25, 0.25, 0.3}
                case:
                    c = {0.95, 0.95, 0.95} if ((x / 8) + (y / 8)) % 2 == 0 else {0.1, 0.1, 0.1}
                    if (x + y) % 17 == 0 { c = {0.9, 0.2, 0.2} }
                }
            }
            k: int = (y * s.width + x) * 4
            s.source[k], s.source[k + 1], s.source[k + 2], s.source[k + 3] = c[0], c[1], c[2], 1
        }
    }
    s.picture_name_length = copy(s.picture_name[:], "test card")
}

editorToBytes :: proc(floats: []f32, bytes: []u8, count: int) {
    for k in 0 ..< count { bytes[k] = u8(clamp(floats[k], 0, 1) * 255 + 0.5) }
}

// The picture as the first texture and the host's source clip; whatever was rendered is out of date
editorUploadSource :: proc(ctx: ^kit.Context, s: ^EditorState) {
    count: int = s.width * s.height * 4
    editorToBytes(s.source, s.pixels, count)
    if s.source_texture != kit.TEXTURE_NONE { kit.TextureUnload(ctx, s.source_texture) }
    s.source_texture = kit.TextureFromPixels(ctx, s.width, s.height, s.pixels[:count])
    if s.loaded {
        mock: ^ofx.OfxMockHost = &s.slot.mock
        mock.images_used = 0
        row_bytes: int = s.width * size_of([4]f32)
        _ = ofx.OfxMockSetClipImage(mock, ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, raw_data(s.source), s.width, s.height, row_bytes, ofx.OFX_BIT_DEPTH_FLOAT)
        _ = ofx.OfxMockSetClipImage(mock, ofx.OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, raw_data(s.output), s.width, s.height, row_bytes, ofx.OFX_BIT_DEPTH_FLOAT)
    }
    s.rendered_key = 0
}

// A picture file: decoded to 8 bit RGBA, averaged down by a whole number until it fits the buffers
editorLoadPicture :: proc(ctx: ^kit.Context, s: ^EditorState, bytes: []u8, name: string) -> bool {
    decoded, error := image.load_from_bytes(bytes, {.alpha_add_if_missing})
    if error != nil {
        editorSay("%s cannot be decoded: %v", name, error)
        return false
    }
    defer image.destroy(decoded)
    if decoded.depth != 8 || decoded.channels != 4 {
        editorSay("%s is not an 8 bit picture", name)
        return false
    }
    factor: int = 1
    for decoded.width / factor > EDITOR_MAX_WIDTH || decoded.height / factor > EDITOR_MAX_HEIGHT { factor += 1 }
    s.width, s.height = decoded.width / factor, decoded.height / factor
    if s.width < 8 || s.height < 8 {
        editorSay("%s is too small", name)
        s.width, s.height = 8, 8
        return false
    }
    data: []u8 = decoded.pixels[:]
    area: f32 = f32(factor * factor)
    for y in 0 ..< s.height {
        for x in 0 ..< s.width {
            sum: [4]f32
            for dy in 0 ..< factor {
                for dx in 0 ..< factor {
                    k: int = ((y * factor + dy) * decoded.width + x * factor + dx) * 4
                    for c in 0 ..< 4 { sum[c] += f32(data[k + c]) }
                }
            }
            k: int = (y * s.width + x) * 4
            for c in 0 ..< 3 { s.source[k + c] = sum[c] / area / 255 }
            s.source[k + 3] = 1                     // the effect works on the colour: a transparent picture is shown on black, not through
        }
    }
    s.card = false
    s.picture_name_length = copy(s.picture_name[:], name)
    s.notice_length = 0
    editorUploadSource(ctx, s)
    return true
}

// ------------------------------------------------------------------------------------------------------------------------
// The host: parameters to the plug-in, a render

editorKey :: proc(s: ^EditorState) -> u64 {
    n: int = s.slot.mock.params_used
    key: u64 = hash.fnv64a(mem.slice_to_bytes(s.slot.values[:n]))
    key = hash.fnv64a(mem.slice_to_bytes(s.slot.choices[:n]), key)
    frame: int = s.frame
    key = hash.fnv64a(mem.ptr_to_bytes(&frame), key)
    threads: int = s.threads
    return hash.fnv64a(mem.ptr_to_bytes(&threads), key)
}

editorRender :: proc(ctx: ^kit.Context, s: ^EditorState) {
    slot: ^EditorSlot = &s.slot
    started: time.Tick = time.tick_now()
    effect: ofx.OfxImageEffectHandle = ofx.OfxMockEffectHandle(&slot.mock)
    slot.mock.time = f64(s.frame)
    for i in 0 ..< slot.mock.params_used {
        name: cstring = slot.mock.params[i].name
        v: [4]f32 = slot.values[i]
        switch slot.mock.params[i].type {
        case ofx.OFX_PARAM_TYPE_DOUBLE: ofx.OfxMockParamSetDoubles(&slot.mock, name, f64(v[0]))
        case ofx.OFX_PARAM_TYPE_RGB: ofx.OfxMockParamSetDoubles(&slot.mock, name, f64(v[0]), f64(v[1]), f64(v[2]))
        case ofx.OFX_PARAM_TYPE_CHOICE, ofx.OFX_PARAM_TYPE_INTEGER, ofx.OFX_PARAM_TYPE_BOOLEAN: ofx.OfxMockParamSetInts(&slot.mock, name, slot.choices[i])
        }
    }
    ofx.OfxPluginAction(slot.plugin, ofx.OFX_ACTION_INSTANCE_CHANGED, rawptr(effect))
    ofx.OfxMockThreadsStats().cpus = u32(s.threads)
    count: int = s.width * s.height * 4
    for k in 0 ..< count { s.output[k] = 0 }
    args: ofx.OfxMockSet
    ofx.OfxMockSetDouble(&args, ofx.OFX_PROP_TIME, f64(s.frame))
    for v, i in ([4]i32{0, 0, i32(s.width), i32(s.height)}) { ofx.OfxMockSetInt(&args, ofx.OFX_IMAGE_EFFECT_PROP_RENDER_WINDOW, v, i) }
    ofx.OfxMockSetString(&args, ofx.OFX_IMAGE_EFFECT_PROP_FIELD_TO_RENDER, ofx.OFX_IMAGE_FIELD_BOTH)
    status: ofx.OfxStatus = ofx.OfxPluginAction(slot.plugin, ofx.OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), ofx.OfxMockSetHandle(&args))
    editorToBytes(s.output, s.pixels, count)
    if s.result_texture != kit.TEXTURE_NONE { kit.TextureUnload(ctx, s.result_texture) }
    s.result_texture = kit.TextureFromPixels(ctx, s.width, s.height, s.pixels[:count])
    s.render_ms = f32(time.duration_milliseconds(time.tick_since(started)))
    s.renders += 1
    s.rendered_key = editorKey(s)
    if ofx.OfxFailed(status) { editorStatus("the render failed: status %d", int(status)) }
}

editorUpdate :: proc(ctx: ^kit.Context, s: ^EditorState) {
    if !s.loaded { return }
    if s.play { s.frame += 1 }
    if s.result_texture == kit.TEXTURE_NONE || editorKey(s) != s.rendered_key { editorRender(ctx, s) }
}

// ------------------------------------------------------------------------------------------------------------------------
// Presets

// The number of the fold a parameter is in: -1 none (listed first), EDITOR_GROUPS for "other"
editorParamGroup :: proc(slot: ^EditorSlot, groups: []int, param: ^ofx.OfxMockParam) -> int {
    parent: string = ofx.OfxMockGetString(param.set, ofx.OFX_PARAM_PROP_PARENT)
    if parent == "" { return -1 }
    for g, k in groups { if string(slot.mock.params[g].name) == parent { return k } }
    return EDITOR_GROUPS
}

editorHasOther :: proc(slot: ^EditorSlot, groups: []int) -> bool {
    for i in 0 ..< slot.mock.params_used {
        if slot.mock.params[i].type != ofx.OFX_PARAM_TYPE_GROUP && editorParamGroup(slot, groups, &slot.mock.params[i]) == EDITOR_GROUPS { return true }
    }
    return false
}

// Load a binary, give its first plug-in a host, let it describe itself and make an instance; the widgets start at the plug-in's defaults
editorSlotLoad :: proc(slot: ^EditorSlot, binary: string) -> bool {
    ok: bool
    slot.library, ok = ofx.OfxLibraryLoad(binary)
    if !ok { return false }
    slot.plugin = ofx.OfxLibraryPlugin(&slot.library, 0)
    if slot.plugin == nil { return false }
    ofx.OfxMockHostInit(&slot.mock, "OdinNtscEditor")
    ofx.OfxPluginSetHost(&slot.library, slot.plugin, &slot.mock.host)
    if ofx.OfxFailed(ofx.OfxPluginAction(slot.plugin, ofx.OFX_ACTION_LOAD)) { return false }
    effect: ofx.OfxImageEffectHandle = ofx.OfxMockEffectHandle(&slot.mock)
    context_args: ofx.OfxMockSet
    ofx.OfxMockSetString(&context_args, ofx.OFX_IMAGE_EFFECT_PROP_CONTEXT, ofx.OFX_IMAGE_EFFECT_CONTEXT_FILTER)
    steps: [3]ofx.OfxStatus = {
        ofx.OfxPluginAction(slot.plugin, ofx.OFX_ACTION_DESCRIBE, rawptr(effect)),
        ofx.OfxPluginAction(slot.plugin, ofx.OFX_IMAGE_EFFECT_ACTION_DESCRIBE_IN_CONTEXT, rawptr(effect), ofx.OfxMockSetHandle(&context_args)),
        ofx.OfxPluginAction(slot.plugin, ofx.OFX_ACTION_CREATE_INSTANCE, rawptr(effect)),
    }
    for step in steps { if ofx.OfxFailed(step) { return false } }
    slot.label = ofx.OfxMockGetString(&slot.mock.sets[1], ofx.OFX_PROP_LABEL)
    for i in 0 ..< slot.mock.params_used {
        name: cstring = slot.mock.params[i].name
        switch slot.mock.params[i].type {
        case ofx.OFX_PARAM_TYPE_DOUBLE:
            value, _, _, _ := ofx.OfxMockParamDouble(&slot.mock, name)
            slot.values[i][0] = f32(value)
        case ofx.OFX_PARAM_TYPE_RGB:
            for k in 0 ..< 3 {
                value, _, _, _ := ofx.OfxMockParamDouble(&slot.mock, name, k)
                slot.values[i][k] = f32(value)
            }
        case ofx.OFX_PARAM_TYPE_CHOICE, ofx.OFX_PARAM_TYPE_INTEGER, ofx.OFX_PARAM_TYPE_BOOLEAN:
            value, _ := ofx.OfxMockParamInt(&slot.mock, name)
            slot.choices[i] = value
        }
    }
    return true
}

editorParamIndex :: proc(slot: ^EditorSlot, name: string) -> int {
    for i in 0 ..< slot.mock.params_used { if string(slot.mock.params[i].name) == name { return i } }
    return -1
}

editorReset :: proc(s: ^EditorState) {
    s.slot.values, s.slot.choices = s.defaults_values, s.defaults_choices
}

// The text of a preset: a JSON object of control names and values (the format of the files in example_ntsc/presets); a name the plug-in does not have is skipped. Returns the number of controls set.
editorApplyPreset :: proc(s: ^EditorState, text: string, from_defaults: bool) -> int {
    if from_defaults { editorReset(s) }
    if len(text) == 0 { return 0 }
    value, error := json.parse(transmute([]u8)text, allocator = context.temp_allocator)
    if error != .None {
        editorSay("the preset is not JSON: %v", error)
        return 0
    }
    object, is_object := value.(json.Object)
    if !is_object {
        editorSay("the preset is not an object")
        return 0
    }
    set: int
    for key, item in object {
        i: int = editorParamIndex(&s.slot, key)
        if i < 0 { continue }
        number: f64
        switch v in item {
        case json.Boolean: number = 1 if v else 0
        case json.Float: number = f64(v)
        case json.Integer: number = f64(v)
        case json.Null, json.String, json.Array, json.Object: continue
        }
        switch s.slot.mock.params[i].type {
        case ofx.OFX_PARAM_TYPE_DOUBLE: s.slot.values[i][0] = f32(number)
        case ofx.OFX_PARAM_TYPE_INTEGER, ofx.OFX_PARAM_TYPE_CHOICE, ofx.OFX_PARAM_TYPE_BOOLEAN: s.slot.choices[i] = i32(math.round(number))
        case: continue
        }
        set += 1
    }
    return set
}

// What differs from the defaults, as a preset file
editorPresetText :: proc(s: ^EditorState) -> string {
    out: []u8 = s.preset_text[:]
    length: int
    append :: proc(out: []u8, length: ^int, format: string, args: ..any) {
        length^ += len(fmt.bprintf(out[length^:], format, ..args))
    }
    append(out, &length, "{{\n")
    for i in 0 ..< s.slot.mock.params_used {
        param: ^ofx.OfxMockParam = &s.slot.mock.params[i]
        if length > len(out) - 200 { break }
        switch param.type {
        case ofx.OFX_PARAM_TYPE_DOUBLE:
            if s.slot.values[i][0] != s.defaults_values[i][0] { append(out, &length, "  \"%s\": %v,\n", string(param.name), s.slot.values[i][0]) }
        case ofx.OFX_PARAM_TYPE_BOOLEAN:
            if s.slot.choices[i] != s.defaults_choices[i] { append(out, &length, "  \"%s\": %v,\n", string(param.name), s.slot.choices[i] != 0) }
        case ofx.OFX_PARAM_TYPE_INTEGER, ofx.OFX_PARAM_TYPE_CHOICE:
            if s.slot.choices[i] != s.defaults_choices[i] { append(out, &length, "  \"%s\": %d,\n", string(param.name), s.slot.choices[i]) }
        }
    }
    append(out, &length, "  \"version\": 1\n}}\n")
    return string(out[:length])
}

// ------------------------------------------------------------------------------------------------------------------------
// The controls

EDITOR_PICTURE_FILTERS := [?]fb.Filter{{name = "Pictures", extensions = {"png", "jpg", "jpeg", "bmp"}}}
EDITOR_PNG_FILTERS := [?]fb.Filter{{name = "PNG", extensions = {"png"}}}
EDITOR_PRESET_FILTERS := [?]fb.Filter{{name = "Presets", extensions = {"json"}}}

editorParamWidget :: proc(s: ^EditorState, i: int) {
    c: ^ui.Context = &s.ctx
    slot: ^EditorSlot = &s.slot
    param: ^ofx.OfxMockParam = &slot.mock.params[i]
    label: string = ofx.OfxMockGetString(param.set, ofx.OFX_PROP_LABEL)
    if label == "" { label = string(param.name) }
    name: string = fmt.tprintf("%s##param%d", label, i)
    switch param.type {
    case ofx.OFX_PARAM_TYPE_DOUBLE:
        _, minimum, maximum, _ := ofx.OfxMockParamDouble(&slot.mock, param.name)
        ui.UiSlider(c, name, &slot.values[i][0], f32(minimum), f32(maximum), {ui.Grow(), {}}, default_value = s.defaults_values[i][0])
    case ofx.OFX_PARAM_TYPE_INTEGER:
        minimum, _ := ofx.OfxMockGetInt(param.set, ofx.OFX_PARAM_PROP_MIN)
        maximum, _ := ofx.OfxMockGetInt(param.set, ofx.OFX_PARAM_PROP_MAX)
        value: int = int(slot.choices[i])
        if ui.UiSliderInt(c, name, &value, int(minimum), int(maximum), {ui.Grow(), {}}) { slot.choices[i] = i32(value) }
    case ofx.OFX_PARAM_TYPE_BOOLEAN:
        value: bool = slot.choices[i] != 0
        if ui.UiToggle(c, name, &value) { slot.choices[i] = 1 if value else 0 }
    case ofx.OFX_PARAM_TYPE_CHOICE:
        options: ^ofx.OfxMockProp = ofx.OfxMockFind(param.set, ofx.OFX_PARAM_PROP_CHOICE_OPTION)
        names: [EDITOR_OPTIONS]string
        count: int = min(options.count if options != nil else 0, EDITOR_OPTIONS)
        for k in 0 ..< count { names[k] = string(options.strings[k]) }
        value: int = int(slot.choices[i])
        if count > 0 { ui.UiLabelDim(c, label) }        // a combo shows only its option: the name of the control goes above
        if count > 0 && ui.UiCombo(c, name, names[:count], &value, {ui.Grow(), {}}) { slot.choices[i] = i32(value) }
    }
}

editorControlsOfFold :: proc(s: ^EditorState, groups: []int, fold: int) {
    for i in 0 ..< s.slot.mock.params_used {
        param: ^ofx.OfxMockParam = &s.slot.mock.params[i]
        if param.type == ofx.OFX_PARAM_TYPE_GROUP { continue }
        in_fold: int = editorParamGroup(&s.slot, groups, param)
        if in_fold == EDITOR_GROUPS { in_fold = len(groups) }
        if in_fold == fold { editorParamWidget(s, i) }
    }
}

// One scrolling lane, a fold for every section of the plug-in
editorControls :: proc(s: ^EditorState) {
    c: ^ui.Context = &s.ctx
    groups: [EDITOR_GROUPS]int
    group_count: int
    for i in 0 ..< s.slot.mock.params_used {
        if s.slot.mock.params[i].type == ofx.OFX_PARAM_TYPE_GROUP && group_count < EDITOR_GROUPS {
            groups[group_count] = i
            group_count += 1
        }
    }
    if ui.UiScroll(c, "##editor_controls", {ui.Grow(), ui.Grow()}, {direction = .TOP_TO_BOTTOM, gap = 4, padding = {0, 12, 0, 0}}) {
        for fold in -1 ..= group_count {
            if fold == group_count && !editorHasOther(&s.slot, groups[:group_count]) { continue }
            if fold < 0 {
                editorControlsOfFold(s, groups[:group_count], fold)
                continue
            }
            title: string = "other"
            if fold < group_count { title = ofx.OfxMockGetString(s.slot.mock.params[groups[fold]].set, ofx.OFX_PROP_LABEL) }
            if ui.UiCollapsing(c, fmt.tprintf("%s##editor_fold%d", title, fold)) { editorControlsOfFold(s, groups[:group_count], fold) }
        }
    }
}

// ------------------------------------------------------------------------------------------------------------------------
// The window

editorDraw :: proc(ctx: ^kit.Context) {
    s: ^EditorState = editor
    editorUpdate(ctx, s)
    ui_kit.Begin(&s.ctx, &s.painter, &s.style, ctx)
    c: ^ui.Context = &s.ctx
    browser: ^fb.FileBrowser = &s.browser
    fb.FileBrowserUpdate(browser)
    busy: bool = browser.state == .BROWSING || browser.state == .PICKING
    if ui.UiPanel(c, "ntsc_editor", {size = {ui.Grow(), ui.Grow()}, direction = .LEFT_TO_RIGHT, padding = ui.PaddingAll(10), gap = 10}) {
        if ui.UiColumn(c, {gap = 8, size = {ui.Grow(), ui.Grow()}}) {
            if ui.UiRow(c, {gap = 8, size = {ui.Grow(), {}}}) {
                if ui.UiButton(c, "Open picture...##open_picture", {}, busy) { editorRequest(s, .OPEN_PICTURE) }
                if ui.UiButton(c, "Save picture...##save_picture", {}, busy || s.result_texture == kit.TEXTURE_NONE) { editorRequest(s, .SAVE_PICTURE) }
                if ui.UiButton(c, "Test card##card", {}, busy) {
                    editorMakeCard(s)
                    editorUploadSource(ctx, s)
                }
                ui.UiSpacer(c)
                ui.UiSwitch(c, "Show original##original", &s.show_original)
            }
            editorPicture(s)
            if ui.UiRow(c, {gap = 8, size = {ui.Grow(), {}}}) {
                ui.UiLabelDim(c, "View")
                ui.UiCombo(c, "##zoom", EDITOR_ZOOMS[:], &s.zoom, {ui.Fixed(90), {}})
                ui.UiSwitch(c, "Play##play", &s.play)
                ui.UiSpacer(c)
                // the time of a render differs on every run: a scripted test (the stored pictures) leaves it out
                shown: string = fmt.tprintf("%s, %d x %d, rendered %d times", string(s.picture_name[:s.picture_name_length]), s.width, s.height, s.renders)
                if !kit.DEMO_TEST { shown = fmt.tprintf("%s, %.0f ms", shown, s.render_ms) }
                ui.UiLabelDim(c, shown)
            }
            ui.UiLabelDim(c, editorStatusText(s))
            if s.notice_length > 0 { ui.UiLabelColored(c, string(s.notice[:s.notice_length]), {255, 140, 120, 255}, .WORDS) }
        }
        if ui.UiColumn(c, {gap = 6, size = {ui.Fixed(EDITOR_PANEL_WIDTH), ui.Grow()}}) {
            ui.UiTitle(c, "NTSC")
            if ui.UiRow(c, {gap = 6, size = {ui.Grow(), {}}}) {
                names: [len(EDITOR_PRESETS)]string
                for p, k in EDITOR_PRESETS { names[k] = p.name }
                if ui.UiCombo(c, "##preset", names[:], &s.preset, {ui.Grow(), {}}, 12) {
                    n: int = editorApplyPreset(s, EDITOR_PRESETS[s.preset].json, true)
                    editorStatus("%s: %d controls set", EDITOR_PRESETS[s.preset].name, n)
                }
                if ui.UiButton(c, "Reset##reset") {
                    editorReset(s)
                    s.preset = 0
                    editorStatus("every control at its default")
                }
            }
            if ui.UiRow(c, {gap = 6, size = {ui.Grow(), {}}}) {
                if ui.UiButton(c, "Open preset...##open_preset", {}, busy) { editorRequest(s, .OPEN_PRESET) }
                if ui.UiButton(c, "Save preset...##save_preset", {}, busy) { editorRequest(s, .SAVE_PRESET) }
                ui.UiSpacer(c)
                ui.UiLabelDim(c, "Threads")
                ui.UiSliderInt(c, "##threads", &s.threads, 1, 16, {ui.Fixed(110), {}})
            }
            ui.UiSeparator(c)
            if s.loaded { editorControls(s) }
        }
    }
    result: fb.Result = fb.UiFileBrowser(c, browser)
    if result.kind == .OPENED {
        #partial switch s.request {
        case .OPEN_PICTURE:
            name: string = fb.PathFileName(result.path)
            editorLoadPicture(ctx, s, s.file_bytes[:len(result.data)], name)
        case .OPEN_PRESET:
            n: int = editorApplyPreset(s, string(result.data), false)
            editorStatus("%s: %d controls set", fb.PathFileName(result.path), n)
        }
    }
    ui.UiEnd(c)
    ui.UiRender(c)
}

editorRequest :: proc(s: ^EditorState, request: EditorRequest) {
    s.request = request
    s.notice_length = 0
    switch request {
    case .NONE:
    case .OPEN_PICTURE: fb.FileBrowserOpen(&s.browser, s.file_bytes[:], EDITOR_PICTURE_FILTERS[:])
    case .OPEN_PRESET: fb.FileBrowserOpen(&s.browser, s.preset_text[:], EDITOR_PRESET_FILTERS[:])
    case .SAVE_PRESET: fb.FileBrowserSave(&s.browser, transmute([]u8)editorPresetText(s), "ntsc_preset.json", EDITOR_PRESET_FILTERS[:])
    case .SAVE_PICTURE:
        if editorEncode(s) { fb.FileBrowserSave(&s.browser, s.saved[:], "ntsc_result.png", EDITOR_PNG_FILTERS[:]) }
    }
}

// The result as PNG bytes, in `saved`
editorEncode :: proc(s: ^EditorState) -> bool {
    count: int = s.width * s.height * 4
    editorToBytes(s.output, s.pixels, count)
    img: image.Image = {width = s.width, height = s.height, channels = 4, depth = 8}
    // the pixels of the image are the bytes of the editor (no copy, nothing to free: the allocator of the array is the nil one)
    img.pixels = transmute([dynamic]u8)mem.Raw_Dynamic_Array{data = raw_data(s.pixels), len = count, cap = count, allocator = mem.nil_allocator()}
    // The encoder reads a few bytes past the end of its buffers (8 byte loads at the last positions): an allocation of the system heap that ends at a page can fault there, so the
    // encoder works in one block of memory of its own, where the bytes behind a buffer are other buffers
    if s.encode_memory == nil {
        s.encode_memory = make([]u8, 3 * count + 16 * 1024 * 1024)
        mem.arena_init(&s.encode_arena, s.encode_memory)
    }
    free_all(mem.arena_allocator(&s.encode_arena))
    s.saved = make([dynamic]u8, 0, 0, mem.arena_allocator(&s.encode_arena))
    if error := png.save_to_buffer(&s.saved, &img, allocator = mem.arena_allocator(&s.encode_arena)); error != nil {
        editorSay("the picture cannot be encoded: %v", error)
        return false
    }
    return true
}

// The picture, fitted or at a zoom, centred; the texture is the original or the result
editorPicture :: proc(s: ^EditorState) {
    c: ^ui.Context = &s.ctx
    texture: kit.Texture = s.source_texture if s.show_original || s.result_texture == kit.TEXTURE_NONE else s.result_texture
    ui.ElementOpen(c, {
        id = ui.UiId(c, "editor_picture"),
        layout = {size = {ui.Grow(), ui.Grow()}},
        draw = {kind = .CUSTOM, custom = editorPictureDraw, texture = u32(texture), actual = f32(s.width), maximum = f32(s.height), minimum = f32(s.zoom)},
    })
    ui.ElementClose(c)
}

editorPictureDraw :: proc(c: ^ui.Context, info: ^ui.DrawInfo) {
    painter: ^ui_default.Painter = ui_default.PainterOf(c)
    painter.fill_rect(painter, info.rect, painter.theme.track_strong)
    if info.texture == 0 || info.actual <= 0 || info.maximum <= 0 || painter.draw_texture == nil { return }
    scale: f32 = min(info.rect.z / info.actual, info.rect.w / info.maximum)      // Fit: as big as fits, pixels stay square
    if info.minimum > 0 { scale = f32(int(1) << uint(info.minimum - 1)) }        // 1:1, 2:1, 4:1
    shown: ui.Vec2 = {min(info.actual * scale, info.rect.z), min(info.maximum * scale, info.rect.w)}
    // what a zoom that is bigger than the frame shows: the middle of the picture
    from: ui.Rect = {(info.actual - shown.x / scale) * 0.5, (info.maximum - shown.y / scale) * 0.5, shown.x / scale, shown.y / scale}
    to: ui.Rect = {info.rect.x + (info.rect.z - shown.x) * 0.5, info.rect.y + (info.rect.w - shown.y) * 0.5, shown.x, shown.y}
    painter.draw_texture(painter, info.texture, from, to, {255, 255, 255, 255})
}

// ------------------------------------------------------------------------------------------------------------------------
// The test

editorScript: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        s: ^EditorState = editor
        if !s.loaded { fmt.eprintfln("ntsc editor setup failed: %s", editorStatusText(s)) }
        return s.loaded && s.slot.mock.params_used > 150 && s.renders >= 1 && s.result_texture != kit.TEXTURE_NONE
    }, "the plug-in was built, loaded and described, and the test card was rendered"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        s: ^EditorState = editor
        // the defaults of the plug-in change the picture (VHS on) and keep it a picture (alpha one, finite)
        changed: f32
        low, high: f32 = 1, 0
        for k in 0 ..< s.width * s.height * 4 {
            low, high = min(low, s.output[k]), max(high, s.output[k])        // not clamped: the effect overshoots, the texture clamps
            changed += abs(s.output[k] - s.source[k])
        }
        return changed / f32(s.width * s.height * 4) > 0.002 && low == low && high == high
    }, "the effect changed the picture and left finite colours"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // a preset: the Royale look turns the CRT on and changes the picture
        s: ^EditorState = editor
        middle: int = s.width * (s.height / 2) * 4
        before: [512]f32
        copy(before[:], s.output[middle:middle + 512])
        n: int = editorApplyPreset(s, EDITOR_PRESETS[6].json, true)
        s.preset = 6
        editorUpdate(ctx, s)
        difference: f32
        for k in 0 ..< 512 { difference += abs(before[k] - s.output[middle + k]) }
        return n > 10 && difference > 1 && s.renders >= 2
    }, "a preset sets controls and renders a new picture"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // the number of threads changes nothing: the defaults and the Royale look (CRT with the fast glow) give the same picture bit for bit
        s: ^EditorState = editor
        for preset in ([]int{0, 6}) {
            editorApplyPreset(s, EDITOR_PRESETS[preset].json, true)
            n: int = s.width * s.height * 4
            eight: []f32 = make([]f32, n, context.temp_allocator)
            s.threads = 8
            editorRender(ctx, s)
            copy(eight, s.output[:n])
            s.threads = 1
            editorRender(ctx, s)
            worst: f32
            for k in 0 ..< n { worst = max(worst, abs(eight[k] - s.output[k])) }
            if worst != 0 { fmt.eprintfln("threads: preset %d, 8 against 1 thread: largest difference %v", preset, worst); return false }
        }
        s.threads = 8
        editorApplyPreset(s, "", true)
        return true
    }, "one thread and eight give the same picture bit for bit"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // a preset file: what differs from the defaults, read back, gives the same controls
        s: ^EditorState = editor
        editorApplyPreset(s, EDITOR_PRESETS[6].json, true)
        text: string = strings.clone(editorPresetText(s), context.temp_allocator)
        values: [ofx.OFX_MOCK_PARAMS][4]f32 = s.slot.values
        choices: [ofx.OFX_MOCK_PARAMS]i32 = s.slot.choices
        editorReset(s)
        n: int = editorApplyPreset(s, text, false)
        return n > 10 && s.slot.values == values && s.slot.choices == choices
    }, "a saved preset gives the same controls back"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // a picture file: the PNG the editor saves opens again at the same size
        s: ^EditorState = editor
        editorUpdate(ctx, s)
        if !editorEncode(s) { return false }
        copy(s.file_bytes[:], s.saved[:])
        size: int = len(s.saved)
        width, height: int = s.width, s.height
        s.width, s.height = 0, 0
        ok: bool = editorLoadPicture(ctx, s, s.file_bytes[:size], "result.png")
        return ok && s.width == width && s.height == height && !s.card
    }, "the saved picture opens again"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // a picture over the size limit is averaged down by a whole number
        s: ^EditorState = editor
        wide: image.Image = {width = 2 * EDITOR_MAX_WIDTH, height = 20, channels = 4, depth = 8}
        resize(&wide.pixels, wide.width * wide.height * 4)
        for k := 0; k < len(wide.pixels); k += 4 { wide.pixels[k], wide.pixels[k + 1], wide.pixels[k + 2], wide.pixels[k + 3] = 200, 100, 50, 255 }
        defer image.destroy(&wide)
        encoded: [dynamic]u8
        defer delete(encoded)
        if png.save_to_buffer(&encoded, &wide) != nil { return false }
        copy(s.file_bytes[:], encoded[:])
        if !editorLoadPicture(ctx, s, s.file_bytes[:len(encoded)], "wide.png") { return false }
        return s.width == EDITOR_MAX_WIDTH && s.height == 10 && abs(s.source[0] - 200.0 / 255) < 0.01
    }, "a picture wider than the buffer is averaged down"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // the biggest picture the editor takes: a full HD frame with the Royale look renders, whole (the planes come from the host memory, not the arena)
        s: ^EditorState = editor
        big: image.Image = {width = EDITOR_MAX_WIDTH, height = EDITOR_MAX_HEIGHT, channels = 4, depth = 8}
        resize(&big.pixels, big.width * big.height * 4)
        defer image.destroy(&big)
        for y in 0 ..< big.height {
            for x in 0 ..< big.width {
                k: int = (y * big.width + x) * 4
                big.pixels[k], big.pixels[k + 1], big.pixels[k + 2], big.pixels[k + 3] = u8(x * 255 / big.width), u8(y * 255 / big.height), u8(((x / 64 + y / 64) % 2) * 255), 255
            }
        }
        encoded: [dynamic]u8
        defer delete(encoded)
        if png.save_to_buffer(&encoded, &big) != nil { return false }
        bytes: []u8 = make([]u8, len(encoded), context.temp_allocator)
        copy(bytes, encoded[:])
        if !editorLoadPicture(ctx, s, bytes, "hd.png") { return false }
        editorApplyPreset(s, EDITOR_PRESETS[6].json, true)
        editorUpdate(ctx, s)
        low, high: f32 = 1, 0
        for k in 0 ..< s.width * s.height * 4 { low, high = min(low, s.output[k]), max(high, s.output[k]) }
        return s.width == EDITOR_MAX_WIDTH && s.height == EDITOR_MAX_HEIGHT && high > 0.3 && high == high && low == low
    }, "a full HD picture renders with the Royale look"),
    // the picture of the golden: the test card with the Royale look (the checks above changed the picture and the controls)
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        s: ^EditorState = editor
        editorMakeCard(s)
        editorUploadSource(ctx, s)
        editorApplyPreset(s, EDITOR_PRESETS[6].json, true)
        s.preset = 6
        editorUpdate(ctx, s)
        return s.card && s.renders > 0
    }, "the test card with the Royale look is back"),
    kit.Wait(2),
    kit.Capture("ntsc_editor_royale"),
}
