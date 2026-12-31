#+build !js
package ui_default

// A widget that is made of parts looks like the one its style proc drew as a whole: both are drawn into a painter that writes down every call.

import "core:testing"
import ui ".."
import icons "../../icon_font"

@(private = "file")
Drawn :: struct {
    what: enum u8 { FILL, TEXT, ICON },
    rect: ui.Rect,
    radius: f32,
    color: ui.Color,
    face: Face,
}

@(private = "file")
Tape :: struct {
    calls: [512]Drawn,
    count: int,
}

@(private = "file")
tapeAdd :: proc(painter: ^Painter, drawn: Drawn) {
    tape: ^Tape = cast(^Tape)painter.user
    if drawn.color.a == 0 { return }
    tape.calls[tape.count] = drawn
    tape.count += 1
}

@(private = "file")
tapePainter :: proc(tape: ^Tape, theme: Theme) -> Painter {
    return {
        user = tape,
        theme = theme,
        fill_rect = proc(painter: ^Painter, rect: ui.Rect, color: ui.Color) { tapeAdd(painter, {what = .FILL, rect = rect, color = color}) },
        fill_rounded = proc(painter: ^Painter, rect: ui.Rect, radius: f32, color: ui.Color) { tapeAdd(painter, {what = .FILL, rect = rect, radius = radius, color = color}) },
        draw_text = proc(painter: ^Painter, text: string, position: ui.Vec2, size: f32, color: ui.Color) { tapeAdd(painter, {what = .TEXT, rect = {position.x, position.y, size, 0}, color = color, face = painter.face}) },
        // every face is as wide: the whole button gave itself the width of its label in the regular face and drew it in the strong one, the parts measure what they draw
        measure_text = proc(painter: ^Painter, text: string, size: f32) -> ui.Vec2 { return {f32(len(text)) * size * 0.5, size} },
        draw_icon = proc(painter: ^Painter, icon: icons.Icon, rect: ui.Rect, color: ui.Color) { tapeAdd(painter, {what = .ICON, rect = rect, color = color}) },
    }
}

@(private = "file")
Scene :: struct {
    storage: ui.Storage(128, 256, 64, 1024),
    ctx: ui.Context,
    painter: Painter,
    tape: Tape,
}

@(test)
test_a_button_of_parts_looks_like_the_whole_one :: proc(t: ^testing.T) {
    looks: [2]ui.Style = {StyleMake(), StyleMake()}
    looks[1].parts.kinds = {}
    for theme in ([]Theme{THEME_DARK, THEME_LIGHT}) {
        // the labels are text elements: each takes a line of the storage
        scenes: [2]^Scene = {new(Scene), new(Scene)}
        defer { free(scenes[0]); free(scenes[1]) }
        for scene in scenes {
            scene.painter = tapePainter(&scene.tape, theme)
            ui.UiInit(&scene.ctx, &scene.storage, Measure, &scene.painter)
        }
        point: ui.Vec2
        for step in 0 ..< 40 {
            for scene, look in scenes {
                ctx: ^ui.Context = &scene.ctx
                scene.tape.count = 0
                // over one button after the other, every second time pressed
                ui.UiBegin(ctx, {mouse_position = point, mouse_down = step % 4 == 2, mouse_pressed = step % 4 == 2, mouse_released = step % 4 == 3}, 1.0 / 30, {800, 600}, &looks[look])
                for tag in ([]string{"plain", "primary", "secondary", "outline", "ghost", "danger"}) {
                    if ui.UiRow(ctx) {
                        ui.UiPushTag(ctx, tag)
                        ui.UiButton(ctx, tag)
                        ui.UiButton(ctx, "Icon", icon = .FOLDER)
                        ui.UiButton(ctx, "##only", icon = .FILE)
                        ui.UiButton(ctx, "Wide", {ui.Fixed(140), ui.Fixed(40)})
                        ui.UiButton(ctx, "Too long for it", {width = ui.Fixed(60)})
                        ui.UiButton(ctx, "Off", disabled = true)
                        ui.UiPopTag(ctx)
                    }
                    ui.UiSpacer(ctx, {ui.Fixed(1), ui.Fixed(4)})
                }
                ui.UiEnd(ctx)
                ui.UiRender(ctx)
            }
            parts, whole: ^Tape = &scenes[0].tape, &scenes[1].tape
            if !testing.expect_value(t, parts.count, whole.count) { return }
            for i in 0 ..< parts.count {
                a, b: Drawn = whole.calls[i], parts.calls[i]
                same: bool = a.what == b.what && a.color == b.color && a.face == b.face && abs(a.radius - b.radius) < 0.01
                for axis in 0 ..< 4 { same &&= abs(a.rect[axis] - b.rect[axis]) < 0.01 }
                if !testing.expectf(t, same, "step %d, call %d: %v became %v", step, i, a, b) { return }
            }
            // the next button that takes the pointer
            if step % 4 == 3 {
                hit: ui.HitBox = scenes[0].ctx.hits[(step / 4 * 3) % scenes[0].ctx.hit_count]
                point = {hit.rect.x + 5, hit.rect.y + 5}
            }
        }
    }
}
