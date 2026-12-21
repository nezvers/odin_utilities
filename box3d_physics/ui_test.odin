#+build !js
package box3d_odin

import "core:testing"

@(private = "file")
test_rect :: proc(rect: Rect, color: Color) {}
@(private = "file")
test_text :: proc(text: string, position: Vec2, size: f32, color: Color) {}

@(test)
test_slider_release_comes_once_after_a_drag :: proc(t: ^testing.T) {
    backend: Backend = {rect = test_rect, rect_outline = test_rect, text = test_text}
    input: Input
    ui: Ui
    UiInit(&ui, &backend, &input)
    value: f32 = 0
    panel: Rect = {0, 0, 200, 200}

    frame :: proc(ui: ^Ui, input: ^Input, panel: Rect, value: ^f32) -> (changed: bool, released: bool) {
        UiBegin(ui, panel)
        changed = UiSlider(ui, "v", value, 0, 1)
        released = UiSliderReleased(ui, value)
        return
    }

    // press on the slider row, still down: changing, not released
    input.mouse = {150, 20}
    input.mouse_down[.LEFT] = true
    input.mouse_pressed[.LEFT] = true
    changed, released := frame(&ui, &input, panel, &value)
    testing.expect(t, changed)
    testing.expect(t, !released)
    input.mouse_pressed[.LEFT] = false
    input.mouse = {160, 20}
    changed, released = frame(&ui, &input, panel, &value)
    testing.expect(t, changed && !released)

    // let go: released once, then never again
    input.mouse_down[.LEFT] = false
    _, released = frame(&ui, &input, panel, &value)
    testing.expect(t, released)
    _, released = frame(&ui, &input, panel, &value)
    testing.expect(t, !released)
}

@(test)
test_slider_press_without_change_does_not_release :: proc(t: ^testing.T) {
    backend: Backend = {rect = test_rect, rect_outline = test_rect, text = test_text}
    input: Input
    ui: Ui
    UiInit(&ui, &backend, &input)
    value: f32 = 0
    panel: Rect = {0, 0, 200, 200}

    // a click at the left edge keeps the value 0: nothing was edited
    input.mouse = {6, 20}
    input.mouse_down[.LEFT] = true
    input.mouse_pressed[.LEFT] = true
    UiBegin(&ui, panel)
    _ = UiSlider(&ui, "v", &value, 0, 1)
    input.mouse_down[.LEFT] = false
    input.mouse_pressed[.LEFT] = false
    UiBegin(&ui, panel)
    _ = UiSlider(&ui, "v", &value, 0, 1)
    testing.expect(t, !UiSliderReleased(&ui, &value))
}
