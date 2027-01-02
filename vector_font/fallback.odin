package font

// A second font for the characters the first one lacks (Thai in a text set in a latin font): the text is cut into runs, each run is measured and drawn in its own font by whatever draws the fonts.
// Nothing here draws, so it serves the fonts of a framework as well as the faces of an atlas.
//
//     latin, _ := font.FontCoverMake(inter_bytes)
//     other, _ := font.FontCoverMake(noto_thai_bytes)
//     if font.FallbackNeeded(latin, other, text) {
//         rest: string = text
//         for run in font.FallbackNext(latin, other, size, &rest) {
//             x += draw(other_font if run.second else latin_font, run.text, {x, y + run.drop}, run.size)     // the width of the run
//         }
//     }
//
// `size` is the height of a line (from the ascent to the descent, as TextBox takes it). The second font gets the size that makes its em as big as the em of the first one, and both stand on one
// baseline. The height of the line stays the one of the first font: letters of a second font that is taller reach out of it.
// ASCII always belongs to the first font: a text in it costs one look at its bytes.

import "core:unicode"

// What a font has characters for, without the font: small enough to keep one for every face
FontCover :: struct {
    character_map: []u8,        // a view into the file: it has to live as long as the cover. Empty: no font
    ascent: f32,                // em units, as in Font
    descent: f32,
}

FontCoverMake :: proc(data: []u8, index: int = 0) -> (cover: FontCover, ok: bool) {
    start := sfntStart(data, index) or_return
    cmap: []u8 = sfntTable(data, start, "cmap")
    head: []u8 = sfntTable(data, start, "head")
    hhea: []u8 = sfntTable(data, start, "hhea")
    if len(cmap) < 4 || len(head) < 54 || len(hhea) < 36 { return }
    units: int = readU16(head, 18)
    characters: []u8 = sfntCharacterMap(cmap)
    if units == 0 || len(characters) == 0 { return }
    return {characters, f32(readI16(hhea, 4)) / f32(units), f32(readI16(hhea, 6)) / f32(units)}, true
}

FontCoverOf :: proc(font: ^Font) -> FontCover {
    return {font.character_map, font.ascent, font.descent}
}

FontCoverHas :: proc(cover: FontCover, character: rune) -> bool {
    return len(cover.character_map) > 0 && sfntGlyphIndex(cover.character_map, character) != 0
}

// Has the text a character that only the second font can draw? False: draw it as it is.
FallbackNeeded :: proc(first: FontCover, second: FontCover, text: string) -> bool {
    if len(second.character_map) == 0 { return false }
    i: int
    for i < len(text) {
        if text[i] < 0x80 {
            i += 1
            continue
        }
        character, size := fontNext(text, i)
        if !FontCoverHas(first, character) && FontCoverHas(second, character) { return true }
        i += size
    }
    return false
}

FallbackRun :: struct {
    text: string,
    second: bool,               // in the second font
    size: f32,                  // the height of a line in the font of the run
    drop: f32,                  // how much lower the top of the run is than the top of the line (negative: higher)
}

// Takes the next run from `rest`, for a loop
FallbackNext :: proc(first: FontCover, second: FontCover, size: f32, rest: ^string) -> (run: FallbackRun, ok: bool) {
    text: string = rest^
    if len(text) == 0 { return }
    i: int
    for i < len(text) {
        character, bytes := fontNext(text, i)
        other: bool = character >= 0x80 && !FontCoverHas(first, character) && FontCoverHas(second, character)
        if i == 0 {
            run.second = other
        } else if other != run.second {
            // a mark goes with its letter: the font of the letter draws it when it can
            stays: bool = run.second && unicode.is_combining(character) && FontCoverHas(second, character)
            if !stays { break }
        }
        i += bytes
    }
    run.text, rest^ = text[:i], text[i:]
    run.size = size
    if run.second {
        em: f32 = size / (first.ascent - first.descent) if first.ascent > first.descent else size
        if second.ascent > second.descent { run.size = em * (second.ascent - second.descent) }
        run.drop = em * (first.ascent - second.ascent)
    }
    return run, true
}
