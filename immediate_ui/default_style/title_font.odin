package ui_default

// The title font of a skin: `font_title = Display.ttf` in the style file draws the large texts of the ui in a font of their own, the small ones stay in the faces they have. A text is large from
// `title_size = 20` on (`Theme.title_size`, the size of a UiTitle with the default metrics), in logical units: neither the scale of the ui nor a zoom turns a label into a title.
//
// For the glue: its `draw_text` and `measure_text` call TitleDraw and TitleMeasure first and go on as usual when those did nothing. A title font often has fewer characters than the other faces, so a text
// is cut into the runs it can draw and the runs of the face it has without a title font; each run then goes through the glue's own proc, where the fallback font of the skin takes what both lack.
//
// Limits: one title font for the regular and the strong face; italic and code texts keep theirs at any size. One size from which it counts, and the one of the painter's theme: a theme section has no other.

import font "../../vector_font"
import ui ".."

THEME_TITLE_SIZE :: 20

// Is a text of this size in the face the painter is set to one for the title font?
TitleSized :: proc(painter: ^Painter, size: f32) -> bool {
    if painter.face != .REGULAR && painter.face != .STRONG { return false }
    return size >= (painter.theme.title_size if painter.theme.title_size > 0 else THEME_TITLE_SIZE)
}

// Draws a large text when there is a title font (a cover without characters: there is none). `ordinary` is the cover of the face the painter is set to. `draw` and `measure` are the procs of the glue
// that draw in `painter.face` as it is: not the ones of the painter, which would come back here.
TitleDraw :: proc(painter: ^Painter, title: font.FontCover, ordinary: font.FontCover, text: string, position: ui.Vec2, size: f32, color: ui.Color,
    draw: proc(painter: ^Painter, text: string, position: ui.Vec2, size: f32, color: ui.Color), measure: proc(painter: ^Painter, text: string, size: f32) -> ui.Vec2) -> bool {
    if len(title.character_map) == 0 || !TitleSized(painter, size) { return false }
    face: Face = painter.face
    x: f32 = position.x
    rest: string = text
    for run in font.FallbackNext(title, ordinary, size, &rest) {
        painter.face = face if run.second else .TITLE
        draw(painter, run.text, {x, position.y + run.drop}, run.size, color)
        if len(rest) > 0 { x += measure(painter, run.text, run.size).x }
    }
    painter.face = face
    return true
}

// The same for the measure: what TitleDraw takes
TitleMeasure :: proc(painter: ^Painter, title: font.FontCover, ordinary: font.FontCover, text: string, size: f32, measure: proc(painter: ^Painter, text: string, size: f32) -> ui.Vec2) -> (measured: ui.Vec2, ok: bool) {
    if len(title.character_map) == 0 || !TitleSized(painter, size) { return }
    face: Face = painter.face
    rest: string = text
    for run in font.FallbackNext(title, ordinary, size, &rest) {
        painter.face = face if run.second else .TITLE
        measured.x += measure(painter, run.text, run.size).x
    }
    painter.face = face
    return {measured.x, size}, true
}

// The number for ui.UiMeasureCacheScale: `fonts` (one that changes with the fonts of the glue) and the size from which the title font counts, since another one measures the same text in another font
MeasureFontsNumber :: proc(painter: ^Painter, fonts: u32 = 0) -> u32 {
    return fonts * 0x9E3779B1 ~ transmute(u32)painter.theme.title_size
}
