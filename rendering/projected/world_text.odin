package render_projected

// The labels of a list drawn by the GPU in the world, as overlays/world_text.glsl and gfx/world_text.c of the official Box3D samples: a label keeps
// its world anchor (`Label.anchor`), a drawer with `ListText` on lays each label out into glyph quads (`TextGlyphs`) and draws them with
// rendering/shaders world_text.glsl from one atlas (`TextAtlasBake`). Glyphs face the screen and keep one pixel height at any distance, and
// they ignore the scene's depth: a label names a thing, and one hidden by a wall that moved in front of it says less than one that floats.
//
// The atlas has two channels per texel, baked at the size the labels draw at: red the coverage of the glyph (exact, from the outlines of
// the font, font.odin), drawn one texel to one pixel, so the body is as sharp as a bitmap font; green a signed distance to the outline, for the halo that
// fades outward from the glyph (one fetch reads both). The pixels are RGBA8 so every framework uploads them as they are.
//
//     atlas: TextAtlas
//     pixels: [TEXT_ATLAS_SIZE * TEXT_ATLAS_SIZE * 4]u8            // the caller's, uploaded once
//     TextAtlasBake(&atlas, font_bytes, TEXT_PIXEL_HEIGHT, pixels[:])
//     ... each frame, after the list was filled:
//     count := TextGlyphs(&list, &atlas, glyphs[:])

import "core:math"

TEXT_FIRST_CHAR :: 32           // printable ASCII: labels are numbers, ids and short names; anything else draws as '?'
TEXT_CHAR_COUNT :: 95
TEXT_ATLAS_SIZE :: 512
TEXT_PIXEL_HEIGHT :: 13         // ascent to descent in pixels, as the official samples at a display scale of 1
TEXT_SDF_PADDING :: 4           // pixels of distance kept around each outline: the halo fades inside it
TEXT_SDF_ON_EDGE :: 128         // the green value on the outline; rendering/shaders world_text.glsl has the same three numbers
TEXT_HALO_PIXELS :: 2
TEXT_GLYPH_GAP :: 1             // an empty texel between glyphs, so a filtered tap at an edge cannot reach the neighbour

@(private = "file")
TEXT_CELL_MAX :: 64             // the largest glyph cell with its padding, in pixels
@(private = "file")
TEXT_CURVES_MAX :: 1024

// A glyph's box against the pen in pixels (origin at the top left of the line box, y down; whole pixels, so a quad at a whole pixel covers its
// atlas cell one texel to one pixel), its window of the atlas, and the advance (fractional: rounding each advance would drift a word)
TextGlyphBox :: struct {
    x0, y0, x1, y1: f32,
    u0, v0, u1, v1: f32,
    advance:        f32,
}

TextAtlas :: struct {
    glyphs:       [TEXT_CHAR_COUNT]TextGlyphBox,
    pixel_height: f32,
    ready:        bool,
}

// One glyph, the instance of world_text.glsl (64 bytes, four vec4): the label's world anchor, the pen offset and size in pixels, the atlas window
// and the colour (straight alpha, as the label's)
TextGlyph :: struct {
    anchor: [4]f32,
    rect:   [4]f32,
    uv:     [4]f32,
    color:  [4]f32,
}

// Labels of the next frames are drawn by a GPU drawer from `labels` (`TextGlyphs`), not by `projected/kit`
ListText :: proc(list: ^List, on: bool) {
    list.text_gpu = on
}

// Rasterizes printable ASCII of the font (`font_data`, a TrueType file with glyf outlines) at `pixel_height` into `pixels` (RGBA8, TEXT_ATLAS_SIZE square,
// the caller's) and fills the glyph table. Shelf packing: glyphs of one size have near equal heights. False when the bytes are not a font or the
// glyphs do not fit.
TextAtlasBake :: proc(atlas: ^TextAtlas, font_data: []u8, pixel_height: f32, pixels: []u8) -> bool {
    assert(len(pixels) >= TEXT_ATLAS_SIZE * TEXT_ATLAS_SIZE * 4)
    atlas^ = {pixel_height = pixel_height}
    font: LabelFont
    if !labelFontInit(&font, font_data) { return false }
    for i in 0 ..< len(pixels) { pixels[i] = 0 if i % 4 != 3 else 255 }
    // ascent to descent is exactly the label height; a whole pixel baseline keeps the horizontal strokes on the pixel grid
    pixels_per_em: f32 = pixel_height / (font.ascent - font.descent)
    ascent_px: f32 = math.floor(font.ascent * pixels_per_em + 0.5)
    curves: [TEXT_CURVES_MAX]LabelCurve
    coverage: [TEXT_CELL_MAX * TEXT_CELL_MAX]u8
    pen_x, pen_y, shelf: int
    for i in 0 ..< TEXT_CHAR_COUNT {
        glyph: ^TextGlyphBox = &atlas.glyphs[i]
        index: int = labelFontGlyph(&font, rune(TEXT_FIRST_CHAR + i))
        glyph.advance = labelFontAdvance(&font, index) * pixels_per_em
        low, high, has_box := labelFontGlyphBox(&font, index)
        if !has_box { continue }            // a space has an advance and no outline
        count, curves_ok := labelFontGlyphCurves(&font, index, curves[:])
        if !curves_ok || count == 0 { continue }
        // the cell: the outline's box on whole pixels (y down from the baseline) with the distance padding around it
        x0: int = int(math.floor(low.x * pixels_per_em)) - TEXT_SDF_PADDING
        x1: int = int(math.ceil(high.x * pixels_per_em)) + TEXT_SDF_PADDING
        y0: int = int(math.floor(-high.y * pixels_per_em)) - TEXT_SDF_PADDING
        y1: int = int(math.ceil(-low.y * pixels_per_em)) + TEXT_SDF_PADDING
        w: int = x1 - x0
        h: int = y1 - y0
        if w > TEXT_CELL_MAX || h > TEXT_CELL_MAX { return false }
        if pen_x + w > TEXT_ATLAS_SIZE {
            pen_x = 0
            pen_y += shelf
            shelf = 0
        }
        if pen_y + h > TEXT_ATLAS_SIZE { return false }
        labelCurvesRasterize(curves[:count], pixels_per_em, {f32(-x0), f32(-y0)}, coverage[:w * h], w, h)
        for row in 0 ..< h {
            for column in 0 ..< w {
                texel: int = ((pen_y + row) * TEXT_ATLAS_SIZE + pen_x + column) * 4
                pixels[texel] = coverage[row * w + column]
                pixels[texel + 1] = textDistance(coverage[:w * h], w, h, column, row)
            }
        }
        glyph.x0, glyph.x1 = f32(x0), f32(x1)
        glyph.y0, glyph.y1 = f32(y0) + ascent_px, f32(y1) + ascent_px
        glyph.u0, glyph.v0 = f32(pen_x) / TEXT_ATLAS_SIZE, f32(pen_y) / TEXT_ATLAS_SIZE
        glyph.u1, glyph.v1 = f32(pen_x + w) / TEXT_ATLAS_SIZE, f32(pen_y + h) / TEXT_ATLAS_SIZE
        pen_x += w + TEXT_GLYPH_GAP
        shelf = max(shelf, h + TEXT_GLYPH_GAP)
    }
    atlas.ready = true
    return true
}

// The signed distance of a texel to the outline (positive inside), stored as the official bake does: TEXT_SDF_ON_EDGE on the outline and
// TEXT_SDF_ON_EDGE / TEXT_SDF_PADDING per pixel. A texel of coverage c has its edge 0.5 - c pixels from its centre (a straight edge across it),
// so the nearest edge is the smallest distance to a texel of the other side plus that offset; the search reaches one pixel past the padding.
@(private = "file")
textDistance :: proc(coverage: []u8, w, h, column, row: int) -> u8 {
    REACH :: TEXT_SDF_PADDING + 1
    own: f32 = f32(coverage[row * w + column]) / 255
    inside: bool = own >= 0.5
    best: f32 = TEXT_SDF_PADDING
    for dy in -REACH ..= REACH {
        for dx in -REACH ..= REACH {
            x: int = column + dx
            y: int = row + dy
            c: f32 = 0 if x < 0 || y < 0 || x >= w || y >= h else f32(coverage[y * w + x]) / 255
            // from outside an edge lies in any texel with some coverage, from inside in any texel that is not full
            if inside ? c >= 1 : c <= 0 { continue }
            offset: f32 = c - 0.5 if inside else 0.5 - c
            best = min(best, math.sqrt(f32(dx * dx + dy * dy)) + offset)
        }
    }
    best = max(best, 0)
    signed: f32 = best if inside else -best
    return u8(clamp(TEXT_SDF_ON_EDGE + signed * (TEXT_SDF_ON_EDGE / TEXT_SDF_PADDING) + 0.5, 0, 255))
}

// Lays the labels of the list out into glyph quads: the glyphs of a label share its anchor and differ in their pen offset, which accumulates
// fractionally and rounds at each glyph, so spacing stays true and every glyph starts on a whole pixel. Returns the count; what does not fit is
// dropped (and counted in the list's `dropped`).
TextGlyphs :: proc(list: ^List, atlas: ^TextAtlas, out: []TextGlyph) -> int {
    if !atlas.ready { return 0 }
    count: int
    for i in 0 ..< list.label_count {
        label: ^Label = &list.labels[i]
        color: [4]f32 = {f32(label.color.r), f32(label.color.g), f32(label.color.b), f32(label.color.a)} / 255
        pen: f32
        for character in label.text[:label.length] {
            index: int = int(character) - TEXT_FIRST_CHAR
            if index < 0 || index >= TEXT_CHAR_COUNT { index = '?' - TEXT_FIRST_CHAR }
            glyph: ^TextGlyphBox = &atlas.glyphs[index]
            if glyph.x1 > glyph.x0 && glyph.y1 > glyph.y0 {
                if count >= len(out) {
                    list.dropped += 1
                    return count
                }
                origin: f32 = math.floor(pen + 0.5)
                out[count] = {
                    anchor = {label.anchor.x, label.anchor.y, label.anchor.z, 0},
                    rect = {origin + glyph.x0, glyph.y0, glyph.x1 - glyph.x0, glyph.y1 - glyph.y0},
                    uv = {glyph.u0, glyph.v0, glyph.u1, glyph.v1},
                    color = color,
                }
                count += 1
            }
            pen += glyph.advance
        }
    }
    return count
}
