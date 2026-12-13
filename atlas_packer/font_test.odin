#+build !js
package atlas_packer

import vector_font "../vector_font"
import "core:testing"

// --- Tests ---

@(test)
test_font_init_rejects_garbage :: proc(t: ^testing.T) {
    font: Font
    garbage: [64]byte
    testing.expect(t, !FontInit(&font, garbage[:], 16), "not a font")
}

@(test)
test_font_glyph_helpers :: proc(t: ^testing.T) {
    @(static) font_data := #load("../assets/fonts/font.ttf")
    font: Font
    testing.expect(t, FontInit(&font, font_data, 24))
    testing.expect(t, font.ascent > 0 && font.descent < 0, "ascent above the baseline, descent below")
    testing.expect(t, font.line_spacing >= font.ascent - font.descent)

    // a code point in the private use area is missing from the font and is skipped
    letters: []rune = {'A', 0xE000, 'g'}
    rects: [3]rectf
    glyphs: [3]Glyph
    count, ok := GetFontRects(&font, letters, rects[:], glyphs[:], 2)
    testing.expect(t, ok)
    testing.expect_value(t, count, 2)
    testing.expect_value(t, glyphs[0].value, 'A')
    testing.expect_value(t, glyphs[1].value, 'g')
    testing.expect_value(t, rects[0].z, f32(glyphs[0].size.x) + 4)                         // padding on both sides
    testing.expect_value(t, rects[0].w, f32(glyphs[0].size.y) + 4)
    testing.expect(t, glyphs[0].advance_x > 0)

    biggest: int = GlyphsMaxBytes(glyphs[:count])
    testing.expect(t, biggest >= int(glyphs[0].size.x * glyphs[0].size.y))
    testing.expect(t, biggest >= int(glyphs[1].size.x * glyphs[1].size.y))

    small: [1]u8
    testing.expect(t, !RenderGlyph(&font, &glyphs[0], small[:]), "the buffer is too small for the bitmap")
    alpha := make([]u8, biggest)
    defer delete(alpha)
    testing.expect(t, RenderGlyph(&font, &glyphs[0], alpha))
    any_ink: bool
    for value in alpha[:glyphs[0].size.x * glyphs[0].size.y] { any_ink = any_ink || value > 0 }
    testing.expect(t, any_ink, "the glyph draws something")
}

@(test)
test_glyph_bitmap_is_the_shape_of_the_letter :: proc(t: ^testing.T) {
    @(static) font_data := #load("../assets/fonts/FiraCode-Regular.ttf")
    font: Font
    testing.expect(t, FontInit(&font, font_data, 48))
    letters: []rune = {'I', 'O', 'T'}
    rects: [3]rectf
    glyphs: [3]Glyph
    count, _ := GetFontRects(&font, letters, rects[:], glyphs[:])
    testing.expect_value(t, count, 3)
    alpha: [64 * 64]u8
    // the pixel at a place of the bitmap given as parts of its width and height
    at :: proc(alpha: []u8, glyph: ^Glyph, x: f32, y: f32) -> u8 {
        return alpha[int(y * f32(glyph.size.y - 1)) * int(glyph.size.x) + int(x * f32(glyph.size.x - 1))]
    }
    // every bitmap touches all four sides of its box (the box is the outline grown to whole pixels) and is not wider than the advance of the monospace font
    for &glyph in glyphs[:count] {
        testing.expect(t, RenderGlyph(&font, &glyph, alpha[:]))
        width, height: int = int(glyph.size.x), int(glyph.size.y)
        testing.expect(t, width > 4 && height > 20 && f32(width) <= glyph.advance_x + 2)
        left, right, top, bottom: bool
        for y in 0 ..< height {
            left = left || alpha[y * width] > 0
            right = right || alpha[y * width + width - 1] > 0
        }
        for x in 0 ..< width {
            top = top || alpha[x] > 0
            bottom = bottom || alpha[(height - 1) * width + x] > 0
        }
        testing.expectf(t, left && right && top && bottom, "%c: ink on every side of the box", glyph.value)
        // capital letters stand on the baseline: the bitmap ends there (the O goes a little under it)
        under: f32 = glyph.offset.y + f32(height) - font.ascent
        testing.expectf(t, under >= 0 && under <= 2, "%c: ends %v pixels under the baseline", glyph.value, under)
    }
    // O: a ring, empty in the middle and solid on its left stroke. T: the bar on top is solid, under it only the stem in the middle
    testing.expect(t, RenderGlyph(&font, &glyphs[1], alpha[:]))
    testing.expect_value(t, at(alpha[:], &glyphs[1], 0.5, 0.5), 0)
    testing.expect(t, at(alpha[:], &glyphs[1], 0.1, 0.5) > 200)
    testing.expect(t, RenderGlyph(&font, &glyphs[2], alpha[:]))
    testing.expect(t, at(alpha[:], &glyphs[2], 0.1, 0.05) > 200 && at(alpha[:], &glyphs[2], 0.9, 0.05) > 200)
    testing.expect(t, at(alpha[:], &glyphs[2], 0.5, 0.8) > 200)
    testing.expect_value(t, at(alpha[:], &glyphs[2], 0.1, 0.8), 0)

    // room for the curves that is too small is told, room of the caller is used
    small: [8]vector_font.Curve
    testing.expect(t, !RenderGlyph(&font, &glyphs[1], alpha[:], small[:]), "an O has more than two curves")
    own: [512]vector_font.Curve
    testing.expect(t, RenderGlyph(&font, &glyphs[1], alpha[:], own[:]))
    testing.expect_value(t, at(alpha[:], &glyphs[1], 0.5, 0.5), 0)
}
