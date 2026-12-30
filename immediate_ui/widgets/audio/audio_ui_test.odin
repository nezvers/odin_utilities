#+build !js

package ui_audio

import "core:math"
import "core:testing"
import th "../../harness"
import ui "../.."
import ui_color "../color"

@(private = "file")
audioFrame :: proc(harness: ^th.Harness, input: ui.Input, knob: ^f32, fader: ^f32) -> (knob_changed: bool, fader_changed: bool) {
    th.frame(harness, input)
    knob_changed = UiKnob(&harness.ctx, "Gain", knob, 0, 10, 5, {ui.Fixed(40), ui.Fixed(40)})
    fader_changed = UiFader(&harness.ctx, "Vol", fader, 0, 1, 0.5, {ui.Fixed(20), ui.Fixed(100)})
    UiMeter(&harness.ctx, "Level", 0.5, 0.8)
    ui.UiEnd(&harness.ctx)
    ui.UiRender(&harness.ctx)
    return
}

@(test)
test_a_knob_drags_a_tenth_as_fast_with_shift_and_resets_on_ctrl_click :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    knob: f32 = 5
    fader: f32 = 0.5
    with :: proc(input: ui.Input, modifiers: ui.Modifiers) -> ui.Input {
        result: ui.Input = input
        result.modifiers = modifiers
        return result
    }
    for _ in 0 ..< 3 { audioFrame(harness, th.pointerAt({20, 20}), &knob, &fader) }
    audioFrame(harness, with(th.pointerAt({20, 20}, true, true), {.SHIFT}), &knob, &fader)
    for i in 1 ..= 8 { audioFrame(harness, with(th.pointerAt({20, 20 - f32(i) * 10}, true), {.SHIFT}), &knob, &fader) }
    audioFrame(harness, th.pointerAt({20, -60}, false, false, true), &knob, &fader)
    testing.expect(t, abs(knob - (5 + 10 * 80.0 * ui.KNOB_FINE_FACTOR / KNOB_DRAG_PIXELS)) < 0.01, "Shift: a tenth of the speed")
    // Ctrl + click: the default, and dragging on does not move it
    audioFrame(harness, th.pointerAt({20, 20}), &knob, &fader)
    audioFrame(harness, with(th.pointerAt({20, 20}, true, true), {.CTRL}), &knob, &fader)
    testing.expect_value(t, knob, 5)
    for i in 1 ..= 4 { audioFrame(harness, with(th.pointerAt({20, 20 - f32(i) * 10}, true), {.CTRL}), &knob, &fader) }
    audioFrame(harness, th.pointerAt({20, -20}, false, false, true), &knob, &fader)
    testing.expect_value(t, knob, 5)
}

@(test)
test_a_fader_drags_fine_with_shift_and_resets_on_ctrl_click :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    knob: f32 = 5
    fader: f32 = 0.5
    with :: proc(input: ui.Input, modifiers: ui.Modifiers) -> ui.Input {
        result: ui.Input = input
        result.modifiers = modifiers
        return result
    }
    for _ in 0 ..< 3 { audioFrame(harness, th.pointerAt({20, 20}), &knob, &fader) }
    state: ^ui.WidgetState = ui.stateFind(&harness.ctx, ui.UiIdPath("Vol"))
    if !testing.expect(t, state != nil) { return }
    middle: ui.Vec2 = {state.rect.x + state.rect.z / 2, state.rect.y + state.rect.w / 2}
    audioFrame(harness, th.pointerAt(middle), &knob, &fader)
    // Shift: the value moves from where it was, by a tenth of the distance the pointer went
    audioFrame(harness, with(th.pointerAt(middle, true, true), {.SHIFT}), &knob, &fader)
    testing.expect(t, th.near(fader, 0.5), "a Shift press does not jump to the pointer")
    audioFrame(harness, with(th.pointerAt({middle.x, middle.y - 30}, true), {.SHIFT}), &knob, &fader)
    run: f32 = max(state.rect.w - FaderHandleHeight(state.rect.z), 1)
    testing.expect(t, th.near(fader, 0.5 + 30 / run * ui.KNOB_FINE_FACTOR), "a tenth of the speed")
    audioFrame(harness, th.pointerAt({middle.x, middle.y - 30}, false, false, true), &knob, &fader)
    // Ctrl + click: the default
    audioFrame(harness, th.pointerAt({middle.x, middle.y - 30}), &knob, &fader)
    audioFrame(harness, with(th.pointerAt({middle.x, middle.y - 30}, true, true), {.CTRL}), &knob, &fader)
    testing.expect(t, th.near(fader, 0.5), "Ctrl + click sets the default")
}

@(test)
test_a_knob_turns_by_dragging_up_and_resets_on_a_double_click :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    knob: f32 = 5
    fader: f32 = 0.5
    for _ in 0 ..< 3 { audioFrame(harness, th.pointerAt({20, 20}), &knob, &fader) }
    audioFrame(harness, th.pointerAt({20, 20}, true, true), &knob, &fader)
    // 80 pixels up is half of the whole drag distance: half of the range
    for i in 1 ..= 8 { audioFrame(harness, th.pointerAt({20, 20 - f32(i) * 10}, true), &knob, &fader) }
    audioFrame(harness, th.pointerAt({20, -60}, false, false, true), &knob, &fader)
    testing.expect(t, abs(knob - (5 + 10 * 80.0 / KNOB_DRAG_PIXELS)) < 0.01 || knob == 10, "dragging up turns it up")
    // down again, below the start: it stops at the minimum
    audioFrame(harness, th.pointerAt({20, 20}), &knob, &fader)
    audioFrame(harness, th.pointerAt({20, 20}, true, true), &knob, &fader)
    for i in 1 ..= 30 { audioFrame(harness, th.pointerAt({20, 20 + f32(i) * 10}, true), &knob, &fader) }
    audioFrame(harness, th.pointerAt({20, 320}, false, false, true), &knob, &fader)
    testing.expect_value(t, knob, 0)
    // a second press within the double click time sets the default
    audioFrame(harness, th.pointerAt({20, 20}), &knob, &fader)
    audioFrame(harness, th.pointerAt({20, 20}, true, true), &knob, &fader)
    audioFrame(harness, th.pointerAt({20, 20}, false, false, true), &knob, &fader)
    audioFrame(harness, th.pointerAt({20, 20}, true, true), &knob, &fader)
    audioFrame(harness, th.pointerAt({20, 20}, false, false, true), &knob, &fader)
    testing.expect_value(t, knob, 5)
    // what the style gets: the value 0..1 and where the default is
    testing.expect(t, th.near(th.seen.last[.KNOB].value, 0.5) && th.near(th.seen.last[.KNOB].ratio, 0.5))
}

@(test)
test_a_fader_follows_the_pointer_and_a_meter_shows_a_level_and_its_peak :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    knob: f32 = 5
    fader: f32 = 0.5
    // the fader is declared after the knob (40 high) in a column: it starts at y 40, 100 high
    for _ in 0 ..< 3 { audioFrame(harness, th.pointerAt({10, 60}), &knob, &fader) }
    audioFrame(harness, th.pointerAt({10, 60}, true, true), &knob, &fader)
    testing.expect(t, abs(fader - (1 - (60.0 - 40 - 7) / (100 - 14))) < 0.001, "the top is the maximum, the middle of the handle is at the pointer")
    audioFrame(harness, th.pointerAt({10, 400}, true), &knob, &fader)
    testing.expect_value(t, fader, 0)                           // past the bottom: the minimum
    audioFrame(harness, th.pointerAt({10, 400}, false, false, true), &knob, &fader)
    meter: ui.DrawInfo = th.seen.last[.METER]
    testing.expect(t, th.near(meter.value, 0.5) && th.near(meter.ratio, 0.8) && meter.cursor == 0)
}

@(test)
test_every_interactive_widget_is_reached_by_the_tab_key_and_draws_its_focus :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    @(static) flag: bool
    @(static) number: f32
    @(static) integer: int
    @(static) choice: int
    @(static) tab: int
    @(static) color: [3]f32
    @(static) knob: f32
    @(static) text: [16]u8
    @(static) text_length: int
    options: []string = {"one", "two", "three"}
    build :: proc(ctx: ^ui.Context, options: []string) {
        ui.UiButton(ctx, "button")
        ui.UiToggle(ctx, "toggle", &flag)
        ui.UiSlider(ctx, "slider", &number)
        _, _ = ui.UiTextField(ctx, "field", text[:], &text_length)
        ui.UiDropdown(ctx, "dropdown", options, &choice)
        ui.UiRadio(ctx, "radio", &choice, 1)
        ui.UiSelectable(ctx, "selectable", false)
        ui.UiTabBar(ctx, "tabs", options, &tab)
        ui.UiArrowButton(ctx, "arrow", .UP)
        ui.UiDrag(ctx, "drag", &number)
        ui.UiSliderInt(ctx, "sliderint", &integer, 0, 10)
        ui.UiInputInt(ctx, "inputint", &integer)
        UiKnob(ctx, "knob", &knob)
        UiFader(ctx, "fader", &knob)
        ui.UiColorButton(ctx, "swatch", color)
        ui_color.UiColorPicker(ctx, "picker", &color)
        ui.UiCombo(ctx, "combo", options, &choice)
        ui.UiCollapsing(ctx, "collapsing")
    }
    for _ in 0 ..< 3 {
        th.frame(harness, screen = {400, 1000})
        build(&harness.ctx, options)
        ui.UiEnd(&harness.ctx)
    }
    visited: map[ui.Id]ui.StyleKind
    defer delete(visited)
    wanted: int
    for i in 0 ..< harness.ctx.hit_count {
        box: ^ui.HitBox = &harness.ctx.hits[i]
        if .INTERACTIVE in box.kinds && .NO_FOCUS not_in box.kinds && box.id != 0 { wanted += 1 }
    }
    for _ in 0 ..< 60 {
        input: ui.Input = th.pointerAt({-50, -50})
        input.actions = {.FOCUS_NEXT}
        th.frame(harness, input, {400, 1000})
        build(&harness.ctx, options)
        ui.UiEnd(&harness.ctx)
        ui.UiRender(&harness.ctx)
        for i in 0 ..< th.seen.focused_count {
            if th.seen.focused[i] == harness.ctx.focus && harness.ctx.focus != 0 {
                for j in 0 ..< harness.ctx.command_count {
                    if harness.ctx.commands[j].info.id == harness.ctx.focus { visited[harness.ctx.focus] = harness.ctx.commands[j].info.kind }
                }
            }
        }
        th.seen.focused_count = 0
        if harness.ctx.focus != 0 && harness.ctx.focus not_in visited { visited[harness.ctx.focus] = .NONE }   // reached, but nothing was drawn with the flag
    }
    testing.expect(t, wanted >= 25, "the screen has all the widgets")
    reached: int
    for _, kind in visited { if kind != .NONE { reached += 1 } }
    testing.expect_value(t, len(visited), wanted)                       // the tab key reaches every widget that takes the pointer
    testing.expect_value(t, reached, wanted)                            // and each one is drawn with the FOCUSED flag, so a style can show it
}

// A bar 160 wide at x 0 (the test style: control width 160, height 24)
@(private = "file")
barFrame :: proc(harness: ^th.Harness, input: ui.Input, value: ^f32, spec: ValueBarSpec) -> (changed: bool) {
    th.frame(harness, input)
    changed = UiValueBar(&harness.ctx, "Level", value, spec)
    ui.UiEnd(&harness.ctx)
    ui.UiRender(&harness.ctx)
    return
}

@(private = "file")
barPress :: proc(harness: ^th.Harness, at: ui.Vec2, value: ^f32, spec: ValueBarSpec, modifiers: ui.Modifiers = {}) {
    input: ui.Input = th.pointerAt(at, down = true, pressed = true)
    input.modifiers = modifiers
    barFrame(harness, th.pointerAt(at), value, spec)
    barFrame(harness, input, value, spec)
}

@(test)
test_value_bar_drags_relative_to_the_press :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    value: f32 = 0.5
    spec: ValueBarSpec = {}
    barFrame(harness, th.pointerAt({-100, -100}), &value, spec)
    barPress(harness, {20, 12}, &value, spec)
    testing.expect(t, th.near(value, 0.5), "a press alone does not move the value (the bar does not jump to the pointer)")
    barFrame(harness, th.pointerAt({52, 12}, down = true), &value, spec)
    testing.expect(t, th.near(value, 0.7), "32 of 160 pixels is 0.2 of the range")
    fine: ui.Input = th.pointerAt({92, 12}, down = true)
    fine.modifiers = {.SHIFT}
    barFrame(harness, fine, &value, spec)
    testing.expect(t, th.near(value, 0.72), "Shift: the 40 pixels count a tenth")
    barFrame(harness, th.pointerAt({500, 12}, down = true), &value, spec)
    testing.expect_value(t, value, 1)
    info: ui.DrawInfo = th.seen.last[.VALUE_BAR]
    testing.expect_value(t, info.value, 1)
    testing.expect_value(t, info.text, "1.00")
}

@(test)
test_value_bar_snaps_resets_and_fills_from_the_middle :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    value: f32 = 0
    spec: ValueBarSpec = {minimum = -12, maximum = 12, default_value = 0, snap = 1, bipolar = true, format = "%.0f dB"}
    barFrame(harness, th.pointerAt({-100, -100}), &value, spec)
    info: ui.DrawInfo = th.seen.last[.VALUE_BAR]
    testing.expect(t, th.near(info.value, 0.5) && th.near(info.ratio, 0.5), "a bipolar bar at zero: the fill starts and ends in the middle")
    barPress(harness, {80, 12}, &value, spec)
    barFrame(harness, th.pointerAt({80 + 17, 12}, down = true), &value, spec)
    testing.expect_value(t, value, 3)            // 17 of 160 pixels is 2.55 of the range 24, on the grid of 1: 3
    barFrame(harness, th.pointerAt({80 + 17, 12}, released = true), &value, spec)
    for _ in 0 ..< 30 { barFrame(harness, th.pointerAt({-100, -100}), &value, spec) }        // longer than a double click
    // Ctrl + click puts the default back
    barPress(harness, {80, 12}, &value, spec, {.CTRL})
    testing.expect_value(t, value, 0)
    // the arrows of the navigation step by the snap
    value = 3
    harness.ctx.focus = ui.UiId(&harness.ctx, "Level")
    th.frame(harness)
    UiValueBar(&harness.ctx, "Level", &value, spec)
    ui.UiEnd(&harness.ctx)
    ui.UiNavigate(&harness.ctx, .RIGHT)
    barFrame(harness, th.pointerAt({-100, -100}), &value, spec)
    testing.expect_value(t, value, 4)
}

@(test)
test_value_bar_types_a_number :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    value: f32 = 0.25
    spec: ValueBarSpec = {minimum = 0, maximum = 100, format = "%.1f"}
    barFrame(harness, th.pointerAt({-100, -100}), &value, spec)
    // a double click opens the entry with the number selected
    barFrame(harness, th.pointerAt({40, 12}), &value, spec)
    barFrame(harness, th.pointerAt({40, 12}, down = true, pressed = true), &value, spec)
    barFrame(harness, th.pointerAt({40, 12}, released = true), &value, spec)
    barFrame(harness, th.pointerAt({40, 12}, down = true, pressed = true), &value, spec)
    testing.expect(t, harness.ctx.entry_id != 0, "the second press of a double click starts the typing")
    barFrame(harness, th.pointerAt({40, 12}, released = true), &value, spec)
    typed: ui.Input = th.pointerAt({40, 12})
    copy(typed.text[:], "37.5")
    typed.text_count = 4
    barFrame(harness, typed, &value, spec)
    changed: bool = barFrame(harness, (ui.Input){mouse_position = {40, 12}, keys = {.ENTER}}, &value, spec)
    testing.expect(t, changed && th.near(value, 37.5), "Enter keeps the typed number")
    testing.expect_value(t, harness.ctx.entry_id, ui.Id(0))
    // Escape leaves the value alone
    barFrame(harness, th.pointerAt({40, 12}, down = true, pressed = true), &value, spec)
    barFrame(harness, th.pointerAt({40, 12}, released = true), &value, spec)
    barFrame(harness, th.pointerAt({40, 12}, down = true, pressed = true), &value, spec)
    barFrame(harness, th.pointerAt({40, 12}, released = true), &value, spec)
    testing.expect(t, harness.ctx.entry_id != 0)
    typed = th.pointerAt({40, 12})
    copy(typed.text[:], "99")
    typed.text_count = 2
    barFrame(harness, typed, &value, spec)
    barFrame(harness, (ui.Input){mouse_position = {40, 12}, keys = {.ESCAPE}, actions = {.CANCEL}}, &value, spec)
    testing.expect(t, th.near(value, 37.5) && harness.ctx.entry_id == 0, "Escape cancels")
}

@(test)
test_value_bar_pan_text :: proc(t: ^testing.T) {
    buffer: [16]u8
    testing.expect_value(t, valueBarPanText(-0.3, buffer[:]), "30L")
    testing.expect_value(t, valueBarPanText(0, buffer[:]), "C")
    testing.expect_value(t, valueBarPanText(0.12, buffer[:]), "12R")
    value, ok := valueBarPanParse("25L")
    testing.expect(t, ok && th.near(value, -0.25))
    value, ok = valueBarPanParse("c")
    testing.expect(t, ok && value == 0)
    value, ok = valueBarPanParse("40")
    testing.expect(t, ok && th.near(value, 0.4), "a number without a side is the right")
    _, ok = valueBarPanParse("left")
    testing.expect(t, !ok)
}

@(private = "file")
PianoLog :: struct {
    events: [32]PianoEvent,
    count: int,
}

@(private = "file")
pianoLogger :: proc(roll: ^PianoRoll, event: ^PianoEvent) {
    log: ^PianoLog = cast(^PianoLog)roll.user
    if log.count < len(log.events) {
        log.events[log.count] = event^
        log.count += 1
    }
}

@(private = "file")
pianoCount :: proc(log: ^PianoLog, kind: PianoEventKind) -> (count: int) {
    for i in 0 ..< log.count {
        if log.events[i].kind == kind { count += 1 }
    }
    return
}

@(private = "file")
rollFrame :: proc(harness: ^th.Harness, input: ui.Input, roll: ^PianoRoll, view: ^PianoRollView) {
    th.frame(harness, input)
    UiPianoRoll(&harness.ctx, "roll", roll, view)
    ui.UiEnd(&harness.ctx)
    ui.UiRender(&harness.ctx)
}

@(private = "file")
rollIdle :: proc(harness: ^th.Harness, roll: ^PianoRoll, view: ^PianoRollView) {
    for _ in 0 ..< 30 { rollFrame(harness, th.pointerAt({-100, -100}), roll, view) }     // longer than a double click
}

@(private = "file")
rollClick :: proc(harness: ^th.Harness, at: ui.Vec2, roll: ^PianoRoll, view: ^PianoRollView, modifiers: ui.Modifiers = {}) {
    press: ui.Input = th.pointerAt(at, down = true, pressed = true)
    press.modifiers = modifiers
    rollFrame(harness, th.pointerAt(at), roll, view)
    rollFrame(harness, press, roll, view)
    rollFrame(harness, th.pointerAt(at, released = true), roll, view)
    rollIdle(harness, roll, view)
}

@(private = "file")
rollDrag :: proc(harness: ^th.Harness, from: ui.Vec2, to: ui.Vec2, roll: ^PianoRoll, view: ^PianoRollView) {
    rollFrame(harness, th.pointerAt(from), roll, view)
    rollFrame(harness, th.pointerAt(from, down = true, pressed = true), roll, view)
    rollFrame(harness, th.pointerAt(to, down = true), roll, view)
    rollFrame(harness, th.pointerAt(to, released = true), roll, view)
    rollIdle(harness, roll, view)
}

@(test)
test_piano_roll_geometry_agrees_with_itself :: proc(t: ^testing.T) {
    view: PianoRollView = {top_pitch = 85, origin = 2, zoom = 40, row_height = 12}
    areas: PianoAreas = PianoRollAreas(&view, {10, 20, 600, 400})
    testing.expect(t, th.near(areas.grid.x, 10 + PIANO_KEYS_WIDTH) && th.near(areas.grid.y, 20 + PIANO_RULER_HEIGHT))
    testing.expect(t, th.near(areas.lane.w, PIANO_LANE_HEIGHT) && th.near(areas.grid.w + areas.lane.w + PIANO_RULER_HEIGHT, 400), "ruler, grid and lane fill the height")
    for beat in ([]f64{2, 3.5, 10}) {
        testing.expect(t, abs(PianoRollBeatAt(&view, areas, PianoRollBeatX(&view, areas, beat)) - beat) < 1e-4)
    }
    for pitch in ([]int{84, 60, 55}) {
        y: f32 = PianoRollPitchY(&view, areas, pitch)
        testing.expect_value(t, PianoRollPitchAt(&view, areas, y + 1), pitch)
        testing.expect_value(t, PianoRollPitchAt(&view, areas, y + 11), pitch)
    }
    testing.expect(t, th.near(PianoRollPitchY(&view, areas, 84), areas.grid.y), "the highest row of a view that starts at 85 is at the top")
    view.scale_mask = 0b101010110101       // major from the root
    testing.expect(t, PianoRollInScale(&view, 60) && PianoRollInScale(&view, 64) && !PianoRollInScale(&view, 61))
    view.scale_root = 2
    testing.expect(t, PianoRollInScale(&view, 62) && !PianoRollInScale(&view, 63))
}

@(test)
test_piano_roll_adds_moves_resizes_and_removes_notes :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    storage: [8]PianoNote
    log: PianoLog
    roll: PianoRoll
    PianoRollInit(&roll, storage[:], 4, &log)
    roll.on_event = pianoLogger
    view: PianoRollView = {snap = 0.25}
    rollFrame(harness, th.pointerAt({-100, -100}), &roll, &view)
    rollFrame(harness, th.pointerAt({-100, -100}), &roll, &view)
    // the grid starts at (56, 22), 48 pixels a beat, 16 a row, the top row is the pitch 84

    at: ui.Vec2 = {56 + 48 * 2 + 5, 22 + 16 * 4 + 5}
    rollFrame(harness, th.pointerAt(at), &roll, &view)
    rollFrame(harness, th.pointerAt(at, down = true, pressed = true), &roll, &view)
    rollFrame(harness, th.pointerAt(at, released = true), &roll, &view)
    rollFrame(harness, th.pointerAt(at, down = true, pressed = true), &roll, &view)
    rollFrame(harness, th.pointerAt(at, released = true), &roll, &view)
    rollIdle(harness, &roll, &view)
    testing.expect_value(t, roll.count, 1)
    testing.expect(t, th.near(f32(roll.notes[0].start), 2) && roll.notes[0].pitch == 80 && th.near(f32(roll.notes[0].length), 0.25), "on the grid, at the row that was pressed")
    testing.expect(t, roll.notes[0].selected)
    testing.expect_value(t, pianoCount(&log, .ADDED), 1)

    // the note is 12 pixels wide at x 152: a drag from its body moves it by whole steps and rows
    body: ui.Vec2 = {56 + 96 + 3, 22 + 16 * 4 + 8}
    rollDrag(harness, body, body + {48, -16}, &roll, &view)
    testing.expect(t, th.near(f32(roll.notes[0].start), 3) && roll.notes[0].pitch == 81, "a beat later and a pitch higher")
    testing.expect_value(t, pianoCount(&log, .MOVED), 1)
    moved: PianoEvent = log.events[log.count - 1]
    testing.expect(t, moved.kind == .MOVED && th.near(f32(moved.delta_beats), 1) && moved.delta_pitch == 1)

    // the right edge changes the length, on the grid
    edge: ui.Vec2 = {56 + 144 + 10, 22 + 16 * 3 + 8}
    rollDrag(harness, edge, edge + {24, 0}, &roll, &view)
    testing.expect(t, th.near(f32(roll.notes[0].length), 0.75) && th.near(f32(roll.notes[0].start), 3), "half a beat longer")
    rollDrag(harness, edge + {24, 0}, edge + {-400, 0}, &roll, &view)
    testing.expect(t, th.near(f32(roll.notes[0].length), 0.25), "the length stops at the snap step")

    // the velocity lane is the bottom 80 pixels of the widget
    areas: PianoAreas = PianoRollAreas(&view, view.rect)
    stem: ui.Vec2 = {PianoRollBeatX(&view, areas, 3), areas.lane.y + 20}
    half: ui.Vec2 = {stem.x, areas.lane.y + areas.lane.w - 4 - (areas.lane.w - 8) * 0.5}
    rollDrag(harness, stem, half, &roll, &view)
    testing.expect(t, abs(roll.notes[0].velocity - 0.5) < 0.02, "half of the height of the lane")
    testing.expect_value(t, pianoCount(&log, .VELOCITY), 1)

    harness.ctx.focus = ui.UiId(&harness.ctx, "roll")
    rollFrame(harness, (ui.Input){mouse_position = {-100, -100}, keys = {.DELETE}}, &roll, &view)
    testing.expect_value(t, roll.count, 0)
    testing.expect_value(t, pianoCount(&log, .REMOVED), 1)
}

@(test)
test_piano_roll_selection_keys_and_the_ruler :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    storage: [8]PianoNote
    log: PianoLog
    roll: PianoRoll
    PianoRollInit(&roll, storage[:], 4, &log)
    roll.on_event = pianoLogger
    view: PianoRollView = {snap = 1}
    PianoRollAdd(&roll, 0, 1, 84)
    PianoRollAdd(&roll, 2, 1, 84)
    rollFrame(harness, th.pointerAt({-100, -100}), &roll, &view)
    rollFrame(harness, th.pointerAt({-100, -100}), &roll, &view)
    first: ui.Vec2 = {56 + 10, 22 + 8}
    second: ui.Vec2 = {56 + 96 + 10, 22 + 8}
    rollClick(harness, first, &roll, &view)
    testing.expect(t, roll.notes[0].selected && !roll.notes[1].selected)
    rollClick(harness, second, &roll, &view, {.SHIFT})
    testing.expect(t, roll.notes[0].selected && roll.notes[1].selected, "Shift adds to the selection")
    rollClick(harness, {56 + 300, 22 + 16 * 8}, &roll, &view)
    testing.expect_value(t, PianoRollSelectedCount(&roll), 0)
    // a key plays and stops, a drag glides to the next key
    rollDrag(harness, {20, 22 + 8}, {20, 22 + 16 + 8}, &roll, &view)
    testing.expect_value(t, pianoCount(&log, .PREVIEW_ON), 2)
    testing.expect_value(t, pianoCount(&log, .PREVIEW_OFF), 2)
    // the ruler moves the playhead, on the grid
    rollClick(harness, {56 + 48 * 5 + 20, 10}, &roll, &view)
    testing.expect(t, view.show_playhead && th.near(f32(view.playhead), 5))
    testing.expect_value(t, pianoCount(&log, .SEEK), 1)
    // the wheel scrolls the pitches, Ctrl zooms around the pointer
    top: f32 = view.top_pitch
    wheel: ui.Input = th.pointerAt({200, 100})
    wheel.wheel = {0, -1}
    rollFrame(harness, wheel, &roll, &view)
    testing.expect(t, view.top_pitch < top, "the wheel down shows lower pitches")
    zoom: f32 = PianoRollZoom(&view)
    wheel.wheel = {0, 1}
    wheel.modifiers = {.CTRL}
    rollFrame(harness, wheel, &roll, &view)
    testing.expect(t, PianoRollZoom(&view) > zoom)
}

@(test)
test_piano_roll_refuses_a_note_when_the_storage_is_full :: proc(t: ^testing.T) {
    storage: [2]PianoNote
    roll: PianoRoll
    PianoRollInit(&roll, storage[:])
    _, a := PianoRollAdd(&roll, 0, 1, 60)
    _, b := PianoRollAdd(&roll, 1, 1, 62)
    _, c := PianoRollAdd(&roll, 2, 1, 64)
    testing.expect(t, a && b && !c)
    PianoRollRemove(&roll, 0)
    testing.expect(t, roll.count == 1 && roll.notes[0].pitch == 62, "the notes after the removed one move up")
}

@(private = "file")
FreqLog :: struct {
    events: [32]FreqEvent,
    count: int,
}

@(private = "file")
freqLogger :: proc(graph: ^FreqGraph, event: ^FreqEvent) {
    log: ^FreqLog = cast(^FreqLog)graph.user
    if log.count < len(log.events) {
        log.events[log.count] = event^
        log.count += 1
    }
}

@(private = "file")
freqCount :: proc(log: ^FreqLog, kind: FreqEventKind) -> (count: int) {
    for i in 0 ..< log.count {
        if log.events[i].kind == kind { count += 1 }
    }
    return
}

@(private = "file")
freqFrame :: proc(harness: ^th.Harness, input: ui.Input, graph: ^FreqGraph, view: ^FreqGraphView) {
    th.frame(harness, input)
    UiFreqGraph(&harness.ctx, "eq", graph, view)
    ui.UiEnd(&harness.ctx)
    ui.UiRender(&harness.ctx)
}

@(private = "file")
freqIdle :: proc(harness: ^th.Harness, graph: ^FreqGraph, view: ^FreqGraphView) {
    for _ in 0 ..< 30 { freqFrame(harness, th.pointerAt({-100, -100}), graph, view) }
}

@(private = "file")
freqDrag :: proc(harness: ^th.Harness, from: ui.Vec2, to: ui.Vec2, graph: ^FreqGraph, view: ^FreqGraphView, modifiers: ui.Modifiers = {}) {
    down: ui.Input = th.pointerAt(from, down = true, pressed = true)
    move: ui.Input = th.pointerAt(to, down = true)
    up: ui.Input = th.pointerAt(to, released = true)
    down.modifiers, move.modifiers, up.modifiers = modifiers, modifiers, modifiers
    freqFrame(harness, th.pointerAt(from), graph, view)
    freqFrame(harness, down, graph, view)
    freqFrame(harness, move, graph, view)
    freqFrame(harness, up, graph, view)
    freqIdle(harness, graph, view)
}

@(test)
test_freq_band_responses_match_the_filters :: proc(t: ^testing.T) {
    bell: FreqBand = {kind = .BELL, frequency = 1000, gain = 6, q = 1, enabled = true}
    testing.expect(t, abs(FreqBandResponse(bell, 48000, 1000) - 6) < 0.05, "the bell has its gain at its frequency")
    testing.expect(t, abs(FreqBandResponse(bell, 48000, 20)) < 0.2 && abs(FreqBandResponse(bell, 48000, 20000)) < 0.5, "and nothing far away")
    narrow: FreqBand = bell
    narrow.q = 8
    testing.expect(t, FreqBandResponse(narrow, 48000, 1300) < FreqBandResponse(bell, 48000, 1300), "a higher Q is narrower")
    low_cut: FreqBand = {kind = .LOW_CUT, frequency = 100, q = 0.7071, enabled = true}
    testing.expect(t, FreqBandResponse(low_cut, 48000, 20) < -20 && abs(FreqBandResponse(low_cut, 48000, 5000)) < 0.1)
    testing.expect(t, abs(FreqBandResponse(low_cut, 48000, 100) + 3.01) < 0.1, "a Butterworth cut is -3 dB at its corner")
    high_cut: FreqBand = {kind = .HIGH_CUT, frequency = 5000, q = 0.7071, enabled = true}
    testing.expect(t, FreqBandResponse(high_cut, 48000, 20000) < -15 && abs(FreqBandResponse(high_cut, 48000, 100)) < 0.1)
    low_shelf: FreqBand = {kind = .LOW_SHELF, frequency = 200, gain = 6, enabled = true}
    testing.expect(t, abs(FreqBandResponse(low_shelf, 48000, 20) - 6) < 0.3 && abs(FreqBandResponse(low_shelf, 48000, 10000)) < 0.3)
    high_shelf: FreqBand = {kind = .HIGH_SHELF, frequency = 4000, gain = -6, enabled = true}
    testing.expect(t, abs(FreqBandResponse(high_shelf, 48000, 20000) + 6) < 0.5 && abs(FreqBandResponse(high_shelf, 48000, 100)) < 0.3)
    notch: FreqBand = {kind = .NOTCH, frequency = 1000, q = 4, enabled = true}
    testing.expect(t, FreqBandResponse(notch, 48000, 1000) < -30 && abs(FreqBandResponse(notch, 48000, 100)) < 0.5)
    storage: [3]FreqBand
    graph: FreqGraph
    FreqGraphInit(&graph, storage[:])
    FreqGraphAdd(&graph, .BELL, 1000, 6, 1)
    FreqGraphAdd(&graph, .BELL, 1000, -6, 1)
    testing.expect(t, abs(FreqGraphResponse(&graph, 1000)) < 0.1, "two opposite bells cancel")
    graph.bands[1].enabled = false
    testing.expect(t, abs(FreqGraphResponse(&graph, 1000) - 6) < 0.05, "a disabled band does not count")
}

@(test)
test_freq_graph_geometry_agrees_with_itself :: proc(t: ^testing.T) {
    view: FreqGraphView = {range_db = 12}
    areas: FreqAreas = FreqGraphAreas({10, 20, 640, 360})
    for frequency in ([]f32{20, 100, 1000, 12345, 20000}) {
        back: f32 = FreqGraphFrequencyAt(&view, areas, FreqGraphX(&view, areas, frequency))
        testing.expect(t, abs(back - frequency) / frequency < 0.001)
    }
    testing.expect(t, th.near(FreqGraphX(&view, areas, 20), areas.grid.x) && th.near(FreqGraphX(&view, areas, 20000), areas.grid.x + areas.grid.z))
    testing.expect(t, th.near(FreqGraphX(&view, areas, 632.4), areas.grid.x + areas.grid.z * 0.5), "the middle is the geometric mean")
    testing.expect(t, th.near(FreqGraphY(&view, areas, 0), areas.grid.y + areas.grid.w * 0.5))
    testing.expect(t, th.near(FreqGraphY(&view, areas, 12), areas.grid.y) && th.near(FreqGraphGainAt(&view, areas, FreqGraphY(&view, areas, -7)), -7))
    cut: FreqBand = {kind = .LOW_CUT, frequency = 80, gain = 9}
    testing.expect(t, th.near(FreqGraphNode(&view, areas, cut).y, FreqGraphY(&view, areas, 0)), "a cut sits on the zero line")
}

@(test)
test_freq_graph_adds_drags_and_removes_bands :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    storage: [8]FreqBand
    log: FreqLog
    graph: FreqGraph
    FreqGraphInit(&graph, storage[:], 48000, &log)
    graph.on_event = freqLogger
    view: FreqGraphView
    freqFrame(harness, th.pointerAt({-100, -100}), &graph, &view)
    freqFrame(harness, th.pointerAt({-100, -100}), &graph, &view)
    areas: FreqAreas = FreqGraphAreas(view.rect)

    // a double click on empty graph adds a bell there
    at: ui.Vec2 = {FreqGraphX(&view, areas, 1000), FreqGraphY(&view, areas, 6)}
    freqFrame(harness, th.pointerAt(at), &graph, &view)
    freqFrame(harness, th.pointerAt(at, down = true, pressed = true), &graph, &view)
    freqFrame(harness, th.pointerAt(at, released = true), &graph, &view)
    freqFrame(harness, th.pointerAt(at, down = true, pressed = true), &graph, &view)
    freqFrame(harness, th.pointerAt(at, released = true), &graph, &view)
    freqIdle(harness, &graph, &view)
    testing.expect_value(t, graph.count, 1)
    testing.expect(t, abs(graph.bands[0].frequency - 1000) / 1000 < 0.02 && abs(graph.bands[0].gain - 6) < 0.3 && graph.bands[0].kind == .BELL)
    testing.expect_value(t, freqCount(&log, .ADDED), 1)

    // a drag moves it: right raises the frequency, up the gain
    node: ui.Vec2 = FreqGraphNode(&view, areas, graph.bands[0])
    freqDrag(harness, node, node + {60, -20}, &graph, &view)
    testing.expect(t, graph.bands[0].frequency > 1500 && graph.bands[0].gain > 6.5, "moved right and up")
    testing.expect_value(t, freqCount(&log, .CHANGED), 1)

    // Shift: a tenth of the way
    moved: FreqBand = graph.bands[0]
    node = FreqGraphNode(&view, areas, moved)
    freqDrag(harness, node, node + {50, 0}, &graph, &view, {.SHIFT})
    now: ui.Vec2 = FreqGraphNode(&view, areas, graph.bands[0])
    testing.expect(t, abs((now.x - node.x) - 5) < 1, "fine drag")

    // the wheel over the node changes the Q
    node = FreqGraphNode(&view, areas, graph.bands[0])
    q_before: f32 = graph.bands[0].q
    wheel: ui.Input = th.pointerAt(node)
    wheel.wheel = {0, 2}
    freqFrame(harness, wheel, &graph, &view)
    testing.expect(t, graph.bands[0].q > max(q_before, 0.7) * 1.2, "the wheel widens or narrows by Q")

    // Delete removes the selected band
    harness.ctx.focus = ui.UiId(&harness.ctx, "eq")
    freqFrame(harness, (ui.Input){mouse_position = {-100, -100}, keys = {.DELETE}}, &graph, &view)
    testing.expect_value(t, graph.count, 0)
    testing.expect_value(t, freqCount(&log, .REMOVED), 1)
}

@(test)
test_freq_graph_refuses_a_band_when_the_storage_is_full :: proc(t: ^testing.T) {
    storage: [1]FreqBand
    graph: FreqGraph
    FreqGraphInit(&graph, storage[:])
    _, a := FreqGraphAdd(&graph, .BELL, 100)
    _, b := FreqGraphAdd(&graph, .BELL, 200)
    testing.expect(t, a && !b)
}

@(private = "file")
WaveLog :: struct {
    events: [32]WaveEvent,
    count: int,
}

@(private = "file")
waveLogger :: proc(wave: ^Waveform, event: ^WaveEvent) {
    log: ^WaveLog = cast(^WaveLog)wave.user
    if log.count < len(log.events) {
        log.events[log.count] = event^
        log.count += 1
    }
}

@(private = "file")
waveCount :: proc(log: ^WaveLog, kind: WaveEventKind) -> (count: int) {
    for i in 0 ..< log.count {
        if log.events[i].kind == kind { count += 1 }
    }
    return
}

@(private = "file")
waveFrame :: proc(harness: ^th.Harness, input: ui.Input, wave: ^Waveform, view: ^WaveformView) {
    th.frame(harness, input)
    UiWaveform(&harness.ctx, "clip", wave, view)
    ui.UiEnd(&harness.ctx)
    ui.UiRender(&harness.ctx)
}

@(private = "file")
waveIdle :: proc(harness: ^th.Harness, wave: ^Waveform, view: ^WaveformView) {
    for _ in 0 ..< 30 { waveFrame(harness, th.pointerAt({-100, -100}), wave, view) }
}

@(private = "file")
waveDrag :: proc(harness: ^th.Harness, from: ui.Vec2, to: ui.Vec2, wave: ^Waveform, view: ^WaveformView) {
    waveFrame(harness, th.pointerAt(from), wave, view)
    waveFrame(harness, th.pointerAt(from, down = true, pressed = true), wave, view)
    waveFrame(harness, th.pointerAt(to, down = true), wave, view)
    waveFrame(harness, th.pointerAt(to, released = true), wave, view)
    waveIdle(harness, wave, view)
}

@(test)
test_waveform_peaks_agree_with_the_samples :: proc(t: ^testing.T) {
    samples: [5000]f32
    for i in 0 ..< len(samples) { samples[i] = f32(math.sin(f64(i) * 0.37) * math.cos(f64(i) * 0.011)) }
    wave: Waveform
    WaveformInit(&wave, samples[:], 48000)
    peaks: [100]WavePeak
    testing.expect(t, WaveformBuildPeaks(&wave, peaks[:], 64))
    for range in ([][2]int{{0, 5000}, {100, 3000}, {777, 1500}, {10, 40}, {4900, 6000}}) {
        low, high := WaveformRange(&wave, range[0], range[1])
        expected_low, expected_high: f32 = 1e30, -1e30
        for s in samples[clamp(range[0], 0, 5000):clamp(range[1], 0, 5000)] { expected_low, expected_high = min(expected_low, s), max(expected_high, s) }
        testing.expectf(t, low == expected_low && high == expected_high, "range %v: %v %v, expected %v %v", range, low, high, expected_low, expected_high)
    }
    small: [10]WavePeak
    testing.expect(t, !WaveformBuildPeaks(&wave, small[:], 64) && wave.peaks == nil, "a storage that is too small is refused")
}

@(test)
test_waveform_zooms_selects_and_keeps_markers :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    samples: [48000]f32
    for i in 0 ..< len(samples) { samples[i] = f32(math.sin(f64(i) * 0.05)) }
    markers: [4]WaveMarker
    log: WaveLog
    wave: Waveform
    WaveformInit(&wave, samples[:], 48000, markers[:], &log)
    wave.on_event = waveLogger
    view: WaveformView
    waveFrame(harness, th.pointerAt({-100, -100}), &wave, &view)
    waveFrame(harness, th.pointerAt({-100, -100}), &wave, &view)
    areas: WaveAreas = WaveformAreas(view.rect)
    fit: f64 = WaveformSamplesPerPixel(&wave, &view, areas)
    testing.expect(t, abs(fit * f64(areas.body.z) - 48000) < 1, "an unzoomed view holds the whole sample")

    // the wheel zooms in around the pointer: the sample under it stays under it
    mouse: ui.Vec2 = {areas.body.x + areas.body.z * 0.5, areas.body.y + 40}
    under: f64 = WaveformSampleAt(&wave, &view, areas, mouse.x)
    wheel: ui.Input = th.pointerAt(mouse)
    wheel.wheel = {0, 3}
    waveFrame(harness, wheel, &wave, &view)
    testing.expect(t, WaveformSamplesPerPixel(&wave, &view, areas) < fit * 0.7)
    testing.expect(t, abs(WaveformSampleAt(&wave, &view, areas, mouse.x) - under) < 1)
    view.samples_per_pixel, view.origin = 0, 0

    // a double click on the body adds a marker, a drag moves it, a double click on it removes it
    at: ui.Vec2 = {areas.body.x + 100, areas.body.y + 30}
    waveFrame(harness, th.pointerAt(at), &wave, &view)
    waveFrame(harness, th.pointerAt(at, down = true, pressed = true), &wave, &view)
    waveFrame(harness, th.pointerAt(at, released = true), &wave, &view)
    waveFrame(harness, th.pointerAt(at, down = true, pressed = true), &wave, &view)
    waveFrame(harness, th.pointerAt(at, released = true), &wave, &view)
    waveIdle(harness, &wave, &view)
    testing.expect_value(t, wave.marker_count, 1)
    marker_x: f32 = WaveformX(&wave, &view, areas, wave.markers[0].position)
    testing.expect(t, abs(marker_x - at.x) < 1.5)
    waveDrag(harness, {marker_x, at.y}, {marker_x + 50, at.y}, &wave, &view)
    testing.expect(t, abs(WaveformX(&wave, &view, areas, wave.markers[0].position) - (marker_x + 50)) < 1.5)
    testing.expect_value(t, waveCount(&log, .MARKER_MOVED), 1)

    // a drag over empty body selects, a click clears
    waveDrag(harness, {areas.body.x + 300, areas.body.y + 30}, {areas.body.x + 400, areas.body.y + 30}, &wave, &view)
    testing.expect(t, view.has_selection && view.selection_end > view.selection_start)
    testing.expect(t, abs((view.selection_end - view.selection_start) / fit - 100) < 2)
    waveDrag(harness, {areas.body.x + 220, areas.body.y + 30}, {areas.body.x + 220, areas.body.y + 30}, &wave, &view)
    testing.expect(t, !view.has_selection)

    // the ruler moves the playhead
    ruler: ui.Vec2 = {areas.body.x + 200, areas.ruler.y + 8}
    waveDrag(harness, ruler, ruler + {20, 0}, &wave, &view)
    testing.expect(t, view.show_playhead && abs(view.playhead / fit - 220) < 2)
    testing.expect(t, waveCount(&log, .SEEK) >= 2)
}

@(test)
test_mixer_fader_taper_is_monotonic_and_invertible :: proc(t: ^testing.T) {
    testing.expect(t, MixerFaderPosition(MIXER_FADER_MIN) == 0 && MixerFaderPosition(MIXER_FADER_MAX) == 1)
    testing.expect(t, th.near(MixerFaderPosition(0), 0.78), "0 dB is three quarters up")
    previous: f32 = -1
    for db: f32 = MIXER_FADER_MIN; db <= MIXER_FADER_MAX; db += 0.5 {
        position: f32 = MixerFaderPosition(db)
        testing.expect(t, position >= previous)
        previous = position
        testing.expect(t, abs(MixerFaderDb(position) - db) < 0.01, "the curve and its inverse agree")
    }
    buffer: [16]u8
    testing.expect_value(t, MixerFaderText(buffer[:], -6), "-6.0 dB")
    testing.expect_value(t, MixerFaderText(buffer[:], 3), "+3.0 dB")
    testing.expect_value(t, MixerFaderText(buffer[:], -60), "-inf dB")
}

@(private = "file")
mixFrame :: proc(harness: ^th.Harness, input: ui.Input, value: ^f32, levels: ^MixerLevels) -> (changed: bool) {
    th.frame(harness, input)
    changed = UiMixerFader(&harness.ctx, "Drums", value, levels)
    ui.UiEnd(&harness.ctx)
    ui.UiRender(&harness.ctx)
    return
}

@(test)
test_mixer_fader_drags_sticks_and_resets :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    value: f32 = -10
    levels: MixerLevels = {-20, -18, -10, -9}
    mixFrame(harness, th.pointerAt({-100, -100}), &value, &levels)
    mixFrame(harness, th.pointerAt({-100, -100}), &value, &levels)
    rect, _ := ui.UiElementRect(&harness.ctx, ui.UiId(&harness.ctx, "Drums"))
    areas: MixerFaderAreas = MixerFaderLayout(rect, true)
    handle: ui.Vec2 = {areas.track.x + areas.track.z * 0.5, MixerFaderY(areas, MixerFaderPosition(value))}
    // a press on the handle does not move it, the drag moves it by the distance on the travel
    mixFrame(harness, th.pointerAt(handle), &value, &levels)
    mixFrame(harness, th.pointerAt(handle, down = true, pressed = true), &value, &levels)
    testing.expect(t, th.near(value, -10), "a press on the handle keeps the value")
    run: f32 = areas.track.w - MixerFaderHandleHeight(areas.track)
    mixFrame(harness, th.pointerAt(handle - {0, run * 0.1}, down = true), &value, &levels)
    testing.expect(t, abs(value - MixerFaderDb(MixerFaderPosition(-10) + 0.1)) < 0.05, "a tenth of the travel up")
    // near 0 dB it sticks: 0.22 of the travel above -10 dB is 0 dB, a little short of it still reads exactly 0
    mixFrame(harness, th.pointerAt(handle - {0, run * 0.218}, down = true), &value, &levels)
    testing.expect_value(t, value, 0)
    mixFrame(harness, th.pointerAt(handle - {0, run * 0.22}, released = true), &value, &levels)
    for _ in 0 ..< 30 { mixFrame(harness, th.pointerAt({-100, -100}), &value, &levels) }
    // Ctrl + click: 0 dB
    value = -20
    point: ui.Vec2 = {areas.track.x + areas.track.z * 0.5, areas.track.y + 30}
    ctrl: ui.Input = th.pointerAt(point, down = true, pressed = true)
    ctrl.modifiers = {.CTRL}
    mixFrame(harness, th.pointerAt(point), &value, &levels)
    mixFrame(harness, ctrl, &value, &levels)
    testing.expect_value(t, value, 0)
    mixFrame(harness, th.pointerAt(point, released = true), &value, &levels)
    for _ in 0 ..< 30 { mixFrame(harness, th.pointerAt({-100, -100}), &value, &levels) }
    // a press beside the handle takes it there
    value = -40
    far: ui.Vec2 = {point.x, MixerFaderY(areas, 0.8)}
    mixFrame(harness, th.pointerAt(far), &value, &levels)
    mixFrame(harness, th.pointerAt(far, down = true, pressed = true), &value, &levels)
    testing.expect(t, abs(value - MixerFaderDb(0.8)) < 0.3)
    mixFrame(harness, th.pointerAt(far, released = true), &value, &levels)
    // the wheel steps a dB, with Shift a tenth
    for _ in 0 ..< 30 { mixFrame(harness, th.pointerAt({-100, -100}), &value, &levels) }
    value = -6
    wheel: ui.Input = th.pointerAt(point)
    wheel.wheel = {0, 1}
    mixFrame(harness, wheel, &value, &levels)
    testing.expect(t, th.near(value, -5))
    wheel.modifiers = {.SHIFT}
    mixFrame(harness, wheel, &value, &levels)
    testing.expect(t, th.near(value, -4.9))
}

@(private = "file")
DeviceState :: struct {
    on: bool,
    folded: bool,
    closed: bool,
    preset: int,
    low: f32,
    mute: bool,
    volume: f32,
    pan: f32,
    fold: bool,
    body_seen: bool,
}

@(private = "file")
deviceFrame :: proc(harness: ^th.Harness, input: ui.Input, s: ^DeviceState) {
    th.frame(harness, input)
    names: [3]string = {"Init", "Warm", "Bright"}
    card: DeviceCard = {title = "EQ", on = &s.on, folded = &s.folded, close = &s.closed, presets = names[:], preset = &s.preset}
    s.body_seen = false
    if UiDeviceCard(&harness.ctx, "dev", card) {
        if UiDeviceSection(&harness.ctx, "low", "Low", rule = false) {
            s.body_seen = true
            ui.UiSlider(&harness.ctx, "low", &s.low)
        }
        if UiDeviceSection(&harness.ctx, "high", "High") { ui.UiLabel(&harness.ctx, "x") }
    }
    header: TrackHeader = {name = "Drums", kind = "Instrument", color = {200, 80, 80, 255}, mute = &s.mute, volume = &s.volume, pan = &s.pan, fold = &s.fold}
    UiTrackHeader(&harness.ctx, "track", header)
    ui.UiEnd(&harness.ctx)
    ui.UiRender(&harness.ctx)
}

@(private = "file")
deviceClick :: proc(harness: ^th.Harness, s: ^DeviceState, path: ..string) -> bool {
    rect, found := ui.UiElementRect(&harness.ctx, ui.UiIdPath(..path))
    if !found { return false }
    at: ui.Vec2 = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
    deviceFrame(harness, th.pointerAt(at), s)
    deviceFrame(harness, th.pointerAt(at, down = true, pressed = true), s)
    deviceFrame(harness, th.pointerAt(at, released = true), s)
    for _ in 0 ..< 30 { deviceFrame(harness, th.pointerAt({-100, -100}), s) }
    return true
}

@(test)
test_device_card_header_and_track_header_work_through_their_pointers :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    s: DeviceState = {on = true, low = 0.3}
    deviceFrame(harness, th.pointerAt({-100, -100}), &s)
    deviceFrame(harness, th.pointerAt({-100, -100}), &s)
    testing.expect(t, s.body_seen, "the body is declared while the card is open")

    testing.expect(t, deviceClick(harness, &s, "dev", "##on"), "the switch is found")
    testing.expect(t, !s.on, "the switch turns the device off")
    testing.expect(t, deviceClick(harness, &s, "dev", "##preset", "##prev"))
    testing.expect_value(t, s.preset, 2)               // wraps from the first to the last
    testing.expect(t, deviceClick(harness, &s, "dev", "##preset", "##next"))
    testing.expect_value(t, s.preset, 0)
    testing.expect(t, deviceClick(harness, &s, "dev", "##fold"))
    testing.expect(t, s.folded && !s.body_seen, "folded: the body is not declared")
    testing.expect(t, deviceClick(harness, &s, "dev", "##fold"))
    testing.expect(t, !s.folded && s.body_seen)
    testing.expect(t, deviceClick(harness, &s, "dev", "##close"))
    testing.expect(t, s.closed)

    testing.expect(t, deviceClick(harness, &s, "track", "M##m"))
    testing.expect(t, s.mute)
    testing.expect(t, deviceClick(harness, &s, "track", "##fold"))
    testing.expect(t, s.fold)
    testing.expect_value(t, ui_problems(harness), ui.Problems{})
}

@(private = "file")
ui_problems :: proc(harness: ^th.Harness) -> ui.Problems {
    return ui.UiProblems(&harness.ctx)
}

@(test)
test_preset_selector_without_wrap_stops_at_the_ends :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    names: [2]string = {"A", "B"}
    selected: int
    for _ in 0 ..< 2 {
        th.frame(harness, th.pointerAt({-100, -100}))
        UiPresetSelector(&harness.ctx, "p", names[:], &selected, wrap = false)
        ui.UiEnd(&harness.ctx)
        ui.UiRender(&harness.ctx)
    }
    rect, found := ui.UiElementRect(&harness.ctx, ui.UiIdPath("p", "##prev"))
    testing.expect(t, found)
    at: ui.Vec2 = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
    for input in ([]ui.Input{th.pointerAt(at), th.pointerAt(at, down = true, pressed = true), th.pointerAt(at, released = true)}) {
        th.frame(harness, input)
        UiPresetSelector(&harness.ctx, "p", names[:], &selected, wrap = false)
        ui.UiEnd(&harness.ctx)
        ui.UiRender(&harness.ctx)
    }
    testing.expect_value(t, selected, 0)
}

@(private = "file")
PadState :: struct {
    low: f32,
    high: f32,
    x: f32,
    y: f32,
    bend: f32,
    modwheel: f32,
    offset: f32,
    cells: [16]f32,
    details: [16]StepDetail,
    lit: [128]bool,
    pressed: int,
    released: int,
}

@(private = "file")
padFrame :: proc(harness: ^th.Harness, input: ui.Input, s: ^PadState) {
    th.frame(harness, input)
    UiRangeSlider(&harness.ctx, "range", &s.low, &s.high, 0, 100, {ui.Fixed(200), {}}, "%.0f")
    UiXYPad(&harness.ctx, "xy", &s.x, &s.y, size = {ui.Fixed(100), ui.Fixed(100)})
    UiWheel(&harness.ctx, "bend", &s.bend, size = {ui.Fixed(30), ui.Fixed(100)})
    UiWheel(&harness.ctx, "mod", &s.modwheel, 0, 1, 0, false, {ui.Fixed(30), ui.Fixed(100)})
    ui.UiScrollBar(&harness.ctx, "bar", &s.offset, 1000, 250, true, {ui.Fixed(200), {}})
    pressed, released := UiKeyboard(&harness.ctx, "keys", 60, 71, &s.lit, 0, {ui.Fixed(240), ui.Fixed(80)})
    if pressed >= 0 { s.pressed = pressed }
    if released >= 0 { s.released = released }
    UiStepGrid(&harness.ctx, "steps", s.cells[:], 2, 8, 3, 4, 1, {ui.Fixed(160), ui.Fixed(40)}, details = s.details[:])
    ui.UiEnd(&harness.ctx)
    ui.UiRender(&harness.ctx)
}

@(private = "file")
padRect :: proc(harness: ^th.Harness, name: string) -> ui.Rect {
    rect, _ := ui.UiElementRect(&harness.ctx, ui.UiId(&harness.ctx, name))
    return rect
}

@(private = "file")
padIdle :: proc(harness: ^th.Harness, s: ^PadState) {
    for _ in 0 ..< 30 { padFrame(harness, th.pointerAt({-100, -100}), s) }
}

@(private = "file")
padDrag :: proc(harness: ^th.Harness, from: ui.Vec2, to: ui.Vec2, s: ^PadState, modifiers: ui.Modifiers = {}) {
    down: ui.Input = th.pointerAt(from, down = true, pressed = true)
    move: ui.Input = th.pointerAt(to, down = true)
    up: ui.Input = th.pointerAt(to, released = true)
    down.modifiers, move.modifiers, up.modifiers = modifiers, modifiers, modifiers
    padFrame(harness, th.pointerAt(from), s)
    padFrame(harness, down, s)
    padFrame(harness, move, s)
    padFrame(harness, up, s)
    padIdle(harness, s)
}

@(test)
test_range_slider_keeps_its_handles_in_order :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    s: PadState = {low = 20, high = 80}
    padFrame(harness, th.pointerAt({-100, -100}), &s)
    padFrame(harness, th.pointerAt({-100, -100}), &s)
    rect: ui.Rect = padRect(harness, "range")
    x0: f32 = rect.x + RANGE_HANDLE
    run: f32 = rect.z - RANGE_HANDLE * 2
    at :: proc(rect: ui.Rect, x0: f32, run: f32, value: f32) -> ui.Vec2 { return {x0 + run * value / 100, rect.y + rect.w * 0.5} }
    // a press near the high handle takes the high one
    padDrag(harness, at(rect, x0, run, 78), at(rect, x0, run, 60), &s)
    testing.expect(t, abs(s.high - 60) < 1 && th.near(s.low, 20), "the near handle moved")
    // the low one cannot pass the high one
    padDrag(harness, at(rect, x0, run, 21), at(rect, x0, run, 95), &s)
    testing.expect(t, th.near(s.low, s.high) && s.high >= 59, "the low handle stops at the high one")
}

@(test)
test_xy_pad_follows_the_pointer_and_resets :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    s: PadState = {x = 0.5, y = 0.5}
    padFrame(harness, th.pointerAt({-100, -100}), &s)
    padFrame(harness, th.pointerAt({-100, -100}), &s)
    rect: ui.Rect = padRect(harness, "xy")
    padDrag(harness, {rect.x + rect.z * 0.25, rect.y + rect.w * 0.25}, {rect.x + rect.z * 0.8, rect.y + rect.w * 0.9}, &s)
    testing.expect(t, abs(s.x - 0.8) < 0.01 && abs(s.y - 0.1) < 0.01, "x across, y up")
    // Shift: a tenth of the way
    padDrag(harness, {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}, {rect.x + rect.z * 0.5 + 50, rect.y + rect.w * 0.5}, &s, {.SHIFT})
    testing.expect(t, abs(s.x - 0.85) < 0.02, "fine drag")
    // a double click sets the default
    at: ui.Vec2 = {rect.x + 20, rect.y + 20}
    padFrame(harness, th.pointerAt(at), &s)
    padFrame(harness, th.pointerAt(at, down = true, pressed = true), &s)
    padFrame(harness, th.pointerAt(at, released = true), &s)
    padFrame(harness, th.pointerAt(at, down = true, pressed = true), &s)
    testing.expect(t, th.near(s.x, 0.5) && th.near(s.y, 0.5))
}

@(test)
test_wheel_springs_back_and_a_modulation_wheel_stays :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    s: PadState
    padFrame(harness, th.pointerAt({-100, -100}), &s)
    padFrame(harness, th.pointerAt({-100, -100}), &s)
    bend: ui.Rect = padRect(harness, "bend")
    from: ui.Vec2 = {bend.x + bend.z * 0.5, bend.y + bend.w * 0.5}
    padFrame(harness, th.pointerAt(from), &s)
    padFrame(harness, th.pointerAt(from, down = true, pressed = true), &s)
    padFrame(harness, th.pointerAt(from - {0, 25}, down = true), &s)
    testing.expect(t, abs(s.bend - 0.5) < 0.01, "a quarter of the height of a -1 .. 1 wheel is half the range up")
    padFrame(harness, th.pointerAt(from - {0, 25}, released = true), &s)
    padIdle(harness, &s)
    testing.expect_value(t, s.bend, 0)
    mod: ui.Rect = padRect(harness, "mod")
    from = {mod.x + mod.z * 0.5, mod.y + mod.w * 0.5}
    padDrag(harness, from, from - {0, 40}, &s)
    testing.expect(t, abs(s.modwheel - 0.4) < 0.01, "a modulation wheel stays")
}

@(test)
test_scroll_bar_thumb_and_dragging :: proc(t: ^testing.T) {
    start, size := ui.ScrollBarThumb(200, 0, 1000, 250)
    testing.expect(t, th.near(start, 0) && th.near(size, 50))
    start, size = ui.ScrollBarThumb(200, 750, 1000, 250)
    testing.expect(t, th.near(start + size, 200), "scrolled to the end the thumb is at the end")
    _, size = ui.ScrollBarThumb(200, 0, 100000, 10)
    testing.expect(t, th.near(size, ui.SCROLL_BAR_MIN_THUMB), "a long content keeps a thumb that can be grabbed")
    _, size = ui.ScrollBarThumb(200, 0, 100, 100)
    testing.expect(t, th.near(size, 200), "everything visible: the thumb is the track")

    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    s: PadState
    padFrame(harness, th.pointerAt({-100, -100}), &s)
    padFrame(harness, th.pointerAt({-100, -100}), &s)
    bar: ui.Rect = padRect(harness, "bar")
    // the thumb is 50 wide at the start: drag it 75 pixels = half of the run (150)
    padDrag(harness, {bar.x + 10, bar.y + 5}, {bar.x + 85, bar.y + 5}, &s)
    testing.expect(t, abs(s.offset - 375) < 5, "half the run is half of the scroll")
    // a press on the track beside the thumb pages
    s.offset = 0
    padFrame(harness, th.pointerAt({bar.x + 150, bar.y + 5}), &s)
    padFrame(harness, th.pointerAt({bar.x + 150, bar.y + 5}, down = true, pressed = true), &s)
    testing.expect(t, th.near(s.offset, 250), "a page")
}

@(test)
test_keyboard_geometry_and_presses :: proc(t: ^testing.T) {
    rect: ui.Rect = {0, 0, 140, 100}
    testing.expect_value(t, KeyboardWhiteCount(60, 71), 7)
    c: ui.Rect = KeyboardKeyRect(rect, 60, 71, 60)
    d: ui.Rect = KeyboardKeyRect(rect, 60, 71, 62)
    testing.expect(t, th.near(c.z, 20) && th.near(d.x, 20))
    black: ui.Rect = KeyboardKeyRect(rect, 60, 71, 61)
    testing.expect(t, th.near(black.x + black.z * 0.5, 20) && th.near(black.w, 62), "C# is across the edge of C and D")
    testing.expect_value(t, KeyboardKeyAt(rect, 60, 71, {20, 10}), 61)
    testing.expect_value(t, KeyboardKeyAt(rect, 60, 71, {20, 90}), 62)
    testing.expect_value(t, KeyboardKeyAt(rect, 60, 71, {10, 90}), 60)
    testing.expect_value(t, KeyboardKeyAt(rect, 60, 71, {139, 90}), 71)
    testing.expect_value(t, KeyboardKeyAt(rect, 60, 71, {200, 90}), -1)
    testing.expect(t, th.near(KeyboardVelocity(rect, 60, 71, 62, {20, 0}), KEYBOARD_VELOCITY_MIN), "the top of a key is soft")
    testing.expect(t, th.near(KeyboardVelocity(rect, 60, 71, 62, {20, 100}), 1), "the bottom is hard")
    testing.expect(t, th.near(KeyboardVelocity(rect, 60, 71, 62, {20, 50}), 0.55), "the middle")
    testing.expect(t, th.near(KeyboardVelocity(rect, 60, 71, 61, {20, 62}), 1), "a black key is as tall as it is drawn")
    testing.expect(t, th.near(KeyboardVelocity(rect, 60, 71, 62, {20, 500}), 1), "a point below is clamped")

    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    s: PadState = {pressed = -1, released = -1}
    padFrame(harness, th.pointerAt({-100, -100}), &s)
    padFrame(harness, th.pointerAt({-100, -100}), &s)
    keys: ui.Rect = padRect(harness, "keys")
    from: ui.Vec2 = {keys.x + keys.z * (10.0 / 140), keys.y + keys.w * 0.9}
    padFrame(harness, th.pointerAt(from), &s)
    padFrame(harness, th.pointerAt(from, down = true, pressed = true), &s)
    testing.expect_value(t, s.pressed, 60)
    // a glide to the next white key releases the first and plays the next
    padFrame(harness, th.pointerAt(from + {keys.z * (20.0 / 140), 0}, down = true), &s)
    testing.expect_value(t, s.released, 60)
    testing.expect_value(t, s.pressed, 62)
    padFrame(harness, th.pointerAt(from + {keys.z * (20.0 / 140), 0}, released = true), &s)
    testing.expect_value(t, s.released, 62)
}

@(test)
test_step_grid_paints_with_a_drag :: proc(t: ^testing.T) {
    row, step, ok := StepGridCellAt({10, 10, 160, 40}, 2, 8, {10 + 45, 10 + 30})
    testing.expect(t, ok && row == 1 && step == 2)
    _, _, ok = StepGridCellAt({10, 10, 160, 40}, 2, 8, {5, 20})
    testing.expect(t, !ok)

    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    s: PadState
    padFrame(harness, th.pointerAt({-100, -100}), &s)
    padFrame(harness, th.pointerAt({-100, -100}), &s)
    grid: ui.Rect = padRect(harness, "steps")
    cell :: proc(grid: ui.Rect, row: int, step: int) -> ui.Vec2 { return {grid.x + grid.z * (f32(step) + 0.5) / 8, grid.y + grid.w * (f32(row) + 0.5) / 2} }
    // a drag over three empty cells turns them on
    padDrag(harness, cell(grid, 0, 1), cell(grid, 0, 3), &s)
    testing.expect(t, s.cells[1] == 1 && s.cells[3] == 1 && s.cells[0] == 0)
    testing.expect(t, s.cells[2] == 1, "the cells between are painted too, the pointer passes them in one move")
    // a drag that starts on an on cell turns the cells it passes off
    padDrag(harness, cell(grid, 0, 3), cell(grid, 0, 1), &s)
    testing.expect(t, s.cells[1] == 0 && s.cells[3] == 0)
}

@(test)
test_step_grid_has_ratchets_and_lengths_with_modifiers :: proc(t: ^testing.T) {
    testing.expect_value(t, StepRatchetNext(0), 2)
    testing.expect_value(t, StepRatchetNext(1), 2)
    testing.expect_value(t, StepRatchetNext(4), 1)
    testing.expect_value(t, StepLengthAt({0, 0, 160, 40}, 8, 2, 90), 3)          // the pointer is on step 4 (counted from 0): 2, 3, 4
    testing.expect_value(t, StepLengthAt({0, 0, 160, 40}, 8, 2, 10), 1)          // left of the step: at least 1
    testing.expect_value(t, StepLengthAt({0, 0, 160, 40}, 8, 6, 500), 2)         // never past the end of the row

    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    s: PadState
    padFrame(harness, th.pointerAt({-100, -100}), &s)
    padFrame(harness, th.pointerAt({-100, -100}), &s)
    grid: ui.Rect = padRect(harness, "steps")
    cell :: proc(grid: ui.Rect, row: int, step: int) -> ui.Vec2 { return {grid.x + grid.z * (f32(step) + 0.5) / 8, grid.y + grid.w * (f32(row) + 0.5) / 2} }
    padDrag(harness, cell(grid, 0, 2), cell(grid, 0, 2), &s)
    testing.expect(t, s.cells[2] == 1)
    // Ctrl + click on an on step cycles the ratchet and does not turn it off
    padDrag(harness, cell(grid, 0, 2), cell(grid, 0, 2), &s, {.CTRL})
    testing.expect(t, s.cells[2] == 1 && s.details[2].ratchet == 2)
    padDrag(harness, cell(grid, 0, 2), cell(grid, 0, 2), &s, {.CTRL})
    testing.expect_value(t, s.details[2].ratchet, 3)
    // Ctrl + click on an off step does nothing
    padDrag(harness, cell(grid, 0, 5), cell(grid, 0, 5), &s, {.CTRL})
    testing.expect(t, s.cells[5] == 1 && s.details[5].ratchet == 0, "an off step is painted on by an ordinary press, a Ctrl click on it too")
    // Alt + drag to the right sets the length
    padDrag(harness, cell(grid, 0, 2), cell(grid, 0, 4), &s, {.ALT})
    testing.expect_value(t, s.details[2].length, 3)
    testing.expect(t, s.cells[3] == 0 && s.cells[4] == 0, "the drag paints nothing")
    // turning the step off takes the details away
    padDrag(harness, cell(grid, 0, 2), cell(grid, 0, 2), &s)
    testing.expect(t, s.cells[2] == 0 && s.details[2] == StepDetail{})
}

@(test)
test_scale_table_names_and_contains :: proc(t: ^testing.T) {
    table := SCALES
    for scale, i in table {
        testing.expect_value(t, ScaleIndex(scale.mask), i)
        if scale.mask != 0 { testing.expect(t, scale.mask & 1 == 1, "every scale has its root") }
    }
    testing.expect_value(t, ScaleName(0b101010110101), "Major")
    testing.expect_value(t, ScaleName(0b101010110111), "Custom")
    testing.expect_value(t, ScaleNoteName(61), "C#")
    testing.expect_value(t, ScaleNoteName(-1), "B")
    // D major: D E F# G A B C#, no C
    testing.expect(t, ScaleContains(2, 0b101010110101, 66) && !ScaleContains(2, 0b101010110101, 72) && ScaleContains(2, 0b101010110101, 73))
    testing.expect(t, ScaleContains(5, 0, 61), "no scale: everything belongs")
}

@(private = "file")
scaleFrame :: proc(harness: ^th.Harness, input: ui.Input, root: ^int, mask: ^u16) -> bool {
    th.frame(harness, input, {700, 300})
    changed: bool = UiScalePicker(&harness.ctx, "Key", root, mask)
    ui.UiEnd(&harness.ctx)
    ui.UiRender(&harness.ctx)
    return changed
}

@(private = "file")
scaleClick :: proc(harness: ^th.Harness, name: string, root: ^int, mask: ^u16) -> bool {
    rect, found := ui.UiElementRect(&harness.ctx, ui.UiIdPath("Key", name))
    if !found { return false }
    at: ui.Vec2 = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
    scaleFrame(harness, th.pointerAt(at), root, mask)
    scaleFrame(harness, th.pointerAt(at, down = true, pressed = true), root, mask)
    changed: bool = scaleFrame(harness, th.pointerAt(at, released = true), root, mask)
    for _ in 0 ..< 30 { scaleFrame(harness, th.pointerAt({-100, -100}), root, mask) }
    return changed
}

@(test)
test_scale_picker_toggles_notes_and_picks_a_scale :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    root: int = 0
    mask: u16 = 0b101010110101
    for _ in 0 ..< 2 { scaleFrame(harness, th.pointerAt({-100, -100}), &root, &mask) }
    // C#: not in C major, a click adds it and the scale is custom
    testing.expect(t, scaleClick(harness, "C# ##n1", &root, &mask))
    testing.expect_value(t, mask, u16(0b101010110111))
    testing.expect_value(t, ScaleName(mask), "Custom")
    // the same click takes it out again
    testing.expect(t, scaleClick(harness, "C# ##n1", &root, &mask))
    testing.expect_value(t, mask, u16(0b101010110101))
    // the root cannot be taken out
    scaleClick(harness, "C ##n0", &root, &mask)
    testing.expect_value(t, mask, u16(0b101010110101))
    testing.expect_value(t, ui.UiProblems(&harness.ctx), ui.Problems{})
}

@(private = "file")
ModTest :: struct {
    amounts: [6]f32,
    routing: ModMatrix,
}

@(private = "file")
matrixFrame :: proc(harness: ^th.Harness, input: ui.Input, s: ^ModTest) -> bool {
    th.frame(harness, input, {700, 300})
    changed: bool = UiModMatrix(&harness.ctx, "Matrix", &s.routing, {ui.Fixed(400), ui.Fixed(120)})
    ui.UiEnd(&harness.ctx)
    ui.UiRender(&harness.ctx)
    return changed
}

@(test)
test_mod_matrix_cells_click_drag_wheel_and_clear :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    s: ModTest
    s.routing = {sources = {"LFO", "Env"}, targets = {"Cutoff", "Pitch", "Pan"}, amounts = s.amounts[:]}
    for _ in 0 ..< 2 { matrixFrame(harness, th.pointerAt({-100, -100}), &s) }
    rect, found := ui.UiElementRect(&harness.ctx, ui.UiId(&harness.ctx, "Matrix"))
    testing.expect(t, found)
    row, column, ok := ModMatrixCellAt(rect, 2, 3, {rect.x + rect.z - 5, rect.y + rect.w - 5})
    testing.expect(t, ok && row == 1 && column == 2, "the last cell is at the bottom right")
    _, _, ok = ModMatrixCellAt(rect, 2, 3, {rect.x + 5, rect.y + rect.w * 0.5})
    testing.expect(t, !ok, "the names are not cells")
    cell: ui.Rect = ModMatrixCellRect(rect, 2, 3, 0, 1)
    at: ui.Vec2 = {cell.x + cell.z * 0.5, cell.y + cell.w * 0.5}
    idle :: proc(harness: ^th.Harness, s: ^ModTest) { for _ in 0 ..< 30 { matrixFrame(harness, th.pointerAt({-100, -100}), s) } }
    // a click on an empty cell connects it at half
    matrixFrame(harness, th.pointerAt(at), &s)
    matrixFrame(harness, th.pointerAt(at, down = true, pressed = true), &s)
    testing.expect(t, matrixFrame(harness, th.pointerAt(at, released = true), &s))
    testing.expect_value(t, s.amounts[1], 0.5)
    sel_row, sel_column, selected := ModMatrixSelected(&harness.ctx, "Matrix", &s.routing)
    testing.expect(t, selected && sel_row == 0 && sel_column == 1)
    idle(harness, &s)
    // a drag up by one cell height: a fifth more
    matrixFrame(harness, th.pointerAt(at), &s)
    matrixFrame(harness, th.pointerAt(at, down = true, pressed = true), &s)
    matrixFrame(harness, th.pointerAt(at - {0, cell.w}, down = true), &s)
    matrixFrame(harness, th.pointerAt(at - {0, cell.w}, released = true), &s)
    testing.expect(t, abs(s.amounts[1] - 0.7) < 0.01, "a cell height is a fifth of the range")
    idle(harness, &s)
    // down far: it goes negative and stays inside of -1
    matrixFrame(harness, th.pointerAt(at), &s)
    matrixFrame(harness, th.pointerAt(at, down = true, pressed = true), &s)
    matrixFrame(harness, th.pointerAt(at + {0, cell.w * 20}, down = true), &s)
    matrixFrame(harness, th.pointerAt(at + {0, cell.w * 20}, released = true), &s)
    testing.expect_value(t, s.amounts[1], -1)
    idle(harness, &s)
    // the wheel moves a hovered cell by 5 %
    wheel: ui.Input = th.pointerAt(at)
    wheel.wheel = {0, 1}
    matrixFrame(harness, th.pointerAt(at), &s)
    matrixFrame(harness, wheel, &s)
    testing.expect(t, abs(s.amounts[1] - (-0.95)) < 0.001)
    idle(harness, &s)
    // a double click clears it
    matrixFrame(harness, th.pointerAt(at), &s)
    matrixFrame(harness, th.pointerAt(at, down = true, pressed = true), &s)
    matrixFrame(harness, th.pointerAt(at, released = true), &s)
    matrixFrame(harness, th.pointerAt(at, down = true, pressed = true), &s)
    testing.expect_value(t, s.amounts[1], 0)
    testing.expect_value(t, ui.UiProblems(&harness.ctx), ui.Problems{})
}

@(test)
test_a_compact_track_header_keeps_its_fader_and_pan_inside_a_narrow_low_header :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    mute, solo, arm: bool
    volume, pan: f32
    for _ in 0 ..< 3 {
        th.frame(harness, th.pointerAt({-100, -100}))
        header: TrackHeader = {name = "Keys", kind = "MIDI", color = {80, 200, 120, 255}, mute = &mute, solo = &solo, arm = &arm, volume = &volume, pan = &pan, compact = true}
        UiTrackHeader(&harness.ctx, "track", header, {ui.Fixed(230), ui.Fixed(42)})
        ui.UiEnd(&harness.ctx)
        ui.UiRender(&harness.ctx)
    }
    outer, found := ui.UiElementRect(&harness.ctx, ui.UiIdPath("track"))
    testing.expect(t, found)
    for name in ([?]string{"##volume", "##pan", "M##m", "R##r"}) {
        rect, there := ui.UiElementRect(&harness.ctx, ui.UiIdPath("track", name))
        testing.expectf(t, there, "%s is drawn", name)
        testing.expectf(t, rect.x >= outer.x && rect.x + rect.z <= outer.x + outer.z + 0.5 && rect.y >= outer.y && rect.y + rect.w <= outer.y + outer.w + 0.5, "%s lies inside the header: %v in %v", name, rect, outer)
    }
}

// A stroke in the controller lane puts a point on every snap step it passes (the value in a straight line between the places), a Shift stroke wipes them
@(test)
test_a_stroke_in_the_controller_lane_sets_and_wipes_points :: proc(t: ^testing.T) {
    roll: PianoRoll
    storage: [64]PianoControlPoint
    controls: PianoControls = {points = storage[:], limit = 8}
    view: PianoRollView = {zoom = 40, snap = 0.25, controls = &controls, roll = &roll}
    areas: PianoAreas = PianoRollAreas(&view, {0, 0, 600, 320})
    low: f32 = areas.lane.y + areas.lane.w - 4                 // the bottom of the lane is the value 0
    high: f32 = areas.lane.y + 4
    view.gesture = .CONTROL
    view.control_beat = -1
    pianoStroke(&view, areas, {areas.grid.x + 40, low})        // beat 1, value 0
    pianoStroke(&view, areas, {areas.grid.x + 80, high})       // beat 2, value 1
    testing.expect_value(t, controls.count, 5)
    testing.expect(t, controls.points[0].beat == 1 && controls.points[0].value == 0 && controls.points[4].beat == 2 && controls.points[4].value == 1, "from the first place to the last")
    testing.expect(t, abs(controls.points[2].value - 0.5) < 1e-6, "in a straight line")
    testing.expect(t, roll.serial > 0)
    view.control_beat = -1
    pianoStroke(&view, areas, {areas.grid.x + 600, high})      // far to the right: held back at the end of the clip, one step before it
    testing.expect(t, controls.points[controls.count - 1].beat == 7.75)
    view.gesture, view.control_beat = .CONTROL_ERASE, -1
    pianoStroke(&view, areas, {areas.grid.x + 40, low})
    pianoStroke(&view, areas, {areas.grid.x + 80, low})
    testing.expect(t, controls.count == 1 && controls.points[0].beat == 7.75, "the points between the places are wiped")
    // a line (Ctrl): laid from the press to the pointer over what was there, and moving the pointer takes the earlier line back
    backup: [64]PianoControlPoint
    controls.backup = backup[:]
    controls.count = 0
    PianoControlSet(&controls, 0.5, 0.2)
    PianoControlSet(&controls, 4, 0.9)
    controls.backup_count = controls.count
    copy(controls.backup[:controls.count], controls.points[:controls.count])
    view.gesture, view.control_beat, view.control_value = .CONTROL_LINE, 1, 0
    pianoStroke(&view, areas, {areas.grid.x + 200, high})      // beat 5, value 1
    testing.expect(t, controls.count == 18 && controls.points[0].beat == 0.5 && controls.points[1].beat == 1 && controls.points[17].beat == 5, "the point inside of the line went, the one outside stayed")
    testing.expect(t, abs(controls.points[9].value - 0.5) < 1e-6, "a straight line")
    pianoStroke(&view, areas, {areas.grid.x + 80, high})       // shorter: beat 2
    testing.expect(t, controls.count == 7 && controls.points[6].beat == 4 && controls.points[6].value == 0.9, "the part of the first line past the pointer is gone, the old point is back")
    controls.count = 0
    testing.expect(t, PianoControlSet(&controls, 3, 0.5) && controls.points[0].beat == 3, "an insert keeps the order")
    testing.expect(t, !PianoControlSet(&controls, 3, 0.5), "the same value again is no change")
}

// Alt in the controller lane: a box selects points, dragging a selected point moves all selected ones in time (on the grid) and in value, Delete wipes them
@(test)
test_selected_points_of_the_controller_lane_move_and_go :: proc(t: ^testing.T) {
    roll: PianoRoll
    storage, backup: [32]PianoControlPoint
    controls: PianoControls = {points = storage[:], backup = backup[:], limit = 8}
    view: PianoRollView = {zoom = 40, snap = 0.25, controls = &controls, roll = &roll}
    areas: PianoAreas = PianoRollAreas(&view, {0, 0, 600, 320})
    PianoControlSet(&controls, 1, 0.2)
    PianoControlSet(&controls, 2, 0.4)
    PianoControlSet(&controls, 3, 0.6)
    PianoControlSet(&controls, 4, 0.8)
    testing.expect_value(t, pianoControlAt(&controls, &view, areas, {PianoRollBeatX(&view, areas, 2), pianoControlY(areas, 0.4) + 3}), 1)
    testing.expect_value(t, pianoControlAt(&controls, &view, areas, {PianoRollBeatX(&view, areas, 2) + 20, pianoControlY(areas, 0.4)}), -1)
    // a box over beats 1.5 .. 3.5 selects the two in the middle
    view.gesture, view.press = .CONTROL_SELECT, {PianoRollBeatX(&view, areas, 1.5), areas.lane.y}
    controls.backup_count = controls.count
    copy(controls.backup[:controls.count], controls.points[:controls.count])
    pianoStroke(&view, areas, {PianoRollBeatX(&view, areas, 3.5), areas.lane.y + areas.lane.w})
    testing.expect(t, !controls.points[0].selected && controls.points[1].selected && controls.points[2].selected && !controls.points[3].selected)
    testing.expect_value(t, PianoControlSelectedCount(&controls), 2)
    // drag them half a beat later and up: the grid and the room (the last point of the lane is beat 7.75) decide how far
    view.gesture, view.press = .CONTROL_MOVE, {PianoRollBeatX(&view, areas, 2), pianoControlY(areas, 0.4)}
    controls.backup_count = controls.count
    copy(controls.backup[:controls.count], controls.points[:controls.count])
    pianoStroke(&view, areas, {PianoRollBeatX(&view, areas, 2.5) + 2, pianoControlY(areas, 0.4) - 0.1 * (areas.lane.w - 8)})
    testing.expect(t, controls.count == 4 && controls.points[1].beat == 2.5 && controls.points[2].beat == 3.5, "later by half a beat on the grid")
    testing.expect(t, abs(controls.points[1].value - 0.5) < 1e-5 && abs(controls.points[2].value - 0.7) < 1e-5, "up by a tenth")
    pianoStroke(&view, areas, {PianoRollBeatX(&view, areas, 3) + 2, view.press.y})       // a whole beat: the second one lands on the point at beat 4, which gives way
    testing.expect(t, controls.count == 3 && controls.points[0].beat == 1 && controls.points[1].beat == 3 && controls.points[2].beat == 4 && controls.points[2].selected, "an unselected point under a moved one is replaced")
    pianoStroke(&view, areas, {PianoRollBeatX(&view, areas, 2), view.press.y})           // back to where it began: nothing moved
    testing.expect(t, controls.count == 4 && controls.points[1].beat == 2 && controls.points[3].value == 0.8)
    testing.expect(t, PianoControlDeleteSelected(&controls) && controls.count == 2 && controls.points[0].beat == 1 && controls.points[1].beat == 4)
}

// The compact track header has a "Route" button when the program gives it a flag to set
@(test)
test_the_route_button_of_a_track_header_sets_the_flag_of_the_program :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    th.harnessInit(harness)
    defer free(harness)
    c: ^ui.Context = &harness.ctx
    volume, pan: f32
    mute, solo, arm, asked: bool
    declare :: proc(harness: ^th.Harness, input: ui.Input, volume, pan: ^f32, mute, solo, arm, asked: ^bool, with_button: bool) {
        th.frame(harness, input)
        UiTrackHeader(&harness.ctx, "Track", {name = "Track", volume = volume, pan = pan, mute = mute, solo = solo, arm = arm, compact = true, route = asked if with_button else nil}, {ui.Fixed(260), {}})
        ui.UiEnd(&harness.ctx)
        ui.UiRender(&harness.ctx)
    }
    button :: proc(c: ^ui.Context) -> (ui.Vec2, bool) {
        for element in c.elements[:c.element_count] {
            if element.decl.draw.name == "Route" { return {element.rect[0] + element.rect[2] * 0.5, element.rect[1] + element.rect[3] * 0.5}, true }
        }
        return {}, false
    }
    declare(harness, {}, &volume, &pan, &mute, &solo, &arm, &asked, false)
    _, found := button(c)
    testing.expect(t, !found, "no flag, no button")
    declare(harness, {}, &volume, &pan, &mute, &solo, &arm, &asked, true)
    declare(harness, {}, &volume, &pan, &mute, &solo, &arm, &asked, true)
    at, shown := button(c)
    if !testing.expect(t, shown) { return }
    declare(harness, th.pointerAt(at), &volume, &pan, &mute, &solo, &arm, &asked, true)
    declare(harness, th.pointerAt(at, true, true), &volume, &pan, &mute, &solo, &arm, &asked, true)
    declare(harness, th.pointerAt(at, false, false, true), &volume, &pan, &mute, &solo, &arm, &asked, true)
    testing.expect(t, asked, "a click sets the flag")
}
