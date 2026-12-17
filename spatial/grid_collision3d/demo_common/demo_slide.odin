#+private file
package demo_common

import "core:fmt"
import gm "../../geometry3d"
import gc ".."
import kit "../../../demo_kit"

// A box walks toward the mouse through a 3D grid world seen from above (x across, z down). Low walls are only walls while the box is low: Space jumps (the box goes up to y = 4 and
// back), then it passes over a wall that is 3 high. A ray from the box toward the mouse shows GridMapRaycast.

@(private="package")
demo_slide: kit.Demo = {
    name = "slide",
    init = init,
    update = update,
    draw = draw,
    script = script,
}

UNIT :: 15.0
ORIGIN :: kit.Vec2{320, 80}
SPEED :: 0.45                           // world units a frame

Grid :: gc.GridMap(20, 4, 20, 16, 64)

grid: Grid
walls: [8]gm.Box = {
    {{20, 0, 5}, {22, 3, 30}},          // a low wall across the way: 3 high
    {{8, 0, 23}, {10, 8, 38}},          // a tall wall below the way
    {{28, 0, 12}, {30, 8, 14}},
    {{30, 0, 22}, {36, 2, 24}},
    {{12, 0, 2}, {16, 8, 4}},
    {{4, 0, 28}, {7, 4, 31}},
    {{24, 0, 34}, {26, 5, 38}},
    {{14, 3, 16}, {18, 4, 20}},         // a slab overhead: only a wall for a box that is high
}
me: gc.Handle
jumping: int                            // frames left of the jump
hit_x, hit_z: bool
ray_hit: bool
ray_point: gm.vec3

init :: proc(ctx: ^kit.Context) {
    gc.GridMapInit(&grid, {0, 0, 0}, {2, 2, 2})
    for w in walls { gc.GridMapAdd(&grid, w) }
    ok: bool
    me, ok = gc.GridMapAdd(&grid, {{5, 0, 20}, {6.5, 1.5, 21.5}})
    assert(ok)
    jumping = 0
}

toWorld :: proc(screen: kit.Vec2) -> gm.vec3 {
    return {(screen.x - ORIGIN.x) / UNIT, 0, (screen.y - ORIGIN.y) / UNIT}
}

toScreen :: proc(p: gm.vec3) -> kit.Vec2 {
    return {ORIGIN.x + p.x * UNIT, ORIGIN.y + p.z * UNIT}
}

topRect :: proc(b: gm.Box) -> kit.Rect {
    corner: kit.Vec2 = toScreen(b.min)
    return {corner.x, corner.y, (b.max.x - b.min.x) * UNIT, (b.max.z - b.min.z) * UNIT}
}

self :: proc() -> gm.Box {
    c, _ := gc.GridMapGet(&grid, me)
    return c.box
}

update :: proc(ctx: ^kit.Context) {
    if kit.KeyPressed(&ctx.input, .SPACE) && jumping == 0 { jumping = 60 }
    box: gm.Box = self()
    target: gm.vec3 = toWorld(ctx.input.mouse_position)
    to: gm.vec3 = target - gm.BoxCentre(box)
    // up for the first half of a jump, down for the second; on the floor otherwise
    rise: f32 = 0
    if jumping > 30 { rise = 0.14 } else if jumping > 0 { rise = -0.14 }
    if jumping > 0 { jumping -= 1 }
    if jumping == 0 && box.min.y > 0.001 { rise = -box.min.y }
    delta: gm.vec3 = {clamp(to.x, -SPEED, SPEED), rise * 4 if jumping > 0 else rise, clamp(to.z, -SPEED, SPEED)}
    buffer: [32]gc.Handle
    result, ok := gc.GridMapMoveAndSlide(&grid, me, delta, buffer[:])
    if ok { hit_x, hit_z = result.hit_x, result.hit_z }
    ray := gm.RayMake(gm.BoxCentre(self()), {target.x, gm.BoxCentre(self()).y, target.z})
    _, hit, found := gc.GridMapRaycast(&grid, ray, ignore = me)
    ray_hit, ray_point = found, hit.point
}

draw :: proc(ctx: ^kit.Context) {
    box: gm.Box = self()
    for w in walls {
        // a wall is solid for the box when their heights overlap now
        solid: bool = w.max.y > box.min.y && w.min.y < box.max.y
        kit.DrawRect(ctx, topRect(w), kit.DARK_GRAY if solid else kit.LIGHT_GRAY)
    }
    kit.DrawRect(ctx, topRect(box), kit.BLUE if box.min.y < 0.01 else kit.ORANGE)
    centre: kit.Vec2 = toScreen(gm.BoxCentre(box))
    if ray_hit { kit.DrawLine(ctx, centre, toScreen(ray_point), 1, kit.RED); kit.DrawCircle(ctx, toScreen(ray_point), 4, kit.RED) }
    kit.DrawText(ctx, "the box follows the mouse and slides along walls; Space jumps: the box (orange in the air) passes over the 3 high wall, the slab overhead blocks only a high box", {10, 10}, 16, kit.DARK_GRAY)
    kit.DrawText(ctx, fmt.tprintf("height %.1f  hit x: %v  hit z: %v  the red line is the ray to the first thing ahead", box.min.y, hit_x, hit_z), {10, 32}, 16, kit.DARK_GRAY)
}

script: []kit.Step = {
    // toward x = 30 along z = 20.7: the 3 high wall at x = 20 stops the box on the floor
    kit.MoveTo({ORIGIN.x + 30 * UNIT, ORIGIN.y + 20.7 * UNIT}),
    kit.WaitUntil(proc(ctx: ^kit.Context) -> bool { return hit_x }, "the box reaches the low wall"),
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return abs(self().max.x - 20) < 0.05 }, "the box stops against the low wall"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ray_hit && ray_point.x <= 20.05 }, "the ray ahead sees the wall"),
    // jump: the wall is 3 high and the jump goes above it
    kit.Tap(.SPACE),
    kit.WaitUntil(proc(ctx: ^kit.Context) -> bool { return self().min.x > 22 }, "the box gets over the wall"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return self().min.x > 22 }, "the jump takes the box over the low wall"),
    kit.Wait(80),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return self().min.y < 0.01 }, "and it comes down again"),
    kit.Wait(1),
    kit.Capture("grid_collision3d_slide_end"),
    kit.Wait(1),
}
