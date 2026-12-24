package widgets

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:testing"
import tui ".."

SliderOptions :: struct {
    step: f64,                                           // what one key press moves; 0: a hundredth of the range
    show_value: bool,                                    // the value after the track
    format: string,                                      // fmt format for it, "%.0f%%"; "": as many decimals as `step` has
    name: string,                                        // what a screen reader or a script calls it ("Volume"); the slider has no label of its own
}

// A horizontal slider on the first row of `area`: "━━━━●────── 40". While focused, Left Right (h l) move it by a step, PgUp PgDn (Shift+Left
// Right) by ten and Home End to the ends; Up Down are left for the program. Pressing the track focuses it and jumps there, dragging moves it
// and the wheel steps it. The value is kept on a step from `min_value` and inside the range. `value` is the identity for focus. Returns true
// when it changed.
//
//   Slider(ui, row, &volume, 0, 100, {step = 5, show_value = true})
Slider :: proc(ui: ^Ui, area: tui.Rect, value: ^f64, min_value: f64, max_value: f64, options: SliderOptions = {}) -> (changed: bool) {
    if area.width <= 0 || area.height <= 0 || !(max_value > min_value) {
        return false
    }
    old: f64 = value^
    step: f64 = options.step if options.step > 0 else (max_value - min_value) / 100
    decimals: int = SliderDecimals(step)

    // The label gets the room of the wider end, so the track keeps its length.
    track: tui.Rect = {area.x, area.y, area.width, 1}
    label_width: int
    text: [48]byte
    if options.show_value {
        low_text: [48]byte
        label_width = max(TextCells(SliderText(low_text[:], min_value, options.format, decimals)), TextCells(SliderText(text[:], max_value, options.format, decimals)))
        if track.width - label_width - 1 < 2 {
            label_width = 0                              // no room: the track matters more
        } else {
            track.width -= label_width + 1
        }
    }

    keys: EventIter
    for key, index in UiNextKey(ui, value, &keys) {
        shift: bool = .SHIFT in key.modifiers
        used: bool = true
        #partial switch key.code {
        case .LEFT:
            value^ -= step * (10 if shift else 1)
        case .RIGHT:
            value^ += step * (10 if shift else 1)
        case .PAGE_DOWN:
            value^ -= step * 10
        case .PAGE_UP:
            value^ += step * 10
        case .HOME:
            value^ = min_value
        case .END:
            value^ = max_value
        case .CHARACTER:
            switch {
            case key.character == 'h' && key.modifiers == {}:
                value^ -= step
            case key.character == 'l' && key.modifiers == {}:
                value^ += step
            case:
                used = false
            }
        case:
            used = false
        }
        if used {
            value^ = clamp(value^, min_value, max_value) // so Left after Right at the end moves back
            UiConsume(ui, index)
        }
    }

    mice: EventIter
    for mouse, index in UiNextMouse(ui, value, track, &mice) {
        #partial switch mouse.kind {
        case .PRESS:
            if mouse.button != .LEFT {
                continue
            }
            ui.focus = value
            ui.active = value
            value^ = SliderValueAt(track, mouse.x, min_value, max_value)
        case .DRAG:
            if ui.active != value {
                continue
            }
            value^ = SliderValueAt(track, mouse.x, min_value, max_value)
        case .RELEASE:
            if ui.active != value {
                continue
            }
            ui.active = nil
        case .WHEEL_UP, .WHEEL_RIGHT:
            value^ += step
        case .WHEEL_DOWN, .WHEEL_LEFT:
            value^ -= step
        case:
            continue
        }
        UiConsume(ui, index)
    }

    // Snap to a step (the maximum is reachable even when the range is not a whole number of steps), rounded to the decimals of the step so that
    // 3 x 0.3 is 0.9.
    snapped: f64 = clamp(value^, min_value, max_value) if !math.is_nan(value^) else min_value
    if snapped != max_value {
        snapped = min_value + math.round((snapped - min_value) / step) * step
        scale: f64 = math.pow(10, f64(decimals))
        snapped = clamp(math.round(snapped * scale) / scale, min_value, max_value)
    }
    value^ = snapped
    // `value` is the share 0..1; the number as text would need memory that outlives the frame, and a slider has no state to keep it in.
    UiAccess(ui, {role = .SLIDER, name = options.name, rect = area, value = f32((snapped - min_value) / (max_value - min_value)), focusable = true, focused = UiFocused(ui, value)})

    knob: int = int(math.round((snapped - min_value) / (max_value - min_value) * f64(track.width - 1)))
    knob_style: tui.Style = ui.theme.selected if UiFocused(ui, value) else ui.theme.accent
    for column in 0 ..< track.width {
        glyph: rune = '─'
        style: tui.Style = ui.theme.muted
        switch {
        case column < knob:
            glyph, style = '━', ui.theme.accent
        case column == knob:
            glyph, style = '●', knob_style
        }
        tui.TuiPut(ui.t, track.x + column, track.y, glyph, style)
    }
    if label_width > 0 {
        label: string = SliderText(text[:], snapped, options.format, decimals)
        x: int = area.x + area.width - label_width
        TextDraw(ui.t, x + max(label_width - TextCells(label), 0), area.y, label, ui.theme.text, label_width)
    }
    return value^ != old
}

// The value whose knob would sit in column x.
@(private)
SliderValueAt :: proc(track: tui.Rect, x: int, low: f64, high: f64) -> f64 {
    if track.width <= 1 {
        return low
    }
    ratio: f64 = clamp(f64(x - track.x) / f64(track.width - 1), 0, 1)
    return low + ratio * (high - low)
}

@(private)
SliderText :: proc(buffer: []byte, value: f64, format: string, decimals: int) -> string {
    if format != "" {
        return fmt.bprintf(buffer, format, value)
    }
    return fmt.bprintf(buffer, "%.*f", decimals, value)
}

// How many decimals `step` has (up to 6): 1 is 0, 0.25 is 2.
@(private)
SliderDecimals :: proc(step: f64) -> int {
    decimals: int
    for decimals < 6 {
        scaled: f64 = step * math.pow(10, f64(decimals))
        if abs(scaled - math.round(scaled)) < 1e-9 {
            break
        }
        decimals += 1
    }
    return decimals
}

// ---- number input ---------------------------------------------------------------------------------------------------------------------------------------------

NUMBER_LENGTH_MAX :: 32

NumberOptions :: struct {
    min, max: Maybe(f64),                                // nil: no limit
    step: f64,                                           // what Up Down and the wheel add; 0: 1
    decimals: int,                                       // digits after the point; 0: whole numbers only
    name: string,                                        // what a screen reader or a script calls the field ("Quantity")
}

// State of a `NumberInput`. Set `value` freely while the field is not focused; while it is, the text being typed is in the fields below.
NumberState :: struct {
    value: f64,
    submitted: bool,                                     // Enter was pressed this frame

    // The text while focused (internal).
    editing: bool,
    buffer: [NUMBER_LENGTH_MAX]u8,
    length: int,
    cursor: int,
    scroll: int,
    shown: [NUMBER_LENGTH_MAX]u8,                        // the text of the value when not editing (internal, what the access list points at)
}

// A one line number field with "− +" at its right end. While focused, Up Down (PgUp PgDn: ten times as much) step it, and typing edits it like
// an input, but only keys that keep it a number are taken (digits, one point when `decimals` > 0, a leading minus when it can go below zero).
// The text becomes the value, clamped and rounded, on Enter (which sets `state.submitted`), a step, or losing the focus; Escape puts back the
// value. Clicking focuses it; clicking "−" or "+" or the wheel steps it. Returns true when `state.value` changed.
//
//   NumberInput(ui, row, &quantity, {min = 1, max = 99})
NumberInput :: proc(ui: ^Ui, area: tui.Rect, state: ^NumberState, options: NumberOptions = {}) -> (changed: bool) {
    state.submitted = false
    if area.width <= 0 || area.height <= 0 {
        return false
    }
    old: f64 = state.value
    step: f64 = options.step if options.step > 0 else 1
    state.value = NumberClamp(state.value, options)
    has_focus: bool = UiFocused(ui, state)
    if has_focus && !state.editing {
        NumberLoad(state, options)
    } else if !has_focus && state.editing {
        NumberCommit(state, options)
        state.editing = false
    }

    width: int = area.width
    buttons: bool = width >= 8                           // "− +" take the last three cells
    field: tui.Rect = {area.x, area.y, width - 4 if buttons else width, 1}

    if has_focus {
        for event, index in ui.events {
            if ui.handled[index] {
                continue
            }
            #partial switch value in event {
            case tui.Key:
                if NumberKey(state, value, options, step) {
                    UiConsume(ui, index)
                }
            case tui.Paste:
                NumberInsert(state, value.text, options)
                UiConsume(ui, index)
            }
        }
    }

    mice: EventIter
    for mouse, index in UiNextMouse(ui, nil, {area.x, area.y, width, 1}, &mice) {
        #partial switch mouse.kind {
        case .PRESS:
            if mouse.button != .LEFT {
                continue
            }
            ui.focus = state
            if !state.editing {
                NumberLoad(state, options)
            }
            switch {
            case buttons && mouse.x == area.x + width - 3:
                NumberStep(state, options, -step)
            case buttons && mouse.x == area.x + width - 1:
                NumberStep(state, options, step)
            case tui.TuiRectContains(field, mouse.x, mouse.y):
                state.cursor = min(mouse.x - field.x + state.scroll, state.length)
            }
        case .WHEEL_UP:
            NumberStep(state, options, step)
        case .WHEEL_DOWN:
            NumberStep(state, options, -step)
        case:
            continue
        }
        UiConsume(ui, index)
    }

    // Numbers are ASCII, so a byte is a cell.
    text: string = string(state.buffer[:state.length]) if state.editing else NumberFormat(state.shown[:], state.value, options)
    UiAccess(ui, {role = .NUMBER, name = options.name, text = text, value = f32(state.value), rect = area, focusable = true, focused = has_focus})
    state.cursor = clamp(state.cursor, 0, state.length)
    if state.editing {
        if state.cursor - state.scroll >= field.width {
            state.scroll = state.cursor - field.width + 1
        }
        if state.cursor < state.scroll {
            state.scroll = state.cursor
        }
    } else {
        state.scroll = 0
    }
    state.scroll = clamp(state.scroll, 0, len(text))
    tui.TuiFill(ui.t, {area.x, area.y, width, 1}, ' ', ui.theme.input)
    TextDraw(ui.t, field.x, field.y, text[state.scroll:], ui.theme.input, field.width)
    if buttons {
        tui.TuiPut(ui.t, area.x + width - 3, area.y, '−', StylePatch(ui.theme.input, ui.theme.muted))
        tui.TuiPut(ui.t, area.x + width - 1, area.y, '+', StylePatch(ui.theme.input, ui.theme.muted))
    }
    if x: int = field.x + state.cursor - state.scroll; has_focus && tui.TuiRectContains(tui.TuiClipRect(ui.t), x, area.y) {
        tui.TuiCursor(ui.t, x, area.y, true)
    }
    return state.value != old
}

// One key for a focused number input; true if it was used.
@(private)
NumberKey :: proc(state: ^NumberState, key: tui.Key, options: NumberOptions, step: f64) -> bool {
    #partial switch key.code {
    case .UP:
        NumberStep(state, options, step)
    case .DOWN:
        NumberStep(state, options, -step)
    case .PAGE_UP:
        NumberStep(state, options, step * 10)
    case .PAGE_DOWN:
        NumberStep(state, options, -step * 10)
    case .ENTER:
        NumberCommit(state, options)
        NumberLoad(state, options)
        state.submitted = true
    case .ESCAPE:
        shown: [NUMBER_LENGTH_MAX]byte
        if string(state.buffer[:state.length]) == NumberFormat(shown[:], state.value, options) {
            return false                                 // nothing to undo: the program (or a modal) may have it
        }
        NumberLoad(state, options)
    case .TAB:
        return false
    case .LEFT:
        state.cursor = max(state.cursor - 1, 0)
    case .RIGHT:
        state.cursor = min(state.cursor + 1, state.length)
    case .HOME:
        state.cursor = 0
    case .END:
        state.cursor = state.length
    case .BACKSPACE:
        if state.cursor > 0 {
            NumberDelete(state, state.cursor - 1, options)
        }
    case .DELETE:
        if state.cursor < state.length {
            NumberDelete(state, state.cursor, options)
        }
    case .CHARACTER:
        if key.modifiers - {.SHIFT} != {} || key.character >= 128 || key.character < ' ' {
            return false
        }
        character: [1]byte = {byte(key.character)}
        return NumberInsert(state, string(character[:]), options)
    case:
        return false
    }
    return true
}

// Puts `text` at the cursor if what results can still become a number this field accepts.
@(private)
NumberInsert :: proc(state: ^NumberState, text: string, options: NumberOptions) -> bool {
    candidate: [NUMBER_LENGTH_MAX * 2]byte
    count: int = copy(candidate[:], state.buffer[:state.cursor])
    count += copy(candidate[count:], text)
    after: int = count
    count += copy(candidate[count:], state.buffer[state.cursor:state.length])
    if count > NUMBER_LENGTH_MAX || !NumberPrefix(string(candidate[:count]), options) {
        return false
    }
    state.length = copy(state.buffer[:], candidate[:count])
    state.cursor = after
    return true
}

// Removes the byte at `at` if what is left is still acceptable (taking the digit out of "-5" leaves "-", which is).
@(private)
NumberDelete :: proc(state: ^NumberState, at: int, options: NumberOptions) {
    candidate: [NUMBER_LENGTH_MAX]byte
    count: int = copy(candidate[:], state.buffer[:at])
    count += copy(candidate[count:], state.buffer[at + 1:state.length])
    if !NumberPrefix(string(candidate[:count]), options) {
        return
    }
    state.length = copy(state.buffer[:], candidate[:count])
    state.cursor = at
}

// Accepts what can still be typed into a number: "", "-", "12.", "-0.5".
@(private)
NumberPrefix :: proc(text: string, options: NumberOptions) -> bool {
    index: int
    if index < len(text) && text[index] == '-' {
        if low, has_low := options.min.?; has_low && low >= 0 {
            return false
        }
        index += 1
    }
    for index < len(text) && text[index] >= '0' && text[index] <= '9' {
        index += 1
    }
    if index < len(text) && text[index] == '.' {
        if options.decimals <= 0 {
            return false
        }
        index += 1
        start: int = index
        for index < len(text) && text[index] >= '0' && text[index] <= '9' {
            index += 1
        }
        if index - start > options.decimals {
            return false
        }
    }
    return index == len(text)
}

// The typed text becomes the value; text that is not a number yet ("", "-") leaves it as it was.
@(private)
NumberCommit :: proc(state: ^NumberState, options: NumberOptions) {
    if parsed, ok := strconv.parse_f64(string(state.buffer[:state.length])); ok {
        state.value = NumberClamp(parsed, options)
    }
}

@(private)
NumberStep :: proc(state: ^NumberState, options: NumberOptions, by: f64) {
    if state.editing {
        NumberCommit(state, options)
    }
    state.value = NumberClamp(state.value + by, options)
    if state.editing {
        NumberLoad(state, options)
    }
}

// Puts the value in the text, with the cursor at the end.
@(private)
NumberLoad :: proc(state: ^NumberState, options: NumberOptions) {
    shown: [NUMBER_LENGTH_MAX]byte
    state.length = copy(state.buffer[:], NumberFormat(shown[:], state.value, options))
    state.cursor = state.length
    state.editing = true
}

@(private)
NumberClamp :: proc(value: f64, options: NumberOptions) -> f64 {
    if math.is_nan(value) {
        return options.min.? or_else 0
    }
    scale: f64 = math.pow(10, f64(max(options.decimals, 0)))
    result: f64 = math.round(value * scale) / scale
    if low, ok := options.min.?; ok {
        result = max(result, low)
    }
    if high, ok := options.max.?; ok {
        result = min(result, high)
    }
    return result
}

@(private)
NumberFormat :: proc(buffer: []byte, value: f64, options: NumberOptions) -> string {
    shown: f64 = value
    if shown == 0 {
        shown = 0                                        // no "-0"
    }
    return fmt.bprintf(buffer, "%.*f", max(options.decimals, 0), shown)
}

@(test)
SliderTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 4)
    defer UiRigDestroy(rig)
    value: f64 = 50

    // the knob sits by the value: half of an 11 cell track is cell 5; before it the filled part, after it the rest
    UiRigBegin(rig)
    testing.expect(t, !Slider(&rig.ui, {0, 0, 11, 1}, &value, 0, 100))
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "━━━━━●─────")
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.fg, rig.ui.theme.accent.fg)
    testing.expect_value(t, UiRigCell(rig, 8, 0).style.fg, rig.ui.theme.muted.fg)

    // with the value after the track: the label has the room of the widest end, right aligned
    value = 5
    UiRigBegin(rig)
    Slider(&rig.ui, {0, 1, 16, 1}, &value, 0, 100, {step = 5, show_value = true})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 1), "━●──────────   5")
    testing.expect_value(t, UiRigCell(rig, 0, 1).style.fg, rig.ui.theme.accent.fg)

    // keys need the focus; Right, l, Shift+Right, End, Left stay in range and on the step
    UiRigKey(rig, .RIGHT)
    UiRigBegin(rig)
    testing.expect(t, !Slider(&rig.ui, {0, 0, 11, 1}, &value, 0, 100, {step = 5}))
    UiRigEnd(rig)
    UiFocus(&rig.ui, &value)
    UiRigKey(rig, .RIGHT)
    UiRigKey(rig, .CHARACTER, 'l')
    UiRigBegin(rig)
    testing.expect(t, Slider(&rig.ui, {0, 0, 11, 1}, &value, 0, 100, {step = 5}))
    UiRigEnd(rig)
    testing.expect_value(t, value, 15)
    UiRigKey(rig, .RIGHT, modifiers = {.SHIFT})
    UiRigBegin(rig)
    Slider(&rig.ui, {0, 0, 11, 1}, &value, 0, 100, {step = 5})
    UiRigEnd(rig)
    testing.expect_value(t, value, 65)
    UiRigKey(rig, .END)
    UiRigKey(rig, .RIGHT)
    UiRigKey(rig, .LEFT)
    UiRigBegin(rig)
    Slider(&rig.ui, {0, 0, 11, 1}, &value, 0, 100, {step = 5})
    UiRigEnd(rig)
    testing.expect_value(t, value, 95)
    UiRigKey(rig, .PAGE_DOWN)
    UiRigKey(rig, .HOME)
    UiRigKey(rig, .LEFT)
    UiRigBegin(rig)
    Slider(&rig.ui, {0, 0, 11, 1}, &value, 0, 100, {step = 5})
    UiRigEnd(rig)
    testing.expect_value(t, value, 0)
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.bg, rig.ui.theme.selected.bg)          // the focused knob
    UiRigKey(rig, .UP)                                   // not a slider key
    UiRigBegin(rig)
    Slider(&rig.ui, {0, 0, 11, 1}, &value, 0, 100, {step = 5})
    UiRigEnd(rig)
    it: EventIter
    _, more := UiUnhandled(&rig.ui, &it)
    testing.expect(t, more)

    // pressing the track jumps there and focuses, dragging follows the pointer and may leave the track, release ends it
    UiFocus(&rig.ui, nil)
    UiRigMouse(rig, .PRESS, 10, 0)
    UiRigBegin(rig)
    Slider(&rig.ui, {0, 0, 11, 1}, &value, 0, 100)
    UiRigEnd(rig)
    testing.expect_value(t, value, 100)
    testing.expect(t, UiFocused(&rig.ui, &value) && rig.ui.active == &value)
    UiRigMouse(rig, .DRAG, 20, 3)
    UiRigMouse(rig, .DRAG, 3, 3)
    UiRigBegin(rig)
    Slider(&rig.ui, {0, 0, 11, 1}, &value, 0, 100)
    UiRigEnd(rig)
    testing.expect_value(t, value, 30)
    UiRigMouse(rig, .RELEASE, 3, 3)
    UiRigBegin(rig)
    Slider(&rig.ui, {0, 0, 11, 1}, &value, 0, 100)
    UiRigEnd(rig)
    testing.expect(t, rig.ui.active == nil)

    // the wheel steps; decimals of the step are kept exact; a format and a range that is not a whole number of steps still reaches the end
    UiRigMouse(rig, .WHEEL_UP, 2, 0)
    UiRigMouse(rig, .WHEEL_UP, 2, 0)
    UiRigBegin(rig)
    Slider(&rig.ui, {0, 0, 11, 1}, &value, 0, 100)
    UiRigEnd(rig)
    testing.expect_value(t, value, 32)
    ratio: f64 = 0
    UiFocus(&rig.ui, &ratio)
    UiRigKey(rig, .RIGHT)
    UiRigKey(rig, .RIGHT)
    UiRigKey(rig, .RIGHT)
    UiRigBegin(rig)
    Slider(&rig.ui, {0, 2, 20, 1}, &ratio, 0, 1, {step = 0.3, show_value = true})
    UiRigEnd(rig)
    testing.expect_value(t, ratio, 0.9)
    testing.expect_value(t, UiRigRow(rig, 2)[len(UiRigRow(rig, 2)) - 3:], "0.9")
    UiRigKey(rig, .RIGHT)
    UiRigBegin(rig)
    Slider(&rig.ui, {0, 2, 20, 1}, &ratio, 0, 1, {step = 0.3, format = "%.0f%%"})
    UiRigEnd(rig)
    testing.expect_value(t, ratio, 1)

    // no room for a label: the track wins; a degenerate range, zero size and NaN do nothing wrong
    UiRigBegin(rig)
    Slider(&rig.ui, {0, 3, 4, 1}, &value, 0, 100, {show_value = true})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 3), "━●──")
    UiRigBegin(rig)
    testing.expect(t, !Slider(&rig.ui, {0, 0, 5, 1}, &value, 5, 5))
    testing.expect(t, !Slider(&rig.ui, {0, 0, 0, 1}, &value, 0, 5))
    UiRigEnd(rig)
    nan: f64 = math.nan_f64()
    UiRigBegin(rig)
    Slider(&rig.ui, {0, 0, 5, 1}, &nan, 0, 5)
    UiRigEnd(rig)
    testing.expect_value(t, nan, 0)
}

@(test)
NumberInputTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 4)
    defer UiRigDestroy(rig)
    state: NumberState = {value = 7}
    options: NumberOptions = {min = 0.0, max = 100.0, decimals = 1}

    // not focused: the value with the decimals and the two buttons at the right edge
    UiRigBegin(rig)
    testing.expect(t, !NumberInput(&rig.ui, {0, 0, 12, 1}, &state, options))
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "7.0      − +")
    testing.expect_value(t, UiRigCell(rig, 11, 0).character, '+')

    // clicking the plus steps and focuses; Up and PgUp step by one and ten; a step is clamped to the range
    UiRigMouse(rig, .PRESS, 11, 0)
    UiRigBegin(rig)
    testing.expect(t, NumberInput(&rig.ui, {0, 0, 12, 1}, &state, options))
    UiRigEnd(rig)
    testing.expect_value(t, state.value, 8)
    testing.expect(t, UiFocused(&rig.ui, &state))
    UiRigMouse(rig, .PRESS, 9, 0)
    UiRigKey(rig, .PAGE_UP)
    UiRigBegin(rig)
    NumberInput(&rig.ui, {0, 0, 12, 1}, &state, options)
    UiRigEnd(rig)
    testing.expect_value(t, state.value, 17)
    UiRigKey(rig, .PAGE_DOWN)
    UiRigKey(rig, .PAGE_DOWN)
    UiRigKey(rig, .DOWN)
    UiRigBegin(rig)
    NumberInput(&rig.ui, {0, 0, 12, 1}, &state, options)
    UiRigEnd(rig)
    testing.expect_value(t, state.value, 0)
    testing.expect_value(t, UiRigRow(rig, 0)[:3], "0.0")

    // typing: erase the text, then only keys that keep a number are taken; the rest stays for the program
    UiRigKey(rig, .BACKSPACE)
    UiRigKey(rig, .BACKSPACE)
    UiRigKey(rig, .BACKSPACE)
    UiRigType(rig, "12x.5.3")
    UiRigBegin(rig)
    NumberInput(&rig.ui, {0, 0, 12, 1}, &state, options)
    UiRigEnd(rig)
    testing.expect_value(t, string(state.buffer[:state.length]), "12.5")
    testing.expect_value(t, UiRigRow(rig, 0), "12.5     − +")
    it: EventIter
    left: [4]rune
    count: int
    for {
        event, more := UiUnhandled(&rig.ui, &it)
        if !more {
            break
        }
        left[count] = event.(tui.Key).character
        count += 1
    }
    testing.expect_value(t, left, [4]rune{'x', '.', '3', 0})
    testing.expect_value(t, rig.screen.cursor_x, 4)
    testing.expect(t, rig.screen.cursor_visible)
    testing.expect_value(t, state.value, 0)

    // Enter: the text becomes the value and the field says so; a value is rounded to the decimals, a step while typing commits first
    UiRigKey(rig, .ENTER)
    UiRigBegin(rig)
    testing.expect(t, NumberInput(&rig.ui, {0, 0, 12, 1}, &state, options))
    UiRigEnd(rig)
    testing.expect_value(t, state.value, 12.5)
    testing.expect(t, state.submitted)
    UiRigBegin(rig)
    NumberInput(&rig.ui, {0, 0, 12, 1}, &state, options)
    UiRigEnd(rig)
    testing.expect(t, !state.submitted)

    // Escape puts back the value, and only when there is something to put back; Left, Home and Delete edit in the middle
    UiRigKey(rig, .BACKSPACE)
    UiRigBegin(rig)
    NumberInput(&rig.ui, {0, 0, 12, 1}, &state, options)
    UiRigEnd(rig)
    testing.expect_value(t, string(state.buffer[:state.length]), "12.")
    UiRigKey(rig, .ESCAPE)
    UiRigBegin(rig)
    NumberInput(&rig.ui, {0, 0, 12, 1}, &state, options)
    it = {}
    _, escape_left := UiUnhandled(&rig.ui, &it)
    UiRigEnd(rig)
    testing.expect_value(t, string(state.buffer[:state.length]), "12.5")
    testing.expect(t, !escape_left)
    UiRigKey(rig, .ESCAPE)
    UiRigBegin(rig)
    NumberInput(&rig.ui, {0, 0, 12, 1}, &state, options)
    it = {}
    _, escape_left = UiUnhandled(&rig.ui, &it)
    UiRigEnd(rig)
    testing.expect(t, escape_left)
    UiRigKey(rig, .HOME)
    UiRigKey(rig, .DELETE)
    UiRigKey(rig, .RIGHT)
    UiRigType(rig, "9")
    UiRigBegin(rig)
    NumberInput(&rig.ui, {0, 0, 12, 1}, &state, options)
    UiRigEnd(rig)
    testing.expect_value(t, string(state.buffer[:state.length]), "29.5")
    testing.expect_value(t, rig.screen.cursor_x, 2)

    // losing the focus commits what was typed (and clamps it); a paste is taken when it is a number, whole or not at all
    UiRigPush(rig, tui.Paste{text = "x"})
    UiRigPush(rig, tui.Paste{text = "1"})
    UiRigBegin(rig)
    NumberInput(&rig.ui, {0, 0, 12, 1}, &state, options)
    UiRigEnd(rig)
    testing.expect_value(t, string(state.buffer[:state.length]), "291.5")
    UiFocus(&rig.ui, nil)
    UiRigBegin(rig)
    testing.expect(t, NumberInput(&rig.ui, {0, 0, 12, 1}, &state, options))
    UiRigEnd(rig)
    testing.expect(t, !state.editing)
    testing.expect_value(t, UiRigRow(rig, 0)[:3], "100")
    testing.expect_value(t, state.value, 100)

    // negative numbers only when the range allows them; whole numbers take no point; the wheel steps; a long text scrolls to the cursor
    whole: NumberState = {value = 3}
    signed: NumberOptions = {min = -5.0, max = 5.0}
    UiFocus(&rig.ui, &whole)
    UiRigKey(rig, .BACKSPACE)
    UiRigType(rig, "-.9")
    UiRigBegin(rig)
    NumberInput(&rig.ui, {0, 1, 12, 1}, &whole, signed)
    UiRigEnd(rig)
    testing.expect_value(t, string(whole.buffer[:whole.length]), "-9")
    UiRigKey(rig, .ENTER)
    UiRigBegin(rig)
    NumberInput(&rig.ui, {0, 1, 12, 1}, &whole, signed)
    UiRigEnd(rig)
    testing.expect_value(t, whole.value, -5)
    testing.expect_value(t, UiRigRow(rig, 1)[:2], "-5")
    UiRigMouse(rig, .WHEEL_UP, 1, 1)
    UiRigMouse(rig, .WHEEL_UP, 1, 1)
    UiRigBegin(rig)
    NumberInput(&rig.ui, {0, 1, 12, 1}, &whole, signed)
    UiRigEnd(rig)
    testing.expect_value(t, whole.value, -3)
    long: NumberState = {value = 123456}
    UiFocus(&rig.ui, &long)
    UiRigBegin(rig)
    NumberInput(&rig.ui, {0, 3, 5, 1}, &long, {})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 3), "3456")
    testing.expect_value(t, rig.screen.cursor_x, 4)

    // Tab is left for the focus order; zero size does nothing
    UiRigKey(rig, .TAB)
    UiRigBegin(rig)
    NumberInput(&rig.ui, {0, 3, 5, 1}, &long, {})
    it = {}
    tab, tab_left := UiUnhandled(&rig.ui, &it)
    UiRigEnd(rig)
    testing.expect(t, tab_left && tab.(tui.Key).code == .TAB)
    UiRigBegin(rig)
    testing.expect(t, !NumberInput(&rig.ui, {0, 0, 0, 1}, &long, {}))
    UiRigEnd(rig)
}

@(test)
SliderScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        volume: f64,
        quantity: NumberState,
    }
    program: ^Program = new(Program)
    defer free(program)
    program.quantity.value = 5
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 4)
    defer UiRigDestroy(rig)

    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        Slider(ui, {0, 0, 21, 1}, &program.volume, 0, 100, {step = 5, name = "Volume"})
        NumberInput(ui, {0, 2, 12, 1}, &program.quantity, {min = 1.0, max = 99.0, name = "Quantity"})
    }
    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            volume, volume_ok := UiAccessFind(c.ui, .SLIDER, "Volume")
            quantity, quantity_ok := UiAccessFind(c.ui, .NUMBER, "Quantity")
            return volume_ok && quantity_ok && volume.value == 0 && volume.rect == tui.Rect{0, 0, 21, 1} && quantity.text == "5" && quantity.value == 5
        }, "the slider and the number field list themselves with their values"),
        ClickOn(.SLIDER, "Volume"),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            volume, _ := UiAccessFind(c.ui, .SLIDER, "Volume")
            return (cast(^Program)c.data).volume == 50 && volume.value == 0.5 && volume.focused
        }, "a click on the middle of the track jumps to half and focuses"),
        Key(.RIGHT),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { return (cast(^Program)c.data).volume == 55 }, "Right moves by a step"),
        Key(.END),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            volume, _ := UiAccessFind(c.ui, .SLIDER, "Volume")
            return volume.value == 1 && RowHas(c, 0, "●")
        }, "End puts the knob at the end"),
        ClickOn(.NUMBER, "Quantity"),
        Key(.UP),
        Key(.BACKSPACE),
        Type("42"),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            quantity, _ := UiAccessFind(c.ui, .NUMBER, "Quantity")
            volume, _ := UiAccessFind(c.ui, .SLIDER, "Volume")
            return quantity.text == "42" && quantity.focused && !volume.focused
        }, "the number being typed is its text"),
        Key(.ENTER),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            quantity, _ := UiAccessFind(c.ui, .NUMBER, "Quantity")
            return (cast(^Program)c.data).quantity.value == 42 && quantity.value == 42 && RowHas(c, 2, "42")
        }, "Enter commits it"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
}
