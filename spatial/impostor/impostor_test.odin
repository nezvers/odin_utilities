#+build !js
package impostor

import "core:math"
import "core:testing"
import fl "../foliage"
import geo "../geometry3d"
import mesh "../mesh3d"

near :: proc(a, b: f32, tolerance: f32 = 1e-4) -> bool { return abs(a - b) <= tolerance }

nearVec :: proc(a, b: vec3, tolerance: f32 = 1e-4) -> bool {
    return near(a.x, b.x, tolerance) && near(a.y, b.y, tolerance) && near(a.z, b.z, tolerance)
}

@(test)
test_grid_is_the_squarest_that_holds_the_views :: proc(t: ^testing.T) {
    testing.expect_value(t, GridMake(25), Grid{5, 5})
    testing.expect_value(t, GridMake(12), Grid{4, 3})
    testing.expect_value(t, GridMake(1), Grid{1, 1})
    testing.expect_value(t, GridMake(2), Grid{2, 1})
}

@(test)
test_every_frame_direction_picks_its_own_frame :: proc(t: ^testing.T) {
    for views in ([?]int{1, 2, 3, 4, 5, 9, 12, 16, 25, 49}) {
        grid: Grid = GridMake(views)
        for frame in 0 ..< GridViews(grid) {
            d: vec3 = FrameDirection(grid, frame)
            testing.expectf(t, near(math.sqrt(d.x * d.x + d.y * d.y + d.z * d.z), 1), "grid %v frame %d: unit length", grid, frame)
            testing.expectf(t, d.y >= -1e-6, "grid %v frame %d: upper hemisphere", grid, frame)
            testing.expectf(t, FrameOf(grid, d) == frame, "grid %v: frame %d reads back as %d", grid, frame, FrameOf(grid, d))
            blend: Blend = BlendAt(grid, d)
            testing.expectf(t, near(blend.weights[0] + blend.weights[1] + blend.weights[2], 1), "grid %v frame %d: weights sum to 1", grid, frame)
            top: f32 = 0
            for i in 0 ..< 3 { if blend.frames[i] == frame { top += blend.weights[i] } }
            testing.expectf(t, near(top, 1, 1e-3), "grid %v frame %d: its own direction gives it all the weight, got %f", grid, frame, top)
        }
    }
}

// A direction seen between views is the weighted mean of their places (the blend is the barycentric one of a triangle of the grid), and the weights never go negative
@(test)
test_blend_weights_are_barycentric_in_the_fold :: proc(t: ^testing.T) {
    grid: Grid = GridMake(25)
    seed: u32 = 7
    for _ in 0 ..< 500 {
        seed = seed * 1664525 + 1013904223
        a: f32 = f32(seed >> 8) / f32(1 << 24) * math.TAU
        seed = seed * 1664525 + 1013904223
        e: f32 = f32(seed >> 8) / f32(1 << 24) * math.PI * 0.5
        d: vec3 = {math.cos(e) * math.cos(a), math.sin(e), math.cos(e) * math.sin(a)}
        blend: Blend = BlendAt(grid, d)
        place: [2]f32 = ViewPlace(d)
        mean: [2]f32
        for i in 0 ..< 3 {
            testing.expect(t, blend.weights[i] >= -1e-5)
            p: [2]f32 = ViewPlace(FrameDirection(grid, blend.frames[i]))
            mean += p * blend.weights[i]
        }
        testing.expectf(t, near(mean.x, place.x, 1e-3) && near(mean.y, place.y, 1e-3), "direction %v: blended place %v, wanted %v", d, mean, place)
    }
}

@(test)
test_octahedral_code_round_trips_and_keeps_the_poles_apart :: proc(t: ^testing.T) {
    seed: u32 = 3
    for _ in 0 ..< 1000 {
        v: vec3
        for k in 0 ..< 3 {
            seed = seed * 1664525 + 1013904223
            v[k] = f32(seed >> 8) / f32(1 << 24) * 2 - 1
        }
        length: f32 = math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
        if length < 0.1 { continue }
        v = v / length
        back: vec3 = OctDecode(OctEncode(v))
        testing.expectf(t, nearVec(back, v, 1e-4), "%v came back as %v", v, back)
    }
    front: [2]f32 = OctEncode({0, 0, 1})
    back: [2]f32 = OctEncode({0, 0, -1})
    testing.expect(t, front != back)
    testing.expect(t, nearVec(OctDecode(back), {0, 0, -1}))
    // a zero component takes the plus sign: the point (0, 0.5, -0.5) must not fold onto its mirror
    mirrored: vec3 = OctDecode(OctEncode({0, 0.7071068, -0.7071068}))
    testing.expect(t, nearVec(mirrored, {0, 0.7071068, -0.7071068}))
}

@(test)
test_view_axes_are_a_frame_with_up_up :: proc(t: ^testing.T) {
    for d in ([?]vec3{{0, 0, 1}, {1, 0, 0}, {0.6, 0.8, 0}, {0, 1, 0}}) {
        right, up := ViewAxes(d)
        testing.expect(t, near(dot(right, up), 0) && near(dot(right, d), 0) && near(dot(up, d), 0))
        testing.expect(t, near(dot(right, right), 1) && near(dot(up, up), 1))
    }
    right, up := ViewAxes({0, 0, 1})
    testing.expect(t, nearVec(right, {1, 0, 0}) && nearVec(up, {0, 1, 0}))
    _, top_up := ViewAxes({0, 1, 0})
    testing.expect(t, nearVec(top_up, {1, 0, 0}))
}

@(test)
test_the_turn_of_a_foliage_instance_matches_its_transform :: proc(t: ^testing.T) {
    for yaw in ([?]f32{0, 0.7, -1.9, 3.0}) {
        out: [fl.FLOATS_PER_TRANSFORM]f32
        fl.InstanceTransform({up = {0, 1, 0}, yaw = yaw, scale = 1}, &out)
        x_axis: vec3 = {out[0], out[4], out[8]}
        z_axis: vec3 = {out[2], out[6], out[10]}
        turn: f32 = TurnOfFoliageYaw(yaw)
        testing.expectf(t, nearVec(x_axis, Turned({1, 0, 0}, turn)), "yaw %f: x axis %v", yaw, x_axis)
        testing.expectf(t, nearVec(z_axis, Turned({0, 0, 1}, turn)), "yaw %f: z axis %v", yaw, z_axis)
    }
}

@(test)
test_a_turned_plant_reads_the_same_view_from_the_turned_eye :: proc(t: ^testing.T) {
    grid: Grid = GridMake(25)
    card: Card = {offset = {0, 3, 0}, reach = 1.5, radius = 3.2}
    base: Placement = Place(card, grid, {0, 0, 0}, 1, 0, {10, 8, 4})
    for turn in ([?]f32{0.5, -1.2, 2.9}) {
        eye: vec3 = Turned(vec3{10, 5, 4}, turn) + vec3{0, 3, 0}
        turned: Placement = Place(card, grid, {0, 0, 0}, 1, turn, eye)
        // the card centre is the same point of the plant in its own frame, so the viewing direction in the plant's frame is the same
        expected: Placement = Place(card, grid, {0, 0, 0}, 1, 0, {10, 8, 4})
        testing.expectf(t, turned.blend.frames == expected.blend.frames, "turn %f: frames %v, wanted %v", turn, turned.blend.frames, expected.blend.frames)
        for i in 0 ..< 3 { testing.expect(t, near(turned.blend.weights[i], expected.blend.weights[i], 1e-3)) }
    }
    testing.expect(t, base.blend.weights[0] + base.blend.weights[1] + base.blend.weights[2] > 0.99)
}

@(test)
test_the_card_faces_the_viewer_and_has_the_size_of_the_bake :: proc(t: ^testing.T) {
    grid: Grid = GridMake(25)
    card: Card = {offset = {0, 2, 0}, reach = 1, radius = 2.5}
    p: Placement = Place(card, grid, {5, 0, 5}, 2, 0, {5, 4, 100})
    testing.expect(t, nearVec(p.center, {5, 4, 5}))
    testing.expect(t, nearVec(p.right, {1, 0, 0}, 1e-3))
    width: f32 = p.corners[1].x - p.corners[0].x
    height: f32 = p.corners[3].y - p.corners[0].y
    testing.expectf(t, near(width, 4, 1e-3), "width %f", width)
    testing.expectf(t, near(height, 10, 0.05), "height %f", height)
    // the exact frame direction (0, 0, 1) is the view straight from the front
    front: Placement = Place(card, grid, {0, 0, 0}, 1, 0, {0, 2, 50})
    testing.expect(t, near(front.blend.weights[0] + front.blend.weights[1] + front.blend.weights[2], 1))
}

@(test)
test_hand_over_never_fades_mesh_and_card_together :: proc(t: ^testing.T) {
    for reach in ([?]f32{0.5, 3, 8}) {
        switch_at: f32 = 120
        for i in 0 ..< 2000 {
            d: f32 = f32(i) * 0.1
            shown, card := HandOverFade(d, switch_at, reach)
            fading_mesh: bool = shown > 1e-4 && shown < 1 - 1e-4
            fading_card: bool = card > 1e-4 && card < 1 - 1e-4
            testing.expectf(t, !(fading_mesh && fading_card), "reach %f distance %f: both fade (%f, %f)", reach, d, shown, card)
            testing.expect(t, shown + card > 0.99 || d < 0.1 || (fading_mesh || fading_card), "something is drawn")
        }
        near_mesh, near_card := HandOverFade(1, switch_at, reach)
        far_mesh, far_card := HandOverFade(500, switch_at, reach)
        testing.expect(t, near_mesh == 1 && near_card == 0)
        testing.expect(t, far_mesh == 0 && far_card == 1)
    }
}

@(test)
test_hand_over_switches_straddle_the_distance :: proc(t: ^testing.T) {
    low: f32 = 1e9
    high: f32 = 0
    for key in 0 ..< 4 {
        d: f32 = HandOverSwitch(100, u32(key))
        low = min(low, d)
        high = max(high, d)
        testing.expect(t, d == HandOverSwitch(100, u32(key)))
    }
    testing.expect(t, near(low, 94, 1e-3) && near(high, 106, 1e-3))
    testing.expect(t, HandOverSwitch(100, 3, 1) == 100)
    // a distance from the screen: a 20 m tree 40 pixels tall on 1080 pixels at 60 degrees
    testing.expect(t, near(HandOverDistance(20, 40, math.PI / 3, 1080), 20 * 1080 / (2 * math.tan(f32(math.PI / 6)) * 40), 1e-2))
}

@(test)
test_dither_keeps_the_share_it_is_given :: proc(t: ^testing.T) {
    for step in 0 ..= 16 {
        v: f32 = f32(step) / 16
        kept: int = 0
        for y in 0 ..< 4 { for x in 0 ..< 4 { if DitherKeep(v, x, y) { kept += 1 } } }
        testing.expectf(t, kept == step, "visibility %f keeps %d of 16", v, kept)
    }
}

// A cube of side 2 coloured one colour, baked with 9 views
@(test)
test_bake_of_a_cube_matches_the_geometry :: proc(t: ^testing.T) {
    triangles: [12]geo.Triangle
    buffer: mesh.Buffer = mesh.BufferMake(triangles[:])
    mesh.BufferAddBox(&buffer, geo.Box{{-1, 0, -1}, {1, 2, 1}})
    testing.expect(t, buffer.count == 12)
    colors: [12][3]u8
    for i in 0 ..< 12 { colors[i] = {200, 40, 40} }
    params: BakeParams = {grid = GridMake(9), texels = 16, samples = 2}
    samples: [16 * 2 * 16 * 2]BakeSample
    valid: [9 * 16 * 16]u8
    color: [9 * 16 * 16 * 4]u8
    surface: [9 * 16 * 16 * 4]u8
    card, ok := Bake(params, triangles[:], colors[:], {samples[:], valid[:]}, color[:], surface[:])
    testing.expect(t, ok)
    testing.expect(t, nearVec(card.offset, {0, 1, 0}))
    testing.expect(t, near(card.reach, math.SQRT_TWO, 1e-4))
    testing.expect(t, near(card.radius, math.sqrt(f32(3)), 1e-4))
    // the view from +z is the top right cell of the first row
    front: int = FrameOf(params.grid, {0, 0, 1})
    centre: Texel = AtlasRead(params, color[:], surface[:], front, 0.5, 0.5)
    testing.expectf(t, centre.alpha == 255, "centre alpha %d", centre.alpha)
    testing.expect(t, centre.color == [3]u8{200, 40, 40})
    testing.expectf(t, nearVec(centre.normal, {0, 0, 1}, 0.02), "normal %v", centre.normal)
    // the front face is 1 nearer than the centre: depth 0.5 - 1 / (2 sqrt 3)
    testing.expectf(t, near(centre.depth, 0.5 - 1 / (2 * math.sqrt(f32(3))), 0.01), "depth %f", centre.depth)
    corner: Texel = AtlasRead(params, color[:], surface[:], front, 0.02, 0.02)
    testing.expect(t, corner.alpha == 0)
    // just outside the silhouette the color is the plant's, not black: the edge fill
    edge: Texel = AtlasRead(params, color[:], surface[:], front, 0.1, 0.5)
    testing.expectf(t, edge.alpha == 0 && edge.color == [3]u8{200, 40, 40}, "edge %v alpha %d", edge.color, edge.alpha)
    // from straight above the top face is seen, normal up
    top: int = FrameOf(params.grid, {0, 1, 0})
    from_above: Texel = AtlasRead(params, color[:], surface[:], top, 0.5, 0.5)
    testing.expectf(t, from_above.alpha == 255 && nearVec(from_above.normal, {0, 1, 0}, 0.02), "top %v alpha %d", from_above.normal, from_above.alpha)
    // an exact frame direction reads that view whole
    blend: Blend = BlendAt(params.grid, FrameDirection(params.grid, front))
    blended: Texel = AtlasReadBlend(params, color[:], surface[:], blend, 0.5, 0.5, 3, 4)
    testing.expect(t, blended.alpha == 255 && blended.color == [3]u8{200, 40, 40})
}

@(test)
test_bake_fails_instead_of_overrunning_its_storage :: proc(t: ^testing.T) {
    triangles: [12]geo.Triangle
    buffer: mesh.Buffer = mesh.BufferMake(triangles[:])
    mesh.BufferAddBox(&buffer, geo.Box{{-1, 0, -1}, {1, 2, 1}})
    colors: [12][3]u8
    params: BakeParams = {grid = GridMake(4), texels = 8, samples = 1}
    samples: [8 * 8]BakeSample
    valid: [4 * 8 * 8]u8
    color: [4 * 8 * 8 * 4]u8
    surface: [4 * 8 * 8 * 4]u8
    _, ok := Bake(params, triangles[:], colors[:], {samples[:], valid[:]}, color[:], surface[:])
    testing.expect(t, ok)
    _, short := Bake(params, triangles[:], colors[:], {samples[:], valid[:]}, color[:10], surface[:])
    testing.expect(t, !short)
    _, none := Bake(params, nil, nil, {samples[:], valid[:]}, color[:], surface[:])
    testing.expect(t, !none)
}

@(test)
test_cards_are_grouped_by_view_and_keep_their_place :: proc(t: ^testing.T) {
    grid: Grid = GridMake(25)
    card: Card = {offset = {0, 2, 0}, reach = 1, radius = 2.5}
    instances: [200]CardInstance
    seed: u32 = 5
    for &instance in instances {
        seed = seed * 1664525 + 1013904223
        x: f32 = f32(seed >> 8) / f32(1 << 24) * 200 - 100
        seed = seed * 1664525 + 1013904223
        z: f32 = f32(seed >> 8) / f32(1 << 24) * 200 - 100
        instance = {position = {x, 0, z}, scale = 1, turn = 0.3}
    }
    out: [200]CardQuad
    starts: [26]int
    eye: vec3 = {0, 30, 0}
    n: int = CardsBucket(card, grid, instances[:], eye, out[:], starts[:])
    testing.expect_value(t, n, 200)
    testing.expect_value(t, starts[0], 0)
    testing.expect_value(t, starts[25], 200)
    for f in 0 ..< 25 { testing.expect(t, starts[f] <= starts[f + 1]) }
    // every quad of a run reads that view: placing it again gives the same view
    for f in 0 ..< 25 {
        for quad in out[starts[f]:starts[f + 1]] {
            // the instance at this centre: find it by its position (the offset is a turned (0, 2, 0): the centre is above the foot)
            foot: vec3 = {quad.center.x, 0, quad.center.z}
            found: bool = false
            for instance in instances {
                if abs(instance.position.x - foot.x) < 1e-3 && abs(instance.position.z - foot.z) < 1e-3 {
                    placed: Placement = Place(card, grid, instance.position, instance.scale, instance.turn, eye)
                    testing.expect_value(t, nearestFrame(placed.blend), f)
                    found = true
                    break
                }
            }
            testing.expect(t, found)
        }
    }
    testing.expect(t, near(FrameUv(grid, 7)[0], 0.4) && near(FrameUv(grid, 7)[1], 0.2) && near(FrameUv(grid, 7)[2], 0.6) && near(FrameUv(grid, 7)[3], 0.4))
}

@(test)
test_quads_carry_the_hand_over_of_their_plant :: proc(t: ^testing.T) {
    grid: Grid = GridMake(9)
    card: Card = {offset = {0, 2, 0}, reach = 1, radius = 2.5}
    instances: [4]CardInstance
    for &instance, i in instances { instance = {position = {f32(i) * 3, 0, 5}, scale = 1, key = u32(i)} }
    out: [4]CardQuad
    starts: [10]int
    CardsBucket(card, grid, instances[:], {0, 5, 0}, out[:], starts[:], 100)
    for quad in out {
        testing.expect(t, quad.limit >= 94 - 1e-3 && quad.limit <= 106 + 1e-3)
        testing.expect(t, quad.phase >= 0 && quad.phase < 16)
    }
    CardsBucket(card, grid, instances[:], {0, 5, 0}, out[:], starts[:])
    for quad in out { testing.expect(t, quad.limit == 0) }
}

// ---- the textured bake

// A quad of 2 x 2 metres standing on the ground, facing +z, uv 0..1 with v down
texturedQuad :: proc(material: int, normal: vec3) -> [2]BakeTriangle {
    a: vec3 = {-1, 0, 0}
    b: vec3 = {1, 0, 0}
    c: vec3 = {1, 2, 0}
    d: vec3 = {-1, 2, 0}
    return {
        {corners = {a, b, c}, uv = {{0, 1}, {1, 1}, {1, 0}}, normals = {normal, normal, normal}, material = material},
        {corners = {a, c, d}, uv = {{0, 1}, {1, 0}, {0, 0}}, normals = {normal, normal, normal}, material = material},
    }
}

bakeQuad :: proc(triangles: []BakeTriangle, materials: []BakeMaterial, color, surface: []u8) -> (BakeParams, bool) {
    params: BakeParams = {grid = GridMake(9), texels = 16, samples = 3}
    samples: [16 * 3 * 16 * 3]BakeSample
    valid: [9 * 16 * 16]u8
    _, ok := BakeTextured(params, triangles, materials, {samples[:], valid[:]}, color, surface)
    return params, ok
}

// the share of texels of a view that are drawn in the left and in the right half
halves :: proc(params: BakeParams, color, surface: []u8, frame: int) -> (left, right: f32) {
    for y in 0 ..< 16 {
        for x in 0 ..< 16 {
            texel: Texel = AtlasRead(params, color, surface, frame, (f32(x) + 0.5) / 16, (f32(y) + 0.5) / 16)
            if texel.alpha == 0 { continue }
            if x < 8 { left += 1 } else { right += 1 }
        }
    }
    return left / 128, right / 128
}

@(test)
test_a_leaf_texture_cuts_holes_where_its_alpha_is_low :: proc(t: ^testing.T) {
    // 2 x 1 texels: transparent on the left, opaque red on the right; the mirrored one has them swapped
    pixels: [8]u8 = {255, 0, 0, 0, 255, 0, 0, 255}
    mirrored: [8]u8 = {255, 0, 0, 255, 255, 0, 0, 0}
    color: [9 * 16 * 16 * 4]u8
    surface: [9 * 16 * 16 * 4]u8
    front: int
    results: [2][2]f32
    for variant in 0 ..< 2 {
        materials: [1]BakeMaterial = {BakeMaterialMake(pixels[:] if variant == 0 else mirrored[:], 2, 1, 0.5, true)}
        quad: [2]BakeTriangle = texturedQuad(0, {})
        params, ok := bakeQuad(quad[:], materials[:], color[:], surface[:])
        testing.expect(t, ok)
        front = FrameOf(params.grid, {0, 0, 1})
        results[variant][0], results[variant][1] = halves(params, color[:], surface[:], front)
    }
    // one half is a hole, the other is drawn, and the mirrored texture swaps them
    testing.expectf(t, results[0][0] + results[0][1] > 0.6 && results[0][0] + results[0][1] < 0.8, "one half of the 70 percent tall quad drawn: %v", results[0])
    testing.expectf(t, abs(results[0][0] - results[0][1]) > 0.6, "the halves differ: %v", results[0])
    testing.expectf(t, near(results[0][0], results[1][1], 0.08) && near(results[0][1], results[1][0], 0.08), "mirrored: %v %v", results[0], results[1])
}

@(test)
test_the_tint_multiplies_the_texture_and_a_texture_less_material_is_its_tint :: proc(t: ^testing.T) {
    white: [4]u8 = {255, 255, 255, 255}
    color: [9 * 16 * 16 * 4]u8
    surface: [9 * 16 * 16 * 4]u8
    materials: [2]BakeMaterial = {BakeMaterialMake(white[:], 1, 1, 0, true), BakeMaterialMake(nil, 0, 0, 0, true)}
    materials[0].tint = {1, 0, 0, 1}
    materials[1].tint = {0, 0, 1, 1}
    for m in 0 ..< 2 {
        quad: [2]BakeTriangle = texturedQuad(0, {})
        params, ok := bakeQuad(quad[:], materials[m:][:1], color[:], surface[:])
        testing.expect(t, ok)
        centre: Texel = AtlasRead(params, color[:], surface[:], FrameOf(params.grid, {0, 0, 1}), 0.5, 0.5)
        expected: [3]u8 = {255, 0, 0} if m == 0 else {0, 0, 255}
        testing.expectf(t, centre.alpha == 255 && centre.color == expected, "material %d: %v alpha %d", m, centre.color, centre.alpha)
    }
}

@(test)
test_corner_normals_give_the_baked_normal_and_a_missing_one_the_face :: proc(t: ^testing.T) {
    white: [4]u8 = {255, 255, 255, 255}
    materials: [1]BakeMaterial = {BakeMaterialMake(white[:], 1, 1, 0, false)}
    color: [9 * 16 * 16 * 4]u8
    surface: [9 * 16 * 16 * 4]u8
    quad: [2]BakeTriangle = texturedQuad(0, {0, 1, 0})
    params, ok := bakeQuad(quad[:], materials[:], color[:], surface[:])
    testing.expect(t, ok)
    smooth: Texel = AtlasRead(params, color[:], surface[:], FrameOf(params.grid, {0, 0, 1}), 0.5, 0.5)
    testing.expectf(t, nearVec(smooth.normal, {0, 1, 0}, 0.03), "smooth normal %v", smooth.normal)
    quad = texturedQuad(0, {})
    params, ok = bakeQuad(quad[:], materials[:], color[:], surface[:])
    testing.expect(t, ok)
    flat: Texel = AtlasRead(params, color[:], surface[:], FrameOf(params.grid, {0, 0, 1}), 0.5, 0.5)
    testing.expectf(t, nearVec(flat.normal, {0, 0, 1}, 0.03), "face normal %v", flat.normal)
    // one sided: the back of the quad is not drawn from behind
    back: Texel = AtlasRead(params, color[:], surface[:], FrameOf(params.grid, {0, 0.001, -1}), 0.5, 0.5)
    testing.expect(t, back.alpha == 0)
}

@(test)
test_the_top_view_is_read_where_the_cards_point_really_is :: proc(t: ^testing.T) {
    card: Card = {offset = {0.2, 1.5, -0.3}, reach = 1.2, radius = 2.4}
    grid: Grid = GridMake(25)
    testing.expect_value(t, TopFrame(grid), 12)
    testing.expect_value(t, TopFrame(GridMake(4)), -1)
    // a card seen from nearly straight above, at several turns and heights of the eye: a point of the card plane is read at the same place of the top picture as the bake put it
    for turn in ([4]f32{0, 0.7, -2.1, 3.0}) {
        for eye in ([3][3]f32{{0.1, 40, 0.3}, {-0.4, 25, -0.2}, {0, 60, 0.05}}) {
            placed: Placement = Place(card, grid, {3, 0, -2}, 1.5, turn, eye)
            // the card point at uv (0.3, 0.8): across `a` of the half width, up `b` of the half height
            uv: [2]f32 = {0.3, 0.8}
            a: f32 = (uv.x * 2 - 1) * card.reach * 1.5
            b: f32 = (1 - uv.y * 2) * card.radius * 1.5
            point: vec3 = placed.center + placed.right * a + placed.up * b
            local: vec3 = Turned(point - [3]f32{3, 0, -2}, -turn) / 1.5 - card.offset
            // the bake of the top view: sx = dot(p, right) / reach, sy = dot(p, up) / (2 radius) + 0.5
            right, up := ViewAxes({0, 1, 0})
            sx: f32 = dot(local, right) / card.reach
            sy: f32 = dot(local, up) / card.radius
            want: [2]f32 = {0.5 + 0.5 * sx, 0.5 - 0.5 * sy}
            got: [2]f32 = TopUv(placed.top, uv)
            // the card plane leans a little from the viewer's off-axis, so the match is to a few percent
            testing.expectf(t, near(got.x, want.x, 0.06) && near(got.y, want.y, 0.06), "turn %f eye %v: got %v want %v", turn, eye, got, want)
        }
    }
}
