package mux

// The borders between panes, after screen-redraw.c of tmux 3.6: what a border cell looks like follows from which of its four neighbours are border cells too.
// The edges of the window count as borders, so a line that reaches one stays straight and a line that ends on one makes no corner.

import "core:fmt"
import "core:strings"
import "core:testing"

import "../tui"

@(private = "file")
BorderSide :: enum {
    OUTSIDE,
    INSIDE,
    LEFT,
    RIGHT,
    TOP,
    BOTTOM,
}

// The shapes of a border cell, in the order of tmux's tables of characters.
@(private = "file")
CellType :: enum {
    INSIDE,
    TOPBOTTOM,
    LEFTRIGHT,
    TOPLEFT,
    TOPRIGHT,
    BOTTOMLEFT,
    BOTTOMRIGHT,
    TOPJOIN,
    BOTTOMJOIN,
    LEFTJOIN,
    RIGHTJOIN,
    JOIN,
    OUTSIDE,
}

// The choices of `pane-border-lines` as the option numbers them
@(private = "file")
BorderLines :: enum {
    SINGLE,
    DOUBLE,
    HEAVY,
    SIMPLE,
    NUMBER,
    SPACES,
}

@(private = "file")
SINGLE_BORDERS := [CellType]rune{.INSIDE = ' ', .TOPBOTTOM = '│', .LEFTRIGHT = '─', .TOPLEFT = '┌', .TOPRIGHT = '┐', .BOTTOMLEFT = '└', .BOTTOMRIGHT = '┘',
    .TOPJOIN = '┬', .BOTTOMJOIN = '┴', .LEFTJOIN = '├', .RIGHTJOIN = '┤', .JOIN = '┼', .OUTSIDE = '·'}

@(private = "file")
DOUBLE_BORDERS := [CellType]rune{.INSIDE = ' ', .TOPBOTTOM = '║', .LEFTRIGHT = '═', .TOPLEFT = '╔', .TOPRIGHT = '╗', .BOTTOMLEFT = '╚', .BOTTOMRIGHT = '╝',
    .TOPJOIN = '╦', .BOTTOMJOIN = '╩', .LEFTJOIN = '╠', .RIGHTJOIN = '╣', .JOIN = '╬', .OUTSIDE = '·'}

@(private = "file")
HEAVY_BORDERS := [CellType]rune{.INSIDE = ' ', .TOPBOTTOM = '┃', .LEFTRIGHT = '━', .TOPLEFT = '┏', .TOPRIGHT = '┓', .BOTTOMLEFT = '┗', .BOTTOMRIGHT = '┛',
    .TOPJOIN = '┳', .BOTTOMJOIN = '┻', .LEFTJOIN = '┣', .RIGHTJOIN = '┫', .JOIN = '╋', .OUTSIDE = '·'}

@(private = "file")
SIMPLE_BORDERS := [CellType]rune{.INSIDE = ' ', .TOPBOTTOM = '|', .LEFTRIGHT = '-', .TOPLEFT = '+', .TOPRIGHT = '+', .BOTTOMLEFT = '+', .BOTTOMRIGHT = '+',
    .TOPJOIN = '+', .BOTTOMJOIN = '+', .LEFTJOIN = '+', .RIGHTJOIN = '+', .JOIN = '+', .OUTSIDE = '.'}

// The arrows of `pane-border-indicators`: on the side of the active pane that a cell is, pointing into the pane
@(private = "file")
ARROWS := [BorderSide]rune{.OUTSIDE = ' ', .INSIDE = ' ', .LEFT = '→', .RIGHT = '←', .TOP = '↓', .BOTTOM = '↑'}

@(private = "file")
Borders :: struct {
    w: ^Window,
    rects: [WINDOW_PANES_MAX]tui.Rect,                    // the panes, in the order of the list
    halves_beside: bool,                                  // two panes side by side that share one border: each has its half of it
    halves_stacked: bool,
}

// Where a cell lies as seen from one pane
@(private = "file")
PaneBorder :: proc(b: ^Borders, pane: int, x: int, y: int) -> BorderSide {
    r: tui.Rect = b.rects[pane]
    ex: int = r.x + r.width
    ey: int = r.y + r.height
    if x >= r.x && x < ex && y >= r.y && y < ey {
        return .INSIDE
    }
    if (r.y == 0 || y >= r.y - 1) && y <= ey {
        if r.x == 0 && x == r.width {
            if !b.halves_beside || y <= r.height / 2 {
                return .RIGHT
            }
        }
        if r.x != 0 {
            if x == r.x - 1 && (!b.halves_beside || y > r.height / 2) {
                return .LEFT
            }
            if x == ex {
                return .RIGHT
            }
        }
    }
    if b.halves_stacked {
        if r.y == 0 && y == r.height && x <= r.width / 2 {
            return .BOTTOM
        }
        if r.y != 0 && y == r.y - 1 && x > r.width / 2 {
            return .TOP
        }
    } else if (r.x == 0 || x >= r.x) && x <= ex {
        if r.y != 0 && y == r.y - 1 {
            return .TOP
        }
        if y == ey {
            return .BOTTOM
        }
    }
    return .OUTSIDE
}

@(private = "file")
CellBorder :: proc(b: ^Borders, x: int, y: int) -> bool {
    sx: int = b.w.layout.sx
    sy: int = b.w.layout.sy
    if x > sx || y > sy {
        return false
    }
    if x == sx || y == sy {
        return true
    }
    for i in 0 ..< b.w.count {
        #partial switch PaneBorder(b, i, x, y) {
        case .INSIDE: return false
        case .OUTSIDE:
        case: return true
        }
    }
    return false
}

@(private = "file")
TypeOfCell :: proc(b: ^Borders, x: int, y: int) -> CellType {
    left: bool = x == 0 || CellBorder(b, x - 1, y)
    right: bool = CellBorder(b, x + 1, y)
    up: bool = y == 0 || CellBorder(b, x, y - 1)
    down: bool = CellBorder(b, x, y + 1)
    switch (8 if left else 0) | (4 if right else 0) | (2 if up else 0) | (1 if down else 0) {
    case 15: return .JOIN
    case 14: return .BOTTOMJOIN
    case 13: return .TOPJOIN
    case 12: return .LEFTRIGHT
    case 11: return .RIGHTJOIN
    case 10: return .BOTTOMRIGHT
    case 9: return .TOPRIGHT
    case 7: return .LEFTJOIN
    case 6: return .BOTTOMLEFT
    case 5: return .TOPLEFT
    case 3: return .TOPBOTTOM
    }
    return .OUTSIDE
}

// Draws every border cell of the window: `pane-border-lines` and `pane-border-indicators` say how, `active` is the style of the cells that touch the active pane.
BordersDraw :: proc(w: ^Window, t: ^tui.Tui, origin_x: int, origin_y: int, plain: tui.Style, active: tui.Style) {
    b: Borders = {w = w}
    for i in 0 ..< w.count {
        b.rects[i] = LayoutRect(w, w.panes[i])
    }
    indicators: int = OptionNumber(&w.options, "pane-border-indicators")      // off, colour, arrows, both
    if w.count == 2 && (indicators == 1 || indicators == 3) {
        b.halves_beside = b.rects[1].x != 0
        b.halves_stacked = b.rects[1].y != 0
    }
    arrows: bool = indicators >= 2
    lines: BorderLines = BorderLines(OptionNumber(&w.options, "pane-border-lines"))
    base_index: int = OptionNumber(&w.options, "pane-base-index")

    for y in 0 ..< w.layout.sy {
        for x in 0 ..< w.layout.sx {
            // the pane the cell belongs to: the first one from the active pane on that it is a border of
            owner: int = -1
            inside: bool
            for step in 0 ..< w.count {
                pane: int = (w.active + step) % w.count
                side: BorderSide = PaneBorder(&b, pane, x, y)
                if side == .OUTSIDE {
                    continue
                }
                inside = side == .INSIDE
                owner = pane
                break
            }
            if inside {
                continue
            }
            type: CellType = .OUTSIDE if owner < 0 else TypeOfCell(&b, x, y)
            side: BorderSide = PaneBorder(&b, w.active, x, y)
            on_active: bool = owner >= 0 && side != .OUTSIDE && side != .INSIDE
            glyph: rune
            switch lines {
            case .SINGLE: glyph = SINGLE_BORDERS[type]
            case .DOUBLE: glyph = DOUBLE_BORDERS[type]
            case .HEAVY: glyph = HEAVY_BORDERS[type]
            case .SIMPLE: glyph = SIMPLE_BORDERS[type]
            case .SPACES: glyph = ' '
            case .NUMBER: glyph = '·' if type == .OUTSIDE else rune('0' + (owner + base_index) % 10)
            }
            if arrows && on_active {
                r: tui.Rect = b.rects[owner]
                if x == r.x + 1 && (type == .LEFTRIGHT || (type == .TOPJOIN && side == .BOTTOM) || (type == .BOTTOMJOIN && side == .TOP)) ||
                   y == r.y + 1 && (type == .TOPBOTTOM || (type == .LEFTJOIN && side == .RIGHT) || (type == .RIGHTJOIN && side == .LEFT)) {
                    glyph = ARROWS[side]
                }
            }
            tui.TuiPut(t, origin_x + x, origin_y + y, glyph, active if on_active else plain)
        }
    }
}

// The pictures and colours that tmux 3.6 drew in a window of 20 x 7 for the same commands: `#` in the second column is a cell in the active pane's colour.
@(test)
BordersTmuxTest :: proc(t: ^testing.T) {
    Case :: struct {
        commands: []string,
        picture: [7][2]string,
    }
    cases: []Case = {
        {{"split-window -h"}, {
            {"          │", "          ."}, {"          │", "          ."}, {"          │", "          ."}, {"          │", "          ."},
            {"          │", "          #"}, {"          │", "          #"}, {"          │", "          #"},
        }},
        {{"split-window -v", "set -w pane-border-indicators both"}, {
            {"", ""}, {"", ""}, {"", ""}, {"────────────────────", "...........#########"}, {"", ""}, {"", ""}, {"", ""},
        }},
        {{"split-window -h", "split-window -v", "split-window -h -t 0", "select-pane -t 2", "set -w pane-border-indicators arrows"}, {
            {"     │    │", "     .    #"}, {"     │    →", "     .    #"}, {"     │    │", "     .    #"}, {"     │    ├─↑───────", "     .    ##########"},
            {"     │    │", "     .    ."}, {"     │    │", "     .    ."}, {"     │    │", "     .    ."},
        }},
        {{"split-window -h", "split-window -v", "split-window -v -f -t 0", "select-pane -t 1", "set -w pane-border-lines heavy"}, {
            {"          ┃", "          #"}, {"          ┣━━━━━━━━━", "          ##########"}, {"          ┃", "          ."},
            {"━━━━━━━━━━┻━━━━━━━━━", "...................."}, {"", ""}, {"", ""}, {"", ""},
        }},
    }
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    for test, number in cases {
        sv: Server
        ServerInit(&sv, context.allocator)
        sv.command, sv.history_lines = command, 10
        defer ServerDestroy(&sv)
        bindings: Bindings
        c: CommandContext = {server = &sv, bindings = &bindings, attached = true}
        testing.expect(t, CommandRunText(&c, "new-session -d -x 20 -y 7"), c.message)
        for text in test.commands {
            testing.expect(t, CommandRunText(&c, text), c.message)
        }
        backend: tui.MemoryBackend
        tui.MemoryBackendInit(&backend, 20, 7, context.temp_allocator)
        screen: tui.Tui
        cells: []tui.Cell = make([]tui.Cell, 20 * 7 * 2, context.temp_allocator)
        output: [4096]byte
        events: [8]tui.Event
        paste: [64]byte
        tui.TuiInit(&screen, {backend = tui.TuiMemoryBackend(&backend), cells = cells, output = output[:], events = events[:], paste = paste[:]})
        defer tui.TuiClose(&screen)
        tui.TuiClear(&screen)
        WindowDraw(c.home, c.home.current, &screen, 0, 0)
        for row, y in test.picture {
            picture, colours: strings.Builder
            strings.builder_init(&picture, context.temp_allocator)
            strings.builder_init(&colours, context.temp_allocator)
            for x in 0 ..< 20 {
                cell: tui.Cell = screen.back[y * 20 + x]
                blank: bool = cell.character == ' ' || cell.character == 0
                strings.write_rune(&picture, ' ' if blank else cell.character)
                strings.write_rune(&colours, ' ' if blank else '#' if cell.style.fg == tui.TuiColorIndexed(2) else '.')
            }
            testing.expect_value(t, fmt.tprintf("%d.%d %s", number, y, strings.trim_right(strings.to_string(picture), " ")), fmt.tprintf("%d.%d %s", number, y, row[0]))
            testing.expect_value(t, fmt.tprintf("%d.%d %s", number, y, strings.trim_right(strings.to_string(colours), " ")), fmt.tprintf("%d.%d %s", number, y, row[1]))
        }
    }
}
