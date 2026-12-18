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
