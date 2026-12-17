#+private file
package demo_common

import "core:fmt"
import "core:math"
import bsp ".."
import kit "../../../demo_kit"

// A circle walks toward the mouse through the level of the sight demo and slides along the walls with BspCircleSlide. It never enters a box, rounds corners as a circle should, and the tree
// is asked only for the move (a sweep against the stored wall pieces), not for the circle's overlaps with every box.

@(private="package")
demo_slide: kit.Demo = {
    name = "slide",
    init = init,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

Tree :: bsp.Bsp2(512, 512)

tree: Tree
boxes: [14][4]f32 = {
    {100, 100, 220, 160}, {300, 80, 340, 260}, {420, 120, 600, 170}, {700, 100, 760, 300},
    {860, 90, 1000, 140}, {120, 260, 200, 420}, {260, 340, 520, 380}, {600, 280, 640, 460},
    {780, 380, 940, 430}, {1040, 200, 1120, 380}, {140, 500, 330, 540}, {420, 460, 560, 600},
    {700, 520, 900, 560}, {980, 520, 1100, 640},
}
RADIUS :: f32(14)
SPEED :: f32(5)
position: bsp.Vec2
touched: bool
touches: int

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
    ok := bsp.BspBuild(&tree, walls[:], scratch[:])
    assert(ok)
    position = {60, 60}
    touches = 0
}

update :: proc(ctx: ^kit.Context) {
    toward: bsp.Vec2 = ctx.input.mouse_position - position
    distance: f32 = math.sqrt(toward.x * toward.x + toward.y * toward.y)
    if distance < 0.5 { touched = false; return }
    delta: bsp.Vec2 = toward / distance * min(SPEED, distance)
    position, touched = bsp.BspCircleSlide(&tree, position, RADIUS, delta)
    if touched { touches += 1 }
}

draw :: proc(ctx: ^kit.Context) {
    for b in boxes { kit.DrawRect(ctx, {b[0], b[1], b[2] - b[0], b[3] - b[1]}, kit.DARK_GRAY) }
    kit.DrawCircle(ctx, position, RADIUS, kit.ORANGE if touched else kit.BLUE)
    kit.DrawText(ctx, "bsp2d: the circle follows the mouse and slides along the walls (orange while it touches one)", {10, 10}, 16, kit.DARK_GRAY)
    kit.DrawText(ctx, fmt.tprintf("frames touching a wall: %d", touches), {10, 32}, 16, kit.DARK_GRAY)
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool { for b in boxes {
            nearest: bsp.Vec2 = {clamp(position.x, b[0], b[2]), clamp(position.y, b[1], b[3])}
            d: bsp.Vec2 = position - nearest
            if d.x * d.x + d.y * d.y < RADIUS * RADIUS * 0.96 { return false }
        }
        return true }, "the circle is never inside a wall"),
}

script: []kit.Step = {
    // the mouse inside the first box: the circle runs up to it and slides along its side
    kit.MoveTo({160, 130}),
    kit.Wait(80),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return touches > 0 && position.y < 100 - RADIUS + 1 && position.x > 80 }, "it stopped against the box and slid along its top"),
    kit.MoveTo({270, 60}),
    kit.Wait(80),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return position.x > 250 && position.y < 100 }, "it went on along the open strip above the boxes"),
    kit.Capture("bsp2d_slide_end"),
    kit.Wait(1),
}
