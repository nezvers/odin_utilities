package box3d_odin

import "core:fmt"

Color :: [4]u8

// Drawing a framework has to provide for the UI and screen text
Backend :: struct {
    rect: proc(rect: Rect, color: Color),
    rect_outline: proc(rect: Rect, color: Color),
    text: proc(text: string, position: Vec2, size: f32, color: Color),
    text_width: proc(text: string, size: f32) -> f32,
}

UI_COLOR_PANEL :: Color{30, 30, 36, 220}
UI_COLOR_WIDGET :: Color{70, 70, 80, 255}
UI_COLOR_HOVER :: Color{100, 100, 120, 255}
UI_COLOR_ACTIVE :: Color{80, 140, 220, 255}
UI_COLOR_TEXT :: Color{235, 235, 235, 255}
UI_COLOR_TITLE :: Color{240, 200, 100, 255}

// Small immediate mode UI that is the same for every framework.
// Widgets are laid out top to bottom inside of the panel rectangle.
Ui :: struct {
    backend: ^Backend,
    input: ^Input,
    panel: Rect,
    cursor: Vec2,
    font_size: f32,
    row_height: f32,
    active: rawptr,         // slider that is being dragged
    edited: rawptr,         // slider whose value changed and has not been let go yet (UiSliderReleased)
    open: rawptr,           // dropdown that shows its list
}

UiInit :: proc(ui: ^Ui, backend: ^Backend, input: ^Input, font_size: f32 = 16) {
    ui^ = {
        backend = backend,
        input = input,
        font_size = font_size,
        row_height = font_size + 8,
    }
}

// Start a panel, draws the background
UiBegin :: proc(ui: ^Ui, panel: Rect, title: string = "") {
    ui.panel = panel
    ui.cursor = {panel.x + 6, panel.y + 6}
    ui.backend.rect(panel, UI_COLOR_PANEL)
    if len(title) > 0 {
        UiLabel(ui, title, UI_COLOR_TITLE)
    }
    if !ui.input.mouse_down[.LEFT] {
        ui.active = nil
    }
    // a press outside of the panel closes an open list
    if ui.input.mouse_pressed[.LEFT] && !RectContains(panel, ui.input.mouse) {
        ui.open = nil
    }
}

UiHovering :: proc(ui: ^Ui) -> bool {
    return RectContains(ui.panel, ui.input.mouse)
}

RectContains :: proc "contextless" (rect: Rect, point: Vec2) -> bool {
    return point.x >= rect.x && point.x < rect.x + rect.w && point.y >= rect.y && point.y < rect.y + rect.h
}

// Next widget rectangle, advances the cursor
UiNextRect :: proc(ui: ^Ui, height: f32 = 0) -> Rect {
    h: f32 = height if height > 0 else ui.row_height
    rect: Rect = {ui.cursor.x, ui.cursor.y, ui.panel.w - 12, h}
    ui.cursor.y += h + 3
    return rect
}

UiSpace :: proc(ui: ^Ui, space: f32 = 8) {
    ui.cursor.y += space
}

UiLabel :: proc(ui: ^Ui, text: string, color: Color = UI_COLOR_TEXT) {
    rect: Rect = UiNextRect(ui, ui.font_size + 4)
    ui.backend.text(text, {rect.x, rect.y}, ui.font_size, color)
}

UiLabelf :: proc(ui: ^Ui, format: string, args: ..any) {
    buffer: [256]byte
    UiLabel(ui, fmt.bprintf(buffer[:], format, ..args))
}

UiButton :: proc(ui: ^Ui, label: string, selected: bool = false) -> (pressed: bool) {
    rect: Rect = UiNextRect(ui)
    hovered: bool = RectContains(rect, ui.input.mouse)
    color: Color = UI_COLOR_ACTIVE if selected else (UI_COLOR_HOVER if hovered else UI_COLOR_WIDGET)
    ui.backend.rect(rect, color)
    ui.backend.text(label, {rect.x + 6, rect.y + 4}, ui.font_size, UI_COLOR_TEXT)
    return hovered && ui.input.mouse_pressed[.LEFT]
}

UiCheckbox :: proc(ui: ^Ui, label: string, value: ^bool) -> (changed: bool) {
    rect: Rect = UiNextRect(ui)
    hovered: bool = RectContains(rect, ui.input.mouse)
    box: Rect = {rect.x, rect.y + 2, rect.h - 4, rect.h - 4}
    ui.backend.rect(box, UI_COLOR_HOVER if hovered else UI_COLOR_WIDGET)
    if value^ {
        ui.backend.rect({box.x + 3, box.y + 3, box.w - 6, box.h - 6}, UI_COLOR_ACTIVE)
    }
    ui.backend.text(label, {rect.x + rect.h, rect.y + 4}, ui.font_size, UI_COLOR_TEXT)
    if hovered && ui.input.mouse_pressed[.LEFT] {
        value^ = !value^
        changed = true
    }
    return
}

// True once, on the frame after the mouse let go of a slider whose value was edited by the drag
// (the IsItemDeactivatedAfterEdit of Dear ImGui). For work that is too slow to redo on every change.
UiSliderReleased :: proc(ui: ^Ui, value: rawptr) -> bool {
    if ui.edited == value && !ui.input.mouse_down[.LEFT] {
        ui.edited = nil
        return true
    }
    return false
}

// Label with the value is drawn on the slider
UiSlider :: proc(ui: ^Ui, label: string, value: ^f32, low: f32, high: f32) -> (changed: bool) {
    rect: Rect = UiNextRect(ui)
    hovered: bool = RectContains(rect, ui.input.mouse)
    if hovered && ui.input.mouse_pressed[.LEFT] {
        ui.active = rawptr(value)
    }
    if ui.active == rawptr(value) && ui.input.mouse_down[.LEFT] {
        t: f32 = clamp((ui.input.mouse.x - rect.x) / rect.w, 0, 1)
        new_value: f32 = low + (high - low) * t
        if new_value != value^ {
            value^ = new_value
            changed = true
            ui.edited = rawptr(value)
        }
    }

    ui.backend.rect(rect, UI_COLOR_HOVER if hovered else UI_COLOR_WIDGET)
    t: f32 = clamp((value^ - low) / (high - low), 0, 1)
    ui.backend.rect({rect.x, rect.y, rect.w * t, rect.h}, UI_COLOR_ACTIVE)
    buffer: [128]byte
    ui.backend.text(fmt.bprintf(buffer[:], "%s: %.2f", label, value^), {rect.x + 6, rect.y + 4}, ui.font_size, UI_COLOR_TEXT)
    return
}

UiSliderInt :: proc(ui: ^Ui, label: string, value: ^i32, low: i32, high: i32) -> (changed: bool) {
    as_float: f32 = f32(value^)
    // Same look as UiSlider but with integer text
    rect: Rect = UiNextRect(ui)
    hovered: bool = RectContains(rect, ui.input.mouse)
    if hovered && ui.input.mouse_pressed[.LEFT] {
        ui.active = rawptr(value)
    }
    if ui.active == rawptr(value) && ui.input.mouse_down[.LEFT] {
        t: f32 = clamp((ui.input.mouse.x - rect.x) / rect.w, 0, 1)
        new_value: i32 = low + i32(f32(high - low) * t + 0.5)
        if new_value != value^ {
            value^ = new_value
            changed = true
            ui.edited = rawptr(value)
        }
    }
    ui.backend.rect(rect, UI_COLOR_HOVER if hovered else UI_COLOR_WIDGET)
    t: f32 = clamp((as_float - f32(low)) / f32(high - low), 0, 1)
    ui.backend.rect({rect.x, rect.y, rect.w * t, rect.h}, UI_COLOR_ACTIVE)
    buffer: [128]byte
    ui.backend.text(fmt.bprintf(buffer[:], "%s: %d", label, value^), {rect.x + 6, rect.y + 4}, ui.font_size, UI_COLOR_TEXT)
    return
}

// Row of buttons, one per option, selected one is highlighted
UiSelect :: proc(ui: ^Ui, options: []string, value: ^i32) -> (changed: bool) {
    for option, i in options {
        if UiButton(ui, option, int(value^) == i) {
            value^ = i32(i)
            changed = true
        }
    }
    return
}

// A radio button: `value` becomes `option` when it is pressed
UiRadio :: proc(ui: ^Ui, label: string, value: ^i32, option: i32) -> (changed: bool) {
    if UiButton(ui, label, value^ == option) && value^ != option {
        value^ = option
        changed = true
    }
    return
}

// A dropdown (ImGui::Combo): the header shows the selected item, pressing it opens the list under it (the widgets below move down while it is open),
// choosing an item or pressing the header again closes it
UiCombo :: proc(ui: ^Ui, label: string, value: ^i32, items: []string) -> (changed: bool) {
    if len(items) == 0 { return }
    current: string = items[clamp(int(value^), 0, len(items) - 1)]
    buffer: [128]byte
    is_open: bool = ui.open == rawptr(value)
    if UiButton(ui, fmt.bprintf(buffer[:], "%s: %s %s", label, current, "^" if is_open else "v"), is_open) {
        ui.open = nil if is_open else rawptr(value)
        is_open = !is_open
    }
    if is_open {
        for item, i in items {
            ui.cursor.x += 10
            ui.panel.w -= 10
            if UiButton(ui, item, i32(i) == value^) {
                value^ = i32(i)
                changed = true
                ui.open = nil
            }
            ui.panel.w += 10
            ui.cursor.x -= 10
        }
    }
    return
}

// Line graph of a ring buffer (ImGui::PlotLines): `count` values ending before `next` (the slot the next value goes to), drawn between `low` and
// `high`, a line marks zero when it is inside; the caller owns the storage. The line is a short bar per value, as the backend draws rectangles only.
UiPlot :: proc(ui: ^Ui, values: []f32, count: int, next: int, low: f32, high: f32, height: f32 = 60) {
    rect: Rect = UiNextRect(ui, height)
    ui.backend.rect(rect, UI_COLOR_WIDGET)
    if high <= low { return }
    inner: f32 = rect.h - 4
    if low < 0 && high > 0 {
        ui.backend.rect({rect.x, rect.y + 2 + inner * (high / (high - low)), rect.w, 1}, UI_COLOR_HOVER)
    }
    if count <= 0 || len(values) == 0 { return }
    columns: int = min(count, int(rect.w))
    width: f32 = rect.w / f32(columns)
    for column in 0 ..< columns {
        // oldest shown value first
        index: int = (next - columns + column + 2 * len(values)) % len(values)
        t: f32 = clamp((values[index] - low) / (high - low), 0, 1)
        ui.backend.rect({rect.x + f32(column) * width, rect.y + 2 + inner * (1 - t) - 1, max(width, 1), 2}, UI_COLOR_ACTIVE)
    }
}

// Text in one color (ImGui::TextColored)
UiText :: proc(ui: ^Ui, color: Color, format: string, args: ..any) {
    buffer: [256]byte
    UiLabel(ui, fmt.bprintf(buffer[:], format, ..args), color)
}

// Integer entry: a button each way (ImGui::InputInt)
UiInputInt :: proc(ui: ^Ui, label: string, value: ^i32, step: i32 = 1) -> (changed: bool) {
    buffer: [128]byte
    UiLabel(ui, fmt.bprintf(buffer[:], "%s: %d", label, value^))
    if UiButton(ui, "-") { value^ -= step; changed = true }
    if UiButton(ui, "+") { value^ += step; changed = true }
    return
}
