#+build !js
package splats

import "core:testing"

@(test)
objects_give_the_distance_along_the_view :: proc(t: ^testing.T) {
    view: View = ViewMake({0, 0, 10}, {0, 0, 0}, {0, 1, 0}, 64, 36, 60)
    spheres: [1]Sphere = {{{0, 0, 0}, 2, {200, 40, 40}}}
    color: [64 * 36 * 4]u8
    depth: [64 * 36]f32
    ObjectsRender(view, {spheres = spheres[:], floor = true, floor_y = -3}, 64, 36, {5, 6, 7}, color[:], depth[:])
    // the middle of the picture looks straight at the sphere: its near side is 10 - 2 away; the corner sees the floor
    middle: int = 18 * 64 + 32
    testing.expect(t, abs(depth[middle] - 8) < 0.1, "the sphere's near side")
    testing.expect(t, color[middle * 4] > color[middle * 4 + 1], "the sphere is red")
    top_left: int = 0
    testing.expect(t, depth[top_left] >= DEPTH_FAR, "no floor above the horizon")
    testing.expect(t, color[top_left * 4] == 5 && color[top_left * 4 + 2] == 7, "the background shows where nothing is")
    bottom: int = 35 * 64 + 32
    testing.expect(t, depth[bottom] < DEPTH_FAR && depth[bottom] > 4, "the floor under the sphere")
    // a sphere in front of another one hides it
    far_first: [2]Sphere = {{{0, 0, -5}, 2, {0, 255, 0}}, {{0, 0, 0}, 2, {200, 40, 40}}}
    ObjectsRender(view, {spheres = far_first[:]}, 64, 36, {0, 0, 0}, color[:], depth[:])
    testing.expect(t, abs(depth[middle] - 8) < 0.1)
}

@(test)
scene_fade_is_a_smooth_step_over_the_softness :: proc(t: ^testing.T) {
    testing.expect_value(t, SceneFade(5, 6, 0.5), 0)            // behind the object
    testing.expect_value(t, SceneFade(5, 4.5, 0.5), 1)          // the softness or more in front
    testing.expect(t, abs(SceneFade(5, 4.75, 0.5) - 0.5) < 1e-6, "half way")
    testing.expect(t, SceneFade(DEPTH_FAR, 4, 0.5) == 1, "nothing there")
}

@(test)
draw_fades_a_splat_where_it_meets_the_objects :: proc(t: ^testing.T) {
    view: View = ViewMake({0, 0, 10}, {0, 0, 0}, {0, 1, 0}, 64, 36, 60)
    // an opaque white splat at the origin; the objects' depth is 10 (the splat's own depth), 10.25 and 12
    splat: Splat = SplatMake({0, 0, 0}, {2, 2, 2}, {255, 255, 255, 255}, {1, 0, 0, 0})
    projected: [1]Projected
    testing.expect_value(t, SplatsProject({splat}, view, projected[:]), 1)
    depth: [64 * 36]f32
    middle: int = 18 * 64 + 32
    pixels: [64 * 36 * 4]u8
    results: [4]u8
    for value, i in ([?]f32{9, 10.25, 12, DEPTH_FAR}) {
        for k in 0 ..< len(depth) { depth[k] = value }
        clear_pixels(pixels[:], 0)
        SplatsDraw(projected[:], {0}, pixels[:], 64, 36, {depth = depth[:], width = 64, height = 36, softness = 0.5})
        results[i] = pixels[middle * 4]
    }
    testing.expect_value(t, results[0], 0)                                    // the object is in front of the splat
    testing.expect(t, results[1] > 0 && results[1] < 255, "half way through the softness")
    testing.expect(t, results[2] >= 250, "well in front keeps its alpha")                                  // well in front
    testing.expect_value(t, results[3], results[2])
    // a depth buffer of another size is sampled by position
    small: [8 * 4]f32
    for k in 0 ..< len(small) { small[k] = 9 }
    clear_pixels(pixels[:], 0)
    SplatsDraw(projected[:], {0}, pixels[:], 64, 36, {depth = small[:], width = 8, height = 4, softness = 0.5})
    testing.expect_value(t, pixels[middle * 4], 0)
    // switched off: the same as before objects existed
    clear_pixels(pixels[:], 0)
    SplatsDraw(projected[:], {0}, pixels[:], 64, 36, {depth = small[:], width = 8, height = 4, softness = 0})
    testing.expect_value(t, pixels[middle * 4], results[2])
}
