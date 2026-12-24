package widgets

import "core:strconv"
import "core:strings"
import "core:testing"
import "core:unicode"
import "core:unicode/utf8"
import tui ".."

// Validation for a group of fields. The check of a field is plain code that returns an error message, or "" when the value is fine (the
// `Check*` procedures below, your own, or `FirstError` of several). `FormFieldRow` lays a field out before it is drawn and keeps the row under
// it for the message; `FormCheck` records the check once the widget took this frame's input, and writes the message there once the user has left
// the field or tried to submit.
//
//   fields: [8]FormField
//   form: Form
//   FormInit(&form, fields[:])
//   ...
//   row, bad := FormFieldRow(&ui, &form, rows[0], &name)
//   inner := Box(&ui, row, "Name", {focused = UiFocused(&ui, &name), invalid = bad})
//   TextInput(&ui, inner, &name)
//   FormCheck(&ui, &form, &name, FirstError(CheckRequired(TextInputText(&name)), CheckLength(TextInputText(&name), 3, 20)))
//   ...
//   if Button(...) && FormSubmit(&ui, &form) { Save() }
//
// Nothing allocates: the fields live in the slice of the caller (a field that does not fit is simply not tracked: it is never reported invalid)
// and a message is kept in FORM_ERROR_MAX bytes per field (cut when longer).

FORM_ERROR_MAX :: 96

Form :: struct {
    fields: []FormField,                                 // the caller's memory, `count` of them in use
    count: int,
    tried: bool,                                         // FormSubmit was called: every error shows
    next: int,                                           // the order of the next field of this frame
    frame: u64,                                          // the frame `next` counts in
}

FormField :: struct {
    id: rawptr,
    visited: bool,                                       // it has had the focus
    touched: bool,                                       // ...and lost it again: its error shows
    failed: bool,                                        // its last check failed
    error: [FORM_ERROR_MAX]u8,                           // the message of that check
    error_length: int,
    frame: u64,                                          // the frame it was last laid out or checked in
    order: int,                                          // its place in that frame
    message: tui.Rect,                                   // the row FormFieldRow kept for the message (height 0: none)
    shown: bool,                                         // FormFieldRow reported it invalid this frame
    label: string,                                       // the caller's name of the field (what `UiAccess` calls it)
    field: tui.Rect,                                     // what FormFieldRow returned: the things listed inside it get the label
    access_from: int,                                    // `ui.access_count` when FormFieldRow was called
}

FormInit :: proc(form: ^Form, fields: []FormField) {
    form^ = {fields = fields}
}

// Lays out the field `id` (its state pointer) before it is drawn: the last row of `area` is kept for its message, the rest is returned.
// `invalid`: its last check failed and the message shows, so draw it as invalid.
FormFieldRow :: proc(ui: ^Ui, form: ^Form, area: tui.Rect, id: rawptr, label: string = "") -> (field: tui.Rect, invalid: bool) {
    entry: ^FormField = FormEntry(ui, form, id)
    if entry == nil {
        return area, false
    }
    field = area
    entry.message = {}
    if area.height >= 2 {
        entry.message, field = tui.TuiRectCutBottom(area, 1)
    }
    // With a `label`, what the field's widget lists (a text field, a checkbox, a select) between here and `FormCheck` is named by it.
    entry.label, entry.field, entry.access_from = label, field, ui.access_count
    entry.shown = FormShows(form, entry)
    return field, entry.shown
}

// Records the check of the field `id` after its widget took this frame's input: `error` is the message, "" when the value is fine. Writes the
// message in the row `FormFieldRow` kept, in theme.error, if it shows (the field had the focus and lost it, or `FormSubmit` was called).
FormCheck :: proc(ui: ^Ui, form: ^Form, id: rawptr, error: string) {
    entry: ^FormField = FormEntry(ui, form, id)
    if entry == nil {
        return
    }
    entry.failed = error != ""
    entry.error_length = min(len(error), FORM_ERROR_MAX)
    copy(entry.error[:], error[:entry.error_length])
    shows: bool = FormShows(form, entry)
    if entry.label != "" {
        for &node in ui.access[min(entry.access_from, ui.access_count):ui.access_count] {
            if node.role != .TEXT && node.role != .OTHER && node.name != entry.label && FormInside(entry.field, node.rect) {
                node.name = entry.label
                break
            }
        }
    }
    if shows && entry.message.height > 0 {
        UiAccess(ui, {role = .TEXT, name = string(entry.error[:entry.error_length]), rect = entry.message})
        TextDraw(ui.t, entry.message.x, entry.message.y, string(entry.error[:entry.error_length]), ui.theme.error, entry.message.width)
    }
    // The field was drawn by what was known before this edit: one more frame shows it as it is now.
    if shows != entry.shown {
        ui.animating = true
    }
}

// Tries to submit: from now on every error shows. True when every field checked this frame or the last one is valid; otherwise the first
// invalid one (in the order they are laid out) gets the focus and the result is false.
FormSubmit :: proc(ui: ^Ui, form: ^Form) -> bool {
    form.tried = true
    first: ^FormField = FormFirstFailed(ui, form)
    if first == nil {
        return true
    }
    UiFocus(ui, first.id)
    ui.animating = true                                  // the errors show from the next frame
    return false
}

// The first error of the latest checks and the state pointer of its field, or "" when the form is valid.
FormError :: proc(ui: ^Ui, form: ^Form) -> (id: rawptr, error: string) {
    best: ^FormField = FormFirstFailed(ui, form)
    if best == nil {
        return nil, ""
    }
    return best.id, string(best.error[:best.error_length])
}

// Hides every error again, as before the first visit (after saving, say).
FormReset :: proc(form: ^Form) {
    form.tried = false
    for &field in form.fields[:form.count] {
        field.visited, field.touched = false, false
    }
}

@(private)
FormFirstFailed :: proc(ui: ^Ui, form: ^Form) -> ^FormField {
    best: ^FormField
    for &field in form.fields[:form.count] {
        if !field.failed || field.frame + 1 < ui.frame {
            continue
        }
        if best == nil || field.frame > best.frame || (field.frame == best.frame && field.order < best.order) {
            best = &field
        }
    }
    return best
}

// The entry of the field, added the first time it is seen (nil when the form is full); tracks its focus.
@(private)
FormEntry :: proc(ui: ^Ui, form: ^Form, id: rawptr) -> ^FormField {
    if form.frame != ui.frame {
        form.frame = ui.frame
        form.next = 0
    }
    entry: ^FormField
    for &field in form.fields[:form.count] {
        if field.id == id {
            entry = &field
        }
    }
    if entry == nil {
        if form.count >= len(form.fields) {
            return nil
        }
        form.fields[form.count] = {id = id}
        entry = &form.fields[form.count]
        form.count += 1
    }
    if entry.frame != ui.frame {
        entry.frame = ui.frame
        entry.order = form.next
        form.next += 1
    }
    if UiFocused(ui, id) {
        entry.visited = true
    } else if entry.visited {
        entry.touched = true
    }
    return entry
}

@(private)
FormInside :: proc(outer: tui.Rect, inner: tui.Rect) -> bool {
    return inner.x >= outer.x && inner.y >= outer.y && inner.x + inner.width <= outer.x + outer.width && inner.y + inner.height <= outer.y + outer.height
}

@(private)
FormShows :: proc(form: ^Form, entry: ^FormField) -> bool {
    return entry.failed && (form.tried || entry.touched)
}

// ---- checks ------------------------------------------------------------------------------------------------------------------------------------------------------

// Each returns "" when the value is fine, else a message. The ones with a number in their default message format it into `into` (a few dozen
// bytes do); without it, or when it is too small, they use a message without the numbers. A check of your own is any code that does the same;
// `Check` turns a condition into one and `FirstError` chains them.

// Fails when `s` is empty or only blanks.
CheckRequired :: proc(s: string, message: string = "Required") -> string {
    return "" if strings.trim_space(s) != "" else message
}

// Fails unless `s` has between `min_length` and `max_length` characters (graphemes); `max_length` <= 0 means no upper limit.
CheckLength :: proc(s: string, min_length: int, max_length: int = 0, message: string = "", into: []u8 = nil) -> string {
    count: int
    rest: string = s
    for len(rest) > 0 {
        bytes, _ := TextCluster(rest)
        rest = rest[max(bytes, 1):]
        count += 1
    }
    if count >= min_length && (max_length <= 0 || count <= max_length) {
        return ""
    }
    if message != "" {
        return message
    }
    wanted: string
    switch {
    case max_length <= 0:
        wanted = FormMessage(into, "At least ", min_length, " characters")
    case min_length <= 0:
        wanted = FormMessage(into, "At most ", max_length, " characters")
    case min_length == max_length:
        wanted = FormMessage(into, "Exactly ", min_length, " characters")
    case:
        wanted = FormMessage(into, "", min_length, " to ", max_length, " characters")
    }
    if wanted != "" {
        return wanted
    }
    return "Too short" if count < min_length else "Too long"
}

// Fails unless lo <= value <= hi (for a slider or a parsed field).
CheckRange :: proc(value: f64, lo: f64, hi: f64, message: string = "", into: []u8 = nil) -> string {
    if value >= lo && value <= hi {
        return ""
    }
    if message != "" {
        return message
    }
    wanted: string = FormMessage(into, "Between ", lo, " and ", hi)
    return wanted if wanted != "" else "Out of range"
}

// Fails unless `s` (blanks around it are fine) is a number between lo and hi. An empty `s` passes: pair it with `CheckRequired`.
CheckNumber :: proc(s: string, lo: f64, hi: f64, message: string = "", into: []u8 = nil) -> string {
    text: string = strings.trim_space(s)
    if text == "" {
        return ""
    }
    value, ok := strconv.parse_f64(text)
    if !ok {
        return message if message != "" else "Not a number"
    }
    return CheckRange(value, lo, hi, message, into)
}

// Fails unless the whole of `s` fits `pattern`. A pattern is characters that stand for themselves, with `?` for any one character, `*` for any
// run of them (also none), `#` for one digit and `@` for one letter ("##-##" a code, "*@*" a text with a letter in it). An empty `s` passes: pair
// it with `CheckRequired`. (There is no regular expression here: those allocate.)
CheckPattern :: proc(s: string, pattern: string, message: string = "Invalid format") -> string {
    if s == "" {
        return ""
    }
    return "" if FormGlob(s, pattern) else message
}

// Fails while a select is on its `placeholder` item (a first item "Choose…"); pass -1 when every item is a real choice.
CheckSelected :: proc(state: ^SelectState, placeholder: int = 0, message: string = "Choose one") -> string {
    return message if state.selected == placeholder else ""
}

// "" when `ok`, else `message`: `Check(age >= 18, "Too young")`.
Check :: proc(ok: bool, message: string) -> string {
    return "" if ok else message
}

// The first message that is not "": several checks on one field.
FirstError :: proc(errors: ..string) -> string {
    for error in errors {
        if error != "" {
            return error
        }
    }
    return ""
}

// Writes the parts (strings, ints, floats) into `into`; "" when it does not fit (or there is no buffer).
@(private)
FormMessage :: proc(into: []u8, parts: ..any) -> string {
    length: int
    number: [32]u8
    for part in parts {
        text: string
        switch value in part {
        case string:
            text = value
        case int:
            text = strconv.write_int(number[:], i64(value), 10)
        case f64:
            text = strconv.write_float(number[:], value, 'g', -1, 64)
            if len(text) > 0 && text[0] == '+' {
                text = text[1:]                          // the sign of a positive number is not wanted in a message
            }
        }
        if length + len(text) > len(into) {
            return ""
        }
        copy(into[length:], text)
        length += len(text)
    }
    return string(into[:length])
}

@(private)
FormGlob :: proc(text: string, pattern: string) -> bool {
    t: int
    p: int
    star: int = -1
    star_text: int
    for t < len(text) {
        character, size := utf8.decode_rune_in_string(text[t:])
        if p < len(pattern) {
            wanted, wanted_size := utf8.decode_rune_in_string(pattern[p:])
            switch {
            case wanted == '*':
                star, star_text = p, t
                p += wanted_size
                continue
            case wanted == '?', wanted == '#' && unicode.is_digit(character), wanted == '@' && unicode.is_letter(character),
                 wanted == character && wanted != '#' && wanted != '@':
                t += size
                p += wanted_size
                continue
            }
        }
        if star < 0 {
            return false
        }
        _, star_size := utf8.decode_rune_in_string(text[star_text:])
        star_text += star_size                           // the star takes one more character
        t = star_text
        p = star + 1
    }
    for p < len(pattern) && pattern[p] == '*' {
        p += 1
    }
    return p == len(pattern)
}

@(test)
FormChecksTest :: proc(t: ^testing.T) {
    scratch: [48]u8
    testing.expect_value(t, CheckRequired("  x "), "")
    testing.expect_value(t, CheckRequired("   "), "Required")
    testing.expect_value(t, CheckRequired("", "Name needed"), "Name needed")

    testing.expect_value(t, CheckLength("abc", 3), "")
    testing.expect_value(t, CheckLength("ab", 3, 0, "", scratch[:]), "At least 3 characters")
    testing.expect_value(t, CheckLength("abcd", 0, 3, "", scratch[:]), "At most 3 characters")
    testing.expect_value(t, CheckLength("abcd", 2, 3, "", scratch[:]), "2 to 3 characters")
    testing.expect_value(t, CheckLength("abc", 2, 2, "", scratch[:]), "Exactly 2 characters")
    testing.expect_value(t, CheckLength("ab", 3), "Too short")                 // no buffer: no numbers
    testing.expect_value(t, CheckLength("abcd", 0, 3, "", scratch[:4]), "Too long")
    testing.expect_value(t, CheckLength("ab", 3, 0, "Short!"), "Short!")
    testing.expect_value(t, CheckLength("日本語", 3, 3), "")                    // characters, not bytes
    testing.expect_value(t, CheckLength("é", 1, 1), "")                  // a grapheme

    testing.expect_value(t, CheckRange(5, 1, 10), "")
    testing.expect_value(t, CheckRange(11, 1, 10, "", scratch[:]), "Between 1 and 10")
    testing.expect_value(t, CheckRange(0.5, 1, 10), "Out of range")
    testing.expect_value(t, CheckNumber("", 1, 10), "")
    testing.expect_value(t, CheckNumber(" 4.5 ", 1, 10), "")
    testing.expect_value(t, CheckNumber("abc", 1, 10), "Not a number")
    testing.expect_value(t, CheckNumber("11", 1, 10, "", scratch[:]), "Between 1 and 10")

    testing.expect_value(t, CheckPattern("2026-12", "####-##"), "")
    testing.expect_value(t, CheckPattern("2026-1x", "####-##"), "Invalid format")
    testing.expect_value(t, CheckPattern("2026-123", "####-##"), "Invalid format")
    testing.expect_value(t, CheckPattern("", "####"), "")
    testing.expect_value(t, CheckPattern("a@b.c", "*@*", "No letter"), "")   // `@` stands for a letter: the 'a'
    testing.expect_value(t, CheckPattern("123", "*@*", "No letter"), "No letter")
    testing.expect_value(t, CheckPattern("report.txt", "*.txt"), "")
    testing.expect_value(t, CheckPattern("report.txt.bak", "*.txt"), "Invalid format")
    testing.expect_value(t, CheckPattern("aXb", "a?b"), "")
    testing.expect_value(t, CheckPattern("日本", "??"), "")
    testing.expect_value(t, CheckPattern("abc", "*"), "")
    testing.expect_value(t, CheckPattern("abab", "*ab"), "")
    testing.expect_value(t, CheckPattern("abc", "abcd"), "Invalid format")

    state: SelectState
    testing.expect_value(t, CheckSelected(&state), "Choose one")
    state.selected = 1
    testing.expect_value(t, CheckSelected(&state), "")
    state.selected = 0
    testing.expect_value(t, CheckSelected(&state, -1), "")
    testing.expect_value(t, Check(true, "no"), "")
    testing.expect_value(t, Check(false, "Too young"), "Too young")
    testing.expect_value(t, FirstError("", "", "third", "fourth"), "third")
    testing.expect_value(t, FirstError(), "")
}

@(test)
FormScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        form: Form,
        fields: [4]FormField,
        name: TextInputState,
        name_buffer: [16]u8,
        city: SelectState,
        cities: []string,
        submit: ButtonState,
        submitted: int,
        refused: int,
    }
    program: ^Program = new(Program)
    defer free(program)
    FormInit(&program.form, program.fields[:])
    TextInputInit(&program.name, program.name_buffer[:])
    program.cities = {"Baku", "Ganja"}

    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        row, bad := FormFieldRow(ui, &program.form, {0, 0, 20, 2}, &program.name, "Name")
        TextInput(ui, row, &program.name, {invalid = bad})
        FormCheck(ui, &program.form, &program.name, CheckRequired(TextInputText(&program.name)))
        row, _ = FormFieldRow(ui, &program.form, {0, 3, 20, 2}, &program.city, "City")
        Select(ui, row, program.cities, &program.city)
        FormCheck(ui, &program.form, &program.city, "")
        if Button(ui, {0, 6, 10, 1}, "Submit", &program.submit) {
            if FormSubmit(ui, &program.form) {
                program.submitted += 1
            } else {
                program.refused += 1
            }
        }
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 10)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            return ThingShown(c, .TEXT_FIELD, "Name") && ThingShown(c, .COMBO_BOX, "City") && !ThingShown(c, .TEXT, "Required")
        }, "the fields are listed by their labels, no error yet"),
        ClickOn(.BUTTON, "Submit"),
        Wait(3),
        Expect(proc(c: ^ScriptContext) -> bool {
            program: ^Program = cast(^Program)c.data
            return program.refused == 1 && program.submitted == 0 && ThingShown(c, .TEXT, "Required") && TextShown(c, 0, "Required") && IsFocused(c, .TEXT_FIELD, "Name")
        }, "a submit with an empty name shows the error and focuses the field"),
        Type("Ada"),
        ClickOn(.BUTTON, "Submit"),
        Wait(3),
        Expect(proc(c: ^ScriptContext) -> bool {
            program: ^Program = cast(^Program)c.data
            node, _ := UiAccessFind(c.ui, .TEXT_FIELD, "Name")
            return program.submitted == 1 && node.text == "Ada" && !ThingShown(c, .TEXT, "Required")
        }, "a valid form submits"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
}

@(test)
FormTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 10)
    defer UiRigDestroy(rig)

    name_buffer: [16]u8
    age_buffer: [16]u8
    name: TextInputState
    age: TextInputState
    TextInputInit(&name, name_buffer[:])
    TextInputInit(&age, age_buffer[:])
    storage: [4]FormField
    form: Form
    FormInit(&form, storage[:])
    scratch: [48]u8

    frame :: proc(rig: ^UiRig, form: ^Form, name: ^TextInputState, age: ^TextInputState, scratch: []u8, submit: bool = false) -> bool {
        UiRigBegin(rig)
        row, bad := FormFieldRow(&rig.ui, form, {0, 0, 20, 2}, name)
        TextInput(&rig.ui, row, name, {invalid = bad})
        FormCheck(&rig.ui, form, name, CheckRequired(TextInputText(name)))
        row, bad = FormFieldRow(&rig.ui, form, {0, 3, 20, 2}, age)
        TextInput(&rig.ui, row, age, {invalid = bad})
        FormCheck(&rig.ui, form, age, CheckNumber(TextInputText(age), 1, 120, into = scratch))
        ok: bool = !submit || FormSubmit(&rig.ui, form)
        UiRigEnd(rig)
        return ok
    }

    // fresh: both fields are invalid (name is empty) but nothing shows, the field takes the whole of its area less the message row
    UiFocus(&rig.ui, &name)
    frame(rig, &form, &name, &age, scratch[:])
    testing.expect_value(t, UiRigRow(rig, 1), "")
    testing.expect_value(t, form.count, 2)
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.fg.kind, tui.ColorKind.DEFAULT)

    // leaving the empty name shows its message under it, and draws it invalid
    UiFocus(&rig.ui, &age)
    frame(rig, &form, &name, &age, scratch[:])
    testing.expect_value(t, UiRigRow(rig, 1), "Required")
    testing.expect_value(t, UiRigCell(rig, 0, 1).style.fg, tui.COLOR_RED)
    testing.expect(t, form.fields[0].touched)

    // typing in the age: no message while it has the focus; leaving it with a bad value shows one
    UiRigType(rig, "200")
    frame(rig, &form, &name, &age, scratch[:])
    testing.expect_value(t, UiRigRow(rig, 4), "")
    UiFocus(&rig.ui, &name)
    UiRigType(rig, "Ada")
    frame(rig, &form, &name, &age, scratch[:])
    testing.expect_value(t, UiRigRow(rig, 4), "Between 1 and 120")
    testing.expect_value(t, UiRigRow(rig, 1), "")             // the name is fine now
    id, error := FormError(&rig.ui, &form)
    testing.expect(t, id == rawptr(&age))
    testing.expect_value(t, error, "Between 1 and 120")

    // submit fails and focuses the invalid field; fixing it lets the next one through
    testing.expect(t, !frame(rig, &form, &name, &age, scratch[:], true))
    testing.expect(t, UiFocused(&rig.ui, &age))
    testing.expect(t, rig.ui.animating)
    TextInputSet(&age, "42")
    testing.expect(t, frame(rig, &form, &name, &age, scratch[:], true))
    testing.expect_value(t, UiRigRow(rig, 4), "")
    _, error = FormError(&rig.ui, &form)
    testing.expect_value(t, error, "")

    // a reset hides what was shown; Submit shows everything at once
    TextInputSet(&name, "")
    frame(rig, &form, &name, &age, scratch[:])
    FormReset(&form)
    frame(rig, &form, &name, &age, scratch[:])
    testing.expect_value(t, UiRigRow(rig, 1), "")
    frame(rig, &form, &name, &age, scratch[:], true)
    frame(rig, &form, &name, &age, scratch[:])
    testing.expect_value(t, UiRigRow(rig, 1), "Required")
    testing.expect(t, UiFocused(&rig.ui, &name))

    // a form that is full leaves the extra field alone; an area of one row has no message row
    tiny: [1]FormField
    small: Form
    FormInit(&small, tiny[:])
    UiRigBegin(rig)
    first, _ := FormFieldRow(&rig.ui, &small, {0, 0, 10, 1}, &name)
    testing.expect_value(t, first, tui.Rect{0, 0, 10, 1})
    extra, bad := FormFieldRow(&rig.ui, &small, {0, 2, 10, 3}, &age)
    testing.expect_value(t, extra, tui.Rect{0, 2, 10, 3})
    testing.expect(t, !bad)
    FormCheck(&rig.ui, &small, &age, "ignored")
    testing.expect_value(t, small.count, 1)
    UiRigEnd(rig)
}
