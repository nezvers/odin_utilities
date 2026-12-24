package widgets

import "core:testing"
import tui ".."

// A row of tab titles (markup) separated by "│". Left Right (h l) Home End switch while the row has the focus; a click on a title selects it, dragging
// along the row selects the title under the pointer (also outside the row while the button is held), the wheel steps to the previous or next one.
// `selected` is the identity for focus. Returns true when `selected^` changed.
Tabs :: proc(ui: ^Ui, area: tui.Rect, titles: []string, selected: ^int) -> (changed: bool) {
    if area.width <= 0 || area.height <= 0 || len(titles) == 0 {
        return false
    }
    old: int = selected^
    count: int = len(titles)

    keys: EventIter
    for key, index in UiNextKey(ui, selected, &keys) {
        used: bool = true
        #partial switch key.code {
        case .LEFT:
            selected^ -= 1
        case .RIGHT:
            selected^ += 1
        case .HOME:
            selected^ = 0
        case .END:
            selected^ = count - 1
        case .CHARACTER:
            switch {
            case key.character == 'h' && key.modifiers == {}:
                selected^ -= 1
            case key.character == 'l' && key.modifiers == {}:
                selected^ += 1
            case:
                used = false
            }
        case:
            used = false
        }
        if used {
            selected^ = clamp(selected^, 0, count - 1)
            UiConsume(ui, index)
        }
    }
    mice: EventIter
    for mouse, index in UiNextMouse(ui, selected, area, &mice) {
        inside: bool = tui.TuiRectContains(area, mouse.x, mouse.y)
        #partial switch mouse.kind {
        case .PRESS:
            if !inside {
                ui.active = nil                          // a press elsewhere after a release we never saw
                continue
            }
            if mouse.button != .LEFT {
                continue
            }
            ui.focus, ui.active = selected, selected     // held: the drag goes on outside the row
            if tab, on := TabsAt(ui, area, titles, mouse.x); on {
                selected^ = tab
            }
        case .DRAG:
            if ui.active != selected {
                continue
            }
            if tab, on := TabsAt(ui, area, titles, mouse.x); on {
                selected^ = tab                          // the row only says where along it: above or below it counts too
            }
        case .RELEASE:
            if ui.active != selected {
                continue
            }
            ui.active = nil
        case .WHEEL_UP, .WHEEL_LEFT:
            if !inside {
                continue
            }
            selected^ -= 1
        case .WHEEL_DOWN, .WHEEL_RIGHT:
            if !inside {
                continue
            }
            selected^ += 1
        case:
            continue
        }
        UiConsume(ui, index)
    }
    selected^ = clamp(selected^, 0, count - 1)

    pointer_x, _, hot := UiHover(ui, selected, area)
    right: int = area.x + area.width
    x: int = area.x
    for title, tab in titles {
        if x >= right {
            break
        }
        width: int = TabsWidth(ui, title)
        style: tui.Style = ui.theme.tab_selected if tab == selected^ else ui.theme.tab
        UiAccess(ui, {role = .TAB, name = title, rect = {x, area.y, width, 1}, focusable = tab == selected^, focused = UiFocused(ui, selected) && tab == selected^, selected = tab == selected^})
        if hot && tab != selected^ && pointer_x >= x && pointer_x < x + width {
            style = StylePatch(style, ui.theme.hover)
        }
        padding: tui.Style = style
        padding.attrs -= {.UNDERLINE}                    // the title is underlined, not its padding
        pen: Pen = PenBegin(ui.t, {x, area.y, min(width, right - x), 1}, ui.glyphs[:], .CLIP)
        PenWrite(&pen, " ", padding)
        PenMarkup(&pen, title, style)
        PenWrite(&pen, " ", padding)
        PenFinish(&pen)
        if tab < count - 1 && x + width < right {
            tui.TuiPut(ui.t, x + width, area.y, '│', ui.theme.muted)
        }
        x += width + 1
    }
    return selected^ != old
}

// The title at column `x` of the row; the separator after a title belongs to no tab.
@(private)
TabsAt :: proc(ui: ^Ui, area: tui.Rect, titles: []string, x: int) -> (tab: int, on: bool) {
    left: int = area.x
    for title, index in titles {
        next: int = left + TabsWidth(ui, title)
        if x >= left && x < next {
            return index, true
        }
        left = next + 1
    }
    return 0, false
}

// " title " in cells.
@(private)
TabsWidth :: proc(ui: ^Ui, title: string) -> int {
    return MarkupWidth(ui.glyphs[:], title) + 2
}

@(test)
TabsTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 3)
    defer UiRigDestroy(rig)
    selected: int
    titles: [3]string = {"One", "[b]Two[/]", "世界"}

    UiRigBegin(rig)
    testing.expect(t, !Tabs(&rig.ui, {0, 0, 30, 1}, titles[:], &selected))
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), " One │ Two │ 世界")
    testing.expect(t, .UNDERLINE in UiRigCell(rig, 2, 0).style.attrs)                // the selected title
    testing.expect(t, .UNDERLINE not_in UiRigCell(rig, 0, 0).style.attrs)            // not its padding
    testing.expect(t, .UNDERLINE not_in UiRigCell(rig, 7, 0).style.attrs)            // not the other tabs
    testing.expect_value(t, UiRigCell(rig, 7, 0).style.fg, rig.ui.theme.tab.fg)
    testing.expect(t, .BOLD in UiRigCell(rig, 9, 0).style.attrs)                     // markup inside a title

    // clicking a title selects it and focuses the row; the separator is nobody's
    UiRigMouse(rig, .PRESS, 8, 0)
    UiRigBegin(rig)
    testing.expect(t, Tabs(&rig.ui, {0, 0, 30, 1}, titles[:], &selected))
    UiRigEnd(rig)
    testing.expect_value(t, selected, 1)
    testing.expect(t, UiFocused(&rig.ui, &selected))
    UiRigMouse(rig, .PRESS, 11, 0)
    UiRigBegin(rig)
    testing.expect(t, !Tabs(&rig.ui, {0, 0, 30, 1}, titles[:], &selected))
    UiRigEnd(rig)
    testing.expect_value(t, selected, 1)
    UiRigMouse(rig, .PRESS, 13, 0)
    UiRigBegin(rig)
    Tabs(&rig.ui, {0, 0, 30, 1}, titles[:], &selected)
    UiRigEnd(rig)
    testing.expect_value(t, selected, 2)

    // keys while focused: Left, h, Right, l, Home, End; stops at both ends
    UiRigKey(rig, .LEFT)
    UiRigKey(rig, .CHARACTER, 'h')
    UiRigKey(rig, .CHARACTER, 'h')
    UiRigBegin(rig)
    Tabs(&rig.ui, {0, 0, 30, 1}, titles[:], &selected)
    UiRigEnd(rig)
    testing.expect_value(t, selected, 0)
    UiRigKey(rig, .RIGHT)
    UiRigKey(rig, .CHARACTER, 'l')
    UiRigKey(rig, .CHARACTER, 'l')
    UiRigBegin(rig)
    Tabs(&rig.ui, {0, 0, 30, 1}, titles[:], &selected)
    UiRigEnd(rig)
    testing.expect_value(t, selected, 2)
    UiRigKey(rig, .HOME)
    UiRigBegin(rig)
    Tabs(&rig.ui, {0, 0, 30, 1}, titles[:], &selected)
    UiRigEnd(rig)
    testing.expect_value(t, selected, 0)
    UiRigKey(rig, .END)
    UiRigKey(rig, .CHARACTER, 'q')
    UiRigBegin(rig)
    Tabs(&rig.ui, {0, 0, 30, 1}, titles[:], &selected)
    UiRigEnd(rig)
    testing.expect_value(t, selected, 2)
    it: EventIter
    rest, more := UiUnhandled(&rig.ui, &it)
    testing.expect(t, more && rest.(tui.Key).character == 'q')

    // a narrow area cuts the row; an out of range selection is pulled back; empty titles and zero size do nothing
    selected = -4
    UiRigBegin(rig)
    Tabs(&rig.ui, {0, 1, 9, 1}, titles[:], &selected)
    testing.expect(t, !Tabs(&rig.ui, {0, 2, 9, 1}, {}, &selected))
    testing.expect(t, !Tabs(&rig.ui, {0, 2, 0, 1}, titles[:], &selected))
    UiRigEnd(rig)
    testing.expect_value(t, selected, 0)
    testing.expect_value(t, UiRigRow(rig, 1), " One │ Tw")
    testing.expect_value(t, UiRigRow(rig, 2), "")
}

@(test)
TabsScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        selected: int,
        titles: [3]string,
    }
    program: ^Program = new(Program)
    defer free(program)
    program.titles = {"Files", "Search", "Help"}
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 3)
    defer UiRigDestroy(rig)

    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        Tabs(ui, {0, 0, 40, 1}, program.titles[:], &program.selected)
    }
    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            files, _ := UiAccessFind(c.ui, .TAB, "Files")
            help, _ := UiAccessFind(c.ui, .TAB, "Help")
            return files.selected && !help.selected && files.rect == tui.Rect{0, 0, 7, 1} && help.rect.x == 17
        }, "tabs are listed in order, the first selected"),
        ClickOn(.TAB, "Search"),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            return (cast(^Program)c.data).selected == 1 && IsFocused(c, .TAB, "Search") && RowHas(c, 0, " Files │ Search │ Help")
        }, "a click on a title selects it and focuses the row"),
        Key(.RIGHT),
        KeyChar('l'),
        KeyChar('l'),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            help, _ := UiAccessFind(c.ui, .TAB, "Help")
            return (cast(^Program)c.data).selected == 2 && help.selected && help.focused
        }, "keys move to the last tab and stop there"),
        Key(.HOME),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            files, _ := UiAccessFind(c.ui, .TAB, "Files")
            return files.selected && files.focused
        }, "Home goes to the first"),
        // a drag from Files to the right, ending below the row: the title under the pointer, then still held outside
        DragOn(.TAB, "Files", 9, 2, 7),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            return (cast(^Program)c.data).selected == 1 && c.ui.active == nil
        }, "a drag selects the title it ends at, below the row too, and lets go on release"),
        Scroll(3, 0, 1),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { return (cast(^Program)c.data).selected == 2 }, "the wheel down steps to the next"),
        Scroll(3, 0, -2),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { return (cast(^Program)c.data).selected == 0 }, "the wheel up steps back"),
        Scroll(3, 2, 1),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { return (cast(^Program)c.data).selected == 0 }, "the wheel elsewhere does nothing"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
}
