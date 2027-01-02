package font_raylib

// The glyphs of a raylib font for characters nobody asked for when it was loaded. raylib makes a font for a fixed list of characters, which is no way to load a font with thousands of them (Chinese),
// and a text with a character outside of the list shows a question mark. Here the characters are noted when a text has them and the picture of a size is made again with the new ones: the first
// frame of a new text is slower (the glyphs of that size, all the ones met so far), the next ones cost a look in a table.
//
// For the glues that draw with bitmap fonts (demo_kit, immediate_ui); text from outlines (TextSystem) needs none of this.

import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"
import font ".."

LATE_CHARACTERS :: 2048         // one font, all sizes: when more were met it starts again with the ones of the text at hand
LATE_SIZES :: 12                // when more are drawn, the one that was made first goes
@(private="file")
TABLE :: LATE_CHARACTERS * 2    // a power of two, half empty at the most

LateSize :: struct {
    pixels: i32,
    count: int,                 // the characters that were known when it was made
    font: rl.Font,
}

// Zero is a good start; LateGlyphsUnload gives the textures back
LateGlyphs :: struct {
    characters: [LATE_CHARACTERS]rune,
    count: int,
    table: [TABLE]u16,          // the place in `characters` plus one, 0: empty
    sizes: [LATE_SIZES]LateSize,
    size_count: int,
    next_out: int,
}

// The glyphs of the characters of `text` that are in the font and not in its loaded range (`first`, `count`), for text of `pixels`. nil when the text has none. Call it before the text is drawn:
// it draws what raylib has collected so far when a texture has to go.
LateGlyphsReserve :: proc(late: ^LateGlyphs, source: ^font.Font, text: string, first: int, count: int, pixels: i32) -> ^LateSize {
    needed: int = lateNote(late, source, text, first, count)
    if needed < 0 {
        // full: forget all, the pictures too (their glyphs have other places now)
        LateGlyphsUnload(late)
        needed = lateNote(late, source, text, first, count)
    }
    if needed == 0 { return nil }
    if needed < 0 { needed = late.count }       // one text with more characters than there is room for: the first ones are drawn
    slot: int = -1
    for i in 0 ..< late.size_count {
        if late.sizes[i].pixels != pixels { continue }
        if late.sizes[i].count >= needed { return &late.sizes[i] }
        slot = i
        break
    }
    if slot < 0 && late.size_count < LATE_SIZES {
        slot = late.size_count
        late.size_count += 1
    }
    if slot < 0 {
        slot = late.next_out
        late.next_out = (late.next_out + 1) % LATE_SIZES
    }
    size: ^LateSize = &late.sizes[slot]
    if size.font.texture.id != 0 {
        rlgl.DrawRenderBatchActive()        // text that still waits to be drawn uses the texture
        rl.UnloadFont(size.font)
    }
    size^ = {pixels = pixels, count = late.count}
    size.font = rl.LoadFontFromMemory(".ttf", raw_data(source.data), i32(len(source.data)), pixels, raw_data(late.characters[:]), i32(late.count))
    return size
}

// Draws one of them with the top of its line at `position`, `size` high. False when it is not there (raylib could not make it).
LateGlyphDraw :: proc(late: ^LateGlyphs, from: ^LateSize, character: rune, position: rl.Vector2, size: f32, color: rl.Color) -> bool {
    place: int = lateFind(late, character)
    if place < 0 || place >= int(from.font.glyphCount) || from.font.baseSize <= 0 { return false }
    glyph: rl.GlyphInfo = from.font.glyphs[place]
    if glyph.value != character { return false }
    // as DrawTextCodepoint does, without its search through all the glyphs
    scale: f32 = size / f32(from.font.baseSize)
    padding: f32 = f32(from.font.glyphPadding)
    rec: rl.Rectangle = from.font.recs[place]
    source: rl.Rectangle = {rec.x - padding, rec.y - padding, rec.width + padding * 2, rec.height + padding * 2}
    target: rl.Rectangle = {position.x + (f32(glyph.offsetX) - padding) * scale, position.y + (f32(glyph.offsetY) - padding) * scale, source.width * scale, source.height * scale}
    rl.DrawTexturePro(from.font.texture, source, target, {}, 0, color)
    return true
}

LateGlyphsUnload :: proc(late: ^LateGlyphs) {
    if late.size_count > 0 { rlgl.DrawRenderBatchActive() }
    for i in 0 ..< late.size_count {
        if late.sizes[i].font.texture.id != 0 { rl.UnloadFont(late.sizes[i].font) }
    }
    late^ = {}
}

// Notes the characters of a text. How many characters a picture has to have for the text (0: it needs none), -1 when there is no room for them.
@(private)
lateNote :: proc(late: ^LateGlyphs, source: ^font.Font, text: string, first: int, count: int) -> (needed: int) {
    for character in text {
        if character < 0x80 || (int(character) >= first && int(character) < first + count) { continue }
        place: int = lateFind(late, character)
        if place < 0 {
            if !font.FontHasGlyph(source, character) { continue }
            if late.count >= LATE_CHARACTERS { return -1 }
            place = late.count
            late.characters[place] = character
            late.count += 1
            at: int = lateSlot(character)
            for late.table[at] != 0 { at = (at + 1) % TABLE }
            late.table[at] = u16(place + 1)
        }
        needed = max(needed, place + 1)
    }
    return
}

@(private)
lateFind :: proc(late: ^LateGlyphs, character: rune) -> int {
    at: int = lateSlot(character)
    for late.table[at] != 0 {
        place: int = int(late.table[at]) - 1
        if late.characters[place] == character { return place }
        at = (at + 1) % TABLE
    }
    return -1
}

@(private)
lateSlot :: proc(character: rune) -> int {
    return int((u32(character) * 2654435761) >> 16) % TABLE
}
