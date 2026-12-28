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
