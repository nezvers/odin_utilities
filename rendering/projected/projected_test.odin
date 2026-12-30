#+build !js
package render_projected

import "core:testing"
import rcam "../camera"

// a camera 10 in front of the origin, looking at it, on a 800 x 600 screen
@(private)
testList :: proc(tris: []Tri, lines: []Segment, dots: []Dot, labels: []Label, sort: []u32) -> List {
    list: List
    ListInit(&list, tris, lines, dots, labels, sort)
    camera: rcam.Camera = {yaw = 0, pitch = 0, distance = 10, fov = 1.0}
    Begin(&list, ViewFromCamera(camera, {800, 600}))
    return list
}

@(test)
TriangleFacingTest :: proc(t: ^testing.T) {
    tris: [16]Tri
    sort: [48]u32
    list := testList(tris[:], nil, nil, nil, sort[:])
    // yaw 0: the eye is on +z, so a counter clockwise triangle in the z = 0 plane faces it
    TriangleSolid(&list, {-1, -1, 0}, {1, -1, 0}, {0, 1, 0}, {1, 1, 1, 1})
    testing.expect_value(t, list.tri_count, 1)
    testing.expect(t, abs(list.tris[0].depth - 10) < 0.1)
    // turned away: dropped, unless two sided
    TriangleSolid(&list, {-1, -1, 0}, {0, 1, 0}, {1, -1, 0}, {1, 1, 1, 1})
    testing.expect_value(t, list.tri_count, 1)
    TriangleSolid(&list, {-1, -1, 0}, {0, 1, 0}, {1, -1, 0}, {1, 1, 1, 1}, true)
    testing.expect_value(t, list.tri_count, 2)
}

@(test)
NearPlaneTest :: proc(t: ^testing.T) {
    tris: [16]Tri
    sort: [48]u32
    list := testList(tris[:], nil, nil, nil, sort[:])
    // entirely behind the eye (the eye is at z = 10): nothing
    TriangleSolid(&list, {-1, -1, 20}, {1, -1, 20}, {0, 1, 20}, {1, 1, 1, 1}, true)
    testing.expect_value(t, list.tri_count, 0)
    // one corner behind the eye: the visible part is cut into a quad of two triangles
    TriangleSolid(&list, {-1, -1, 0}, {1, -1, 0}, {0, 1, 30}, {1, 1, 1, 1}, true)
    testing.expect(t, list.tri_count >= 1)
    for i in 0 ..< list.tri_count { testing.expect(t, list.tris[i].depth >= list.view.near - 1e-3) }
}

@(test)
SortAndDropTest :: proc(t: ^testing.T) {
    tris: [2]Tri
    sort: [6]u32
    list := testList(tris[:], nil, nil, nil, sort[:])
    // a near triangle first, a far one second: the sort puts the far one first
    TriangleSolid(&list, {-0.1, -0.1, 5}, {0.1, -0.1, 5}, {0, 0.1, 5}, {1, 0, 0, 1})
    TriangleSolid(&list, {-0.1, -0.1, -50}, {0.1, -0.1, -50}, {0, 0.1, -50}, {0, 1, 0, 1})
    testing.expect_value(t, list.tri_count, 2)
    Sort(&list)
    testing.expect_value(t, list.order[0], 1)
    testing.expect_value(t, list.order[1], 0)
    // the storage is full: counted, not grown
    TriangleSolid(&list, {-0.1, -0.1, 5}, {0.1, -0.1, 5}, {0, 0.1, 5}, {1, 0, 0, 1})
    testing.expect_value(t, list.tri_count, 2)
    testing.expect_value(t, list.dropped, 1)
}

@(test)
OverlayTest :: proc(t: ^testing.T) {
    lines: [4]Segment
    dots: [2]Dot
    labels: [2]Label
    list := testList(nil, lines[:], dots[:], labels[:], nil)
    Line(&list, {-1, 0, 0}, {1, 0, 0}, {1, 1, 1, 1})
    testing.expect_value(t, list.line_count, 1)
    // a line from in front of the eye to behind it is cut, a line behind is dropped
    Line(&list, {0, 0, 0}, {0, 0, 40}, {1, 1, 1, 1})
    Line(&list, {0, 0, 30}, {0, 0, 40}, {1, 1, 1, 1})
    testing.expect_value(t, list.line_count, 2)
    Point(&list, {0, 0, 0}, 4, {1, 1, 1, 1})
    testing.expect_value(t, list.dot_count, 1)
    testing.expect(t, abs(list.dots[0].position.x - 400) < 1e-2)
    Text3D(&list, {0, 0, 0}, {1, 1, 1, 1}, "n=%d", 7)
    testing.expect_value(t, string(list.labels[0].text[:list.labels[0].length]), "n=7")
    // a disabled list ignores everything
    ListDisable(&list)
    Line(&list, {-1, 0, 0}, {1, 0, 0}, {1, 1, 1, 1})
    testing.expect_value(t, list.line_count, 2)
}

@(test)
test_a_list_with_overlays_keeps_lines_and_points_in_world_space :: proc(t: ^testing.T) {
    tris: [8]Tri
    lines: [4]Segment
    dots: [4]Dot
    labels: [2]Label
    sort: [24]u32
    overlays: [4]Overlay
    list: List = testList(tris[:], lines[:], dots[:], labels[:], sort[:])
    ListOverlays(&list, overlays[:], true)
    Line(&list, {-1, 0, 0}, {1, 0, 0}, {1, 0.5, 0, 0.5})
    Point(&list, {0, 1, 0}, 6, {0, 0, 1, 1})
    LineEx(&list, {0, 0, 0}, {0, 0, 1}, {1, 1, 1, 1}, 0.1, .World, .Dashed)
    testing.expect_value(t, list.line_count, 0)
    testing.expect_value(t, list.dot_count, 0)
    testing.expect_value(t, list.overlay_count, 3)
    // the colour premultiplied, a line hides and a point dims by default, a point says so in b.w
    testing.expect_value(t, overlays[0].color, [4]f32{0.5, 0.25, 0, 0.5})
    testing.expect_value(t, overlays[0].flags, [4]f32{f32(OverlayUnit.Pixels), f32(OverlayOcclusion.Hide), 0, 0})
    testing.expect_value(t, overlays[1].a, [4]f32{0, 1, 0, 6})
    testing.expect_value(t, overlays[1].b.w, 1)
    testing.expect_value(t, overlays[1].flags.y, f32(OverlayOcclusion.Dim))
    testing.expect_value(t, overlays[2].flags, [4]f32{f32(OverlayUnit.World), f32(OverlayOcclusion.Dashed), 0, 0})
    // full storage is counted as dropped; switched off, the same calls project on the screen again
    for _ in 0 ..< 2 { Point(&list, {}, 1, {1, 1, 1, 1}) }
    testing.expect_value(t, list.dropped, 1)
    ListOverlays(&list, nil, false)
    Begin(&list, list.view)
    Line(&list, {-1, 0, 0}, {1, 0, 0}, {1, 1, 1, 1})
    testing.expect_value(t, list.line_count, 1)
    testing.expect_value(t, list.overlay_count, 0)
}

@(private = "file")
TEST_FONT :: #load("../../assets/fonts/FiraCode-Regular.ttf")
@(private = "file")
test_text_pixels: [TEXT_ATLAS_SIZE * TEXT_ATLAS_SIZE * 4]u8

// The atlas holds the coverage in red and the distance to the outline in green (TEXT_SDF_ON_EDGE on the edge, more inside); a label keeps its
// anchor and becomes one quad per visible glyph on whole pixels, the space only moves the pen, what the atlas lacks draws as '?'
@(test)
test_labels_become_glyph_quads_from_a_coverage_and_distance_atlas :: proc(t: ^testing.T) {
    atlas: TextAtlas
    pixels: []u8 = test_text_pixels[:]
    testing.expect(t, TextAtlasBake(&atlas, TEST_FONT, 40, pixels))
    // 40 pixels: at the label size a stem is under a pixel wide and no texel is wholly inside it
    box: TextGlyphBox = atlas.glyphs['I' - TEXT_FIRST_CHAR]
    testing.expect(t, box.x1 > box.x0 && box.y1 > box.y0 && box.advance > 0)
    testing.expect(t, box.y0 >= -TEXT_SDF_PADDING && box.y1 <= 40 + TEXT_SDF_PADDING, "the cell sits in the line box with its padding")
    space: TextGlyphBox = atlas.glyphs[' ' - TEXT_FIRST_CHAR]
    testing.expect(t, space.x1 == space.x0 && space.advance > 0)
    // the middle of the cell of 'I' is on its stem: covered and inside; its corner is in the padding: empty and outside
    texel :: proc(pixels: []u8, box: TextGlyphBox, fx, fy: f32) -> (cov: u8, dist: u8) {
        x: int = int(box.u0 * TEXT_ATLAS_SIZE + (box.x1 - box.x0) * fx)
        y: int = int(box.v0 * TEXT_ATLAS_SIZE + (box.y1 - box.y0) * fy)
        return pixels[(y * TEXT_ATLAS_SIZE + x) * 4], pixels[(y * TEXT_ATLAS_SIZE + x) * 4 + 1]
    }
    cov, dist := texel(pixels, box, 0.5, 0.5)
    testing.expect(t, cov > 200 && dist > TEXT_SDF_ON_EDGE, "inside the stem")
    cov, dist = texel(pixels, box, 0, 0)
    testing.expect(t, cov == 0 && dist < TEXT_SDF_ON_EDGE - 32, "a pixel and more outside")

    tris: [8]Tri
    lines: [2]Segment
    dots: [2]Dot
    labels: [2]Label
    sort: [24]u32
    list: List = testList(tris[:], lines[:], dots[:], labels[:], sort[:])
    ListText(&list, true)
    testing.expect(t, list.text_gpu)
    Text3D(&list, {1, 2, 3}, {1, 0.5, 0, 1}, "I I\x7f")
    testing.expect_value(t, labels[0].anchor, Vec3{1, 2, 3})
    glyphs: [8]TextGlyph
    count: int = TextGlyphs(&list, &atlas, glyphs[:])
    testing.expect_value(t, count, 3)
    testing.expect_value(t, glyphs[0].anchor, [4]f32{1, 2, 3, 0})
    testing.expect_value(t, glyphs[0].color, [4]f32{1, 128.0 / 255, 0, 1})
    testing.expect_value(t, glyphs[0].rect.x, box.x0)
    testing.expect(t, glyphs[1].rect.x > glyphs[0].rect.x + box.advance, "the second I comes after the space")
    question: TextGlyphBox = atlas.glyphs['?' - TEXT_FIRST_CHAR]
    testing.expect_value(t, glyphs[2].uv, [4]f32{question.u0, question.v0, question.u1, question.v1})
    for g in glyphs[:count] { testing.expect_value(t, g.rect.x, f32(int(g.rect.x))) }
    // no room: what fits is laid out, the rest counted as dropped
    testing.expect_value(t, TextGlyphs(&list, &atlas, glyphs[:2]), 2)
    testing.expect_value(t, list.dropped, 1)
}

// DrawArrowEx of the Box3D samples: the shaft and two head strokes back from the tip, `head_fraction` of the shaft long and half that apart,
// in the plane of b3Perp; every stroke carries the arrow's thickness, unit and occlusion
@(test)
test_an_arrow_has_the_official_two_stroke_head :: proc(t: ^testing.T) {
    tris: [8]Tri
    lines: [4]Segment
    dots: [4]Dot
    labels: [2]Label
    sort: [24]u32
    overlays: [8]Overlay
    list: List = testList(tris[:], lines[:], dots[:], labels[:], sort[:])
    ListOverlays(&list, overlays[:], true)
    ArrowEx(&list, {0, 0, 0}, {2, 0, 0}, {1, 1, 1, 1}, 3, .Pixels, .Dim, 0.25)
    testing.expect_value(t, list.overlay_count, 3)
    // the shaft runs along x, so the side is b3Perp's (y, -x, 0): -y
    testing.expect_value(t, overlays[1].a.xyz, [3]f32{2, 0, 0})
    testing.expect_value(t, overlays[1].b.xyz, [3]f32{1.5, -0.25, 0})
    testing.expect_value(t, overlays[2].b.xyz, [3]f32{1.5, 0.25, 0})
    for o in overlays[:3] {
        testing.expect_value(t, o.a.w, 3)
        testing.expect_value(t, o.flags, [4]f32{f32(OverlayUnit.Pixels), f32(OverlayOcclusion.Dim), 0, 0})
    }
    testing.expect_value(t, ArrowSide({0, 1, 0}), [3]f32{0, 0, -1})
    Cross(&list, {}, 1, {1, 1, 1, 1})
    testing.expect_value(t, list.overlay_count, 6)
    testing.expect_value(t, overlays[5].a.w, LINE_THICKNESS)
}

// Without overlays a size in world units becomes pixels at its depth: the camera is 10 away, so a unit is focal / 10 pixels there
@(test)
test_world_unit_sizes_turn_into_pixels_on_the_screen :: proc(t: ^testing.T) {
    tris: [8]Tri
    lines: [4]Segment
    dots: [4]Dot
    labels: [2]Label
    sort: [24]u32
    list: List = testList(tris[:], lines[:], dots[:], labels[:], sort[:])
    LineEx(&list, {-1, 0, 0}, {1, 0, 0}, {1, 1, 1, 1}, 0.5, .World, .Hide)
    LineEx(&list, {-1, 0, 0}, {1, 0, 0}, {1, 1, 1, 1}, 3, .Pixels, .Hide)
    PointEx(&list, {0, 0, 0}, 0.2, {1, 1, 1, 1}, .World, .Dim)
    testing.expect_value(t, list.line_count, 2)
    pixels_per_unit: f32 = list.view.focal / 10
    testing.expect(t, abs(lines[0].thickness - 0.5 * pixels_per_unit) < 1e-3, "a world thickness is pixels at the line's depth")
    testing.expect_value(t, lines[1].thickness, 3)
    testing.expect(t, abs(dots[0].size - 0.2 * pixels_per_unit) < 1e-3, "a world size is pixels at the point's depth")
}

// The label font reader: bytes that are not a TrueType font are refused, a glyph comes out as curves that each go one way along x and y (what
// the coverage sweep counts on), and the middle of a stem drawn large is fully covered while a ring's hole stays empty
@(test)
test_label_font_reads_monotonic_curves_and_covers_exactly :: proc(t: ^testing.T) {
    font: LabelFont
    garbage: [64]u8
    testing.expect(t, !labelFontInit(&font, garbage[:]))
    whole: []u8 = TEST_FONT
    testing.expect(t, !labelFontInit(&font, whole[:200]), "a cut file has no tables")
    testing.expect(t, labelFontInit(&font, TEST_FONT))
    testing.expect(t, font.ascent > 0 && font.descent < 0)
    curves: [512]LabelCurve
    for character in ([]rune{'O', 'S', '@'}) {
        count, ok := labelFontGlyphCurves(&font, labelFontGlyph(&font, character), curves[:])
        testing.expect(t, ok && count > 4, "the glyph has an outline")
        for curve in curves[:count] {
            for axis in 0 ..< 2 {
                low: f32 = min(curve.p0[axis], curve.p2[axis]) - 1e-4
                high: f32 = max(curve.p0[axis], curve.p2[axis]) + 1e-4
                testing.expect(t, curve.p1[axis] >= low && curve.p1[axis] <= high, "a piece turns inside its span")
            }
        }
    }
    _, tiny_ok := labelFontGlyphCurves(&font, labelFontGlyph(&font, 'S'), curves[:2])
    testing.expect(t, !tiny_ok, "too little room is said, not overrun")

    // 'I' and 'O' at 100 pixels per em: the middle of the 'I' stem is ink, the middle of the 'O' is its hole
    SIZE :: 100
    bitmap: [SIZE * SIZE]u8
    for character in ([]rune{'I', 'O'}) {
        glyph: int = labelFontGlyph(&font, character)
        low, high, has_box := labelFontGlyphBox(&font, glyph)
        testing.expect(t, has_box)
        count, _ := labelFontGlyphCurves(&font, glyph, curves[:])
        // the em origin so that the glyph box starts at pixel 0 (y down on the bitmap)
        labelCurvesRasterize(curves[:count], SIZE, {-low.x * SIZE, high.y * SIZE}, bitmap[:], SIZE, SIZE)
        middle_x: int = int((high.x - low.x) * SIZE * 0.5)
        middle_y: int = int((high.y - low.y) * SIZE * 0.5)
        middle: u8 = bitmap[middle_y * SIZE + middle_x]
        if character == 'I' {
            testing.expect_value(t, middle, 255)
        } else {
            testing.expect_value(t, middle, 0)
        }
        testing.expect_value(t, bitmap[SIZE * SIZE - 1], 0)         // outside the box
    }
    space: int = labelFontGlyph(&font, ' ')
    _, _, space_box := labelFontGlyphBox(&font, space)
    testing.expect(t, !space_box && labelFontAdvance(&font, space) > 0, "a space only moves the pen")
}
