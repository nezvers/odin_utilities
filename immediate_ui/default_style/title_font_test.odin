#+build !js
package ui_default

import "core:testing"
import font "../../vector_font"
import ui ".."

// What the fake glue below was asked to draw: every letter is a half of the size wide in the title font, a quarter in the others
@(private="file")
Drawn :: struct {
    count: int,
    texts: [8]string,
    faces: [8]Face,
    x: [8]f32,
}

@(private="file")
draw :: proc(painter: ^Painter, text: string, position: ui.Vec2, size: f32, color: ui.Color) {
    drawn: ^Drawn = cast(^Drawn)painter.user
    drawn.texts[drawn.count], drawn.faces[drawn.count], drawn.x[drawn.count] = text, painter.face, position.x
    drawn.count += 1
}

@(private="file")
measure :: proc(painter: ^Painter, text: string, size: f32) -> ui.Vec2 {
    return {f32(len(text)) * (10 if painter.face == .TITLE else 5), size}
}

@(test)
test_a_large_text_is_drawn_in_the_title_font_and_a_small_one_is_not :: proc(t: ^testing.T) {
    title, _ := font.FontCoverMake(#load("../../assets/fonts/FiraCode-Regular.ttf"))
    ordinary, _ := font.FontCoverMake(#load("../../assets/fonts/pixellocale-v-1-4.ttf"))
    drawn: Drawn
    painter: ^Painter = new(Painter)
    defer free(painter)
    painter.user, painter.theme, painter.face = &drawn, THEME_DARK, .STRONG

    testing.expect(t, !TitleDraw(painter, title, ordinary, "small", {3, 4}, 19, {}, draw, measure))
    testing.expect(t, !TitleDraw(painter, {}, ordinary, "no title font", {3, 4}, 30, {}, draw, measure))
    testing.expect_value(t, drawn.count, 0)
    testing.expect(t, TitleDraw(painter, title, ordinary, "large", {3, 4}, 20, {}, draw, measure))
    testing.expect_value(t, drawn.count, 1)
    testing.expect_value(t, drawn.faces[0], Face.TITLE)
    testing.expect_value(t, painter.face, Face.STRONG)

    // what the title font has no letters for stays in the face of the text, behind the run before it
    drawn = {}
    testing.expect(t, TitleDraw(painter, title, ordinary, "ab ทด c", {3, 4}, 20, {}, draw, measure))
    testing.expect_value(t, drawn.count, 3)
    testing.expect_value(t, drawn.texts[1], "ทด")
    testing.expect(t, drawn.faces[0] == .TITLE && drawn.faces[1] == .STRONG && drawn.faces[2] == .TITLE)
    testing.expect_value(t, drawn.x[1], 3 + 30)
    testing.expect_value(t, drawn.x[2], 3 + 30 + 30)
    whole, large := TitleMeasure(painter, title, ordinary, "ab ทด c", 20, measure)
    testing.expect(t, large)
    testing.expect_value(t, whole, ui.Vec2{80, 20})

    // the faces that say something of their own keep it
    for face in ([]Face{.ITALIC, .MONO, .MONO_STRONG, .STRONG_ITALIC}) {
        painter.face = face
        testing.expect(t, !TitleSized(painter, 40))
    }
}

@(test)
test_the_size_of_titles_is_a_line_of_the_style :: proc(t: ^testing.T) {
    painter: ^Painter = new(Painter)
    defer free(painter)
    painter.theme = THEME_DARK
    before: u32 = MeasureFontsNumber(painter, 1)
    testing.expect(t, TitleSized(painter, 20) && !TitleSized(painter, 19.5))
    ThemeParse("title_size = 30\n", &painter.theme)
    testing.expect(t, TitleSized(painter, 30) && !TitleSized(painter, 29))
    testing.expect(t, MeasureFontsNumber(painter, 1) != before)         // the measured texts are forgotten
    testing.expect(t, MeasureFontsNumber(painter, 2) != MeasureFontsNumber(painter, 1))
    painter.theme.title_size = 0            // a theme made without it
    testing.expect(t, TitleSized(painter, THEME_TITLE_SIZE) && !TitleSized(painter, 19))
}

@(test)
test_a_title_font_is_named_and_held_like_a_face :: proc(t: ^testing.T) {
    fonts: SkinFonts
    testing.expect_value(t, SkinFontsParse("font_title = Display.ttf\ntitle_size = 24\n", &fonts), 1)
    testing.expect_value(t, SkinFontFile(&fonts, .TITLE), "Display.ttf")
    buffer: [256]u8
    testing.expect_value(t, SkinFontsText(&fonts, buffer[:]), "font_title = Display.ttf\n")
    data: [3]u8 = {7, 8, 9}
    bytes: SkinFontBytes
    bytes[.TITLE] = data[:]
    read: SkinFontBytes
    defer SkinFontBytesFree(&read)
    testing.expect_value(t, SkinFontsDecode(SkinFontsEncode(&fonts, &bytes, context.temp_allocator), &fonts, &read), 1)
    testing.expect(t, string(read[.TITLE]) == string(data[:]))
}
