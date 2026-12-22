#+build !js
package terrain_lod

import "core:testing"
import geo "../geometry3d"

W :: 32
D :: 24

testParams :: proc() -> Params {
    params: Params = {width = W, depth = D, cell = 10, max_cells_log2 = 3}
    ParamsLods(&params, {40, 90, 200})
    return params
}

@(test)
test_every_cell_is_in_exactly_one_chunk_and_levels_are_one_apart :: proc(t: ^testing.T) {
    scratch_levels: [W * D]u8
    scratch_taken: [W * D]bool
    scratch_out: [W * D]Chunk
    params: Params = testParams()
    for camera in ([][3]f32{{5, 0, 5}, {160, 0, 120}, {315, 0, 235}, {-50, 0, 100}, {1000, 0, 1000}}) {
        n: int = Select(&params, camera, scratch_levels[:], scratch_taken[:], scratch_out[:])
        covered: [W * D]int
        for chunk in scratch_out[:n] {
            testing.expect(t, chunk.cells & (chunk.cells - 1) == 0 && chunk.cells <= 8)
            testing.expect(t, chunk.x % chunk.cells == 0 && chunk.z % chunk.cells == 0)
            for z in chunk.z ..< chunk.z + chunk.cells {
                for x in chunk.x ..< chunk.x + chunk.cells {
                    covered[int(z) * W + int(x)] += 1
                    testing.expect_value(t, scratch_levels[int(z) * W + int(x)], chunk.lod)
                }
            }
        }
        for c in covered { testing.expect_value(t, c, 1) }
        for z in 0 ..< D {
            for x in 0 ..< W {
                if x + 1 < W { testing.expect(t, abs(int(scratch_levels[z * W + x]) - int(scratch_levels[z * W + x + 1])) <= 1) }
                if z + 1 < D { testing.expect(t, abs(int(scratch_levels[z * W + x]) - int(scratch_levels[(z + 1) * W + x])) <= 1) }
            }
        }
    }
}

@(test)
test_the_level_grows_with_distance_and_far_cells_merge :: proc(t: ^testing.T) {
    scratch_levels: [W * D]u8
    scratch_taken: [W * D]bool
    scratch_out: [W * D]Chunk
    params: Params = testParams()
    n: int = Select(&params, {5, 0, 5}, scratch_levels[:], scratch_taken[:], scratch_out[:])
    testing.expect_value(t, scratch_levels[0], u8(0))
    testing.expect_value(t, scratch_levels[(D - 1) * W + W - 1], u8(3))
    testing.expect(t, n < W * D / 4)                                 // the far field is a few big chunks
    biggest: i32 = 0
    for chunk in scratch_out[:n] { biggest = max(biggest, chunk.cells) }
    testing.expect_value(t, biggest, i32(8))
    // a camera far outside: everything the farthest level, the largest chunks only
    n = Select(&params, {5000, 0, 5000}, scratch_levels[:], scratch_taken[:], scratch_out[:])
    testing.expect_value(t, n, (W / 8) * (D / 8))
}

@(test)
test_a_flag_is_set_exactly_where_a_neighbour_is_coarser :: proc(t: ^testing.T) {
    scratch_levels: [W * D]u8
    scratch_taken: [W * D]bool
    scratch_out: [W * D]Chunk
    params: Params = testParams()
    for camera in ([][3]f32{{5, 0, 5}, {160, 0, 120}, {200, 0, 40}}) {
        n: int = Select(&params, camera, scratch_levels[:], scratch_taken[:], scratch_out[:])
        for chunk in scratch_out[:n] {
            for edge in Edge {
                coarser, finer, total: int
                for k in 0 ..< int(chunk.cells) {
                    x, z: int
                    switch edge {
                    case .West:  x, z = int(chunk.x) - 1, int(chunk.z) + k
                    case .East:  x, z = int(chunk.x + chunk.cells), int(chunk.z) + k
                    case .North: x, z = int(chunk.x) + k, int(chunk.z) - 1
                    case .South: x, z = int(chunk.x) + k, int(chunk.z + chunk.cells)
                    }
                    if x < 0 || z < 0 || x >= W || z >= D { continue }
                    total += 1
                    other: u8 = scratch_levels[z * W + x]
                    if other > chunk.lod { coarser += 1 }
                    if other < chunk.lod { finer += 1 }
                }
                // a coarser neighbour is along the whole side or nowhere on it: a crack is a flag that is missing or only half there
                testing.expect(t, coarser == 0 || coarser == total)
                testing.expect_value(t, edge in chunk.edges, coarser > 0)
                _ = finer
            }
        }
    }
}

@(test)
test_culling_drops_chunks_but_not_levels :: proc(t: ^testing.T) {
    scratch_levels: [W * D]u8
    scratch_taken: [W * D]bool
    scratch_out: [W * D]Chunk
    params: Params = testParams()
    all: int = Select(&params, {100, 0, 100}, scratch_levels[:], scratch_taken[:], scratch_out[:])
    levels_before: [W * D]u8 = scratch_levels
    left: int = Select(&params, {100, 0, 100}, scratch_levels[:], scratch_taken[:], scratch_out[:], proc(user: rawptr, low, high: [2]f32) -> bool { return low.x < 160 })
    testing.expect(t, left > 0 && left < all)
    testing.expect(t, levels_before == scratch_levels)
    for chunk in scratch_out[:left] { testing.expect(t, f32(chunk.x) * 10 < 160) }
}

@(test)
test_a_chunk_mesh_covers_its_square_once_facing_up :: proc(t: ^testing.T) {
    indices: [16 * 16 * 6]u32
    for edges in ([]Edges{{}, {.West}, {.East, .North}, {.West, .East, .North, .South}}) {
        for segments in ([]int{2, 4, 8, 16}) {
            n: int = ChunkIndices(segments, edges, indices[:])
            stride: int = segments + 1
            area: f32 = 0
            for i := 0; i < n; i += 3 {
                a, b, c := int(indices[i]), int(indices[i + 1]), int(indices[i + 2])
                ax, az := f32(a % stride), f32(a / stride)
                bx, bz := f32(b % stride), f32(b / stride)
                cx, cz := f32(c % stride), f32(c / stride)
                // (b - a) x (c - a), the y part: positive is facing up
                cross: f32 = (bz - az) * (cx - ax) - (bx - ax) * (cz - az)
                testing.expect(t, cross > 0)
                area += cross * 0.5
            }
            testing.expect_value(t, area, f32(segments * segments))
            // a flagged edge uses only the even vertices of that edge
            for i in 0 ..< n {
                x, z: int = int(indices[i]) % stride, int(indices[i]) / stride
                if .West in edges && x == 0 { testing.expect(t, z % 2 == 0) }
                if .East in edges && x == segments { testing.expect(t, z % 2 == 0) }
                if .North in edges && z == 0 { testing.expect(t, x % 2 == 0) }
                if .South in edges && z == segments { testing.expect(t, x % 2 == 0) }
            }
        }
    }
}

@(test)
test_a_stitched_edge_has_the_vertices_of_the_coarser_neighbour :: proc(t: ^testing.T) {
    // a fine chunk of 16 quads beside a coarse chunk of 8: the fine edge keeps the even vertices, 9 of them, the coarse edge has 9
    fine: [16 * 16 * 6]u32
    n: int = ChunkIndices(16, {.East}, fine[:])
    used: [17]bool
    for i in 0 ..< n { if int(fine[i]) % 17 == 16 { used[int(fine[i]) / 17] = true } }
    count: int = 0
    for u in used { if u { count += 1 } }
    testing.expect_value(t, count, 9)
}

@(test)
test_segments_follow_the_size_and_the_level :: proc(t: ^testing.T) {
    testing.expect_value(t, ChunkSegments({cells = 1, lod = 0}, 8), 8)
    testing.expect_value(t, ChunkSegments({cells = 4, lod = 0}, 8), 32)
    testing.expect_value(t, ChunkSegments({cells = 4, lod = 2}, 8), 8)
    testing.expect_value(t, ChunkSegments({cells = 1, lod = 5}, 8), 2)
}

@(test)
test_the_clipmap_rings_stay_on_their_grid :: proc(t: ^testing.T) {
    rings: [5]ClipmapRing
    for cx in -40 ..< 40 {
        camera: [2]f32 = {f32(cx) * 0.7, f32(cx) * -0.4 + 3}
        ClipmapSnap(camera, 1, rings[:])
        for ring, l in rings {
            step: f32 = f32(int(2) << uint(l))
            testing.expect_value(t, ring.scale, f32(int(1) << uint(l)))
            testing.expect(t, ring.centre.x / step == f32(int(ring.centre.x / step)))
            testing.expect(t, ring.centre.y / step == f32(int(ring.centre.y / step)))
            // the centre is within a step of the camera: a ring never trails the camera
            testing.expect(t, abs(ring.centre.x - camera.x) <= step && abs(ring.centre.y - camera.y) <= step)
        }
    }
}

@(test)
test_height_changes_the_level_of_a_cell :: proc(t: ^testing.T) {
    scratch_levels: [W * D]u8
    scratch_taken: [W * D]bool
    scratch_out: [W * D]Chunk
    params: Params = testParams()
    Select(&params, {5, 0, 5}, scratch_levels[:], scratch_taken[:], scratch_out[:])
    flat: u8 = scratch_levels[0]
    // the camera 150 m up over flat ground: the whole terrain is at least that far, level 2 and up
    Select(&params, {5, 150, 5}, scratch_levels[:], scratch_taken[:], scratch_out[:])
    testing.expect(t, scratch_levels[0] > flat)
    // a ridge as high as the camera in the cells around (200, 200): those cells are near again
    params.range = proc(user: rawptr, low, high: [2]f32) -> (f32, f32) {
        if low.x >= 190 && high.x <= 230 && low.y >= 190 && high.y <= 230 { return 140, 150 }
        return 0, 0
    }
    Select(&params, {200, 150, 200}, scratch_levels[:], scratch_taken[:], scratch_out[:])
    testing.expect_value(t, scratch_levels[19 * W + 19], u8(0))
}

@(test)
test_the_view_hook_keeps_what_the_frustum_sees :: proc(t: ^testing.T) {
    view: View = {frustum = geo.FrustumFromCamera({0, 300, 0}, {1, 0, 0}, {0, 1, 0}, 1.0, 1.5, 0.1, 400)}
    testing.expect(t, !ViewVisible(&view, {50, -5}, {60, 5}))        // flat ground 300 m below, ahead: under the view
    testing.expect(t, !ViewVisible(&view, {-80, -5}, {-70, 5}))      // behind
    testing.expect(t, !ViewVisible(&view, {50, 200}, {60, 210}))     // far to the side
    view.range = proc(user: rawptr, low, high: [2]f32) -> (f32, f32) { return 0, 320 }
    testing.expect(t, ViewVisible(&view, {50, -5}, {60, 5}))         // a ridge that reaches the camera's height is in the view
    view.range = proc(user: rawptr, low, high: [2]f32) -> (f32, f32) { return 0, 0 }
    view.pad = 320
    testing.expect(t, ViewVisible(&view, {50, -5}, {60, 5}))         // so are tall things standing on it
}
