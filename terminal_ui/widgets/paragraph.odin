package widgets

import "core:testing"
import tui ".."

// One off markup text. Returns the number of lines it took.
Label :: proc(ui: ^Ui, area: tui.Rect, source: string, align: Align = .LEFT, wrap: Wrap = .WORD) -> int {
    UiAccess(ui, {role = .TEXT, name = source, rect = area})
    pen: Pen = PenBegin(ui.t, area, ui.glyphs[:], wrap, align, ui.theme.text)
    PenMarkup(&pen, source)
    return PenFinish(&pen)
}

ScrollState :: struct {
    offset: int,                                         // lines scrolled off the top
}

ParagraphOptions :: struct {
    wrap: Wrap,
    align: Align,
    scrollbar: bool,                                     // one in the rightmost column when the text overflows
    name: string,                                        // the name in the access list; "": the text itself
}

PARAGRAPH_WHEEL_LINES :: 3

// Wrapped markup text that scrolls. With a state it handles Up Down PgUp PgDn Home End while it has the focus, and the mouse wheel over it;
// a click focuses it (`state` is the identity). Returns the total number of lines.
Paragraph :: proc(ui: ^Ui, area: tui.Rect, source: string, state: ^ScrollState = nil, options: ParagraphOptions = {}) -> int {
    if area.width <= 0 || area.height <= 0 {
        return 0
    }
    text_area: tui.Rect = area
    total: int = ParagraphLines(ui, source, text_area.width, options.wrap)
    bar: tui.Rect
    if options.scrollbar && total > area.height && area.width > 1 {
        bar, text_area = tui.TuiRectCutRight(text_area, 1)
        total = ParagraphLines(ui, source, text_area.width, options.wrap)
    }

    offset: int
    if state != nil {
        max_offset: int = max(total - text_area.height, 0)
        page: int = max(text_area.height - 1, 1)
        keys: EventIter
        for key, index in UiNextKey(ui, state, &keys) {
            used: bool = true
            #partial switch key.code {
            case .UP:
                state.offset -= 1
            case .DOWN:
                state.offset += 1
            case .PAGE_UP:
                state.offset -= page
            case .PAGE_DOWN:
                state.offset += page
            case .HOME:
                state.offset = 0
            case .END:
                state.offset = max_offset
            case:
                used = false
            }
            if used {
                UiConsume(ui, index)
            }
        }
        mice: EventIter
        for mouse, index in UiNextMouse(ui, nil, area, &mice) {
            #partial switch mouse.kind {
            case .WHEEL_UP:
                state.offset -= PARAGRAPH_WHEEL_LINES
                UiConsume(ui, index)
            case .WHEEL_DOWN:
                state.offset += PARAGRAPH_WHEEL_LINES
                UiConsume(ui, index)
            case .PRESS:
                ui.focus = state
            }
        }
        state.offset = clamp(state.offset, 0, max_offset)
        offset = state.offset
    }

    max_scroll: int = max(total - text_area.height, 0)
    UiAccess(ui, {
        role = .VIEW, name = options.name if options.name != "" else source, text = source, rect = area,
        value = f32(offset) / f32(max_scroll) if max_scroll > 0 else 0, focusable = state != nil, focused = state != nil && UiFocused(ui, state),
    })
    pen: Pen = PenBegin(ui.t, text_area, ui.glyphs[:], options.wrap, options.align, ui.theme.text, offset)
    PenMarkup(&pen, source)
    PenFinish(&pen)

    if bar.width > 0 {
        ParagraphBar(ui, bar, total, text_area.height, offset)
    }
    return total
}

// How many lines `source` takes at `width` cells.
@(private)
ParagraphLines :: proc(ui: ^Ui, source: string, width: int, wrap: Wrap) -> int {
    pen: Pen = PenBegin(nil, {0, 0, width, 0}, ui.glyphs[:], wrap)
    PenMarkup(&pen, source)
    return PenFinish(&pen)
}

// A thumb in a track the height of the text: as long as the share of the text that is visible, never under one cell.
@(private)
ParagraphBar :: proc(ui: ^Ui, bar: tui.Rect, total: int, visible: int, offset: int) {
    for y in bar.y ..< bar.y + bar.height {
        tui.TuiPut(ui.t, bar.x, y, '│', ui.theme.scrollbar_track)
    }
    if total <= visible {
        return
    }
    thumb: int = clamp(bar.height * visible / total, 1, bar.height)
    free: int = bar.height - thumb
    top: int = offset * free / max(total - visible, 1)
    for y in bar.y + top ..< bar.y + top + thumb {
        tui.TuiPut(ui.t, bar.x, y, '┃', ui.theme.scrollbar_thumb)
    }
}

@(test)
ParagraphTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 6)
    defer UiRigDestroy(rig)

    // a label wraps at words, honors markup and says how many lines it took
    UiRigBegin(rig)
    lines: int = Label(&rig.ui, {0, 0, 10, 3}, "[b]one[/] two three four")
    UiRigEnd(rig)
    testing.expect_value(t, lines, 2)
    testing.expect_value(t, UiRigRow(rig, 0), "one two")
    testing.expect_value(t, UiRigRow(rig, 1), "three four")
    testing.expect(t, .BOLD in UiRigCell(rig, 0, 0).style.attrs)
    testing.expect(t, .BOLD not_in UiRigCell(rig, 4, 0).style.attrs)
    UiRigBegin(rig)
    Label(&rig.ui, {0, 0, 10, 1}, "mid", .CENTER)
    Label(&rig.ui, {0, 1, 10, 1}, "end", .RIGHT)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "   mid")
    testing.expect_value(t, UiRigRow(rig, 1), "       end")

    // a paragraph without a state shows the top; the line count is the whole text
    source: string = "a b c d e f g h"
    UiRigBegin(rig)
    total: int = Paragraph(&rig.ui, {0, 0, 3, 2}, source)
    UiRigEnd(rig)
    testing.expect_value(t, total, 4)
    testing.expect_value(t, UiRigRow(rig, 0), "a b")
    testing.expect_value(t, UiRigRow(rig, 1), "c d")

    // with a state: keys need the focus, Down/PgDn/End scroll and stop at the end, Home and Up go back
    state: ScrollState
    UiRigKey(rig, .DOWN)
    UiRigBegin(rig)
    Paragraph(&rig.ui, {0, 0, 3, 2}, source, &state)
    UiRigEnd(rig)
    testing.expect_value(t, state.offset, 0)
    UiFocus(&rig.ui, &state)
    UiRigKey(rig, .DOWN)
    UiRigBegin(rig)
    Paragraph(&rig.ui, {0, 0, 3, 2}, source, &state)
    UiRigEnd(rig)
    testing.expect_value(t, state.offset, 1)
    testing.expect_value(t, UiRigRow(rig, 0), "c d")
    UiRigKey(rig, .END)
    UiRigBegin(rig)
    Paragraph(&rig.ui, {0, 0, 3, 2}, source, &state)
    UiRigEnd(rig)
    testing.expect_value(t, state.offset, 2)
    testing.expect_value(t, UiRigRow(rig, 1), "g h")
    UiRigKey(rig, .PAGE_UP)
    UiRigBegin(rig)
    Paragraph(&rig.ui, {0, 0, 3, 2}, source, &state)
    UiRigEnd(rig)
    testing.expect_value(t, state.offset, 1)
    UiRigKey(rig, .HOME)
    UiRigKey(rig, .PAGE_DOWN)
    UiRigKey(rig, .UP)
    UiRigBegin(rig)
    Paragraph(&rig.ui, {0, 0, 3, 2}, source, &state)
    UiRigEnd(rig)
    testing.expect_value(t, state.offset, 0)

    // the wheel scrolls three lines (clamped), a click focuses, a wheel outside the paragraph does nothing
    UiFocus(&rig.ui, nil)
    UiRigMouse(rig, .WHEEL_DOWN, 1, 1)
    UiRigMouse(rig, .WHEEL_DOWN, 15, 5)
    UiRigMouse(rig, .PRESS, 1, 1)
    UiRigBegin(rig)
    Paragraph(&rig.ui, {0, 0, 3, 2}, source, &state)
    UiRigEnd(rig)
    testing.expect_value(t, state.offset, 2)
    testing.expect(t, UiFocused(&rig.ui, &state))
    UiRigMouse(rig, .WHEEL_UP, 1, 1)
    UiRigBegin(rig)
    Paragraph(&rig.ui, {0, 0, 3, 2}, source, &state)
    UiRigEnd(rig)
    testing.expect_value(t, state.offset, 0)

    // the scrollbar takes the last column and the text wraps in what is left; the thumb moves with the offset
    state = {}
    UiRigBegin(rig)
    total = Paragraph(&rig.ui, {10, 0, 4, 3}, "aa bb cc dd ee ff", &state, {scrollbar = true})
    UiRigEnd(rig)
    testing.expect_value(t, total, 6)
    testing.expect_value(t, UiRigRow(rig, 0), "          aa ┃")
    testing.expect_value(t, UiRigRow(rig, 2), "          cc │")
    state.offset = 3
    UiRigBegin(rig)
    Paragraph(&rig.ui, {10, 0, 4, 3}, "aa bb cc dd ee ff", &state, {scrollbar = true})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "          dd │")
    testing.expect_value(t, UiRigRow(rig, 2), "          ff ┃")
    testing.expect_value(t, UiRigCell(rig, 13, 2).style.fg, rig.ui.theme.scrollbar_thumb.fg)
    UiRigBegin(rig)
    Paragraph(&rig.ui, {10, 0, 4, 3}, "short", &state, {scrollbar = true})        // fits: no bar, and the offset is pulled back
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "          shor")
    testing.expect_value(t, state.offset, 0)

    // wide characters wrap by cells; zero size gives 0
    UiRigBegin(rig)
    total = Paragraph(&rig.ui, {0, 4, 4, 2}, "世界世界")
    UiRigEnd(rig)
    testing.expect_value(t, total, 2)
    testing.expect_value(t, UiRigRow(rig, 4), "世界")
    UiRigBegin(rig)
    testing.expect_value(t, Paragraph(&rig.ui, {0, 0, 0, 2}, "x"), 0)
    testing.expect_value(t, Paragraph(&rig.ui, {0, 0, 4, 0}, "x"), 0)
    UiRigEnd(rig)
}

@(test)
ParagraphScriptTest :: proc(t: ^testing.T) {
    ParagraphProgram :: struct {
        scroll: ScrollState,
    }
    program: ^ParagraphProgram = new(ParagraphProgram)
    defer free(program)
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 6)
    defer UiRigDestroy(rig)

    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^ParagraphProgram = cast(^ParagraphProgram)data
        Paragraph(ui, {0, 0, 5, 2}, "aa bb cc dd ee ff gg hh", &program.scroll, {name = "Notes"})
        Paragraph(ui, {0, 3, 5, 1}, "fixed")
        Label(ui, {0, 5, 10, 1}, "[b]hi[/]")
    }
    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            notes, notes_ok := UiAccessFind(c.ui, .VIEW, "Notes")
            fixed, fixed_ok := UiAccessFind(c.ui, .VIEW, "fixed")
            _, label := UiAccessFind(c.ui, .TEXT, "[b]hi[/]")
            return notes_ok && fixed_ok && label && notes.focusable && !fixed.focusable && notes.value == 0 && notes.rect == tui.Rect{0, 0, 5, 2} && RowHas(c, 0, "aa bb")
        }, "scrolling and fixed paragraphs and a label are listed"),
        ClickOn(.VIEW, "Notes"),
        Key(.END),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            notes, _ := UiAccessFind(c.ui, .VIEW, "Notes")
            return notes.focused && notes.value == 1 && RowHas(c, 0, "ee ff") && RowHas(c, 1, "gg hh")
        }, "a click focuses it and End scrolls to the bottom"),
        Key(.HOME),
        Scroll(2, 1, 1),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            notes, _ := UiAccessFind(c.ui, .VIEW, "Notes")
            return (cast(^ParagraphProgram)c.data).scroll.offset == 2 && notes.value == 1
        }, "the wheel scrolls (three lines, clamped)"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
}
