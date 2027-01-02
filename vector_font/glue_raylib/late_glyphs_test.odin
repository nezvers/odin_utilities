#+build !js
package font_raylib

// The table of the late glyphs only: the pictures need a window, the captures of immediate_ui have them

import "core:testing"
import "core:unicode/utf8"
import font ".."

@(test)
test_characters_are_noted_once_and_only_when_the_font_has_them :: proc(t: ^testing.T) {
    source: ^font.Font = new(font.Font)
    late: ^LateGlyphs = new(LateGlyphs)
    defer free(source)
    defer free(late)
    testing.expect(t, font.FontInit(source, #load("../../assets/fonts/inter/Inter-Regular.ttf")))
    testing.expect_value(t, lateNote(late, source, "latin Ж", 0, 1280), 0)
    testing.expect_value(t, lateNote(late, source, "→ 漢 ∑ →", 0, 1280), 2)
    testing.expect_value(t, late.count, 2)
    testing.expect_value(t, lateNote(late, source, "→", 0, 1280), 1)
    testing.expect_value(t, lateFind(late, '∑'), 1)
    testing.expect_value(t, lateFind(late, '漢'), -1)
}

@(test)
test_a_full_table_says_so :: proc(t: ^testing.T) {
    source: ^font.Font = new(font.Font)
    late: ^LateGlyphs = new(LateGlyphs)
    defer free(source)
    defer free(late)
    testing.expect(t, font.FontInit(source, #load("../../assets/fonts/inter/Inter-Regular.ttf")))
    // every character Inter has, one at a time, with none in the loaded range
    full: bool
    for character in rune(0x80) ..= rune(0xffff) {
        if !utf8.valid_rune(character) { continue }
        bytes, length := utf8.encode_rune(character)
        if lateNote(late, source, string(bytes[:length]), 0, 0) < 0 {
            full = true
            break
        }
    }
    testing.expect_value(t, full, late.count == LATE_CHARACTERS)
    for character, place in late.characters[:late.count] { testing.expect_value(t, lateFind(late, character), place) }
}
