#+private file
package demo_common

import "core:fmt"
import "core:math"
import bsp ".."
import kit "../../../demo_kit"

// A level of boxes seen from above. A fan of rays from the mouse shows what BspRaycast sees; a marker moves along a path and turns red when BspLineOfSight from the mouse is blocked.

@(private="package")
demo_sight: kit.Demo = {
    name = "sight",
    init = init,
    update = update,
    draw = draw,
    script = script,
}

Tree :: bsp.Bsp2(512, 512)

tree: Tree
boxes: [14][4]f32 = {
    {100, 100, 220, 160}, {300, 80, 340, 260}, {420, 120, 600, 170}, {700, 100, 760, 300},
    {860, 90, 1000, 140}, {120, 260, 200, 420}, {260, 340, 520, 380}, {600, 280, 640, 460},
    {780, 380, 940, 430}, {1040, 200, 1120, 380}, {140, 500, 330, 540}, {420, 460, 560, 600},
    {700, 520, 900, 560}, {980, 520, 1100, 640},
}
mouse: bsp.Vec2
marker: bsp.Vec2 = {1000, 450}
rays_hit: int
marker_visible: bool
build_ok: bool
solid_under_mouse: bool

init :: proc(ctx: ^kit.Context) {
    walls: [len(boxes) * 4]bsp.Wall
    for b, i in boxes {
        walls[i * 4 + 0] = {{b[0], b[1]}, {b[2], b[1]}}
        walls[i * 4 + 1] = {{b[2], b[1]}, {b[2], b[3]}}
        walls[i * 4 + 2] = {{b[2], b[3]}, {b[0], b[3]}}
        walls[i * 4 + 3] = {{b[0], b[3]}, {b[0], b[1]}}
    }
    scratch := new([len(walls) * bsp.SCRATCH_PER_WALL + 64]bsp.Wall)
    defer free(scratch)
    build_ok = bsp.BspBuild(&tree, walls[:], scratch[:])
    assert(build_ok)
}

update :: proc(ctx: ^kit.Context) {
    mouse = ctx.input.mouse_position
    solid_under_mouse = bsp.BspPointSolid(&tree, mouse)
    marker_visible = !solid_under_mouse && bsp.BspLineOfSight(&tree, mouse, marker)
}

draw :: proc(ctx: ^kit.Context) {
    for b in boxes {
        kit.DrawRect(ctx, {b[0], b[1], b[2] - b[0], b[3] - b[1]}, kit.DARK_GRAY)
    }
    rays_hit = 0
    if !solid_under_mouse {
        for i in 0 ..< 120 {
            angle: f32 = f32(i) * math.TAU / 120
            d: bsp.Vec2 = {math.cos(angle), math.sin(angle)}
            end: bsp.Vec2 = mouse + d * 400
            if h, ok := bsp.BspRaycast(&tree, mouse, d, 400); ok { end = h.point; rays_hit += 1 }
            kit.DrawLine(ctx, mouse, end, 1, kit.LIGHT_GRAY)
        }
    }
    kit.DrawCircle(ctx, mouse, 5, kit.BLUE)
    kit.DrawCircle(ctx, marker, 8, kit.GREEN if marker_visible else kit.RED)
    kit.DrawText(ctx, "bsp2d: rays from the mouse stop at the first wall, the marker is green when it is in line of sight", {10, 10}, 16, kit.DARK_GRAY)
    kit.DrawText(ctx, fmt.tprintf("%d walls pieces, %d nodes, %d of 120 rays hit, inside a solid: %v", bsp.BspWallCount(&tree), bsp.BspNodeCount(&tree), rays_hit, solid_under_mouse), {10, 32}, 16, kit.DARK_GRAY)
}

script: []kit.Step = {
    kit.MoveTo({1060, 450}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return marker_visible && !solid_under_mouse }, "the marker is in sight in the open"),
    kit.MoveTo({500, 420}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !marker_visible }, "a wall between hides it"),
    kit.MoveTo({150, 340}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return solid_under_mouse }, "the mouse inside a box is inside a solid"),
    kit.MoveTo({560, 220}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return rays_hit > 60 }, "most rays hit something in the crowded middle"),
    kit.Capture("bsp2d_sight_end"),
    kit.Wait(1),
}
