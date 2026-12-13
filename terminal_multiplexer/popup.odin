package mux

import "core:strings"
import "core:testing"
import "core:time"
import vt_lib "../virtual_terminal"
import tui "../terminal_ui"

// `display-popup`, after `popup.c` and `cmd-display-menu.c` of tmux 3.6: a box over the screen of one client with a program of its own, which gets all of the
// client's keys. The program ending leaves the box with what it wrote (`-E` closes it, `-EE` only after success); Escape and C-c close a box whose program
// ended, and without `-E` also one whose program runs. It is not a pane of a window: nothing but its client sees it.
// Not here: moving and resizing with the mouse, the menu of the box, and the commands behind `display-popup` do not wait for it to close.

POPUP_TITLE_MAX :: 128
POPUP_STYLE_MAX :: 128

PopupLines :: enum u8 {                                  // in the order of the choices of `popup-border-lines`
    SINGLE, DOUBLE, HEAVY, SIMPLE, ROUNDED, PADDED, NONE,
}

Popup :: struct {
    pane: ^Pane,                                         // nil: none is open
    x, y, width, height: int,                            // on the client's screen, the border included
    wanted_x, wanted_y, wanted_width, wanted_height: int, // as it was opened, a smaller terminal cuts it
    lines: PopupLines,
    close_exit, close_zero, close_any: bool,             // `-E`, `-EE`, `-k`
    title: [POPUP_TITLE_MAX]byte,
    style: [POPUP_STYLE_MAX]byte,                        // `-s`, over `popup-style`
    border_style: [POPUP_STYLE_MAX]byte,                 // `-S`, over `popup-border-style`
    title_length, style_length, border_style_length: int,
}

// The cells inside the border.
@(private)
PopupInner :: proc(p: ^Popup) -> tui.Rect {
    if p.lines == .NONE {
        return {p.x, p.y, p.width, p.height}
    }
    return {p.x + 1, p.y + 1, p.width - 2, p.height - 2}
}

// tmux's `cmd_display_menu_get_pos` for the centre; the other places are those of a menu.
@(private)
PopupPlace :: proc(c: ^CommandContext, text: string, horizontal: bool, size: int, screen: int) -> int {
    return clamp(MenuPlace(c, text, horizontal, size, screen), 0, screen - size)
}

@(private)
CmdDisplayPopup :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("b:Bc:Cd:e:Eh:ks:S:t:T:w:x:y:", args)
    if !ok {
        c.message = reason
        return false
    }
    if !c.attached || c.home == nil {
        c.message = "no current client"
        return false
    }
    if a.present['C'] {
        PopupClose(c)
        return true
    }
    if c.popup.pane != nil {
        return true
    }
    index: int = TargetPane(c, &a) or_return
    ctx: FormatContext = {c.session, c.window, index}
    columns: int = c.columns if c.columns > 0 else c.home.columns
    rows: int = c.rows if c.rows > 0 else c.home.rows + StatusRows(c.home)

    popup: Popup = {close_exit = a.count['E'] == 1, close_zero = a.count['E'] > 1, close_any = a.present['k']}
    popup.lines = PopupLines(clamp(OptionNumber(&c.window.options, "popup-border-lines"), 0, int(max(PopupLines))))
    if a.present['b'] {
        found: bool
        for name, line in ([PopupLines]string{.SINGLE = "single", .DOUBLE = "double", .HEAVY = "heavy", .SIMPLE = "simple", .ROUNDED = "rounded", .PADDED = "padded", .NONE = "none"}) {
            if name == a.value['b'] {
                popup.lines, found = line, true
            }
        }
        if !found {
            c.message = "popup-border-lines unknown value"
            return false
        }
    }
    if a.present['B'] {
        popup.lines = .NONE
    }
    // half of the terminal, and an error for a size it does not have (tmux's `args_percentage`)
    popup.width, popup.height = columns / 2, rows / 2
    if a.present['w'] {
        popup.width, ok = ParseSize(a.value['w'], columns)
        if !ok || popup.width < 1 || popup.width > columns {
            c.message = "width invalid" if !ok else "width too small" if popup.width < 1 else "width too large"
            return false
        }
    }
    if a.present['h'] {
        popup.height, ok = ParseSize(a.value['h'], rows)
        if !ok || popup.height < 1 || popup.height > rows {
            c.message = "height invalid" if !ok else "height too small" if popup.height < 1 else "height too large"
            return false
        }
    }
    least: int = 1 if popup.lines == .NONE else 3
    if popup.width < least || popup.height < least {
        return true                                      // tmux opens nothing where there is no room
    }
    popup.x = PopupPlace(c, a.value['x'], true, popup.width, columns)
    popup.y = PopupPlace(c, a.value['y'], false, popup.height, rows)
    popup.wanted_x, popup.wanted_y, popup.wanted_width, popup.wanted_height = popup.x, popup.y, popup.width, popup.height
    popup.title_length = copy(popup.title[:], Plain(FormatExpand(ctx, a.value['T'])))
    popup.style_length = copy(popup.style[:], a.value['s'])
    popup.border_style_length = copy(popup.border_style[:], a.value['S'])

    server: ^Server = c.home.server
    folder: string = FormatExpand(ctx, a.value['d']) if a.present['d'] else ""
    start: PaneStart = SpawnStart(c, server, c.session, &c.session.environment, folder, a.variables[:a.variable_count])
    StartCommand(&start, a.positional)
    PaneDefaults(&start, &c.window.options)
    inner: tui.Rect = PopupInner(&popup)
    popup.pane = new(Pane, server.allocator)
    if !PaneOpen(popup.pane, -1, server.command, inner.width, inner.height, 0, server.allocator, start) {
        free(popup.pane, server.allocator)
        c.message = "display-popup: cannot start the program"
        return false
    }
    popup.pane.options.parent = &c.window.options        // for the server options a key is encoded by
    c.popup = popup
    return true
}

PopupClose :: proc(c: ^CommandContext) {
    if c.popup.pane == nil {
        return
    }
    allocator := c.popup.pane.allocator
    PaneClose(c.popup.pane)
    free(c.popup.pane, allocator)
    c.popup.pane = nil
}

// Reads the program and fits the box to a terminal of `columns` by `rows`. True when the screen may have changed.
PopupPump :: proc(c: ^CommandContext, columns: int, rows: int) -> (changed: bool) {
    p: ^Popup = &c.popup
    if p.pane == nil {
        return
    }
    if columns > 0 && rows > 0 {
        width, height := min(p.wanted_width, columns), min(p.wanted_height, rows)
        x, y := clamp(p.wanted_x, 0, columns - width), clamp(p.wanted_y, 0, rows - height)
        if x != p.x || y != p.y || width != p.width || height != p.height {
            p.x, p.y, p.width, p.height, changed = x, y, width, height, true
            if inner := PopupInner(p); inner.width > 0 && inner.height > 0 {
                PaneResize(p.pane, inner.width, inner.height)
            }
        }
    }
    changed = PanePump(p.pane) || changed
    if p.pane.exited && (p.close_exit || (p.close_zero && p.pane.exit_code == 0)) {
        PopupClose(c)
        changed = true
    }
    return
}

// A key while the box is open (tmux's `popup_key_cb`): the prefix does nothing here.
PopupKey :: proc(c: ^CommandContext, key: tui.Key) {
    p: ^Popup = &c.popup
    ended: bool = p.pane.exited
    cancels: bool = key.code == .ESCAPE || (.CTRL in key.modifiers && key.code == .CHARACTER && key.character == 'c')
    if ((!p.close_exit && !p.close_zero) || ended) && cancels {
        PopupClose(c)
        return
    }
    if ended {
        if p.close_any {
            PopupClose(c)
        }
        return
    }
    PaneKey(p.pane, key)
}

// The mouse while the box is open: inside it goes to the program, outside it does nothing.
@(private)
PopupMouse :: proc(c: ^CommandContext, mouse: tui.Mouse) {
    inner: tui.Rect = PopupInner(&c.popup)
    if tui.TuiRectContains(inner, mouse.x, mouse.y) {
        MouseSend(c.popup.pane, inner, mouse)
    }
}

// The box over what is on the screen.
PopupDraw :: proc(p: ^Popup, s: ^Session, t: ^tui.Tui) {
    if p.pane == nil {
        return
    }
    options: ^Options = &s.current.options
    ctx: FormatContext = {s, s.current, -1}
    style: tui.Style = StyleOption(options, ctx, "popup-style", {})
    StyleApply(&style, {}, string(p.style[:p.style_length]))
    border: tui.Style = StyleOption(options, ctx, "popup-border-style", {})
    StyleApply(&border, {}, string(p.border_style[:p.border_style_length]))
    area: tui.Rect = {p.x, p.y, p.width, p.height}
    inner: tui.Rect = PopupInner(p)
    tui.TuiFill(t, area, ' ', style)
    tui.TuiCursor(t, 0, 0, false)                        // the cursor of what is under the box does not show through
    vt_lib.VtDraw(&p.pane.vt, t, inner, 0, !p.pane.exited)
    tui.TuiDefaultColors(t, inner, style.fg, style.bg)
    if p.lines == .NONE {
        return
    }
    kinds := [PopupLines]tui.BoxKind{.SINGLE = .SINGLE, .DOUBLE = .DOUBLE, .HEAVY = .HEAVY, .SIMPLE = .ASCII, .ROUNDED = .ROUNDED, .PADDED = .SINGLE, .NONE = .SINGLE}
    if p.lines == .PADDED {
        for x in area.x ..< area.x + area.width {
            tui.TuiPut(t, x, area.y, ' ', border)
            tui.TuiPut(t, x, area.y + area.height - 1, ' ', border)
        }
        for y in area.y ..< area.y + area.height {
            tui.TuiPut(t, area.x, y, ' ', border)
            tui.TuiPut(t, area.x + area.width - 1, y, ' ', border)
        }
    } else {
        tui.TuiBox(t, area, kinds[p.lines], border)
    }
    title: string = strings.string_from_ptr(&p.title[0], p.title_length)
    if title != "" && area.width > 4 {
        tui.TuiClip(t, {area.x + 2, area.y, area.width - 4, 1})
        tui.TuiText(t, area.x + 2, area.y, title, border)
        tui.TuiClipEnd(t)
    }
}

@(test)
PopupTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
        quit :: "cmd /c exit 3"
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
        quit :: "exit 3"
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command = command
    defer ServerDestroy(&sv)
    c: CommandContext = {server = &sv, attached = true, columns = 80, rows = 24}
    testing.expect(t, CommandRunText(&c, "new-session -d -x 80 -y 23 -s a"), c.message)
    c.home = sv.sessions[0]
    defer PopupClose(&c)

    testing.expect(t, CommandRunText(&c, "display-popup -T '#S' -w 50% -h 10"), c.message)
    testing.expect(t, c.popup.pane != nil)
    testing.expect_value(t, [4]int{c.popup.x, c.popup.y, c.popup.width, c.popup.height}, [4]int{19, 6, 40, 10})
    testing.expect_value(t, [2]int{c.popup.pane.vt.columns, c.popup.pane.vt.rows}, [2]int{38, 8})
    testing.expect_value(t, string(c.popup.title[:c.popup.title_length]), "a")
    // a smaller terminal cuts it, a larger one gives it back
    PopupPump(&c, 30, 8)
    testing.expect_value(t, [4]int{c.popup.x, c.popup.y, c.popup.width, c.popup.height}, [4]int{0, 0, 30, 8})
    PopupPump(&c, 80, 24)
    testing.expect_value(t, [2]int{c.popup.width, c.popup.height}, [2]int{40, 10})
    // the keys are the box's: the prefix and a binding do nothing, Escape closes it
    ClientKey(&c, {code = .CHARACTER, character = 'b', modifiers = {.CTRL}})
    testing.expect_value(t, KeyTableCurrent(&c), "root")
    ClientKey(&c, {code = .ESCAPE})
    testing.expect(t, c.popup.pane == nil)

    testing.expect(t, !CommandRunText(&c, "display-popup -w 81"))
    testing.expect_value(t, c.message, "width too large")

    // a program that ends: `-E` closes the box, `-EE` keeps it after a failure, where Escape closes it
    Ended :: proc(c: ^CommandContext) {
        began: time.Tick = time.tick_now()
        for c.popup.pane != nil && !c.popup.pane.exited && time.tick_since(began) < 10 * time.Second {
            PopupPump(c, 80, 24)
            time.sleep(5 * time.Millisecond)
        }
    }
    testing.expect(t, CommandRunText(&c, "display-popup -E '" + quit + "'"), c.message)
    Ended(&c)
    testing.expect(t, c.popup.pane == nil)
    testing.expect(t, CommandRunText(&c, "display-popup -EE '" + quit + "'"), c.message)
    Ended(&c)
    testing.expect(t, c.popup.pane != nil && c.popup.pane.exit_code == 3)
    ClientKey(&c, {code = .CHARACTER, character = 'x'})
    testing.expect(t, c.popup.pane != nil)
    ClientKey(&c, {code = .ESCAPE})
    testing.expect(t, c.popup.pane == nil)
}
