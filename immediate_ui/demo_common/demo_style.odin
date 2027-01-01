#+build !js
package demo_common

// The style of the ui demos: the file `current.style` of immediate_ui/styles, when it is there, is the look of every demo (the names of its fonts too). A copy of one of the files beside it
// (`dark.style`, `light.style`) is a start; the editor of layouts (ui_editor) will write it.
//
// Nothing of this is in the headless tests or in the captured pictures (the scripts need the same look every time): see `demoStyleEnabled`.

import ui_default "../default_style"
import kit "../../demo_kit"
import ui_kit "../kit"

STYLES_FOLDER :: #directory + "../styles"
CURRENT_STYLE :: "current"

@(private = "file")
Shared :: struct {
    file_store: ui_default.FileStore,
    theme: ui_default.Theme,
    fonts: ui_default.SkinFonts,
    font_bytes: ui_default.SkinFontBytes,   // the files of the fonts of the current skin
    ready: bool,
    found: bool,
}

@(private = "file")
shared: Shared

// The saved style is for a person at a window: a test (`odin test`, the scripts of the demos played in a window with -define:DEMO_TEST) has none of it
@(private = "file")
demoStyleEnabled :: proc(kit_ctx: ^kit.Context) -> bool {
    when kit.DEMO_TEST {
        return false
    } else {
        return kit_ctx != nil && kit_ctx.backend != nil && kit_ctx.backend.name != "headless"
    }
}

@(private = "file")
demoStyleReady :: proc() {
    if shared.ready { return }
    shared.ready = true
    store: ui_default.StyleStore = ui_default.FileStyleStoreMake(&shared.file_store, STYLES_FOLDER)
    shared.theme = ui_default.THEME_DARK
    shared.found = store.load(&store, CURRENT_STYLE, &shared.theme)
    if !shared.found || store.load_fonts == nil { return }
    store.load_fonts(&store, CURRENT_STYLE, &shared.fonts)
    if ui_default.SkinFontsCount(&shared.fonts) == 0 { return }
    ui_default.SkinFontsRead(&shared.fonts, STYLES_FOLDER, &shared.font_bytes)
    ui_kit.UseSkinFonts(&shared.font_bytes)
}

// Before the frame of a demo's ui: the demo has set its own theme, the current style takes its place (and the ground behind the ui)
demoStyleBegin :: proc(painter: ^ui_default.Painter, kit_ctx: ^kit.Context) {
    if !demoStyleEnabled(kit_ctx) { return }
    demoStyleReady()
    if !shared.found { return }
    painter.theme = shared.theme
    kit_ctx.background = kit.Color(shared.theme.background)
}
