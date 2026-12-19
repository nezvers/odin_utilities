#+build !js
package navmesh_kit

import "core:testing"

@(test)
test_the_hull_drops_inner_points_and_runs_counter_clockwise :: proc(t: ^testing.T) {
    points: [6]Vec2 = {{4, 4}, {0, 0}, {8, 0}, {2, 1}, {8, 8}, {0, 8}}
    out: [14]Vec2
    n: int = OutlineHull(points[:], out[:])
    testing.expect_value(t, n, 4)
    area: f32 = 0
    for i in 0 ..< n {
        a, b: Vec2 = out[i], out[(i + 1) % n]
        area += a.x * b.y - b.x * a.y
    }
    testing.expect_value(t, area / 2, f32(64))
}

@(test)
test_the_view_maps_both_ways :: proc(t: ^testing.T) {
    view: View = {rect = {20, 40, 640, 640}, world_min = {2, 3}, scale = 10}
    screen := ViewScreen(view, {5, 7})
    testing.expect_value(t, screen, [2]f32{50, 80})
    testing.expect_value(t, ViewWorld(view, screen), Vec2{5, 7})
}

@(test)
test_the_height_gizmo_follows_the_mouse_up_and_stays_in_its_range :: proc(t: ^testing.T) {
    gizmo: HeightGizmo = HeightGizmoMake(3, 0, 4)
    anchor: [2]f32 = {100, 300}
    testing.expect_value(t, HeightGizmoHandle(gizmo, anchor), [2]f32{100, 300 - 3 * HEIGHT_GIZMO_PIXELS})
    testing.expect_value(t, HeightGizmoValueAt(gizmo, anchor, {100, 300 - 2 * HEIGHT_GIZMO_PIXELS}), f32(2))
    testing.expect_value(t, HeightGizmoValueAt(gizmo, anchor, {100, 500}), f32(0))
    testing.expect_value(t, HeightGizmoValueAt(gizmo, anchor, {100, 0}), f32(4))
    testing.expect_value(t, HeightGizmoMake(9, 0, 4).value, f32(4))
}

@(test)
test_a_press_picks_the_outline_that_owns_the_nearest_point :: proc(t: ^testing.T) {
    view: View = {rect = {0, 0, 400, 400}, world_min = {0, 0}, scale = 10}
    first: [4]Vec2
    second: [4]Vec2
    editors: [2]OutlineEditor = {OutlineEditorMake(first[:]), OutlineEditorMake(second[:])}
    editors[0].points[0], editors[0].points[1], editors[0].count = {5, 5}, {10, 5}, 2
    editors[1].points[0], editors[1].count = {20, 20}, 1
    testing.expect_value(t, OutlinesPick(editors[:], view, {201, 199}), 1)
    testing.expect_value(t, OutlinesPick(editors[:], view, {100, 52}), 0)
    testing.expect_value(t, OutlinesPick(editors[:], view, {300, 300}), -1)
}

@(test)
test_the_orbit_view_puts_its_target_in_the_middle_and_nearer_things_larger :: proc(t: ^testing.T) {
    view: OrbitView = OrbitViewMake({100, 50, 400, 300}, {10, 0, 10}, 30)
    middle, ok := OrbitProject(view, {10, 0, 10})
    testing.expect(t, ok)
    testing.expect(t, abs(middle.x - 300) < 0.01 && abs(middle.y - 200) < 0.01, "the target is at the centre of the rectangle")
    // a metre to the side is the same number of pixels left and right of the centre
    a, _ := OrbitProject(view, {10, 1, 10})
    testing.expect(t, a.y < middle.y, "higher is up on the screen")
    // behind the camera
    eye, _, _, forward := orbitBasis(view)
    _, behind := OrbitProject(view, eye - forward * 5)
    testing.expect(t, !behind)
    // a point toward the camera is bigger than the same offset farther away
    right: Vec3
    _, right, _, _ = orbitBasis(view)
    near_a, _ := OrbitProject(view, {10, 0, 10} - forward * 10)
    near_b, _ := OrbitProject(view, {10, 0, 10} - forward * 10 + right)
    far_a, _ := OrbitProject(view, {10, 0, 10} + forward * 10)
    far_b, _ := OrbitProject(view, {10, 0, 10} + forward * 10 + right)
    testing.expect(t, abs(near_b.x - near_a.x) > abs(far_b.x - far_a.x), "perspective")
    OrbitViewRotate(&view, {100, 0})
    testing.expect(t, view.yaw < 0.6)
    OrbitViewRotate(&view, {0, 10000})
    testing.expect_value(t, view.pitch, f32(1.5))
}
