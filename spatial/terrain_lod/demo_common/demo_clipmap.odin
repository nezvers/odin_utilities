#+private file
package demo_common

import "core:fmt"
import tl ".."
import kit "../../../demo_kit"

@(private = "package")
demo_clipmap: kit.Demo = {
    name = "clipmap",
    init = init,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

// The pieces of a Terrain3D clipmap (4 rings, meshes of 8 quads) seen from above, two pixels to a vertex step of the finest ring. The camera is the mouse. The layout is made again only when the
// camera has moved a whole step; the rings slide in steps of their own size. Orange strips are the edges that bridge two rings, the lighter pieces are fills and trims.
N :: 8
LODS :: 4
SCALE :: 2.0
OFFSET :: kit.Vec2{20, 60}
CENTRE :: 320.0                      // the map is 320 vertex steps wide

pieces: [24 + 20 * (LODS - 1)]tl.ClipmapPiece
piece_count: int
last: [2]f32
camera: [2]f32
layouts: int
quads: int

init :: proc(ctx: ^kit.Context) {
    ctx.background = {28, 30, 34, 255}
    camera = {CENTRE * 0.5, CENTRE * 0.5}
    layouts = 0
    refresh()
}

refresh :: proc() {
    piece_count = tl.ClipmapLayout(camera, 1, N, LODS, pieces[:])
    last = camera
    layouts += 1
    quads = 0
    for piece in pieces[:piece_count] {
        size: [2]int = tl.ClipmapPieceSize(piece.kind, N)
        quads += size.x * size.y
    }
}

update :: proc(ctx: ^kit.Context) {
    mouse: kit.Vec2 = (ctx.input.mouse_position - OFFSET) / SCALE
    if mouse.x >= 0 && mouse.y >= 0 && mouse.x < CENTRE && mouse.y < CENTRE { camera = mouse }
    if tl.ClipmapLayoutNeeded(camera, last, 1) { refresh() }
}

draw :: proc(ctx: ^kit.Context) {
    rings := [4]kit.Color{{120, 220, 120, 255}, {80, 170, 130, 255}, {60, 130, 170, 255}, {70, 90, 190, 255}}
    for piece in pieces[:piece_count] {
        size: [2]int = tl.ClipmapPieceSize(piece.kind, N)
        at: kit.Vec2 = OFFSET + piece.origin * SCALE
        extent: kit.Vec2 = {f32(size.x), f32(size.y)} * piece.scale * SCALE
        color: kit.Color = rings[piece.lod]
        #partial switch piece.kind {
        case .EdgeA, .EdgeB: color = {255, 150, 30, 255}
        case .FillA, .FillB, .TrimA, .TrimB: color = {u8(min(int(color.r) + 50, 255)), u8(min(int(color.g) + 50, 255)), u8(min(int(color.b) + 50, 255)), 255}
        }
        // pieces reach outside the map: clip to it by hand
        x0: f32 = max(at.x, OFFSET.x)
        y0: f32 = max(at.y, OFFSET.y)
        x1: f32 = min(at.x + extent.x, OFFSET.x + CENTRE * SCALE)
        y1: f32 = min(at.y + extent.y, OFFSET.y + CENTRE * SCALE)
        if x1 <= x0 || y1 <= y0 { continue }
        kit.DrawRect(ctx, {x0, y0, x1 - x0, y1 - y0}, color)
        kit.DrawRectOutline(ctx, {x0, y0, x1 - x0, y1 - y0}, 1, {20, 24, 28, 255})
    }
    kit.DrawCircle(ctx, OFFSET + camera * SCALE, 5, kit.WHITE)
    kit.DrawText(ctx, "clipmap: the mouse is the camera; orange strips bridge two rings", {20, 10}, 20, kit.WHITE)
    x: f32 = 20 + CENTRE * SCALE + 30
    kit.DrawText(ctx, fmt.tprintf("pieces      %d", piece_count), {x, 80}, 20, kit.WHITE)
    kit.DrawText(ctx, fmt.tprintf("triangles   %d", quads * 2), {x, 110}, 20, kit.WHITE)
    kit.DrawText(ctx, fmt.tprintf("layouts     %d (a step crossed)", layouts), {x, 140}, 20, kit.WHITE)
    kit.DrawText(ctx, "the same triangles wherever the camera is", {x, 190}, 18, kit.LIGHT_GRAY)
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        // sample points of the plane around the camera are each under exactly one piece
        for dz := -60; dz < 60; dz += 7 {
            for dx := -60; dx < 60; dx += 7 {
                px: f32 = f32(int(last.x)) + f32(dx) + 0.5
                pz: f32 = f32(int(last.y)) + f32(dz) + 0.5
                covered: int = 0
                for piece in pieces[:piece_count] {
                    size: [2]int = tl.ClipmapPieceSize(piece.kind, N)
                    if px >= piece.origin.x && px < piece.origin.x + f32(size.x) * piece.scale && pz >= piece.origin.y && pz < piece.origin.y + f32(size.y) * piece.scale { covered += 1 }
                }
                if covered != 1 { return false }
            }
        }
        return true
    }, "the plane around the camera is under exactly one piece"),
}

before_layouts: int

script: []kit.Step = {
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return piece_count == tl.ClipmapPieceCapacity(LODS) }, "all the pieces are laid out"),
    kit.Capture("clipmap_start"),
    kit.Wait(1),
    kit.MoveTo({20 + 200 * SCALE, 60 + 150 * SCALE}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { before_layouts = layouts; return true }, "remember the layouts"),
    kit.MoveTo({20 + 200 * SCALE + 1, 60 + 150 * SCALE}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return layouts == before_layouts }, "half a step does not make a new layout"),
    kit.MoveTo({20 + 240 * SCALE, 60 + 170 * SCALE}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return layouts > before_layouts }, "a bigger move does"),
    kit.Capture("clipmap_end"),
    kit.Wait(1),
}
