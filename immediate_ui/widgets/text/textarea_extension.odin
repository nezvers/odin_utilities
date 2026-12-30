package ui_text

// The rows the text area keeps in a context: an extension slot of the core (extension.odin), so the core has no text area fields.


import ui "../.."

// What the text area keeps in a context (an extension, see extension.odin): the rows of the area that is declared and the rows of the
// last areas, kept between frames.
AreaState :: struct {
    lines: [UI_TEXT_AREA_LINES]AreaLine,
    caches: AreaCaches,
}

@(private)
areaState :: proc(ctx: ^ui.Context) -> ^AreaState {
    return ui.UiExtension(ctx, AreaState)
}
