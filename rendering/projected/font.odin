package render_projected

// The font reading of the label atlas (`TextAtlasBake`): the few tables a bake of printable ASCII needs from a TrueType file (cmap, head, hhea,
// hmtx, loca, glyf) and the exact coverage rasterizer, so rendering depends on nothing but raylib and Karl2D. The steps are the ones of
// vector_font (sfnt.odin, truetype.odin, raster.odin; there by way of stb_truetype v1.28, Sean Barrett, public domain / MIT), so the glyph boxes
// and advances are the ones vector_font gives. The curves are cut where they turn before the sweep, which the sweep needs and the earlier bake
// through vector_font skipped: a few edge texels moved by 1 of 255. Left out: CFF outlines (.otf with PostScript curves), kerning and every
// table a label does not use; text beyond ASCII is vector_font's job.
//
// A font file is untrusted data: every read checks its place and gives 0 outside of the bytes, a slice that would start outside is empty.

import "base:intrinsics"
import "core:math"

// A composite glyph is made of glyphs that may be composites again: this deep, a font that goes on (or in a circle) is cut
@(private = "file")
FONT_COMPOSITE_DEPTH :: 16
// The trapezoids a monotonic piece inside a pixel is cut into
@(private = "file")
FONT_SWEEP_STEPS :: 3

// A TrueType font: views into the caller's bytes, lengths in em units (y up, baseline at 0)
@(private)
LabelFont :: struct {
    units_per_em:  f32,
    ascent:        f32,
    descent:       f32,
    glyph_count:   int,
    character_map: []u8,
    advances:      []u8,
    advance_count: int,
    glyf:          []u8,
    loca:          []u8,
    loca_long:     bool,
}

// A quadratic Bezier curve in em units (a line has its control point in the middle)
@(private)
LabelCurve :: struct {
    p0, p1, p2: Vec2,
}

// False when the bytes are not a TrueType font with glyf outlines
@(private)
labelFontInit :: proc(font: ^LabelFont, data: []u8) -> bool {
    font^ = {}
    start, found := fontStart(data)
    if !found { return false }
    cmap: []u8 = fontTable(data, start, "cmap")
    head: []u8 = fontTable(data, start, "head")
    hhea: []u8 = fontTable(data, start, "hhea")
    hmtx: []u8 = fontTable(data, start, "hmtx")
    glyf: []u8 = fontTable(data, start, "glyf")
    loca: []u8 = fontTable(data, start, "loca")
    if len(cmap) < 4 || len(head) < 54 || len(hhea) < 36 || len(hmtx) == 0 || len(glyf) == 0 || len(loca) == 0 { return false }
    units: int = fontU16(head, 18)
    format: int = fontU16(head, 50)
    if units == 0 || format > 1 { return false }
    font.character_map = fontCharacterMap(cmap)
    if len(font.character_map) == 0 { return false }
    font.units_per_em = f32(units)
    font.ascent = f32(fontI16(hhea, 4)) / font.units_per_em
    font.descent = f32(fontI16(hhea, 6)) / font.units_per_em
    font.advances = hmtx
    font.advance_count = fontU16(hhea, 34)
    maxp: []u8 = fontTable(data, start, "maxp")
    font.glyph_count = fontU16(maxp, 4) if len(maxp) >= 6 else 0xffff
    font.glyf, font.loca, font.loca_long = glyf, loca, format == 1
    return true
}

// The glyph of a character, 0 (the "missing glyph") when the font has none
@(private)
labelFontGlyph :: proc(font: ^LabelFont, character: rune) -> int {
    cmap: []u8 = font.character_map
    code: int = int(character)
    format: int = fontU16(cmap, 0)
    switch format {
    case 0:
        if code < fontU16(cmap, 2) - 6 { return fontU8(cmap, 6 + code) }
    case 6:
        first: int = fontU16(cmap, 6)
        count: int = fontU16(cmap, 8)
        if code >= first && code < first + count { return fontU16(cmap, 10 + (code - first) * 2) }
    case 4:
        // segments sorted by their last character: a binary search made of the steps the table itself gives
        segment_count: int = fontU16(cmap, 6) >> 1
        search_range: int = fontU16(cmap, 8) >> 1
        entry_selector: int = fontU16(cmap, 10)
        range_shift: int = fontU16(cmap, 12) >> 1
        end_codes: int = 14
        search: int = end_codes
        if code > 0xffff { return 0 }
        if code >= fontU16(cmap, search + range_shift * 2) { search += range_shift * 2 }
        search -= 2
        for entry_selector != 0 {
            search_range >>= 1
            if code > fontU16(cmap, search + search_range * 2) { search += search_range * 2 }
            entry_selector -= 1
        }
        search += 2
        item: int = int(u16((search - end_codes) >> 1))
        first: int = fontU16(cmap, 14 + segment_count * 2 + 2 + 2 * item)
        last: int = fontU16(cmap, end_codes + 2 * item)
        if code < first || code > last { return 0 }
        offset: int = fontU16(cmap, 14 + segment_count * 6 + 2 + 2 * item)
        delta: int = fontI16(cmap, 14 + segment_count * 4 + 2 + 2 * item)
        if offset == 0 { return int(u16(code + delta)) }
        index: int = fontU16(cmap, offset + (code - first) * 2 + 14 + segment_count * 6 + 2 + 2 * item)
        if index == 0 { return 0 }
        return int(u16(index + delta))
    case 12, 13:
        low: int = 0
        high: int = fontU32(cmap, 12)
        for low < high {
            middle: int = low + ((high - low) >> 1)
            first: int = fontU32(cmap, 16 + middle * 12)
            last: int = fontU32(cmap, 16 + middle * 12 + 4)
            if code < first {
                high = middle
            } else if code > last {
                low = middle + 1
            } else {
                glyph: int = fontU32(cmap, 16 + middle * 12 + 8)
                return glyph + code - first if format == 12 else glyph
            }
        }
    }
    return 0
}

// How far the pen moves after the glyph, in em units
@(private)
labelFontAdvance :: proc(font: ^LabelFont, glyph: int) -> f32 {
    if glyph >= font.glyph_count || font.advance_count <= 0 { return 0 }
    return f32(fontI16(font.advances, 4 * min(glyph, font.advance_count - 1))) / font.units_per_em
}

// The box around the outline of a glyph in em units, false for a glyph with no outline (a space)
@(private)
labelFontGlyphBox :: proc(font: ^LabelFont, glyph: int) -> (low: Vec2, high: Vec2, ok: bool) {
    data: []u8 = fontGlyphData(font, glyph)
    if len(data) == 0 { return }
    x0, y0, x1, y1: int = fontI16(data, 2), fontI16(data, 4), fontI16(data, 6), fontI16(data, 8)
    if x1 <= x0 || y1 <= y0 { return }
    return {f32(x0), f32(y0)} / font.units_per_em, {f32(x1), f32(y1)} / font.units_per_em, true
}

// The curves of a glyph, each contour closed and every curve cut where it turns (the rasterizer wants curves that go one way along each axis).
// `ok` is false when `out` is too small. A glyph without an outline has 0 curves.
@(private)
labelFontGlyphCurves :: proc(font: ^LabelFont, glyph: int, out: []LabelCurve) -> (count: int, ok: bool) {
    sink: FontSink = {out = out, ok = true, scale = 1 / font.units_per_em}
    if !fontGlyphOutline(font, glyph, &sink, 0) { return 0, true }        // a broken outline is no outline
    fontSinkClose(&sink)
    if !sink.ok { return sink.count, false }
    // cut in place from the back: a curve becomes at most three, so the pieces are written behind the curves still to cut
    count = sink.count
    pieces: int = 0
    for i in 0 ..< count { pieces += fontCurveCuts(out[i], nil) }
    if pieces > len(out) { return count, false }
    end: int = pieces
    for i := count - 1; i >= 0; i -= 1 {
        cut: [3]LabelCurve
        n: int = fontCurveCuts(out[i], &cut)
        end -= n
        for k in 0 ..< n { out[end + k] = cut[k] }
    }
    return pieces, true
}

// Draws an outline into a bitmap of one byte per pixel (0 to 255): the exact part of each pixel the outline covers, the signed area each curve
// sweeps to the right inside the pixel summed (the Scanline Sweeper idea: no winding numbers, no ray that grazes a curve). The em origin is at
// `origin` in pixels (y goes down on the bitmap, up in the outline), one em is `pixels_per_em` pixels.
@(private)
labelCurvesRasterize :: proc(curves: []LabelCurve, pixels_per_em: f32, origin: Vec2, bitmap: []u8, width: int, height: int) {
    assert(len(bitmap) >= width * height)
    step: f32 = 1 / pixels_per_em
    for row in 0 ..< height {
        for column in 0 ..< width {
            low: Vec2 = {(f32(column) - origin.x) * step, (origin.y - f32(row + 1)) * step}
            high: Vec2 = {(f32(column + 1) - origin.x) * step, (origin.y - f32(row)) * step}
            total: f32
            for curve in curves { total += fontSweepArea(curve, low, high) }
            window: f32 = (high.x - low.x) * (high.y - low.y)
            coverage: f32 = clamp(abs(total) / window, 0, 1) if window > 0 else 0
            bitmap[row * width + column] = u8(coverage * 255 + 0.5)
        }
    }
}

// ---------------------------------------------------------------- reads

@(private = "file")
fontU8 :: #force_inline proc "contextless" (data: []u8, offset: int) -> int #no_bounds_check {
    if offset < 0 || offset >= len(data) { return 0 }
    return int(data[offset])
}

@(private = "file")
fontU16 :: #force_inline proc "contextless" (data: []u8, offset: int) -> int #no_bounds_check {
    if offset < 0 || offset + 2 > len(data) { return 0 }
    return int(intrinsics.unaligned_load((^u16be)(&data[offset])))
}

@(private = "file")
fontI16 :: #force_inline proc "contextless" (data: []u8, offset: int) -> int #no_bounds_check {
    if offset < 0 || offset + 2 > len(data) { return 0 }
    return int(intrinsics.unaligned_load((^i16be)(&data[offset])))
}

@(private = "file")
fontU32 :: #force_inline proc "contextless" (data: []u8, offset: int) -> int #no_bounds_check {
    if offset < 0 || offset + 4 > len(data) { return 0 }
    return int(intrinsics.unaligned_load((^u32be)(&data[offset])))
}

// The bytes from `count` on, empty when that is outside
@(private = "file")
fontSkip :: #force_inline proc "contextless" (data: []u8, count: int) -> []u8 {
    if count < 0 || count > len(data) { return nil }
    return data[count:]
}

@(private = "file")
fontTag :: proc "contextless" (data: []u8, offset: int, tag: string) -> bool {
    if offset < 0 || offset + 4 > len(data) { return false }
    return string(data[offset:offset + 4]) == tag
}

@(private = "file")
fontIsFont :: proc "contextless" (data: []u8, offset: int) -> bool {
    if offset < 0 || offset + 12 > len(data) { return false }
    return fontTag(data, offset, "1\x00\x00\x00") || fontTag(data, offset, "typ1") || fontTag(data, offset, "OTTO") || fontTag(data, offset, "\x00\x01\x00\x00") || fontTag(data, offset, "true")
}

// Where the font starts: 0 for a plain file, the first font of a collection (.ttc)
@(private = "file")
fontStart :: proc "contextless" (data: []u8) -> (start: int, ok: bool) {
    if fontIsFont(data, 0) { return 0, true }
    if len(data) >= 16 && fontTag(data, 0, "ttcf") {
        version: int = fontU32(data, 4)
        if (version != 0x00010000 && version != 0x00020000) || fontU32(data, 8) < 1 { return }
        start = fontU32(data, 12)
        return start, fontIsFont(data, start)
    }
    return
}

// A table of the font by its four letters, empty when the font has none (or when it would not be inside the file)
@(private = "file")
fontTable :: proc "contextless" (data: []u8, start: int, tag: string) -> []u8 {
    table_count: int = fontU16(data, start + 4)
    directory: int = start + 12
    if directory + 16 * table_count > len(data) { return nil }
    for i in 0 ..< table_count {
        entry: int = directory + 16 * i
        if fontTag(data, entry, tag) {
            offset: int = fontU32(data, entry + 8)
            length: int = fontU32(data, entry + 12)
            if offset + length > len(data) { return nil }
            return data[offset:offset + length]
        }
    }
    return nil
}

// The subtable of `cmap` that maps Unicode to glyphs (a symbol font's own map when there is nothing else), empty when none is understood
@(private = "file")
fontCharacterMap :: proc "contextless" (cmap: []u8) -> []u8 {
    PLATFORM_UNICODE :: 0
    PLATFORM_MICROSOFT :: 3
    MICROSOFT_SYMBOL :: 0
    MICROSOFT_UNICODE_BMP :: 1
    MICROSOFT_UNICODE_FULL :: 10
    subtable_count: int = fontU16(cmap, 2)
    if 4 + 8 * subtable_count > len(cmap) { return nil }
    chosen: []u8
    symbol: []u8
    for i in 0 ..< subtable_count {
        record: int = 4 + 8 * i
        offset: int = fontU32(cmap, record + 4)
        if offset + 2 > len(cmap) { continue }
        subtable: []u8 = cmap[offset:]
        switch fontU16(subtable, 0) {
        case 0, 4, 6, 12, 13:
        case:
            continue
        }
        switch fontU16(cmap, record) {
        case PLATFORM_UNICODE:
            chosen = subtable
        case PLATFORM_MICROSOFT:
            switch fontU16(cmap, record + 2) {
            case MICROSOFT_UNICODE_BMP, MICROSOFT_UNICODE_FULL:
                chosen = subtable
            case MICROSOFT_SYMBOL:
                symbol = subtable
            }
        }
    }
    return chosen if len(chosen) > 0 else symbol
}

// ---------------------------------------------------------------- glyf

// Where the points of an outline go: the caller's curves in em units
@(private = "file")
FontSink :: struct {
    out:      []LabelCurve,
    count:    int,
    ok:       bool,         // false as soon as a curve did not fit
    scale:    f32,          // font units to em
    start:    Vec2,         // the first point of the open contour, to close it
    pen:      Vec2,
    // the placements of the composites the glyph is a part of, the outermost first
    matrices: [FONT_COMPOSITE_DEPTH + 1][6]f32,
    depth:    int,
}

// A point in em units. A part of a composite is moved by every composite above it and cut to whole font units after each, as a list of 16 bit
// points gives it (stb_truetype's curves to the last bit)
@(private = "file")
fontSinkPoint :: proc "contextless" (sink: ^FontSink, x: int, y: int) -> Vec2 {
    px: int = int(i16(x))
    py: int = int(i16(y))
    for level := sink.depth - 1; level >= 0; level -= 1 {
        m: [6]f32 = sink.matrices[level]
        fx: f32 = f32(px)
        fy: f32 = f32(py)
        px = int(i16(i32(m[0] * fx + m[2] * fy + m[4])))
        py = int(i16(i32(m[1] * fx + m[3] * fy + m[5])))
    }
    return Vec2{f32(px), f32(py)} * sink.scale
}

@(private = "file")
fontSinkAdd :: proc "contextless" (sink: ^FontSink, curve: LabelCurve) {
    if sink.count >= len(sink.out) {
        sink.ok = false
        return
    }
    sink.out[sink.count] = curve
    sink.count += 1
}

// A contour that did not come back to its first point is closed with a line
@(private = "file")
fontSinkClose :: proc "contextless" (sink: ^FontSink) {
    if sink.pen == sink.start { return }
    fontSinkAdd(sink, {sink.pen, (sink.pen + sink.start) * 0.5, sink.start})
}

@(private = "file")
fontSinkMove :: proc "contextless" (sink: ^FontSink, x: int, y: int) {
    fontSinkClose(sink)
    sink.start = fontSinkPoint(sink, x, y)
    sink.pen = sink.start
}

@(private = "file")
fontSinkLine :: proc "contextless" (sink: ^FontSink, x: int, y: int) {
    point: Vec2 = fontSinkPoint(sink, x, y)
    fontSinkAdd(sink, {sink.pen, (sink.pen + point) * 0.5, point})
    sink.pen = point
}

@(private = "file")
fontSinkQuadratic :: proc "contextless" (sink: ^FontSink, x: int, y: int, cx: int, cy: int) {
    point: Vec2 = fontSinkPoint(sink, x, y)
    fontSinkAdd(sink, {sink.pen, fontSinkPoint(sink, cx, cy), point})
    sink.pen = point
}

// The bytes of a glyph in the glyf table (a header with the contour count and the box, then the outline), empty for a glyph without one
@(private = "file")
fontGlyphData :: proc "contextless" (font: ^LabelFont, glyph: int) -> []u8 {
    if glyph < 0 || glyph >= font.glyph_count { return nil }
    start, end: int
    if font.loca_long {
        if glyph >= len(font.loca) / 4 - 1 { return nil }
        start = fontU32(font.loca, glyph * 4)
        end = fontU32(font.loca, glyph * 4 + 4)
    } else {
        if glyph >= len(font.loca) / 2 - 1 { return nil }
        start = fontU16(font.loca, glyph * 2) * 2
        end = fontU16(font.loca, glyph * 2 + 2) * 2
    }
    if end <= start || end > len(font.glyf) { return nil }
    return font.glyf[start:end]
}

// The points of a simple glyph: the flags, the x steps and the y steps are three runs one after the other, each walked from its own place
@(private = "file")
FontPoints :: struct {
    flags:  []u8,
    xs:     []u8,
    ys:     []u8,
    flag:   u8,
    repeat: u8,             // how many more points have the same flag
    x:      int,
    y:      int,
}

@(private = "file")
fontPointsFlag :: #force_inline proc "contextless" (points: ^FontPoints) {
    if points.repeat == 0 {
        points.flag = u8(fontU8(points.flags, 0))
        points.flags = fontSkip(points.flags, 1)
        if points.flag & 8 != 0 {
            points.repeat = u8(fontU8(points.flags, 0))
            points.flags = fontSkip(points.flags, 1)
        }
    } else {
        points.repeat -= 1
    }
}

// The next point and whether it is on the curve
@(private = "file")
fontPointsNext :: proc "contextless" (points: ^FontPoints) -> (x: int, y: int, on: bool) {
    fontPointsFlag(points)
    flag: u8 = points.flag
    if flag & 2 != 0 {
        step: int = fontU8(points.xs, 0)
        points.xs = fontSkip(points.xs, 1)
        points.x += step if flag & 16 != 0 else -step
    } else if flag & 16 == 0 {
        points.x += fontI16(points.xs, 0)
        points.xs = fontSkip(points.xs, 2)
    }
    if flag & 4 != 0 {
        step: int = fontU8(points.ys, 0)
        points.ys = fontSkip(points.ys, 1)
        points.y += step if flag & 32 != 0 else -step
    } else if flag & 32 == 0 {
        points.y += fontI16(points.ys, 0)
        points.ys = fontSkip(points.ys, 2)
    }
    return int(i16(points.x)), int(i16(points.y)), flag & 1 != 0
}

// Where the three runs start: the flags say how long they are themselves and how many bytes every x step takes
@(private = "file")
fontPointsInit :: proc "contextless" (data: []u8, point_count: int) -> (points: FontPoints) {
    walk: FontPoints = {flags = data}
    x_bytes: int
    for _ in 0 ..< point_count {
        fontPointsFlag(&walk)
        if walk.flag & 2 != 0 {
            x_bytes += 1
        } else if walk.flag & 16 == 0 {
            x_bytes += 2
        }
    }
    points.flags = data
    points.xs = walk.flags
    points.ys = fontSkip(walk.flags, x_bytes)
    return
}

// The end of a contour: back to its first point, through the control points still open
@(private = "file")
fontCloseContour :: proc "contextless" (sink: ^FontSink, was_off: bool, start_off: bool, sx: int, sy: int, scx: int, scy: int, cx: int, cy: int) {
    if start_off {
        if was_off { fontSinkQuadratic(sink, (cx + scx) >> 1, (cy + scy) >> 1, cx, cy) }
        fontSinkQuadratic(sink, sx, sy, scx, scy)
    } else if was_off {
        fontSinkQuadratic(sink, sx, sy, cx, cy)
    } else {
        fontSinkLine(sink, sx, sy)
    }
}

// The outline of a glyph into the sink. False for a broken outline (the sink is then as it was).
@(private = "file")
fontGlyphOutline :: proc "contextless" (font: ^LabelFont, glyph: int, sink: ^FontSink, depth: int) -> bool {
    if depth > FONT_COMPOSITE_DEPTH { return true }
    data: []u8 = fontGlyphData(font, glyph)
    if len(data) == 0 { return true }
    contour_count: int = fontI16(data, 0)
    if contour_count > 0 {
        saved_count: int = sink.count
        ends: []u8 = fontSkip(data, 10)
        instructions: int = fontU16(data, 10 + contour_count * 2)
        point_count: int = 1 + fontU16(ends, contour_count * 2 - 2)
        points: FontPoints = fontPointsInit(fontSkip(data, 10 + contour_count * 2 + 2 + instructions), point_count)

        contour: int
        next_move: int
        was_off, start_off: bool
        cx, cy, sx, sy, scx, scy: int
        for i := 0; i < point_count; i += 1 {
            x, y, on := fontPointsNext(&points)
            if next_move == i {
                if contour >= contour_count {
                    sink.count = saved_count            // more points than the contours have: not a glyph
                    return false
                }
                if i != 0 { fontCloseContour(sink, was_off, start_off, sx, sy, scx, scy, cx, cy) }
                // a contour may start between two points of the curve: the start is then the middle to the next control point, or the next point
                start_off = !on && i < fontU16(ends, contour * 2)
                if start_off {
                    scx, scy = x, y
                    ahead: FontPoints = points
                    next_x, next_y, next_on := fontPointsNext(&ahead)
                    if !next_on {
                        sx, sy = (x + next_x) >> 1, (y + next_y) >> 1
                    } else {
                        sx, sy = next_x, next_y
                        points = ahead
                        i += 1
                    }
                } else {
                    sx, sy = x, y
                }
                fontSinkMove(sink, sx, sy)
                was_off = false
                next_move = 1 + fontU16(ends, contour * 2)
                contour += 1
            } else if !on {
                // two control points in a row have a point of the curve in their middle
                if was_off { fontSinkQuadratic(sink, (cx + x) >> 1, (cy + y) >> 1, cx, cy) }
                cx, cy = x, y
                was_off = true
            } else {
                if was_off {
                    fontSinkQuadratic(sink, x, y, cx, cy)
                } else {
                    fontSinkLine(sink, x, y)
                }
                was_off = false
            }
        }
        fontCloseContour(sink, was_off, start_off, sx, sy, scx, scy, cx, cy)
    } else if contour_count < 0 {
        // a composite: other glyphs, each with a placement
        parts: []u8 = fontSkip(data, 10)
        for more := true; more; {
            m: [6]f32 = {1, 0, 0, 1, 0, 0}
            flags: int = fontU16(parts, 0)
            part: int = fontU16(parts, 2)
            parts = fontSkip(parts, 4)
            if flags & 2 != 0 {
                if flags & 1 != 0 {
                    m[4] = f32(fontI16(parts, 0))
                    m[5] = f32(fontI16(parts, 2))
                    parts = fontSkip(parts, 4)
                } else {
                    m[4] = f32(i8(fontU8(parts, 0)))
                    m[5] = f32(i8(fontU8(parts, 1)))
                    parts = fontSkip(parts, 2)
                }
            } else {
                parts = fontSkip(parts, 4 if flags & 1 != 0 else 2)        // placed by matching points: not done, the part stays where it is
            }
            if flags & (1 << 3) != 0 {
                m[0] = f32(fontI16(parts, 0)) / 16384
                m[3] = m[0]
                parts = fontSkip(parts, 2)
            } else if flags & (1 << 6) != 0 {
                m[0] = f32(fontI16(parts, 0)) / 16384
                m[3] = f32(fontI16(parts, 2)) / 16384
                parts = fontSkip(parts, 4)
            } else if flags & (1 << 7) != 0 {
                m[0] = f32(fontI16(parts, 0)) / 16384
                m[1] = f32(fontI16(parts, 2)) / 16384
                m[2] = f32(fontI16(parts, 4)) / 16384
                m[3] = f32(fontI16(parts, 6)) / 16384
                parts = fontSkip(parts, 8)
            }
            // the scale of the part also scales its offset only when the font asks for it (the Apple way), not by default
            if flags & (1 << 11) != 0 && flags & (1 << 12) == 0 {
                m[4] *= math.sqrt(m[0] * m[0] + m[1] * m[1])
                m[5] *= math.sqrt(m[2] * m[2] + m[3] * m[3])
            }
            // this composite's placement is the innermost for its part: the last in the list, the first a point goes through
            if sink.depth < len(sink.matrices) {
                sink.matrices[sink.depth] = m
                sink.depth += 1
                fontGlyphOutline(font, part, sink, depth + 1)
                sink.depth -= 1
            }
            more = flags & (1 << 5) != 0
        }
    }
    return true
}

// ---------------------------------------------------------------- coverage

@(private = "file")
fontCurveAt :: proc "contextless" (curve: LabelCurve, t: f32) -> Vec2 {
    a: Vec2 = curve.p0 + (curve.p1 - curve.p0) * t
    b: Vec2 = curve.p1 + (curve.p2 - curve.p1) * t
    return a + (b - a) * t
}

// The parameter where a curve has no more slope along an axis (0: x, 1: y), in (0, 1), or -1 when it does not turn
@(private = "file")
fontCurveTurn :: proc "contextless" (curve: LabelCurve, axis: int) -> f32 {
    a: f32 = curve.p0[axis] - 2 * curve.p1[axis] + curve.p2[axis]
    if abs(a) < 1e-9 { return -1 }
    t: f32 = (curve.p0[axis] - curve.p1[axis]) / a
    return t if t > 1e-5 && t < 1 - 1e-5 else -1
}

// The pieces of a curve cut where it turns along x or y (1 to 3), written to `out` when it is given; a piece crosses a scanline or a column at
// most once, which is what the sweep below counts on
@(private = "file")
fontCurveCuts :: proc "contextless" (curve: LabelCurve, out: ^[3]LabelCurve) -> int {
    cuts: [4]f32
    count: int = 1
    tx: f32 = fontCurveTurn(curve, 0)
    ty: f32 = fontCurveTurn(curve, 1)
    if tx > 0 && ty > 0 {
        cuts[1], cuts[2] = min(tx, ty), max(tx, ty)
        count = 2 if abs(tx - ty) < 1e-5 else 3
    } else if tx > 0 || ty > 0 {
        cuts[1] = max(tx, ty)
        count = 2
    }
    cuts[count] = 1
    if out == nil { return count }
    if count == 1 {
        out[0] = curve
        return 1
    }
    for i in 0 ..< count {
        // the piece's control point is where the tangents at both ends meet
        t0, t1: f32 = cuts[i], cuts[i + 1]
        start: Vec2 = fontCurveAt(curve, t0)
        tangent: Vec2 = (curve.p1 - curve.p0) * (1 - t0) + (curve.p2 - curve.p1) * t0
        out[i] = {start, start + tangent * (t1 - t0), fontCurveAt(curve, t1)}
    }
    return count
}

// The parameter where one coordinate of a monotonic curve is `target` (clamped to the ends when the target is outside what the curve covers)
@(private = "file")
fontMonotonicRoot :: proc "contextless" (c0: f32, c1: f32, c2: f32, target: f32) -> f32 {
    low: f32 = min(c0, c2)
    high: f32 = max(c0, c2)
    if target <= low { return 0 if c0 <= c2 else 1 }
    if target >= high { return 1 if c0 <= c2 else 0 }
    a: f32 = c0 - 2 * c1 + c2
    b: f32 = 2 * (c1 - c0)
    c: f32 = c0 - target
    if abs(a) < 1e-7 { return clamp(-c / b, 0, 1) }
    root: f32 = math.sqrt(max(b * b - 4 * a * c, 0))
    t1: f32 = (-b + root) / (2 * a)
    t2: f32 = (-b - root) / (2 * a)
    // one of them is in [0, 1] (the curve is monotonic): the one that is, or the nearer
    if t1 >= -1e-4 && t1 <= 1 + 1e-4 { return clamp(t1, 0, 1) }
    if t2 >= -1e-4 && t2 <= 1 + 1e-4 { return clamp(t2, 0, 1) }
    return clamp(t1 if abs(t1 - 0.5) < abs(t2 - 0.5) else t2, 0, 1)
}

// The signed area a monotonic curve sweeps to the right inside the window [low, high] (positive when the curve goes up): cut where it crosses
// the window, the part left of it is a rectangle, the part inside a trapezoid sum, the part right of it counts nothing
@(private = "file")
fontSweepArea :: proc "contextless" (curve: LabelCurve, low: Vec2, high: Vec2) -> f32 {
    y_first: f32 = curve.p0.y
    y_last: f32 = curve.p2.y
    if y_first == y_last { return 0 }
    if max(y_first, y_last) <= low.y || min(y_first, y_last) >= high.y { return 0 }
    width: f32 = high.x - low.x
    up: bool = y_last > y_first
    t_low: f32 = fontMonotonicRoot(curve.p0.y, curve.p1.y, curve.p2.y, low.y)
    t_high: f32 = fontMonotonicRoot(curve.p0.y, curve.p1.y, curve.p2.y, high.y)
    start: f32 = t_low if up else t_high
    end: f32 = t_high if up else t_low
    if end <= start { return 0 }
    marks: [4]f32 = {
        start,
        clamp(fontMonotonicRoot(curve.p0.x, curve.p1.x, curve.p2.x, low.x), start, end),
        clamp(fontMonotonicRoot(curve.p0.x, curve.p1.x, curve.p2.x, high.x), start, end),
        end,
    }
    if marks[1] > marks[2] { marks[1], marks[2] = marks[2], marks[1] }
    area: f32
    for i in 0 ..< 3 {
        t0, t1: f32 = marks[i], marks[i + 1]
        if t1 <= t0 { continue }
        a: Vec2 = fontCurveAt(curve, t0)
        b: Vec2 = fontCurveAt(curve, t1)
        middle: Vec2 = fontCurveAt(curve, (t0 + t1) * 0.5)
        if middle.x <= low.x {
            area += (b.y - a.y) * width
        } else if middle.x < high.x {
            previous: Vec2 = a
            for step in 1 ..= FONT_SWEEP_STEPS {
                current: Vec2 = fontCurveAt(curve, t0 + (t1 - t0) * f32(step) / FONT_SWEEP_STEPS) if step < FONT_SWEEP_STEPS else b
                area += ((high.x - previous.x) + (high.x - current.x)) * 0.5 * (current.y - previous.y)
                previous = current
            }
        }
    }
    return area
}
