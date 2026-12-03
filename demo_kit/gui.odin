package demo_kit

// A few immediate mode widgets for demos, drawn with the backend and driven by the Input (so a script can click them): the demos
// do not need raygui or a Karl2D ui. Call them from draw, they read the mouse of the context.
//
//     if kit.Button(ctx, {10, 10, 120, 24}, "Reset") { ... }
//     kit.Toggle(ctx, {10, 40, 120, 24}, "Debug", &debug)
//     kit.Slider(ctx, {10, 70, 200, 20}, "Speed", &speed, 0, 10)
//     kit.Spinner(ctx, {10, 100, 200, 24}, "Gravity", &gravity, 1, 1, 1000)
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

@(private="file")
gui_active_rect: Rect          // the widget that got the press, a drag that leaves it still belongs to it

GUI_MAX_FOCUS :: 64

@(private="file")
gui_frame: int = -1             // the frame the lists below belong to
@(private="file")
gui_order: [GUI_MAX_FOCUS]Rect  // the widgets of this frame, in call order
@(private="file")
gui_count: int
@(private="file")
gui_previous: [GUI_MAX_FOCUS]Rect   // the widgets of the last frame: what Tab walks
@(private="file")
gui_previous_count: int
@(private="file")
gui_focus: Rect
@(private="file")
gui_has_focus: bool
@(private="file")
gui_activate: bool              // Space or Enter went down this frame while a widget had the focus

// True while a widget of the last frame has the keyboard focus. The runner puts it in `ctx.ui_focus` before the demo updates: the widgets are called in draw, after update.
@(private = "package")
guiHasFocus :: proc() -> bool {
    if !gui_has_focus { return false }
    for i in 0 ..< gui_count { if gui_order[i] == gui_focus { return true } }       // a widget that is not drawn any more (another demo) cannot hold it
    return false
}

// Registers a widget in this frame (the first call of a frame also moves the focus for a Tab). True when it has the focus.
@(private="file")
guiRegister :: proc(ctx: ^Context, rect: Rect) -> bool {
    if ctx.frame != gui_frame {
        gui_frame = ctx.frame
        gui_previous, gui_previous_count = gui_order, gui_count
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
            gui_focus, gui_has_focus = gui_previous[next], true
        }
        if MousePressed(&ctx.input) { gui_has_focus = false }
        gui_activate = gui_has_focus && (KeyPressed(&ctx.input, .SPACE) || KeyPressed(&ctx.input, .ENTER))
    }
    if gui_count < GUI_MAX_FOCUS {
        gui_order[gui_count] = rect
        gui_count += 1
    }
    return gui_has_focus && gui_focus == rect
}

@(private="file")
guiHovered :: proc(ctx: ^Context, rect: Rect) -> bool {
    return !ctx.ui_hover && PointInRect(ctx.input.mouse_position, rect)
}

// True on the frame the button is clicked (pressed on it)
Button :: proc(ctx: ^Context, rect: Rect, text: string) -> bool {
    hovered: bool = guiHovered(ctx, rect)
    focused: bool = guiRegister(ctx, rect)
    held: bool = hovered && MouseDown(&ctx.input)
    DrawRect(ctx, rect, GUI_PRESSED if held else GUI_HOVER if hovered else GUI_BACKGROUND)
    DrawRectOutline(ctx, rect, 2 if focused else 1, DARK_BLUE if focused else GUI_BORDER)
    DrawTextCentered(ctx, text, {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}, GUI_TEXT_SIZE, BLACK)
    return (hovered && MousePressed(&ctx.input)) || (focused && gui_activate)
}

// A button that stays pressed: flips `value`, returns true when it changed
Toggle :: proc(ctx: ^Context, rect: Rect, text: string, value: ^bool) -> bool {
    hovered: bool = guiHovered(ctx, rect)
    focused: bool = guiRegister(ctx, rect)
    DrawRect(ctx, rect, GUI_PRESSED if value^ else GUI_HOVER if hovered else GUI_BACKGROUND)
    DrawRectOutline(ctx, rect, 2 if focused else 1, DARK_BLUE if focused else GUI_BORDER)
    DrawTextCentered(ctx, text, {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}, GUI_TEXT_SIZE, BLACK)
    if (hovered && MousePressed(&ctx.input)) || (focused && gui_activate) {
        value^ = !value^
        return true
    }
    return false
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
    focused: bool = guiRegister(ctx, rect)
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

// A line of text that the keyboard types into. `focused` is where the focus is kept (the field takes it when it is clicked and gives it up when something else is). The text is edited at
// a caret: typing inserts there, Backspace and Delete remove, Left, Right, Home and End move it (with Shift they select), a click puts it where the mouse is and a drag selects, Ctrl+A selects
// the whole line; with Ctrl the arrows jump by word and Backspace and Delete remove a word. What is selected is replaced by typing and pasting and deleted by Backspace and Delete. Ctrl+V pastes the clipboard (one line, no control characters), Ctrl+C copies and
// Ctrl+X cuts the selection, or the whole line when nothing is selected. Enter is `submitted`. `buffer` is the text (`length` of it is used); what does not fit is not added. A long text
// scrolls to keep the caret in view. The caret and the selection are kept in `ctx` for the field that has the keyboard (they are dropped when it loses the focus).
//
//     kit.TextField(ctx, {10, 10, 300, 28}, name[:], &name_length, &focus_name, "your name")
TextField :: proc(ctx: ^Context, rect: Rect, buffer: []u8, length: ^int, focused: ^bool, placeholder: string = "") -> (submitted: bool) {
    hovered: bool = guiHovered(ctx, rect)
    self: rawptr = raw_data(buffer)
    available: f32 = rect.z - 14
    if MousePressed(&ctx.input) {
        focused^ = hovered
        if hovered {
            textFieldState(ctx, self, length^)
            ctx.text_caret = textFieldIndexAt(ctx, buffer[:length^], rect.x + 6, available, ctx.input.mouse_position.x)
            ctx.text_anchor = ctx.text_caret
            ctx.text_dragging = true
        }
    }
    if !focused^ && ctx.text_owner == self { ctx.text_owner = nil }
    DrawRect(ctx, rect, WHITE)
    DrawRectOutline(ctx, rect, 2 if focused^ else 1, DARK_BLUE if focused^ else GUI_BORDER)
    if focused^ {
        textFieldState(ctx, self, length^)
        if ctx.text_dragging {
            if MouseDown(&ctx.input) {
                ctx.text_caret = textFieldIndexAt(ctx, buffer[:length^], rect.x + 6, available, ctx.input.mouse_position.x)
            } else {
                ctx.text_dragging = false
            }
        }
        control: bool = CtrlDown(&ctx.input)
        shift: bool = ShiftDown(&ctx.input)
        for i in 0 ..< int(ctx.input.text_count) {
            character: u8 = ctx.input.text[i]
            if character >= 32 && character < 127 {
                textFieldDeleteSelection(ctx, buffer, length)
                textFieldInsert(ctx, buffer, length, character)
            }
        }
        // with Ctrl a key works on a word: Backspace and Delete take the selection from the caret to the edge of the word, then it is deleted like any selection
        if KeyRepeated(&ctx.input, .BACKSPACE) {
            if control && ctx.text_anchor == ctx.text_caret { ctx.text_anchor = textFieldWordBefore(buffer[:length^], ctx.text_caret) }
            if !textFieldDeleteSelection(ctx, buffer, length) && ctx.text_caret > 0 {
                copy(buffer[ctx.text_caret - 1:], buffer[ctx.text_caret:length^])
                length^ -= 1
                ctx.text_caret -= 1
                ctx.text_anchor = ctx.text_caret
            }
        }
        if KeyRepeated(&ctx.input, .DELETE) {
            if control && ctx.text_anchor == ctx.text_caret { ctx.text_anchor = textFieldWordAfter(buffer[:length^], ctx.text_caret) }
            if !textFieldDeleteSelection(ctx, buffer, length) && ctx.text_caret < length^ {
                copy(buffer[ctx.text_caret:], buffer[ctx.text_caret + 1:length^])
                length^ -= 1
            }
        }
        low, high: int = textFieldRange(ctx)
        collapse: bool = low < high && !shift && !control          // Left and Right end a selection at its edge
        if KeyRepeated(&ctx.input, .LEFT) {
            textFieldMove(ctx, low if collapse else (textFieldWordBefore(buffer[:length^], ctx.text_caret) if control else max(ctx.text_caret - 1, 0)), shift)
        }
        if KeyRepeated(&ctx.input, .RIGHT) {
            textFieldMove(ctx, high if collapse else (textFieldWordAfter(buffer[:length^], ctx.text_caret) if control else min(ctx.text_caret + 1, length^)), shift)
        }
        if KeyPressed(&ctx.input, .HOME) { textFieldMove(ctx, 0, shift) }
        if KeyPressed(&ctx.input, .END) { textFieldMove(ctx, length^, shift) }
        if control && KeyPressed(&ctx.input, .A) {
            ctx.text_anchor = 0
            ctx.text_caret = length^
        }
        low, high = textFieldRange(ctx)
        copied: string = string(buffer[low:high]) if low < high else string(buffer[:length^])
        if control && KeyPressed(&ctx.input, .C) { ClipboardSet(ctx, copied) }
        if control && KeyPressed(&ctx.input, .X) {
            ClipboardSet(ctx, copied)
            if low < high { textFieldDeleteSelection(ctx, buffer, length) } else { length^ = 0; ctx.text_caret = 0; ctx.text_anchor = 0 }
        }
        if control && KeyPressed(&ctx.input, .V) {
            textFieldDeleteSelection(ctx, buffer, length)
            TextFieldPaste(ctx, buffer, length)
        }
        submitted = KeyPressed(&ctx.input, .ENTER)
    }
    if length^ == 0 && !focused^ {
        DrawText(ctx, placeholder, {rect.x + 6, rect.y + (rect.w - GUI_TEXT_SIZE) * 0.5}, GUI_TEXT_SIZE, GRAY)
        return
    }
    // the part of the text that is shown: it starts where the caret is still in view and ends where the width is used up
    mine: bool = ctx.text_owner == self
    caret: int = ctx.text_caret if mine else length^
    first: int = ctx.text_first if mine else 0
    if first > caret || first > length^ { first = min(caret, length^) }
    if textFieldWidth(ctx, buffer[first:caret]) > available {
        low_first, high_first: int = first, caret                            // the smallest start from which the caret still fits
        for low_first < high_first {
            middle: int = (low_first + high_first) / 2
            if textFieldWidth(ctx, buffer[middle:caret]) > available { low_first = middle + 1 } else { high_first = middle }
        }
        first = low_first
    }
    if mine { ctx.text_first = first }
    last: int = textFieldFit(ctx, buffer[:length^], first, available)
    if focused^ && mine && ctx.text_anchor != ctx.text_caret {
        low, high: int = textFieldRange(ctx)
        from: f32 = rect.x + 6 + textFieldWidth(ctx, buffer[first:clamp(low, first, last)])
        to: f32 = rect.x + 6 + textFieldWidth(ctx, buffer[first:clamp(high, first, last)])
        DrawRect(ctx, {from - 1, rect.y + 4, to - from + 3, rect.w - 8}, Color{150, 190, 245, 255})
    }
    DrawText(ctx, string(buffer[first:last]), {rect.x + 6, rect.y + (rect.w - GUI_TEXT_SIZE) * 0.5}, GUI_TEXT_SIZE, BLACK)
    if focused^ && int(ctx.time * 2) % 2 == 0 {
        DrawRect(ctx, {rect.x + 7 + textFieldWidth(ctx, buffer[first:caret]), rect.y + 4, 2, rect.w - 8}, BLACK)
    }
    return
}

// The part of a text field that is selected: from, to (equal when nothing is). Only the field that has the keyboard has a selection.
TextFieldSelection :: proc(ctx: ^Context, buffer: []u8) -> (from: int, to: int) {
    if ctx.text_owner != raw_data(buffer) { return 0, 0 }
    return min(ctx.text_anchor, ctx.text_caret), max(ctx.text_anchor, ctx.text_caret)
}

// The field that has the keyboard takes the caret state of `ctx`: a field that just got the focus has the caret at the end of its text
@(private = "file")
textFieldState :: proc(ctx: ^Context, self: rawptr, length: int) {
    if ctx.text_owner != self {
        ctx.text_owner = self
        ctx.text_caret, ctx.text_anchor, ctx.text_first = length, length, 0
        ctx.text_dragging = false
    }
    ctx.text_caret = min(ctx.text_caret, length)
    ctx.text_anchor = min(ctx.text_anchor, length)
}

// Letters and digits make a word, spaces separate, anything else is a word of its own kind (so "a.b" is three)
@(private = "file")
textFieldKind :: proc(character: u8) -> int {
    switch {
    case character == ' ': return 0
    case character >= '0' && character <= '9', character >= 'a' && character <= 'z', character >= 'A' && character <= 'Z', character == '_': return 1
    }
    return 2
}

// The start of the word before `from` (spaces before the caret are skipped first)
@(private = "file")
textFieldWordBefore :: proc(text: []u8, from: int) -> int {
    i: int = from
    for i > 0 && textFieldKind(text[i - 1]) == 0 { i -= 1 }
    if i > 0 {
        kind: int = textFieldKind(text[i - 1])
        for i > 0 && textFieldKind(text[i - 1]) == kind { i -= 1 }
    }
    return i
}

// The start of the next word after `from`: the rest of the word the caret is in and the spaces behind it are skipped
@(private = "file")
textFieldWordAfter :: proc(text: []u8, from: int) -> int {
    i: int = from
    if i < len(text) && textFieldKind(text[i]) != 0 {
        kind: int = textFieldKind(text[i])
        for i < len(text) && textFieldKind(text[i]) == kind { i += 1 }
    }
    for i < len(text) && textFieldKind(text[i]) == 0 { i += 1 }
    return i
}

@(private = "file")
textFieldRange :: proc(ctx: ^Context) -> (low: int, high: int) {
    return min(ctx.text_anchor, ctx.text_caret), max(ctx.text_anchor, ctx.text_caret)
}

@(private = "file")
textFieldMove :: proc(ctx: ^Context, to: int, extend: bool) {
    ctx.text_caret = to
    if !extend { ctx.text_anchor = to }
}

// Removes what is selected, true when there was something
@(private = "file")
textFieldDeleteSelection :: proc(ctx: ^Context, buffer: []u8, length: ^int) -> bool {
    low, high: int = textFieldRange(ctx)
    if low == high { return false }
    copy(buffer[low:], buffer[high:length^])
    length^ -= high - low
    ctx.text_caret, ctx.text_anchor = low, low
    return true
}

// A character at the caret, when there is room
@(private = "file")
textFieldInsert :: proc(ctx: ^Context, buffer: []u8, length: ^int, character: u8) {
    if length^ >= len(buffer) { return }
    copy(buffer[ctx.text_caret + 1:], buffer[ctx.text_caret:length^])
    buffer[ctx.text_caret] = character
    length^ += 1
    ctx.text_caret += 1
    ctx.text_anchor = ctx.text_caret
}

@(private = "file")
textFieldWidth :: proc(ctx: ^Context, text: []u8) -> f32 {
    if len(text) == 0 { return 0 }
    return MeasureText(ctx, string(text), GUI_TEXT_SIZE).x
}

// The end of the part of `text` that fits in `available` from the index `first` (binary search: a text can be long)
@(private = "file")
textFieldFit :: proc(ctx: ^Context, text: []u8, first: int, available: f32) -> int {
    low, high: int = first, len(text)
    for low < high {
        middle: int = (low + high + 1) / 2
        if textFieldWidth(ctx, text[first:middle]) <= available { low = middle } else { high = middle - 1 }
    }
    return low
}

// The index of the character boundary nearest to the x of the mouse, in the part of the text that is shown
@(private = "file")
textFieldIndexAt :: proc(ctx: ^Context, text: []u8, left: f32, available: f32, x: f32) -> int {
    first: int = ctx.text_first if ctx.text_owner == raw_data(text) else 0
    first = min(first, len(text))
    last: int = textFieldFit(ctx, text, first, available)
    best: int = first
    best_distance: f32 = abs(x - left)
    for i in first + 1 ..= last {
        distance: f32 = abs(x - (left + textFieldWidth(ctx, text[first:i])))
        if distance < best_distance { best, best_distance = i, distance }
    }
    return best
}

// Inserts the clipboard at the caret of a text field (the first line of it, printable characters only)
TextFieldPaste :: proc(ctx: ^Context, buffer: []u8, length: ^int) {
    textFieldState(ctx, raw_data(buffer), length^)
    scratch: [CLIPBOARD_LOCAL]u8
    pasted: string = ClipboardGet(ctx, scratch[:])
    for i in 0 ..< len(pasted) {
        character: u8 = pasted[i]
        if character == '\n' || character == '\r' { break }
        if character >= 32 && character < 127 { textFieldInsert(ctx, buffer, length, character) }
    }
}
