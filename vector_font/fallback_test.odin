#+build !js
package font

import "core:testing"

@(private="file")
INTER :: #load("../assets/fonts/inter/Inter-Regular.ttf")
@(private="file")
PIXEL :: #load("../assets/fonts/pixellocale-v-1-4.ttf")         // has Thai and Georgian, which Inter has not
@(private="file")
FIRA :: #load("../assets/fonts/FiraCode-Regular.ttf")           // has box lines, which Inter has not

@(test)
test_a_cover_knows_the_characters_and_the_height_of_its_font :: proc(t: ^testing.T) {
    font: ^Font = new(Font)
    defer free(font)
    for bytes in ([][]u8{INTER, PIXEL}) {
        testing.expect(t, FontInit(font, bytes))
        cover, ok := FontCoverMake(bytes)
        testing.expect(t, ok)
        testing.expect_value(t, cover.ascent, font.ascent)
        testing.expect_value(t, cover.descent, font.descent)
        for character in "aЖ→ก漢" { testing.expect_value(t, FontCoverHas(cover, character), FontHasGlyph(font, character)) }
    }
    _, bad := FontCoverMake({1, 2, 3})
    testing.expect(t, !bad)
    testing.expect(t, !FontCoverHas({}, 'a'), "no font has no characters")
}

@(test)
test_a_text_is_cut_where_the_first_font_has_no_character :: proc(t: ^testing.T) {
    first, _ := FontCoverMake(INTER)
    second, _ := FontCoverMake(PIXEL)
    testing.expect(t, !FallbackNeeded(first, second, "Hello, Жук"), "the first font has them all")
    testing.expect(t, !FallbackNeeded(first, second, "漢"), "neither font has it: the first one shows its missing glyph")
    testing.expect(t, !FallbackNeeded(first, {}, "ทดลอง"), "no second font")
    testing.expect(t, FallbackNeeded(first, second, "Thai: ทดลอง"))

    text: string = "Thai ทดลอง, ქარ Ж"
    want: []FallbackRun = {{text = "Thai "}, {text = "ทดลอง", second = true}, {text = ", "}, {text = "ქარ", second = true}, {text = " Ж"}}
    rest: string = text
    count: int
    for run in FallbackNext(first, second, 20, &rest) {
        testing.expect(t, count < len(want)) or_break
        testing.expect_value(t, run.text, want[count].text)
        testing.expect_value(t, run.second, want[count].second)
        if !run.second { testing.expect(t, run.size == 20 && run.drop == 0, "the first font is drawn as without a second one") }
        count += 1
    }
    testing.expect_value(t, count, len(want))
    testing.expect_value(t, rest, "")
}

@(test)
test_both_fonts_have_the_same_em_and_baseline :: proc(t: ^testing.T) {
    first, _ := FontCoverMake(INTER)
    second, _ := FontCoverMake(PIXEL)
    rest: string = "ทดลอง"
    run, ok := FallbackNext(first, second, 24, &rest)
    testing.expect(t, ok && run.second)
    em: f32 = 24 / (first.ascent - first.descent)
    testing.expect(t, abs(run.size / (second.ascent - second.descent) - em) < 0.001)
    testing.expect(t, abs(run.drop + second.ascent * em - first.ascent * em) < 0.001, "the baselines meet")
}

@(test)
test_a_mark_stays_with_the_letter_of_the_second_font :: proc(t: ^testing.T) {
    first, _ := FontCoverMake(INTER)
    second, _ := FontCoverMake(FIRA)
    testing.expect(t, FontCoverHas(first, '\u0301') && FontCoverHas(second, '\u0301'), "both fonts have the mark, or this tests nothing")
    rest: string = "┼\u0301a"
    run, _ := FallbackNext(first, second, 24, &rest)
    testing.expect_value(t, run.text, "┼\u0301")
}
