#+build !js
package mesh3d

import "core:math"
import "core:testing"
import geo "../geometry3d"

// A mesh is closed when every edge is used by two triangles, once each way (outward fronts make the two uses run opposite)
closed :: proc(triangles: []Triangle) -> bool {
    Edge :: struct {
        a, b: vec3,
    }
    edges: [dynamic]Edge
    defer delete(edges)
    for t in triangles {
        append(&edges, Edge{t.a, t.b}, Edge{t.b, t.c}, Edge{t.c, t.a})
    }
    close :: proc(a, b: vec3) -> bool {
        d: vec3 = a - b
        return d.x * d.x + d.y * d.y + d.z * d.z < 1e-8
    }
    for e, i in edges {
        matches: int = 0
        for o, j in edges {
            if i != j && close(e.a, o.b) && close(e.b, o.a) {
                matches += 1
            }
        }
        if matches != 1 {
            return false
        }
    }
    return true
}

@(test)
test_a_box_is_closed_outward_and_has_its_volume :: proc(t: ^testing.T) {
    storage: [12]Triangle
    buffer: Buffer = BufferMake(storage[:])
    BufferAddBox(&buffer, {{1, 2, 3}, {3, 6, 9}})
    testing.expect_value(t, buffer.count, 12)
    testing.expect(t, closed(BufferTriangles(&buffer)))
    testing.expect(t, abs(Volume(BufferTriangles(&buffer)) - 48) < 1e-3, "volume 2 x 4 x 6")
    testing.expect(t, abs(Area(BufferTriangles(&buffer)) - 2 * (8 + 12 + 24)) < 1e-3)
    testing.expect_value(t, Bounds(BufferTriangles(&buffer)), geo.Box{{1, 2, 3}, {3, 6, 9}})
}

@(test)
test_an_oriented_box_keeps_the_volume_when_turned :: proc(t: ^testing.T) {
    storage: [12]Triangle
    buffer: Buffer = BufferMake(storage[:])
    c, s: f32 = math.cos(f32(0.7)), math.sin(f32(0.7))
    obb: geo.Obb = {centre = {5, 1, -2}, half = {1, 2, 3}, axes = {{c, 0, s}, {0, 1, 0}, {-s, 0, c}}}
    BufferAddObb(&buffer, obb)
    testing.expect_value(t, buffer.count, 12)
    testing.expect(t, closed(BufferTriangles(&buffer)))
    testing.expect(t, abs(Volume(BufferTriangles(&buffer)) - 48) < 1e-2)
}

@(test)
test_a_sphere_and_a_capsule_are_closed_and_close_to_their_volume :: proc(t: ^testing.T) {
    storage: [1024]Triangle
    buffer: Buffer = BufferMake(storage[:])
    BufferAddSphere(&buffer, geo.Sphere{centre = {1, 2, 3}, radius = 2}, 24)
    testing.expect(t, closed(BufferTriangles(&buffer)))
    exact: f32 = 4.0 / 3.0 * math.PI * 8
    volume: f32 = Volume(BufferTriangles(&buffer))
    testing.expectf(t, volume > exact * 0.9 && volume <= exact, "a polyhedron inside the sphere: %v of %v", volume, exact)
    BufferClear(&buffer)
    BufferAddCapsule(&buffer, geo.Capsule{a = {0, 0, 0}, b = {0, 4, 0}, radius = 1}, 24)
    testing.expect(t, closed(BufferTriangles(&buffer)))
    exact = math.PI * 4 + 4.0 / 3.0 * math.PI
    volume = Volume(BufferTriangles(&buffer))
    testing.expect(t, volume > exact * 0.9 && volume <= exact)
}

@(test)
test_a_cylinder_is_closed_and_outward :: proc(t: ^testing.T) {
    storage: [128]Triangle
    buffer: Buffer = BufferMake(storage[:])
    BufferAddCylinder(&buffer, {0, 0, 0}, {0, 0, 5}, 2, 32)
    testing.expect_value(t, buffer.count, 32 * 4)
    testing.expect(t, closed(BufferTriangles(&buffer)))
    exact: f32 = math.PI * 4 * 5
    volume: f32 = Volume(BufferTriangles(&buffer))
    testing.expect(t, volume > exact * 0.98 && volume <= exact)
}

@(test)
test_a_shape_that_does_not_fit_adds_nothing_and_says_so :: proc(t: ^testing.T) {
    storage: [5]Triangle
    buffer: Buffer = BufferMake(storage[:])
    BufferAddBox(&buffer, {{0, 0, 0}, {1, 1, 1}})
    testing.expect(t, buffer.overflow && buffer.count == 0)
    BufferClear(&buffer)
    BufferAddGround(&buffer, {0, 0}, {4, 4}, 1)
    testing.expect_value(t, buffer.count, 2)
    for tri in BufferTriangles(&buffer) {
        n: vec3 = cross3(tri.b - tri.a, tri.c - tri.a)
        testing.expect(t, n.y > 0, "the ground faces up")
    }
}

@(test)
test_flip_and_translate_change_the_mesh_as_asked :: proc(t: ^testing.T) {
    storage: [12]Triangle
    buffer: Buffer = BufferMake(storage[:])
    BufferAddBox(&buffer, {{0, 0, 0}, {1, 1, 1}})
    mesh: []Triangle = BufferTriangles(&buffer)
    FlipWinding(mesh)
    testing.expect(t, abs(Volume(mesh) + 1) < 1e-4, "inside out")
    FlipWinding(mesh)
    Translate(mesh, {10, 0, 0})
    testing.expect_value(t, Bounds(mesh), geo.Box{{10, 0, 0}, {11, 1, 1}})
    testing.expect(t, abs(Volume(mesh) - 1) < 1e-4)
}

@(test)
test_a_prism_of_a_convex_and_a_concave_outline_is_closed_with_the_right_volume :: proc(t: ^testing.T) {
    storage: [64]Triangle
    scratch: [16]i32
    buffer: Buffer = BufferMake(storage[:])
    // a 4 x 3 rectangle, 2 m high, in both windings
    rect: [4][2]f32 = {{0, 0}, {4, 0}, {4, 3}, {0, 3}}
    testing.expect(t, BufferAddPrism(&buffer, rect[:], 0, 2, scratch[:]))
    testing.expect(t, closed(BufferTriangles(&buffer)))
    testing.expect(t, abs(Volume(BufferTriangles(&buffer)) - 24) < 1e-3)
    BufferClear(&buffer)
    reversed: [4][2]f32 = {{0, 3}, {4, 3}, {4, 0}, {0, 0}}
    testing.expect(t, BufferAddPrism(&buffer, reversed[:], 0, 2, scratch[:]))
    testing.expect(t, closed(BufferTriangles(&buffer)))
    testing.expect(t, abs(Volume(BufferTriangles(&buffer)) - 24) < 1e-3)
    // an L shape: 3 x 3 minus a 2 x 2 corner = 5 m2
    BufferClear(&buffer)
    ell: [6][2]f32 = {{0, 0}, {3, 0}, {3, 1}, {1, 1}, {1, 3}, {0, 3}}
    testing.expect(t, BufferAddPrism(&buffer, ell[:], 1, 3, scratch[:]))
    testing.expect(t, closed(BufferTriangles(&buffer)))
    testing.expectf(t, abs(Volume(BufferTriangles(&buffer)) - 10) < 1e-3, "L volume %v", Volume(BufferTriangles(&buffer)))
    testing.expect_value(t, Bounds(BufferTriangles(&buffer)), geo.Box{{0, 1, 0}, {3, 3, 3}})
    // too few points, no height, too little room
    BufferClear(&buffer)
    testing.expect(t, !BufferAddPrism(&buffer, rect[:2], 0, 2, scratch[:]))
    testing.expect(t, !BufferAddPrism(&buffer, rect[:], 2, 2, scratch[:]))
    small: [4]Triangle
    tiny: Buffer = BufferMake(small[:])
    testing.expect(t, !BufferAddPrism(&tiny, rect[:], 0, 2, scratch[:]) && tiny.count == 0 && tiny.overflow)
}

@(test)
test_welding_shares_the_corners_of_a_box_and_drops_collapsed_triangles :: proc(t: ^testing.T) {
    storage: [12]Triangle
    buffer: Buffer = BufferMake(storage[:])
    BufferAddBox(&buffer, {{0, 0, 0}, {1, 1, 1}})
    vertices: [32]vec3
    indices: [64]i32
    lookup: [128]i32
    out: IndexedMesh = {vertices = vertices[:], indices = indices[:]}
    testing.expect(t, Weld(BufferTriangles(&buffer), 0.001, &out, lookup[:]))
    testing.expect_value(t, out.vertex_count, 8)
    testing.expect_value(t, out.index_count, 36)
    // back to triangles: the same volume
    again: [12]Triangle
    other: Buffer = BufferMake(again[:])
    BufferAddIndexed(&other, out)
    testing.expect_value(t, other.count, 12)
    testing.expect(t, abs(Volume(BufferTriangles(&other)) - 1) < 1e-4)
    // points a hair apart become one vertex, and a triangle that collapses goes
    pair: [2]Triangle = {{{0, 0, 0}, {1, 0, 0}, {0, 0, 1}}, {{0.0001, 0, 0}, {0.0002, 0, 0}, {0, 0.0001, 0.0001}}}
    testing.expect(t, Weld(pair[:], 0.01, &out, lookup[:]))
    testing.expect_value(t, out.vertex_count, 3)
    testing.expect_value(t, out.index_count, 3)
    // buffers too small
    little: [4]vec3
    cramped: IndexedMesh = {vertices = little[:], indices = indices[:]}
    testing.expect(t, !Weld(BufferTriangles(&buffer), 0.001, &cramped, lookup[:]))
    testing.expect(t, !Weld(BufferTriangles(&buffer), 0.001, &out, lookup[:7]), "a table that is not a power of two")
}

@(test)
test_a_self_crossing_outline_leaves_the_buffer_as_it_was_when_it_fails :: proc(t: ^testing.T) {
    storage: [64]Triangle
    scratch: [16]i32
    buffer: Buffer = BufferMake(storage[:])
    outlines: [2][5][2]f32 = {
        {{0, 0}, {2, 2}, {2, 0}, {0, 2}, {0, 0}}, // a bow tie (no area)
        {{0, 0}, {4, 0}, {1, 3}, {3, 3}, {0, 1}}, // crossing edges with an area
    }
    for outline in outlines {
        o: [5][2]f32 = outline
        ok: bool = BufferAddPrism(&buffer, o[:], 0, 1, scratch[:])
        if !ok {
            testing.expect_value(t, buffer.count, 0)
        }
        BufferClear(&buffer)
    }
}
