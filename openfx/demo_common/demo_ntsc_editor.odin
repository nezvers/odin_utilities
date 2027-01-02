#+private file
package demo_common

// An editor in the shape of the ntsc-rs program: the picture with the effect on the left, on the right the plug-ins that are loaded and the controls of the one you edit, in folds (one per
// section), presets above them. Plug-ins are loaded and unloaded while it runs, the way a plug-in host loads CLAP or VST3 files: the list holds the examples of this library (built into
// `bundles_editor` when loaded) and the `*.ofx.bundle` folders found in the OFX plug-in folders, "Add..." takes any other binary. The loaded plug-ins are a chain, in the order of the list:
// each reads the picture the one before made, one can be switched off, moved or unloaded. The host is the mock host of the library, the same way the effects demo hosts it: the plug-in is built into a bundle, loaded, described, its parameters become widgets, and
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
import "core:sync"
import "core:thread"
import "core:time"
import "core:encoding/json"
import "core:os"
import "../ffmpeg_setup"
import fb "../../file_browser"
import kit "../../demo_kit"
import ofx ".."
import ntsc "../example_ntsc"
import ui "../../immediate_ui"
import ui_picker "../../immediate_ui/widgets/picker"
import ui_default "../../immediate_ui/default_style"
import ui_kit "../../immediate_ui/kit"
import pcap "../../process_capture"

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
EDITOR_TEXT_CAPACITY :: 256 * 1024             // a preset file or a chain file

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

// The looks of NTSCRT (MIT, Finn McKenty: example_ntsc/presets/ntscrt/LICENSE-NTSCRT.txt), copied from its presets folder as they are (file names made safe for #load). Its "Screen Loop"
// presets are not here: they are settings of a video feedback effect (kind ntscrt-video-feedback) that this plug-in does not have. A new look is a file and a line here.

EDITOR_NTSCRT := [?]EditorPreset{
    {"NTSCRT 2 second dirty VCR loop", #load("../example_ntsc/presets/ntscrt/2_second_dirty_vcr_loop.json", string)},
    {"NTSCRT 2 second glitch", #load("../example_ntsc/presets/ntscrt/2_second_glitch.json", string)},
    {"NTSCRT 2 second glitches", #load("../example_ntsc/presets/ntscrt/2_second_glitches.json", string)},
    {"NTSCRT 2 second mild glitch", #load("../example_ntsc/presets/ntscrt/2_second_mild_glitch.json", string)},
    {"NTSCRT 5 second blips", #load("../example_ntsc/presets/ntscrt/5_second_blips.json", string)},
    {"NTSCRT 90s VHS bootleg", #load("../example_ntsc/presets/ntscrt/90s_vhs_bootleg.json", string)},
    {"NTSCRT CD-ROM (low quality)", #load("../example_ntsc/presets/ntscrt/cd-rom_low_quality_.json", string)},
    {"NTSCRT Cheap camcorder", #load("../example_ntsc/presets/ntscrt/cheap_camcorder.json", string)},
    {"NTSCRT Chunky webcam", #load("../example_ntsc/presets/ntscrt/chunky_webcam.json", string)},
    {"NTSCRT Clean CRT", #load("../example_ntsc/presets/ntscrt/clean_crt.json", string)},
    {"NTSCRT Clean VHS", #load("../example_ntsc/presets/ntscrt/clean_vhs.json", string)},
    {"NTSCRT CRT aperture mask", #load("../example_ntsc/presets/ntscrt/crt_aperture_mask.json", string)},
    {"NTSCRT CRT RF edge crawl", #load("../example_ntsc/presets/ntscrt/crt_rf_edge_crawl.json", string)},
    {"NTSCRT Damaged VHS - strong", #load("../example_ntsc/presets/ntscrt/damaged_vhs_-_strong.json", string)},
    {"NTSCRT Dirty VCR + CRT (vertical)", #load("../example_ntsc/presets/ntscrt/dirty_vcr_crt_vertical_.json", string)},
    {"NTSCRT Dirty VCR", #load("../example_ntsc/presets/ntscrt/dirty_vcr.json", string)},
    {"NTSCRT Gentle waves loop", #load("../example_ntsc/presets/ntscrt/gentle_waves_loop.json", string)},
    {"NTSCRT Glitch 1", #load("../example_ntsc/presets/ntscrt/glitch_1.json", string)},
    {"NTSCRT Glitch 2", #load("../example_ntsc/presets/ntscrt/glitch_2.json", string)},
    {"NTSCRT Glitch 3", #load("../example_ntsc/presets/ntscrt/glitch_3.json", string)},
    {"NTSCRT Glitch loop 1", #load("../example_ntsc/presets/ntscrt/glitch_loop_1.json", string)},
    {"NTSCRT Glitch pop", #load("../example_ntsc/presets/ntscrt/glitch_pop.json", string)},
    {"NTSCRT glitchy block video", #load("../example_ntsc/presets/ntscrt/glitchy_block_video.json", string)},
    {"NTSCRT glitchy streaming video with noise", #load("../example_ntsc/presets/ntscrt/glitchy_streaming_video_with_noise.json", string)},
    {"NTSCRT glitchy streaming video", #load("../example_ntsc/presets/ntscrt/glitchy_streaming_video.json", string)},
    {"NTSCRT Glitchy title screen", #load("../example_ntsc/presets/ntscrt/glitchy_title_screen.json", string)},
    {"NTSCRT High Chroma static", #load("../example_ntsc/presets/ntscrt/high_chroma_static.json", string)},
    {"NTSCRT Low Res", #load("../example_ntsc/presets/ntscrt/low_res.json", string)},
    {"NTSCRT Medium VHS", #load("../example_ntsc/presets/ntscrt/medium_vhs.json", string)},
    {"NTSCRT Mild VHS", #load("../example_ntsc/presets/ntscrt/mild_vhs.json", string)},
    {"NTSCRT MiniDV tape", #load("../example_ntsc/presets/ntscrt/minidv_tape.json", string)},
    {"NTSCRT Noisy TV broadcast on VHS", #load("../example_ntsc/presets/ntscrt/noisy_tv_broadcast_on_vhs.json", string)},
    {"NTSCRT Obliterated", #load("../example_ntsc/presets/ntscrt/obliterated.json", string)},
    {"NTSCRT Readable Text", #load("../example_ntsc/presets/ntscrt/readable_text.json", string)},
    {"NTSCRT snappy jerks w CRT 2 seconds", #load("../example_ntsc/presets/ntscrt/snappy_jerks_w_crt_2_seconds.json", string)},
    {"NTSCRT Static loop 1", #load("../example_ntsc/presets/ntscrt/static_loop_1.json", string)},
    {"NTSCRT Tracking Noise up", #load("../example_ntsc/presets/ntscrt/tracking_noise_up.json", string)},
    {"NTSCRT Two blips loop", #load("../example_ntsc/presets/ntscrt/two_blips_loop.json", string)},
    {"NTSCRT V Hold glitch", #load("../example_ntsc/presets/ntscrt/v_hold_glitch.json", string)},
    {"NTSCRT Vertical Freak Out", #load("../example_ntsc/presets/ntscrt/vertical_freak_out.json", string)},
    {"NTSCRT Vertical spike loop", #load("../example_ntsc/presets/ntscrt/vertical_spike_loop.json", string)},
    {"NTSCRT Very wavy", #load("../example_ntsc/presets/ntscrt/very_wavy.json", string)},
    {"NTSCRT VHS with color loss", #load("../example_ntsc/presets/ntscrt/vhs_with_color_loss.json", string)},
    {"NTSCRT Wavy loop", #load("../example_ntsc/presets/ntscrt/wavy_loop.json", string)},
    {"NTSCRT Webcam (low quality)", #load("../example_ntsc/presets/ntscrt/webcam_low_quality_.json", string)},
    {"NTSCRT Webcam Glitchy Dataloss", #load("../example_ntsc/presets/ntscrt/webcam_glitchy_dataloss.json", string)},
}

EDITOR_PRESET_COUNT :: len(EDITOR_PRESETS) + len(EDITOR_NTSCRT)

// The list of the combo: the looks of this library first, then the ones of NTSCRT (demo_ntsc_looks.odin)
editorPresetAt :: proc(index: int) -> EditorPreset {
    if index < len(EDITOR_PRESETS) { return EDITOR_PRESETS[index] }
    return EDITOR_NTSCRT[index - len(EDITOR_PRESETS)]
}

// The plug-in, its host (a mock, a few hundred KB: the state lives on the heap) and the values the widgets edit
EditorSlot :: struct {
    mock:    ofx.OfxMockHost,
    library: ofx.OfxLibrary,
    plugin:  ^ofx.OfxPlugin,
    label:   string,                            // a copy in `label_text`: the text of the mock points into the plug-in, which is gone after an unload
    label_text: [64]u8,
    values:  [ofx.OFX_MOCK_PARAMS][4]f32,
    choices: [ofx.OFX_MOCK_PARAMS]i32,
    defaults_values:  [ofx.OFX_MOCK_PARAMS][4]f32,
    defaults_choices: [ofx.OFX_MOCK_PARAMS]i32,
    used:    bool,                              // the slot holds a plug-in
    render_ms: f32,                             // the last render of this plug-in in the chain
    enabled: bool,                              // in the chain (a switched off plug-in stays loaded)
    stage:   int,                               // how far the loading came: 1 library, 2 load action, 3 instance (what an unload has to undo)
    entry:   int,                               // the plug-in of the list it was loaded from
}

// What one render needs, taken on the window thread when it starts: the plug-ins that are switched on in the order of the chain and the numbers of the picture and the frame. A worker reads
// only this and the buffers, so the controls can change while it works.
EditorJob :: struct {
    stages: [EDITOR_SLOTS]^EditorSlot,
    stage_count: int,
    frame, threads, width, height: int,
    key: u64,
    failed: ofx.OfxStatus,
    failed_label: [64]u8,
    failed_length: int,
    elapsed_ms: f32,
}

// The thread that renders in a window. `working` belongs to the window thread, `done` and `quit` are set with atomics, the job is written by the window thread before the semaphore is posted and
// read by the worker, then the result is read by the window thread after `done`.
EditorWorker :: struct {
    thread:  ^thread.Thread,
    request: sync.Sema,
    working: bool,
    done:    bool,
    quit:    bool,
    video:   bool,                          // the job is a video (editorVideoRun), not a picture
    job:     EditorJob,
}

// A video job: the file, what the worker is at (the window shows it in a progress dialog) and how it ended
EditorVideo :: struct {
    input, output: [fb.PATH_MAX]u8,
    input_length, output_length: int,
    crf: int,                               // the quality of the encode: 0 best, 51 worst
    stage: int,                             // 0 preparing (ffmpeg may be downloaded), 1 cutting into frames, 2 rendering, 3 encoding
    frame, frames: int,                     // the frame being rendered and how many there are
    cancel: bool,
    ok: bool,
    error: [200]u8,
    error_length: int,
}

EDITOR_SLOTS   :: 4                         // plug-ins loaded at the same time
EDITOR_PLUGINS :: 32                        // entries of the plug-in list

// One entry of the list of plug-ins a host can load
EditorPlugin :: struct {
    name:   string,
    source: string,                         // the package a built-in example is built from; empty for a bundle found on disk
    bundle: string,                         // the bundle folder a built-in example is built into
    binary: string,                         // the file that is loaded
    slot:   int,                            // the slot it is loaded in, -1 when it is not
    built:  bool,                           // an example that was built in this run: a load after an unload takes the file as it is
}

EDITOR_GROUPS  :: 16                        // folds of the controls; a parameter of a group past that is listed in a fold "other"
EDITOR_OPTIONS :: 8

EditorRequest :: enum {
    NONE,
    OPEN_PICTURE,
    OPEN_VIDEO,
    SAVE_VIDEO,
    SAVE_PICTURE,
    OPEN_PRESET,
    SAVE_PRESET,
    OPEN_PLUGIN,
    OPEN_CHAIN,
    SAVE_CHAIN,
}

EDITOR_ZOOMS := [?]string{"Fit", "1:1", "2:1", "4:1"}

EditorState :: struct {
    storage: ui.Storage(512, 1024, 512, 16384),     // the controls of a plug-in with sections (NTSC has 207 and 16 sections) are ui widgets too
    ctx: ui.Context,
    painter: ui_default.Painter,
    style: ui.Style,

    slots: [EDITOR_SLOTS]EditorSlot,                      // the loaded plug-ins, each with a host of its own (a mock keeps pointers into itself: a slot never moves)
    slot: ^EditorSlot,                                    // the plug-in the controls show, nil when none is loaded
    order: [EDITOR_SLOTS]int,                             // the chain: slot numbers, the first plug-in first
    order_count: int,
    plugins: [EDITOR_PLUGINS]EditorPlugin,
    plugin_count: int,
    plugin_pick: int,
    status: [320]u8,

    source: []f32,                                  // the picture in float RGBA, width * height * 4 (the capacity is the biggest picture)
    output: []f32,
    temp: []f32,                                    // between two plug-ins of the chain
    pixels: []u8,                                   // 8 bit RGBA of a picture for a texture or a file
    width, height: int,
    source_texture, result_texture: kit.Texture,
    card: bool,                                     // the picture is the test card

    rendered_key: u64,                              // what the last render was made of
    renders: int,
    render_ms: f32,
    worker: EditorWorker,
    video: EditorVideo,
    video_crf: int,                                 // the quality of the next video (the slider)
    load_id: ui.Id,
    slider_id: ui.Id,                               // the last double slider declared (a script drags it)
    slider_index: int,
    preset_id, pick_id: ui.Id,
    select_ids: [EDITOR_SLOTS]ui.Id,                                 // where the buttons were in the last frame (a script clicks them)
    unload_ids: [EDITOR_SLOTS]ui.Id,
    switch_ids: [EDITOR_SLOTS]ui.Id,
    up_ids: [EDITOR_SLOTS]ui.Id,
    down_ids: [EDITOR_SLOTS]ui.Id,
    kit_context: ^kit.Context,                      // for the texture of a render that a worker finished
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
    s.temp = make([]f32, EDITOR_MAX_WIDTH * EDITOR_MAX_HEIGHT * 4)
    s.pixels = make([]u8, EDITOR_MAX_WIDTH * EDITOR_MAX_HEIGHT * 4)
    s.file_bytes = make([]u8, EDITOR_FILE_CAPACITY)
    s.threads = 8
    s.video_crf = 18
    s.zoom = 0
    s.kit_context = ctx
    ofx.OfxMockThreadsReset()
    ofx.OfxMockThreadsParallel(true)           // the render of the plug-in runs its bands on real threads, as a host does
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
    editorPluginsScan(s, memory)
    editorPluginLoad(s, 0)
    editorUploadSource(ctx, s)
}

editorFinit :: proc(ctx: ^kit.Context) {
    s: ^EditorState = editor
    if s.source_texture != kit.TEXTURE_NONE { kit.TextureUnload(ctx, s.source_texture) }
    if s.result_texture != kit.TEXTURE_NONE { kit.TextureUnload(ctx, s.result_texture) }
    editorWait(s)
    if s.worker.thread != nil {
        sync.atomic_store(&s.worker.quit, true)
        sync.sema_post(&s.worker.request)
        thread.join(s.worker.thread)
        thread.destroy(s.worker.thread)
    }
    for i in 0 ..< EDITOR_SLOTS { if s.slots[i].used { editorSlotUnload(&s.slots[i]) } }
    for i in 0 ..< s.plugin_count {
        p: ^EditorPlugin = &s.plugins[i]
        delete(p.name)
        delete(p.source)
        delete(p.bundle)
        delete(p.binary)
    }
    delete(s.source)
    delete(s.output)
    delete(s.temp)
    delete(s.pixels)
    delete(s.file_bytes)
    delete(s.encode_memory)
    ofx.OfxMockThreadsReset()
    free(s)
    editor = nil
}

// The list of plug-ins: the examples of this library (each is built into a bundle of its own folder `bundles_editor` when it is loaded: the effects demo and the console demo build bundles in
// other folders at the same time when packages run side by side), then the bundles found in the plug-in folders of the platform. A scripted run lists the examples only: the same on every machine.
editorPluginAdd :: proc(s: ^EditorState, name, source, bundle, binary: string) -> int {
    if s.plugin_count >= EDITOR_PLUGINS { return -1 }
    s.plugins[s.plugin_count] = {name = strings.clone(name), source = strings.clone(source), bundle = strings.clone(bundle), binary = strings.clone(binary), slot = -1}
    s.plugin_count += 1
    return s.plugin_count - 1
}

editorPluginsScan :: proc(s: ^EditorState, examples_only: bool) {
    folder: string = strings.trim_suffix(#directory, "demo_common/")
    for name in ([]string{"Ntsc", "Scanlines", "Brightness", "Invert"}) {
        bundle: string = fmt.tprintf("%sbundles_editor/%s.ofx.bundle", folder, name)
        binary: string = ofx.OfxBundleBinaryPath(bundle, context.temp_allocator)
        editorPluginAdd(s, name, fmt.tprintf("%sexample_%s", folder, strings.to_lower(name, context.temp_allocator)), bundle, binary)
    }
    if examples_only { return }
    folders: [dynamic]string = ofx.OfxPluginFolders()
    defer ofx.OfxBundlePathsDelete(folders)
    for root in folders {
        binaries: [dynamic]string = ofx.OfxFindBundles(root)
        defer ofx.OfxBundlePathsDelete(binaries)
        for binary in binaries { editorPluginAddFile(s, binary) }
    }
}

// A binary of a file: listed once (the same file in another spelling of the path counts as the same), named after the file. Returns its place in the list.
editorPluginAddFile :: proc(s: ^EditorState, binary: string) -> int {
    same :: proc(a, b: string) -> bool {
        x, _ := strings.replace_all(a, "\\", "/", context.temp_allocator)
        y, _ := strings.replace_all(b, "\\", "/", context.temp_allocator)
        return strings.equal_fold(x, y)
    }
    for i in 0 ..< s.plugin_count { if same(s.plugins[i].binary, binary) { return i } }
    name: string = binary
    if k := strings.last_index_any(binary, "/\\"); k >= 0 { name = binary[k + 1:] }
    name = strings.trim_suffix(name, ".ofx")
    return editorPluginAdd(s, name, "", "", binary)
}

// Load a plug-in of the list into a free slot: built when it is an example, loaded, described, its instance made, its parameters read. A plug-in is loaded once (two copies of one binary would share its
// state), the chain holds at most EDITOR_SLOTS of them.
editorPluginLoad :: proc(s: ^EditorState, entry: int) -> bool {
    editorWait(s)
    p: ^EditorPlugin = &s.plugins[entry]
    if p.slot >= 0 { return false }
    free_slot: int = -1
    for i in 0 ..< EDITOR_SLOTS { if !s.slots[i].used { free_slot = i; break } }
    if free_slot < 0 {
        editorStatus("no free slot: unload a plug-in first")
        return false
    }
    binary: string = p.binary
    // An example is built the first time it is loaded in a run. After an unload the file is used as it is: a library that was closed can stay mapped (a Linux run found the build of the
    // same file failing then), and building again is seconds of waiting for the same bytes.
    if p.source != "" && !p.built {
        log: string
        built: string
        for _ in 0 ..< 3 {
            built = ofx.OfxBuildPluginBundle(p.source, p.bundle, &log, context.temp_allocator)
            if built != "" { break }
        }
        if built == "" {
            editorStatus("building %s failed: %s", p.name, log)
            return false
        }
        binary = built
        p.built = true
    }
    slot: ^EditorSlot = &s.slots[free_slot]
    if !editorSlotLoad(slot, binary) {
        editorSlotUnload(slot)
        editorStatus("%s did not load", p.name)
        return false
    }
    slot.used, slot.enabled, slot.entry = true, true, entry
    slot.defaults_values, slot.defaults_choices = slot.values, slot.choices
    p.slot = free_slot
    s.order[s.order_count] = free_slot
    s.order_count += 1
    s.slot = slot
    s.preset = 0
    s.rendered_key = 0
    editorStatus("%s loaded, %d parameters", slot.label, slot.mock.params_used)
    return true
}

// The plug-in goes away the way the standard says: its instance is destroyed, it gets the unload action, then the library is closed (the file can be built again after that)
editorPluginUnload :: proc(s: ^EditorState, slot_index: int) {
    editorWait(s)
    slot: ^EditorSlot = &s.slots[slot_index]
    if !slot.used { return }
    label: string = fmt.tprintf("%s", slot.label)
    s.plugins[slot.entry].slot = -1
    for k in 0 ..< s.order_count {
        if s.order[k] != slot_index { continue }
        for j in k ..< s.order_count - 1 { s.order[j] = s.order[j + 1] }
        s.order_count -= 1
        break
    }
    editorSlotUnload(slot)
    if s.slot == slot { s.slot = &s.slots[s.order[s.order_count - 1]] if s.order_count > 0 else nil }
    s.preset = 0
    s.rendered_key = 0
    editorStatus("%s unloaded", label)
}

editorStatus :: proc(format: string, args: ..any) {
    editor.status = {}                                 // the text of an earlier, longer message must not stay behind the new one
    _ = fmt.bprintf(editor.status[:len(editor.status) - 1], format, ..args)
}

editorStatusText :: proc(s: ^EditorState) -> string {
    return string(cstring(raw_data(s.status[:])))
}

// ------------------------------------------------------------------------------------------------------------------------
// The picture

// A test card: colour bars, a grey ramp, a gradient, a circle, a checkerboard and fine diagonal lines (what the effect does to detail, colour and edges shows on it)
editorMakeCard :: proc(s: ^EditorState) {
    editorWait(s)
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
    editorWait(s)
    count: int = s.width * s.height * 4
    editorToBytes(s.source, s.pixels, count)
    if s.source_texture != kit.TEXTURE_NONE { kit.TextureUnload(ctx, s.source_texture) }
    s.source_texture = kit.TextureFromPixels(ctx, s.width, s.height, s.pixels[:count])
    s.rendered_key = 0
}

// A picture file: decoded to 8 bit RGBA, averaged down by a whole number until it fits the buffers
editorLoadPicture :: proc(ctx: ^kit.Context, s: ^EditorState, bytes: []u8, name: string) -> bool {
    editorWait(s)
    if !editorDecodePicture(s, bytes, name) { return false }
    editorUploadSource(ctx, s)
    return true
}

// The same without the texture, for the worker that renders a video: the picture becomes the source of the chain
editorDecodePicture :: proc(s: ^EditorState, bytes: []u8, name: string) -> bool {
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
    return true
}

// ------------------------------------------------------------------------------------------------------------------------
// The host: parameters to the plug-in, a render

// What the last render was made of: the chain (the plug-ins, their order and switches), every value, the frame, the threads
editorKey :: proc(s: ^EditorState) -> u64 {
    key: u64 = hash.fnv64a(mem.slice_to_bytes(s.order[:s.order_count]))
    for k in 0 ..< s.order_count {
        slot: ^EditorSlot = &s.slots[s.order[k]]
        n: int = slot.mock.params_used
        enabled: bool = slot.enabled
        key = hash.fnv64a(mem.ptr_to_bytes(&enabled), key)
        key = hash.fnv64a(mem.slice_to_bytes(slot.values[:n]), key)
        key = hash.fnv64a(mem.slice_to_bytes(slot.choices[:n]), key)
    }
    frame: int = s.frame
    key = hash.fnv64a(mem.ptr_to_bytes(&frame), key)
    threads: int = s.threads
    return hash.fnv64a(mem.ptr_to_bytes(&threads), key)
}

// One plug-in of the chain: its parameters get the values of the widgets, then instance changed and a render of the whole picture from `from` to `to`
editorRenderStage :: proc(job: ^EditorJob, slot: ^EditorSlot, from, to: []f32) -> ofx.OfxStatus {
    effect: ofx.OfxImageEffectHandle = ofx.OfxMockEffectHandle(&slot.mock)
    slot.mock.time = f64(job.frame)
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
    ofx.OfxMockThreadsStats().cpus = u32(job.threads)
    count: int = job.width * job.height * 4
    for k in 0 ..< count { to[k] = 0 }
    // the clips of the host are the two buffers of this stage (images are taken from the end of the mock's pools: start again)
    slot.mock.images_used = 0
    row_bytes: int = job.width * size_of([4]f32)
    _ = ofx.OfxMockSetClipImage(&slot.mock, ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, raw_data(from), job.width, job.height, row_bytes, ofx.OFX_BIT_DEPTH_FLOAT)
    _ = ofx.OfxMockSetClipImage(&slot.mock, ofx.OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, raw_data(to), job.width, job.height, row_bytes, ofx.OFX_BIT_DEPTH_FLOAT)
    args: ofx.OfxMockSet
    ofx.OfxMockSetDouble(&args, ofx.OFX_PROP_TIME, f64(job.frame))
    for v, i in ([4]i32{0, 0, i32(job.width), i32(job.height)}) { ofx.OfxMockSetInt(&args, ofx.OFX_IMAGE_EFFECT_PROP_RENDER_WINDOW, v, i) }
    ofx.OfxMockSetString(&args, ofx.OFX_IMAGE_EFFECT_PROP_FIELD_TO_RENDER, ofx.OFX_IMAGE_FIELD_BOTH)
    return ofx.OfxPluginAction(slot.plugin, ofx.OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), ofx.OfxMockSetHandle(&args))
}

// The plug-ins that are switched on, in the order of the chain, with the numbers of this render
editorJobMake :: proc(s: ^EditorState) -> (job: EditorJob) {
    for k in 0 ..< s.order_count {
        slot: ^EditorSlot = &s.slots[s.order[k]]
        if slot.enabled { job.stages[job.stage_count] = slot; job.stage_count += 1 }
    }
    job.frame, job.threads, job.width, job.height = s.frame, s.threads, s.width, s.height
    job.key = editorKey(s)
    return
}

// The chain: the picture goes through the plug-ins of the job. The last one writes `output`, the one before it `temp`, the one before that `output` again, so every plug-in reads what the
// one before wrote. Without any the result is the picture itself. Runs on the thread of the window or of the worker; the 8 bit copy for the texture is made here too.
editorRunJob :: proc(s: ^EditorState, job: ^EditorJob) {
    started: time.Tick = time.tick_now()
    count: int = job.width * job.height * 4
    n: int = job.stage_count
    job.failed, job.failed_length = ofx.OFX_STAT_OK, 0
    if n == 0 { copy(s.output[:count], s.source[:count]) }
    for k in 0 ..< n {
        from_end: int = n - 1 - k
        to: []f32 = s.output if from_end % 2 == 0 else s.temp
        from: []f32 = s.source if k == 0 else (s.temp if from_end % 2 == 0 else s.output)
        stage_started: time.Tick = time.tick_now()
        status: ofx.OfxStatus = editorRenderStage(job, job.stages[k], from, to)
        job.stages[k].render_ms = f32(time.duration_milliseconds(time.tick_since(stage_started)))
        if ofx.OfxFailed(status) && !ofx.OfxFailed(job.failed) {
            job.failed = status
            job.failed_length = copy(job.failed_label[:], job.stages[k].label)
        }
    }
    editorToBytes(s.output, s.pixels, count)
    job.elapsed_ms = f32(time.duration_milliseconds(time.tick_since(started)))
}

// A render is done: the picture goes to a texture (on the window thread)
editorFinish :: proc(ctx: ^kit.Context, s: ^EditorState, job: ^EditorJob) {
    count: int = job.width * job.height * 4
    if s.result_texture != kit.TEXTURE_NONE { kit.TextureUnload(ctx, s.result_texture) }
    s.result_texture = kit.TextureFromPixels(ctx, job.width, job.height, s.pixels[:count])
    s.render_ms = job.elapsed_ms
    s.renders += 1
    s.rendered_key = job.key
    if ofx.OfxFailed(job.failed) { editorStatus("the render of %s failed: status %d", string(job.failed_label[:job.failed_length]), int(job.failed)) }
}

// Render now, on this thread (what a scripted run and the saving of a picture use)
editorRender :: proc(ctx: ^kit.Context, s: ^EditorState) {
    editorWait(s)
    job: EditorJob = editorJobMake(s)
    editorRunJob(s, &job)
    editorFinish(ctx, s, &job)
}

// The thread that renders in a window. The mock memory suite of a thread that renders is switched to the heap like the one of the window thread, so what the plug-in allocated on one thread
// can be freed on the other
editorWorkerMain :: proc(t: ^thread.Thread) {
    s: ^EditorState = cast(^EditorState)t.data
    ofx.OfxMockThreadsStats()                   // the first call of a thread resets its settings: it comes before them
    ofx.OfxMockMemoryUseHeap(true)
    ofx.OfxMockThreadsParallel(true)
    for {
        sync.sema_wait(&s.worker.request)
        if sync.atomic_load(&s.worker.quit) { break }
        if s.worker.video { editorVideoRun(s) } else { editorRunJob(s, &s.worker.job) }
        sync.atomic_store(&s.worker.done, true)
    }
}

editorSubmit :: proc(s: ^EditorState, video: bool = false) {
    if s.worker.thread == nil {
        s.worker.thread = thread.create(editorWorkerMain)
        s.worker.thread.data = s
        thread.start(s.worker.thread)
    }
    s.worker.job = editorJobMake(s)
    s.worker.video = video
    sync.atomic_store(&s.worker.done, false)
    s.worker.working = true
    sync.sema_post(&s.worker.request)
}

// Take the result of the worker when it is done
editorPoll :: proc(ctx: ^kit.Context, s: ^EditorState) {
    if s.worker.working && sync.atomic_load(&s.worker.done) {
        s.worker.working = false
        if s.worker.video { editorVideoFinish(ctx, s) } else { editorFinish(ctx, s, &s.worker.job) }
    }
}

// Wait for the render that is out: nothing that a worker reads (the picture, the plug-ins, the order) may change while it runs
editorWait :: proc(s: ^EditorState) {
    for s.worker.working {
        editorPoll(s.kit_context, s)
        if s.worker.working { time.sleep(time.Millisecond) }
    }
}

// `async`: a window, where a render takes longer than a frame: the result of the last one is taken when it is done and a new one is handed to the worker (Play goes one frame per render, not per
// window frame); the controls stay usable meanwhile. Not async (a scripted run, a test): the render is done at once, so a check does not depend on the clock.
editorUpdate :: proc(ctx: ^kit.Context, s: ^EditorState, async: bool = false) {
    if async {
        editorPoll(ctx, s)
        if s.worker.working { return }
        if s.play { s.frame += 1 }
        if s.result_texture == kit.TEXTURE_NONE || editorKey(s) != s.rendered_key { editorSubmit(s) }
        return
    }
    editorWait(s)
    if s.play { s.frame += 1 }
    if s.result_texture == kit.TEXTURE_NONE || editorKey(s) != s.rendered_key { editorRender(ctx, s) }
}

// ------------------------------------------------------------------------------------------------------------------------
// Video: the chain on every frame of a video file, with ffmpeg (found or downloaded once by ffmpeg_setup)

// The video `input` goes through the chain into the file `output` (mp4, webm or gif by its suffix), on the worker (the window shows a progress dialog and the chain is not touched meanwhile)
editorVideoStart :: proc(s: ^EditorState, input, output: string) {
    editorWait(s)
    v: ^EditorVideo = &s.video
    v.input_length = copy(v.input[:], input)
    v.output_length = copy(v.output[:], output)
    v.crf = s.video_crf
    v.stage, v.frame, v.frames, v.cancel, v.ok, v.error_length = 0, 0, 0, false, false, 0
    editorSubmit(s, true)
}

videoError :: proc(v: ^EditorVideo, format: string, args: ..any) {
    v.error_length = len(fmt.bprintf(v.error[:], format, ..args))
}

editorVideoRun :: proc(s: ^EditorState) {
    v: ^EditorVideo = &s.video
    input: string = string(v.input[:v.input_length])
    output: string = string(v.output[:v.output_length])
    frame_before: int = s.frame
    defer s.frame = frame_before
    ffmpeg, ffmpeg_error := ffmpeg_setup.FfmpegEnsure("", context.temp_allocator)
    if ffmpeg_error != .NONE {
        videoError(v, "no ffmpeg (%v): install it or set FFMPEG to its path", ffmpeg_error)
        return
    }
    info, probed := ffmpeg_setup.FfprobeVideo(ffmpeg.path, input)
    if !probed { videoError(v, "ffprobe cannot read %s", input); return }
    fps: f64 = info.fps if info.fps > 0 else 24
    // a picture that does not fit the buffers is averaged down by a whole number, as an opened picture is (ffmpeg does it here)
    factor: int = 1
    for info.width / factor > EDITOR_MAX_WIDTH || info.height / factor > EDITOR_MAX_HEIGHT { factor += 1 }
    width, height: int = max(info.width / factor, 8), max(info.height / factor, 8)
    sync.atomic_store(&v.frames, info.frames)
    sync.atomic_store(&v.stage, 2)

    // streamed: ffmpeg decodes into a pipe, a frame at a time goes through the chain, the next ffmpeg takes the result from a pipe and encodes it: no frame is kept on disk
    log_path: string = fmt.tprintf("%s.log", output)
    log, log_error := os.create(log_path)
    if log_error != nil { videoError(v, "cannot write %s", log_path); return }
    defer { os.close(log); os.remove(log_path) }
    decode_read, decode_write, pipe_error := os.pipe()
    if pipe_error != nil { videoError(v, "no pipe"); return }
    encode_read, encode_write, pipe_error2 := os.pipe()
    if pipe_error2 != nil { videoError(v, "no pipe"); return }
    ffmpeg_setup.PipeKeepOurEnd(decode_read)         // a child must not hold the end we read or write: it would never see the end of its pipe
    ffmpeg_setup.PipeKeepOurEnd(encode_write)
    decode_command: [dynamic]string
    decode_command.allocator = context.temp_allocator
    append(&decode_command, ffmpeg.path, "-v", "error", "-i", input, "-an", "-sn")
    if factor > 1 { append(&decode_command, "-vf", fmt.tprintf("scale=%d:%d:flags=area", width, height)) }
    append(&decode_command, "-f", "rawvideo", "-pix_fmt", "rgba", "-")
    decoder, decoder_error := os.process_start({command = decode_command[:], stdout = decode_write, stderr = log})
    os.close(decode_write)
    if decoder_error != nil { videoError(v, "cannot start ffmpeg"); return }
    raw: []string = {"-f", "rawvideo", "-pix_fmt", "rgba", "-s", fmt.tprintf("%dx%d", width, height), "-framerate", fmt.tprintf("%v", fps), "-i", "pipe:0"}
    encoder, encoder_error := os.process_start({command = ffmpeg_setup.EncodeArgumentsFrom(ffmpeg.path, raw, input, output, v.crf), stdin = encode_read, stderr = log})
    os.close(encode_read)
    if encoder_error != nil { os.close(decode_read); os.close(encode_write); _ = os.process_kill(decoder); _, _ = os.process_wait(decoder); videoError(v, "cannot start the encoder"); return }

    frame_bytes: int = width * height * 4
    s.width, s.height = width, height
    buffer: []u8 = make([]u8, frame_bytes)
    defer delete(buffer)
    frames: int
    failed: bool
    for {
        if sync.atomic_load(&v.cancel) { videoError(v, "cancelled"); failed = true; break }
        got: int
        for got < frame_bytes {
            n, read_error := os.read(decode_read, buffer[got:])
            if n <= 0 || read_error != nil { break }
            got += n
        }
        if got < frame_bytes { break }                      // the end of the video
        for k in 0 ..< frame_bytes { s.source[k] = f32(buffer[k]) / 255 }
        for k := 3; k < frame_bytes; k += 4 { s.source[k] = 1 }
        s.frame = frames
        job: EditorJob = editorJobMake(s)
        editorRunJob(s, &job)
        if ofx.OfxFailed(job.failed) { videoError(v, "the render of %s failed on frame %d", string(job.failed_label[:job.failed_length]), frames); failed = true; break }
        if _, write_error := os.write(encode_write, s.pixels[:frame_bytes]); write_error != nil { videoError(v, "the encoder stopped (see %s)", log_path); failed = true; break }
        frames += 1
        sync.atomic_store(&v.frame, frames)
    }
    os.close(decode_read)
    os.close(encode_write)
    if failed { _ = os.process_kill(decoder); _ = os.process_kill(encoder) }
    sync.atomic_store(&v.stage, 3)
    decoded, _ := os.process_wait(decoder)
    encoded, _ := os.process_wait(encoder)
    if failed { return }
    if frames == 0 { videoError(v, "the video has no frames"); return }
    if encoded.exit_code != 0 || decoded.exit_code != 0 {
        os.flush(log)
        text, _ := os.read_entire_file(log_path, context.temp_allocator)
        videoError(v, "ffmpeg failed: %s", strings.trim_space(string(text)))
        return
    }
    v.ok = true
}

// The worker is done: say how it ended; the picture shown is the last frame, so the source is uploaded again
editorVideoFinish :: proc(ctx: ^kit.Context, s: ^EditorState) {
    s.worker.video = false
    v: ^EditorVideo = &s.video
    if v.ok {
        editorStatus("video written: %s", string(v.output[:v.output_length]))
    } else {
        editorStatus("video failed: %s", string(v.error[:v.error_length]))
    }
    editorUploadSource(ctx, s)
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
    slot.stage = 1
    slot.plugin = ofx.OfxLibraryPlugin(&slot.library, 0)
    if slot.plugin == nil { return false }
    ofx.OfxMockHostInit(&slot.mock, "OdinOfxEditor")
    ofx.OfxPluginSetHost(&slot.library, slot.plugin, &slot.mock.host)
    if ofx.OfxFailed(ofx.OfxPluginAction(slot.plugin, ofx.OFX_ACTION_LOAD)) { return false }
    slot.stage = 2
    effect: ofx.OfxImageEffectHandle = ofx.OfxMockEffectHandle(&slot.mock)
    context_args: ofx.OfxMockSet
    ofx.OfxMockSetString(&context_args, ofx.OFX_IMAGE_EFFECT_PROP_CONTEXT, ofx.OFX_IMAGE_EFFECT_CONTEXT_FILTER)
    steps: [3]ofx.OfxStatus = {
        ofx.OfxPluginAction(slot.plugin, ofx.OFX_ACTION_DESCRIBE, rawptr(effect)),
        ofx.OfxPluginAction(slot.plugin, ofx.OFX_IMAGE_EFFECT_ACTION_DESCRIBE_IN_CONTEXT, rawptr(effect), ofx.OfxMockSetHandle(&context_args)),
        ofx.OfxPluginAction(slot.plugin, ofx.OFX_ACTION_CREATE_INSTANCE, rawptr(effect)),
    }
    for step in steps { if ofx.OfxFailed(step) { return false } }
    slot.stage = 3
    slot.label = string(slot.label_text[:copy(slot.label_text[:], ofx.OfxMockGetString(&slot.mock.sets[1], ofx.OFX_PROP_LABEL))])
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

// Undo what the loading did, as far as it came
editorSlotUnload :: proc(slot: ^EditorSlot) {
    if slot.stage >= 3 { ofx.OfxPluginAction(slot.plugin, ofx.OFX_ACTION_DESTROY_INSTANCE, rawptr(ofx.OfxMockEffectHandle(&slot.mock))) }
    if slot.stage >= 2 { ofx.OfxPluginAction(slot.plugin, ofx.OFX_ACTION_UNLOAD) }
    if slot.stage >= 1 { ofx.OfxLibraryUnload(&slot.library) }
    slot^ = {}
}

editorParamIndex :: proc(slot: ^EditorSlot, name: string) -> int {
    for i in 0 ..< slot.mock.params_used { if string(slot.mock.params[i].name) == name { return i } }
    return -1
}

editorReset :: proc(s: ^EditorState) {
    if s.slot == nil { return }
    s.slot.values, s.slot.choices = s.slot.defaults_values, s.slot.defaults_choices
}

// The controls of an object of names and values (the format of the files in example_ntsc/presets); a name the plug-in does not have is skipped. Returns the number of controls set.
editorApplyObject :: proc(slot: ^EditorSlot, object: json.Object) -> int {
    set: int
    for key, item in object {
        i: int = editorParamIndex(slot, key)
        if i < 0 { continue }
        number: f64
        switch v in item {
        case json.Boolean: number = 1 if v else 0
        case json.Float: number = f64(v)
        case json.Integer: number = f64(v)
        case json.Null, json.String, json.Array, json.Object: continue
        }
        switch slot.mock.params[i].type {
        case ofx.OFX_PARAM_TYPE_DOUBLE: slot.values[i][0] = f32(number)
        case ofx.OFX_PARAM_TYPE_INTEGER, ofx.OFX_PARAM_TYPE_CHOICE, ofx.OFX_PARAM_TYPE_BOOLEAN: slot.choices[i] = i32(math.round(number))
        case: continue
        }
        set += 1
    }
    return set
}

// A preset of the NTSC plug-in in the formats it reads (ntsc-rs, NTSCRT looks, the files of this library): the plug-in's own reader maps the ids and the nesting, the controls it names are
// the ones that change (the others keep what the slot has). Returns the number of controls the file named, 0 when it is not such a file.
editorApplyNtscPreset :: proc(slot: ^EditorSlot, text: string) -> int {
    values: ntsc.ControlValues
    index: [ntsc.Control]int
    for control in ntsc.Control {
        index[control] = editorParamIndex(slot, string(ntsc.CONTROLS[control].name))
        i: int = index[control]
        if i < 0 { continue }
        switch slot.mock.params[i].type {
        case ofx.OFX_PARAM_TYPE_DOUBLE: values[control] = f64(slot.values[i][0])
        case: values[control] = f64(slot.choices[i])
        }
    }
    named, ok := ntsc.PresetRead(text, &values)
    if !ok || named == 0 { return 0 }
    for control in ntsc.Control {
        i: int = index[control]
        if i < 0 { continue }
        switch slot.mock.params[i].type {
        case ofx.OFX_PARAM_TYPE_DOUBLE: slot.values[i][0] = f32(values[control])
        case ofx.OFX_PARAM_TYPE_INTEGER, ofx.OFX_PARAM_TYPE_CHOICE, ofx.OFX_PARAM_TYPE_BOOLEAN: slot.choices[i] = i32(math.round(values[control]))
        }
    }
    return named
}

// The text of a preset: a JSON object of control names and values. Returns the number of controls set.
editorApplyPreset :: proc(s: ^EditorState, text: string, from_defaults: bool) -> int {
    if s.slot == nil { return 0 }
    if from_defaults { editorReset(s) }
    if len(text) == 0 { return 0 }
    if editorParamIndex(s.slot, "crt_look") >= 0 {
        if named := editorApplyNtscPreset(s.slot, text); named > 0 { return named }
    }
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
    return editorApplyObject(s.slot, object)
}

editorAppend :: proc(out: []u8, length: ^int, format: string, args: ..any) {
    length^ += len(fmt.bprintf(out[length^:], format, ..args))
}

// What differs from the defaults, as lines `"name": value` separated by commas, no comma or new line after the last (the body of a preset object)
editorSlotSettings :: proc(slot: ^EditorSlot, out: []u8, length: ^int, indent: string) {
    first: bool = true
    for i in 0 ..< slot.mock.params_used {
        param: ^ofx.OfxMockParam = &slot.mock.params[i]
        if length^ > len(out) - 200 { break }
        name: string = string(param.name)
        line: bool
        switch param.type {
        case ofx.OFX_PARAM_TYPE_DOUBLE:
            if slot.values[i][0] != slot.defaults_values[i][0] {
                editorAppend(out, length, "%s%s\"%s\": %v", ",\n" if !first else "", indent, name, slot.values[i][0])
                line = true
            }
        case ofx.OFX_PARAM_TYPE_BOOLEAN:
            if slot.choices[i] != slot.defaults_choices[i] {
                editorAppend(out, length, "%s%s\"%s\": %v", ",\n" if !first else "", indent, name, slot.choices[i] != 0)
                line = true
            }
        case ofx.OFX_PARAM_TYPE_INTEGER, ofx.OFX_PARAM_TYPE_CHOICE:
            if slot.choices[i] != slot.defaults_choices[i] {
                editorAppend(out, length, "%s%s\"%s\": %d", ",\n" if !first else "", indent, name, slot.choices[i])
                line = true
            }
        }
        if line { first = false }
    }
}

// What differs from the defaults, as a preset file
editorPresetText :: proc(s: ^EditorState) -> string {
    out: []u8 = s.preset_text[:]
    length: int
    if s.slot == nil { return "{}" }
    editorAppend(out, &length, "{{\n")
    before: int = length
    editorSlotSettings(s.slot, out, &length, "  ")
    if length > before { editorAppend(out, &length, ",\n") }
    editorAppend(out, &length, "  \"version\": 1\n}}\n")
    return string(out[:length])
}

// The whole chain as a file: the plug-ins in order, each with its switch and what differs from its defaults
editorChainText :: proc(s: ^EditorState) -> string {
    out: []u8 = s.preset_text[:]
    length: int
    editorAppend(out, &length, "{{\n  \"chain\": [")
    for k in 0 ..< s.order_count {
        slot: ^EditorSlot = &s.slots[s.order[k]]
        editorAppend(out, &length, "%s\n    {{\"plugin\": \"%s\", \"enabled\": %v, \"settings\": {{\n", "," if k > 0 else "", s.plugins[slot.entry].name, slot.enabled)
        before: int = length
        editorSlotSettings(slot, out, &length, "      ")
        if length > before { editorAppend(out, &length, "\n") }
        editorAppend(out, &length, "    }}}}")
    }
    editorAppend(out, &length, "\n  ],\n  \"version\": 1\n}}\n")
    return string(out[:length])
}

// Make the chain of a file: the plug-ins that stay loaded keep their place in memory, the others are unloaded, the ones that are missing are loaded; every plug-in then gets its settings
// from its defaults. A plug-in that is not in the list, a second copy of one, and what does not fit in the slots are skipped (said in the notice). Returns the plug-ins in the chain.
editorApplyChain :: proc(s: ^EditorState, text: string) -> int {
    editorWait(s)
    value, error := json.parse(transmute([]u8)text, allocator = context.temp_allocator)
    object, is_object := value.(json.Object)
    if error != .None || !is_object {
        editorSay("the chain file is not JSON")
        return 0
    }
    chain, has_chain := object["chain"].(json.Array)
    if !has_chain {
        editorSay("the file has no chain")
        return 0
    }
    wanted: [EDITOR_SLOTS]int
    items: [EDITOR_SLOTS]json.Object
    count: int
    skipped: int
    for item in chain {
        entry, is_entry := item.(json.Object)
        name, has_name := entry["plugin"].(json.String)
        found: int = -1
        for i in 0 ..< s.plugin_count { if has_name && s.plugins[i].name == string(name) { found = i; break } }
        duplicate: bool
        for k in 0 ..< count { if wanted[k] == found { duplicate = true } }
        if !is_entry || found < 0 || duplicate || count >= EDITOR_SLOTS { skipped += 1; continue }
        wanted[count], items[count] = found, entry
        count += 1
    }
    for i in 0 ..< EDITOR_SLOTS {
        if !s.slots[i].used { continue }
        keep: bool
        for k in 0 ..< count { if wanted[k] == s.slots[i].entry { keep = true } }
        if !keep { editorPluginUnload(s, i) }
    }
    placed: [EDITOR_SLOTS]int
    placed_count: int
    for k in 0 ..< count {
        if s.plugins[wanted[k]].slot < 0 && !editorPluginLoad(s, wanted[k]) { skipped += 1; continue }
        slot_index: int = s.plugins[wanted[k]].slot
        slot: ^EditorSlot = &s.slots[slot_index]
        slot.values, slot.choices = slot.defaults_values, slot.defaults_choices
        if settings, ok := items[k]["settings"].(json.Object); ok { editorApplyObject(slot, settings) }
        slot.enabled = true
        if enabled, ok := items[k]["enabled"].(json.Boolean); ok { slot.enabled = bool(enabled) }
        placed[placed_count] = slot_index
        placed_count += 1
    }
    // a plug-in loaded just now put itself at the end of the order: the order of the file replaces it
    s.order, s.order_count = placed, placed_count
    s.slot = &s.slots[s.order[0]] if s.order_count > 0 else nil
    s.preset = 0
    s.rendered_key = 0
    if skipped > 0 { editorSay("%d entries of the chain could not be used", skipped) }
    return s.order_count
}

// ------------------------------------------------------------------------------------------------------------------------
// The controls

EDITOR_PICTURE_FILTERS := [?]fb.Filter{{name = "Pictures", extensions = {"png", "jpg", "jpeg", "bmp"}}}
EDITOR_VIDEO_OUT_FILTERS := [?]fb.Filter{{name = "Videos", extensions = {"mp4", "webm", "gif"}}}
EDITOR_VIDEO_FILTERS := [?]fb.Filter{{name = "Videos", extensions = {"mp4", "mov", "mkv", "webm", "avi", "m4v", "gif"}}}
EDITOR_PNG_FILTERS := [?]fb.Filter{{name = "PNG", extensions = {"png"}}}
EDITOR_PLUGIN_FILTERS := [?]fb.Filter{{name = "OFX plug-ins", extensions = {"ofx"}}}
EDITOR_PRESET_FILTERS := [?]fb.Filter{{name = "Presets", extensions = {"json"}}}

// The list of what can be loaded and the plug-ins that are: a switch (in the chain or not), the name (the one whose controls show), up, down, unload
editorPluginsPanel :: proc(s: ^EditorState, busy: bool) {
    c: ^ui.Context = &s.ctx
    if ui.UiRow(c, {gap = 6, size = {ui.Grow(), {}}}) {
        names: [EDITOR_PLUGINS]string
        for i in 0 ..< s.plugin_count { names[i] = fmt.tprintf("%s%s", s.plugins[i].name, " (loaded)" if s.plugins[i].slot >= 0 else "") }
        ui.UiCombo(c, "##plugin_pick", names[:s.plugin_count], &s.plugin_pick, {ui.Grow(), {}}, 12)
        s.pick_id = ui.UiId(c, "##plugin_pick")
        loaded: bool = s.plugins[s.plugin_pick].slot >= 0
        if ui.UiButton(c, "Load##plugin_load", {}, busy || loaded) { editorPluginLoad(s, s.plugin_pick) }
        s.load_id = ui.UiId(c, "Load##plugin_load")
        if ui.UiButton(c, "Add...##plugin_add", {}, busy) { editorRequest(s, .OPEN_PLUGIN) }
    }
    if ui.UiRow(c, {gap = 6, size = {ui.Grow(), {}}}) {
        if ui.UiButton(c, "Open chain...##open_chain", {}, busy) { editorRequest(s, .OPEN_CHAIN) }
        if ui.UiButton(c, "Save chain...##save_chain", {}, busy || s.order_count == 0) { editorRequest(s, .SAVE_CHAIN) }
    }
    // changes of the chain wait for the end of the loop: the list must not move under the widgets that are being made
    unload, up, down: int = -1, -1, -1
    for k in 0 ..< s.order_count {
        index: int = s.order[k]
        slot: ^EditorSlot = &s.slots[index]
        if ui.UiRow(c, {gap = 6, size = {ui.Grow(), {}}}) {
            ui.UiSwitch(c, fmt.tprintf("##on%d", index), &slot.enabled)
            s.switch_ids[index] = ui.UiId(c, fmt.tprintf("##on%d", index))
            if ui.UiButton(c, fmt.tprintf("%s%s##select%d", "> " if slot == s.slot else "", slot.label, index), {ui.Grow(), {}}) {
                s.slot = slot
                s.preset = 0
            }
            s.select_ids[index] = ui.UiId(c, fmt.tprintf("%s%s##select%d", "> " if slot == s.slot else "", slot.label, index))
            // the times differ on every run: a scripted test (the stored pictures) shows none
            if !kit.DEMO_TEST { ui.UiLabelDim(c, fmt.tprintf("%.0f ms", slot.render_ms if slot.enabled else 0)) }
            if ui.UiButton(c, fmt.tprintf("Up##up%d", index), {}, k == 0) { up = k }
            s.up_ids[index] = ui.UiId(c, fmt.tprintf("Up##up%d", index))
            if ui.UiButton(c, fmt.tprintf("Down##down%d", index), {}, k == s.order_count - 1) { down = k }
            s.down_ids[index] = ui.UiId(c, fmt.tprintf("Down##down%d", index))
            if ui.UiButton(c, fmt.tprintf("Unload##unload%d", index)) { unload = index }
            s.unload_ids[index] = ui.UiId(c, fmt.tprintf("Unload##unload%d", index))
        }
    }
    if up > 0 || down >= 0 { editorWait(s) }
    if up > 0 { s.order[up], s.order[up - 1] = s.order[up - 1], s.order[up] }
    if down >= 0 { s.order[down], s.order[down + 1] = s.order[down + 1], s.order[down] }
    if unload >= 0 { editorPluginUnload(s, unload) }
}

editorParamWidget :: proc(s: ^EditorState, i: int) {
    c: ^ui.Context = &s.ctx
    slot: ^EditorSlot = s.slot
    param: ^ofx.OfxMockParam = &slot.mock.params[i]
    label: string = ofx.OfxMockGetString(param.set, ofx.OFX_PROP_LABEL)
    if label == "" { label = string(param.name) }
    name: string = fmt.tprintf("%s##param%d", label, i)
    switch param.type {
    case ofx.OFX_PARAM_TYPE_DOUBLE:
        _, minimum, maximum, _ := ofx.OfxMockParamDouble(&slot.mock, param.name)
        s.slider_id, s.slider_index = ui.UiId(c, name), i
        ui.UiSlider(c, name, &slot.values[i][0], f32(minimum), f32(maximum), {ui.Grow(), {}}, default_value = s.slot.defaults_values[i][0])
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
        in_fold: int = editorParamGroup(s.slot, groups, param)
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
            if fold == group_count && !editorHasOther(s.slot, groups[:group_count]) { continue }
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
    s.kit_context = ctx
    editorUpdate(ctx, s, !ctx.backend.headless)
    ui_kit.Begin(&s.ctx, &s.painter, &s.style, ctx)
    c: ^ui.Context = &s.ctx
    browser: ^fb.FileBrowser = &s.browser
    fb.FileBrowserUpdate(browser)
    busy: bool = browser.state == .BROWSING || browser.state == .PICKING
    if ui.UiPanel(c, "ntsc_editor", {size = {ui.Grow(), ui.Grow()}, direction = .LEFT_TO_RIGHT, padding = ui.PaddingAll(10), gap = 10}) {
        if ui.UiColumn(c, {gap = 8, size = {ui.Grow(), ui.Grow()}}) {
            if ui.UiRow(c, {gap = 8, size = {ui.Grow(), {}}}) {
                if ui.UiButton(c, "Open picture...##open_picture", {}, busy) { editorRequest(s, .OPEN_PICTURE) }
                if ui.UiButton(c, "Render video...##open_video", {}, busy || s.worker.working) { editorRequest(s, .OPEN_VIDEO) }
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
                ui.UiLabelDim(c, "Video quality (CRF)")
                ui.UiSliderInt(c, "##video_crf", &s.video_crf, 0, 51, {ui.Fixed(90), {}})
                // the picture is behind the controls while a worker renders (never in a scripted run: it renders at once)
                if s.worker.working { ui.UiLabelColored(c, "rendering...", {255, 190, 90, 255}) }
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
            editorPluginsPanel(s, busy)
            ui.UiSeparator(c)
            if s.slot != nil {
                ui.UiTitle(c, s.slot.label)
                if ui.UiRow(c, {gap = 6, size = {ui.Grow(), {}}}) {
                    // the looks are presets of the NTSC plug-in (the control "crt_look" is how it is told from the others)
                    if editorParamIndex(s.slot, "crt_look") >= 0 {
                        names: [EDITOR_PRESET_COUNT]string
                        for k in 0 ..< EDITOR_PRESET_COUNT { names[k] = editorPresetAt(k).name }
                        s.preset_id = ui.UiId(c, "##preset")
                        if ui.UiCombo(c, "##preset", names[:], &s.preset, {ui.Grow(), {}}, 12) {
                            n: int = editorApplyPreset(s, editorPresetAt(s.preset).json, true)
                            editorStatus("%s: %d controls set", editorPresetAt(s.preset).name, n)
                        }
                    } else {
                        ui.UiSpacer(c)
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
                editorControls(s)
            } else {
                ui.UiLabelDim(c, "No plug-in is loaded: pick one above and press Load.")
            }
        }
    }
    if s.worker.working && s.worker.video {
        open: bool = true
        v: ^EditorVideo = &s.video
        stages: [4]string = {"Getting ready (ffmpeg is downloaded the first time)...", "Cutting the video into frames...", "Rendering frames", "Encoding the video..."}
        text: string = stages[clamp(sync.atomic_load(&v.stage), 0, 3)]
        frames: int = sync.atomic_load(&v.frames)
        if sync.atomic_load(&v.stage) == 2 { text = fmt.tprintf("%s: %d of %d", text, sync.atomic_load(&v.frame), frames) }
        fraction: f32 = f32(sync.atomic_load(&v.frame)) / f32(max(frames, 1)) if sync.atomic_load(&v.stage) == 2 else 0
        if ui_picker.UiProgressDialog(c, "Rendering video##video_progress", &open, text, fraction) { sync.atomic_store(&v.cancel, true) }
    }
    result: fb.Result = fb.UiFileBrowser(c, browser)
    if result.kind == .OPENED {
        #partial switch s.request {
        case .OPEN_VIDEO:
            s.video.input_length = copy(s.video.input[:], result.path)
            dot: int = strings.last_index_byte(result.path, '.')
            editorRequest(s, .SAVE_VIDEO, fmt.tprintf("%s_ntsc.mp4", result.path[:dot] if dot > 0 else result.path))
        case .OPEN_PICTURE:
            name: string = fb.PathFileName(result.path)
            editorLoadPicture(ctx, s, s.file_bytes[:len(result.data)], name)
        case .OPEN_PRESET:
            n: int = editorApplyPreset(s, string(result.data), false)
            editorStatus("%s: %d controls set", fb.PathFileName(result.path), n)
        case .OPEN_CHAIN:
            n: int = editorApplyChain(s, string(result.data))
            editorStatus("%s: %d plug-ins in the chain", fb.PathFileName(result.path), n)
        case .OPEN_PLUGIN:
            if entry: int = editorPluginAddFile(s, result.path); entry >= 0 {
                s.plugin_pick = entry
                editorPluginLoad(s, entry)
            }
        }
    }
    if result.kind == .SAVED && s.request == .SAVE_VIDEO { editorVideoStart(s, string(s.video.input[:s.video.input_length]), result.path) }
    ui.UiEnd(c)
    ui.UiRender(c)
}

editorRequest :: proc(s: ^EditorState, request: EditorRequest, name: string = "") {
    s.request = request
    s.notice_length = 0
    switch request {
    case .NONE:
    case .OPEN_PICTURE: fb.FileBrowserOpen(&s.browser, s.file_bytes[:], EDITOR_PICTURE_FILTERS[:])
    case .OPEN_VIDEO: fb.FileBrowserOpenPath(&s.browser, EDITOR_VIDEO_FILTERS[:])
    case .SAVE_VIDEO: fb.FileBrowserSavePath(&s.browser, name, EDITOR_VIDEO_OUT_FILTERS[:])
    case .OPEN_PRESET: fb.FileBrowserOpen(&s.browser, s.preset_text[:], EDITOR_PRESET_FILTERS[:])
    case .OPEN_CHAIN: fb.FileBrowserOpen(&s.browser, s.preset_text[:], EDITOR_PRESET_FILTERS[:])
    case .SAVE_CHAIN: fb.FileBrowserSave(&s.browser, transmute([]u8)editorChainText(s), "ntsc_chain.json", EDITOR_PRESET_FILTERS[:])
    case .OPEN_PLUGIN: fb.FileBrowserOpen(&s.browser, s.file_bytes[:], EDITOR_PLUGIN_FILTERS[:])
    case .SAVE_PRESET: fb.FileBrowserSave(&s.browser, transmute([]u8)editorPresetText(s), "ntsc_preset.json", EDITOR_PRESET_FILTERS[:])
    case .SAVE_PICTURE:
        if editorEncode(s) { fb.FileBrowserSave(&s.browser, s.saved[:], "ntsc_result.png", EDITOR_PNG_FILTERS[:]) }
    }
}

// The result as PNG bytes, in `saved`
editorEncode :: proc(s: ^EditorState) -> bool {
    editorWait(s)
    return editorEncodeNow(s)
}

// The same for the worker (the picture of the last render is in `output`)
editorEncodeNow :: proc(s: ^EditorState) -> bool {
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
    // (a hair to the right and down: fitted, the middle of some screen pixels is exactly the border of two pixels of the picture, and every graphics driver takes another one of them)
    NUDGE :: f32(1.0 / 64.0)
    from: ui.Rect = {(info.actual - shown.x / scale) * 0.5 + NUDGE, (info.maximum - shown.y / scale) * 0.5 + NUDGE, shown.x / scale, shown.y / scale}
    to: ui.Rect = {info.rect.x + (info.rect.z - shown.x) * 0.5, info.rect.y + (info.rect.w - shown.y) * 0.5, shown.x, shown.y}
    painter.draw_texture(painter, info.texture, from, to, {255, 255, 255, 255})
}

// ------------------------------------------------------------------------------------------------------------------------
// The test

editorTarget: ui.Vec2
editorDragEnd: ui.Vec2
editorDragBefore: f32

// The middle of a button of the last frame, for a click of the script
editorFind :: proc(id: ui.Id) -> bool {
    rect, found := ui.UiElementRect(&editor.ctx, id)
    if found { editorTarget = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5} }
    return found
}

// The picture is the one of the controls and no worker is busy
editorSettled :: proc(ctx: ^kit.Context) -> bool {
    return !editor.worker.working && editor.rendered_key == editorKey(editor)
}

editorScript: []kit.Step = {
    kit.Wait(3),
    kit.WaitUntil(editorSettled, "the first render of the test card is done (a window renders on the worker)", 60),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        s: ^EditorState = editor
        if s.slot == nil { fmt.eprintfln("ntsc editor setup failed: %s", editorStatusText(s)) }
        return s.slot != nil && s.slot.mock.params_used > 150 && s.renders >= 1 && s.result_texture != kit.TEXTURE_NONE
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
        // every look of NTSCRT names controls of the plug-in (the files are read as they are in its presets folder)
        s: ^EditorState = editor
        for look in EDITOR_NTSCRT {
            if editorApplyPreset(s, look.json, true) <= 0 { fmt.eprintfln("the look %s sets no control", look.name); return false }
        }
        return len(EDITOR_NTSCRT) == 46
    }, "all 46 looks of NTSCRT set controls"),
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
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // plug-ins come and go while the editor runs: Brightness is loaded after NTSC and joins the chain, with its gain at 0 the picture is black, switched off the chain is NTSC alone again,
        // unloaded the slot is free; with nothing loaded the picture is the source; NTSC loads again (from the file built before: a closed library can stay mapped, so it is not built again)
        s: ^EditorState = editor
        s.width, s.height = EDITOR_CARD_WIDTH, EDITOR_CARD_HEIGHT
        editorMakeCard(s)
        editorUploadSource(ctx, s)
        editorApplyPreset(s, "", true)
        editorUpdate(ctx, s)
        n: int = s.width * s.height * 4
        if s.slot.render_ms <= 0 { return false }                // every plug-in of the chain is timed
        ntsc_alone: []f32 = make([]f32, n, context.temp_allocator)
        copy(ntsc_alone, s.output[:n])
        brightness: int
        for i in 0 ..< s.plugin_count { if s.plugins[i].name == "Brightness" { brightness = i } }
        if !editorPluginLoad(s, brightness) || s.order_count != 2 || s.slot.label != "Brightness" { fmt.eprintfln("load: %s", editorStatusText(s)); return false }
        s.slot.values[editorParamIndex(s.slot, "gain")][0] = 0
        s.slot.values[editorParamIndex(s.slot, "lift")][0] = 0
        editorUpdate(ctx, s)
        dark: f32
        for k in 0 ..< n { if k % 4 != 3 { dark = max(dark, s.output[k]) } }        // alpha stays
        if dark > 0.001 { fmt.eprintfln("chain: gain 0 gives %v", dark); return false }
        s.slot.enabled = false
        editorUpdate(ctx, s)
        for k in 0 ..< n { if s.output[k] != ntsc_alone[k] { fmt.eprintfln("chain: switched off differs at %d", k); return false } }
        s.slot.enabled = true
        // moved first: Brightness before NTSC, still black (NTSC keeps black dark enough)
        s.order[0], s.order[1] = s.order[1], s.order[0]
        editorUpdate(ctx, s)
        if s.renders < 3 { return false }
        editorPluginUnload(s, s.order[0])
        if s.order_count != 1 || s.slot == nil || s.slot.label != "NTSC" { fmt.eprintfln("unload: %s", editorStatusText(s)); return false }
        editorUpdate(ctx, s)
        for k in 0 ..< n { if s.output[k] != ntsc_alone[k] { fmt.eprintfln("unload: differs at %d", k); return false } }
        editorPluginUnload(s, s.order[0])
        if s.order_count != 0 || s.slot != nil { return false }
        editorUpdate(ctx, s)
        for k in 0 ..< n { if s.output[k] != s.source[k] { return false } }
        if !editorPluginLoad(s, 0) || s.order_count != 1 || s.slot.label != "NTSC" { fmt.eprintfln("reload: %s", editorStatusText(s)); return false }
        editorUpdate(ctx, s)
        for k in 0 ..< n { if s.output[k] != ntsc_alone[k] { fmt.eprintfln("reload: differs at %d", k); return false } }
        return true
    }, "plug-ins load and unload while the editor runs and form a chain"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // a chain file: NTSC with the Royale look and Brightness at half gain, written, undone, read back
        s: ^EditorState = editor
        editorApplyPreset(s, EDITOR_PRESETS[6].json, true)
        ntsc_slot: ^EditorSlot = s.slot
        brightness: int
        for i in 0 ..< s.plugin_count { if s.plugins[i].name == "Brightness" { brightness = i } }
        if !editorPluginLoad(s, brightness) { return false }
        s.slot.values[editorParamIndex(s.slot, "gain")][0] = 0.5
        s.slot.enabled = false
        text: string = strings.clone(editorChainText(s), context.temp_allocator)
        values: [ofx.OFX_MOCK_PARAMS][4]f32 = ntsc_slot.values
        choices: [ofx.OFX_MOCK_PARAMS]i32 = ntsc_slot.choices
        editorPluginUnload(s, s.order[1])
        editorReset(s)
        if editorApplyChain(s, text) != 2 { fmt.eprintfln("chain file: %s", editorStatusText(s)); return false }
        ntsc: ^EditorSlot = &s.slots[s.order[0]]
        bright: ^EditorSlot = &s.slots[s.order[1]]
        ok: bool = ntsc.label == "NTSC" && bright.label == "Brightness" && ntsc.enabled && !bright.enabled
        ok = ok && ntsc.values == values && ntsc.choices == choices && bright.values[editorParamIndex(bright, "gain")][0] == 0.5
        // a chain of another order, and a file that holds only one plug-in: the other is unloaded
        reversed: string = "{\"chain\": [{\"plugin\": \"Brightness\"}, {\"plugin\": \"Ntsc\"}, {\"plugin\": \"Nothing\"}]}"
        ok = ok && editorApplyChain(s, reversed) == 2 && s.slots[s.order[0]].label == "Brightness" && s.slots[s.order[1]].label == "NTSC" && s.slots[s.order[0]].enabled
        ok = ok && editorApplyChain(s, "{\"chain\": [{\"plugin\": \"Ntsc\"}]}") == 1 && s.order_count == 1 && s.slot.label == "NTSC"
        ok = ok && editorApplyChain(s, "[1]") == 0
        if !ok { return false }
        editorApplyChain(s, "{\"chain\": [{\"plugin\": \"Ntsc\"}]}")
        return s.order_count == 1
    }, "a chain is saved to a file and made again from it"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // the render of a window: handed to the worker thread, taken when done, and the picture is the one a render on this thread makes (the plug-in works with memory of both threads)
        s: ^EditorState = editor
        editorUpdate(ctx, s)
        renders: int = s.renders
        n: int = s.width * s.height * 4
        s.slot.values[editorParamIndex(s.slot, "snow")][0] = 0.3
        editorUpdate(ctx, s, true)
        out: bool = s.worker.working                          // out: the result is taken by the next update or a wait
        editorWait(s)
        from_worker: []f32 = make([]f32, n, context.temp_allocator)
        copy(from_worker, s.output[:n])
        s.rendered_key = 0
        editorUpdate(ctx, s)
        same: bool = true
        for k in 0 ..< n { if from_worker[k] != s.output[k] { same = false } }
        s.slot.values[editorParamIndex(s.slot, "snow")][0] = s.slot.defaults_values[editorParamIndex(s.slot, "snow")][0]
        // Play in a window goes one frame per render
        s.play = true
        frame: int = s.frame
        editorUpdate(ctx, s, true)
        editorUpdate(ctx, s, true)                            // the render is out: nothing is added
        editorWait(s)
        s.play = false
        return out && same && s.renders == renders + 3 && s.frame == frame + 1
    }, "a render on the worker thread gives the picture of one on this thread"),
    // the picture of the golden: the test card with the Royale look (the checks above changed the picture and the controls)
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        s: ^EditorState = editor
        editorMakeCard(s)
        editorUploadSource(ctx, s)
        editorApplyPreset(s, EDITOR_PRESETS[6].json, true)
        s.preset = 6
        s.notice_length = 0                                  // what the checks above said is not part of the picture
        editorStatus("%s: %d controls set", EDITOR_PRESETS[6].name, 0 if s.slot == nil else s.slot.mock.params_used)
        editorUpdate(ctx, s)
        return s.card && s.renders > 0
    }, "the test card with the Royale look is back"),
    kit.WaitUntil(editorSettled, "the picture of the controls is rendered", 60),
    kit.Wait(2),
    kit.Capture("ntsc_editor_royale"),
    kit.Wait(2),
    // real clicks on the buttons of the panel: Unload takes the plug-in out (the picture is the source again), Load puts the picked one back
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editorFind(editor.unload_ids[editor.order[0]]) }, "the Unload button of the first plug-in is there"),
    kit.ClickAt(&editorTarget),
    kit.WaitUntil(editorSettled, "the chain is rendered without the plug-in", 60),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        s: ^EditorState = editor
        n: int = s.width * s.height * 4
        for k in 0 ..< n { if s.output[k] != s.source[k] { return false } }
        return s.order_count == 0 && s.slot == nil && s.plugins[0].slot < 0
    }, "a click on Unload unloaded the plug-in and the picture is the source"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editorFind(editor.load_id) }, "the Load button is there"),
    kit.ClickAt(&editorTarget),
    kit.Wait(2),
    kit.WaitUntil(editorSettled, "the plug-in is loaded again and the picture is rendered", 120),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        s: ^EditorState = editor
        return s.order_count == 1 && s.slot != nil && s.slot.label == "NTSC" && s.plugins[0].slot >= 0 && s.output[0] != s.source[0]
    }, "a click on Load loaded the picked plug-in and the effect is on the picture"),
    // the switch, Down and Up with a second plug-in in the chain, by real clicks
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editorFind(editor.switch_ids[editor.order[0]]) }, "the switch of the first plug-in is there"),
    kit.ClickAt(&editorTarget),
    kit.WaitUntil(editorSettled, "the chain is rendered with the plug-in switched off", 60),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        s: ^EditorState = editor
        n: int = s.width * s.height * 4
        for k in 0 ..< n { if s.output[k] != s.source[k] { return false } }
        return !s.slots[s.order[0]].enabled
    }, "a click on the switch took the plug-in out of the chain (the picture is the source)"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editorFind(editor.switch_ids[editor.order[0]]) }, "the switch is still there"),
    kit.ClickAt(&editorTarget),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        s: ^EditorState = editor
        brightness: int
        for i in 0 ..< s.plugin_count { if s.plugins[i].name == "Brightness" { brightness = i } }
        return s.slots[s.order[0]].enabled && editorPluginLoad(s, brightness) && s.order_count == 2
    }, "the plug-in is switched on again and Brightness joins the chain"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editorFind(editor.down_ids[editor.order[0]]) }, "the Down button of the first row is there"),
    kit.ClickAt(&editorTarget),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { s: ^EditorState = editor; return s.slots[s.order[0]].label == "Brightness" && s.slots[s.order[1]].label == "NTSC" }, "a click on Down moved NTSC below Brightness"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editorFind(editor.up_ids[editor.order[1]]) }, "the Up button of the second row is there"),
    kit.ClickAt(&editorTarget),
    kit.Wait(3),
    kit.WaitUntil(editorSettled, "the chain is rendered in the order it has again", 60),
    kit.Check(proc(ctx: ^kit.Context) -> bool { s: ^EditorState = editor; return s.slots[s.order[0]].label == "NTSC" && s.slots[s.order[1]].label == "Brightness" }, "a click on Up moved NTSC back above Brightness"),
    // the two dropdowns, by a click and typed letters: the preset list of NTSC and the list of plug-ins
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        s: ^EditorState = editor
        for k in 0 ..< s.order_count { if s.slots[s.order[k]].label == "NTSC" { return editorFind(s.select_ids[s.order[k]]) } }
        return false
    }, "the row of NTSC is there"),
    kit.ClickAt(&editorTarget),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editor.slot != nil && editor.slot.label == "NTSC" && editorFind(editor.preset_id) }, "a click on a row selects the plug-in and its preset list is there"),
    kit.ClickAt(&editorTarget),
    kit.Wait(2),
    kit.Type("hyllian"),
    kit.Wait(2),
    kit.Tap(.ENTER),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        s: ^EditorState = editor
        crt: int = editorParamIndex(s.slot, "crt")
        return s.preset == 7 && crt >= 0 && s.slot.choices[crt] == 1
    }, "typing the name in the preset list and Enter chose CRT hyllian: the CRT is on"),
    kit.WaitUntil(editorSettled, "the picture of the preset is rendered", 60),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editorFind(editor.pick_id) }, "the plug-in list is there"),
    kit.ClickAt(&editorTarget),
    kit.Wait(2),
    kit.Type("scan"),
    kit.Wait(2),
    kit.Tap(.ENTER),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { s: ^EditorState = editor; return s.plugins[s.plugin_pick].name == "Scanlines" && editorFind(s.load_id) }, "typing in the plug-in list chose Scanlines"),
    kit.ClickAt(&editorTarget),
    kit.Wait(2),
    kit.WaitUntil(editorSettled, "Scanlines is loaded and the chain is rendered", 120),
    kit.Check(proc(ctx: ^kit.Context) -> bool { s: ^EditorState = editor; return s.order_count == 3 && s.slots[s.order[2]].label == "Scanlines" }, "Load put Scanlines at the end of the chain"),
    // a real drag on a slider: press in the middle of the last slider of Scanlines, move to the right, release
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        s: ^EditorState = editor
        for k in 0 ..< s.order_count { if s.slots[s.order[k]].label == "Scanlines" { return editorFind(s.select_ids[s.order[k]]) } }
        return false
    }, "the row of Scanlines is there"),
    kit.ClickAt(&editorTarget),
    kit.Wait(4),
    kit.WaitUntil(editorSettled, "the picture is rendered", 60),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        editorDragBefore = editor.slot.values[editor.slider_index][0]
        ok: bool = editor.slot.label == "Scanlines" && editorFind(editor.slider_id)
        editorDragEnd = {editorTarget.x + 80, editorTarget.y}
        return ok
    }, "a slider of Scanlines is there"),
    kit.MoveAt(&editorTarget),
    kit.Wait(2),
    kit.MouseDownStep(),
    kit.Wait(2),
    kit.MoveAt(&editorDragEnd),
    kit.Wait(3),
    kit.MouseUpStep(),
    kit.Wait(3),
    kit.WaitUntil(editorSettled, "the dragged value is rendered", 60),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editor.slot.values[editor.slider_index][0] != editorDragBefore }, "a drag on the slider changed the value"),
    // a long scrub of a control makes a picture per step: a texture slot that is not given back ran out after 63 of them and no demo showed a new picture again
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        s: ^EditorState = editor
        frame: int = s.frame
        ok: bool = true
        for _ in 0 ..< 3 * kit.HEADLESS_TEXTURES {
            s.frame += 1                                    // a new key, as a new slider value is
            editorRender(ctx, s)
            ok = ok && s.result_texture != kit.TEXTURE_NONE && kit.TextureSize(ctx, s.result_texture) == kit.Vec2{f32(s.width), f32(s.height)}
        }
        s.frame = frame                                     // the pictures taken at the end show the frame they had
        editorRender(ctx, s)
        return ok
    }, "after many renders in a row there is still a picture of the new result"),
    // a video through the chain: a clip made by ffmpeg, the frames rendered by the worker, the result encoded (skipped when ffmpeg is not installed: a test never downloads it)
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        ffmpeg, found := ffmpeg_setup.FfmpegFind("", context.temp_allocator)
        if !found { return true }
        folder: string = "ntsc_editor_video_test"
        os.remove_all(folder)
        defer os.remove_all(folder)
        if os.make_directory_all(folder) != nil { return false }
        clip: string = fmt.tprintf("%s/clip.mp4", folder)
        made, _, _, made_error := pcap.Exec({command = {ffmpeg.path, "-y", "-v", "error", "-f", "lavfi", "-i", "testsrc=duration=0.5:size=160x120:rate=10", "-pix_fmt", "yuv420p", clip}}, context.temp_allocator)
        if made_error != nil || made.exit_code != 0 { return false }
        s: ^EditorState = editor
        editorVideoStart(s, clip, fmt.tprintf("%s/clip_ntsc.mp4", folder))
        editorWait(s)
        counted, count, _, count_error := pcap.Exec({command = {ffmpeg_setup.FfprobeOf(ffmpeg.path), "-v", "error", "-count_frames", "-select_streams", "v:0", "-show_entries", "stream=nb_read_frames", "-of", "csv=p=0", fmt.tprintf("%s/clip_ntsc.mp4", folder)}}, context.temp_allocator)
        return s.video.ok && s.video.frames == 5 && count_error == nil && counted.exit_code == 0 && strings.trim_space(string(count)) == "5"
    }, "a video is cut, rendered through the chain frame by frame and encoded again (5 frames)"),
}
