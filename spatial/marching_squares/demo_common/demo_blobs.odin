#+private file
package demo_common

import "core:math"
import "core:fmt"
import kit "../../../demo_kit"

@(private = "package")
demo_blobs: kit.Demo = {
    name = "metaballs",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script, rules = rules,
}

BALLS :: 3
mouse_ball: kit.Vec2 = {-100, -100}                // in samples, far outside until the mouse is over the field
has_mouse_ball: bool

init :: proc(ctx: ^kit.Context) {
    has_mouse_ball = false
    update(ctx)
}

finit :: proc(ctx: ^kit.Context) {
}

// The field is the sum of r^2 / d^2 of every ball: it is 1 on the outline of one ball of radius r, and balls that come close melt together.
ball_value :: proc(center: kit.Vec2, radius: f32, x, y: int) -> f32 {
    dx: f32 = f32(x) - center.x
    dy: f32 = f32(y) - center.y
    return radius * radius / (dx * dx + dy * dy + 0.01)
}

update :: proc(ctx: ^kit.Context) {
    sample, over := sample_at(ctx.input.mouse_position)
    has_mouse_ball = over
    mouse_ball = sample
    time: f32 = f32(ctx.frame) / 60
    centers: [BALLS]kit.Vec2
    radii: [BALLS]f32 = {4.5, 3.5, 3}
    for i in 0 ..< BALLS {
        phase: f32 = f32(i) * 2.1
        centers[i] = {
            22 + 14 * math.sin(time * 0.6 + phase),
            13 + 8 * math.cos(time * 0.8 + phase * 1.3),
        }
    }
    for y in 0 ..< FIELD_H {
        for x in 0 ..< FIELD_W {
            value: f32
            for i in 0 ..< BALLS {
                value += ball_value(centers[i], radii[i], x, y)
            }
            if has_mouse_ball {
                value += ball_value(mouse_ball, 3, x, y)
            }
            field[x + y * FIELD_W] = value
        }
    }
    field_rebuild()
}

draw :: proc(ctx: ^kit.Context) {
    field_draw(ctx, false)
    kit.DrawText(ctx, "Marching squares: three metaballs move, the mouse adds a fourth. Green is the filled area, the line is its outline.", {10, 10}, 18, kit.DARK_GRAY)
    text: string = fmt.tprintf("outline lines and loops: %d   points: %d   triangles: %d", chain_count, point_count, triangle_count)
    kit.DrawText(ctx, text, {10, 40}, 18, kit.DARK_GRAY)
}

script: []kit.Step = {
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return chain_count >= 1 && triangle_count > 0 }, "the balls make an outline and a fill"),
    kit.MoveTo({100 + 24 * 40, 70 + 24 * 22}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return has_mouse_ball }, "the mouse over the field adds a ball"),
    kit.Wait(2),
    kit.Capture("marching_squares_blobs_mouse"),
    kit.Wait(1),
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool { return field_consistent() }, "the chains hold every segment and stay inside of the field"),
}
