#+build !js
package terrain_lod

import "core:math"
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

// every unit cell of the plane near the camera is under exactly one piece of the clipmap
@(test)
test_the_clipmap_covers_the_plane_once :: proc(t: ^testing.T) {
    N :: 8
    LODS :: 4
    pieces: [24 + 20 * (LODS - 1)]ClipmapPiece
    for camera in ([][2]f32{{0, 0}, {0.3, 0.7}, {5.5, -3.2}, {-17.9, 22.1}, {40.4, 40.6}, {-100, 3}, {63.99, -64.01}, {1000.5, -2000.25}}) {
        n: int = ClipmapLayout(camera, 1, N, LODS, pieces[:])
        testing.expect_value(t, n, ClipmapPieceCapacity(LODS))
        // the finest cells within the radius the outer ring can cover everywhere
        reach: f32 = f32((2 * N) * (1 << (LODS - 1)))
        for dz in -int(reach) ..< int(reach) {
            for dx in -int(reach) ..< int(reach) {
                px: f32 = math.floor(camera.x) + f32(dx) + 0.5
                pz: f32 = math.floor(camera.y) + f32(dz) + 0.5
                covered: int = 0
                for piece in pieces[:n] {
                    size: [2]int = ClipmapPieceSize(piece.kind, N)
                    if px >= piece.origin.x && px < piece.origin.x + f32(size.x) * piece.scale && pz >= piece.origin.y && pz < piece.origin.y + f32(size.y) * piece.scale { covered += 1 }
                }
                if covered != 1 {
                    testing.expectf(t, false, "camera %v: cell (%v, %v) is under %d pieces", camera, px, pz, covered)
                    return
                }
            }
        }
    }
}

@(test)
test_the_clipmap_only_moves_by_whole_steps :: proc(t: ^testing.T) {
    a, b: [24 + 20 * 2]ClipmapPiece
    na: int = ClipmapLayout({10.1, 20.2}, 1, 8, 3, a[:])
    nb: int = ClipmapLayout({10.9, 20.8}, 1, 8, 3, b[:])
    testing.expect_value(t, na, nb)
    for i in 0 ..< na { testing.expect(t, a[i] == b[i]) }
    testing.expect(t, !ClipmapLayoutNeeded({10.9, 20.8}, {10.1, 20.2}, 1))
    testing.expect(t, ClipmapLayoutNeeded({11.2, 20.2}, {10.1, 20.2}, 1))
    ClipmapLayout({11.1, 20.2}, 1, 8, 3, b[:])
    moved: bool = false
    for i in 0 ..< na { if a[i] != b[i] { moved = true } }
    testing.expect(t, moved)
}

@(test)
test_the_morph_is_zero_inside_and_one_at_the_rim :: proc(t: ^testing.T) {
    testing.expect_value(t, ClipmapMorph(10, 1, 48), f32(0))
    testing.expect_value(t, ClipmapMorph(2 * 48, 1, 48), f32(1))
    testing.expect(t, ClipmapMorph(48 + 4 + 22, 1, 48) > 0.4 && ClipmapMorph(48 + 4 + 22, 1, 48) < 0.6)
    testing.expect_value(t, ClipmapMorph(2 * 48 * 4, 4, 48), f32(1))
}

@(test)
test_grid_indices_face_up_and_cover_the_grid :: proc(t: ^testing.T) {
    out: [6 * 6 * 6]u32
    for alternate in ([]bool{false, true}) {
        n: int = GridIndices(6, 6, alternate, out[:])
        testing.expect_value(t, n, 6 * 6 * 6)
        area: f32 = 0
        for i := 0; i < n; i += 3 {
            a, b, c := int(out[i]), int(out[i + 1]), int(out[i + 2])
            ax, az := f32(a % 7), f32(a / 7)
            cross: f32 = (f32(b / 7) - az) * (f32(c % 7) - ax) - (f32(b % 7) - ax) * (f32(c / 7) - az)
            testing.expect(t, cross > 0)
            area += cross * 0.5
        }
        testing.expect_value(t, area, f32(36))
    }
}

// ---- screen error and height boxes (terrain_lod_error.odin)

@(test)
test_the_ranges_follow_the_screen_error_rule :: proc(t: ^testing.T) {
    params: Params = {width = W, depth = D, cell = 10, max_cells_log2 = 3}
    fov: f32 = math.to_radians(f32(60))
    ParamsScreenError(&params, fov, 1080, 2, 3)
    testing.expect_value(t, params.lod_count, 3)
    scale: f32 = ScreenScale(fov, 1080, 2)
    for i in 0 ..< 3 {
        // a cell of the level above the range shows exactly the error at the range's distance
        testing.expect(t, abs(CellScreenError(&params, i + 1, params.lod_ranges[i], fov, 1080) - 2) < 1e-3)
        testing.expect(t, abs(params.lod_ranges[i] - 10 * f32(int(1) << uint(i + 1)) * scale) < 1e-2)
    }
    // a narrow field of view or a taller screen keeps detail farther out, a larger error allows coarser ground sooner
    narrow: Params = params
    ParamsScreenError(&narrow, math.to_radians(f32(30)), 1080, 2, 3)
    testing.expect(t, narrow.lod_ranges[0] > params.lod_ranges[0])
    tall: Params = params
    ParamsScreenError(&tall, fov, 2160, 2, 3)
    testing.expect(t, abs(tall.lod_ranges[0] - 2 * params.lod_ranges[0]) < 1e-2)
    loose: Params = params
    ParamsScreenError(&loose, fov, 1080, 8, 3)
    testing.expect(t, loose.lod_ranges[0] < params.lod_ranges[0])
}

@(test)
test_no_chosen_level_shows_more_than_the_error :: proc(t: ^testing.T) {
    scratch_levels: [W * D]u8
    scratch_taken: [W * D]bool
    scratch_out: [W * D]Chunk
    params: Params = {width = W, depth = D, cell = 10, max_cells_log2 = 3}
    fov: f32 = math.to_radians(f32(60))
    ParamsScreenError(&params, fov, 720, 3, 3)
    for camera in ([][3]f32{{5, 4, 5}, {160, 30, 120}, {315, 0, 235}}) {
        n: int = Select(&params, camera, scratch_levels[:], scratch_taken[:], scratch_out[:])
        testing.expect(t, n > 0)
        for cz in 0 ..< D {
            for cx in 0 ..< W {
                lod: int = int(scratch_levels[cz * W + cx])
                if lod == 0 || lod == params.lod_count { continue }
                low: [2]f32 = {f32(cx) * 10, f32(cz) * 10}
                dx: f32 = max(low.x - camera.x, 0, camera.x - (low.x + 10))
                dz: f32 = max(low.y - camera.z, 0, camera.z - (low.y + 10))
                distance: f32 = math.sqrt(dx * dx + camera.y * camera.y + dz * dz)
                // the neighbour rule only ever makes a level finer, so the error stays under the limit
                testing.expect(t, CellScreenError(&params, lod, distance, fov, 720) <= 3 + 1e-3)
            }
        }
    }
}

boundsSurface :: proc(user: rawptr, low, high: [2]f32) -> (lowest, highest: f32) {
    // a bumpy ground: the box of a rectangle is the extremes of the corners and the middle
    f :: proc(x, z: f32) -> f32 { return 40 * math.sin(x * 0.05) * math.cos(z * 0.07) + 0.1 * x }
    points: [5][2]f32 = {low, {high.x, low.y}, {low.x, high.y}, high, (low + high) * 0.5}
    lowest, highest = math.INF_F32, -math.INF_F32
    for p in points {
        h: f32 = f(p.x, p.y)
        lowest, highest = min(lowest, h), max(highest, h)
    }
    return
}

@(test)
test_bounds_hold_every_cell_and_never_shrink_a_rectangle :: proc(t: ^testing.T) {
    storage: [W * D * 4]f32
    bounds: Bounds
    BoundsInit(&bounds, W, D, 10, {0, 0}, 4, storage[:], boundsSurface)
    // one cell: exact
    for cz in 0 ..< D {
        for cx in 0 ..< W {
            low: [2]f32 = {f32(cx) * 10, f32(cz) * 10}
            lowest, highest := BoundsRange(&bounds, low, low + 10)
            exact_low, exact_high := boundsSurface(nil, low, low + 10)
            testing.expect_value(t, lowest, exact_low)
            testing.expect_value(t, highest, exact_high)
        }
    }
    // any rectangle: the answer holds the union of its cells
    rectangles: [][4]f32 = {{0, 0, 320, 240}, {15, 22, 133, 99}, {100, 100, 101, 101}, {250, 200, 400, 300}, {-30, -30, 25, 25}}
    for r in rectangles {
        lowest, highest := BoundsRange(&bounds, {r[0], r[1]}, {r[2], r[3]})
        for cz in max(int(r[1] / 10), 0) ..< min(int(math.ceil(r[3] / 10)), D) {
            for cx in max(int(r[0] / 10), 0) ..< min(int(math.ceil(r[2] / 10)), W) {
                low: [2]f32 = {f32(cx) * 10, f32(cz) * 10}
                cell_low, cell_high := boundsSurface(nil, low, low + 10)
                testing.expect(t, lowest <= cell_low && highest >= cell_high)
            }
        }
    }
    // off the grid
    lowest, highest := BoundsRange(&bounds, {-100, -100}, {-50, -50})
    testing.expect(t, lowest == 0 && highest == 0)
}

@(test)
test_select_with_bounds_equals_select_with_the_range_proc :: proc(t: ^testing.T) {
    scratch_levels: [2][W * D]u8
    scratch_taken: [W * D]bool
    scratch_out: [W * D]Chunk
    storage: [W * D * 4]f32
    bounds: Bounds
    BoundsInit(&bounds, W, D, 10, {0, 0}, 4, storage[:], boundsSurface)
    direct: Params = testParams()
    direct.range = boundsSurface
    via: Params = testParams()
    via.range, via.range_user = BoundsRange, &bounds
    for camera in ([][3]f32{{5, 0, 5}, {160, 90, 120}, {315, 20, 235}}) {
        a: int = Select(&direct, camera, scratch_levels[0][:], scratch_taken[:], scratch_out[:])
        b: int = Select(&via, camera, scratch_levels[1][:], scratch_taken[:], scratch_out[:])
        testing.expect_value(t, a, b)
        testing.expect(t, scratch_levels[0] == scratch_levels[1])
    }
}

@(test)
test_bounds_refresh_follows_a_change_of_the_ground :: proc(t: ^testing.T) {
    storage: [W * D * 4]f32
    bounds: Bounds
    raise: f32 = 0
    ground :: proc(user: rawptr, low, high: [2]f32) -> (lowest, highest: f32) {
        raise: ^f32 = cast(^f32)user
        return 0, (raise^ if low.x < 50 else 0)
    }
    BoundsInit(&bounds, W, D, 10, {0, 0}, 4, storage[:], ground, &raise)
    _, before := BoundsRange(&bounds, {0, 0}, {320, 240})
    testing.expect_value(t, before, 0)
    raise = 77
    BoundsRefresh(&bounds, {0, 0}, {30, 30}, ground, &raise)
    _, after := BoundsRange(&bounds, {0, 0}, {320, 240})
    testing.expect_value(t, after, 77)
    _, elsewhere := BoundsRange(&bounds, {200, 100}, {260, 160})
    testing.expect_value(t, elsewhere, 0)
}

// ---- clipmap vertex shift and meshes (terrain_lod_clipmap_mesh.odin)

@(test)
test_a_morphed_vertex_lands_on_the_coarser_grid :: proc(t: ^testing.T) {
    for first in ([]bool{true, false}) {
        for scale in ([]f32{1, 2, 4}) {
            for iz in -9 ..= 9 {
                for ix in -9 ..= 9 {
                    world: [2]f32 = {f32(ix), f32(iz)} * scale
                    m: ClipmapShift = ClipmapMorphed(world, {0.3, -0.7}, scale, 16, first)
                    testing.expect_value(t, m.start, world)
                    // every end is an even vertex of the ring: the grid of the ring outside, which has twice the spacing
                    ex: f32 = m.end.x / scale
                    ez: f32 = m.end.y / scale
                    testing.expect(t, ex == math.round(ex) && ez == math.round(ez))
                    testing.expect(t, int(ex) % 2 == 0 && int(ez) % 2 == 0)
                    // never farther than one step of the ring
                    testing.expect(t, abs(m.end.x - world.x) <= scale + 1e-4 && abs(m.end.y - world.y) <= scale + 1e-4)
                    // an even vertex does not move
                    if ix % 2 == 0 && iz % 2 == 0 { testing.expect_value(t, m.end, world) }
                }
            }
        }
    }
}

@(test)
test_the_morph_factor_grows_toward_the_edge_of_the_ring :: proc(t: ^testing.T) {
    camera: [2]f32 = {10, 20}
    near: ClipmapShift = ClipmapMorphed(camera + {5, 3}, camera, 1, 16, false)
    edge: ClipmapShift = ClipmapMorphed(camera + {40, 3}, camera, 1, 16, false)
    mid: ClipmapShift = ClipmapMorphed(camera + {26, -3}, camera, 1, 16, false)
    testing.expect_value(t, near.t, 0)
    testing.expect_value(t, edge.t, 1)
    testing.expect(t, mid.t > 0 && mid.t < 1)
    testing.expect_value(t, mid.t, ClipmapMorph(26, 1, 16))
}

@(test)
test_the_clipmap_meshes_are_whole_grids_facing_up :: proc(t: ^testing.T) {
    N :: 8
    need_vertices, need_indices := ClipmapMeshCapacity(N)
    vertices: [dynamic]ClipmapVertex
    indices: [dynamic]u32
    resize(&vertices, need_vertices)
    resize(&indices, need_indices)
    defer delete(vertices)
    defer delete(indices)
    meshes: [2][ClipmapKind]ClipmapMeshRange
    testing.expect(t, ClipmapMeshes(N, vertices[:], indices[:], &meshes))
    // too short a buffer writes nothing and says so
    testing.expect(t, !ClipmapMeshes(N, vertices[:need_vertices - 1], indices[:], &meshes))
    vertex_total, index_total: int
    for variant in 0 ..< 2 {
        for kind in ClipmapKind {
            m: ClipmapMeshRange = meshes[variant][kind]
            size: [2]int = ClipmapPieceSize(kind, N)
            testing.expect_value(t, m.vertex_count, (size.x + 1) * (size.y + 1))
            testing.expect_value(t, m.index_count, size.x * size.y * 6)
            testing.expect_value(t, m.first_vertex, vertex_total)
            testing.expect_value(t, m.first_index, index_total)
            vertex_total += m.vertex_count
            index_total += m.index_count
            area: f32 = 0
            for i := 0; i < m.index_count; i += 3 {
                a: ClipmapVertex = vertices[m.first_vertex + int(indices[m.first_index + i])]
                b: ClipmapVertex = vertices[m.first_vertex + int(indices[m.first_index + i + 1])]
                c: ClipmapVertex = vertices[m.first_vertex + int(indices[m.first_index + i + 2])]
                // normal y of the triangle: positive is up
                cross_y: f32 = (b.z - a.z) * (c.x - a.x) - (b.x - a.x) * (c.z - a.z)
                testing.expect(t, cross_y > 0)
                area += cross_y * 0.5
            }
            testing.expect(t, abs(area - f32(size.x * size.y)) < 1e-3)
        }
    }
    testing.expect_value(t, vertex_total, need_vertices)
    testing.expect_value(t, index_total, need_indices)
    testing.expect_value(t, ClipmapPieceVariant({lod = 0}), 0)
    testing.expect_value(t, ClipmapPieceVariant({lod = 2}), 1)
}
