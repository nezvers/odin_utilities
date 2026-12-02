#+private file
package demo_common

// A host and a plug-in in one window. The host builds the example plug-in (openfx/example_invert) into Invert.ofx.bundle in the openfx
// folder, loads it, and draws a gradient before and after the plug-in rendered it. The slider is the "amount" parameter of the plug-in:
// the host writes it, sends "instance changed" and renders again.

import "core:fmt"
import "core:strings"
import kit "../../demo_kit"
import ofx ".."

@(private="package")
demo_invert: kit.Demo = {
    name = "invert",
    init = init,
    finit = finit,
    draw = draw,
    script = script,
}

COLUMNS :: 32
ROWS    :: 12
CELL    :: 14

mock: ofx.OfxMockHost                   // a host of the openfx package, a few tens of KB: static
library: ofx.OfxLibrary
plugin: ^ofx.OfxPlugin
source: [ROWS][COLUMNS][4]f32
output: [ROWS][COLUMNS][4]f32
amount: f32 = 0.5
status: string
rendered_amount: f32 = -1
slider: kit.Rect = {40, 90, 520, 32}

init :: proc(ctx: ^kit.Context) {
    mock = {}
    library = {}
    plugin = nil
    output = {}
    amount = 0.5
    rendered_amount = -1
    status = "plug-in not loaded"
    ctx.background = kit.WHITE
    for y in 0 ..< ROWS {
        for x in 0 ..< COLUMNS {
            v: f32 = f32(x) / f32(COLUMNS - 1)
            source[y][x] = {v, f32(y) / f32(ROWS - 1), 1 - v, 1}
        }
    }

    bundle: string = fmt.tprintf("%sInvert.ofx.bundle", strings.trim_suffix(#directory, "demo_common/"))
    folder: string = strings.trim_suffix(#directory, "demo_common/")
    log: string
    binary: string = ofx.OfxBuildPluginBundle(fmt.tprintf("%sexample_invert", folder), bundle, &log)
    if binary == "" {
        status = fmt.tprintf("build failed: %s", log)
        return
    }
    defer delete(binary)
    ok: bool
    library, ok = ofx.OfxLibraryLoad(binary)
    if !ok {
        status = "the binary does not load"
        return
    }
    plugin = ofx.OfxLibraryPlugin(&library, 0)

    ofx.OfxMockHostInit(&mock, "OdinDemoWindow")
    effect: ofx.OfxImageEffectHandle = ofx.OfxMockEffectHandle(&mock)
    ofx.OfxPluginSetHost(&library, plugin, &mock.host)
    context_args: ofx.OfxMockSet
    ofx.OfxMockSetString(&context_args, ofx.OFX_IMAGE_EFFECT_PROP_CONTEXT, ofx.OFX_IMAGE_EFFECT_CONTEXT_FILTER)
    result: [4]ofx.OfxStatus = {
        ofx.OfxPluginAction(plugin, ofx.OFX_ACTION_LOAD),
        ofx.OfxPluginAction(plugin, ofx.OFX_ACTION_DESCRIBE, rawptr(effect)),
        ofx.OfxPluginAction(plugin, ofx.OFX_IMAGE_EFFECT_ACTION_DESCRIBE_IN_CONTEXT, rawptr(effect), ofx.OfxMockSetHandle(&context_args)),
        ofx.OfxPluginAction(plugin, ofx.OFX_ACTION_CREATE_INSTANCE, rawptr(effect)),
    }
    for r in result {
        if ofx.OfxFailed(r) {
            status = fmt.tprintf("the plug-in refused: %s", ofx.OfxStatusName(r))
            plugin = nil
            return
        }
    }
    row_bytes: int = COLUMNS * size_of([4]f32)
    _ = ofx.OfxMockSetClipImage(&mock, ofx.OFX_IMAGE_EFFECT_SIMPLE_SOURCE_CLIP_NAME, &source, COLUMNS, ROWS, row_bytes, ofx.OFX_BIT_DEPTH_FLOAT)
    _ = ofx.OfxMockSetClipImage(&mock, ofx.OFX_IMAGE_EFFECT_OUTPUT_CLIP_NAME, &output, COLUMNS, ROWS, row_bytes, ofx.OFX_BIT_DEPTH_FLOAT)
    status = fmt.tprintf("%s: %s", ofx.OfxMockGetString(&mock.sets[1], ofx.OFX_IMAGE_EFFECT_PLUGIN_PROP_GROUPING), ofx.OfxMockGetString(&mock.sets[1], ofx.OFX_PROP_LABEL))
}

finit :: proc(ctx: ^kit.Context) {
    if plugin != nil { ofx.OfxPluginAction(plugin, ofx.OFX_ACTION_UNLOAD) }
    ofx.OfxLibraryUnload(&library)
    plugin = nil
}

// What the host does when the user edits a parameter: write it, tell the plug-in, ask for a frame.
render :: proc() {
    if plugin == nil { return }
    effect: ofx.OfxImageEffectHandle = ofx.OfxMockEffectHandle(&mock)
    ofx.OfxMockParamSetDoubles(&mock, "amount", f64(amount))
    ofx.OfxPluginAction(plugin, ofx.OFX_ACTION_INSTANCE_CHANGED, rawptr(effect))
    args: ofx.OfxMockSet
    ofx.OfxMockSetDouble(&args, ofx.OFX_PROP_TIME, 0)
    for v, i in ([4]i32{0, 0, COLUMNS, ROWS}) { ofx.OfxMockSetInt(&args, ofx.OFX_IMAGE_EFFECT_PROP_RENDER_WINDOW, v, i) }
    ofx.OfxPluginAction(plugin, ofx.OFX_IMAGE_EFFECT_ACTION_RENDER, rawptr(effect), ofx.OfxMockSetHandle(&args))
    rendered_amount = amount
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
    kit.DrawText(ctx, "OpenFX: a host and a plug-in in Odin", {40, 24}, 28, kit.BLACK)
    kit.DrawText(ctx, status, {40, 58}, 20, kit.DARK_GRAY)
    if plugin == nil { return }
    kit.Slider(ctx, slider, "amount", &amount, 0, 1)
    if amount != rendered_amount { render() }

    kit.DrawText(ctx, "source", {40, 140}, 20, kit.DARK_GRAY)
    drawImage(ctx, &source, {40, 170})
    kit.DrawText(ctx, "output of the plug-in", {40 + COLUMNS * CELL + 60, 140}, 20, kit.DARK_GRAY)
    drawImage(ctx, &output, {40 + COLUMNS * CELL + 60, 170})
    kit.DrawText(ctx, fmt.tprintf("render window %dx%d, parameters:", COLUMNS, ROWS), {40, 170 + ROWS * CELL + 24}, 20, kit.DARK_GRAY)
    for i in 0 ..< mock.params_used {
        param: ^ofx.OfxMockParam = &mock.params[i]
        kit.DrawText(ctx, fmt.tprintf("%s  (%s)", param.name, param.type), {60, 170 + ROWS * CELL + 52 + f32(i) * 26}, 20, kit.BLACK)
    }
}

// The slider at its far right is a full invert, the middle of the range is grey on the left edge of the gradient.
script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return plugin != nil }, "the plug-in was built, loaded and described"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return abs(output[0][0][0] - 0.5) < 0.01 && abs(output[0][COLUMNS - 1][0] - 0.5) < 0.01 }, "amount 0.5 makes every red value grey"),
    kit.Click({slider.x + slider.z - 1, slider.y + slider.w * 0.5}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return amount > 0.98 && output[0][0][0] > 0.95 && output[0][COLUMNS - 1][0] < 0.05 }, "the slider at the right end inverts the gradient"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return output[ROWS - 1][0][3] == 1 && output[0][0][2] < 0.05 }, "alpha is kept and blue is inverted too"),
    kit.Wait(1),
}
