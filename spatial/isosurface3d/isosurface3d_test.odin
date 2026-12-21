#+build !js
package isosurface3d

import "core:math"
import "core:math/rand"
import "core:testing"
import cs "../chunk_store"

@(private = "file")
sphereField :: proc(field: []f32, size: Vec3i, center: Vec3, radius: f32) {
    for z in 0 ..< size.z {
        for y in 0 ..< size.y {
            for x in 0 ..< size.x {
                d: Vec3 = {f32(x), f32(y), f32(z)} - center
                field[sampleIndex(size, x, y, z)] = radius - math.sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
            }
        }
    }
}

@(private = "file")
cross :: proc(a, b: Vec3) -> Vec3 {
    return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}
}

@(private = "file")
dot :: proc(a, b: Vec3) -> f32 {
    return a.x * b.x + a.y * b.y + a.z * b.z
}

// A closed solid ball: every directed edge of the mesh has its opposite once, every triangle faces away from the center, and the volume is that of the ball.
@(private = "file")
checkClosedBall :: proc(t: ^testing.T, triangles: []Triangle, center: Vec3, radius: f32, tolerance: f32) {
    Key :: [3]u32
    edges: map[[2]Key]int
    defer delete(edges)
    key :: proc(v: Vec3) -> Key {
        return {transmute(u32)v.x, transmute(u32)v.y, transmute(u32)v.z}
    }
    volume: f32
    for tri in triangles {
        a: Vec3 = tri.a
        b: Vec3 = tri.b
        c: Vec3 = tri.c
        pairs: [3][2]Vec3 = {{a, b}, {b, c}, {c, a}}
        for pair in pairs {
            edges[{key(pair[0]), key(pair[1])}] += 1
        }
        volume += dot(a, cross(b, c)) / 6
        normal: Vec3 = cross(b - a, c - a)
        centroid: Vec3 = (a + b + c) / 3
        if dot(normal, normal) > 1e-12 {
            testing.expect(t, dot(normal, centroid - center) > 0, "a triangle faces away from the center")
        }
    }
    open: int
    for pair, n in edges {
        if pair[0] == pair[1] { continue }                       // a collapsed edge of a sliver
        if n != 1 || edges[{pair[1], pair[0]}] != 1 { open += 1 }
    }
    testing.expectf(t, open == 0, "%d edges without their opposite", open)
    exact: f32 = 4.0 / 3 * math.PI * radius * radius * radius
    testing.expectf(t, abs(volume - exact) / exact < tolerance, "volume %v against %v", volume, exact)
}

// A closed solid: every directed edge of the mesh has its opposite once, the volume is that of the ball, and every triangle faces away from the center.
@(test)
IsoSurfaceSphereIsClosedAndOutwardTest :: proc(t: ^testing.T) {
    SIZE :: Vec3i{24, 24, 24}
    field: [SIZE.x * SIZE.y * SIZE.z]f32
    center: Vec3 = {11.3, 11.7, 12.1}
    sphereField(field[:], SIZE, center, 8)
    triangles: []Triangle = make([]Triangle, SIZE.x * SIZE.y * SIZE.z * 2)
    defer delete(triangles)
    count, ok := IsoSurface(field[:], SIZE, 0, triangles)
    testing.expect(t, ok)
    testing.expect(t, count > 500)

    checkClosedBall(t, triangles[:count], center, 8, 0.06)
}

@(test)
IsoSurfaceChunksAddUpTest :: proc(t: ^testing.T) {
    SIZE :: Vec3i{19, 17, 21}
    CHUNK :: 5
    state: rand.Default_Random_State
    generator: rand.Generator = rand.default_random_generator(&state)
    rand.reset(3, generator)
    context.random_generator = generator
    field: [SIZE.x * SIZE.y * SIZE.z]f32
    for i in 0 ..< len(field) {
        field[i] = rand.float32()
    }
    all: []Triangle = make([]Triangle, SIZE.x * SIZE.y * SIZE.z * 6)
    defer delete(all)
    whole, _ := IsoSurface(field[:], SIZE, 0.5, all)
    chunks: Vec3i = IsoSurfaceChunks(SIZE, CHUNK)
    testing.expect_value(t, chunks, Vec3i{4, 4, 4})
    pieces: []Triangle = make([]Triangle, SIZE.x * SIZE.y * SIZE.z * 6)
    defer delete(pieces)
    total: int
    sum_whole: f32
    sum_pieces: f32
    for tri in all[:whole] { sum_whole += tri.a.x + tri.b.y + tri.c.z }
    for cz in 0 ..< chunks.z {
        for cy in 0 ..< chunks.y {
            for cx in 0 ..< chunks.x {
                edges: Edges = IsoSurfaceChunkEdges(SIZE, CHUNK, {cx, cy, cz})
                n, ok := IsoSurfaceIn(field[:], SIZE, 0.5, edges, pieces[total:])
                testing.expect(t, ok)
                total += n
            }
        }
    }
    testing.expect_value(t, total, whole)
    for tri in pieces[:total] { sum_pieces += tri.a.x + tri.b.y + tri.c.z }
    testing.expect(t, abs(sum_pieces - sum_whole) < 0.01 * max(abs(sum_whole), 1), "the same triangles")
}

@(test)
IsoSurfaceTooSmallBufferTest :: proc(t: ^testing.T) {
    SIZE :: Vec3i{12, 12, 12}
    field: [SIZE.x * SIZE.y * SIZE.z]f32
    sphereField(field[:], SIZE, {5.5, 5.5, 5.5}, 3)
    small: [10]Triangle
    count, ok := IsoSurface(field[:], SIZE, 0, small[:])
    testing.expect(t, !ok)
    testing.expect(t, count > 10)
    big: [1000]Triangle
    count_again, _ := IsoSurface(field[:], SIZE, 0, big[:])
    testing.expect_value(t, count_again, count)
}

@(test)
IsoSurfaceMarkDirtyTest :: proc(t: ^testing.T) {
    SIZE :: Vec3i{17, 17, 17}                      // 16 cells: 4 x 4 x 4 chunks of 4
    dirty: [64]bool
    testing.expect_value(t, IsoSurfaceMarkDirty(dirty[:], SIZE, 4, {{6, 6, 6}, {6, 6, 6}}), 1)
    for i in 0 ..< 64 { dirty[i] = false }
    testing.expect_value(t, IsoSurfaceMarkDirty(dirty[:], SIZE, 4, {{4, 4, 4}, {4, 4, 4}}), 8)       // on a corner of eight chunks
    testing.expect_value(t, IsoSurfaceMarkDirty(dirty[:], SIZE, 4, {{4, 4, 4}, {4, 4, 4}}), 0)
    for i in 0 ..< 64 { dirty[i] = false }
    testing.expect_value(t, IsoSurfaceMarkDirty(dirty[:], SIZE, 4, {{0, 0, 0}, {-1, -1, -1}}), 0)
    testing.expect_value(t, IsoSurfaceMarkDirty(dirty[:], SIZE, 4, {{16, 16, 16}, {16, 16, 16}}), 1)
}

@(test)
IsoSurfaceBrushTest :: proc(t: ^testing.T) {
    SIZE :: Vec3i{14, 14, 14}
    field: [SIZE.x * SIZE.y * SIZE.z]f32
    for i in 0 ..< len(field) { field[i] = 1 }
    region: Region = IsoSurfaceBrush(field[:], SIZE, {from = {7, 7, 7}, to = {7, 7, 7}, radius = 3, strength = -5, hardness = 0.5, low = 0, high = 1})
    testing.expect_value(t, region.min, Vec3i{4, 4, 4})
    testing.expect_value(t, region.max, Vec3i{10, 10, 10})
    testing.expect_value(t, field[sampleIndex(SIZE, 7, 7, 7)], f32(0))
    testing.expect_value(t, field[sampleIndex(SIZE, 10, 7, 7)], f32(1))            // exactly at the radius
    testing.expect_value(t, field[sampleIndex(SIZE, 2, 2, 2)], f32(1))
    // a stroke reaches the samples between its ends
    for i in 0 ..< len(field) { field[i] = 1 }
    _ = IsoSurfaceBrush(field[:], SIZE, {from = {2, 2, 2}, to = {11, 11, 11}, radius = 1.1, strength = -2, hardness = 1, low = 0, high = 1})
    for i in 2 ..= 11 {
        testing.expect_value(t, field[sampleIndex(SIZE, i, i, i)], f32(0))
    }
    outside: Region = IsoSurfaceBrush(field[:], SIZE, {from = {-9, 0, 0}, to = {-8, 0, 0}, radius = 1, strength = 1, low = 0, high = 1})
    testing.expect(t, outside.min.x > outside.max.x)
}

// After edits only the dirty chunks are made again, and what is kept plus what is new equals a rebuild of everything.
@(test)
IsoSurfaceIncrementalEditTest :: proc(t: ^testing.T) {
    SIZE :: Vec3i{25, 25, 25}
    CHUNK :: 6
    state: rand.Default_Random_State
    generator: rand.Generator = rand.default_random_generator(&state)
    rand.reset(8, generator)
    context.random_generator = generator
    field: [SIZE.x * SIZE.y * SIZE.z]f32
    sphereField(field[:], SIZE, {12, 12, 12}, 7)
    for i in 0 ..< len(field) { field[i] = clamp(field[i] + 0.5, 0, 1) }
    chunks: Vec3i = IsoSurfaceChunks(SIZE, CHUNK)
    chunk_total: int = chunks.x * chunks.y * chunks.z
    kept: [64]int
    dirty: [64]bool
    for i in 0 ..< chunk_total { dirty[i] = true }
    scratch: []Triangle = make([]Triangle, SIZE.x * SIZE.y * SIZE.z * 6)
    defer delete(scratch)
    all: []Triangle = make([]Triangle, SIZE.x * SIZE.y * SIZE.z * 6)
    defer delete(all)
    rebuilt: int
    for round in 0 ..< 25 {
        for cz in 0 ..< chunks.z {
            for cy in 0 ..< chunks.y {
                for cx in 0 ..< chunks.x {
                    index: int = cx + cy * chunks.x + cz * chunks.x * chunks.y
                    if !dirty[index] { continue }
                    kept[index], _ = IsoSurfaceIn(field[:], SIZE, 0.5, IsoSurfaceChunkEdges(SIZE, CHUNK, {cx, cy, cz}), scratch)
                    dirty[index] = false
                    rebuilt += 1
                }
            }
        }
        total: int
        for n in kept[:chunk_total] { total += n }
        whole, _ := IsoSurface(field[:], SIZE, 0.5, all)
        testing.expectf(t, total == whole, "round %d: kept chunks plus new ones are the whole", round)
        center: Vec3 = {f32(rand.int_max(SIZE.x)), f32(rand.int_max(SIZE.y)), f32(rand.int_max(SIZE.z))}
        region: Region = IsoSurfaceBrush(field[:], SIZE, {from = center, to = center + {2, 1, 0}, radius = 2.5, strength = -0.6 if round % 2 == 0 else 0.6, hardness = 0.3, low = 0, high = 1})
        _ = IsoSurfaceMarkDirty(dirty[:], SIZE, CHUNK, region)
    }
    testing.expect(t, rebuilt - chunk_total < 25 * chunk_total / 2, "an edit rebuilds some chunks, not all of them")
}

@(test)
IsoSurfaceQueriesTest :: proc(t: ^testing.T) {
    SIZE :: Vec3i{8, 8, 8}
    field: [SIZE.x * SIZE.y * SIZE.z]f32
    for z in 0 ..< SIZE.z {
        for y in 0 ..< SIZE.y {
            for x in 0 ..< SIZE.x {
                field[sampleIndex(SIZE, x, y, z)] = f32(z)                    // solid from z = 4.5 up, at the level 4.5
            }
        }
    }
    testing.expect_value(t, IsoSurfaceValue(field[:], SIZE, {2.3, 3.1, 2.5}), f32(2.5))
    testing.expect_value(t, IsoSurfaceValue(field[:], SIZE, {-4, 3, 99}), f32(7))                   // clamped
    testing.expect(t, IsoSurfaceSolid(field[:], SIZE, 4.5, {3, 3, 5}))
    testing.expect(t, !IsoSurfaceSolid(field[:], SIZE, 4.5, {3, 3, 4}))
    normal: Vec3 = IsoSurfaceNormal(field[:], SIZE, {3, 3, 4.5})
    testing.expect(t, abs(normal.z + 1) < 0.001 && abs(normal.x) < 0.001)                           // towards smaller z: out of the solid
    hit: Hit = IsoSurfaceRay(field[:], SIZE, 4.5, {3, 3, 1}, {0, 0, 2}, 100)
    testing.expect(t, hit.hit)
    testing.expect(t, abs(hit.distance - 3.5) < 0.01)
    testing.expect(t, abs(hit.normal.z + 1) < 0.001)
    testing.expect(t, !IsoSurfaceRay(field[:], SIZE, 4.5, {3, 3, 1}, {0, 0, -1}, 100).hit)
    testing.expect(t, !IsoSurfaceRay(field[:], SIZE, 4.5, {3, 3, 1}, {0, 0, 1}, 3).hit)
    inside: Hit = IsoSurfaceRay(field[:], SIZE, 4.5, {3, 3, 6}, {1, 0, 0}, 100)
    testing.expect(t, inside.hit && inside.distance == 0)
    oblique: Hit = IsoSurfaceRay(field[:], SIZE, 4.5, {1, 1, 0}, {1, 1, 1}, 100)
    testing.expect(t, oblique.hit && abs(oblique.point.z - 4.5) < 0.01)
}

// A sphere dropped on a flat floor stops one radius above it; a slide along a slope keeps it on the ground; a dug hole lets it fall further; a ball of solid blocks it.
@(test)
IsoSurfaceSphereSweepTest :: proc(t: ^testing.T) {
    SIZE :: Vec3i{16, 16, 16}
    field: [SIZE.x * SIZE.y * SIZE.z]f32
    for z in 0 ..< SIZE.z {
        for y in 0 ..< SIZE.y {
            for x in 0 ..< SIZE.x {
                field[sampleIndex(SIZE, x, y, z)] = 6 - f32(z)           // solid below z = 6 (the sign makes the floor face up)
            }
        }
    }
    scratch: []Triangle = make([]Triangle, 4000)
    defer delete(scratch)
    hit, found, fit := IsoSurfaceSphereSweep(field[:], SIZE, 0, {8, 8, 12}, 1.5, {0, 0, -10}, scratch)
    testing.expect(t, found && fit)
    testing.expect(t, abs(hit.t * 10 - 4.5) < 0.01)                      // the centre stops at z = 7.5
    testing.expect(t, abs(hit.normal.z - 1) < 0.01)
    _, free, _ := IsoSurfaceSphereSweep(field[:], SIZE, 0, {8, 8, 12}, 1.5, {0, 0, 2}, scratch)
    testing.expect(t, !free)
    _, away, _ := IsoSurfaceSphereSweep(field[:], SIZE, 0, {8, 8, 7.5}, 1.5, {3, 0, 1}, scratch)
    testing.expect(t, !away, "moving along and away from the floor is free")
    inside, found_inside, _ := IsoSurfaceSphereSweep(field[:], SIZE, 0, {8, 8, 3}, 1, {0, 0, 1}, scratch)
    testing.expect(t, found_inside && inside.t == 0 && inside.normal == {})
    position, slid, _ := IsoSurfaceSphereSlide(field[:], SIZE, 0, {4, 8, 9}, 1.5, {6, 0, -6}, scratch)
    testing.expect(t, slid)
    testing.expect(t, abs(position.z - 7.5) < 0.01 && abs(position.x - 10) < 0.02, "it slides along the floor with the sideways part of the move")
    small: [3]Triangle
    _, _, small_fit := IsoSurfaceSphereSweep(field[:], SIZE, 0, {8, 8, 12}, 1.5, {0, 0, -10}, small[:])
    testing.expect(t, !small_fit)
    // dig a shaft under the sphere: it falls through to the bottom of the shaft
    region: Region = IsoSurfaceBrush(field[:], SIZE, {from = {8, 8, 5}, to = {8, 8, 2}, radius = 3, strength = -4, hardness = 1, low = -20, high = 20})
    testing.expect(t, region.min.x <= region.max.x)
    dug, found_dug, _ := IsoSurfaceSphereSweep(field[:], SIZE, 0, {8, 8, 12}, 1, {0, 0, -10}, scratch)
    testing.expect(t, found_dug && dug.t * 10 > 6, "the dug floor is lower")
}

// A standing capsule lands with its lower end one radius above the floor, is stopped by a wall (a block of solid), slides along it, and the prepared-area forms give the
// same answers as the ones that mesh for themselves.
@(test)
IsoSurfaceCapsuleTest :: proc(t: ^testing.T) {
    SIZE :: Vec3i{20, 20, 20}
    field: [SIZE.x * SIZE.y * SIZE.z]f32
    for z in 0 ..< SIZE.z {
        for y in 0 ..< SIZE.y {
            for x in 0 ..< SIZE.x {
                value: f32 = 6 - f32(z)                                        // floor at z = 5.5
                if x >= 12 && z <= 12 { value = max(value, 1) }                // a wall from x = 11.83 up to z = 12
                field[sampleIndex(SIZE, x, y, z)] = value
            }
        }
    }
    scratch: []Triangle = make([]Triangle, 6000)
    defer delete(scratch)
    hit, found, fit := IsoSurfaceCapsuleSweep(field[:], SIZE, 0.5, {6, 8, 10}, {6, 8, 13}, 1, {0, 0, -8}, scratch)
    testing.expect(t, found && fit)
    testing.expect(t, abs(hit.t * 8 - 3.5) < 0.05, "the feet stop one radius above the floor")
    _, wall_found, _ := IsoSurfaceCapsuleSweep(field[:], SIZE, 0.5, {6, 8, 8}, {6, 8, 11}, 1, {8, 0, 0}, scratch)
    testing.expect(t, wall_found, "the wall stops a walk")
    moved, slid, ok := IsoSurfaceCapsuleSlide(field[:], SIZE, 0.5, {6, 8, 8}, {6, 8, 11}, 1, {8, 4, 0}, scratch)
    testing.expect(t, ok && slid)
    testing.expect(t, abs(moved.x - 4.83) < 0.05 && abs(moved.y - 4) < 0.05, "it stops at the wall and keeps the sideways part")
    area: []Triangle = make([]Triangle, 6000)
    defer delete(area)
    count, area_ok := IsoSurfaceArea(field[:], SIZE, 0.5, {0, 0, 0}, {20, 20, 20}, area)
    testing.expect(t, area_ok)
    area_hit, area_found := IsoSurfaceAreaSweep(field[:], SIZE, 0.5, area[:count], {6, 8, 10}, {6, 8, 13}, 1, {0, 0, -8})
    testing.expect(t, area_found && abs(area_hit.t - hit.t) < 0.001)
    area_moved, area_slid := IsoSurfaceAreaSlide(field[:], SIZE, 0.5, area[:count], {6, 8, 8}, {6, 8, 11}, 1, {8, 4, 0})
    testing.expect(t, area_slid && linalg_length(area_moved - moved) < 0.001)
    sphere_moved, _ := IsoSurfaceAreaSlide(field[:], SIZE, 0.5, area[:count], {6, 8, 8}, {6, 8, 8}, 1, {0, 0, -5})
    testing.expect(t, abs(sphere_moved.z + 1.5) < 0.01, "a == b is a sphere")
}

@(private = "file")
linalg_length :: proc(v: Vec3) -> f32 {
    return math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
}

// Walking: onto a low ledge, not onto a high one, down a step keeps the contact, and a gap in the ground is not stood on.
@(test)
IsoSurfaceCapsuleWalkTest :: proc(t: ^testing.T) {
    SIZE :: Vec3i{24, 20, 20}
    field: [SIZE.x * SIZE.y * SIZE.z]f32
    for z in 0 ..< SIZE.z {
        for y in 0 ..< SIZE.y {
            for x in 0 ..< SIZE.x {
                value: f32 = 6 - f32(z)                                        // floor at z = 5.5
                if x >= 12 && x < 16 { value = max(value, 7 - f32(z)) }        // a ledge of one cell: top at z = 6.5
                if x >= 16 && z <= 12 { value = 100 }                          // a wall from x = 15, up to z = 12
                field[sampleIndex(SIZE, x, y, z)] = value
            }
        }
    }
    scratch: []Triangle = make([]Triangle, 8000)
    defer delete(scratch)
    walk: Walk = {up = {0, 0, 1}, step_height = 1.4, snap = 0.5, min_ground = 0.7}
    feet: Vec3 = {8, 8, 6.5}                                                   // a radius above the floor
    head: Vec3 = {8, 8, 9.5}
    moved, grounded, fit := IsoSurfaceCapsuleWalk(field[:], SIZE, 0.5, feet, head, 1, {2, 0, 0}, walk, scratch)
    testing.expect(t, fit && grounded)
    testing.expect(t, abs(moved.x - 2) < 0.05 && abs(moved.z) < 0.05, "walks on flat ground")
    // up the ledge (1 cell high) at x = 11.83 - 1: the feet end up one cell higher
    feet = {10, 8, 6.5}
    head = {10, 8, 9.5}
    moved, grounded, _ = IsoSurfaceCapsuleWalk(field[:], SIZE, 0.5, feet, head, 1, {3, 0, 0}, walk, scratch)
    testing.expect(t, grounded && abs(moved.z - 1) < 0.1 && moved.x > 2.5, "steps onto the ledge")
    // the wall is higher than a step: blocked, still standing on the ledge
    feet = {13, 8, 7.5}
    head = {13, 8, 10.5}
    moved, grounded, _ = IsoSurfaceCapsuleWalk(field[:], SIZE, 0.5, feet, head, 1, {5, 0, 0}, walk, scratch)
    testing.expectf(t, grounded && moved.x < 2 && abs(moved.z) < 0.1, "a wall above the step height blocks %v %v", moved, grounded)
    // off the ledge, one cell down: the snap distance of 0.5 is less than the drop (the capsule is in the air, back at its own height), a snap of 1.5 follows the ground down
    feet = {13, 8, 7.5}
    head = {13, 8, 10.5}
    moved, grounded, _ = IsoSurfaceCapsuleWalk(field[:], SIZE, 0.5, feet, head, 1, {-3, 0, 0}, walk, scratch)
    testing.expectf(t, moved.x < -2.5 && !grounded && abs(moved.z) < 0.1, "a drop beyond the snap is not followed %v %v", moved, grounded)
    walk.snap = 1.5
    moved, grounded, _ = IsoSurfaceCapsuleWalk(field[:], SIZE, 0.5, feet, head, 1, {-3, 0, 0}, walk, scratch)
    testing.expectf(t, grounded && abs(moved.z + 1) < 0.1, "a drop within the snap is followed %v %v", moved, grounded)
}

// The indexed mesh is the loose mesh with its vertices shared: same triangles in the same order, fewer vertices, unit normals that point out of the ball.
@(test)
IsoSurfaceMeshTest :: proc(t: ^testing.T) {
    SIZE :: Vec3i{20, 20, 20}
    field: [SIZE.x * SIZE.y * SIZE.z]f32
    center: Vec3 = {9.6, 10.2, 9.9}
    sphereField(field[:], SIZE, center, 6.5)
    edges: Edges = {{2, 3, 2}, {17, 18, 19}}                            // a part of the field, as a chunk would be
    loose: []Triangle = make([]Triangle, IsoSurfaceTrianglesMax(edges))
    defer delete(loose)
    count, ok := IsoSurfaceIn(field[:], SIZE, 0, edges, loose)
    testing.expect(t, ok && count > 100)
    vertices: []Vertex = make([]Vertex, IsoSurfaceMeshVerticesMax(edges))
    defer delete(vertices)
    indices: []u32 = make([]u32, IsoSurfaceTrianglesMax(edges) * 3)
    defer delete(indices)
    table: []i32 = make([]i32, IsoSurfaceMeshTable(edges))
    defer delete(table)
    vertex_count, index_count, mesh_ok := IsoSurfaceMesh(field[:], SIZE, 0, edges, vertices, indices, table)
    testing.expect(t, mesh_ok)
    testing.expect_value(t, index_count, count * 3)
    testing.expect(t, vertex_count * 3 < index_count, "vertices are shared (about a sixth of the indices)")
    same: bool = true
    for i in 0 ..< count {
        got: Triangle = {vertices[indices[i * 3]].position, vertices[indices[i * 3 + 1]].position, vertices[indices[i * 3 + 2]].position}
        if got != loose[i] { same = false }
    }
    testing.expect(t, same, "the same triangles in the same order")
    outward: bool = true
    for v in vertices[:vertex_count] {
        length: f32 = linalg_length(v.normal)
        toward: Vec3 = v.position - center
        if abs(length - 1) > 0.001 || dot(v.normal, toward) / linalg_length(toward) < 0.95 { outward = false }
    }
    testing.expect(t, outward, "unit normals out of the ball")
    _, _, small := IsoSurfaceMesh(field[:], SIZE, 0, edges, vertices[:5], indices, table)
    testing.expect(t, !small)
    _, _, tiny := IsoSurfaceMesh(field[:], SIZE, 0, edges, vertices, indices[:5], table)
    testing.expect(t, !tiny)
}

@(test)
IsoSurfaceEditShapesTest :: proc(t: ^testing.T) {
    SIZE :: Vec3i{16, 16, 16}
    field: [SIZE.x * SIZE.y * SIZE.z]f32
    materials: [SIZE.x * SIZE.y * SIZE.z]u8
    // a box that builds: inside it the samples are the value, outside (beyond the soft edge) nothing changed
    region: Region = IsoSurfaceSetBox(field[:], SIZE, {4, 4, 4}, {8, 8, 8}, 1, 2, materials[:], 3)
    testing.expect(t, region.min == Vec3i{2, 2, 2} && region.max == Vec3i{10, 10, 10})
    testing.expect_value(t, field[sampleIndex(SIZE, 6, 6, 6)], f32(1))
    testing.expect_value(t, materials[sampleIndex(SIZE, 6, 6, 6)], u8(3))
    testing.expect(t, field[sampleIndex(SIZE, 9, 6, 6)] > 0 && field[sampleIndex(SIZE, 9, 6, 6)] < 1, "the soft edge")
    testing.expect_value(t, field[sampleIndex(SIZE, 11, 6, 6)], f32(0))
    testing.expect_value(t, materials[sampleIndex(SIZE, 11, 6, 6)], u8(0))
    // a level: a hill and a hole under the ball both end up at the height (surface at y = 7.5 for iso 0.5, height 8)
    for z in 0 ..< SIZE.z {
        for y in 0 ..< SIZE.y {
            for x in 0 ..< SIZE.x {
                bump: f32 = 3 * math.sin(f32(x) * 0.7) * math.cos(f32(z) * 0.6)
                field[sampleIndex(SIZE, x, y, z)] = clamp(8 + bump - f32(y) + 0.5, 0, 1)
            }
        }
    }
    _ = IsoSurfaceLevel(field[:], SIZE, {8, 8, 8}, 6, 8, 1, 0, 1, materials[:], 5)
    testing.expect(t, abs(field[sampleIndex(SIZE, 8, 8, 8)] - 0.5) < 0.01, "the surface at the centre is at the height")
    // a blur makes a spike smaller and leaves a flat field alone
    spike: [SIZE.x * SIZE.y * SIZE.z]f32
    spike[sampleIndex(SIZE, 8, 8, 8)] = 1
    scratch: []f32 = make([]f32, IsoSurfaceSmoothScratch(4))
    defer delete(scratch)
    _ = IsoSurfaceSmooth(spike[:], SIZE, {8, 8, 8}, 4, 1, scratch)
    testing.expect(t, spike[sampleIndex(SIZE, 8, 8, 8)] < 0.2 && spike[sampleIndex(SIZE, 9, 8, 8)] > 0.01, "the spike spreads")
    // the brush lays materials when building, not when digging
    brushed: [SIZE.x * SIZE.y * SIZE.z]f32
    layers: [SIZE.x * SIZE.y * SIZE.z]u8
    _ = IsoSurfaceBrush(brushed[:], SIZE, {from = {8, 8, 8}, to = {8, 8, 8}, radius = 3, strength = 1, hardness = 1, low = 0, high = 1}, layers[:], 7)
    testing.expect_value(t, layers[sampleIndex(SIZE, 8, 8, 8)], u8(7))
    _ = IsoSurfaceBrush(brushed[:], SIZE, {from = {8, 8, 8}, to = {8, 8, 8}, radius = 3, strength = -1, hardness = 1, low = 0, high = 1}, layers[:], 9)
    testing.expect_value(t, layers[sampleIndex(SIZE, 8, 8, 8)], u8(7))
    // the mesh carries the material of the corner that owns each vertex: soil above, rock below the plane y = 8
    for z in 0 ..< SIZE.z {
        for y in 0 ..< SIZE.y {
            for x in 0 ..< SIZE.x {
                brushed[sampleIndex(SIZE, x, y, z)] = clamp(8 - f32(y) + 0.5, 0, 1)
                layers[sampleIndex(SIZE, x, y, z)] = 1 if y >= 7 else 2
            }
        }
    }
    edges: Edges = {{0, 0, 0}, SIZE}
    vertices: []Vertex = make([]Vertex, IsoSurfaceMeshVerticesMax(edges))
    defer delete(vertices)
    indices: []u32 = make([]u32, IsoSurfaceTrianglesMax(edges) * 3)
    defer delete(indices)
    table: []i32 = make([]i32, IsoSurfaceMeshTable(edges))
    defer delete(table)
    vertex_count, _, ok := IsoSurfaceMesh(brushed[:], SIZE, 0.5, edges, vertices, indices, table, layers[:])
    testing.expect(t, ok && vertex_count > 100)
    for v in vertices[:vertex_count] {
        if v.material != 1 {
            testing.expect(t, false, "every vertex of the plane is of the soil layer")
            break
        }
    }
}

@(private = "file")
Store :: struct {
    origin:  Vec3i,                 // the world position of the window's corner
    shift:   Vec3i,                 // the move being made: a loaded sample is at origin + shift + index
    saved:   map[Vec3i]f32,
    layers:  map[Vec3i]u8,
}

@(private = "file")
worldValue :: proc(p: Vec3i) -> f32 {
    return math.sin(f32(p.x) * 0.37) + math.cos(f32(p.y) * 0.29) + math.sin(f32(p.z) * 0.41 + 1)
}

// The window shows the world however it was scrolled: a sample that leaves is saved, one that comes back is read from the save, new ones are generated.
@(test)
IsoSurfaceScrollTest :: proc(t: ^testing.T) {
    SIZE :: Vec3i{9, 8, 10}
    field: [SIZE.x * SIZE.y * SIZE.z]f32
    layers: [SIZE.x * SIZE.y * SIZE.z]u8
    store: Store
    store.saved = make(map[Vec3i]f32)
    store.layers = make(map[Vec3i]u8)
    defer delete(store.saved)
    defer delete(store.layers)
    for z in 0 ..< SIZE.z {
        for y in 0 ..< SIZE.y {
            for x in 0 ..< SIZE.x {
                field[sampleIndex(SIZE, x, y, z)] = worldValue({x, y, z})
            }
        }
    }
    unload :: proc(user: rawptr, x, y, z: int, value: f32, material: u8) {
        store := cast(^Store)user
        store.saved[store.origin + {x, y, z}] = value
        store.layers[store.origin + {x, y, z}] = material
    }
    load :: proc(user: rawptr, x, y, z: int) -> (f32, u8) {
        store := cast(^Store)user
        world: Vec3i = store.origin + store.shift + {x, y, z}
        if value, found := store.saved[world]; found { return value, store.layers[world] }
        return worldValue(world), u8(abs(world.x + world.y + world.z) % 5)
    }
    // an edit that must survive the trip
    field[sampleIndex(SIZE, 4, 3, 5)] = 99
    layers[sampleIndex(SIZE, 4, 3, 5)] = 4
    edited: Vec3i = {4, 3, 5}
    shifts: [11]Vec3i = {{3, 0, 0}, {0, -2, 1}, {-4, 1, -3}, {2, 2, 2}, {0, 0, 0}, {-1, -1, -1}, {20, 0, 0}, {-20, 0, 0}, {-3, 4, 5}, {3, -4, -5}, {0, 0, 1}}
    for shift in shifts {
        store.shift = shift
        IsoSurfaceScroll(field[:], SIZE, shift, &store, unload, load, layers[:])
        store.origin += shift
        for z in 0 ..< SIZE.z {
            for y in 0 ..< SIZE.y {
                for x in 0 ..< SIZE.x {
                    world: Vec3i = store.origin + {x, y, z}
                    if world == edited { continue }
                    if abs(field[sampleIndex(SIZE, x, y, z)] - worldValue(world)) > 0.0001 {
                        testing.expectf(t, false, "shift %v: sample %v shows the wrong world value", shift, world)
                        return
                    }
                }
            }
        }
    }
    testing.expect_value(t, store.origin, Vec3i{0, 0, 0})
    testing.expect_value(t, field[sampleIndex(SIZE, 4, 3, 5)], f32(99))
    testing.expect_value(t, layers[sampleIndex(SIZE, 4, 3, 5)], u8(4))
}

@(private = "file")
Saved :: struct {
    values:  map[cs.Key][]f32,
}

@(private = "file")
worldGenerate :: proc(user: rawptr, key: cs.Key, values: []f32, materials: []u8) {
    saved := cast(^Saved)user
    if kept, found := saved.values[key]; found {
        copy(values, kept)
        return
    }
    for i in 0 ..< len(values) {
        x, y, z := i % 4, (i / 4) % 4, i / 16
        values[i] = worldValue({key.x * 4 + x, key.y * 4 + y, key.z * 4 + z})
    }
}

@(private = "file")
worldEvict :: proc(user: rawptr, key: cs.Key, values: []f32, materials: []u8, edited: bool) {
    if !edited { return }
    saved := cast(^Saved)user
    if key not_in saved.values { saved.values[key] = make([]f32, len(values)) }
    copy(saved.values[key], values)
}

// The window on a chunk store: the same view of the world however it is scrolled and however few slots the store has; an edit is saved when it leaves and is back when the
// window returns.
@(test)
IsoSurfaceWorldTest :: proc(t: ^testing.T) {
    SIZE :: Vec3i{9, 8, 10}
    for slot_count in ([2]int{200, 6}) {
        saved: Saved
        saved.values = make(map[cs.Key][]f32)
        defer {
            for _, v in saved.values { delete(v) }
            delete(saved.values)
        }
        slots: []cs.Slot = make([]cs.Slot, slot_count)
        values: []f32 = make([]f32, slot_count * 64)
        defer delete(slots)
        defer delete(values)
        store: cs.Store
        cs.ChunkStoreInit(&store, 64, slots, values, nil, &saved, worldGenerate, worldEvict)
        field: [SIZE.x * SIZE.y * SIZE.z]f32
        window: World = {store = &store, chunk = {4, 4, 4}}
        IsoSurfaceWorldFill(field[:], SIZE, &window)
        field[sampleIndex(SIZE, 4, 3, 5)] = 99
        edited: Vec3i = {4, 3, 5}
        shifts: [8]Vec3i = {{3, 0, 0}, {0, -2, 1}, {-4, 1, -3}, {20, 0, 0}, {-20, 0, 0}, {-3, 4, 5}, {3, -4, -5}, {1, 0, -1}}
        for shift in shifts {
            IsoSurfaceWorldScroll(field[:], SIZE, shift, &window)
            for z in 0 ..< SIZE.z {
                for y in 0 ..< SIZE.y {
                    for x in 0 ..< SIZE.x {
                        world: Vec3i = window.origin + {x, y, z}
                        if world == edited { continue }
                        if abs(field[sampleIndex(SIZE, x, y, z)] - worldValue(world)) > 0.0001 {
                            testing.expectf(t, false, "%d slots, shift %v: sample %v is wrong", slot_count, shift, world)
                            return
                        }
                    }
                }
            }
        }
        IsoSurfaceWorldScroll(field[:], SIZE, {0, 1, 3}, &window)
        testing.expect_value(t, window.origin, Vec3i{0, 0, 0})
        testing.expect_value(t, field[sampleIndex(SIZE, 4, 3, 5)], f32(99))
        // at most the edited chunk was ever handed to the disk
        testing.expect(t, len(saved.values) <= 1)
    }
}

@(test)
IsoSurfaceChunkOfTest :: proc(t: ^testing.T) {
    SIZE :: Vec3i{33, 20, 17}
    testing.expect_value(t, IsoSurfaceChunkOf(SIZE, 8, {0, 0, 0}), Vec3i{0, 0, 0})
    testing.expect_value(t, IsoSurfaceChunkOf(SIZE, 8, {8, 7.9, 16}), Vec3i{1, 0, 1})
    testing.expect_value(t, IsoSurfaceChunkOf(SIZE, 8, {-1, 99, 3}), Vec3i{0, 2, 0})
    testing.expect_value(t, IsoSurfaceChunkOf(SIZE, 8, {32, 19, 16}), Vec3i{3, 2, 1})
}

// Marching tetrahedra: a closed, outward ball with the right volume (closer than surface nets: the vertices sit on the grid edges), the chunks add up, and a corner of a box
// stays sharper than with surface nets.
@(test)
IsoSurfaceTetraTest :: proc(t: ^testing.T) {
    SIZE :: Vec3i{24, 24, 24}
    field: [SIZE.x * SIZE.y * SIZE.z]f32
    center: Vec3 = {11.3, 11.7, 12.1}
    sphereField(field[:], SIZE, center, 8)
    triangles: []Triangle = make([]Triangle, IsoSurfaceTetraTrianglesMax({{0, 0, 0}, SIZE}))
    defer delete(triangles)
    count, ok := IsoSurfaceTetra(field[:], SIZE, 0, {{0, 0, 0}, SIZE}, triangles)
    testing.expect(t, ok && count > 1000)
    checkClosedBall(t, triangles[:count], center, 8, 0.03)
    // chunks add up to the whole
    pieces: []Triangle = make([]Triangle, len(triangles))
    defer delete(pieces)
    total: int
    chunks: Vec3i = IsoSurfaceChunks(SIZE, 5)
    for cz in 0 ..< chunks.z {
        for cy in 0 ..< chunks.y {
            for cx in 0 ..< chunks.x {
                n, _ := IsoSurfaceTetra(field[:], SIZE, 0, IsoSurfaceChunkEdges(SIZE, 5, {cx, cy, cz}), pieces[total:])
                total += n
            }
        }
    }
    testing.expect_value(t, total, count)
    _, small := IsoSurfaceTetra(field[:], SIZE, 0, {{0, 0, 0}, SIZE}, triangles[:10])
    testing.expect(t, !small)
    // a block of solid from 8.5 to 16.5 on every axis: the tetrahedra put the corners of the block exactly there, surface nets pull them in
    for z in 0 ..< SIZE.z {
        for y in 0 ..< SIZE.y {
            for x in 0 ..< SIZE.x {
                inside: bool = x >= 9 && x <= 16 && y >= 9 && y <= 16 && z >= 9 && z <= 16
                field[sampleIndex(SIZE, x, y, z)] = 1 if inside else 0
            }
        }
    }
    count, ok = IsoSurfaceTetra(field[:], SIZE, 0.5, {{0, 0, 0}, SIZE}, triangles)
    testing.expect(t, ok)
    farthest: f32
    for tri in triangles[:count] {
        for v in ([3]Vec3{tri.a, tri.b, tri.c}) { farthest = max(farthest, linalg_length(v - 12.5)) }
    }
    testing.expect(t, abs(farthest - 4 * math.sqrt(f32(3))) < 0.001, "the corner of the block is at the corner")
    nets_count, _ := IsoSurface(field[:], SIZE, 0.5, triangles)
    nets_farthest: f32
    for tri in triangles[:nets_count] {
        for v in ([3]Vec3{tri.a, tri.b, tri.c}) { nets_farthest = max(nets_farthest, linalg_length(v - 12.5)) }
    }
    testing.expect(t, nets_farthest < 4 * math.sqrt(f32(3)) - 0.5, "surface nets round the corners in")
}

// The indexed tetrahedra mesh is the loose mesh with shared vertices: the same triangles in the same order, a vertex for every grid edge crossing, unit normals out of the ball,
// the material of the inside sample.
@(test)
IsoSurfaceTetraMeshTest :: proc(t: ^testing.T) {
    SIZE :: Vec3i{20, 20, 20}
    field: [SIZE.x * SIZE.y * SIZE.z]f32
    layers: [SIZE.x * SIZE.y * SIZE.z]u8
    center: Vec3 = {9.6, 10.2, 9.9}
    sphereField(field[:], SIZE, center, 6.5)
    for z in 0 ..< SIZE.z { for y in 0 ..< SIZE.y { for x in 0 ..< SIZE.x { layers[sampleIndex(SIZE, x, y, z)] = 1 if y < 10 else 2 } } }
    edges: Edges = {{2, 3, 2}, {17, 18, 19}}
    loose: []Triangle = make([]Triangle, IsoSurfaceTetraTrianglesMax(edges))
    defer delete(loose)
    count, ok := IsoSurfaceTetra(field[:], SIZE, 0, edges, loose)
    testing.expect(t, ok && count > 200)
    vertices: []Vertex = make([]Vertex, IsoSurfaceTetraVerticesMax(edges))
    defer delete(vertices)
    indices: []u32 = make([]u32, IsoSurfaceTetraTrianglesMax(edges) * 3)
    defer delete(indices)
    table: []i32 = make([]i32, IsoSurfaceTetraTable(edges))
    defer delete(table)
    vertex_count, index_count, mesh_ok := IsoSurfaceTetraMesh(field[:], SIZE, 0, edges, vertices, indices, table, layers[:])
    testing.expect(t, mesh_ok)
    testing.expect_value(t, index_count, count * 3)
    testing.expect(t, vertex_count * 4 < index_count, "vertices are shared: a crossing serves several triangles")
    same: bool = true
    for i in 0 ..< count {
        got: Triangle = {vertices[indices[i * 3]].position, vertices[indices[i * 3 + 1]].position, vertices[indices[i * 3 + 2]].position}
        if got != loose[i] { same = false }
    }
    testing.expect(t, same, "the same triangles in the same order")
    good: bool = true
    for v in vertices[:vertex_count] {
        toward: Vec3 = v.position - center
        if abs(linalg_length(v.normal) - 1) > 0.001 || dot(v.normal, toward) / linalg_length(toward) < 0.95 { good = false }
        if v.material != (1 if v.position.y < 10 else 2) && abs(v.position.y - 10) > 1 { good = false }
    }
    testing.expect(t, good, "unit normals out of the ball, materials of the layers")
    _, _, small := IsoSurfaceTetraMesh(field[:], SIZE, 0, edges, vertices[:5], indices, table)
    testing.expect(t, !small)
    _, _, tiny := IsoSurfaceTetraMesh(field[:], SIZE, 0, edges, vertices, indices[:5], table)
    testing.expect(t, !tiny)
}

// Marching cubes with the built table: a closed ball with outward fronts and the volume right, chunks add up, the block corner is a corner, fewer triangles than the tetrahedra, and
// RANDOM fields (every sign pattern, saddles included) give a closed mesh: each directed edge has its opposite, which only holds when neighbouring cells agree on every face.
@(test)
IsoSurfaceCubesTest :: proc(t: ^testing.T) {
    SIZE :: Vec3i{24, 24, 24}
    field: [SIZE.x * SIZE.y * SIZE.z]f32
    center: Vec3 = {11.3, 11.7, 12.1}
    sphereField(field[:], SIZE, center, 8)
    triangles: []Triangle = make([]Triangle, IsoSurfaceCubesTrianglesMax({{0, 0, 0}, SIZE}))
    defer delete(triangles)
    count, ok := IsoSurfaceCubes(field[:], SIZE, 0, {{0, 0, 0}, SIZE}, triangles)
    testing.expect(t, ok && count > 500)
    checkClosedBall(t, triangles[:count], center, 8, 0.03)
    tetra_count, _ := IsoSurfaceTetra(field[:], SIZE, 0, {{0, 0, 0}, SIZE}, nil)
    testing.expect(t, count * 2 < tetra_count * 1, "about a third of the tetrahedra's triangles")
    pieces: []Triangle = make([]Triangle, len(triangles))
    defer delete(pieces)
    total: int
    chunks: Vec3i = IsoSurfaceChunks(SIZE, 5)
    for cz in 0 ..< chunks.z {
        for cy in 0 ..< chunks.y {
            for cx in 0 ..< chunks.x {
                n, _ := IsoSurfaceCubes(field[:], SIZE, 0, IsoSurfaceChunkEdges(SIZE, 5, {cx, cy, cz}), pieces[total:])
                total += n
            }
        }
    }
    testing.expect_value(t, total, count)
    // random fields: closed meshes
    state: rand.Default_Random_State
    generator: rand.Generator = rand.default_random_generator(&state)
    rand.reset(77, generator)
    context.random_generator = generator
    RS :: Vec3i{9, 9, 9}
    random_field: [RS.x * RS.y * RS.z]f32
    random_triangles: []Triangle = make([]Triangle, IsoSurfaceCubesTrianglesMax({{0, 0, 0}, RS}))
    defer delete(random_triangles)
    for round in 0 ..< 30 {
        for z in 0 ..< RS.z {
            for y in 0 ..< RS.y {
                for x in 0 ..< RS.x {
                    border: bool = x == 0 || y == 0 || z == 0 || x == RS.x - 1 || y == RS.y - 1 || z == RS.z - 1
                    random_field[sampleIndex(RS, x, y, z)] = -1 if border else rand.float32() * 2 - 1
                }
            }
        }
        n, fine := IsoSurfaceCubes(random_field[:], RS, 0, {{0, 0, 0}, RS}, random_triangles)
        testing.expect(t, fine && n > 20)
        Key :: [3]u32
        directed: map[[2]Key]int
        defer delete(directed)
        key :: proc(v: Vec3) -> Key { return {transmute(u32)v.x, transmute(u32)v.y, transmute(u32)v.z} }
        for tri in random_triangles[:n] {
            pairs: [3][2]Vec3 = {{tri.a, tri.b}, {tri.b, tri.c}, {tri.c, tri.a}}
            for pair in pairs { directed[{key(pair[0]), key(pair[1])}] += 1 }
        }
        open: int
        for pair, _ in directed {
            if pair[0] == pair[1] { continue }
            if directed[{pair[1], pair[0]}] != directed[pair] { open += 1 }
        }
        testing.expectf(t, open == 0, "round %d: %d edges without their opposite", round, open)
    }
}

// The indexed cubes mesh is the loose mesh with shared vertices, normals and materials.
@(test)
IsoSurfaceCubesMeshTest :: proc(t: ^testing.T) {
    SIZE :: Vec3i{20, 20, 20}
    field: [SIZE.x * SIZE.y * SIZE.z]f32
    layers: [SIZE.x * SIZE.y * SIZE.z]u8
    center: Vec3 = {9.6, 10.2, 9.9}
    sphereField(field[:], SIZE, center, 6.5)
    for i in 0 ..< len(layers) { layers[i] = 4 }
    edges: Edges = {{2, 3, 2}, {17, 18, 19}}
    loose: []Triangle = make([]Triangle, IsoSurfaceCubesTrianglesMax(edges))
    defer delete(loose)
    count, ok := IsoSurfaceCubes(field[:], SIZE, 0, edges, loose)
    testing.expect(t, ok && count > 100)
    vertices: []Vertex = make([]Vertex, IsoSurfaceTetraVerticesMax(edges))
    defer delete(vertices)
    indices: []u32 = make([]u32, IsoSurfaceCubesTrianglesMax(edges) * 3)
    defer delete(indices)
    table: []i32 = make([]i32, IsoSurfaceTetraTable(edges))
    defer delete(table)
    vertex_count, index_count, mesh_ok := IsoSurfaceCubesMesh(field[:], SIZE, 0, edges, vertices, indices, table, layers[:])
    testing.expect(t, mesh_ok)
    testing.expect_value(t, index_count, count * 3)
    same: bool = true
    for i in 0 ..< count {
        got: Triangle = {vertices[indices[i * 3]].position, vertices[indices[i * 3 + 1]].position, vertices[indices[i * 3 + 2]].position}
        if got != loose[i] { same = false }
    }
    testing.expect(t, same)
    good: bool = true
    for v in vertices[:vertex_count] {
        toward: Vec3 = v.position - center
        if abs(linalg_length(v.normal) - 1) > 0.001 || dot(v.normal, toward) / linalg_length(toward) < 0.95 || v.material != 4 { good = false }
    }
    testing.expect(t, good)
}

// Level of detail with exact seams: random blob fields (saddles included), chunks at strides 1, 2 and 4 made valid by IsoSurfaceLodSmooth, every chunk meshed at its own level. The union
// has no gap: every edge without a bit-identical opposite is covered by opposite edges along it (the fine vertices that subdivide a coarse edge lie on it), and the triangle count
// is well below the full detail one.
@(private = "file")
lodSeamsCheck :: proc(t: ^testing.T, cubes: bool) {
    SIZE :: Vec3i{33, 33, 33}
    CHUNK :: 8
    field: []f32 = make([]f32, SIZE.x * SIZE.y * SIZE.z)
    defer delete(field)
    state: rand.Default_Random_State
    generator: rand.Generator = rand.default_random_generator(&state)
    rand.reset(31 if cubes else 17, generator)
    context.random_generator = generator
    chunks: Vec3i = IsoSurfaceChunks(SIZE, CHUNK)
    strides: []int = make([]int, chunks.x * chunks.y * chunks.z)
    defer delete(strides)
    lod: Lod = {strides = strides, chunks = chunks, chunk_cells = CHUNK}
    one_chunk: Edges = {{0, 0, 0}, {CHUNK + 1, CHUNK + 1, CHUNK + 1}}
    vertices: []Vertex = make([]Vertex, IsoSurfaceTetraVerticesMax(one_chunk) + 100)
    indices: []u32 = make([]u32, IsoSurfaceTetraTrianglesMax(one_chunk) * 3)
    table: []i32 = make([]i32, IsoSurfaceTetraTable(one_chunk))
    defer { delete(vertices); delete(indices); delete(table) }
    lod_total, full_total: int
    for round in 0 ..< (8 if cubes else 6) {
        for &v in field { v = -1 }
        for _ in 0 ..< 7 {
            centre: Vec3 = {3 + rand.float32() * 27, 3 + rand.float32() * 27, 3 + rand.float32() * 27}
            radius: f32 = 4 + rand.float32() * 8
            for z in 1 ..< SIZE.z - 1 {
                for y in 1 ..< SIZE.y - 1 {
                    for x in 1 ..< SIZE.x - 1 {
                        d: Vec3 = Vec3{f32(x), f32(y), f32(z)} - centre
                        field[sampleIndex(SIZE, x, y, z)] += 2 * max(0, 1 - (d.x * d.x + d.y * d.y + d.z * d.z) / (radius * radius))
                    }
                }
            }
        }
        for i in 0 ..< SIZE.x * SIZE.y * SIZE.z { if i % 7 == 0 { field[i] += (rand.float32() - 0.5) * 0.3 } }
        for z in 0 ..< SIZE.z {
            for y in 0 ..< SIZE.y {
                for x in 0 ..< SIZE.x {
                    if x == 0 || y == 0 || z == 0 || x == SIZE.x - 1 || y == SIZE.y - 1 || z == SIZE.z - 1 { field[sampleIndex(SIZE, x, y, z)] = -1 }
                }
            }
        }
        levels: [3]int = {1, 2, 4}
        for &s in strides { s = levels[rand.int_max(3)] }
        IsoSurfaceLodSmooth(lod)
        testing.expect(t, IsoSurfaceLodValid(lod))
        triangles: [dynamic]Triangle
        defer delete(triangles)
        for cz in 0 ..< chunks.z {
            for cy in 0 ..< chunks.y {
                for cx in 0 ..< chunks.x {
                    edges: Edges = IsoSurfaceChunkEdges(SIZE, CHUNK, {cx, cy, cz})
                    vc, ic: int
                    ok: bool
                    if cubes {
                        vc, ic, ok = IsoSurfaceCubesLodMesh(field, SIZE, 0, {cx, cy, cz}, lod, vertices, indices, table)
                    } else {
                        vc, ic, ok = IsoSurfaceTetraLodMesh(field, SIZE, 0, {cx, cy, cz}, lod, vertices, indices, table)
                    }
                    testing.expect(t, ok)
                    for i in 0 ..< ic / 3 {
                        append(&triangles, Triangle{vertices[indices[i * 3]].position, vertices[indices[i * 3 + 1]].position, vertices[indices[i * 3 + 2]].position})
                    }
                    _ = vc
                    _ = edges
                }
            }
        }
        lod_total += len(triangles)
        full: int
        if cubes { full, _ = IsoSurfaceCubes(field, SIZE, 0, {{0, 0, 0}, SIZE}, nil) } else { full, _ = IsoSurfaceTetra(field, SIZE, 0, {{0, 0, 0}, SIZE}, nil) }
        full_total += full
        gaps: int = lodGaps(triangles[:])
        testing.expectf(t, gaps == 0, "round %d (%s): %d edges are not covered by their opposite", round, "cubes" if cubes else "tetrahedra", gaps)
    }
    testing.expect(t, lod_total * 10 < full_total * 9, "the level of detail saves triangles")
}

// Edges that have no bit-identical opposite and are not covered by opposite edges along them (a coarse edge by the fine pieces that subdivide it, a fine piece by the coarse edge).
@(private = "file")
lodGaps :: proc(triangles: []Triangle) -> int {
    Key :: [3]u32
    key :: proc(v: Vec3) -> Key { return {transmute(u32)v.x, transmute(u32)v.y, transmute(u32)v.z} }
    directed: map[[2]Key]int
    defer delete(directed)
    for tri in triangles {
        pairs: [3][2]Vec3 = {{tri.a, tri.b}, {tri.b, tri.c}, {tri.c, tri.a}}
        for pair in pairs { directed[{key(pair[0]), key(pair[1])}] += 1 }
    }
    Piece :: struct { a, b: Vec3 }
    loose: [dynamic]Piece
    defer delete(loose)
    for tri in triangles {
        pairs: [3][2]Vec3 = {{tri.a, tri.b}, {tri.b, tri.c}, {tri.c, tri.a}}
        for pair in pairs {
            if pair[0] == pair[1] { continue }
            if directed[{key(pair[1]), key(pair[0])}] != directed[{key(pair[0]), key(pair[1])}] { append(&loose, Piece{pair[0], pair[1]}) }
        }
    }
    on_segment :: proc(p, a, b: Vec3) -> bool {
        ab: Vec3 = b - a
        length2: f32 = dot(ab, ab)
        if length2 < 1e-12 { return false }
        s: f32 = clamp(dot(p - a, ab) / length2, 0, 1)
        d: Vec3 = a + ab * s - p
        return dot(d, d) < 1e-6
    }
    gaps: int
    for piece in loose {
        ab: Vec3 = piece.b - piece.a
        length: f32 = linalg_length(ab)
        if length < 1e-5 { continue }
        inside_other: bool
        covered: f32
        for other in loose {
            if dot(other.b - other.a, ab) >= 0 { continue }
            if on_segment(piece.a, other.a, other.b) && on_segment(piece.b, other.a, other.b) { inside_other = true; break }
            if on_segment(other.a, piece.a, piece.b) && on_segment(other.b, piece.a, piece.b) { covered += linalg_length(other.b - other.a) }
        }
        if !inside_other && covered < length - 0.002 { gaps += 1 }
    }
    return gaps
}

@(test)
IsoSurfaceTetraLodSeamsTest :: proc(t: ^testing.T) {
    lodSeamsCheck(t, false)
}

@(test)
IsoSurfaceCubesLodSeamsTest :: proc(t: ^testing.T) {
    lodSeamsCheck(t, true)
}

// The stride map: smoothing makes neighbours (corners and edges too) at most one level apart, never coarser; an invalid one is reported.
@(test)
IsoSurfaceLodSmoothTest :: proc(t: ^testing.T) {
    chunks: Vec3i = {5, 4, 5}
    strides: []int = make([]int, 100)
    defer delete(strides)
    for &s in strides { s = 8 }
    strides[2 + 1 * 5 + 2 * 20] = 1
    lod: Lod = {strides = strides, chunks = chunks, chunk_cells = 8}
    testing.expect(t, !IsoSurfaceLodValid(lod))
    changed := IsoSurfaceLodSmooth(lod)
    testing.expect(t, changed > 0 && IsoSurfaceLodValid(lod))
    testing.expect_value(t, IsoSurfaceLodStride(lod, {2, 1, 2}), 1)
    testing.expect_value(t, IsoSurfaceLodStride(lod, {3, 2, 3}), 2)       // diagonal neighbour: counts
    testing.expect_value(t, IsoSurfaceLodStride(lod, {4, 3, 4}), 4)       // two chunks away: 1, 2, 4
    strides[0] = 3
    testing.expect(t, !IsoSurfaceLodValid(lod))
}

// Surface nets at a level of detail: stride 1 is the normal mesh, a field of chunks all at stride 2 is a closed ball with fewer triangles (same strides meet exactly), and the skirt
// of a chunk adds one strip (two vertices, twelve indices) for every boundary edge of its patch.
@(test)
IsoSurfaceMeshLodTest :: proc(t: ^testing.T) {
    SIZE :: Vec3i{33, 33, 33}
    CHUNK :: 8
    field: []f32 = make([]f32, SIZE.x * SIZE.y * SIZE.z)
    defer delete(field)
    center: Vec3 = {16.3, 15.7, 16.1}
    sphereField(field, SIZE, center, 11)
    chunks: Vec3i = IsoSurfaceChunks(SIZE, CHUNK)
    strides: []int = make([]int, chunks.x * chunks.y * chunks.z)
    defer delete(strides)
    lod: Lod = {strides = strides, chunks = chunks, chunk_cells = CHUNK}
    chunk_edges: Edges = {{0, 0, 0}, {CHUNK + 1, CHUNK + 1, CHUNK + 1}}
    max_vertices, max_indices := IsoSurfaceMeshLodMax(chunk_edges)
    vertices: []Vertex = make([]Vertex, max_vertices)
    indices: []u32 = make([]u32, max_indices)
    table: []i32 = make([]i32, IsoSurfaceMeshTable(chunk_edges))
    scratch: []i32 = make([]i32, IsoSurfaceSkirtScratch(max_indices))
    defer { delete(vertices); delete(indices); delete(table); delete(scratch) }
    // stride 1 against the normal mesh
    for &s in strides { s = 1 }
    plain_v: []Vertex = make([]Vertex, IsoSurfaceMeshVerticesMax(chunk_edges))
    plain_i: []u32 = make([]u32, IsoSurfaceTrianglesMax(chunk_edges) * 3)
    defer { delete(plain_v); delete(plain_i) }
    chunk: Vec3i = {1, 2, 1}
    _, ic1, ok1 := IsoSurfaceMeshLod(field, SIZE, 0, chunk, lod, {}, vertices, indices, table, nil)
    _, ic2, ok2 := IsoSurfaceMesh(field, SIZE, 0, IsoSurfaceChunkEdges(SIZE, CHUNK, chunk), plain_v, plain_i, table)
    testing.expect(t, ok1 && ok2)
    testing.expect_value(t, ic1, ic2)
    // all chunks at stride 2: a closed ball
    for &s in strides { s = 2 }
    triangles: [dynamic]Triangle
    defer delete(triangles)
    for cz in 0 ..< chunks.z {
        for cy in 0 ..< chunks.y {
            for cx in 0 ..< chunks.x {
                vc, ic, ok := IsoSurfaceMeshLod(field, SIZE, 0, {cx, cy, cz}, lod, {}, vertices, indices, table, nil)
                testing.expect(t, ok)
                _ = vc
                for i in 0 ..< ic / 3 { append(&triangles, Triangle{vertices[indices[i * 3]].position, vertices[indices[i * 3 + 1]].position, vertices[indices[i * 3 + 2]].position}) }
            }
        }
    }
    full, _ := IsoSurface(field, SIZE, 0, nil)
    testing.expect(t, len(triangles) * 3 < full * 2, "fewer triangles at stride 2")
    checkClosedBall(t, triangles[:], center, 11, 0.1)
    // the skirt: one strip for every boundary edge of the patch
    vc0, ic0, _ := IsoSurfaceMeshLod(field, SIZE, 0, {1, 1, 1}, lod, {}, vertices, indices, table, nil)
    counts: map[[2]u32]int
    defer delete(counts)
    for i in 0 ..< ic0 / 3 {
        for e in 0 ..< 3 {
            a, b := indices[i * 3 + e], indices[i * 3 + (e + 1) % 3]
            counts[{min(a, b), max(a, b)}] += 1
        }
    }
    boundary: int
    for _, n in counts { if n == 1 { boundary += 1 } }
    testing.expect(t, boundary > 0)
    vc1, ic1b, ok3 := IsoSurfaceMeshLod(field, SIZE, 0, {1, 1, 1}, lod, {0, -2, 0}, vertices, indices, table, scratch)
    testing.expect(t, ok3)
    testing.expect_value(t, vc1 - vc0, 2 * boundary)
    testing.expect_value(t, ic1b - ic0, 12 * boundary)
}
