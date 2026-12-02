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
MAX_SLOTS :: 4

Slot :: struct {
    mock:    ofx.OfxMockHost,           // a few tens of KB each: static storage
    library: ofx.OfxLibrary,
    plugin:  ^ofx.OfxPlugin,
    label:   string,
    values:  [ofx.OFX_MOCK_PARAMS]f32,  // the sliders, by parameter
}

slots: [MAX_SLOTS]Slot
slot_count: int
selected: int
source: [ROWS][COLUMNS][4]f32
output: [ROWS][COLUMNS][4]f32
rendered_slot: int = -1
rendered_values: [ofx.OFX_MOCK_PARAMS]f32
status: string

BUTTON :: kit.Rect{40, 58, 200, 32}

buttonRect :: proc "contextless" (index: int) -> kit.Rect {
    return {BUTTON.x + f32(index) * (BUTTON.z + 10), BUTTON.y, BUTTON.z, BUTTON.w}
}

sliderRect :: proc "contextless" (index: int) -> kit.Rect {
    return {40, 112 + f32(index) * 38, 520, 32}
}

init :: proc(ctx: ^kit.Context) {
    slots = {}
    slot_count = 0
    selected = 0
    rendered_slot = -1
    output = {}
    status = ""
    ctx.background = kit.WHITE
    for y in 0 ..< ROWS {
        for x in 0 ..< COLUMNS {
            v: f32 = f32(x) / f32(COLUMNS - 1)
            source[y][x] = {v, f32(y) / f32(ROWS - 1), 1 - v, 1}
        }
    }

    folder: string = strings.trim_suffix(#directory, "demo_common/")
    for name in ([2]string{"Invert", "Brightness"}) {
        log: string
        binary: string = ofx.OfxBuildPluginBundle(fmt.tprintf("%sexample_%s", folder, strings.to_lower(name, context.temp_allocator)), fmt.tprintf("%s%s.ofx.bundle", folder, name), &log)
        if binary == "" {
            status = fmt.tprintf("building %s failed: %s", name, log)
            return
        }
        delete(binary)
    }

    binaries: [dynamic]string = ofx.OfxFindBundles(strings.trim_suffix(folder, "/"))
    defer ofx.OfxBundlePathsDelete(binaries)
    for binary in binaries {
        if slot_count >= MAX_SLOTS { break }
        if slotLoad(&slots[slot_count], binary) { slot_count += 1 }
    }
    status = fmt.tprintf("%d plug-ins found in %s", slot_count, "the openfx folder")
}

// Load a binary, give its first plug-in a host and let it describe itself.
slotLoad :: proc(slot: ^Slot, binary: string) -> bool {
    ok: bool
    slot.library, ok = ofx.OfxLibraryLoad(binary)
    if !ok { return false }
    slot.plugin = ofx.OfxLibraryPlugin(&slot.library, 0)
    if slot.plugin == nil { return false }
    ofx.OfxMockHostInit(&slot.mock, "OdinDemoWindow")
    effect: ofx.OfxImageEffectHandle = ofx.OfxMockEffectHandle(&slot.mock)
    ofx.OfxPluginSetHost(&slot.library, slot.plugin, &slot.mock.host)
    context_args: ofx.OfxMockSet
    ofx.OfxMockSetString(&context_args, ofx.OFX_IMAGE_EFFECT_PROP_CONTEXT, ofx.OFX_IMAGE_EFFECT_CONTEXT_FILTER)
    steps: [3]ofx.OfxStatus = {
        ofx.OfxPluginAction(slot.plugin, ofx.OFX_ACTION_LOAD),
        ofx.OfxPluginAction(slot.plugin, ofx.OFX_ACTION_DESCRIBE, rawptr(effect)),
        ofx.OfxPluginAction(slot.plugin, ofx.OFX_IMAGE_EFFECT_ACTION_DESCRIBE_IN_CONTEXT, rawptr(effect), ofx.OfxMockSetHandle(&context_args)),
    }
    for step in steps { if ofx.OfxFailed(step) { return false } }
    if ofx.OfxFailed(ofx.OfxPluginAction(slot.plugin, ofx.OFX_ACTION_CREATE_INSTANCE, rawptr(effect))) { return false }
    row_bytes: int = COLUMNS * size_of([4]f32)
    _ = ofx.OfxMockSetClipImage(&slot.mock, ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source, COLUMNS, ROWS, row_bytes, ofx.OFX_BIT_DEPTH_FLOAT)
    _ = ofx.OfxMockSetClipImage(&slot.mock, ofx.OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output, COLUMNS, ROWS, row_bytes, ofx.OFX_BIT_DEPTH_FLOAT)
    slot.label = ofx.OfxMockGetString(&slot.mock.sets[1], ofx.OFX_PROP_LABEL)
    for i in 0 ..< slot.mock.params_used {
        if value, _, _, found := ofx.OfxMockParamDouble(&slot.mock, slot.mock.params[i].name); found && slot.mock.params[i].type == ofx.OFX_PARAM_TYPE_DOUBLE {
            slot.values[i] = f32(value)
        }
    }
    return true
}

finit :: proc(ctx: ^kit.Context) {
    for i in 0 ..< slot_count {
        if slots[i].plugin != nil { ofx.OfxPluginAction(slots[i].plugin, ofx.OFX_ACTION_UNLOAD) }
        ofx.OfxLibraryUnload(&slots[i].library)
    }
    slot_count = 0
}

// What the host does when the user edits a parameter: write the values, tell the plug-in, ask for a frame.
render :: proc(slot: ^Slot) {
    effect: ofx.OfxImageEffectHandle = ofx.OfxMockEffectHandle(&slot.mock)
    for i in 0 ..< slot.mock.params_used {
        if slot.mock.params[i].type == ofx.OFX_PARAM_TYPE_DOUBLE { ofx.OfxMockParamSetDoubles(&slot.mock, slot.mock.params[i].name, f64(slot.values[i])) }
    }
    ofx.OfxPluginAction(slot.plugin, ofx.OFX_ACTION_INSTANCE_CHANGED, rawptr(effect))
    args: ofx.OfxMockSet
    ofx.OfxMockSetDouble(&args, ofx.OFX_PROP_TIME, 0)
    for v, i in ([4]i32{0, 0, COLUMNS, ROWS}) { ofx.OfxMockSetInt(&args, ofx.OFX_IMAGE_EFFECT_PROP_RENDER_WINDOW, v, i) }
    ofx.OfxPluginAction(slot.plugin, ofx.OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), ofx.OfxMockSetHandle(&args))
    rendered_slot = selected
    rendered_values = slot.values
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

draw :: proc(ctx: ^kit.Context) {
    kit.DrawText(ctx, "OpenFX: a host and plug-ins in Odin", {40, 20}, 28, kit.BLACK)
    if slot_count == 0 {
        kit.DrawText(ctx, status, {40, 58}, 20, kit.DARK_GRAY)
        return
    }
    for i in 0 ..< slot_count {
        rect: kit.Rect = buttonRect(i)
        if kit.Button(ctx, rect, slots[i].label) { selected = i }
        if i == selected { kit.DrawRectOutline(ctx, rect, 3, kit.DARK_BLUE) }
    }
    slot: ^Slot = &slots[selected]
    shown: int
    for i in 0 ..< slot.mock.params_used {
        param: ^ofx.OfxMockParam = &slot.mock.params[i]
        if param.type != ofx.OFX_PARAM_TYPE_DOUBLE { continue }
        _, minimum, maximum, _ := ofx.OfxMockParamDouble(&slot.mock, param.name)
        kit.Slider(ctx, sliderRect(shown), string(param.name), &slot.values[i], f32(minimum), f32(maximum))
        shown += 1
    }
    if rendered_slot != selected || rendered_values != slot.values { render(slot) }

    top: f32 = 112 + f32(max(shown, 1)) * 38 + 10
    kit.DrawText(ctx, "source", {40, top}, 20, kit.DARK_GRAY)
    drawImage(ctx, &source, {40, top + 30})
    kit.DrawText(ctx, fmt.tprintf("output of %s", slot.label), {40 + COLUMNS * CELL + 60, top}, 20, kit.DARK_GRAY)
    drawImage(ctx, &output, {40 + COLUMNS * CELL + 60, top + 30})
    kit.DrawText(ctx, fmt.tprintf("%s, parameters:", ofx.OfxMockGetString(&slot.mock.sets[1], ofx.OFX_IMAGE_EFFECT_PLUGIN_PROP_GROUPING)), {40, top + 30 + ROWS * CELL + 20}, 20, kit.DARK_GRAY)
    for i in 0 ..< slot.mock.params_used {
        param: ^ofx.OfxMockParam = &slot.mock.params[i]
        kit.DrawText(ctx, fmt.tprintf("%s  (%s)", param.name, param.type), {60, top + 30 + ROWS * CELL + 48 + f32(i) * 26}, 20, kit.BLACK)
    }
}

// Which slot is which comes from the order the scan lists them (alphabetical): Brightness first, Invert second.
script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return slot_count == 2 && slots[0].label == "Brightness" && slots[1].label == "Invert" }, "both plug-ins were built, found, loaded and described"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return output[3][7] == source[3][7] }, "brightness at gain 1 and lift 0 leaves the picture as it is"),
    kit.Capture("effects_brightness"),
    kit.Wait(1),
    kit.Click({sliderRect(0).x + sliderRect(0).z - 1, sliderRect(0).y + sliderRect(0).w * 0.5}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return slots[0].values[0] > 3.9 && abs(output[0][COLUMNS - 1][0] - 4 * source[0][COLUMNS - 1][0]) < 0.1 }, "the gain slider at its right end multiplies by 4"),
    kit.Capture("effects_gain"),
    kit.Wait(1),
    kit.Click({buttonRect(1).x + 10, buttonRect(1).y + 10}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected == 1 && abs(output[0][0][0] - 0.5) < 0.01 && abs(output[0][COLUMNS - 1][0] - 0.5) < 0.01 }, "invert at its default amount 0.5 makes the red values grey"),
    kit.Click({sliderRect(0).x + sliderRect(0).z - 1, sliderRect(0).y + sliderRect(0).w * 0.5}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return output[0][0][0] > 0.95 && output[0][COLUMNS - 1][0] < 0.05 && output[ROWS - 1][0][3] == 1 }, "invert at amount 1 reverses the gradient and keeps alpha"),
    kit.Capture("effects_invert"),
    kit.Wait(1),
}
