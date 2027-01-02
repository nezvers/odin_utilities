#+build !js
#+private file
package demo_common

// A skin with fonts (immediate_ui/default_style/skin.odin): the script names a font file for the regular and the strong face, reads the files and tells the kit to draw in them, then names none and the built in
// fonts come back. The pictures are the same page in both looks. The line in Thai and Georgian is in no built in font: a skin that names a fallback font shows it (`skin_fallback`).
// A skin with a title font draws only the large texts in it (`skin_title`), and the letters it lacks in the other fonts (`skin_title_scripts`).
// A skin with a `scale` line makes text, controls and spacing bigger together (`skin_scaled`).

import ui ".."
import ui_default "../default_style"
import ui_kit "../kit"
import kit "../../demo_kit"

@(private="package")
demo_skin: kit.Demo = {
    name = "skin",
    init = init,
    finit = finit,
    draw = draw,
    script = script,
}

FONTS_FOLDER :: #directory + "../../assets/fonts"

State :: struct {
    app: UiDemo,
    fonts: ui_default.SkinFonts,
    bytes: ui_default.SkinFontBytes,
    value: f32,
    on: bool,
    width_before: f32,      // of a Thai word in the built in font (its missing glyphs)
    scripts: bool,          // the page with the other scripts
    target: kit.Vec2,       // where the script clicks
}

// Inter has neither script, pixellocale has both
SCRIPTS :: "Thai ทดลอง, Georgian ქართული, math ∑ → ✓"

state: State

init :: proc(ctx: ^kit.Context) {
    state = {value = 0.4, on = true}
    ui_demo_init(&state.app)
    ctx.background = {17, 19, 21, 255}
}

finit :: proc(ctx: ^kit.Context) {
    // the next demo gets the built in fonts again
    ui_kit.UseSkinFonts(nil)
    ui_default.SkinFontBytesFree(&state.bytes)
}

draw :: proc(ctx: ^kit.Context) {
    ui_demo_begin(&state.app, ctx)
    c: ^ui.Context = &state.app.ctx
    if state.scripts {
        if ui.UiPanel(c, "scripts", {size = {ui.Fit(), ui.Fit()}, direction = .TOP_TO_BOTTOM, padding = ui.PaddingAll(12), gap = 8}) {
            ui.UiTitle(c, "ทดลอง in a title")
            ui.UiLabel(c, SCRIPTS)
            ui.UiLabelDim(c, "only latin letters")
            ui.UiButton(c, "ქართული button")
        }
        ui_demo_end(&state.app)
        return
    }
    if ui.UiPanel(c, "skin", {size = {ui.Fixed(420), ui.Fixed(230)}, direction = .TOP_TO_BOTTOM, padding = ui.PaddingAll(12), gap = 8}) {
        ui.UiTitle(c, "A page in a skin")
        ui.UiLabel(c, "The quick brown fox jumps over the lazy dog 0123456789", .WORDS)
        ui.UiLabelDim(c, ui.UiFormat(c, "regular: %s, strong: %s", file_or_built_in(.REGULAR), file_or_built_in(.STRONG)))
        ui.UiButton(c, "A button in the strong face")
        ui.UiSlider(c, "Volume", &state.value, 0, 1, {ui.Grow(), {}})
        ui.UiToggle(c, "Notifications", &state.on)
    }
    ui_demo_end(&state.app)
}

file_or_built_in :: proc(face: ui_default.Face) -> string {
    file: string = ui_default.SkinFontFile(&state.fonts, face)
    return file if file != "" else "built in"
}

use :: proc() {
    ui_default.SkinFontsRead(&state.fonts, FONTS_FOLDER, &state.bytes)
    ui_kit.UseSkinFonts(&state.bytes)
}

script: []kit.Step = {
    kit.Wait(4),
    kit.Capture("skin_built_in"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        ui_default.SkinFontSet(&state.fonts, .REGULAR, "FiraCode-Regular.ttf")
        ui_default.SkinFontSet(&state.fonts, .STRONG, "FiraCode-Regular.ttf")
        use()
        return state.bytes[.REGULAR] != nil && state.bytes[.STRONG] != nil && state.bytes[.MONO] == nil
    }, "the files of two faces were read"),
    kit.Wait(4),
    kit.Capture("skin_fira"),
    kit.Wait(2),
    // the files go into the text of the style and come back from there, with no file to read: the same picture
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        text: string = ui_default.SkinFontsEncode(&state.fonts, &state.bytes, context.temp_allocator)
        ui_kit.UseSkinFonts(nil)
        read: int = ui_default.SkinFontsDecode(text, &state.fonts, &state.bytes)
        ui_kit.UseSkinFonts(&state.bytes)
        return read == 2
    }, "two faces were read from the text of a style"),
    kit.Wait(4),
    kit.Capture("skin_fira"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        ui_default.SkinFontSet(&state.fonts, .REGULAR, "")
        ui_default.SkinFontSet(&state.fonts, .STRONG, "no such font.ttf")
        use()
        return state.bytes[.REGULAR] == nil && state.bytes[.STRONG] == nil
    }, "no file and a missing file: the built in fonts"),
    kit.Wait(4),
    // a size: one line of a style, the page is a quarter bigger and is clicked where it is drawn
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        applied, _ := ui_default.ThemeParse("scale = 1.25", &state.app.painter.theme)
        return applied == 1
    }, "the scale was read from the text of a style"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // a point near the bottom of the toggle as it is drawn: without the scale it would be below the toggle, and the click would miss
        c: ^ui.Context = &state.app.ctx
        rect, found := ui.UiElementRect(c, ui.UiIdPath("skin", "Notifications"))
        state.target = {rect.x + 10, rect.y + rect.w - 2} * 1.25
        return found && state.on && state.target.y > rect.y + rect.w && abs(c.screen.x * 1.25 - ctx.screen.x) < 0.5
    }, "the layout is in logical units"),
    kit.Capture("skin_scaled"),
    kit.Wait(2),
    kit.ClickAt(&state.target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        state.app.painter.theme.scale = 1
        return !state.on
    }, "the toggle is clicked where it is drawn"),
    kit.Wait(4),
    // another script: the characters the faces lack come from the fallback font, in a label, a title and a button, and the boxes are as wide as the text
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        state.scripts = true
        ui_default.SkinFontSet(&state.fonts, .STRONG, "")
        ui_default.SkinFontSet(&state.fonts, .FALLBACK, "pixellocale-v-1-4.ttf")
        before: f32 = state.app.painter.measure_text(&state.app.painter, "ทดลอง", 16).x
        use()
        state.width_before = before
        return state.bytes[.FALLBACK] != nil && state.bytes[.REGULAR] == nil
    }, "the file of the fallback font was read"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        painter: ^ui_default.Painter = &state.app.painter
        whole: f32 = painter.measure_text(painter, "a ทดลอง b", 16).x
        parts: f32 = painter.measure_text(painter, "a ", 16).x + painter.measure_text(painter, "ทดลอง", 16).x + painter.measure_text(painter, " b", 16).x
        return abs(whole - parts) < 0.01 && painter.measure_text(painter, "ทดลอง", 16).x != state.width_before
    }, "a text in two fonts is as wide as its parts, and the Thai is measured in the fallback font"),
    kit.Capture("skin_fallback"),
    kit.Wait(2),
    // a font for the titles on top: one title is then in two fonts, and the small texts are as they were
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        state.width_before = state.app.painter.measure_text(&state.app.painter, "in a title", 19).x
        ui_default.SkinFontSet(&state.fonts, .TITLE, "FiraCode-Regular.ttf")
        use()
        return state.bytes[.TITLE] != nil
    }, "the file of the title font was read"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        painter: ^ui_default.Painter = &state.app.painter
        whole: f32 = painter.measure_text(painter, "ทดลอง in a title", 20).x
        parts: f32 = painter.measure_text(painter, "ทดลอง", 20).x + painter.measure_text(painter, " in a title", 20).x
        // every letter of the title font is equally wide
        equal: bool = abs(painter.measure_text(painter, "iiii", 20).x - painter.measure_text(painter, "WWWW", 20).x) < 0.01
        return abs(whole - parts) < 0.01 && equal && painter.measure_text(painter, "in a title", 19).x == state.width_before
    }, "a large text is measured in the title font, a small one is not"),
    kit.Capture("skin_title_scripts"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        state.scripts = false
        ui_default.SkinFontSet(&state.fonts, .FALLBACK, "")
        ui_default.SkinFontSet(&state.fonts, .TITLE, "pixellocale-v-1-4.ttf")
        use()
        return state.bytes[.TITLE] != nil && state.bytes[.FALLBACK] == nil
    }, "another title font"),
    kit.Wait(4),
    kit.Capture("skin_title"),
    kit.Wait(2),
}
