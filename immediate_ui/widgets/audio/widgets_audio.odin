package ui_audio

import ui "../.."
// Controls of a mixing desk or a plugin: a knob, a fader, a level meter. They are plain widgets like the slider (one element, a StyleKind, the value as 0..1
// and as the real number), so a style draws them any way it wants and nothing of them allocates.

// How far the pointer has to go for the knob to turn through its whole range (dragging up turns it up).
KNOB_DRAG_PIXELS :: 160
// The part of the range one step of the wheel moves a knob or a fader.
WHEEL_STEP :: 0.02

@(private)
normalizedOf :: proc(value: f32, minimum: f32, maximum: f32) -> f32 {
    range: f32 = maximum - minimum
    if range == 0 { return 0 }
    return clamp((value - minimum) / range, 0, 1)
}

// A round control that is turned by dragging up and down (the wheel and the keys of the navigation also turn it, a double click sets `default_value`).
// The style gets value 0..1, the real number (`actual`) and its text made with `format`; the size is a square (the height of two controls by default).
UiKnob :: proc(ctx: ^ui.Context, name: string, value: ^f32, minimum: f32 = 0, maximum: f32 = 1, default_value: f32 = 0, size: ui.Size = {}, format: string = "%.2f", disabled: bool = false) -> (changed: bool) {
    id: ui.Id = ui.UiId(ctx, name)
    state: ^ui.WidgetState = ui.stateGet(ctx, id)
    interaction: ui.Interaction = ui.widgetBehavior(ctx, id, disabled)
    range: f32 = maximum - minimum
    set :: proc(value: ^f32, new_value: f32, minimum: f32, maximum: f32) -> bool {
        clamped: f32 = clamp(new_value, min(minimum, maximum), max(minimum, maximum))
        if clamped == value^ { return false }
        value^ = clamped
        return true
    }
    // Ctrl + click: the default; the drag that may follow does not move it away again
    if interaction.pressed && ctx.input.mouse_pressed && .CTRL in ctx.input.modifiers {
        changed = set(value, default_value, minimum, maximum) || changed
        state.drag = ctx.input.mouse_position
        state.cursor = 1
    } else if interaction.double_clicked {
        changed = set(value, default_value, minimum, maximum) || changed
    } else if interaction.pressed && (ctx.input.mouse_down || ctx.input.mouse_released) {
        if ctx.input.mouse_pressed {
            state.drag = ctx.input.mouse_position
            state.cursor = 0
        } else if state.cursor == 0 {
            moved: f32 = state.drag.y - ctx.input.mouse_position.y
            state.drag = ctx.input.mouse_position
            if .SHIFT in ctx.input.modifiers { moved *= ui.KNOB_FINE_FACTOR }
            changed = set(value, value^ + moved * range / KNOB_DRAG_PIXELS, minimum, maximum) || changed
        }
    }
    if interaction.hovered && ctx.input.wheel.y != 0 {
        changed = set(value, value^ + ctx.input.wheel.y * range * WHEEL_STEP, minimum, maximum) || changed
    }
    // left and right of the navigation: a twentieth of the range per step
    state.adjustable = true
    if state.pending_adjust != 0 {
        changed = set(value, value^ + f32(state.pending_adjust) * range / 20, minimum, maximum) || changed
    }
    state.pending_adjust = 0
    metrics: ^ui.Metrics = &ctx.style.metrics
    flags: ui.Flags = {.DISABLED} if disabled else {}
    side: f32 = metrics.control_height * 2
    ui.ElementOpen(ctx, {
        id = id,
        layout = {size = ui.widgetSize(size, side, side)},
        hit = {} if disabled else {.INTERACTIVE},
        cursor = .RESIZE_VERTICAL,
        draw = {
            kind = .KNOB, name = ui.IdSplitName(name), text = ui.UiFormat(ctx, format, value^),
            value = normalizedOf(value^, minimum, maximum), actual = value^, minimum = minimum, maximum = maximum,
            ratio = normalizedOf(default_value, minimum, maximum),          // where the notch of the default is
            font_size = metrics.font_size, flags = flags,
        },
    })
    ui.ElementClose(ctx)
    return
}

// The height of the handle of a fader that is `width` wide: the pointer sets the value by the middle of the handle, which travels the height of the fader minus this.
// A style draws its handle this high (or the pointer and the handle part ways at the ends).
FaderHandleHeight :: proc(width: f32) -> f32 {
    return max(width * 0.7, 10)
}

// A slider that stands up (the top is the maximum): the pointer sets the value where it is, the wheel and the up and down keys step it, a double click sets
// `default_value`, so does a Ctrl + click. Dragging with Shift held moves the value at a tenth of the speed (from where it is, not to the pointer, until the button goes up).
// The style gets value 0..1, the real number and its text.
UiFader :: proc(ctx: ^ui.Context, name: string, value: ^f32, minimum: f32 = 0, maximum: f32 = 1, default_value: f32 = 0, size: ui.Size = {}, format: string = "%.2f", disabled: bool = false) -> (changed: bool) {
    id: ui.Id = ui.UiId(ctx, name)
    state: ^ui.WidgetState = ui.stateGet(ctx, id)
    interaction: ui.Interaction = ui.widgetBehavior(ctx, id, disabled)
    range: f32 = maximum - minimum
    set :: proc(value: ^f32, new_value: f32, minimum: f32, maximum: f32) -> bool {
        clamped: f32 = clamp(new_value, min(minimum, maximum), max(minimum, maximum))
        if clamped == value^ { return false }
        value^ = clamped
        return true
    }
    if interaction.pressed && ctx.input.mouse_pressed && .CTRL in ctx.input.modifiers {
        changed = set(value, default_value, minimum, maximum) || changed
        state.cursor = 1                    // the drag that may follow leaves it
        state.drag = ctx.input.mouse_position
    } else if interaction.double_clicked {
        changed = set(value, default_value, minimum, maximum) || changed
    } else if interaction.pressed && (ctx.input.mouse_down || ctx.input.mouse_released) && state.rect.w > 0 && range != 0 {
        // state.cursor: 0 the pointer sets the value, 1 a Ctrl + click set the default, 2 a fine drag (relative, Shift makes it a tenth)
        if ctx.input.mouse_pressed {
            state.drag = ctx.input.mouse_position
            state.cursor = 0
        }
        if state.cursor == 0 && .SHIFT in ctx.input.modifiers {
            state.cursor = 2
            state.drag = ctx.input.mouse_position
        }
        handle: f32 = FaderHandleHeight(state.rect.z)
        run: f32 = max(state.rect.w - handle, 1)
        switch state.cursor {
        case 0:
            t: f32 = clamp(1 - (ctx.input.mouse_position.y - state.rect.y - handle * 0.5) / run, 0, 1)
            changed = set(value, minimum + t * range, minimum, maximum) || changed
        case 2:
            moved: f32 = (state.drag.y - ctx.input.mouse_position.y) / run
            state.drag = ctx.input.mouse_position
            changed = set(value, value^ + moved * range * (ui.KNOB_FINE_FACTOR if .SHIFT in ctx.input.modifiers else 1), minimum, maximum) || changed
        }
    }
    if interaction.hovered && ctx.input.wheel.y != 0 {
        changed = set(value, value^ + ctx.input.wheel.y * range * WHEEL_STEP, minimum, maximum) || changed
    }
    // up and down of the navigation (up turns it up): a twentieth of the range per step
    state.adjustable = true
    state.adjust_vertical = true
    if state.pending_adjust != 0 {
        changed = set(value, value^ - f32(state.pending_adjust) * range / 20, minimum, maximum) || changed
    }
    state.pending_adjust = 0
    metrics: ^ui.Metrics = &ctx.style.metrics
    flags: ui.Flags = {.DISABLED} if disabled else {}
    ui.ElementOpen(ctx, {
        id = id,
        layout = {size = ui.widgetSize(size, metrics.control_height * 1.2, metrics.control_height * 5)},
        hit = {} if disabled else {.INTERACTIVE},
        cursor = .RESIZE_VERTICAL,
        draw = {
            kind = .FADER, name = ui.IdSplitName(name), text = ui.UiFormat(ctx, format, value^),
            value = normalizedOf(value^, minimum, maximum), actual = value^, minimum = minimum, maximum = maximum,
            ratio = normalizedOf(default_value, minimum, maximum),
            font_size = metrics.font_size, flags = flags,
        },
    })
    ui.ElementClose(ctx)
    return
}

// A level meter: `level` between `minimum` and `maximum` (any unit, a program that wants decibels gives them), and `peak`, a mark that the program holds and
// lets fall (a number outside of the range shows none). Standing (the default) or lying. Nothing to click. The style gets value 0..1 for the level and
// `ratio` 0..1 for the peak (negative: none); `cursor` is 1 for a meter that lies.
UiMeter :: proc(ctx: ^ui.Context, name: string, level: f32, peak: f32 = -ui.INFINITE, minimum: f32 = 0, maximum: f32 = 1, size: ui.Size = {}, horizontal: bool = false) {
    metrics: ^ui.Metrics = &ctx.style.metrics
    long: f32 = metrics.control_height * 5
    thin: f32 = metrics.control_height * 0.6
    peak_value: f32 = -1
    if peak >= minimum && peak <= maximum { peak_value = normalizedOf(peak, minimum, maximum) }
    ui.ElementOpen(ctx, {
        id = ui.UiId(ctx, name),
        layout = {size = ui.widgetSize(size, long if horizontal else thin, thin if horizontal else long)},
        draw = {
            kind = .METER, name = ui.IdSplitName(name), value = normalizedOf(level, minimum, maximum), actual = level,
            minimum = minimum, maximum = maximum, ratio = peak_value, cursor = 1 if horizontal else 0, font_size = metrics.font_size,
        },
    })
    ui.ElementClose(ctx)
}
