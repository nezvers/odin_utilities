package mux

// The borders between panes, after screen-redraw.c of tmux 3.6: what a border cell looks like follows from which of its four neighbours are border cells too.
// The edges of the window count as borders, so a line that reaches one stays straight and a line that ends on one makes no corner.

import "core:fmt"
import "core:strings"
import "core:testing"

import tui "../terminal_ui"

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
    rects: [WINDOW_PANES_MAX]tui.Rect,                    // the panes shown, in the order of the list
    panes: [WINDOW_PANES_MAX]int,                        // their places in the list (a zoomed window shows the active one only)
    count: int,
    active: int,                                         // the place of the active pane in `rects`
    status: int,                                         // `pane-border-status`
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
    if b.halves_stacked && b.status == 0 {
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
    sy: int = b.w.layout.sy - (1 if b.status == 2 else 0)        // the last row is the status line of the panes there
    if x > sx || y > sy {
        return false
    }
    if x == sx || y == sy {
        return true
    }
    for i in 0 ..< b.count {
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
    last: int = b.w.layout.sy - 1
    up: bool = y != 0 && CellBorder(b, x, y - 1) if b.status == 1 else y == 0 || CellBorder(b, x, y - 1)
    down: bool = y != last && CellBorder(b, x, y + 1) if b.status == 2 else CellBorder(b, x, y + 1)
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

@(private = "file")
BorderGlyph :: proc(lines: BorderLines, type: CellType, number: int) -> rune {
    switch lines {
    case .SINGLE: return SINGLE_BORDERS[type]
    case .DOUBLE: return DOUBLE_BORDERS[type]
    case .HEAVY: return HEAVY_BORDERS[type]
    case .SIMPLE: return SIMPLE_BORDERS[type]
    case .SPACES: return ' '
    case .NUMBER: return SINGLE_BORDERS[.OUTSIDE] if type == .OUTSIDE else rune('0' + number % 10)
    }
    return ' '
}

@(private = "file")
BordersOf :: proc(w: ^Window) -> Borders {
    b: Borders = {w = w, status = w.layout.status}
    for i in 0 ..< w.count {
        if w.zoomed && i != w.active {
            continue
        }
        if i == w.active {
            b.active = b.count
        }
        b.panes[b.count] = i
        b.rects[b.count] = WindowRect(w, w.panes[i])
        b.count += 1
    }
    return b
}

// The cell at (x, y) on or beyond the right or bottom edge of the window, as it is drawn on a screen larger than the window. `outside`: no line passes it.
BorderOutside :: proc(w: ^Window, x: int, y: int) -> (glyph: rune, outside: bool) {
    b: Borders = BordersOf(w)
    lines: BorderLines = BorderLines(OptionNumber(&w.options, "pane-border-lines"))
    // with the status lines under the panes the row below the window is not an edge any more
    on_edge: bool = x <= w.layout.sx && y <= w.layout.sy - (1 if b.status == 2 else 0)
    type: CellType = TypeOfCell(&b, x, y) if on_edge else .OUTSIDE
    return BorderGlyph(.SINGLE if lines == .NUMBER else lines, type, 0), type == .OUTSIDE
}

// Draws every border cell of the window: `pane-border-lines` and `pane-border-indicators` say how, `active` is the style of the cells that touch the active pane.
// With `pane-border-status` each pane then gets `pane-border-format` on the border over or under it.
BordersDraw :: proc(s: ^Session, w: ^Window, t: ^tui.Tui, origin_x: int, origin_y: int, plain: tui.Style, active: tui.Style) {
    b: Borders = BordersOf(w)
    indicators: int = OptionNumber(&w.options, "pane-border-indicators")      // off, colour, arrows, both
    if b.count == 2 && (indicators == 1 || indicators == 3) {
        b.halves_beside = b.rects[1].x != 0
        b.halves_stacked = b.rects[1].y != 0
    }
    arrows: bool = indicators >= 2
    lines: BorderLines = BorderLines(OptionNumber(&w.options, "pane-border-lines"))
    base_index: int = OptionNumber(&w.options, "pane-base-index")

    // the borders of the marked pane are in reverse video
    marked: int = -1
    for place in 0 ..< b.count {
        if s != nil && s.server != nil && w.panes[b.panes[place]].id == s.server.marked - 1 {
            marked = place
        }
    }

    for y in 0 ..< w.layout.sy {
        for x in 0 ..< w.layout.sx {
            // the pane the cell belongs to: the first one from the active pane on that it is a border of
            owner: int = -1
            inside: bool
            for step in 0 ..< b.count {
                pane: int = (b.active + step) % b.count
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
            side: BorderSide = PaneBorder(&b, b.active, x, y)
            on_active: bool = owner >= 0 && side != .OUTSIDE && side != .INSIDE
            glyph: rune = BorderGlyph(lines, type, b.panes[max(owner, 0)] + base_index)
            if arrows && on_active {
                r: tui.Rect = b.rects[owner]
                if x == r.x + 1 && (type == .LEFTRIGHT || (type == .TOPJOIN && side == .BOTTOM) || (type == .BOTTOMJOIN && side == .TOP)) ||
                   y == r.y + 1 && (type == .TOPBOTTOM || (type == .LEFTJOIN && side == .RIGHT) || (type == .RIGHTJOIN && side == .LEFT)) {
                    glyph = ARROWS[side]
                }
            }
            style: tui.Style = active if on_active else plain
            if marked >= 0 && owner >= 0 {
                if edge: BorderSide = PaneBorder(&b, marked, x, y); edge != .OUTSIDE && edge != .INSIDE {
                    style.attrs ~= {.REVERSE}
                }
            }
            tui.TuiPut(t, origin_x + x, origin_y + y, glyph, style)
        }
    }
    if b.status == 0 {
        return
    }

    // the status lines: border cells, then the text over their start, two columns in from the pane's left edge
    for place in 0 ..< b.count {
        r: tui.Rect = b.rects[place]
        if r.width < 4 {
            continue
        }
        pane: int = b.panes[place]
        format: string = OptionText(PaneOptions(w, w.panes[pane]), "pane-border-format")
        y: int = r.y - 1 if b.status == 1 else r.y + r.height
        style: tui.Style = active if pane == w.active else plain
        for x in r.x + 2 ..< r.x + r.width {
            tui.TuiPut(t, origin_x + x, origin_y + y, BorderGlyph(lines, TypeOfCell(&b, x, y), pane + base_index), style)
        }
        tui.TuiClip(t, tui.TuiRect(origin_x + r.x + 2, origin_y + y, r.width - 2, 1))
        x: int = origin_x + r.x + 2
        for segment in StyleSegments(FormatExpandTime({s, w, pane}, format), style) {
            tui.TuiText(t, x, origin_y + y, segment.text, segment.style)
            x += tui.TuiTextWidth(segment.text)
        }
        tui.TuiClipEnd(t)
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

// `pane-border-status` as tmux 3.6 drew it in a window of 24 x 9: `#` in the second column is the active pane's colour (`R`: reversed too), `b` is blue.
@(test)
PaneStatusTmuxTest :: proc(t: ^testing.T) {
    Case :: struct {
        commands: []string,
        picture: [9][2]string,
    }
    cases: []Case = {
        {{"set -g pane-border-status top"}, {0 = {"──0 x───────────────────", "##R ####################"}}},
        {{"set -g pane-border-status bottom"}, {8 = {"──0 x───────────────────", "##R ####################"}}},
        {{"split-window -v", "set -g pane-border-status top"}, {
            0 = {"──0 x───────────────────", "... ...................."}, 4 = {"──1 x───────────────────", "##R ####################"},
        }},
        {{"split-window -v", "set -g pane-border-status bottom"}, {
            4 = {"──0 x───────────────────", "##. ...................."}, 8 = {"──1 x───────────────────", "##R ####################"},
        }},
        {{"split-window -h", "set -g pane-border-status top"}, {
            {"──0 x───────┬──1 x──────", "... .........##R #######"}, {"            │", "            ."}, {"            │", "            ."},
            {"            │", "            ."}, {"            │", "            ."}, {"            │", "            #"}, {"            │", "            #"},
            {"            │", "            #"}, {"            │", "            #"},
        }},
        {{"split-window -h", "set -g pane-border-status bottom"}, {
            {"            │", "            ."}, {"            │", "            ."}, {"            │", "            ."}, {"            │", "            ."},
            {"            │", "            ."}, {"            │", "            #"}, {"            │", "            #"}, {"            │", "            #"},
            {"──0 x───────┴──1 x──────", "... ........###R #######"},
        }},
        {{"split-window -h", "split-window -v", "set -g pane-border-status top", "set -g pane-border-format '#{pane_index}:#{pane_width}x#{pane_height}'"}, {
            {"──0:12x8────┬──1:11x3───", "........................"}, {"            │", "            ."}, {"            │", "            ."},
            {"            │", "            ."}, {"            ├──2:11x4───", "            ############"}, {"            │", "            #"},
            {"            │", "            #"}, {"            │", "            #"}, {"            │", "            #"},
        }},
        {{"split-window -h", "split-window -v", "split-window -h -t 0", "select-pane -t 2", "set -g pane-border-status bottom",
          "set -g pane-border-format '[#{pane_index}]'", "set -g pane-border-indicators arrows"}, {
            {"      │     │", "      .     #"}, {"      │     →", "      .     #"}, {"      │     │", "      .     #"}, {"      │     │", "      .     #"},
            {"      │     ├─↑[2]──────", "      .     ############"}, {"      │     │", "      .     ."}, {"      │     │", "      .     ."},
            {"      │     │", "      .     ."}, {"──[0]─┴──[1]┴──[3]──────", "........................"},
        }},
        // the splits come after the option here: a pane may be left with no row at all
        {{"set -g pane-border-status top", "split-window -h", "split-window -v", "split-window -v -f -t 0", "select-pane -t 1",
          "set -g pane-border-lines number", "set -g pane-border-format '#[fg=blue]a#[default]b'"}, {
            0 = {"00ab00000000111ab1111111", "..b.........###b########"}, 1 = {"            111ab2222222", "            ###b........"},
            2 = {"            2", "            ."}, 3 = {"            2", "            ."}, 4 = {"33ab33333333333333333333", "..b....................."},
        }},
        {{"split-window -h", "set -g pane-border-status top", "resize-pane -Z"}, {0 = {"──1 x───────────────────", "##R ####################"}}},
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
        testing.expect(t, CommandRunText(&c, "new-session -d -x 24 -y 9; set -g pane-border-format '#{?pane_active,#[reverse],}#{pane_index}#[default] x'"), c.message)
        for text in test.commands {
            testing.expect(t, CommandRunText(&c, text), c.message)
        }
        backend: tui.MemoryBackend
        tui.MemoryBackendInit(&backend, 24, 9, context.temp_allocator)
        screen: tui.Tui
        cells: []tui.Cell = make([]tui.Cell, 24 * 9 * 2, context.temp_allocator)
        output: [8192]byte
        events: [8]tui.Event
        paste: [64]byte
        tui.TuiInit(&screen, {backend = tui.TuiMemoryBackend(&backend), cells = cells, output = output[:], events = events[:], paste = paste[:]})
        defer tui.TuiClose(&screen)
        tui.TuiClear(&screen)
        w: ^Window = c.home.current
        // the panes' own output is left out: only the borders are compared
        r: tui.Rect
        WindowDraw(c.home, w, &screen, 0, 0)
        for row, y in test.picture {
            picture, colours: strings.Builder
            strings.builder_init(&picture, context.temp_allocator)
            strings.builder_init(&colours, context.temp_allocator)
            for x in 0 ..< 24 {
                cell: tui.Cell = screen.back[y * 24 + x]
                inside: bool
                for p, i in w.panes[:w.count] {
                    r = WindowRect(w, p)
                    inside = inside || (!w.zoomed || i == w.active) && x >= r.x && x < r.x + r.width && y >= r.y && y < r.y + r.height
                }
                blank: bool = inside || cell.character == ' ' || cell.character == 0
                green: bool = cell.style.fg == tui.TuiColorIndexed(2)
                colour: rune = 'R' if .REVERSE in cell.style.attrs else '#' if green else 'b' if cell.style.fg == tui.TuiColorIndexed(4) else '.'
                strings.write_rune(&picture, ' ' if blank else cell.character)
                strings.write_rune(&colours, ' ' if blank else colour)
            }
            testing.expect_value(t, fmt.tprintf("%d.%d %s", number, y, strings.trim_right(strings.to_string(picture), " ")), fmt.tprintf("%d.%d %s", number, y, row[0]))
            testing.expect_value(t, fmt.tprintf("%d.%d %s", number, y, strings.trim_right(strings.to_string(colours), " ")), fmt.tprintf("%d.%d %s", number, y, row[1]))
        }
    }
}

// The sizes tmux 3.6 gave for the same commands with the option set: the row of the status line counts in splits, resizing and direction search.
@(test)
PaneStatusSizesTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/k"}
    } else {
        command: []string = {"/bin/sh"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command, sv.history_lines = command, 10
    defer ServerDestroy(&sv)
    bindings: Bindings
    c: CommandContext = {server = &sv, bindings = &bindings, attached = true}
    panes :: proc(c: ^CommandContext) -> string {
        CommandRunText(c, "list-panes -F '#{pane_index}:#{pane_height}@#{pane_top}'")
        text, _ := strings.replace_all(c.message, "\n", " ", context.temp_allocator)
        return text
    }
    testing.expect(t, CommandRunText(&c, "new-session -d -x 24 -y 9; set -g pane-border-status top"), c.message)
    testing.expect(t, CommandRunText(&c, "split-window -v -t 0"), c.message)
    testing.expect_value(t, panes(&c), "0:3@1 1:4@5")
    testing.expect(t, CommandRunText(&c, "split-window -v -t 0"), c.message)
    testing.expect_value(t, panes(&c), "0:1@1 1:1@3 2:4@5")
    testing.expect(t, !CommandRunText(&c, "split-window -v -t 0"))
    testing.expect(t, CommandRunText(&c, "select-layout even-vertical"), c.message)
    testing.expect_value(t, panes(&c), "0:2@1 1:2@4 2:2@7")
    testing.expect(t, CommandRunText(&c, "resize-pane -t 1 -y 3"), c.message)
    testing.expect_value(t, panes(&c), "0:2@1 1:3@4 2:1@8")
    testing.expect(t, CommandRunText(&c, "resize-pane -t 0 -y 3"), c.message)
    testing.expect_value(t, panes(&c), "0:3@1 1:2@5 2:1@8")
    testing.expect(t, CommandRunText(&c, "select-pane -t 0; select-pane -U"), c.message)
    testing.expect_value(t, c.home.current.active, 2)
    testing.expect(t, CommandRunText(&c, "select-pane -D"), c.message)
    testing.expect_value(t, c.home.current.active, 0)
    testing.expect(t, CommandRunText(&c, "set -g pane-border-status bottom"), c.message)
    testing.expect_value(t, panes(&c), "0:4@0 1:2@5 2:0@8")
    testing.expect(t, CommandRunText(&c, "resize-window -y 4"), c.message)
    testing.expect_value(t, panes(&c), "0:1@0 1:1@2 2:0@4")
    testing.expect(t, CommandRunText(&c, "set -gu pane-border-status"), c.message)
    testing.expect_value(t, panes(&c), "0:1@0 1:1@2 2:1@4")
    // a window that cannot shrink to its size keeps the tree's, and a preset fills that
    testing.expect(t, CommandRunText(&c, "new-session -d -s small -x 92 -y 4; set -g pane-border-status top; split-window -v -t small:; resize-window -t small: -y 3"), c.message)
    testing.expect(t, CommandRunText(&c, "select-layout -t small: main-horizontal; list-windows -t small -F '#{window_layout}'"), c.message)
    testing.expect(t, strings.contains(c.message, ",92x4,0,0["), c.message)
}
