#+private file
package demo_common

import "core:fmt"
import "core:math"
import tl ".."
import hm "../../heightmap"
import kit "../../../demo_kit"

@(private = "package")
demo_chunks: kit.Demo = {
    name = "chunks",
    init = init,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

// A terrain of 64 x 64 base cells of 16 m (a heightmap of hills) seen from above. The camera is the mouse, E/Q raise and lower it: the level of a cell comes from the distance to its box
// with the heights of the heightmap, so a high camera sees coarser chunks and a hill the camera looks at from above keeps its detail. Each chunk is one square (a fill by level, 0 bright and near, 3 dark and far); an orange edge is a
// flagged side: the chunk collapses that edge to the spacing of its coarser neighbour. The numbers compare the triangles of all chunks (stitched meshes of 8 quads a base cell, halved
// per level) with the whole terrain at the finest level. W/S change how far the levels reach. M switches the rule: fixed ranges, or the screen error (`ParamsScreenError`: a level is
// used while a cell of the next level would show more than 120 pixels, W/S scale the error), with the heights read from a pyramid of boxes (`Bounds`) instead of the heightmap.
SIDE :: 64
PIXELS :: 10.0
OFFSET :: kit.Vec2{20, 60}
CELL :: 16.0
BASE_SEGMENTS :: 8

params: tl.Params
levels: [SIDE * SIDE]u8
taken: [SIDE * SIDE]bool
chunks: [SIDE * SIDE]tl.Chunk
indices: [64 * 64 * 6]u32
chunk_count: int
triangles: int
camera: [2]f32
camera_y: f32 = 60
before_count: int
reach: f32 = 1
SAMPLES :: 129
heights: [SAMPLES * SAMPLES]f32
ground: hm.Heightmap
bounds: tl.Bounds
bounds_storage: [SIDE * SIDE * 4]f32
by_error: bool
FOV :: 1.0471976      // 60 degrees
SCREEN :: 540.0       // pixels the view is tall
ERROR :: 120.0        // pixels a cell may show before the next level takes over

groundRange :: proc(user: rawptr, low, high: [2]f32) -> (f32, f32) { return hm.HeightmapRegionBounds(&ground, low, high) }

init :: proc(ctx: ^kit.Context) {
    ctx.background = {30, 32, 36, 255}
    params = {width = SIDE, depth = SIDE, cell = CELL, max_cells_log2 = 3}
    camera = {SIDE * CELL * 0.25, SIDE * CELL * 0.5}
    reach = 1
    camera_y = 60
    hm.HeightmapInit(&ground, heights[:], SAMPLES, SAMPLES, SIDE * CELL / f32(SAMPLES - 1))
    for iz in 0 ..< SAMPLES {
        for ix in 0 ..< SAMPLES {
            x: f32 = f32(ix) * 0.09
            z: f32 = f32(iz) * 0.09
            hm.HeightmapSet(&ground, ix, iz, 60 + 55 * math.sin(x * 0.8 + 0.5) * math.cos(z * 0.7) + 25 * math.sin(x * 2.1 + z * 1.7))
        }
    }
    hm.HeightmapRefresh(&ground)
    tl.BoundsInit(&bounds, SIDE, SIDE, CELL, {}, 4, bounds_storage[:], groundRange)
    params.range, params.range_user = tl.BoundsRange, &bounds
    by_error = false
    refresh()
}

refresh :: proc() {
    if by_error { tl.ParamsScreenError(&params, FOV, SCREEN, ERROR / reach, 3) } else { tl.ParamsLods(&params, {80 * reach, 200 * reach, 420 * reach}) }
    chunk_count = tl.Select(&params, {camera.x, camera_y, camera.y}, levels[:], taken[:], chunks[:])
    triangles = 0
    for chunk in chunks[:chunk_count] {
        triangles += tl.ChunkIndices(tl.ChunkSegments(chunk, BASE_SEGMENTS), chunk.edges, indices[:]) / 3
    }
}

update :: proc(ctx: ^kit.Context) {
    if kit.KeyPressed(&ctx.input, .W) { reach = min(reach * 1.5, 6) }
    if kit.KeyPressed(&ctx.input, .S) { reach = max(reach / 1.5, 0.3) }
    if kit.KeyPressed(&ctx.input, .M) { by_error = !by_error }
    if kit.KeyPressed(&ctx.input, .E) { camera_y = min(camera_y + 60, 600) }
    if kit.KeyPressed(&ctx.input, .Q) { camera_y = max(camera_y - 60, 0) }
    mouse: kit.Vec2 = (ctx.input.mouse_position - OFFSET) / PIXELS * CELL
    if mouse.x >= 0 && mouse.y >= 0 && mouse.x < SIDE * CELL && mouse.y < SIDE * CELL { camera = mouse }
    refresh()
}

draw :: proc(ctx: ^kit.Context) {
    for z in 0 ..< SIDE {
        for x in 0 ..< SIDE {
            h, _ := hm.HeightmapHeight(&ground, (f32(x) + 0.5) * CELL, (f32(z) + 0.5) * CELL)
            g: u8 = u8(math.clamp(h * 1.6, 0, 255))
            kit.DrawRect(ctx, {OFFSET.x + f32(x) * PIXELS, OFFSET.y + f32(z) * PIXELS, PIXELS, PIXELS}, {g / 3, g / 2, g / 3, 255})
        }
    }
    shades := [4]kit.Color{{120, 240, 120, 150}, {80, 190, 140, 150}, {50, 130, 170, 150}, {40, 70, 200, 150}}
    for chunk in chunks[:chunk_count] {
        size: f32 = f32(chunk.cells) * PIXELS
        at: kit.Vec2 = OFFSET + kit.Vec2{f32(chunk.x), f32(chunk.z)} * PIXELS
        kit.DrawRect(ctx, {at.x, at.y, size, size}, shades[min(int(chunk.lod), 3)])
        kit.DrawRectOutline(ctx, {at.x, at.y, size, size}, 1, {20, 24, 28, 255})
        orange: kit.Color = {255, 150, 30, 255}
        if .West in chunk.edges { kit.DrawLine(ctx, at, at + {0, size}, 3, orange) }
        if .East in chunk.edges { kit.DrawLine(ctx, at + {size, 0}, at + {size, size}, 3, orange) }
        if .North in chunk.edges { kit.DrawLine(ctx, at, at + {size, 0}, 3, orange) }
        if .South in chunk.edges { kit.DrawLine(ctx, at + {0, size}, at + {size, size}, 3, orange) }
    }
    eye: kit.Vec2 = OFFSET + camera / CELL * PIXELS
    kit.DrawCircle(ctx, eye, 6, kit.WHITE)
    kit.DrawText(ctx, "chunks: the mouse is the camera, W/S reach, E/Q camera height, M rule", {20, 10}, 20, kit.WHITE)
    uniform: int = SIDE * SIDE * BASE_SEGMENTS * BASE_SEGMENTS * 2
    x: f32 = 20 + SIDE * PIXELS + 30
    kit.DrawText(ctx, fmt.tprintf("chunks     %d  (cells %d)", chunk_count, SIDE * SIDE), {x, 80}, 20, kit.WHITE)
    kit.DrawText(ctx, fmt.tprintf("triangles  %d", triangles), {x, 110}, 20, kit.WHITE)
    kit.DrawText(ctx, fmt.tprintf("all fine   %d  (%.0f times more)", uniform, f32(uniform) / f32(max(triangles, 1))), {x, 140}, 20, kit.WHITE)
    kit.DrawText(ctx, fmt.tprintf("camera height %.0f m", camera_y), {x, 170}, 20, kit.WHITE)
    rule: string = fmt.tprintf("rule: screen error %.0f px, ranges %.0f %.0f %.0f m", ERROR / reach, params.lod_ranges[0], params.lod_ranges[1], params.lod_ranges[2]) if by_error else "rule: fixed ranges"
    kit.DrawText(ctx, rule, {x, 194}, 18, kit.WHITE)
    kit.DrawText(ctx, "bright: level 0 .. dark: level 3", {x, 222}, 18, kit.LIGHT_GRAY)
    kit.DrawText(ctx, "orange edge: collapsed to the coarser neighbour", {x, 246}, 18, {255, 150, 30, 255})
}

// every cell is in one chunk, and no chunk has a side that is both finer and coarser than its neighbours
rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        area: i32 = 0
        for chunk in chunks[:chunk_count] { area += chunk.cells * chunk.cells }
        return area == SIDE * SIDE
    }, "the chunks cover every cell once"),
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        for z in 0 ..< SIDE {
            for x in 0 ..< SIDE {
                if x + 1 < SIDE && abs(int(levels[z * SIDE + x]) - int(levels[z * SIDE + x + 1])) > 1 { return false }
                if z + 1 < SIDE && abs(int(levels[z * SIDE + x]) - int(levels[(z + 1) * SIDE + x])) > 1 { return false }
            }
        }
        return true
    }, "neighbouring cells are never more than one level apart"),
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        if !by_error { return true }
        // a cell of level 1 and up never shows more than the error (the neighbour rule only makes levels finer)
        for z in 0 ..< SIDE {
            for x in 0 ..< SIDE {
                lod: int = int(levels[z * SIDE + x])
                if lod == 0 || lod == params.lod_count { continue }
                low: [2]f32 = {f32(x), f32(z)} * CELL
                lowest, highest := hm.HeightmapRegionBounds(&ground, low, low + CELL)
                dx: f32 = max(low.x - camera.x, 0, camera.x - (low.x + CELL))
                dz: f32 = max(low.y - camera.y, 0, camera.y - (low.y + CELL))
                dy: f32 = max(lowest - camera_y, 0, camera_y - highest)
                if tl.CellScreenError(&params, lod, math.sqrt(dx * dx + dy * dy + dz * dz), FOV, SCREEN) > ERROR / reach + 0.01 { return false }
            }
        }
        return true
    }, "in the screen error rule no cell shows more than the error"),
}

script: []kit.Step = {
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return chunk_count > 20 && chunk_count < SIDE * SIDE / 4 }, "the far terrain is merged into a few chunks"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return triangles * 4 < SIDE * SIDE * BASE_SEGMENTS * BASE_SEGMENTS * 2 }, "fewer than a quarter of the triangles of the finest terrain"),
    kit.Capture("chunks_start"),
    kit.Wait(1),
    kit.MoveTo({20 + 50 * PIXELS, 60 + 12 * PIXELS}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        for chunk in chunks[:chunk_count] { if chunk.lod == 0 && chunk.x >= 44 && chunk.x <= 52 && chunk.z >= 8 && chunk.z <= 14 { return true } }
        return false
    }, "the chunks next to the camera are the finest"),
    kit.Tap(.W),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return reach > 1.4 }, "W lets the levels reach further"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { before_count = chunk_count; return true }, "remember the chunks"),
    kit.Tap(.E),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return camera_y > 100 && chunk_count < before_count }, "a higher camera sees coarser chunks"),
    kit.Capture("chunks_end"),
    kit.Wait(1),
    kit.Tap(.M),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return by_error && params.lod_ranges[1] > params.lod_ranges[0] * 1.9 }, "M picks the screen error rule: each range is twice the one before"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return chunk_count > 10 && chunk_count < SIDE * SIDE / 2 }, "the rule still merges the far terrain"),
    kit.Capture("chunks_error"),
    kit.Wait(1),
}
