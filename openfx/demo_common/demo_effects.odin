#+private file
package demo_common

// A host and two plug-ins in one window. The host builds the example plug-ins (openfx/example_invert and example_brightness) into bundles
// in the openfx folder, finds them by scanning that folder, loads each one and lets you choose between them. Every plug-in has a host of its
// own (OfxMockHost): it describes itself to it, and the parameters it defined (doubles) become sliders. A change of a slider is written
// to the plug-in, followed by "instance changed" and a render of the gradient on the left into the image on the right.

import "core:fmt"
import "core:strings"
import kit "../../demo_kit"
import ofx ".."
import ui "../../immediate_ui"
import ui_default "../../immediate_ui/default_style"
import ui_kit "../../immediate_ui/kit"

@(private="package")
demo_effects: kit.Demo = {
    name = "effects",
    init = init,
    finit = finit,
    draw = draw,
    script = script,
}

COLUMNS   :: 32
ROWS      :: 12
CELL      :: 14
MAX_SLOTS :: 5
TEXT_CAPACITY :: 33         // 32 characters and the 0 behind them

Slot :: struct {
    mock:    ofx.OfxMockHost,           // a few tens of KB each: static storage
    library: ofx.OfxLibrary,
    plugin:  ^ofx.OfxPlugin,
    shared:  bool,                      // a second instance of a plug-in another slot loaded: no library or load action of its own
    label:   string,
    values:  [ofx.OFX_MOCK_PARAMS][4]f32,   // the sliders of a parameter: one for a double, three for an RGB
    choices: [ofx.OFX_MOCK_PARAMS]i32,      // the chosen option of a choice parameter
    texts:   [ofx.OFX_MOCK_PARAMS][TEXT_CAPACITY]u8,    // the text of a string parameter the user types (always ends with a 0: the plug-in reads it as a C string)
    text_lengths: [ofx.OFX_MOCK_PARAMS]int,
    pipeline_text: [384]u8,                 // what the last render sequence asked the plug-in and what it answered
    pipeline_len:  int,
    overlay: bool,                          // the plug-in announced an overlay interact and the mock made its instance
    curve_points: [ofx.OFX_MOCK_POINTS][2]f64,   // the tone curve as the host curve editor holds it for this instance; render hands it to the parameter
    curve_count:  int,
    time_end: f32,                          // the end of the time domain the plug-in answered (it starts at 0), TIME_END when it did not
}

slots: [MAX_SLOTS]Slot
slot_count: int
selected: int
source: [ROWS][COLUMNS][4]f32
output: [ROWS][COLUMNS][4]f32
scratch_source, scratch_output: [ROWS * COLUMNS * 4]f32   // the pictures in the depth and components the host hands the plug-in, as floats for the alignment
field_choice: int                      // 0 both (a frame without fields), 1 lower, 2 upper: the field the host asks the plug-in to render
sequence_requested: bool                // the button asks for the whole time domain as a sequence render
sequence_frames: int                    // what the last one rendered, how it ended and how often the plug-in read the curve of the host
sequence_status: ofx.OfxStatus
sequence_reads: int
recreate_requested: bool               // the button destroys the instance of the selected plug-in and makes a new one
recreations: int
messages_mark: int                      // a script counts messages from here
recreate_probe: ofx.OfxStatus           // what a render answered while there was no instance
components_choice: int                  // 0 RGBA, 1 RGB, 2 Alpha
other_reference: [ROWS][COLUMNS][4]f32      // the picture of another instance, to see that it did not change
depth_reference: [ROWS][COLUMNS][4]f32      // the float render, to compare the other depths with
depth_choice: int                       // 0 float, 1 16 bit, 2 8 bit: the depth of the clips the host gives the plug-in
// The text field of the string parameter is a widget of the ui library (caret, selection, words, clipboard, undo and the hotkeys of its key map): the demo has a ui context of its
// own for it, a floating window at TEXT_RECT, drawn over what the kit drew.
ui_storage: ui.Storage(512, 1024, 512, 16384)       // the controls of a plug-in with sections (NTSC has 172 and 16 sections) are ui widgets too
ui_context: ui.Context
ui_painter: ui_default.Painter
ui_style: ui.Style
dialogs_answered: int                   // dialogs the plug-in asked the host for (the label "help") and the host answered with the dialog action
animate: bool                           // keys on the double parameters (not "smooth"): minimum at time 0, maximum at 5, minimum at 10
clip_time: f32
limit: bool                             // render only the columns from region_from to region_to: the host sends them as the region to render
region_from: f32
region_to: f32 = COLUMNS
cpus: f32 = 4                          // the threads the host offers: a plug-in that splits its render uses that many
curve_drag: int = -1                         // the control point the mouse holds
curve_version: int
cancel_renders: bool                    // the user cancels: the host answers "no" to the progress updates of a plug-in
pen_down: bool                          // the pen of the overlay went down in the output picture and the button is still held

DEPTH_NAMES  := [3]string{"clips: float", "clips: 16 bit", "clips: 8 bit"}
RECREATE_RECT :: kit.Rect{1010, 380, 250, 32}
SEQUENCE_RECT :: kit.Rect{1010, 266, 250, 32}
FIELD_RECT   :: kit.Rect{1120, 150, 140, 32}
FIELD_NAMES  := [3]string{"fields: both", "fields: lower", "fields: upper"}
COMPONENTS_RECT :: kit.Rect{910, 188, 200, 32}
COMPONENT_NAMES := [3]string{"pixels: RGBA", "pixels: RGB", "pixels: alpha"}
DEPTH_RECT   :: kit.Rect{910, 150, 200, 32}
CURVE_RECT   :: kit.Rect{600, 452, 130, 130}
TEXT_PAD     :: 4
TEXT_RECT    :: kit.Rect{820, 490, 200, 32}      // the string parameter the user types ("label"), right of the curve editor; what the plug-in answers ("echo") is written beside it
                                                  // (the last message of the plug-in is drawn from y 530 on)
CPUS_RECT    :: kit.Rect{810, 592, 300, 32}
CANCEL_RECT  :: kit.Rect{600, 592, 200, 32}
LIMIT_RECT   :: kit.Rect{600, 188, 200, 32}
FROM_RECT    :: kit.Rect{600, 226, 300, 32}
TO_RECT      :: kit.Rect{600, 264, 300, 32}
UNRENDERED   :: [4]f32{0.15, 0.15, 0.15, 1}     // what the output holds where nothing was rendered

ANIMATE_RECT :: kit.Rect{600, 112, 200, 32}
TIME_RECT    :: kit.Rect{600, 150, 300, 32}
TIME_END     :: 10                                      // the time domain of a plug-in that does not answer the question
status: string

BUTTON :: kit.Rect{40, 58, 200, 32}

buttonRect :: proc "contextless" (index: int) -> kit.Rect {
    return {BUTTON.x + f32(index) * (BUTTON.z + 10), BUTTON.y, BUTTON.z, BUTTON.w}
}

sliderRect :: proc "contextless" (index: int) -> kit.Rect {
    return {40, 112 + f32(index) * 38, 520, 32}
}

// What the keys of the animation say for Brightness (gain 0 -> 4 -> 0, lift -1 -> 1 -> -1 at times 0, 5, 10, held outside), averaged over a
// window of the given width centred on the time when it is above 0: the check of the plug-in's smoothing, computed here by sampling.
keyedValues :: proc "contextless" (time, window: f32) -> (gain, lift: f32) {
    SAMPLES :: 400
    count: int = SAMPLES if window > 0 else 1
    for i in 0 ..< count {
        at: f32 = time
        if window > 0 { at = time - window * 0.5 + window * (f32(i) + 0.5) / SAMPLES }
        at = clamp(at, 0, TIME_END)
        peak: f32 = 1 - abs(at - TIME_END * 0.5) / (TIME_END * 0.5)
        gain += 4 * peak / f32(count)
        lift += (-1 + 2 * peak) / f32(count)
    }
    return
}

// Is the middle pixel of the first row (a colour of the gradient) source * gain + lift, red and blue?
pixelIs :: proc "contextless" (gain, lift: f32) -> bool {
    x: int = 8
    return abs(output[0][x][0] - (source[0][x][0] * gain + lift)) < 0.02 && abs(output[0][x][2] - (source[0][x][2] * gain + lift)) < 0.02
}

// The buttons of a choice parameter sit in the row of a slider, after its name.
choiceRect :: proc "contextless" (index: int, option: int) -> kit.Rect {
    row: kit.Rect = sliderRect(index)
    return {row.x + 70 + f32(option) * 130, row.y, 120, row.w}
}

init :: proc(ctx: ^kit.Context) {
    ui_kit.PainterInit(&ui_painter)
    ui_style = ui_default.StyleMake()
    ui_storage = {}
    ui.UiInit(&ui_context, &ui_storage, ui_default.Measure, &ui_painter)
    slots = {}
    slot_count = 0
    selected = 0
    rendered_key = {slot = -1}
    animate = false
    clip_time = 0
    limit = false
    cancel_renders = false
    cpus = 4
    depth_choice, components_choice = 0, 0
    field_choice = 0
    sequence_requested, sequence_frames, sequence_status, sequence_reads = false, 0, 0, 0
    recreate_requested, recreations, recreate_probe = false, 0, 0
    curve_drag, curve_version = -1, 0
    ofx.OfxMockThreadsReset()
    region_from = 0
    region_to = COLUMNS
    output = {}
    status = ""
    ctx.background = kit.WHITE
    for y in 0 ..< ROWS {
        for x in 0 ..< COLUMNS {
            v: f32 = f32(x) / f32(COLUMNS - 1)
            source[y][x] = {v, f32(y) / f32(ROWS - 1), 1 - v, 1}
        }
    }

    // The bundles of this demo have a folder of their own: the tests of the package and the console demo build bundles in openfx/ at the same
    // time when packages run side by side, and two builds of one file would clash.
    folder: string = strings.trim_suffix(#directory, "demo_common/")
    bundles: string = fmt.tprintf("%sbundles_effects", folder)
    for name in ([4]string{"Invert", "Brightness", "Ntsc", "Scanlines"}) {
        log: string
        binary: string
        // other packages build the same plug-in sources while the tests run side by side, and two compiler runs over one package can clash: once more
        for _ in 0 ..< 3 {
            binary = ofx.OfxBuildPluginBundle(fmt.tprintf("%sexample_%s", folder, strings.to_lower(name, context.temp_allocator)), fmt.tprintf("%s/%s.ofx.bundle", bundles, name), &log)
            if binary != "" { break }
            fmt.eprintfln("effects demo: building %s failed: %s", name, log)
        }
        if binary == "" {
            status = fmt.tprintf("building %s failed: %s", name, log)
            return
        }
        delete(binary)
    }

    binaries: [dynamic]string = ofx.OfxFindBundles(bundles)
    defer ofx.OfxBundlePathsDelete(binaries)
    // NTSC and Scanlines go last, in that order: the second instance of Brightness keeps its place before them
    for stage in 0 ..< 3 {
        for binary in binaries {
            if slot_count >= MAX_SLOTS { break }
            wanted: int = 1 if strings.contains(binary, "Ntsc") else 2 if strings.contains(binary, "Scanlines") else 0
            if wanted != stage { continue }
            if slotLoad(&slots[slot_count], binary) { slot_count += 1 }
        }
        if stage == 0 {
            for i in 0 ..< slot_count {
                if slots[i].label == "Brightness" && slot_count < MAX_SLOTS && slotShare(&slots[slot_count], &slots[i]) {
                    slot_count += 1
                    break
                }
            }
        }
    }
    status = fmt.tprintf("%d plug-ins found in %s", slot_count, "openfx/bundles_effects")
}

// A plug-in that defines group parameters has its controls in a panel of the ui library: one scrolling lane, a fold per group. The panel is as high as PANEL_SHOWN slider rows
// of the flat list, so what is below it keeps its place.
PANEL_RECT  :: kit.Rect{40, 112, 520, 300}
PANEL_SHOWN :: 8
MAX_GROUPS  :: 16                       // folds the panel makes; a parameter of a group past that, or of a parent that is no group, is listed in a fold "other"
OPTIONS_MAX :: 8

slotGrouped :: proc(slot: ^Slot) -> bool {
    for i in 0 ..< slot.mock.params_used { if slot.mock.params[i].type == ofx.OFX_PARAM_TYPE_GROUP { return true } }
    return false
}

// The number of the fold a parameter is in: -1 none (listed first), MAX_GROUPS for "other"
paramGroup :: proc(slot: ^Slot, groups: []int, param: ^ofx.OfxMockParam) -> int {
    parent: string = ofx.OfxMockGetString(param.set, ofx.OFX_PARAM_PROP_PARENT)
    if parent == "" { return -1 }
    for g, k in groups { if string(slot.mock.params[g].name) == parent { return k } }
    return MAX_GROUPS
}

controlsPanel :: proc(slot: ^Slot) {
    groups: [MAX_GROUPS]int          // the index of the group parameter of each fold
    group_count: int
    for i in 0 ..< slot.mock.params_used {
        if slot.mock.params[i].type == ofx.OFX_PARAM_TYPE_GROUP && group_count < MAX_GROUPS {
            groups[group_count] = i
            group_count += 1
        }
    }
    window: string = fmt.tprintf("##controls_window%d", selected)
    // the end calls of the ui run when the `if` that opened them ends: the body goes inside of it
    if ui.UiWindow(&ui_context, window, {PANEL_RECT.x, PANEL_RECT.y}, {ui.Fixed(PANEL_RECT.z), ui.Fixed(PANEL_RECT.w)}, {direction = .TOP_TO_BOTTOM}) {
        if ui.UiScroll(&ui_context, "##controls", {ui.Grow(), ui.Grow()}, {direction = .TOP_TO_BOTTOM, gap = 4, padding = {0, 12, 0, 0}}) {
            // the parameters without a group first, then a fold for every group, then the fold of what did not fit
            for fold in -1 ..= group_count {
                if fold == group_count && !hasOther(slot, groups[:group_count]) { continue }
                if fold < 0 {
                    controlsOfFold(slot, groups[:group_count], fold)
                    continue
                }
                title: string = "other"
                if fold < group_count { title = ofx.OfxMockGetString(slot.mock.params[groups[fold]].set, ofx.OFX_PROP_LABEL) }
                if ui.UiCollapsing(&ui_context, fmt.tprintf("%s##fold%d", title, fold)) { controlsOfFold(slot, groups[:group_count], fold) }
            }
        }
    }
}

// The widgets of the parameters that belong to a fold (-1: no group; the last fold, number group_count, is "other")
controlsOfFold :: proc(slot: ^Slot, groups: []int, fold: int) {
    for i in 0 ..< slot.mock.params_used {
        param: ^ofx.OfxMockParam = &slot.mock.params[i]
        if param.type == ofx.OFX_PARAM_TYPE_GROUP { continue }
        in_fold: int = paramGroup(slot, groups, param)
        if in_fold == MAX_GROUPS { in_fold = len(groups) }
        if in_fold == fold { paramWidget(slot, i) }
    }
}

hasOther :: proc(slot: ^Slot, groups: []int) -> bool {
    for i in 0 ..< slot.mock.params_used {
        if slot.mock.params[i].type != ofx.OFX_PARAM_TYPE_GROUP && paramGroup(slot, groups, &slot.mock.params[i]) == MAX_GROUPS { return true }
    }
    return false
}

// The widget of a parameter: a slider for a number, a toggle, a drop down for a choice. The ids carry the index, labels may repeat between sections.
paramWidget :: proc(slot: ^Slot, i: int) {
    param: ^ofx.OfxMockParam = &slot.mock.params[i]
    label: string = ofx.OfxMockGetString(param.set, ofx.OFX_PROP_LABEL)
    if label == "" { label = string(param.name) }
    name: string = fmt.tprintf("%s##param%d", label, i)
    switch param.type {
    case ofx.OFX_PARAM_TYPE_DOUBLE:
        _, minimum, maximum, _ := ofx.OfxMockParamDouble(&slot.mock, param.name)
        ui.UiSlider(&ui_context, name, &slot.values[i][0], f32(minimum), f32(maximum))
    case ofx.OFX_PARAM_TYPE_INTEGER:
        minimum, _ := ofx.OfxMockGetInt(param.set, ofx.OFX_PARAM_PROP_MIN)
        maximum, _ := ofx.OfxMockGetInt(param.set, ofx.OFX_PARAM_PROP_MAX)
        value: int = int(slot.choices[i])
        if ui.UiSliderInt(&ui_context, name, &value, int(minimum), int(maximum)) { slot.choices[i] = i32(value) }
    case ofx.OFX_PARAM_TYPE_BOOLEAN:
        value: bool = slot.choices[i] != 0
        if ui.UiToggle(&ui_context, name, &value) { slot.choices[i] = 1 if value else 0 }
    case ofx.OFX_PARAM_TYPE_CHOICE:
        options: ^ofx.OfxMockProp = ofx.OfxMockFind(param.set, ofx.OFX_PARAM_PROP_CHOICE_OPTION)
        names: [OPTIONS_MAX]string
        count: int = min(options.count if options != nil else 0, OPTIONS_MAX)
        for k in 0 ..< count { names[k] = string(options.strings[k]) }
        value: int = int(slot.choices[i])
        if count > 0 && ui.UiCombo(&ui_context, name, names[:count], &value) { slot.choices[i] = i32(value) }
    }
}

// Load a binary, give its first plug-in a host and let it describe itself.
slotLoad :: proc(slot: ^Slot, binary: string) -> bool {
    ok: bool
    slot.library, ok = ofx.OfxLibraryLoad(binary)
    if !ok { return false }
    slot.plugin = ofx.OfxLibraryPlugin(&slot.library, 0)
    if slot.plugin == nil { return false }
    ofx.OfxMockHostInit(&slot.mock, "OdinDemoWindow")
    ofx.OfxPluginSetHost(&slot.library, slot.plugin, &slot.mock.host)
    if ofx.OfxFailed(ofx.OfxPluginAction(slot.plugin, ofx.OFX_ACTION_LOAD)) { return false }
    return slotDescribe(slot)
}

// A second effect instance of the plug-in of another slot: the plug-in is loaded once, this slot has a host (a mock) and an instance of
// its own, so the parameters and the state of the two instances must stay apart.
slotShare :: proc(slot: ^Slot, from: ^Slot) -> bool {
    slot.plugin, slot.shared = from.plugin, true
    ofx.OfxMockHostInit(&slot.mock, "OdinDemoWindow")
    if !slotDescribe(slot) { return false }
    slot.label = "Brightness (2)"
    return true
}

slotDescribe :: proc(slot: ^Slot) -> bool {
    effect: ofx.OfxImageEffectHandle = ofx.OfxMockEffectHandle(&slot.mock)
    context_args: ofx.OfxMockSet
    ofx.OfxMockSetString(&context_args, ofx.OFX_IMAGE_EFFECT_PROP_CONTEXT, ofx.OFX_IMAGE_EFFECT_CONTEXT_FILTER)
    steps: [2]ofx.OfxStatus = {
        ofx.OfxPluginAction(slot.plugin, ofx.OFX_ACTION_DESCRIBE, rawptr(effect)),
        ofx.OfxPluginAction(slot.plugin, ofx.OFX_IMAGE_EFFECT_ACTION_DESCRIBE_IN_CONTEXT, rawptr(effect), ofx.OfxMockSetHandle(&context_args)),
    }
    for step in steps { if ofx.OfxFailed(step) { return false } }
    if ofx.OfxFailed(ofx.OfxPluginAction(slot.plugin, ofx.OFX_ACTION_CREATE_INSTANCE, rawptr(effect))) { return false }
    slot.overlay = ofx.OfxMockOverlayCreate(&slot.mock)
    // The time domain: a plug-in that knows its length says so (first and last frame), else the host takes TIME_END. The timeline suite shows the same bounds.
    slot.time_end = TIME_END
    slot.curve_points[0], slot.curve_points[1], slot.curve_count = {0, 0}, {1, 1}, 2
    domain_in, domain_out: ofx.OfxMockSet
    if ofx.OfxPluginAction(slot.plugin, ofx.OFX_IMAGE_EFFECT_ACTION_GET_TIME_DOMAIN, rawptr(effect), ofx.OfxMockSetHandle(&domain_in), ofx.OfxMockSetHandle(&domain_out)) == ofx.OFX_STAT_OK {
        if last, found := ofx.OfxMockGetDouble(&domain_out, ofx.OFX_IMAGE_EFFECT_PROP_FRAME_RANGE, 1); found && last > 0 { slot.time_end = f32(last) }
    }
    slot.mock.timeline_last = f64(slot.time_end)
    row_bytes: int = COLUMNS * size_of([4]f32)
    _ = ofx.OfxMockSetClipImage(&slot.mock, ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source, COLUMNS, ROWS, row_bytes, ofx.OFX_BIT_DEPTH_FLOAT)
    _ = ofx.OfxMockSetClipImage(&slot.mock, ofx.OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output, COLUMNS, ROWS, row_bytes, ofx.OFX_BIT_DEPTH_FLOAT)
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

finit :: proc(ctx: ^kit.Context) {
    for i in 0 ..< slot_count {
        if slots[i].shared { continue }                   // the plug-in belongs to the slot that loaded it
        if slots[i].plugin != nil { ofx.OfxPluginAction(slots[i].plugin, ofx.OFX_ACTION_UNLOAD) }
        ofx.OfxLibraryUnload(&slots[i].library)
    }
    slot_count = 0
}

// What the host does when the user edits a parameter: write the values, tell the plug-in, ask for a frame.
// The questions a host asks before a render, in the order of the standard: the region of definition of the output, the region of the
// source needed for the region to render, the frames of the source needed. A plug-in that does not answer (reply default) gets the
// defaults: the whole image, the same time. Returns the render window (the region of definition) and notes the answers in the slot.
pipeline :: proc(slot: ^Slot, effect: ofx.OfxImageEffectHandle) -> (window: [4]i32) {
    time: f64 = f64(clip_time)
    rod: [4]f64 = {0, 0, COLUMNS, ROWS}
    roi: [4]f64
    wanted: [4]f64
    frames: [2]f64 = {time, time}
    answered: [3]bool

    in_args, out_args: ofx.OfxMockSet
    ofx.OfxMockSetDouble(&in_args, ofx.OFX_PROP_TIME, time)
    if ofx.OfxPluginAction(slot.plugin, ofx.OFX_IMAGE_EFFECT_ACTION_GET_REGION_OF_DEFINITION, rawptr(effect), ofx.OfxMockSetHandle(&in_args), ofx.OfxMockSetHandle(&out_args)) == ofx.OFX_STAT_OK {
        answered[0] = true
        for i in 0 ..< 4 { rod[i], _ = ofx.OfxMockGetDouble(&out_args, ofx.OFX_IMAGE_EFFECT_PROP_REGION_OF_DEFINITION, i) }
    }
    // The region to render is what the user limited it to, inside of the region of definition; the source region needed is asked for it.
    wanted = rod
    if limit {
        wanted[0] = max(rod[0], f64(min(region_from, region_to)))
        wanted[2] = min(rod[2], f64(max(region_from, region_to)))
    }
    roi = wanted
    for v, i in wanted { ofx.OfxMockSetDouble(&in_args, ofx.OFX_IMAGE_EFFECT_PROP_REGION_OF_INTEREST, v, i) }
    out_args = {}
    if ofx.OfxPluginAction(slot.plugin, ofx.OFX_IMAGE_EFFECT_ACTION_GET_REGIONS_OF_INTEREST, rawptr(effect), ofx.OfxMockSetHandle(&in_args), ofx.OfxMockSetHandle(&out_args)) == ofx.OFX_STAT_OK {
        answered[1] = true
        for i in 0 ..< 4 { roi[i], _ = ofx.OfxMockGetDouble(&out_args, ofx.OFX_IMAGE_CLIP_PROP_ROI_PREFIX + "Source", i) }
    }
    out_args = {}
    if ofx.OfxPluginAction(slot.plugin, ofx.OFX_IMAGE_EFFECT_ACTION_GET_FRAMES_NEEDED, rawptr(effect), ofx.OfxMockSetHandle(&in_args), ofx.OfxMockSetHandle(&out_args)) == ofx.OFX_STAT_OK {
        answered[2] = true
        for i in 0 ..< 2 { frames[i], _ = ofx.OfxMockGetDouble(&out_args, ofx.OFX_IMAGE_CLIP_PROP_FRAME_RANGE_PREFIX + "Source", i) }
    }
    for v, i in wanted { window[i] = i32(v) }
    text: string = fmt.bprintf(slot.pipeline_text[:], "time domain 0 %v, region of definition %v %v, render window %v %v, source region %v %v, source frames %.2f %.2f|%s, %s, %s",
        slot.time_end, [2]i32{i32(rod[0]), i32(rod[1])}, [2]i32{i32(rod[2]), i32(rod[3])}, [2]i32{window[0], window[1]}, [2]i32{window[2], window[3]}, [2]i32{i32(roi[0]), i32(roi[1])}, [2]i32{i32(roi[2]), i32(roi[3])}, frames[0], frames[1],
        "region of definition from the plug-in" if answered[0] else "region of definition by default",
        "source region from the plug-in" if answered[1] else "source region by default",
        "frames from the plug-in" if answered[2] else "frames by default")
    slot.pipeline_len = len(text)
    return
}

// The clips of the host at the chosen depth and components: integer or short pictures are the quantised float ones, RGB drops the
// alpha, Alpha keeps only it. What the host shows of the output is its own float RGBA picture again (an alpha only output is shown as
// grey), so an unrendered pixel (converted the same way) stays recognisable.
CHANNELS := [3]int{4, 3, 1}
SIZES    := [3]int{4, 2, 1}          // bytes of a channel per depth: float, 16 bit, 8 bit

scratchAt :: proc(buffer: ^[ROWS * COLUMNS * 4]f32, offset: int) -> [^]u8 { return (cast([^]u8)buffer)[offset:] }

packPixel :: proc(dst: [^]u8, pixel: [4]f32) {
    channels: int = CHANNELS[components_choice]
    for k in 0 ..< channels {
        v: f32 = pixel[k] if components_choice != 2 else pixel[0]       // an alpha only picture is made of the red ramp, so there is something to see
        switch depth_choice {
        case 0: (cast([^]f32)dst)[k] = v
        case 1: (cast([^]u16)dst)[k] = u16(v * 65535 + 0.5)
        case 2: dst[k] = u8(v * 255 + 0.5)
        }
    }
}

unpackPixel :: proc(src: [^]u8) -> (pixel: [4]f32) {
    pixel = {0, 0, 0, 1}
    channels: int = CHANNELS[components_choice]
    for k in 0 ..< channels {
        v: f32
        switch depth_choice {
        case 0: v = (cast([^]f32)src)[k]
        case 1: v = f32((cast([^]u16)src)[k]) / 65535
        case 2: v = f32(src[k]) / 255
        }
        if components_choice == 2 { pixel = {v, v, v, v} } else { pixel[k] = v }
    }
    return
}

pixelBytes :: proc() -> int { return CHANNELS[components_choice] * SIZES[depth_choice] }

depthImages :: proc(slot: ^Slot) {
    slot.mock.images_used = 0
    depths: [3]cstring = {ofx.OFX_BIT_DEPTH_FLOAT, ofx.OFX_BIT_DEPTH_SHORT, ofx.OFX_BIT_DEPTH_BYTE}
    components: [3]cstring = {ofx.OFX_IMAGE_COMPONENT_RGBA, ofx.OFX_IMAGE_COMPONENT_RGB, ofx.OFX_IMAGE_COMPONENT_ALPHA}
    depth_name, components_name: cstring = depths[depth_choice], components[components_choice]
    if depth_choice == 0 && components_choice == 0 {
        _ = ofx.OfxMockSetClipImage(&slot.mock, ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source, COLUMNS, ROWS, COLUMNS * size_of([4]f32), depth_name, components_name)
        _ = ofx.OfxMockSetClipImage(&slot.mock, ofx.OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output, COLUMNS, ROWS, COLUMNS * size_of([4]f32), depth_name, components_name)
        return
    }
    size: int = pixelBytes()
    for y in 0 ..< ROWS { for x in 0 ..< COLUMNS {
        packPixel(scratchAt(&scratch_source, (y * COLUMNS + x) * size), source[y][x])
        packPixel(scratchAt(&scratch_output, (y * COLUMNS + x) * size), output[y][x])
    } }
    _ = ofx.OfxMockSetClipImage(&slot.mock, ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, scratchAt(&scratch_source, 0), COLUMNS, ROWS, COLUMNS * size, depth_name, components_name)
    _ = ofx.OfxMockSetClipImage(&slot.mock, ofx.OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, scratchAt(&scratch_output, 0), COLUMNS, ROWS, COLUMNS * size, depth_name, components_name)
}

depthResult :: proc() {
    if depth_choice == 0 && components_choice == 0 { return }
    background: [4]f32 = UNRENDERED
    wanted: [16]u8
    packPixel(raw_data(wanted[:]), background)
    size: int = pixelBytes()
    for y in 0 ..< ROWS { for x in 0 ..< COLUMNS {
        at: int = (y * COLUMNS + x) * size
        output[y][x] = unpackPixel(scratchAt(&scratch_output, at))
        unrendered: bool = true
        for k in 0 ..< size { unrendered &&= scratchAt(&scratch_output, at)[k] == wanted[k] }
        if unrendered { output[y][x] = UNRENDERED }
    } }
}

// Everything a render depends on, as the host user sets it: when it differs from the key of the last render, the picture is stale.
RenderKey :: struct {
    slot:       int,
    values:     [ofx.OFX_MOCK_PARAMS][4]f32,
    choices:    [ofx.OFX_MOCK_PARAMS]i32,
    texts:      u64,              // a hash of the typed texts
    animate:    bool,
    time:       f32,
    region:     [3]f32,           // limit, from, to
    cancel:     bool,
    cpus:       f32,
    curve:      int,
    depth, components, field: int,
}
rendered_key: RenderKey = {slot = -1}

// FNV-1a over what is typed into the string parameters: the render key only has to see that it changed
textsHash :: proc(slot: ^Slot) -> u64 {
    hash: u64 = 14695981039346656037
    for i in 0 ..< slot.mock.params_used {
        for k in 0 ..< slot.text_lengths[i] { hash = (hash ~ u64(slot.texts[i][k])) * 1099511628211 }
        hash = (hash ~ 0xff) * 1099511628211
    }
    return hash
}

renderKey :: proc(slot: ^Slot) -> RenderKey {
    return {selected, slot.values, slot.choices, textsHash(slot), animate, clip_time, {limit ? 1 : 0, region_from, region_to}, cancel_renders, cpus, curve_version, depth_choice, components_choice, field_choice}
}

render :: proc(slot: ^Slot) {
    if sequence_requested { clip_time = slot.time_end }          // the sequence ends at the last frame: the slider says so
    effect: ofx.OfxImageEffectHandle = ofx.OfxMockEffectHandle(&slot.mock)
    slot.mock.time = f64(clip_time)
    if recreate_requested {
        // The host destroys the instance: a render now has nothing to work with. A new one reads the parameters from the host again.
        recreate_requested = false
        recreations += 1
        ofx.OfxPluginAction(slot.plugin, ofx.OFX_ACTION_DESTROY_INSTANCE, rawptr(effect))
        probe: ofx.OfxMockSet
        ofx.OfxMockSetDouble(&probe, ofx.OFX_PROP_TIME, f64(clip_time))
        for v, i in ([4]i32{0, 0, COLUMNS, ROWS}) { ofx.OfxMockSetInt(&probe, ofx.OFX_IMAGE_EFFECT_PROP_RENDER_WINDOW, v, i) }
        recreate_probe = ofx.OfxPluginAction(slot.plugin, ofx.OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), ofx.OfxMockSetHandle(&probe))
        ofx.OfxPluginAction(slot.plugin, ofx.OFX_ACTION_CREATE_INSTANCE, rawptr(effect))
    }
    for i in 0 ..< slot.mock.params_used {
        name: cstring = slot.mock.params[i].name
        v: [4]f32 = slot.values[i]
        switch slot.mock.params[i].type {
        case ofx.OFX_PARAM_TYPE_DOUBLE:
            ofx.OfxMockParamSetDoubles(&slot.mock, name, f64(v[0]))
            ofx.OfxMockParamClearKeys(&slot.mock, name)
            // "smooth" stays a plain value: it is the window the plug-in averages the other animations over, and the kink at 5 is what it softens.
            if animate && name != "smooth" {
                _, minimum, maximum, _ := ofx.OfxMockParamDouble(&slot.mock, name)
                ofx.OfxMockParamKey(&slot.mock, name, 0, minimum)
                ofx.OfxMockParamKey(&slot.mock, name, f64(slot.time_end) * 0.5, maximum)
                ofx.OfxMockParamKey(&slot.mock, name, f64(slot.time_end), minimum)
            }
        case ofx.OFX_PARAM_TYPE_RGB:    ofx.OfxMockParamSetDoubles(&slot.mock, name, f64(v[0]), f64(v[1]), f64(v[2]))
        case ofx.OFX_PARAM_TYPE_CHOICE, ofx.OFX_PARAM_TYPE_INTEGER, ofx.OFX_PARAM_TYPE_BOOLEAN: ofx.OfxMockParamSetInts(&slot.mock, name, slot.choices[i])
        case ofx.OFX_PARAM_TYPE_STRING:
            // "echo" is what the plug-in writes: the host only sets what the user types
            if name != "echo" { ofx.OfxMockParamSetText(&slot.mock, name, cstring(raw_data(slot.texts[i][:]))) }
        }
    }
    ofx.OfxPluginAction(slot.plugin, ofx.OFX_ACTION_INSTANCE_CHANGED, rawptr(effect))
    // A plug-in that wants a dialog asks the host, which answers with the dialog action and the user data of the request (the plug-in shows its help as a message)
    for {
        user_data, requested := ofx.OfxMockDialogTake()
        if !requested { break }
        ofx.OfxPluginAction(slot.plugin, ofx.OFX_ACTION_DIALOG, user_data)
        dialogs_answered += 1
    }
    slot.mock.cancel = cancel_renders
    ofx.OfxMockThreadsStats().cpus = u32(cpus + 0.5)
    ofx.OfxMockCurveSet(&slot.mock, "curve", 0, slot.curve_points[:slot.curve_count])      // a slot without the parameter says no, which is fine
    for y in 0 ..< ROWS { for x in 0 ..< COLUMNS { output[y][x] = UNRENDERED } }
    depthImages(slot)
    window: [4]i32 = pipeline(slot, effect)
    args: ofx.OfxMockSet
    ofx.OfxMockSetDouble(&args, ofx.OFX_PROP_TIME, f64(clip_time))
    for v, i in window { ofx.OfxMockSetInt(&args, ofx.OFX_IMAGE_EFFECT_PROP_RENDER_WINDOW, v, i) }
    fields: [3]cstring = {ofx.OFX_IMAGE_FIELD_BOTH, ofx.OFX_IMAGE_FIELD_LOWER, ofx.OFX_IMAGE_FIELD_UPPER}
    ofx.OfxMockSetString(&args, ofx.OFX_IMAGE_EFFECT_PROP_FIELD_TO_RENDER, fields[field_choice])
    if sequence_requested {
        // Every frame of the time domain between a begin and an end action; the picture left is the last frame.
        sequence_requested = false
        reads: int = ofx.OfxMockCurveReads()
        sequence_frames, sequence_status = ofx.OfxRenderSequence(slot.plugin, effect, 0, f64(slot.time_end), 1, &args)
        sequence_reads = ofx.OfxMockCurveReads() - reads
    } else {
        ofx.OfxPluginAction(slot.plugin, ofx.OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), ofx.OfxMockSetHandle(&args))
    }
    depthResult()
    rendered_key = renderKey(slot)
}

color :: proc(pixel: [4]f32) -> kit.Color {
    return {u8(clamp(pixel[0], 0, 1) * 255 + 0.5), u8(clamp(pixel[1], 0, 1) * 255 + 0.5), u8(clamp(pixel[2], 0, 1) * 255 + 0.5), 255}
}

drawImage :: proc(ctx: ^kit.Context, image: ^[ROWS][COLUMNS][4]f32, origin: kit.Vec2) {
    for y in 0 ..< ROWS {
        for x in 0 ..< COLUMNS {
            kit.DrawRect(ctx, {origin.x + f32(x) * CELL, origin.y + f32(y) * CELL, CELL, CELL}, color(image[y][x]))
        }
    }
    kit.DrawRectOutline(ctx, {origin.x, origin.y, COLUMNS * CELL, ROWS * CELL}, 1, kit.DARK_GRAY)
}

// The overlay of the plug-in over the output picture: the mouse becomes the pen (the canvas is the picture, one unit a pixel of the
// image, y up), and what the plug-in draws is shown with the kit. A pen change of a parameter comes back into the sliders.
overlay :: proc(ctx: ^kit.Context, slot: ^Slot, origin: kit.Vec2) {
    mouse: kit.Vec2 = ctx.input.mouse_position
    x: f64 = f64((mouse.x - origin.x) / CELL)
    y: f64 = ROWS - f64((mouse.y - origin.y) / CELL)
    inside: bool = x >= 0 && x <= COLUMNS && y >= 0 && y <= ROWS
    time: f64 = f64(clip_time)
    action: cstring
    if inside && !ctx.ui_hover && .LEFT in ctx.input.mouse_pressed {
        pen_down = true
        action = ofx.OFX_INTERACT_ACTION_PEN_DOWN
    } else if pen_down && .LEFT in ctx.input.mouse_released {
        pen_down = false
        action = ofx.OFX_INTERACT_ACTION_PEN_UP
    } else if pen_down && ctx.input.mouse_delta != {} {
        action = ofx.OFX_INTERACT_ACTION_PEN_MOTION
    }
    if action != nil {
        gotos: int = slot.mock.goto_count
        ofx.OfxMockOverlayPen(&slot.mock, action, x, y, time)
        if slot.mock.goto_count != gotos { clip_time = f32(slot.mock.time) }        // the plug-in moved the timeline of the host: the time slider follows
        for i in 0 ..< slot.mock.params_used {
            if slot.mock.params[i].type != ofx.OFX_PARAM_TYPE_DOUBLE { continue }
            value, _, _, _ := ofx.OfxMockParamDouble(&slot.mock, slot.mock.params[i].name)
            slot.values[i][0] = f32(value)
        }
    }
    ofx.OfxMockOverlayDraw(&slot.mock, time)
    at :: proc(origin: kit.Vec2, point: ofx.OfxPointD) -> kit.Vec2 {
        return {origin.x + f32(point.x) * CELL, origin.y + (ROWS - f32(point.y)) * CELL}
    }
    for i in 0 ..< slot.mock.draw_count {
        draw: ^ofx.OfxMockDraw = &slot.mock.draws[i]
        colour: kit.Color = {u8(draw.colour.r * 255), u8(draw.colour.g * 255), u8(draw.colour.b * 255), u8(draw.colour.a * 255)}
        #partial switch draw.primitive {
        case .LineStrip:
            for k in 1 ..< draw.count { kit.DrawLine(ctx, at(origin, draw.points[k - 1]), at(origin, draw.points[k]), draw.width, colour) }
        case .Rectangle:
            a, b: kit.Vec2 = at(origin, draw.points[0]), at(origin, draw.points[1])
            kit.DrawRect(ctx, {min(a.x, b.x), min(a.y, b.y), abs(b.x - a.x), abs(b.y - a.y)}, colour)
        }
    }
}

// The host curve editor for a parametric parameter: a press on a point holds it, a press elsewhere adds a point, the end points only
// move up and down, the others stay between their neighbours. The curve shown is what the plug-in gets back from the host.
curveEditor :: proc(ctx: ^kit.Context, slot: ^Slot) {
    rect: kit.Rect = CURVE_RECT
    kit.DrawRect(ctx, rect, {250, 250, 250, 255})
    kit.DrawRectOutline(ctx, rect, 1, kit.DARK_GRAY)
    at :: proc(rect: kit.Rect, key, value: f64) -> kit.Vec2 { return {rect.x + f32(key) * rect.z, rect.y + (1 - f32(value)) * rect.w} }
    kit.DrawLine(ctx, at(rect, 0, 0), at(rect, 1, 1), 1, {200, 200, 200, 255})
    mouse: kit.Vec2 = ctx.input.mouse_position
    key: f64 = f64((mouse.x - rect.x) / rect.z)
    value: f64 = 1 - f64((mouse.y - rect.y) / rect.w)
    changed: bool
    if .LEFT in ctx.input.mouse_pressed && key >= 0 && key <= 1 && value >= 0 && value <= 1 {
        curve_drag = -1
        for i in 0 ..< slot.curve_count {
            if abs(slot.curve_points[i][0] - key) < 0.08 && abs(slot.curve_points[i][1] - value) < 0.08 { curve_drag = i }
        }
        if curve_drag < 0 && slot.curve_count < ofx.OFX_MOCK_POINTS {
            at_index: int = slot.curve_count
            for i in 0 ..< slot.curve_count { if slot.curve_points[i][0] > key { at_index = i; break } }
            for i := slot.curve_count; i > at_index; i -= 1 { slot.curve_points[i] = slot.curve_points[i - 1] }
            slot.curve_points[at_index] = {key, value}
            slot.curve_count += 1
            curve_drag = at_index
            changed = true
        }
    }
    if curve_drag >= 0 && .LEFT in ctx.input.mouse_down {
        old: [2]f64 = slot.curve_points[curve_drag]
        moved: [2]f64 = {clamp(key, 0, 1), clamp(value, 0, 1)}
        if curve_drag == 0 || curve_drag == slot.curve_count - 1 { moved[0] = old[0] } else {
            moved[0] = clamp(moved[0], slot.curve_points[curve_drag - 1][0] + 0.01, slot.curve_points[curve_drag + 1][0] - 0.01)
        }
        if moved != old { slot.curve_points[curve_drag] = moved; changed = true }
    } else if .LEFT not_in ctx.input.mouse_down { curve_drag = -1 }
    if changed { curve_version += 1 }
    previous: kit.Vec2 = at(rect, 0, 0)
    for i in 0 ..< 33 {
        sample: f64 = f64(i) / 32
        v, _ := ofx.OfxMockCurveValue(&slot.mock, "curve", 0, sample)
        point: kit.Vec2 = at(rect, sample, v)
        if i > 0 { kit.DrawLine(ctx, previous, point, 2, kit.DARK_BLUE) }
        previous = point
    }
    for i in 0 ..< slot.curve_count { kit.DrawCircle(ctx, at(rect, slot.curve_points[i][0], slot.curve_points[i][1]), 4, kit.DARK_BLUE) }
    kit.DrawText(ctx, "tone curve (a parametric parameter): click adds a point, drag moves it", {rect.x + rect.z + 12, rect.y + 4}, 16, kit.DARK_GRAY)
}

draw :: proc(ctx: ^kit.Context) {
    kit.DrawText(ctx, "OpenFX: a host and plug-ins in Odin", {40, 20}, 28, kit.BLACK)
    if slot_count == 0 {
        kit.DrawText(ctx, status, {40, 58}, 20, kit.DARK_GRAY)
        return
    }
    ui_kit.Begin(&ui_context, &ui_painter, &ui_style, ctx)
    for i in 0 ..< slot_count {
        rect: kit.Rect = buttonRect(i)
        if kit.Button(ctx, rect, slots[i].label) { selected = i }
        if i == selected { kit.DrawRectOutline(ctx, rect, 3, kit.DARK_BLUE) }
    }
    slot: ^Slot = &slots[selected]
    channels: [3]string = {"r", "g", "b"}
    shown: int
    grouped: bool = slotGrouped(slot)
    if grouped {
        controlsPanel(slot)
        shown = PANEL_SHOWN
    }
    for i in 0 ..< (0 if grouped else slot.mock.params_used) {
        param: ^ofx.OfxMockParam = &slot.mock.params[i]
        switch param.type {
        case ofx.OFX_PARAM_TYPE_DOUBLE:
            _, minimum, maximum, _ := ofx.OfxMockParamDouble(&slot.mock, param.name)
            kit.Slider(ctx, sliderRect(shown), string(param.name), &slot.values[i][0], f32(minimum), f32(maximum))
            shown += 1
        case ofx.OFX_PARAM_TYPE_INTEGER:
            // a whole number on a slider of floats: the value is held to the grid again every frame
            minimum, _ := ofx.OfxMockGetInt(param.set, ofx.OFX_PARAM_PROP_MIN)
            maximum, _ := ofx.OfxMockGetInt(param.set, ofx.OFX_PARAM_PROP_MAX)
            value: f32 = f32(slot.choices[i])
            kit.Slider(ctx, sliderRect(shown), string(param.name), &value, f32(minimum), f32(maximum))
            slot.choices[i] = i32(clamp(value + 0.5, f32(minimum), f32(maximum)))
            shown += 1
        case ofx.OFX_PARAM_TYPE_RGB:
            for k in 0 ..< 3 {
                kit.Slider(ctx, sliderRect(shown), fmt.tprintf("%s %s", param.name, channels[k]), &slot.values[i][k], 0, 1)
                shown += 1
            }
        case ofx.OFX_PARAM_TYPE_CHOICE:
            kit.DrawText(ctx, string(param.name), {40, sliderRect(shown).y + 6}, 16, kit.BLACK)
            options: ^ofx.OfxMockProp = ofx.OfxMockFind(param.set, ofx.OFX_PARAM_PROP_CHOICE_OPTION)
            for k in 0 ..< (options.count if options != nil else 0) {
                rect: kit.Rect = choiceRect(shown, k)
                if kit.Button(ctx, rect, string(options.strings[k])) { slot.choices[i] = i32(k) }
                if slot.choices[i] == i32(k) { kit.DrawRectOutline(ctx, rect, 3, kit.DARK_BLUE) }
            }
            shown += 1
        case ofx.OFX_PARAM_TYPE_STRING:
            if param.name == "echo" {
                text, _ := ofx.OfxMockParamText(&slot.mock, param.name)
                kit.DrawText(ctx, fmt.tprintf("echo: %s", text), {TEXT_RECT.x + TEXT_RECT.z + 10, TEXT_RECT.y + 8}, 16, kit.DARK_GRAY)
            } else {
                kit.DrawText(ctx, string(param.name), {TEXT_RECT.x - 80, TEXT_RECT.y + 6}, 16, kit.BLACK)
                // a window round the field (its padding is TEXT_PAD), so that the field itself is TEXT_RECT; one id a slot: each instance has its own cursor
                if ui.UiWindow(&ui_context, fmt.tprintf("##label_window%d", selected), {TEXT_RECT.x - TEXT_PAD, TEXT_RECT.y - TEXT_PAD}, {ui.Fixed(TEXT_RECT.z + 2 * TEXT_PAD), {}}, {padding = ui.PaddingAll(TEXT_PAD)}) {
                    ui.UiTextField(&ui_context, fmt.tprintf("##label_field%d", selected), slot.texts[i][:TEXT_CAPACITY - 1], &slot.text_lengths[i], {ui.Grow(), {}})
                }
                slot.texts[i][slot.text_lengths[i]] = 0
            }
        }
    }
    kit.Toggle(ctx, ANIMATE_RECT, "animate the doubles", &animate)
    kit.Slider(ctx, TIME_RECT, "time", &clip_time, 0, slot.time_end)
    if kit.Button(ctx, DEPTH_RECT, DEPTH_NAMES[depth_choice]) { depth_choice = (depth_choice + 1) % 3 }
    if kit.Button(ctx, RECREATE_RECT, "recreate the instance") { recreate_requested = true; rendered_key.slot = -1 }
    if recreations > 0 {
        kit.DrawText(ctx, fmt.tprintf("recreated %d times", recreations), {RECREATE_RECT.x, RECREATE_RECT.y + 40}, 16, kit.DARK_GRAY)
        kit.DrawText(ctx, fmt.tprintf("render in between: %s", "refused" if ofx.OfxFailed(recreate_probe) else "ran"), {RECREATE_RECT.x, RECREATE_RECT.y + 60}, 16, kit.DARK_GRAY)
    }
    if kit.Button(ctx, SEQUENCE_RECT, "render the whole sequence") { sequence_requested = true; rendered_key.slot = -1 }
    if sequence_frames > 0 || ofx.OfxFailed(sequence_status) {
        kit.DrawText(ctx, fmt.tprintf("%d frames, %s", sequence_frames, "ended ok" if !ofx.OfxFailed(sequence_status) else "failed"), {SEQUENCE_RECT.x, SEQUENCE_RECT.y + 40}, 16, kit.DARK_GRAY)
        kit.DrawText(ctx, fmt.tprintf("curve read %d times", sequence_reads), {SEQUENCE_RECT.x, SEQUENCE_RECT.y + 60}, 16, kit.DARK_GRAY)
    }
    if kit.Button(ctx, FIELD_RECT, FIELD_NAMES[field_choice]) { field_choice = (field_choice + 1) % 3 }
    if kit.Button(ctx, COMPONENTS_RECT, COMPONENT_NAMES[components_choice]) { components_choice = (components_choice + 1) % 3 }
    if first, _, second := strings.partition(string(slot.pipeline_text[:slot.pipeline_len]), "|"); second != "" {
        kit.DrawText(ctx, first, {40, 656}, 16, kit.DARK_GRAY)
        kit.DrawText(ctx, second, {40, 680}, 16, kit.DARK_GRAY)
    }
    if animate { kit.DrawText(ctx, "keys: min, max in the middle, min", {ANIMATE_RECT.x + ANIMATE_RECT.z + 12, ANIMATE_RECT.y + 8}, 16, kit.DARK_GRAY) }
    kit.Toggle(ctx, LIMIT_RECT, "limit the region", &limit)
    if limit {
        kit.Slider(ctx, FROM_RECT, "from", &region_from, 0, COLUMNS)
        kit.Slider(ctx, TO_RECT, "to", &region_to, 0, COLUMNS)
    }
    kit.Toggle(ctx, CANCEL_RECT, "cancel (progress says no)", &cancel_renders)
    if slot.mock.messages > 0 {
        // with a curve editor the message goes right of it (it would be hidden behind it) and is wrapped to the width that is left
        _, has_curve := ofx.OfxMockCurveValue(&slot.mock, "curve", 0, 0)
        left: f32 = 740 if has_curve else 600
        kit.DrawText(ctx, fmt.tprintf("last message (%s):", string(slot.mock.message_type)[len("OfxMessage"):]), {left, 530}, 16, kit.DARK_GRAY)
        message: string = ofx.OfxMockMessage(&slot.mock)
        if !has_curve {
            kit.DrawText(ctx, message, {600, 552}, 16, kit.BLACK)
        } else {
            WRAP :: 58
            for line in 0 ..< 2 {
                cut: int = len(message)
                if cut > WRAP {
                    cut = strings.last_index_byte(message[:WRAP], ' ')
                    if cut <= 0 { cut = WRAP }
                }
                kit.DrawText(ctx, message[:cut], {left, 552 + f32(line) * 18}, 16, kit.BLACK)
                message = strings.trim_left_space(message[cut:])
            }
        }
    }
    if slot.mock.progress_ends > 0 || slot.mock.progress_active {
        kit.DrawText(ctx, fmt.tprintf("progress \"%s\": %d%% (%d updates)", slot.mock.progress_label, int(slot.mock.progress * 100), slot.mock.progress_updates), {600, 574}, 16, kit.DARK_GRAY)
    }
    kit.Slider(ctx, CPUS_RECT, "cpus", &cpus, 1, 8)
    stats: ^ofx.OfxMockThreadStats = ofx.OfxMockThreadsStats()
    kit.DrawText(ctx, fmt.tprintf("threads: %d offered, %d used, %d locks; memory: %d allocs, peak %d B, %d alive", stats.cpus, stats.last_threads, stats.mutex_locks, stats.allocations, stats.peak, stats.live), {600, 636}, 16, kit.DARK_GRAY)
    if _, has_curve := ofx.OfxMockCurveValue(&slot.mock, "curve", 0, 0); has_curve { curveEditor(ctx, slot) }
    if renderKey(slot) != rendered_key { render(slot) }

    top: f32 = 112 + f32(max(shown, 3)) * 38 + 10       // never above the buttons of the right column
    kit.DrawText(ctx, "source", {40, top}, 20, kit.DARK_GRAY)
    drawImage(ctx, &source, {40, top + 30})
    kit.DrawText(ctx, fmt.tprintf("output of %s", slot.label), {40 + COLUMNS * CELL + 60, top}, 20, kit.DARK_GRAY)
    output_origin: kit.Vec2 = {40 + COLUMNS * CELL + 60, top + 30}
    drawImage(ctx, &output, output_origin)
    if slot.overlay { overlay(ctx, slot, output_origin) }
    if !grouped { kit.DrawText(ctx, fmt.tprintf("%s, parameters:", ofx.OfxMockGetString(&slot.mock.sets[1], ofx.OFX_IMAGE_EFFECT_PLUGIN_PROP_GROUPING)), {40, top + 30 + ROWS * CELL + 20}, 20, kit.DARK_GRAY) }
    for i in 0 ..< (0 if grouped else slot.mock.params_used) {
        param: ^ofx.OfxMockParam = &slot.mock.params[i]
        kit.DrawText(ctx, fmt.tprintf("%s  (%s)", param.name, param.type), {60, top + 30 + ROWS * CELL + 48 + f32(i) * 26}, 20, kit.BLACK)
    }
    ui.UiEnd(&ui_context)
    ui.UiRender(&ui_context)
}

// The index of the "period" parameter of the Scanlines slot
periodIndex :: proc() -> int {
    for i in 0 ..< slots[4].mock.params_used { if slots[4].mock.params[i].name == "period" { return i } }
    return 0
}

// Where the end of the period slider is, in fold_target (the click target of the script)
periodSlider :: proc() -> bool {
    shown: int
    for i in 0 ..< periodIndex() { if slots[4].mock.params[i].type == ofx.OFX_PARAM_TYPE_DOUBLE { shown += 1 } }
    rect: kit.Rect = sliderRect(shown)
    fold_target = {rect.x + rect.z - 3, rect.y + rect.w * 0.5}
    return selected == 4
}

// Which slot is which comes from the order the scan lists them (alphabetical): Brightness first, Invert second.
script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        found: bool = slot_count == 5 && slots[0].label == "Brightness" && slots[1].label == "Invert" && slots[2].shared && slots[3].label == "NTSC" && slots[4].label == "Scanlines"
        if !found { fmt.eprintfln("effects demo setup failed: %d slots, status: %s", slot_count, status) }     // the reason is in the status, a check message cannot carry it
        return found
    }, "the four plug-ins were built, found, loaded and described, and Brightness has a second instance"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return output[3][7] == source[3][7] }, "brightness at gain 1 and lift 0 leaves the picture as it is"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // Brightness answers none of the pipeline actions: the host falls back to the defaults, the whole image and the same time
        text: string = string(slots[0].pipeline_text[:slots[0].pipeline_len])
        return len(text) > 0
    }, "brightness has text"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        text: string = string(slots[0].pipeline_text[:slots[0].pipeline_len])
        return strings.count(text, "by default") == 3 && strings.count(text, "from the plug-in") == 0
    }, "brightness does not answer the pipeline actions: the host uses its defaults"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // Brightness splits its render over the threads of the host: 4 offered, a job of the host memory, a mutex lock per thread
        stats: ^ofx.OfxMockThreadStats = ofx.OfxMockThreadsStats()
        return stats.last_threads == 4 && stats.live == 0 && stats.allocations > 0 && stats.mutex_locks >= 4
    }, "brightness rendered on the four threads the host offers, with host memory, and gave everything back"),
    kit.Click({CPUS_RECT.x + 40 + (CPUS_RECT.z - 40) * 0.2, CPUS_RECT.y + CPUS_RECT.w * 0.5}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        stats: ^ofx.OfxMockThreadStats = ofx.OfxMockThreadsStats()
        return stats.cpus != 4 && stats.last_threads == stats.cpus && output[3][7] == source[3][7] && stats.live == 0
    }, "with another number of cpus the render uses that many threads and the picture is the same"),
    kit.Capture("effects_brightness"),
    kit.Wait(1),
    // A string parameter typed by the user: the plug-in reads "label" and writes it to "echo" (the mock host keeps the text, the plug-in copies it)
    kit.Click({TEXT_RECT.x + 20, TEXT_RECT.y + TEXT_RECT.w * 0.5}),
    kit.Type("Hello"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        echo, found := ofx.OfxMockParamText(&slots[0].mock, "echo")
        return found && string(echo) == "Hello" && output[3][7] == source[3][7]
    }, "text typed into the string parameter reaches the plug-in, which writes it to its echo parameter"),
    // The label "help" is a command: the plug-in asks the host for a dialog and the host answers it; other labels ask for nothing
    kit.Check(proc(ctx: ^kit.Context) -> bool { return dialogs_answered == 0 && slots[0].mock.messages == 0 }, "no dialog was asked for by a label that is no command"),
    kit.KeyDownStep(.LEFT_CTRL), kit.Tap(.A), kit.KeyUpStep(.LEFT_CTRL),          // selects the whole line: what is typed next replaces it
    kit.Wait(2),
    kit.Capture("effects_selected"),
    kit.Wait(1),
    kit.Type("help"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return dialogs_answered == 1 && string(slots[0].mock.message_type) == ofx.OFX_MESSAGE_MESSAGE && strings.has_prefix(ofx.OfxMockMessage(&slots[0].mock), "Brightness: gain multiplies")
    }, "the label help makes the plug-in ask for a dialog, the host answers it and the plug-in shows its help as a message"),
    kit.Capture("effects_help"),
    kit.Wait(1),
    kit.KeyDownStep(.LEFT_CTRL), kit.Tap(.A), kit.KeyUpStep(.LEFT_CTRL),
    kit.Type("Hello"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        echo, _ := ofx.OfxMockParamText(&slots[0].mock, "echo")
        return dialogs_answered == 1 && string(echo) == "Hello"
    }, "a label that is no command asks for no further dialog"),
    // The host curve editor: a point added in the middle and pulled down darkens the middle of the ramp through the parametric suite.
    kit.Drag({CURVE_RECT.x + CURVE_RECT.z * 0.5, CURVE_RECT.y + CURVE_RECT.w * 0.5}, {CURVE_RECT.x + CURVE_RECT.z * 0.5, CURVE_RECT.y + CURVE_RECT.w * 0.9}, 8),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        sum_source, sum_output: f32
        for x in 0 ..< COLUMNS { for k in 0 ..< 3 { sum_source += source[6][x][k]; sum_output += output[6][x][k] } }
        return slots[0].curve_count == 3 && slots[0].curve_points[1][1] < 0.2 && sum_output < sum_source - 5 && output[6][0][2] == source[6][0][2]
    }, "a point added and pulled down in the curve editor darkens the picture but the end of the curve keeps the ends of the ramp"),
    kit.Capture("effects_curve"),
    kit.Wait(1),
    // The depth of the clips: the plug-in reads and writes 16 and 8 bit pictures through the same helpers and gets the same picture, rounded.
    kit.Check(proc(ctx: ^kit.Context) -> bool { depth_reference = output; return depth_choice == 0 }, "the float render is the reference for the other depths"),
    kit.Click({DEPTH_RECT.x + 10, DEPTH_RECT.y + 10}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        worst: f32
        for y in 0 ..< ROWS { for x in 0 ..< COLUMNS { for k in 0 ..< 4 { worst = max(worst, abs(output[y][x][k] - depth_reference[y][x][k])) } } }
        return depth_choice == 1 && worst < 0.001 && output != depth_reference
    }, "16 bit clips give the float picture within a thousandth, but not the same bits"),
    kit.Click({DEPTH_RECT.x + 10, DEPTH_RECT.y + 10}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        worst: f32
        for y in 0 ..< ROWS { for x in 0 ..< COLUMNS { for k in 0 ..< 4 { worst = max(worst, abs(output[y][x][k] - depth_reference[y][x][k])) } } }
        return depth_choice == 2 && worst < 0.01 && worst > 0.0005
    }, "8 bit clips give it within a hundredth and visibly coarser than 16 bit"),
    kit.Capture("effects_bytes"),
    kit.Wait(1),
    kit.Click({DEPTH_RECT.x + 10, DEPTH_RECT.y + 10}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return depth_choice == 0 && output == depth_reference }, "back at float the picture is the reference again"),
    // The components: RGB clips have no alpha to read or write (the plug-in gets an opaque one), alpha only clips have no colours.
    kit.Click({COMPONENTS_RECT.x + 10, COMPONENTS_RECT.y + 10}),
    kit.Click({DEPTH_RECT.x + 10, DEPTH_RECT.y + 10}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        worst: f32
        for y in 0 ..< ROWS { for x in 0 ..< COLUMNS { for k in 0 ..< 4 { worst = max(worst, abs(output[y][x][k] - depth_reference[y][x][k])) } } }
        return components_choice == 1 && depth_choice == 1 && worst < 0.001
    }, "16 bit RGB clips (six bytes a pixel) give the same picture"),
    kit.Click({DEPTH_RECT.x + 10, DEPTH_RECT.y + 10}),
    kit.Click({DEPTH_RECT.x + 10, DEPTH_RECT.y + 10}),
    kit.Click({COMPONENTS_RECT.x + 10, COMPONENTS_RECT.y + 10}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // Alpha only: the colour channels do not exist, the plug-in keeps the alpha, which is all that is left to show (a grey picture made of the red ramp)
        return components_choice == 2 && depth_choice == 0 && output[3][7][0] == source[3][7][0] && output[0][0][0] == output[0][0][3] && output[3][7] != UNRENDERED
    }, "alpha only clips: the plug-in copies the one channel it has"),
    kit.Capture("effects_alpha"),
    kit.Wait(1),
    kit.Click({COMPONENTS_RECT.x + 10, COMPONENTS_RECT.y + 10}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return components_choice == 0 && depth_choice == 0 && output == depth_reference }, "back at RGBA float the picture is the reference again"),
    // Fields: the lower field is the rows 0, 2, 4 ... of the buffer, the plug-in leaves the other rows alone.
    kit.Click({FIELD_RECT.x + 10, FIELD_RECT.y + 10}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        for y in 0 ..< ROWS {
            wanted: bool = y & 1 == 0                                   // row 0 is the first row of the buffer, the demo draws it at the top
            if (output[y][5] != UNRENDERED) != wanted { return false }
            if wanted && output[y][5] != depth_reference[y][5] { return false }
        }
        return field_choice == 1
    }, "the lower field: the plug-in rendered the rows 0, 2, 4 ... of the image and left the others"),
    kit.Capture("effects_fields"),
    kit.Wait(1),
    kit.Click({FIELD_RECT.x + 10, FIELD_RECT.y + 10}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        for y in 0 ..< ROWS { if (output[y][5] != UNRENDERED) != (y & 1 == 1) { return false } }
        return field_choice == 2
    }, "the upper field is the other rows"),
    kit.Click({FIELD_RECT.x + 10, FIELD_RECT.y + 10}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return field_choice == 0 && output == depth_reference }, "both fields is the whole picture again"),
    // A sequence render: the plug-in gets begin, a render for each of the 11 frames and end, and reads the host curve once instead of 11 times.
    kit.Click({SEQUENCE_RECT.x + 10, SEQUENCE_RECT.y + 10}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return sequence_frames == 11 && !ofx.OfxFailed(sequence_status) && sequence_reads == 257 && clip_time == 10
    }, "the sequence rendered 11 frames, the plug-in asked for its curve once (257 values, not 11 times) and the time slider is at the last frame"),
    kit.Capture("effects_sequence"),
    kit.Wait(1),
    kit.Click({sliderRect(0).x + sliderRect(0).z - 1, sliderRect(0).y + sliderRect(0).w * 0.5}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return slots[0].values[0][0] > 3.9 && abs(output[0][COLUMNS - 1][0] - 4 * source[0][COLUMNS - 1][0]) < 0.1 }, "the gain slider at its right end multiplies by 4"),
    kit.Capture("effects_gain"),
    kit.Wait(1),
    kit.Click({buttonRect(1).x + 10, buttonRect(1).y + 10}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected == 1 && abs(output[0][0][0] - 0.5) < 0.01 && abs(output[0][COLUMNS - 1][0] - 0.5) < 0.01 }, "invert at its default amount 0.5 makes the red values grey"),
    kit.Click({sliderRect(0).x + sliderRect(0).z - 1, sliderRect(0).y + sliderRect(0).w * 0.5}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return output[0][0][0] > 0.95 && output[0][COLUMNS - 1][0] < 0.05 && output[ROWS - 1][0][3] == 1 }, "invert at amount 1 reverses the gradient and keeps alpha"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        text: string = string(slots[1].pipeline_text[:slots[1].pipeline_len])
        return strings.count(text, "from the plug-in") == 3 && strings.contains(text, "region of definition [0, 0] [32, 12]") && strings.contains(text, "time domain 0 20")
    }, "invert answers region of definition, regions of interest and frames needed, and the render window follows"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return slots[0].time_end == TIME_END && slots[1].time_end == 20 }, "the time domain is the answer of the plug-in, or the default of the host"),
    kit.Capture("effects_invert"),
    kit.Wait(1),
    kit.Click({sliderRect(2).x + 75, sliderRect(2).y + sliderRect(2).w * 0.5}),
    kit.Click({choiceRect(4, 2).x + 10, choiceRect(4, 2).y + 10}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return slots[1].values[1][1] < 0.1 && slots[1].choices[2] == 2 }, "the tint green slider is nearly at its left end and the mode is Red only"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        x: int = 8
        return abs(output[0][x][0] - (1 - source[0][x][0])) < 0.01 && abs(output[0][x][2] - source[0][x][2]) < 0.001 && output[0][x][1] < 0.1
    }, "red only: red is inverted, blue is as it was, green is multiplied away by the tint"),
    kit.Capture("effects_invert_tint"),
    // The overlay: dragging the pen over the picture scrubs amount through the plug-in (x of the picture / its width).
    kit.Drag({548 + 14 * 8, 342 + 84}, {548 + 14 * 24, 342 + 84}, 10),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return slots[1].values[0][0] > 0.55 && slots[1].values[0][0] < 0.8 && slots[1].mock.redraws > 0 }, "the pen of the overlay scrubbed amount from the left quarter to about three quarters (it was 1 before)"),
    kit.Capture("effects_overlay"),
    kit.Wait(1),
    // The strip at the top of the overlay is the timeline of the host: the pen there moves the time (and amount stays where it was).
    kit.Drag({548 + 14 * 3, 342 + 14}, {548 + 14 * 16, 342 + 14}, 10),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return clip_time > 6 && clip_time <= 10 && slots[1].mock.goto_count > 0 && slots[1].values[0][0] > 0.55 && slots[1].values[0][0] < 0.8
    }, "the pen in the timeline strip moved the time of the host (over the 20 frames of Invert) and left amount alone"),
    kit.Capture("effects_timeline"),
    kit.Wait(1),
    // Messages and progress: mode Off makes the plug-in warn, cancelling makes it stop at the first row.
    kit.Click({choiceRect(4, 0).x + 10, choiceRect(4, 0).y + 10}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return strings.contains(ofx.OfxMockMessage(&slots[1].mock), "the picture is only copied (12 rows)") && string(slots[1].mock.message_type) == ofx.OFX_MESSAGE_WARNING
    }, "mode Off made the plug-in send a warning through the message suite, formatted by the host"),
    kit.Click({CANCEL_RECT.x + 10, CANCEL_RECT.y + 10}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return cancel_renders && output[0][0] == UNRENDERED && output[ROWS - 1][COLUMNS - 1] == UNRENDERED && !slots[1].mock.progress_active
    }, "with the user cancelling the plug-in stopped at the first row and still ended its progress"),
    kit.Wait(2),
    kit.Capture("effects_cancelled"),
    kit.Wait(1),
    kit.Click({CANCEL_RECT.x + 10, CANCEL_RECT.y + 10}),
    kit.Click({choiceRect(4, 2).x + 10, choiceRect(4, 2).y + 10}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !cancel_renders && output[0][0] != UNRENDERED && slots[1].mock.progress >= 0.9 }, "without cancelling the render finished and the progress reached the last row"),
    kit.Wait(1),
    kit.Click({buttonRect(0).x + 10, buttonRect(0).y + 10}),
    kit.Click({ANIMATE_RECT.x + 10, ANIMATE_RECT.y + 10}),
    kit.Click({TIME_RECT.x + 37 + (TIME_RECT.z - 37) * 0.5, TIME_RECT.y + TIME_RECT.w * 0.5}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return animate && abs(clip_time - 5) < 0.6 }, "animate is on and the time slider is at the peak"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        gain, lift := keyedValues(clip_time, 0)
        return pixelIs(gain, lift)
    }, "an animated gain and lift: the pixel is source * gain + lift at the time of the slider"),
    kit.Capture("effects_animated"),
    kit.Click({sliderRect(2).x + sliderRect(2).z - 1, sliderRect(2).y + sliderRect(2).w * 0.5}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // the window averages the peak with its lower sides: clearly less than the value at the time
        smooth: f32 = slots[0].values[2][0]
        gain, lift := keyedValues(clip_time, smooth)
        plain_gain, _ := keyedValues(clip_time, 0)
        return smooth > 3.5 && gain < plain_gain - 0.5 && pixelIs(gain, lift)
    }, "smooth: gain and lift are the average over the window around the time, not the value at the time"),
    kit.Capture("effects_smoothed"),
    kit.Wait(1),
    kit.Click({buttonRect(1).x + 10, buttonRect(1).y + 10}),
    kit.Click({LIMIT_RECT.x + 10, LIMIT_RECT.y + 10}),
    kit.Click({FROM_RECT.x + 40 + (FROM_RECT.z - 40) * 0.25, FROM_RECT.y + FROM_RECT.w * 0.5}),
    kit.Click({TO_RECT.x + 40 + (TO_RECT.z - 40) * 0.75, TO_RECT.y + TO_RECT.w * 0.5}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return limit && region_from > 4 && region_from < 12 && region_to > 20 && region_to < 28 }, "the region is limited to the middle columns"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // only the limited columns were rendered, the plug-in was asked for the same region of the source
        inside: int = int(region_from) + 1
        text: string = string(slots[1].pipeline_text[:slots[1].pipeline_len])
        return output[0][0] == UNRENDERED && output[0][COLUMNS - 1] == UNRENDERED && output[0][inside] != UNRENDERED &&
            strings.contains(text, fmt.tprintf("render window [%d, 0] [%d, 12]", int(region_from), int(region_to))) &&
            strings.contains(text, fmt.tprintf("source region [%d, 0] [%d, 12]", int(region_from), int(region_to)))
    }, "invert rendered only the window and answered the same source region"),
    kit.Capture("effects_region"),
    kit.Wait(1),
    // A cancelled sequence: Invert stops at the first row of the first frame, the host still sends the end action and Invert says how far it got.
    kit.Click({CANCEL_RECT.x + 10, CANCEL_RECT.y + 10}),
    kit.Wait(3),
    kit.Click({SEQUENCE_RECT.x + 10, SEQUENCE_RECT.y + 10}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return cancel_renders && sequence_frames == 0 && ofx.OfxFailed(sequence_status) && strings.contains(ofx.OfxMockMessage(&slots[1].mock), "sequence ended after 0 renders")
    }, "the cancelled sequence rendered no frame, failed, and the plug-in still got the end action (its message says so)"),
    kit.Capture("effects_sequence_failed"),
    kit.Wait(1),
    kit.Click({CANCEL_RECT.x + 10, CANCEL_RECT.y + 10}),
    kit.Wait(3),
    // The life of an instance: destroyed, it refuses to render; the new one reads mode Off from the host again and warns on its first render.
    kit.Click({choiceRect(4, 0).x + 10, choiceRect(4, 0).y + 10}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { messages_mark = slots[1].mock.messages; return slots[1].choices[2] == 0 }, "mode Off is set"),
    kit.Click({RECREATE_RECT.x + 10, RECREATE_RECT.y + 10}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return recreations == 1 && recreate_probe == ofx.OFX_STAT_ERR_BAD_HANDLE && slots[1].mock.messages == messages_mark + 1 &&
            string(slots[1].mock.message_type) == ofx.OFX_MESSAGE_WARNING && output[0][int(region_from) + 1] != UNRENDERED
    }, "a render between destroy and create is refused, the new instance reads the mode from the host and renders"),
    kit.Capture("effects_recreated"),
    kit.Wait(1),
    // The second instance of Brightness lives in the plug-in loaded once: its gain is its own, the first instance keeps the 4 set long before.
    kit.Click({LIMIT_RECT.x + 10, LIMIT_RECT.y + 10}),
    kit.Click({ANIMATE_RECT.x + 10, ANIMATE_RECT.y + 10}),          // the animated gain would be held at its minimum at time 20
    kit.Click({buttonRect(2).x + 10, buttonRect(2).y + 10}),
    kit.Wait(2),
    kit.Click({sliderRect(0).x + 40 + (sliderRect(0).z - 40) * 0.5, sliderRect(0).y + sliderRect(0).w * 0.5}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        first, _, _, _ := ofx.OfxMockParamDouble(&slots[0].mock, "gain")
        second, _, _, _ := ofx.OfxMockParamDouble(&slots[2].mock, "gain")
        return selected == 2 && first > 3.9 && second > 1.8 && second < 2.2 && abs(output[0][COLUMNS - 1][0] - 2) < 0.1
    }, "the second instance has its own gain (about 2) while the first still has 4, and its render uses its own"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return slots[2].curve_count == 2 && abs(output[3][8][0] - 2 * source[3][8][0]) < 0.02 }, "the second instance still has the straight curve: its picture is gain 2 and nothing else"),
    kit.Capture("effects_second_instance"),
    kit.Wait(1),
    // The curve of each instance is its own: bending the curve of the second one does not touch the picture of the first.
    kit.Click({buttonRect(0).x + 10, buttonRect(0).y + 10}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { other_reference = output; return selected == 0 && slots[0].curve_count == 3 }, "the first instance keeps its bent curve"),
    kit.Click({buttonRect(2).x + 10, buttonRect(2).y + 10}),
    kit.Wait(3),
    kit.Drag({CURVE_RECT.x + CURVE_RECT.z * 0.5, CURVE_RECT.y + CURVE_RECT.w * 0.5}, {CURVE_RECT.x + CURVE_RECT.z * 0.5, CURVE_RECT.y + CURVE_RECT.w * 0.9}, 8),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected == 2 && slots[2].curve_count == 3 && output[3][8][0] < 2 * source[3][8][0] - 0.2 }, "the curve of the second instance was bent and its picture got darker"),
    kit.Capture("effects_second_curve"),
    kit.Wait(1),
    kit.Click({buttonRect(0).x + 10, buttonRect(0).y + 10}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected == 0 && output == other_reference && slots[0].curve_count == 3 && slots[0].curve_points[1][1] < 0.2 }, "the first instance is as it was: the other curve did not reach it"),
    // NTSC: a plug-in with 182 controls in 16 sections. The controls are a scrolling lane with a fold per group; the render goes through the plug-in's own multi thread suite calls.
    kit.Click({buttonRect(3).x + 10, buttonRect(3).y + 10}),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if selected != 3 || !slotGrouped(&slots[3]) { return false }
        moved: bool
        for y in 0 ..< ROWS { for x in 0 ..< COLUMNS { for k in 0 ..< 3 {
            v: f32 = output[y][x][k]
            if v != v || abs(v) > 100 { return false }
            if abs(v - source[y][x][k]) > 0.01 { moved = true }
        } } }
        return moved
    }, "the NTSC plug-in has groups, and its render changed the picture with finite numbers"),
    kit.MoveTo({300, 300}),
    kit.Scroll(-10),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return foldTarget(0) }, "the first fold is in view after scrolling to the end of the lane"),
    kit.ClickAt(&fold_target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ui.UiIsOpen(&ui_context, foldId(0)) }, "a click opens the fold"),
    kit.Capture("effects_ntsc"),
    kit.Wait(1),
    // the name of the slider at the top is too long for it: all of it is shown when the pointer stays there
    kit.MoveTo({60, 148}),
    kit.Wait(40),
    kit.Capture("effects_long_name"),
    kit.Wait(1),
    // A control inside of the open fold: the switch of the composite noise. The effect is noisy, so a changed picture alone would prove little: the same settings are rendered again first and
    // must give the same picture (the noise follows seed and frame, not the render), then the switch must move the picture by more than rounding.
    kit.Check(proc(ctx: ^kit.Context) -> bool { other_reference = output; rendered_key.slot = -1; return true }, "the picture of the NTSC plug-in is kept as the reference and rendered once more"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return output == other_reference }, "the same settings give the same noisy picture again"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return switchTarget("composite_noise") }, "the switch of the composite noise is in the open fold"),
    kit.ClickAt(&fold_target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        value, found := ofx.OfxMockParamInt(&slots[3].mock, "composite_noise")
        difference: f32
        for y in 0 ..< ROWS { for x in 0 ..< COLUMNS { for k in 0 ..< 3 { difference += abs(output[y][x][k] - other_reference[y][x][k]) } } }
        return found && value == 0 && difference > 0.5
    }, "a click on the switch turns the composite noise off in the plug-in and moves the picture by more than the noise of a rerender (none)"),
    // The number of threads the host offers must not change the picture: rendered with one cpu, with eight and with three, always the same.
    kit.Check(proc(ctx: ^kit.Context) -> bool { cpus = 1; return true }, "one cpu is offered"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { other_reference = output; cpus = 8; return true }, "the picture of one cpu is kept (the plug-in does not call the thread suite for one); eight are offered next"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ofx.OfxMockThreadsStats().last_threads == 8 && output == other_reference }, "eight threads give the picture of one thread"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { cpus = 3; return true }, "three cpus are offered"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ofx.OfxMockThreadsStats().last_threads == 3 && output == other_reference }, "three threads give the same picture too"),
    // Scanlines: the smallest threaded plug-in, every second row of the picture half as bright (the default: darkness 0.5, period 2)
    kit.Click({buttonRect(4).x + 10, buttonRect(4).y + 10}),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if selected != 4 { return false }
        dark, same: int
        for y in 0 ..< ROWS {
            // a row of the picture as a whole (the sum of its colours), so a channel that is black at one end does not decide
            total, shown: f32
            for x in 0 ..< COLUMNS { for k in 0 ..< 3 { total += source[y][x][k]; shown += output[y][x][k] } }
            ratio: f32 = shown / max(total, 1e-6)
            if abs(ratio - 0.5) < 0.01 { dark += 1 } else if abs(ratio - 1) < 0.01 { same += 1 }
        }
        return dark == ROWS / 2 && same == ROWS / 2
    }, "the Scanlines plug-in darkens every second row and leaves the others"),
    kit.Capture("effects_scanlines"),
    kit.Wait(1),             // the picture is taken before the click of the next steps moves the slider
    // The integer parameter has a slider now: the far end of it is the largest period (32 rows, more than the picture has: no row is dark), then 4 is set the way a user would
    // type it and every fourth row is dark
    kit.Check(proc(ctx: ^kit.Context) -> bool { return periodSlider() }, "the period of the Scanlines plug-in has a slider"),
    kit.ClickAt(&fold_target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        value, _ := ofx.OfxMockParamInt(&slots[4].mock, "period")
        return value == 32 && output == source
    }, "a click at the end of the slider sets period 32 in the plug-in: no row of the picture is dark"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { slots[4].choices[periodIndex()] = 4; return true }, "period 4 is chosen"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        dark: int
        for y in 0 ..< ROWS {
            total, shown: f32
            for x in 0 ..< COLUMNS { for k in 0 ..< 3 { total += source[y][x][k]; shown += output[y][x][k] } }
            if abs(shown / max(total, 1e-6) - 0.5) < 0.01 { dark += 1 }
        }
        return dark == ROWS / 4
    }, "period 4 darkens every fourth row"),
}

// Where the header of a fold is (for the script) and its id
fold_target: kit.Vec2
foldId :: proc(fold: int) -> ui.Id {
    slot: ^Slot = &slots[selected]
    group: int
    for i in 0 ..< slot.mock.params_used {
        if slot.mock.params[i].type != ofx.OFX_PARAM_TYPE_GROUP { continue }
        if group == fold {
            title: string = ofx.OfxMockGetString(slot.mock.params[i].set, ofx.OFX_PROP_LABEL)
            return ui.UiIdPath(fmt.tprintf("##controls_window%d", selected), "##controls", fmt.tprintf("%s##fold%d", title, fold))
        }
        group += 1
    }
    return 0
}
foldTarget :: proc(fold: int) -> bool {
    rect, found := ui.UiElementRect(&ui_context, foldId(fold))
    fold_target = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
    return found && rect.z > 0 && rect.y >= PANEL_RECT.y && rect.y + rect.w <= PANEL_RECT.y + PANEL_RECT.w
}

// The place of the widget of a parameter that is in the first fold (the body of a header scopes the ids of its widgets)
switchTarget :: proc(name: string) -> bool {
    slot: ^Slot = &slots[selected]
    for i in 0 ..< slot.mock.params_used {
        param: ^ofx.OfxMockParam = &slot.mock.params[i]
        if string(param.name) != name { continue }
        label: string = ofx.OfxMockGetString(param.set, ofx.OFX_PROP_LABEL)
        id: ui.Id = ui.IdFromString(fmt.tprintf("%s##param%d", label, i), ui.UiBodyId(foldId(0)))
        rect, found := ui.UiElementRect(&ui_context, id)
        fold_target = {rect.x + 12, rect.y + rect.w * 0.5}
        return found && rect.z > 0
    }
    return false
}
