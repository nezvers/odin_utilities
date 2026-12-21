#+private file
package demo_common

import "core:fmt"
import kit "../../../demo_kit"

@(private = "package")
demo_paint: kit.Demo = {
    name = "paint",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script, rules = rules,
}

BRUSH :: f32(3)

init :: proc(ctx: ^kit.Context) {
    for i in 0 ..< len(field) {
        field[i] = 0
    }
    field_rebuild()
}

finit :: proc(ctx: ^kit.Context) {
}

// The brush raises the samples near the pointer (a soft edge: the outline then lies between the samples) or lowers them.
paint :: proc(sample: kit.Vec2, amount: f32) {
    for y in 0 ..< FIELD_H {
        for x in 0 ..< FIELD_W {
            dx: f32 = f32(x) - sample.x
            dy: f32 = f32(y) - sample.y
            distance: f32 = dx * dx + dy * dy
            if distance >= BRUSH * BRUSH { continue }
            weight: f32 = 1 - distance / (BRUSH * BRUSH)
            index: int = x + y * FIELD_W
            field[index] = clamp(field[index] + amount * weight, 0, 2)
        }
    }
}

update :: proc(ctx: ^kit.Context) {
    if ctx.ui_hover { return }
    sample, over := sample_at(ctx.input.mouse_position)
    if !over { return }
    if kit.MouseDown(&ctx.input, .LEFT) {
        paint(sample, 0.5)
        field_rebuild()
    } else if kit.MouseDown(&ctx.input, .RIGHT) {
        paint(sample, -0.5)
        field_rebuild()
    }
}

draw :: proc(ctx: ^kit.Context) {
    field_draw(ctx, true)
    kit.DrawText(ctx, "Paint with the left button, erase with the right one. The samples are the dots, the outline is found between them.", {10, 10}, 18, kit.DARK_GRAY)
    text: string = fmt.tprintf("outline lines and loops: %d   points: %d   triangles: %d", chain_count, point_count, triangle_count)
    kit.DrawText(ctx, text, {10, 40}, 18, kit.DARK_GRAY)
}

script: []kit.Step = {
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return chain_count == 0 && triangle_count == 0 }, "an empty field has no outline"),
    kit.Drag({100 + 24 * 8, 70 + 24 * 8}, {100 + 24 * 20, 70 + 24 * 10}, 30, .LEFT),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return chain_count >= 1 && triangle_count > 0 }, "painting makes an area with an outline"),
    kit.Drag({100 + 24 * 30, 70 + 24 * 16}, {100 + 24 * 38, 70 + 24 * 18}, 20, .LEFT),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return chain_count >= 2 }, "a second stroke far away is a second blob"),
    kit.Wait(2),
    kit.Capture("marching_squares_paint_two_strokes"),
    kit.Drag({100 + 24 * 30, 70 + 24 * 16}, {100 + 24 * 38, 70 + 24 * 18}, 40, .RIGHT),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return chain_count == 1 }, "erasing the second stroke leaves the first"),
    kit.Wait(1),
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool { return field_consistent() }, "the chains hold every segment and stay inside of the field"),
}
