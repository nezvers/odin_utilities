package demo_kit

import "core:hash"

// A few immediate mode widgets for demos, drawn with the backend and driven by the Input (so a script can click them): the demos
// do not need raygui or a Karl2D ui. Call them from draw, they read the mouse of the context.
//
//     if kit.Button(ctx, {10, 10, 120, 24}, "Reset") { ... }
//     kit.Toggle(ctx, {10, 40, 120, 24}, "Debug", &debug)
//     kit.Slider(ctx, {10, 70, 200, 20}, "Speed", &speed, 0, 10)
//     kit.Spinner(ctx, {10, 100, 200, 24}, "Gravity", &gravity, 1, 1, 1000)
//     kit.Dropdown(ctx, {10, 130, 200, 24}, names, &choice, &choice_open)      (call it last in draw, its list is drawn over the widgets called before)
//
// A widget under the kit's demo menu (ctx.ui_hover) does not react. A mouse press that began on a widget belongs to it until it is let go.
//
// The keyboard: Tab and Shift+Tab walk the widgets in the order they were called in the last frame, the focused one has a blue outline; Space or Enter presses a Button or Toggle, Left and
// Right move a Slider by a twentieth of its range. A mouse press drops the focus (a game that jumps on Space must not press the button that was clicked last). A widget is known by its rectangle (that is what a demo keeps the same from frame to frame).
// Limits: the focus order is the call order, a TextField takes no part (it has its own `focused`), Tab does nothing in a frame after one without widgets.

GUI_TEXT_SIZE :: 16
GUI_BACKGROUND :: Color{225, 225, 225, 255}
GUI_HOVER :: Color{200, 215, 235, 255}
GUI_PRESSED :: Color{150, 180, 220, 255}
GUI_BORDER :: Color{90, 90, 90, 255}

// What the widgets remember between frames. One per thread: a program draws on one, and tests run side by side
@(private="file", thread_local)
gui_active_rect: Rect          // the widget that got the press, a drag that leaves it still belongs to it

GUI_MAX_FOCUS :: 64

@(private="file", thread_local)
gui_frame: int             // the frame the lists below belong to
@(private="file", thread_local)
gui_order: [GUI_MAX_FOCUS]Rect  // the widgets of this frame, in call order
@(private="file", thread_local)
gui_count: int
@(private="file", thread_local)
gui_previous: [GUI_MAX_FOCUS]Rect   // the widgets of the last frame: what Tab walks
@(private="file", thread_local)
gui_previous_count: int
@(private="file", thread_local)
gui_focus: Rect                 // the widget with the focus: its rectangle, its place in the call order and its text
@(private="file", thread_local)
gui_focus_turn: int
@(private="file", thread_local)
gui_focus_name: u64
@(private="file", thread_local)
gui_names: [GUI_MAX_FOCUS]u64          // the texts of this frame and of the last one, beside the rectangles
@(private="file", thread_local)
gui_previous_names: [GUI_MAX_FOCUS]u64
@(private="file", thread_local)
gui_has_focus: bool
@(private="file", thread_local)
gui_activate: bool              // Space or Enter went down this frame while a widget had the focus

// True while a widget of the last frame has the keyboard focus. The runner puts it in `ctx.ui_focus` before the demo updates: the widgets are called in draw, after update.
@(private = "package")
guiHasFocus :: proc() -> bool {
    if !gui_has_focus { return false }
    for i in 0 ..< gui_count { if gui_order[i] == gui_focus { return true } }       // a widget that is not drawn any more (another demo) cannot hold it
    return false
}

// The widgets that were drawn in the last frame: random input aims at them
@(private = "package")
guiWidgets :: proc(ctx: ^Context) -> []Rect {
    if gui_frame < ctx.frame - 1 || gui_frame > ctx.frame { return nil }
    return gui_order[:gui_count]
}

GUI_MAX_AIM :: 256

@(private="file", thread_local)
gui_aim: [GUI_MAX_AIM]Rect      // what a gui of another library said can be clicked, in this frame
@(private="file", thread_local)
gui_aim_count: int
@(private="file", thread_local)
gui_aim_frame: int

// Something that can be clicked or dragged, said while it is drawn: random input aims at it (RandomInput, tool/random). The kit's own widgets say it by
// themselves, `ui_kit.Begin` says it for immediate_ui; a demo with buttons of its own can too. What does not fit (GUI_MAX_AIM a frame) is not aimed at.
AimAt :: proc(ctx: ^Context, rect: Rect) {
    if ctx.frame != gui_aim_frame { gui_aim_frame, gui_aim_count = ctx.frame, 0 }
    if gui_aim_count < GUI_MAX_AIM && rect.z > 0 && rect.w > 0 {
        gui_aim[gui_aim_count] = rect
        gui_aim_count += 1
    }
}

// The same, said for another library, as of the last frame
@(private = "package")
guiAimed :: proc(ctx: ^Context) -> []Rect {
    if gui_aim_frame < ctx.frame - 1 || gui_aim_frame > ctx.frame { return nil }
    return gui_aim[:gui_aim_count]
}

// Another demo starts: the widgets and the focus of the one before are gone
@(private = "package")
guiReset :: proc() {
    gui_frame, gui_count, gui_previous_count = -1, 0, 0
    gui_aim_frame, gui_aim_count = -1, 0
    gui_has_focus, gui_activate = false, false
    gui_active_rect = {}
}

// Registers a widget in this frame (the first call of a frame also moves the focus for a Tab). True when it has the focus.
// A widget is told by its rectangle, its place in the call order and its text, and is still the same one when two of those are: a layout may move it, a widget may
// come before it and its text may change, one at a time.
@(private="file")
guiRegister :: proc(ctx: ^Context, rect: Rect, name: string) -> bool {
    if ctx.frame != gui_frame {
        gui_frame = ctx.frame
        gui_previous, gui_previous_count = gui_order, gui_count
        gui_previous_names = gui_names
        gui_count = 0
        if gui_previous_count > 0 && KeyPressed(&ctx.input, .TAB) {
            at: int = -1
            if gui_has_focus {
                for i in 0 ..< gui_previous_count { if gui_previous[i] == gui_focus { at = i } }
            }
            next: int = 0
            if ShiftDown(&ctx.input) {
                next = gui_previous_count - 1 if at <= 0 else at - 1
            } else {
                next = 0 if at < 0 || at + 1 >= gui_previous_count else at + 1
            }
            gui_focus, gui_focus_turn, gui_focus_name = gui_previous[next], next, gui_previous_names[next]
            gui_has_focus = true
        }
        if MousePressed(&ctx.input) { gui_has_focus = false }
        gui_activate = gui_has_focus && (KeyPressed(&ctx.input, .SPACE) || KeyPressed(&ctx.input, .ENTER))
    }
    turn: int = gui_count
    hashed: u64 = hash.fnv64a(transmute([]u8)name)
    if gui_count < GUI_MAX_FOCUS {
        gui_order[gui_count], gui_names[gui_count] = rect, hashed
        gui_count += 1
    }
    if !gui_has_focus || int(gui_focus == rect) + int(gui_focus_turn == turn) + int(gui_focus_name == hashed) < 2 { return false }
    gui_focus, gui_focus_turn, gui_focus_name = rect, turn, hashed
    return true
}

@(private="file", thread_local)
gui_block: Rect                 // the open list of a Dropdown (drawn in the last frame): the widgets under it do not react to the mouse
@(private="file", thread_local)
gui_block_next: Rect            // the list that is open in this frame, it blocks from the next frame on
@(private="file", thread_local)
gui_block_frame: int

// The first call of a frame makes the list that was open in the last frame the blocking one
@(private="file")
guiBlockFrame :: proc(ctx: ^Context) {
    if ctx.frame != gui_block_frame {
        gui_block_frame = ctx.frame
        gui_block, gui_block_next = gui_block_next, {}
    }
}

@(private="file")
guiHovered :: proc(ctx: ^Context, rect: Rect) -> bool {
    guiBlockFrame(ctx)
    if gui_block != {} && PointInRect(ctx.input.mouse_position, gui_block) { return false }
    return !ctx.ui_hover && PointInRect(ctx.input.mouse_position, rect)
}

// True on the frame the button is clicked (pressed on it)
Button :: proc(ctx: ^Context, rect: Rect, text: string) -> bool {
    hovered: bool = guiHovered(ctx, rect)
    focused: bool = guiRegister(ctx, rect, text)
    held: bool = hovered && MouseDown(&ctx.input)
    DrawRect(ctx, rect, GUI_PRESSED if held else GUI_HOVER if hovered else GUI_BACKGROUND)
    DrawRectOutline(ctx, rect, 2 if focused else 1, DARK_BLUE if focused else GUI_BORDER)
    DrawTextCentered(ctx, text, {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}, GUI_TEXT_SIZE, BLACK)
    return (hovered && MousePressed(&ctx.input)) || (focused && gui_activate)
}

// A button that stays pressed: flips `value`, returns true when it changed
Toggle :: proc(ctx: ^Context, rect: Rect, text: string, value: ^bool) -> bool {
    hovered: bool = guiHovered(ctx, rect)
    focused: bool = guiRegister(ctx, rect, text)
    DrawRect(ctx, rect, GUI_PRESSED if value^ else GUI_HOVER if hovered else GUI_BACKGROUND)
    DrawRectOutline(ctx, rect, 2 if focused else 1, DARK_BLUE if focused else GUI_BORDER)
    DrawTextCentered(ctx, text, {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}, GUI_TEXT_SIZE, BLACK)
    if (hovered && MousePressed(&ctx.input)) || (focused && gui_activate) {
        value^ = !value^
        return true
    }
    return false
}

// A button that shows `items[selected^]` and opens the list of `items` under it. `open` is the caller's (like the `focused` of a TextField). A click on an item chooses it and closes the list, a click
// anywhere else or Escape closes it; with the keyboard focus (Tab) Enter opens and closes, Up and Down choose while it is open. True when the choice changed. The list is drawn over what was drawn before, so
// call Dropdown last in draw; while it is open the widgets called before it in the next frames ignore the mouse over the list. It does not move up when the list does not fit under the button.
Dropdown :: proc(ctx: ^Context, rect: Rect, items: []string, selected: ^int, open: ^bool) -> (changed: bool) {
    assert(len(items) > 0)
    guiBlockFrame(ctx)
    selected^ = clamp(selected^, 0, len(items) - 1)
    pressed: bool = MousePressed(&ctx.input) && !ctx.ui_hover
    hovered: bool = !ctx.ui_hover && PointInRect(ctx.input.mouse_position, rect)
    focused: bool = guiRegister(ctx, rect, "")        // what it shows is the choice, not a name
    DrawRect(ctx, rect, GUI_PRESSED if open^ else GUI_HOVER if hovered else GUI_BACKGROUND)
    DrawRectOutline(ctx, rect, 2 if focused else 1, DARK_BLUE if focused else GUI_BORDER)
    DrawTextCentered(ctx, items[selected^], {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}, GUI_TEXT_SIZE, BLACK)
    DrawText(ctx, "v", {rect.x + rect.z - 18, rect.y + (rect.w - GUI_TEXT_SIZE) * 0.5}, GUI_TEXT_SIZE, BLACK)
    list: Rect = {rect.x, rect.y + rect.w, rect.z, rect.w * f32(len(items))}
    in_list: bool = !ctx.ui_hover && PointInRect(ctx.input.mouse_position, list)
    opened_now: bool
    if (hovered && pressed) || (focused && gui_activate) {
        open^ = !open^
        opened_now = open^
    }
    if !open^ { return }
    for item, index in items {
        item_rect: Rect = {list.x, list.y + rect.w * f32(index), list.z, rect.w}
        over: bool = in_list && PointInRect(ctx.input.mouse_position, item_rect)
        DrawRect(ctx, item_rect, GUI_PRESSED if index == selected^ else GUI_HOVER if over else GUI_BACKGROUND)
        DrawRectOutline(ctx, item_rect, 1, GUI_BORDER)
        DrawTextCentered(ctx, item, {item_rect.x + item_rect.z * 0.5, item_rect.y + item_rect.w * 0.5}, GUI_TEXT_SIZE, BLACK)
        if over && pressed && !opened_now {
            changed = index != selected^
            selected^ = index
            open^ = false
        }
    }
    if pressed && !in_list && !hovered { open^ = false }                       // a click anywhere else closes it
    if open^ && KeyPressed(&ctx.input, .ESCAPE) { open^, ctx.escape_taken = false, true }
    if focused {
        before: int = selected^
        if KeyRepeated(&ctx.input, .UP) { selected^ = max(selected^ - 1, 0) }
        if KeyRepeated(&ctx.input, .DOWN) { selected^ = min(selected^ + 1, len(items) - 1) }
        changed ||= selected^ != before
    }
    if open^ { gui_block_next = list }
    return
}

// A bar with a handle, dragged with the mouse. The label is on the left of the bar, the value inside. True while it changes.
Slider :: proc(ctx: ^Context, rect: Rect, text: string, value: ^f32, minimum: f32, maximum: f32) -> bool {
    label_width: f32 = MeasureText(ctx, text, GUI_TEXT_SIZE).x + 8
    bar: Rect = {rect.x + label_width, rect.y, max(rect.z - label_width, 10), rect.w}
    DrawText(ctx, text, {rect.x, rect.y + (rect.w - GUI_TEXT_SIZE) * 0.5}, GUI_TEXT_SIZE, BLACK)
    DrawRect(ctx, bar, GUI_BACKGROUND)
    range: f32 = max(maximum - minimum, 0.000001)
    fill: f32 = clamp((value^ - minimum) / range, 0, 1)
    DrawRect(ctx, {bar.x, bar.y, bar.z * fill, bar.w}, GUI_PRESSED)
    focused: bool = guiRegister(ctx, rect, text)
    DrawRectOutline(ctx, bar, 2 if focused else 1, DARK_BLUE if focused else GUI_BORDER)

    if guiHovered(ctx, bar) && MousePressed(&ctx.input) { gui_active_rect = rect }      // by the rectangle the caller gave: the label may change its width every frame
    changed: bool = false
    if gui_active_rect == rect && MouseDown(&ctx.input) {
        t: f32 = clamp((ctx.input.mouse_position.x - bar.x) / bar.z, 0, 1)
        new_value: f32 = minimum + t * range
        changed = new_value != value^
        value^ = new_value
    }
    if gui_active_rect == rect && !MouseDown(&ctx.input) { gui_active_rect = {} }
    if focused {
        step: f32 = range * 0.05
        before: f32 = value^
        if KeyRepeated(&ctx.input, .LEFT) { value^ = max(value^ - step, minimum) }
        if KeyRepeated(&ctx.input, .RIGHT) { value^ = min(value^ + step, maximum) }
        changed ||= value^ != before
    }
    return changed
}

// - value + : the two buttons change the value by `step`, inside of [minimum, maximum]. True when it changed.
Spinner :: proc(ctx: ^Context, rect: Rect, text: string, value: ^f32, step: f32, minimum: f32, maximum: f32) -> bool {
    label_width: f32 = MeasureText(ctx, text, GUI_TEXT_SIZE).x + 8
    button: f32 = rect.w
    DrawText(ctx, text, {rect.x, rect.y + (rect.w - GUI_TEXT_SIZE) * 0.5}, GUI_TEXT_SIZE, BLACK)
    minus: Rect = {rect.x + label_width, rect.y, button, rect.w}
    plus: Rect = {rect.x + rect.z - button, rect.y, button, rect.w}
    field: Rect = {minus.x + button, rect.y, plus.x - minus.x - button, rect.w}
    DrawRect(ctx, field, WHITE)
    DrawRectOutline(ctx, field, 1, GUI_BORDER)
    DrawTextCentered(ctx, spinnerText(value^), {field.x + field.z * 0.5, field.y + field.w * 0.5}, GUI_TEXT_SIZE, BLACK)
    before: f32 = value^
    if Button(ctx, minus, "-") { value^ = max(value^ - step, minimum) }
    if Button(ctx, plus, "+") { value^ = min(value^ + step, maximum) }
    return value^ != before
}

@(private="file")
spinner_buffer: [32]u8

// the value as text without importing fmt into the kit: whole numbers without decimals, else two
@(private="file")
spinnerText :: proc(value: f32) -> string {
    negative: bool = value < 0
    scaled: int = int(abs(value) * 100 + 0.5)
    whole: int = scaled / 100
    fraction: int = scaled % 100
    length: int = 0
    digits: [20]u8
    count: int = 0
    for {
        digits[count] = u8('0' + whole % 10)
        count += 1
        whole /= 10
        if whole == 0 { break }
    }
    if negative { spinner_buffer[length] = '-'; length += 1 }
    for i := count - 1; i >= 0; i -= 1 { spinner_buffer[length] = digits[i]; length += 1 }
    if fraction != 0 {
        spinner_buffer[length] = '.'; length += 1
        spinner_buffer[length] = u8('0' + fraction / 10); length += 1
        if fraction % 10 != 0 { spinner_buffer[length] = u8('0' + fraction % 10); length += 1 }
    }
    return string(spinner_buffer[:length])
}

// A line of text, for symmetry with the widgets
Label :: proc(ctx: ^Context, position: Vec2, text: string, color: Color = BLACK) {
    DrawText(ctx, text, position, GUI_TEXT_SIZE, color)
}

// A line of text that the keyboard types into. `focused` is where the focus is kept (the field takes it when it is clicked and gives it up when something else is): the characters typed this frame
// are added, Backspace removes one, Ctrl+V pastes the clipboard (one line, no control characters), Ctrl+C copies, Enter is `submitted`. `buffer` is the text (`length` of it is used); what does
// not fit is not added. A long text shows its end.
//
//     kit.TextField(ctx, {10, 10, 300, 28}, name[:], &name_length, &focus_name, "your name")
TextField :: proc(ctx: ^Context, rect: Rect, buffer: []u8, length: ^int, focused: ^bool, placeholder: string = "") -> (submitted: bool) {
    hovered: bool = guiHovered(ctx, rect)
    if MousePressed(&ctx.input) { focused^ = hovered }
    DrawRect(ctx, rect, WHITE)
    DrawRectOutline(ctx, rect, 2 if focused^ else 1, DARK_BLUE if focused^ else GUI_BORDER)
    if focused^ {
        for i in 0 ..< int(ctx.input.text_count) {
            character: u8 = ctx.input.text[i]
            if character >= 32 && character < 127 && length^ < len(buffer) {
                buffer[length^] = character
                length^ += 1
            }
        }
        if KeyPressed(&ctx.input, .BACKSPACE) && length^ > 0 { length^ -= 1 }
        control: bool = KeyDown(&ctx.input, .LEFT_CTRL) || KeyDown(&ctx.input, .RIGHT_CTRL)
        if control && KeyPressed(&ctx.input, .V) { TextFieldPaste(ctx, buffer, length) }
        if control && KeyPressed(&ctx.input, .C) { ClipboardSet(ctx, string(buffer[:length^])) }
        submitted = KeyPressed(&ctx.input, .ENTER)
    }
    shown: string = string(buffer[:length^])
    if len(shown) == 0 && !focused^ {
        DrawText(ctx, placeholder, {rect.x + 6, rect.y + (rect.w - GUI_TEXT_SIZE) * 0.5}, GUI_TEXT_SIZE, GRAY)
        return
    }
    // the end of a long text: drop letters from the start until it fits
    for len(shown) > 1 && MeasureText(ctx, shown, GUI_TEXT_SIZE).x > rect.z - 14 { shown = shown[1:] }
    DrawText(ctx, shown, {rect.x + 6, rect.y + (rect.w - GUI_TEXT_SIZE) * 0.5}, GUI_TEXT_SIZE, BLACK)
    if focused^ && int(ctx.time * 2) % 2 == 0 {
        width: f32 = MeasureText(ctx, shown, GUI_TEXT_SIZE).x
        DrawRect(ctx, {rect.x + 7 + width, rect.y + 4, 2, rect.w - 8}, BLACK)
    }
    return
}

// Adds the clipboard to a text field's buffer (the first line of it, printable characters only)
TextFieldPaste :: proc(ctx: ^Context, buffer: []u8, length: ^int) {
    scratch: [CLIPBOARD_LOCAL]u8
    pasted: string = ClipboardGet(ctx, scratch[:])
    for i in 0 ..< len(pasted) {
        character: u8 = pasted[i]
        if character == '\n' || character == '\r' { break }
        if character >= 32 && character < 127 && length^ < len(buffer) {
            buffer[length^] = character
            length^ += 1
        }
    }
}
