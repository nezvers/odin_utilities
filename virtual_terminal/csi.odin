package vt

import "core:fmt"
import tui "../terminal_ui"

// A number of a sequence, `fallback` when it was left out or is 0 (for counts: `CSI A` is `CSI 1 A`).
@(private)
Param :: proc(v: ^Vt, index: int, fallback: int = 1) -> int {
    if index >= v.param_count || !v.present[index] || v.params[index] == 0 {
        return fallback
    }
    return v.params[index]
}

// A number where 0 is a real value (the kind of erase, the mode of a report).
@(private)
ParamZero :: proc(v: ^Vt, index: int) -> int {
    if index >= v.param_count {
        return 0
    }
    return v.params[index]
}

@(private)
Reply :: proc(v: ^Vt, text: string) {
    if v.reply_length + len(text) > len(v.replies) {
        return                                           // nobody reads them: better lost than growing
    }
    copy(v.replies[v.reply_length:], text)
    v.reply_length += len(text)
}

// Moves to (x, y) counted on the screen (or in the region when origin mode is on): the cursor stays inside.
@(private)
MoveTo :: proc(v: ^Vt, x: int, y: int) {
    top, bottom: int = 0, v.rows - 1
    if .ORIGIN in v.modes {
        top, bottom = v.top, v.bottom
    }
    v.cursor.x = clamp(x, 0, v.columns - 1)
    v.cursor.y = clamp(y + top, top, bottom)
    v.cursor.pending_wrap = false
}

@(private)
Csi :: proc(v: ^Vt, final: byte) {
    cursor: ^Cursor = &v.cursor
    switch v.marker {
    case '?':
        if final == 'h' || final == 'l' {
            for i in 0 ..< max(v.param_count, 1) {
                PrivateMode(v, v.params[i], final == 'h')
            }
        }
        return
    case '>':
        if final == 'c' {
            Reply(v, "\x1b[>84;0;0c")                    // secondary attributes: as tmux answers
        }
        // modifyOtherKeys: `>4;level m` asks, `>4m` and `>4n` take it back
        if (final == 'm' || final == 'n') && v.params[0] == 4 {
            level: int = v.params[1] if final == 'm' && v.param_count > 1 else 0
            v.extended_keys = level if level == 1 || level == 2 else 0
        }
        return
    case '=', '<':
        return
    }
    if v.intermediate == ' ' {
        if final == 'q' {
            v.cursor_shape = ParamZero(v, 0)
        }
        return
    }
    if v.intermediate == '!' {
        if final == 'p' {                                // DECSTR: soft reset, the screen stays
            v.modes = MODES_START
            v.cursor = {}
            v.top, v.bottom = 0, v.rows - 1
        }
        return
    }
    if v.intermediate != 0 {
        return
    }
    switch final {
    case '@':
        InsertCells(v, VtRow(v, cursor.y), cursor.x, Param(v, 0))
        cursor.pending_wrap = false
    case 'A':
        top: int = v.top if cursor.y >= v.top else 0
        cursor.y = max(cursor.y - Param(v, 0), top)
        cursor.pending_wrap = false
    case 'B', 'e':
        bottom: int = v.bottom if cursor.y <= v.bottom else v.rows - 1
        cursor.y = min(cursor.y + Param(v, 0), bottom)
        cursor.pending_wrap = false
    case 'C', 'a':
        cursor.x = min(cursor.x + Param(v, 0), v.columns - 1)
        cursor.pending_wrap = false
    case 'D':
        cursor.x = max(cursor.x - Param(v, 0), 0)
        cursor.pending_wrap = false
    case 'E':
        cursor.y = min(cursor.y + Param(v, 0), v.bottom if cursor.y <= v.bottom else v.rows - 1)
        cursor.x, cursor.pending_wrap = 0, false
    case 'F':
        cursor.y = max(cursor.y - Param(v, 0), v.top if cursor.y >= v.top else 0)
        cursor.x, cursor.pending_wrap = 0, false
    case 'G', '`':
        MoveTo2(v, Param(v, 0) - 1, cursor.y)
    case 'H', 'f':
        MoveTo(v, Param(v, 1) - 1, Param(v, 0) - 1)
    case 'I':
        TabForward(v, Param(v, 0))
    case 'Z':
        TabBackward(v, Param(v, 0))
    case 'J':
        EraseDisplay(v, ParamZero(v, 0))
    case 'K':
        EraseLine(v, ParamZero(v, 0))
    case 'L':
        // outside the scroll region the lines below the cursor still move, down to the last row of the screen (tmux 3.6; its master ignores
        // the sequence, xterm too); the column stays (xterm returns to the left margin, tmux does not)
        if cursor.y >= v.top && cursor.y <= v.bottom {
            ScrollDown(v, cursor.y, v.bottom, Param(v, 0))
        } else {
            InsertLinesOutside(v, cursor.y, Param(v, 0))
        }
        cursor.pending_wrap = false
    case 'M':
        ScrollRegionDelete(v, cursor.y, v.bottom if cursor.y >= v.top && cursor.y <= v.bottom else v.rows - 1, Param(v, 0))
        cursor.pending_wrap = false
    case 'P':
        DeleteCells(v, VtRow(v, cursor.y), cursor.x, Param(v, 0))
        cursor.pending_wrap = false
    case 'S':
        ScrollUp(v, v.top, v.bottom, Param(v, 0))
    case 'T':
        ScrollDown(v, v.top, v.bottom, Param(v, 0))
    case 'X':
        row: []tui.Cell = VtRow(v, cursor.y)
        ClearCells(v, row, cursor.x, cursor.x + Param(v, 0))
    case 'b':                                            // REP: the last character again
        if v.last_printed != 0 {
            for _ in 0 ..< min(Param(v, 0), 65536) {
                Print(v, v.last_printed)
            }
        }
    case 'c':
        if ParamZero(v, 0) == 0 {
            Reply(v, "\x1b[?1;2c")                       // a VT100 with advanced video, as tmux says
        }
    case 'd':
        MoveTo(v, cursor.x, Param(v, 0) - 1)
    case 'g':
        switch ParamZero(v, 0) {
        case 0:
            v.tabs[cursor.x] = false
        case 3:
            for column in 0 ..< COLUMNS_MAX {
                v.tabs[column] = false
            }
        }
    case 'h', 'l':
        for i in 0 ..< max(v.param_count, 1) {
            switch v.params[i] {
            case 4:
                v.modes = v.modes + {.INSERT} if final == 'h' else v.modes - {.INSERT}
            case 20:
                v.modes = v.modes + {.NEWLINE} if final == 'h' else v.modes - {.NEWLINE}
            }
        }
    case 'm':
        Sgr(v)
    case 'n':
        switch ParamZero(v, 0) {
        case 5:
            Reply(v, "\x1b[0n")
        case 6:
            Reply(v, fmt.tprintf("\x1b[%d;%dR", cursor.y + 1, cursor.x + 1))     // absolute, also in origin mode (as tmux)
        }
    case 'r':
        top: int = Param(v, 0) - 1
        // a bottom of 0 is 1 as in tmux (the region is then too small and nothing happens), a missing one is the last row
        bottom: int = (max(v.params[1], 1) if v.param_count > 1 && v.present[1] else v.rows) - 1
        bottom = min(bottom, v.rows - 1)                 // as tmux: a bottom past the screen is the last row
        if top < bottom {
            v.top, v.bottom = top, bottom
            cursor.x, cursor.y, cursor.pending_wrap = 0, 0, false      // the screen's corner, also in origin mode (as tmux)
        }
    case 's':
        if v.param_count == 0 {
            SaveCursor(v)
        }
    case 'u':
        RestoreCursor(v)
    }
}

// CHA and HPA: a column, the row stays.
@(private)
MoveTo2 :: proc(v: ^Vt, x: int, y: int) {
    v.cursor.x = clamp(x, 0, v.columns - 1)
    v.cursor.y = y
    v.cursor.pending_wrap = false
}

// IL with the cursor outside the scroll region, as tmux 3.6 does it (checked against it, it is not what xterm does): `n` lines are pushed in at `y`,
// only the lines that still fit below move, and as many lines are cleared as moved (at most `n`): a count past the middle of the screen leaves old
// lines behind, a count that does not fit does nothing.
@(private)
InsertLinesOutside :: proc(v: ^Vt, y: int, n: int) {
    moved: int = v.rows - y - n
    if moved <= 0 {
        return
    }
    screen: []tui.Cell = v.alt if v.in_alt else v.main
    columns: int = v.columns
    copy(screen[(y + n) * columns:(y + n + moved) * columns], screen[y * columns:(y + moved) * columns])
    for row in y ..< y + min(n, moved) {
        ClearCells(v, VtRow(v, row), 0, columns)
    }
}

// DL: the lines below move up, blank ones come in at the bottom of the region, nothing goes to the history.
@(private)
ScrollRegionDelete :: proc(v: ^Vt, top: int, bottom: int, n: int) {
    count: int = min(n, bottom - top + 1)
    screen: []tui.Cell = v.alt if v.in_alt else v.main
    columns: int = v.columns
    copy(screen[top * columns:(bottom + 1 - count) * columns], screen[(top + count) * columns:(bottom + 1) * columns])
    for y in bottom + 1 - count ..= bottom {
        ClearCells(v, VtRow(v, y), 0, columns)
    }
}

@(private)
EraseDisplay :: proc(v: ^Vt, kind: int) {
    cursor: Cursor = v.cursor
    // the whole screen (also "from here to the end" at the top left): its used lines scroll into the history instead of being lost
    kept: bool = v.scroll_on_clear && !v.in_alt && (kind == 2 || kind == 0 && cursor.x == 0 && cursor.y == 0)
    if kept {
        HistoryTakeScreen(v)
    }
    switch kind {
    case 0:
        ClearCells(v, VtRow(v, cursor.y), cursor.x, v.columns)
        for y in cursor.y + 1 ..< v.rows {
            ClearCells(v, VtRow(v, y), 0, v.columns)
        }
    case 1:
        for y in 0 ..< cursor.y {
            ClearCells(v, VtRow(v, y), 0, v.columns)
        }
        ClearCells(v, VtRow(v, cursor.y), 0, cursor.x + 1)
    case 2:
        for y in 0 ..< v.rows {
            ClearCells(v, VtRow(v, y), 0, v.columns)
        }
        if !v.in_alt {
            v.history_pullable = 0                       // a screen that was cleared away does not come back when it gets taller
        }
    case 3:
        v.history_head, v.history_count, v.history_pullable = 0, 0, 0
    }
}

// The lines of the screen down to the last one with anything on it, pushed to the history (tmux's `grid_view_clear_history`).
@(private)
HistoryTakeScreen :: proc(v: ^Vt) {
    used: int
    for y in 0 ..< v.rows {
        for cell in VtRow(v, y) {
            if cell != {} {
                used = y + 1
                break
            }
        }
    }
    for y in 0 ..< used {
        HistoryPush(v, VtRow(v, y))
    }
    v.history_pullable = 0                               // a screen that was cleared away does not come back when it gets taller
}

@(private)
EraseLine :: proc(v: ^Vt, kind: int) {
    row: []tui.Cell = VtRow(v, v.cursor.y)
    switch kind {
    case 0:
        ClearCells(v, row, v.cursor.x, v.columns)
    case 1:
        ClearCells(v, row, 0, v.cursor.x + 1)
    case 2:
        ClearCells(v, row, 0, v.columns)
    }
    // a line erased as a whole is no longer the rest of the one above (tmux's `grid_clear_lines`)
    whole: bool = kind == 2 || (kind == 0 && v.cursor.x == 0) || (kind == 1 && v.cursor.x >= v.columns - 1)
    if whole && v.cursor.y > 0 {
        VtRow(v, v.cursor.y - 1)[v.columns - 1].link &~= WRAP_BIT
    }
}

@(private)
PrivateMode :: proc(v: ^Vt, number: int, on: bool) {
    flag :: proc(v: ^Vt, mode: Mode, on: bool) {
        v.modes = v.modes + {mode} if on else v.modes - {mode}
    }
    switch number {
    case 1:
        flag(v, .CURSOR_KEYS, on)
    case 6:
        flag(v, .ORIGIN, on)
        v.cursor.origin = on
        MoveTo(v, 0, 0)
    case 7:
        flag(v, .WRAP, on)
    case 25:
        flag(v, .CURSOR_VISIBLE, on)
    case 47, 1047:
        SwitchScreen(v, on, false)
    case 1049:
        SwitchScreen(v, on, true)
    case 1000:
        flag(v, .MOUSE_CLICK, on)
    case 1002:
        flag(v, .MOUSE_DRAG, on)
    case 1003:
        flag(v, .MOUSE_ANY, on)
    case 1004:
        flag(v, .FOCUS, on)
    case 1006:
        flag(v, .MOUSE_SGR, on)
    case 2004:
        flag(v, .BRACKETED_PASTE, on)
    case 2026:
        flag(v, .SYNC, on)
    }
}

// The alternate screen (full screen programs): `save` is 1049, which also keeps the cursor and clears the screen it shows.
@(private)
SwitchScreen :: proc(v: ^Vt, to_alt: bool, save: bool) {
    // refused both ways: leaving a screen that was never entered would take the cursor to a stale saved place
    if v.no_alternate && !v.in_alt {
        return
    }
    if to_alt == v.in_alt {
        return
    }
    if to_alt {
        if save {
            v.saved_main = v.cursor
        }
        v.in_alt = true
        if save {
            for y in 0 ..< v.rows {
                ClearCells(v, VtRow(v, y), 0, v.columns)
            }
        }
    } else {
        v.in_alt = false
        if save {
            v.cursor = v.saved_main
            v.cursor.x = min(v.cursor.x, v.columns - 1)
            v.cursor.y = min(v.cursor.y, v.rows - 1)
        }
    }
    v.cursor.pending_wrap = false
}

// SGR: the pen. Colors come as `38;5;n`, `38;2;r;g;b` and the colon forms `38:5:n`, `38:2::r:g:b` (with an empty color space) or `38:2:r:g:b`.
@(private)
Sgr :: proc(v: ^Vt) {
    style: ^tui.Style = &v.cursor.style
    count: int = max(v.param_count, 1)
    i: int
    for i < count {
        p: int = v.params[i]
        i += 1
        switch p {
        case 0:
            style^ = {}
        case 1:
            style.attrs += {.BOLD}
        case 2:
            style.attrs += {.DIM}
        case 3:
            style.attrs += {.ITALIC}
        case 4:
            // 4:0 is no underline, any other 4:n is one of the styles: they all show as an underline here
            if i < count && v.colon[i] && v.params[i] == 0 {
                style.attrs -= {.UNDERLINE}
                i += 1
            } else {
                for i < count && v.colon[i] {
                    i += 1
                }
                style.attrs += {.UNDERLINE}
            }
        case 5, 6:
            style.attrs += {.BLINK}
        case 7:
            style.attrs += {.REVERSE}
        case 9:
            style.attrs += {.STRIKE}
        case 21:
            style.attrs += {.UNDERLINE}
        case 22:
            style.attrs -= {.BOLD, .DIM}
        case 23:
            style.attrs -= {.ITALIC}
        case 24:
            style.attrs -= {.UNDERLINE}
        case 25:
            style.attrs -= {.BLINK}
        case 27:
            style.attrs -= {.REVERSE}
        case 29:
            style.attrs -= {.STRIKE}
        case 30 ..= 37:
            style.fg = tui.TuiColorIndexed(u8(p - 30))
        case 38, 48, 58:
            color, used, ok := ExtendedColor(v, i, count)
            i += used
            if ok && p == 38 {
                style.fg = color
            } else if ok && p == 48 {
                style.bg = color
            }                                            // 58 (the color of the underline) is read and dropped
        case 39:
            style.fg = {}
        case 40 ..= 47:
            style.bg = tui.TuiColorIndexed(u8(p - 40))
        case 49:
            style.bg = {}
        case 90 ..= 97:
            style.fg = tui.TuiColorIndexed(u8(p - 90 + 8))
        case 100 ..= 107:
            style.bg = tui.TuiColorIndexed(u8(p - 100 + 8))
        }
    }
}

// The numbers after 38, 48 or 58 starting at `at`: how many were used, and the color if they were complete.
@(private)
ExtendedColor :: proc(v: ^Vt, at: int, count: int) -> (color: tui.Color, used: int, ok: bool) {
    if at >= count {
        return {}, 0, false
    }
    kind: int = v.params[at]
    colon_form: bool = v.colon[at]
    switch kind {
    case 5:
        if at + 1 >= count {
            return {}, count - at, false
        }
        return tui.TuiColorIndexed(u8(clamp(v.params[at + 1], 0, 255))), 2, true
    case 2:
        first: int = at + 1
        // `38:2:colorspace:r:g:b` has one number more than `38;2;r;g;b`
        if colon_form && at + 4 < count && v.colon[at + 4] {
            first += 1
        }
        if first + 2 >= count {
            return {}, count - at, false
        }
        c: tui.Color = tui.TuiColorRgb(u8(clamp(v.params[first], 0, 255)), u8(clamp(v.params[first + 1], 0, 255)), u8(clamp(v.params[first + 2], 0, 255)))
        return c, first + 3 - at, true
    }
    return {}, 1, false
}
