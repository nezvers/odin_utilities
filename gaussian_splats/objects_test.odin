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
    testing.expect_value(t, SceneFade(5, 6, 0, 0.5), 0)            // behind the object
    testing.expect_value(t, SceneFade(5, 4.5, 0, 0.5), 1)          // the softness or more in front
    testing.expect(t, abs(SceneFade(5, 4.75, 0, 0.5) - 0.5) < 1e-6, "half way")
    testing.expect(t, SceneFade(DEPTH_FAR, 4, 0, 0.5) == 1, "nothing there")
}

@(test)
scene_fade_follows_the_thickness_of_the_splat :: proc(t: ^testing.T) {
    // a splat 2 deep either side of 10: gone when the object is at its near face (8), whole when it is the softness behind the far face (12.5)
    testing.expect_value(t, SceneFade(8, 10, 2, 0.5), 0)
    testing.expect_value(t, SceneFade(7, 10, 2, 0.5), 0)
    testing.expect_value(t, SceneFade(12.5, 10, 2, 0.5), 1)
    testing.expect(t, abs(SceneFade(10.25, 10, 2, 0.5) - 0.5) < 1e-6, "half way through the splat")
    // the centre alone (the old rule) would have kept all of this splat at an object just behind its centre
    testing.expect(t, SceneFade(10.5, 10, 2, 0.5) < 0.6, "a deep splat is only part visible")
}

@(test)
projected_depth_extent_is_the_thickness_along_the_view :: proc(t: ^testing.T) {
    view: View = ViewMake({0, 0, 10}, {0, 0, 0}, {0, 1, 0}, 64, 36, 60)
    // long along the view (z), thin across it
    long: Splat = SplatMake({0, 0, 0}, {0.1, 0.1, 1.5}, {255, 255, 255, 255}, {1, 0, 0, 0})
    flat: Splat = SplatMake({0, 0, 0}, {1.5, 1.5, 0.1}, {255, 255, 255, 255}, {1, 0, 0, 0})
    p: [2]Projected
    testing.expect(t, SplatProject(long, view, &p[0]))
    testing.expect(t, SplatProject(flat, view, &p[1]))
    testing.expect(t, abs(p[0].depth_extent - EXTENT_SIGMAS * 1.5) < 0.01, "three halves of a unit along the view, two sigmas")
    testing.expect(t, abs(p[1].depth_extent - EXTENT_SIGMAS * 0.1) < 0.01, "a disc facing the camera is thin")
    grown: Projected
    testing.expect(t, SplatProject(long, view, &grown, 2))
    testing.expect(t, abs(grown.depth_extent - 2 * p[0].depth_extent) < 0.01, "grow scales it like the axes")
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
    for value, i in ([?]f32{5, 10, 15, DEPTH_FAR}) {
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
    for k in 0 ..< len(small) { small[k] = 5 }
    clear_pixels(pixels[:], 0)
    SplatsDraw(projected[:], {0}, pixels[:], 64, 36, {depth = small[:], width = 8, height = 4, softness = 0.5})
    testing.expect_value(t, pixels[middle * 4], 0)
    // switched off: the same as before objects existed
    clear_pixels(pixels[:], 0)
    SplatsDraw(projected[:], {0}, pixels[:], 64, 36, {depth = small[:], width = 8, height = 4, softness = 0})
    testing.expect_value(t, pixels[middle * 4], results[2])
}

@(test)
draw_fades_the_edge_of_a_deep_splat_by_the_chord_of_its_ellipsoid :: proc(t: ^testing.T) {
    view: View = ViewMake({0, 0, 10}, {0, 0, 0}, {0, 1, 0}, 64, 36, 60)
    // a round splat 4 deep either side of its centre (10); the objects are 2 behind the centre. Through the middle the ray crosses the whole depth, so the near half is
    // in front of the object and the splat is only partly there; near the rim the ray only grazes it, its chord is short and it lies in front of the object.
    splat: Splat = SplatMake({0, 0, 0}, {2, 2, 2}, {255, 255, 255, 255}, {1, 0, 0, 0})
    projected: [1]Projected
    testing.expect_value(t, SplatsProject({splat}, view, projected[:]), 1)
    p: Projected = projected[0]
    centre: [2]int = {int(p.centre.x), int(p.centre.y)}
    rim: [2]int = {centre.x + int(0.8 * p.major.x), centre.y + int(0.8 * p.major.y)}
    depth: [64 * 36]f32
    for k in 0 ..< len(depth) { depth[k] = 12 }
    plain, faded: [64 * 36 * 4]u8
    clear_pixels(plain[:], 0)
    clear_pixels(faded[:], 0)
    SplatsDraw(projected[:], {0}, plain[:], 64, 36)
    SplatsDraw(projected[:], {0}, faded[:], 64, 36, {depth = depth[:], width = 64, height = 36, softness = 0.5})
    kept :: proc(plain, faded: []u8, at: [2]int) -> f32 {
        i: int = (at.y * 64 + at.x) * 4
        return f32(faded[i]) / max(f32(plain[i]), 1)
    }
    in_middle: f32 = kept(plain[:], faded[:], centre)
    at_rim: f32 = kept(plain[:], faded[:], rim)
    testing.expect(t, in_middle < 0.9, "the middle of a deep splat is cut by the object behind its centre")
    testing.expect(t, at_rim > in_middle + 0.1, "the rim keeps more: its chord is short")
}

@(test)
projected_depth_slope_follows_a_splat_that_lies_along_the_view :: proc(t: ^testing.T) {
    // eye 3 above the ground looking at a point 10 ahead: a flat disc on the ground (thin in y, wide in x and z) runs away along the view, so along a ray through it
    // it is thin, while its depth changes by a lot from the pixel row below its centre to the row above
    view: View = ViewMake({0, 3, 10}, {0, 0, 0}, {0, 1, 0}, 64, 36, 60)
    floor_disc: Splat = SplatMake({0, 0, 0}, {2, 0.05, 2}, {255, 255, 255, 255}, {1, 0, 0, 0})
    p: Projected
    testing.expect(t, SplatProject(floor_disc, view, &p))
    marginal: f32 = EXTENT_SIGMAS * 2 * 0.95 // about what the thickness along the view alone says: the disc reaches 2 either side of its centre in the plane
    testing.expect(t, p.depth_extent < 0.4 * marginal, "thin along a ray: the depth range given the pixel is short")
    testing.expect(t, abs(p.depth_slope.y) > 0.02, "its depth runs down the screen")
    testing.expect(t, abs(p.depth_slope.x) < 0.5 * abs(p.depth_slope.y), "and not across it")
    // a round splat has no preferred direction: no slope, the whole thickness
    ball: Splat = SplatMake({0, 0, 0}, {1, 1, 1}, {255, 255, 255, 255}, {1, 0, 0, 0})
    q: Projected
    testing.expect(t, SplatProject(ball, view, &q))
    testing.expect(t, abs(q.depth_extent - EXTENT_SIGMAS) < 0.15, "a ball is as thick along a ray as it is wide")
}

@(test)
objects_average_their_rays_at_an_edge :: proc(t: ^testing.T) {
    view: View = ViewMake({0, 0, 10}, {0, 0, 0}, {0, 1, 0}, 64, 36, 60)
    spheres: [1]Sphere = {{{0, 0, 0}, 2, {255, 255, 255}}}
    plain, soft: [64 * 36 * 4]u8
    plain_depth, soft_depth: [64 * 36]f32
    ObjectsRender(view, {spheres = spheres[:]}, 64, 36, {0, 0, 0}, plain[:], plain_depth[:])
    ObjectsRender(view, {spheres = spheres[:]}, 64, 36, {0, 0, 0}, soft[:], soft_depth[:], 4)
    // along the middle row, find a pixel the sphere's edge cuts: the single ray is fully in or out, the average is in between, and its depth is the sphere's
    edge_pixels: int
    for x in 0 ..< 64 {
        i: int = 18 * 64 + x
        if soft[i * 4] > 8 && soft[i * 4] < 70 { // the sphere is never darker than 0.3 of white (its shading), so this is a mix with the background
            edge_pixels += 1
            testing.expect(t, soft_depth[i] < DEPTH_FAR, "an edge pixel is faded by the object that covers part of it")
            testing.expect(t, plain[i * 4] == 0 || plain[i * 4] >= 76, "one ray has no grey")
        }
    }
    testing.expect(t, edge_pixels >= 2, "both sides of the sphere have a soft edge pixel")
}
