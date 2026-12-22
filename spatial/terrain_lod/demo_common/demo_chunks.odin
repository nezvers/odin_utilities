#+private file
package demo_common

import "core:fmt"
import tl ".."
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

// A terrain of 64 x 64 base cells of 16 m seen from above. The camera is the mouse. Each chunk is one square (a fill by level, 0 bright and near, 3 dark and far); an orange edge is a
// flagged side: the chunk collapses that edge to the spacing of its coarser neighbour. The numbers compare the triangles of all chunks (stitched meshes of 8 quads a base cell, halved
// per level) with the whole terrain at the finest level. W/S change how far the levels reach.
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
reach: f32 = 1

init :: proc(ctx: ^kit.Context) {
    ctx.background = {30, 32, 36, 255}
    params = {width = SIDE, depth = SIDE, cell = CELL, max_cells_log2 = 3}
    camera = {SIDE * CELL * 0.25, SIDE * CELL * 0.5}
    reach = 1
    refresh()
}

refresh :: proc() {
    tl.ParamsLods(&params, {80 * reach, 200 * reach, 420 * reach})
    chunk_count = tl.Select(&params, camera, levels[:], taken[:], chunks[:])
    triangles = 0
    for chunk in chunks[:chunk_count] {
        triangles += tl.ChunkIndices(tl.ChunkSegments(chunk, BASE_SEGMENTS), chunk.edges, indices[:]) / 3
    }
}

update :: proc(ctx: ^kit.Context) {
    if kit.KeyPressed(&ctx.input, .W) { reach = min(reach * 1.5, 6) }
    if kit.KeyPressed(&ctx.input, .S) { reach = max(reach / 1.5, 0.3) }
    mouse: kit.Vec2 = (ctx.input.mouse_position - OFFSET) / PIXELS * CELL
    if mouse.x >= 0 && mouse.y >= 0 && mouse.x < SIDE * CELL && mouse.y < SIDE * CELL { camera = mouse }
    refresh()
}

draw :: proc(ctx: ^kit.Context) {
    shades := [4]kit.Color{{120, 220, 120, 255}, {80, 170, 110, 255}, {50, 120, 100, 255}, {35, 80, 90, 255}}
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
    kit.DrawText(ctx, "chunks: the mouse is the camera, W/S change how far the levels reach", {20, 10}, 20, kit.WHITE)
    uniform: int = SIDE * SIDE * BASE_SEGMENTS * BASE_SEGMENTS * 2
    x: f32 = 20 + SIDE * PIXELS + 30
    kit.DrawText(ctx, fmt.tprintf("chunks     %d  (cells %d)", chunk_count, SIDE * SIDE), {x, 80}, 20, kit.WHITE)
    kit.DrawText(ctx, fmt.tprintf("triangles  %d", triangles), {x, 110}, 20, kit.WHITE)
    kit.DrawText(ctx, fmt.tprintf("all fine   %d  (%.0f times more)", uniform, f32(uniform) / f32(max(triangles, 1))), {x, 140}, 20, kit.WHITE)
    kit.DrawText(ctx, "bright: level 0 .. dark: level 3", {x, 190}, 18, kit.LIGHT_GRAY)
    kit.DrawText(ctx, "orange edge: collapsed to the coarser neighbour", {x, 214}, 18, {255, 150, 30, 255})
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
    kit.Capture("chunks_end"),
    kit.Wait(1),
}
