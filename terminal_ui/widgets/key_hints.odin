package widgets

import "core:testing"
import tui ".."

// One entry of a key hint bar or help page: `key` is what to press ("q", "Ctrl+S", "↑↓"), `desc` what it does.
KeyHint :: struct {
    key, desc: string,
}

// The one line `q quit · / search · ? help` bar, on the first row of `area`. Keys are drawn in theme.key, descriptions and separators in
// theme.muted. When they do not all fit, hints are dropped from the end and a `…` marks that some are missing, so put the important ones first.
//
//   KeyHints(ui, footer, {{"q", "quit"}, {"/", "search"}, {"?", "help"}})
KeyHints :: proc(ui: ^Ui, area: tui.Rect, hints: []KeyHint, separator: string = " · ") {
    if area.width <= 0 || area.height <= 0 || len(hints) == 0 {
        return
    }
    separator_width: int = TextCells(separator)
    more: string = " …"
    more_width: int = TextCells(more)

    // How many hints fit, leaving room for " …" unless they all fit.
    fits, used: int
    for hint, index in hints {
        width: int = KeyHintWidth(hint) + (separator_width if index > 0 else 0)
        room: int = area.width - (0 if index == len(hints) - 1 else more_width)
        if used + width > room {
            break
        }
        fits, used = index + 1, used + width
    }

    x: int = area.x
    for hint, index in hints[:fits] {
        if index > 0 {
            x += TextDraw(ui.t, x, area.y, separator, ui.theme.muted)
        }
        hint_x: int = x
        x += TextDraw(ui.t, x, area.y, hint.key, ui.theme.key)
        if hint.desc != "" {
            x += 1 + TextDraw(ui.t, x + 1, area.y, hint.desc, ui.theme.muted)
        }
        UiAccess(ui, {role = .STATUS, name = hint.key, text = hint.desc, rect = {hint_x, area.y, x - hint_x, 1}})
    }
    if fits < len(hints) {
        rest: string = more if fits > 0 else "…"
        TextDraw(ui.t, x, area.y, rest, ui.theme.muted, area.x + area.width - x)
    }
}

// A full list of hints, one per row: the keys in a right aligned column, then their descriptions. Meant for a help modal opened with `?`.
// A hint with an empty key is a section heading, drawn in theme.title. Rows past the bottom of `area` are cut off.
KeyHelp :: proc(ui: ^Ui, area: tui.Rect, hints: []KeyHint) {
    key_width: int
    for hint in hints {
        key_width = max(key_width, TextCells(hint.key))
    }
    for hint, index in hints {
        if index >= area.height {
            break
        }
        y: int = area.y + index
        if hint.key == "" {
            TextDraw(ui.t, area.x, y, hint.desc, ui.theme.title, area.width)
            UiAccess(ui, {role = .TEXT, name = hint.desc, rect = {area.x, y, area.width, 1}})
            continue
        }
        padding: int = key_width - TextCells(hint.key)
        x: int = area.x + padding + TextDraw(ui.t, area.x + padding, y, hint.key, ui.theme.key, area.width - padding)
        x += 2
        if x < area.x + area.width {
            TextDraw(ui.t, x, y, hint.desc, ui.theme.text, area.x + area.width - x)
        }
        UiAccess(ui, {role = .STATUS, name = hint.key, text = hint.desc, rect = {area.x, y, area.width, 1}})
    }
}

@(private)
KeyHintWidth :: proc(hint: KeyHint) -> int {
    width: int = TextCells(hint.key)
    if hint.desc != "" {
        width += 1 + TextCells(hint.desc)
    }
    return width
}

@(test)
KeyHintsTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 6)
    defer UiRigDestroy(rig)
    hints: [3]KeyHint = {{"q", "quit"}, {"/", "search"}, {"?", "help"}}

    // all fit: keys in the key style, text and separators in the muted style
    UiRigBegin(rig)
    KeyHints(&rig.ui, {0, 0, 40, 1}, hints[:])
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "q quit · / search · ? help")
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.fg, rig.ui.theme.key.fg)
    testing.expect(t, .BOLD in UiRigCell(rig, 0, 0).style.attrs)
    testing.expect_value(t, UiRigCell(rig, 2, 0).style.fg, rig.ui.theme.muted.fg)
    testing.expect_value(t, UiRigCell(rig, 6, 0).style.fg, rig.ui.theme.muted.fg)        // the separator
    testing.expect_value(t, UiRigCell(rig, 9, 0).style.fg, rig.ui.theme.key.fg)          // "/"

    // not all fit: the last ones are dropped and an ellipsis says so (the exact width fits, one less does not)
    UiRigBegin(rig)
    KeyHints(&rig.ui, {0, 0, 26, 1}, hints[:])
    KeyHints(&rig.ui, {0, 1, 25, 1}, hints[:])
    KeyHints(&rig.ui, {0, 2, 20, 1}, hints[:])
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "q quit · / search · ? help")
    testing.expect_value(t, UiRigRow(rig, 1), "q quit · / search …")
    testing.expect_value(t, UiRigRow(rig, 2), "q quit · / search …")

    // nothing fits but the ellipsis; no hints and no room draw nothing
    UiRigBegin(rig)
    KeyHints(&rig.ui, {0, 0, 5, 1}, hints[:])
    KeyHints(&rig.ui, {0, 1, 20, 1}, {})
    KeyHints(&rig.ui, {0, 2, 0, 1}, hints[:])
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "…")
    testing.expect_value(t, UiRigRow(rig, 1), "")
    testing.expect_value(t, UiRigRow(rig, 2), "")

    // a hint without a description is just its key; wide characters count two cells
    UiRigBegin(rig)
    KeyHints(&rig.ui, {0, 0, 20, 1}, {{"↑↓", ""}, {"世", "go"}})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "↑↓ · 世 go")

    // the help list: keys right aligned, headings, rows past the bottom cut
    help: [4]KeyHint = {{"", "Editing"}, {"Ctrl+S", "save"}, {"q", "quit"}, {"x", "never seen"}}
    UiRigBegin(rig)
    KeyHelp(&rig.ui, {0, 0, 20, 3}, help[:])
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "Editing")
    testing.expect_value(t, UiRigRow(rig, 1), "Ctrl+S  save")
    testing.expect_value(t, UiRigRow(rig, 2), "     q  quit")
    testing.expect_value(t, UiRigRow(rig, 3), "")
    testing.expect(t, .BOLD in UiRigCell(rig, 0, 0).style.attrs)                         // the heading is a title
    testing.expect_value(t, UiRigCell(rig, 5, 2).style.fg, rig.ui.theme.key.fg)
    UiRigBegin(rig)
    KeyHelp(&rig.ui, {0, 0, 10, 2}, help[1:])
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 1), "     q  qu")
}

@(test)
KeyHintsScriptTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 6)
    defer UiRigDestroy(rig)

    draw :: proc(ui: ^Ui, data: rawptr) {
        KeyHints(ui, {0, 0, 40, 1}, {{"q", "quit"}, {"/", "search"}, {"?", "help"}})
        KeyHints(ui, {0, 1, 19, 1}, {{"q", "quit"}, {"/", "search"}, {"?", "help"}})
        KeyHelp(ui, {0, 3, 20, 3}, {{"", "Editing"}, {"Ctrl+S", "save"}, {"q", "quit"}})
    }
    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            search, ok := UiAccessFind(c.ui, .STATUS, "/")
            return ok && search.text == "search" && search.rect == tui.Rect{9, 0, 8, 1}
        }, "a hint is listed with its key as the name and where it is drawn"),
        Expect(proc(c: ^ScriptContext) -> bool {
            count: int
            for node in UiAccessNodes(c.ui) {
                if node.role == .STATUS && node.rect.y == 1 {
                    count += 1
                }
            }
            return count == 2 && TextShown(c, 1, "…")
        }, "hints that were dropped are not listed"),
        Expect(proc(c: ^ScriptContext) -> bool {
            _, heading := UiAccessFind(c.ui, .TEXT, "Editing")
            save, save_ok := UiAccessFind(c.ui, .STATUS, "Ctrl+S")
            return heading && save_ok && save.text == "save" && save.rect.y == 4 && RowHas(c, 4, "Ctrl+S  save")
        }, "the help page lists its heading and its rows"),
        ClickOn(.STATUS, "Ctrl+S"),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { return RowHas(c, 4, "Ctrl+S  save") }, "a click changes nothing"),
    }
    report: Report = ScriptRun(rig, script, draw)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
}
