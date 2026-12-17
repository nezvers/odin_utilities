#+private file
package demo_common

import "core:fmt"
import "core:math"
import bsp ".."
import kit "../../../demo_kit"

// A box (width and height from two sliders) walks toward the mouse through the level of the sight demo and slides along the walls with BspBoxSlide. It never enters another box, stops
// with its corner or its side against a wall, and a size that would put it into a wall is refused (the slider springs back).

@(private="package")
demo_box: kit.Demo = {
    name = "box",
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
SPEED :: f32(5)
position: bsp.Vec2
half_width: f32 = 20
half_height: f32 = 14
// What the box really is: the sliders (drawn after the update) may already show the next size, which the next update checks first
placed_width: f32 = 20
placed_height: f32 = 14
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
    half_width, placed_width = 20, 20
    half_height, placed_height = 14, 14
    position = {60, 60}
    touches = 0
}

overlaps_a_box :: proc(centre: bsp.Vec2, half: bsp.Vec2, shrink: f32) -> bool {
    for b in boxes {
        if centre.x + half.x * shrink > b[0] && centre.x - half.x * shrink < b[2] && centre.y + half.y * shrink > b[1] && centre.y - half.y * shrink < b[3] { return true }
    }
    return false
}

update :: proc(ctx: ^kit.Context) {
    // a new size changes the box at once, which no sweep can follow: one that would overlap a wall is refused
    if overlaps_a_box(position, {half_width, half_height}, 0.99) {
        half_width, half_height = placed_width, placed_height
    } else {
        placed_width, placed_height = half_width, half_height
    }
    toward: bsp.Vec2 = ctx.input.mouse_position - position
    distance: f32 = math.sqrt(toward.x * toward.x + toward.y * toward.y)
    if distance < 0.5 { touched = false; return }
    delta: bsp.Vec2 = toward / distance * min(SPEED, distance)
    position, touched = bsp.BspBoxSlide(&tree, position, {placed_width, placed_height}, delta)
    if touched { touches += 1 }
}

draw :: proc(ctx: ^kit.Context) {
    for b in boxes { kit.DrawRect(ctx, {b[0], b[1], b[2] - b[0], b[3] - b[1]}, kit.DARK_GRAY) }
    kit.DrawRect(ctx, {position.x - placed_width, position.y - placed_height, placed_width * 2, placed_height * 2}, kit.ORANGE if touched else kit.BLUE)
    kit.Slider(ctx, {10, 60, 260, 28}, "half width", &half_width, 4, 60)
    kit.Slider(ctx, {10, 100, 260, 28}, "half height", &half_height, 4, 60)
    kit.DrawText(ctx, "bsp2d: the box follows the mouse and slides along the walls (orange while it touches one)", {10, 10}, 16, kit.DARK_GRAY)
    kit.DrawText(ctx, fmt.tprintf("frames touching a wall: %d", touches), {10, 32}, 16, kit.DARK_GRAY)
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool { return !overlaps_a_box(position, {placed_width, placed_height}, 0.98) }, "the box is never inside a wall"),
}

script: []kit.Step = {
    // the mouse inside the first box: the box runs up to it and slides along its side
    kit.MoveTo({160, 130}),
    kit.Wait(80),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return touches > 0 && position.y < 100 - placed_height + 1 && position.x > 80 }, "it stopped against the box and slid along its top"),
    // resting on the wall, any taller size would overlap it: the slider is refused and springs back
    kit.Drag({200, 114}, {230, 114}, 5),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return placed_height == 14 && half_height == 14 }, "a size that would put the box into a wall is refused"),
    kit.MoveTo({270, 60}),
    kit.Wait(80),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return position.x > 250 && position.y < 100 }, "it went on along the open strip above the boxes"),
    // in the open strip the same slider is accepted
    kit.Drag({200, 114}, {230, 114}, 5),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return placed_height > 30 }, "in free space the taller size is accepted"),
    kit.Capture("bsp2d_box_end"),
    kit.Wait(1),
}
