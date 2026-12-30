#+build !js

package ui_rich

import "core:testing"
import ui "../.."

@(private = "file")
measure :: proc(ctx: ^ui.Context, text: string, font_size: f32) -> ui.Vec2 {
    return {f32(len(text)) * font_size * 0.5, font_size}
}

@(private = "file")
Test :: struct {
    storage: ui.Storage(128, 256, 64, 2048),
    ctx: ui.Context,
    style: ui.Style,
    clicks: int,
    field: [32]u8,
    field_length: int,
}

@(private = "file")
frame :: proc(test: ^Test, input: ui.Input) {
    ui.UiBegin(&test.ctx, input, 1.0 / 60, {1000, 700}, &test.style)
    if ui.UiWindow(&test.ctx, "window", {0, 0}, {ui.Fixed(700), {}}) {
        ui.UiLabel(&test.ctx, "outside text")
        if ui.UiTagged(&test.ctx, ui.TEXT_SELECTABLE) {
            ui.UiLabel(&test.ctx, "hello world")
            ui.UiLabel(&test.ctx, "second line here")
            UiRichText(&test.ctx, "rich", "plain **bold** end")
            // a paragraph that takes three lines: 12 letters fit
            ui.ElementOpen(&test.ctx, {layout = {size = {ui.Fixed(ui.DEFAULT_METRICS.font_size * 6), ui.Fit()}, direction = .TOP_TO_BOTTOM}})
            UiRichText(&test.ctx, "narrow", "one two **three four** five six")
            ui.ElementClose(&test.ctx)
            ui.ElementOpen(&test.ctx, {layout = {size = {ui.Fixed(ui.DEFAULT_METRICS.font_size * 4), ui.Fit()}}})
            ui.UiLabel(&test.ctx, "aaaa bbbb cccc##wrapped", .WORDS)
            ui.ElementClose(&test.ctx)
        }
        if ui.UiButton(&test.ctx, "Button") { test.clicks += 1 }
        ui.UiTextField(&test.ctx, "field", test.field[:], &test.field_length, {ui.Fixed(200), {}})
    }
    ui.UiEnd(&test.ctx)
}

// The place of a letter of a drawn text on the screen: a little after the start of the letter `offset`
@(private = "file")
letter :: proc(test: ^Test, text: string, offset: int) -> ui.Vec2 {
    for command in ui.UiCommands(&test.ctx) {
        info: ui.DrawInfo = command.info
        if command.kind == .DRAW && info.kind == .LABEL && info.text == text {
            return {info.rect.x + f32(offset) * ui.DEFAULT_METRICS.font_size * 0.5 + 1, info.rect.y + info.rect.w * 0.5}
        }
    }
    return {-1, -1}
}

@(private = "file")
drag :: proc(test: ^Test, from: ui.Vec2, to: ui.Vec2) {
    frame(test, {mouse_position = from})
    frame(test, {mouse_position = from, mouse_down = true, mouse_pressed = true})
    frame(test, {mouse_position = to, mouse_down = true})
    frame(test, {mouse_position = to, mouse_down = true})
    frame(test, {mouse_position = to, mouse_released = true})
    frame(test, {mouse_position = {-100, -100}})
}

@(private = "file")
selections :: proc(test: ^Test) -> (count: int, first: ui.Rect) {
    for command in ui.UiCommands(&test.ctx) {
        if command.kind != .DRAW || command.info.kind != .TEXT_SELECTION { continue }
        if count == 0 { first = command.info.rect }
        count += 1
    }
    return
}

@(test)
test_text_is_selected_over_lines_and_texts_and_copied :: proc(t: ^testing.T) {
    test: ^Test = new(Test)
    defer free(test)
    test.style = {metrics = ui.DEFAULT_METRICS}
    ui.UiInit(&test.ctx, &test.storage, measure)
    away: ui.Input = {mouse_position = {-100, -100}}
    for _ in 0 ..< 3 { frame(test, away) }
    text, whole := ui.UiTextSelected(&test.ctx)
    testing.expect(t, text == "" && whole)
    count, _ := selections(test)
    testing.expect_value(t, count, 0)

    // from inside of one text to inside of the next: the rest of the first, a new line, the start of the second
    drag(test, letter(test, "hello world", 3), letter(test, "second line here", 6))
    text, whole = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "lo world\nsecond")
    testing.expect(t, whole)
    first: ui.Rect
    count, first = selections(test)
    testing.expect_value(t, count, 2)
    hello: ui.Vec2 = letter(test, "hello world", 3)
    testing.expect_value(t, first.x, hello.x - 1)
    testing.expect_value(t, first.z, ui.DEFAULT_METRICS.font_size * 4)        // eight letters
    // the copy action puts it on the clipboard
    frame(test, {mouse_position = {-100, -100}, actions = {.COPY}})
    testing.expect_value(t, string(test.ctx.clipboard.local[:test.ctx.clipboard.local_length]), "lo world\nsecond")

    // backwards is the same selection
    drag(test, letter(test, "second line here", 6), letter(test, "hello world", 3))
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "lo world\nsecond")

    // the runs of a paragraph stand in one row: no new line between them
    drag(test, letter(test, "plain ", 2), letter(test, " end", 2))
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "ain bold e")
    count, _ = selections(test)
    testing.expect_value(t, count, 3)

    // a wrapped text: the lines of one text are copied as the text is, with the space the wrap took
    drag(test, letter(test, "aaaa", 2), letter(test, "cccc", 2))
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "aa bbbb cc")
    count, _ = selections(test)
    testing.expect_value(t, count, 3)

    // the lines of a paragraph are one text: a space where the line was broken, not a new line
    drag(test, letter(test, "one two", 4), letter(test, "five six", 4))
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "two three four five")

    // a press and no drag: nothing is selected, nothing is drawn
    drag(test, letter(test, "hello world", 3), letter(test, "hello world", 3))
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "")
    count, _ = selections(test)
    testing.expect_value(t, count, 0)

    // a drag that ends below the texts: up to the end of the last one
    drag(test, letter(test, "second line here", 7), letter(test, "cccc", 4) + {300, 300})
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "line here\nplain bold end\none two three four five six\naaaa bbbb cccc")
}

@(test)
test_a_selection_is_let_go_and_leaves_widgets_alone :: proc(t: ^testing.T) {
    test: ^Test = new(Test)
    defer free(test)
    test.style = {metrics = ui.DEFAULT_METRICS}
    ui.UiInit(&test.ctx, &test.storage, measure)
    away: ui.Input = {mouse_position = {-100, -100}}
    for _ in 0 ..< 3 { frame(test, away) }
    select :: proc(test: ^Test) -> string {
        // some time since the press before: a press at the same place right after another is a double click
        for _ in 0 ..< 40 { frame(test, {mouse_position = {-100, -100}}) }
        drag(test, letter(test, "hello world", 0), letter(test, "hello world", 5))
        text, _ := ui.UiTextSelected(&test.ctx)
        return text
    }
    testing.expect_value(t, select(test), "hello")
    // a text that is not inside of the tag: a drag on it selects nothing and lets the selection go
    drag(test, letter(test, "outside text", 1), letter(test, "outside text", 6))
    text, _ := ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "")
    // the cancel action lets it go
    testing.expect_value(t, select(test), "hello")
    frame(test, {mouse_position = {-100, -100}, actions = {.CANCEL}})
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "")
    // the program lets it go
    testing.expect_value(t, select(test), "hello")
    ui.UiTextSelectionClear(&test.ctx)
    frame(test, away)
    count, _ := selections(test)
    testing.expect_value(t, count, 0)
    // a press on a button is the button's: it clicks, and a selection that was there is gone
    testing.expect_value(t, select(test), "hello")
    rect, _ := ui.UiElementRect(&test.ctx, ui.UiIdPath("window", "Button"))
    point: ui.Vec2 = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
    frame(test, {mouse_position = point})
    frame(test, {mouse_position = point, mouse_down = true, mouse_pressed = true})
    frame(test, {mouse_position = point, mouse_released = true})
    frame(test, away)
    testing.expect_value(t, test.clicks, 1)
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "")
    // a text field that is edited keeps the copy action: the clipboard gets its selection, not the one of the texts
    testing.expect_value(t, select(test), "hello")
    test.field_length = copy(test.field[:], "field text")
    ui.UiFocus(&test.ctx, ui.UiIdPath("window", "field"))
    frame(test, away)
    frame(test, {mouse_position = {-100, -100}, actions = {.SELECT_ALL}})
    frame(test, {mouse_position = {-100, -100}, actions = {.COPY}})
    testing.expect_value(t, string(test.ctx.clipboard.local[:test.ctx.clipboard.local_length]), "field text")
    testing.expect_value(t, ui.UiProblems(&test.ctx), ui.Problems{})
}

@(test)
test_a_double_click_selects_a_word_and_a_third_the_text :: proc(t: ^testing.T) {
    test: ^Test = new(Test)
    defer free(test)
    test.style = {metrics = ui.DEFAULT_METRICS}
    ui.UiInit(&test.ctx, &test.storage, measure)
    for _ in 0 ..< 3 { frame(test, {mouse_position = {-100, -100}}) }
    click :: proc(test: ^Test, point: ui.Vec2) {
        frame(test, {mouse_position = point, mouse_down = true, mouse_pressed = true})
        frame(test, {mouse_position = point, mouse_released = true})
        frame(test, {mouse_position = point})
    }
    point: ui.Vec2 = letter(test, "second line here", 9)                   // in "line"
    click(test, point)
    text, _ := ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "")
    click(test, point)
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "line")
    click(test, point)
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "second line here")
    // the pointer moves with the button up: the selection of the word stays
    frame(test, {mouse_position = point + {40, 0}})
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "second line here")
    // two clicks with a long time between them are two clicks
    for _ in 0 ..< 60 { frame(test, {mouse_position = {-100, -100}}) }
    click(test, point)
    for _ in 0 ..< 60 { frame(test, {mouse_position = point}) }
    click(test, point)
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "")
    // two clicks at two places are two clicks
    for _ in 0 ..< 60 { frame(test, {mouse_position = {-100, -100}}) }
    click(test, point)
    click(test, letter(test, "second line here", 2))
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "")
    // a word of a run of a paragraph, and with a third click the paragraph: all of its runs
    for _ in 0 ..< 60 { frame(test, {mouse_position = {-100, -100}}) }
    bold: ui.Vec2 = letter(test, "bold", 2)
    click(test, bold)
    click(test, bold)
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "bold")
    click(test, bold)
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "plain bold end")
    // a paragraph of three lines: all of its lines, from a click in the middle one, and nothing of the texts around it
    for _ in 0 ..< 60 { frame(test, {mouse_position = {-100, -100}}) }
    middle: ui.Vec2 = letter(test, "three four", 7)
    click(test, middle)
    click(test, middle)
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "four")
    click(test, middle)
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "one two three four five six")
}

@(test)
test_a_selection_is_extended_with_shift_and_takes_everything_with_select_all :: proc(t: ^testing.T) {
    test: ^Test = new(Test)
    defer free(test)
    test.style = {metrics = ui.DEFAULT_METRICS}
    ui.UiInit(&test.ctx, &test.storage, measure)
    away: ui.Input = {mouse_position = {-100, -100}}
    for _ in 0 ..< 3 { frame(test, away) }
    drag(test, letter(test, "hello world", 0), letter(test, "hello world", 5))
    text, _ := ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "hello")
    // Shift and a click further on: from the start of the selection to there
    for _ in 0 ..< 40 { frame(test, away) }
    point: ui.Vec2 = letter(test, "second line here", 6)
    frame(test, {mouse_position = point, modifiers = {.SHIFT}})
    frame(test, {mouse_position = point, mouse_down = true, mouse_pressed = true, modifiers = {.SHIFT}})
    frame(test, {mouse_position = point, mouse_released = true, modifiers = {.SHIFT}})
    frame(test, away)
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "hello world\nsecond")
    // select all while a part is selected: every selectable text, and not the one outside of the tag
    frame(test, {mouse_position = {-100, -100}, actions = {.SELECT_ALL}})
    frame(test, away)
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "hello world\nsecond line here\nplain bold end\none two three four five six\naaaa bbbb cccc")
    frame(test, {mouse_position = {-100, -100}, actions = {.COPY}})
    testing.expect_value(t, test.ctx.clipboard.local_length, len(text))
    // nothing selected and the pointer somewhere else: select all is not for the texts
    frame(test, {mouse_position = {-100, -100}, actions = {.CANCEL}})
    frame(test, {mouse_position = {-100, -100}, actions = {.SELECT_ALL}})
    frame(test, away)
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "")
    // the pointer over a text: it is
    over: ui.Vec2 = letter(test, "hello world", 2)
    frame(test, {mouse_position = over})
    frame(test, {mouse_position = over, actions = {.SELECT_ALL}})
    frame(test, {mouse_position = over})
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect(t, len(text) > 60)
    // a text field that is edited keeps select all for itself
    frame(test, {mouse_position = {-100, -100}, actions = {.CANCEL}})
    test.field_length = copy(test.field[:], "field")
    ui.UiFocus(&test.ctx, ui.UiIdPath("window", "field"))
    frame(test, {mouse_position = over})
    frame(test, {mouse_position = over, actions = {.SELECT_ALL}})
    frame(test, {mouse_position = over})
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "")
}

@(test)
test_the_end_of_a_selection_moves_with_shift_and_the_arrows :: proc(t: ^testing.T) {
    test: ^Test = new(Test)
    defer free(test)
    test.style = {metrics = ui.DEFAULT_METRICS}
    ui.UiInit(&test.ctx, &test.storage, measure)
    away: ui.Input = {mouse_position = {-100, -100}}
    for _ in 0 ..< 3 { frame(test, away) }
    key :: proc(test: ^Test, action: ui.Action, shift: bool = true) -> string {
        frame(test, {mouse_position = {-100, -100}, actions = {action}, modifiers = {.SHIFT} if shift else {}})
        frame(test, {mouse_position = {-100, -100}})
        text, _ := ui.UiTextSelected(&test.ctx)
        return text
    }
    // "lo" of hello is selected: the end is after the o
    drag(test, letter(test, "hello world", 3), letter(test, "hello world", 5))
    text, _ := ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "lo")
    testing.expect_value(t, key(test, .RIGHT), "lo ")
    testing.expect_value(t, key(test, .RIGHT), "lo w")
    testing.expect_value(t, key(test, .LEFT), "lo ")
    // without Shift an arrow is not for the selection
    testing.expect_value(t, key(test, .RIGHT, false), "lo ")
    // the end of the line, then on: into the next text, over the new line between them, and back
    testing.expect_value(t, key(test, .END), "lo world")
    testing.expect_value(t, key(test, .RIGHT), "lo world\ns")
    testing.expect_value(t, key(test, .LEFT), "lo world")
    // down: the line below, at the same place sideways (10 letters in), and up again
    testing.expect_value(t, key(test, .LEFT), "lo worl")
    testing.expect_value(t, key(test, .DOWN), "lo world\nsecond lin")
    testing.expect_value(t, key(test, .UP), "lo worl")
    // the end goes before the start: the selection turns around
    testing.expect_value(t, key(test, .HOME), "hel")
    testing.expect_value(t, key(test, .LEFT), "hel")                // nothing before the first text
    testing.expect_value(t, key(test, .UP), "hel")
    // through the runs of a paragraph: a step from one run into the next is one letter, not a stop at the border
    drag(test, letter(test, "plain ", 4), letter(test, "plain ", 5))
    text, _ = ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, text, "n")
    testing.expect_value(t, key(test, .RIGHT), "n ")
    testing.expect_value(t, key(test, .RIGHT), "n b")
    testing.expect_value(t, key(test, .RIGHT), "n bo")
    testing.expect_value(t, key(test, .LEFT), "n b")
    testing.expect_value(t, key(test, .LEFT), "n ")
    // down from the paragraph of one line into the paragraph of three lines, and through its lines
    testing.expect_value(t, key(test, .DOWN), "n bold end\none tw")
    testing.expect_value(t, key(test, .DOWN), "n bold end\none two three ")
    testing.expect_value(t, key(test, .END), "n bold end\none two three four")
    // the arrows with Shift did not move the focus, and a text field that is edited keeps them
    testing.expect_value(t, ui.UiFocused(&test.ctx), ui.Id(0))
    test.field_length = copy(test.field[:], "field")
    ui.UiFocus(&test.ctx, ui.UiIdPath("window", "field"))
    frame(test, away)
    before, _ := ui.UiTextSelected(&test.ctx)
    testing.expect_value(t, key(test, .RIGHT), before)
    testing.expect_value(t, ui.UiProblems(&test.ctx), ui.Problems{})
}

@(test)
test_a_drag_after_a_double_click_selects_by_words :: proc(t: ^testing.T) {
    test: ^Test = new(Test)
    defer free(test)
    test.style = {metrics = ui.DEFAULT_METRICS}
    ui.UiInit(&test.ctx, &test.storage, measure)
    away: ui.Input = {mouse_position = {-100, -100}}
    for _ in 0 ..< 3 { frame(test, away) }
    selected :: proc(test: ^Test) -> string {
        text, _ := ui.UiTextSelected(&test.ctx)
        return text
    }
    // a click, a second press held and moved, the button let go
    double_drag :: proc(test: ^Test, from: ui.Vec2, to: ui.Vec2, steps: int = 3) {
        for _ in 0 ..< 40 { frame(test, {mouse_position = {-100, -100}}) }
        frame(test, {mouse_position = from})
        frame(test, {mouse_position = from, mouse_down = true, mouse_pressed = true})
        frame(test, {mouse_position = from, mouse_released = true})
        frame(test, {mouse_position = from, mouse_down = true, mouse_pressed = true})
        for step in 1 ..= steps { frame(test, {mouse_position = from + (to - from) * (f32(step) / f32(steps)), mouse_down = true}) }
        frame(test, {mouse_position = to, mouse_released = true})
        frame(test, {mouse_position = {-100, -100}})
    }
    // the word of the double click, held still: that word
    in_line: ui.Vec2 = letter(test, "second line here", 9)
    double_drag(test, in_line, in_line)
    testing.expect_value(t, selected(test), "line")
    // dragged forward into the next word: both, whole, also when the pointer is only in the middle of it
    double_drag(test, in_line, letter(test, "second line here", 14))
    testing.expect_value(t, selected(test), "line here")
    // dragged within the word: the word
    double_drag(test, in_line, letter(test, "second line here", 10))
    testing.expect_value(t, selected(test), "line")
    // dragged back before it: the first word stays selected, the end is the start of the word the pointer is in
    double_drag(test, in_line, letter(test, "second line here", 3))
    testing.expect_value(t, selected(test), "second line")
    // dragged over to a text further on and back to a text before: by words across texts, the new line between them
    in_world: ui.Vec2 = letter(test, "hello world", 8)
    double_drag(test, in_world, letter(test, "second line here", 3))
    testing.expect_value(t, selected(test), "world\nsecond")
    double_drag(test, letter(test, "second line here", 9), letter(test, "hello world", 8))
    testing.expect_value(t, selected(test), "world\nsecond line")
    // after the drag the next press is a plain one: by letters
    for _ in 0 ..< 40 { frame(test, away) }
    drag(test, letter(test, "hello world", 2), letter(test, "hello world", 4))
    testing.expect_value(t, selected(test), "ll")
    // a double click and no drag is still the word, and the third click the whole text
    for _ in 0 ..< 40 { frame(test, away) }
    frame(test, {mouse_position = in_line})
    frame(test, {mouse_position = in_line, mouse_down = true, mouse_pressed = true})
    frame(test, {mouse_position = in_line, mouse_released = true})
    frame(test, {mouse_position = in_line, mouse_down = true, mouse_pressed = true})
    frame(test, {mouse_position = in_line, mouse_released = true})
    testing.expect_value(t, selected(test), "line")
    frame(test, {mouse_position = in_line, mouse_down = true, mouse_pressed = true})
    frame(test, {mouse_position = in_line, mouse_released = true})
    testing.expect_value(t, selected(test), "second line here")
    testing.expect_value(t, ui.UiProblems(&test.ctx), ui.Problems{})
}

@(test)
test_a_drag_after_a_triple_click_selects_by_paragraphs :: proc(t: ^testing.T) {
    test: ^Test = new(Test)
    defer free(test)
    test.style = {metrics = ui.DEFAULT_METRICS}
    ui.UiInit(&test.ctx, &test.storage, measure)
    away: ui.Input = {mouse_position = {-100, -100}}
    for _ in 0 ..< 3 { frame(test, away) }
    selected :: proc(test: ^Test) -> string {
        text, _ := ui.UiTextSelected(&test.ctx)
        return text
    }
    // three presses, the last one held and moved
    triple_drag :: proc(test: ^Test, from: ui.Vec2, to: ui.Vec2, steps: int = 3) {
        for _ in 0 ..< 40 { frame(test, {mouse_position = {-100, -100}}) }
        frame(test, {mouse_position = from})
        for _ in 0 ..< 2 {
            frame(test, {mouse_position = from, mouse_down = true, mouse_pressed = true})
            frame(test, {mouse_position = from, mouse_released = true})
        }
        frame(test, {mouse_position = from, mouse_down = true, mouse_pressed = true})
        for step in 1 ..= steps { frame(test, {mouse_position = from + (to - from) * (f32(step) / f32(steps)), mouse_down = true}) }
        frame(test, {mouse_position = to, mouse_released = true})
        frame(test, {mouse_position = {-100, -100}})
    }
    // held still: the paragraph
    hello: ui.Vec2 = letter(test, "hello world", 3)
    triple_drag(test, hello, hello)
    testing.expect_value(t, selected(test), "hello world")
    // dragged into the next text, at any place of it: that paragraph too
    triple_drag(test, hello, letter(test, "second line here", 5))
    testing.expect_value(t, selected(test), "hello world\nsecond line here")
    // dragged back up: the paragraph of the click stays, the one above joins it
    triple_drag(test, letter(test, "second line here", 5), letter(test, "hello world", 9))
    testing.expect_value(t, selected(test), "hello world\nsecond line here")
    // a paragraph of runs and a paragraph of lines: each is one
    in_bold: ui.Vec2 = letter(test, "bold", 2)
    triple_drag(test, in_bold, letter(test, "one two", 2))
    testing.expect_value(t, selected(test), "plain bold end\none two three four five six")
    triple_drag(test, letter(test, "five six", 3), in_bold)
    testing.expect_value(t, selected(test), "plain bold end\none two three four five six")
    // across all the paragraphs there are
    triple_drag(test, hello, letter(test, "aaaa", 2))
    testing.expect_value(t, selected(test), "hello world\nsecond line here\nplain bold end\none two three four five six\naaaa bbbb cccc")
    // after the drag the next press is a plain one: by letters
    for _ in 0 ..< 40 { frame(test, away) }
    drag(test, letter(test, "hello world", 2), letter(test, "hello world", 4))
    testing.expect_value(t, selected(test), "ll")
    testing.expect_value(t, ui.UiProblems(&test.ctx), ui.Problems{})
}

@(private = "file")
RunTest :: struct {
    storage: ui.Storage(128, 256, 64, 2048),
    ctx: ui.Context,
    style: ui.Style,
}

@(private = "file")
runFrame :: proc(test: ^RunTest, input: ui.Input) {
    ui.UiBegin(&test.ctx, input, 1.0 / 60, {1000, 700}, &test.style)
    if ui.UiWindow(&test.ctx, "window", {0, 0}, {ui.Fixed(700), {}}) {
        if ui.UiTagged(&test.ctx, ui.TEXT_SELECTABLE) {
            UiRichText(&test.ctx, "split", "ab re*lat*ly cd")
        }
    }
    ui.UiEnd(&test.ctx)
}

@(test)
test_a_word_over_the_runs_of_a_paragraph_is_one_word :: proc(t: ^testing.T) {
    test: ^RunTest = new(RunTest)
    defer free(test)
    test.style = {metrics = ui.DEFAULT_METRICS}
    ui.UiInit(&test.ctx, &test.storage, measure)
    away: ui.Input = {mouse_position = {-100, -100}}
    for _ in 0 ..< 4 { runFrame(test, away) }
    // the runs are "ab re", "lat" (italic) and "ly cd": the word "relatly" is in all three
    run :: proc(test: ^RunTest, text: string, offset: int) -> ui.Vec2 {
        for command in ui.UiCommands(&test.ctx) {
            info: ui.DrawInfo = command.info
            if command.kind == .DRAW && info.kind == .LABEL && info.text == text {
                return {info.rect.x + f32(offset) * ui.DEFAULT_METRICS.font_size * 0.5 + 1, info.rect.y + info.rect.w * 0.5}
            }
        }
        return {-1, -1}
    }
    _, found := run(test, "lat", 0), true
    testing.expect(t, found && run(test, "lat", 0).x > 0 && run(test, "ab re", 0).x > 0 && run(test, "ly cd", 0).x > 0, "the runs are there")
    selected :: proc(test: ^RunTest) -> string {
        text, _ := ui.UiTextSelected(&test.ctx)
        return text
    }
    click :: proc(test: ^RunTest, point: ui.Vec2, count: int, to: ui.Vec2, hold: bool = true) {
        for _ in 0 ..< 40 { runFrame(test, {mouse_position = {-100, -100}}) }
        runFrame(test, {mouse_position = point})
        for i in 0 ..< count {
            runFrame(test, {mouse_position = point, mouse_down = true, mouse_pressed = true})
            if i < count - 1 || !hold { runFrame(test, {mouse_position = point, mouse_released = true}) }
        }
        if hold {
            runFrame(test, {mouse_position = to, mouse_down = true})
            runFrame(test, {mouse_position = to, mouse_down = true})
            runFrame(test, {mouse_position = to, mouse_released = true})
        }
        runFrame(test, {mouse_position = {-100, -100}})
    }
    middle: ui.Vec2 = run(test, "lat", 1)
    // a double click on the middle run: the whole word, from the first run to the last, with nothing between the pieces
    click(test, middle, 2, middle, false)
    testing.expect_value(t, selected(test), "relatly")
    // on the first or the last run: the same word
    click(test, run(test, "ab re", 4), 2, {}, false)
    testing.expect_value(t, selected(test), "relatly")
    click(test, run(test, "ly cd", 1), 2, {}, false)
    testing.expect_value(t, selected(test), "relatly")
    // a word of a run alone is that word
    click(test, run(test, "ab re", 1), 2, {}, false)
    testing.expect_value(t, selected(test), "ab")
    click(test, run(test, "ly cd", 4), 2, {}, false)
    testing.expect_value(t, selected(test), "cd")
    // dragged on by words: forward and back, the word of the click whole either way
    click(test, middle, 2, run(test, "ly cd", 4))
    testing.expect_value(t, selected(test), "relatly cd")
    click(test, middle, 2, run(test, "ab re", 1))
    testing.expect_value(t, selected(test), "ab relatly")
    click(test, run(test, "ab re", 1), 2, middle)
    testing.expect_value(t, selected(test), "ab relatly")
    testing.expect_value(t, ui.UiProblems(&test.ctx), ui.Problems{})
}

@(test)
test_the_click_chain_and_the_key_that_extends_a_selection_are_settings :: proc(t: ^testing.T) {
    test: ^Test = new(Test)
    defer free(test)
    test.style = {metrics = ui.DEFAULT_METRICS}
    ui.UiInit(&test.ctx, &test.storage, measure)
    away: ui.Input = {mouse_position = {-100, -100}}
    for _ in 0 ..< 3 { frame(test, away) }
    selected :: proc(test: ^Test) -> string {
        text, _ := ui.UiTextSelected(&test.ctx)
        return text
    }
    presses :: proc(test: ^Test, point: ui.Vec2, count: int, gap: int = 0) {
        for _ in 0 ..< 40 { frame(test, {mouse_position = {-100, -100}}) }
        frame(test, {mouse_position = point})
        for _ in 0 ..< count {
            frame(test, {mouse_position = point, mouse_down = true, mouse_pressed = true})
            frame(test, {mouse_position = point, mouse_released = true})
            for _ in 0 ..< gap { frame(test, {mouse_position = point}) }
        }
    }
    in_line: ui.Vec2 = letter(test, "second line here", 9)
    settings: ^ui.Settings = ui.UiSettings(&test.ctx)
    // the defaults: a word at the second press, the text at the third
    presses(test, in_line, 2)
    testing.expect_value(t, selected(test), "line")
    presses(test, in_line, 3)
    testing.expect_value(t, selected(test), "second line here")
    // a chain of two: the third press starts again
    settings.multi_click_limit = 2
    presses(test, in_line, 2)
    testing.expect_value(t, selected(test), "line")
    presses(test, in_line, 3)
    testing.expect_value(t, selected(test), "")
    // a chain of one: no double click selection at all
    settings.multi_click_limit = 1
    presses(test, in_line, 2)
    testing.expect_value(t, selected(test), "")
    settings.multi_click_limit = 3
    // a longer time between the presses: slow hands still make the double click
    presses(test, in_line, 2, 30)                                                   // half a second between the presses
    testing.expect_value(t, selected(test), "")
    settings.double_click_seconds = 1
    presses(test, in_line, 2, 30)
    testing.expect_value(t, selected(test), "line")
    settings.double_click_seconds = ui.DOUBLE_CLICK_SECONDS
    // the key that extends a selection: Ctrl instead of Shift
    settings.extend_modifier = .CTRL
    for _ in 0 ..< 40 { frame(test, away) }
    drag(test, letter(test, "hello world", 0), letter(test, "hello world", 5))
    testing.expect_value(t, selected(test), "hello")
    far: ui.Vec2 = letter(test, "second line here", 6)
    for _ in 0 ..< 40 { frame(test, away) }
    frame(test, {mouse_position = far, modifiers = {.SHIFT}})
    frame(test, {mouse_position = far, mouse_down = true, mouse_pressed = true, modifiers = {.SHIFT}})
    frame(test, {mouse_position = far, mouse_released = true, modifiers = {.SHIFT}})
    testing.expect_value(t, selected(test), "")                                     // Shift is a plain press now
    drag(test, letter(test, "hello world", 0), letter(test, "hello world", 5))
    for _ in 0 ..< 40 { frame(test, away) }
    frame(test, {mouse_position = far, modifiers = {.CTRL}})
    frame(test, {mouse_position = far, mouse_down = true, mouse_pressed = true, modifiers = {.CTRL}})
    frame(test, {mouse_position = far, mouse_released = true, modifiers = {.CTRL}})
    testing.expect_value(t, selected(test), "hello world\nsecond")
    // and the arrows with it
    frame(test, {mouse_position = {-100, -100}, actions = {.RIGHT}, modifiers = {.SHIFT}})
    testing.expect_value(t, selected(test), "hello world\nsecond")
    frame(test, {mouse_position = {-100, -100}, actions = {.RIGHT}, modifiers = {.CTRL}})
    frame(test, away)
    testing.expect_value(t, selected(test), "hello world\nsecond ")
    testing.expect_value(t, ui.UiProblems(&test.ctx), ui.Problems{})
}
