package vt

import "core:unicode/utf8"
import tui "../terminal_ui"
import unicode "../unicode_data"

// A terminal emulator: what a program prints (text, control characters, escape sequences) becomes a grid of `tui.Cell` with a history of the
// lines that scrolled off. It is the other half of `tui`: `tui` parses what a terminal sends (keys), this parses what a program sends (output).
// A multiplexer pane, a terminal program or a test that wants to know what a program put on the screen is built on it.
//
// No allocation: `VtInit` takes the cells, the history and the buffers. One `Vt` is not shared between threads.

PARAMS_MAX :: 24                                         // numbers in one sequence; the rest are dropped
OSC_MAX :: 512                                           // bytes of an operating system command (a title); the rest is dropped
CLIPBOARD_MAX :: 4096                                    // bytes of text a program can put on the clipboard
VT_KEPT_MAX :: 8                                         // copies of cells kept at once (`VtKeepCells`): copy mode of a pane, other views of its history
COLUMNS_MAX :: 1024                                      // tab stops are kept for this many columns

Mode :: enum u8 {
    WRAP,                                                // DECAWM: a character past the last column goes to the next line (on at the start)
    ORIGIN,                                              // DECOM: positions count from the top of the scroll region
    INSERT,                                              // IRM: printing pushes the rest of the line right
    NEWLINE,                                             // LNM: a line feed also returns the cursor
    CURSOR_VISIBLE,                                      // DECTCEM (on at the start)
    CURSOR_KEYS,                                         // DECCKM: the program wants application cursor keys
    KEYPAD,                                              // DECKPAM
    BRACKETED_PASTE,                                     // 2004
    FOCUS,                                               // 1004
    MOUSE_CLICK,                                         // 1000
    MOUSE_DRAG,                                          // 1002
    MOUSE_ANY,                                           // 1003
    MOUSE_SGR,                                           // 1006
    SYNC,                                                // 2026: the program is in the middle of a frame
}

Modes :: bit_set[Mode;u16]

MODES_START :: Modes{.WRAP, .CURSOR_VISIBLE}

Charset :: enum u8 {
    ASCII,
    LINES,                                               // DEC special graphics: box drawing
}

Cursor :: struct {
    x, y: int,
    pending_wrap: bool,                                  // the last column was written: the next character goes to the next line
    style: tui.Style,                                    // the pen
    charsets: [2]Charset,                                // G0 and G1
    shifted: bool,                                       // G1 is in use (SO)
    origin: bool,
}

VtConfig :: struct {
    columns: int,
    rows: int,
    cells: []tui.Cell,                                   // at least 2 * columns * rows: the main screen and the alternate screen
    history: []tui.Cell,                                 // lines * columns (all of it is used as a ring of lines; empty: no history)
    replies: []byte,                                     // what the emulator answers to the program (device attributes, cursor position)
    clusters: []tui.Cluster,                             // optional (at most tui.CLUSTER_POOL_MAX): characters made of several code points; empty: only the first one is kept
    links: []tui.Link,                                   // optional (at most tui.LINK_POOL_MAX): urls of OSC 8 hyperlinks; empty: links are ignored
}

Vt :: struct {
    columns: int,
    rows: int,
    main: []tui.Cell,
    alt: []tui.Cell,
    in_alt: bool,

    history: []tui.Cell,
    history_columns: int,                                // the width the lines were stored with
    history_head: int,                                   // the oldest line
    history_count: int,
    history_pullable: int,                               // of the newest lines of it, how many a taller screen takes back (tmux's `hscrolled`)
    history_total: int,                                  // lines that ever went there

    cursor: Cursor,
    saved: Cursor,                                       // DECSC
    saved_main: Cursor,                                  // the main screen's cursor while the alternate one is shown (1049)
    modes: Modes,
    top, bottom: int,                                    // the scroll region (both rows included)
    tabs: [COLUMNS_MAX]bool,

    // The parser
    state: State,
    params: [PARAMS_MAX]int,
    colon: [PARAMS_MAX]bool,                             // this number was separated from the one before by `:` (a sub parameter)
    present: [PARAMS_MAX]bool,                           // it was written (an empty one is the default)
    param_count: int,
    marker: byte,                                        // `?`, `>`, `=` or `<` right after `CSI`
    intermediate: byte,                                  // one of ` !"#$%&'()*+,-./` before the final byte
    utf8_rune: rune,
    utf8_left: int,
    osc: [OSC_MAX]byte,
    osc_length: int,
    osc_active: bool,                                    // the string being read is an OSC (else DCS, APC, ...)
    osc_rename: bool,                                    // that string is the name of `ESC k`, not an OSC
    last_printed: rune,

    // What the program asked for, for the owner of the emulator to look at
    title: [OSC_MAX]byte,
    title_length: int,
    title_version: int,                                  // grows with every change of the title
    title_locked: bool,                                  // set by the owner: the program may not change the title (tmux's `allow-set-title` off)
    rename: [OSC_MAX]byte,                               // the name of `ESC k name ST` (screen and tmux): the owner decides what it renames
    rename_length, rename_version: int,
    // tmux's passthrough, `DCS tmux; data ST` with every ESC of the data doubled: the data of each is appended here, undoubled. The owner sends it on and
    // sets the length back to 0; what does not fit is dropped (also all of it without a buffer).
    passthrough: []byte,
    passthrough_length: int,
    passthrough_run: int,                                // bytes of the one being read
    dcs_prefix: int,                                     // how much of `tmux;` the control string being read starts with (-1: it does not)
    passing: bool,                                       // it did: everything up to ST is data
    passthrough_full: bool,
    extended_keys: int,                                  // modifyOtherKeys as the program asked (`CSI > 4 ; level m`): 0, 1 or 2
    scroll_on_clear: bool,                               // set by the owner: a cleared main screen goes to the history first (tmux's `scroll-on-clear`)
    no_alternate: bool,                                  // set by the owner: the alternate screen is not entered (tmux's `alternate-screen off`)
    folder: [OSC_MAX]byte,                               // the folder the program says it is in (OSC 7), a plain path
    folder_length: int,
    clipboard: [CLIPBOARD_MAX]byte,                      // what the program asked to copy (OSC 52)
    clipboard_length: int,
    clipboard_version: int,                              // grows with every copy
    bells: int,
    cursor_shape: int,                                   // DECSCUSR
    replies: []byte,
    reply_length: int,

    // Clusters and links: a cell holds an index into these tables (the tables are the emulator's own, `VtDraw` translates to those of a `Tui`)
    clusters: []tui.Cluster,
    cluster_count: int,
    links: []tui.Link,
    link_count: int,
    link: u16,                                           // the link the pen writes with (OSC 8)
    kept: [VT_KEPT_MAX][]tui.Cell,                       // cells owners copied out (`VtKeepCells`): sweeping the tables keeps and renumbers their entries too
    kept_count: int,
    grapheme: unicode.GraphemeState,                     // of the cluster being written
    run: [tui.CLUSTER_RUNES]rune,
    run_count: int,
    run_x, run_y, run_width: int,                        // where the last printed character is: the next code point may belong to it
    run_valid: bool,
}

// A cell no program wrote: the screen starts filled with it.
BLANK :: tui.Cell{}

VtInit :: proc(v: ^Vt, config: VtConfig) -> bool {
    n: int = config.columns * config.rows
    if config.columns < 1 || config.rows < 1 || config.columns > COLUMNS_MAX || len(config.cells) < 2 * n {
        return false
    }
    v^ = {
        columns = config.columns,
        rows = config.rows,
        main = config.cells[:n],
        alt = config.cells[n:2 * n],
        history = config.history,
        history_columns = config.columns,
        replies = config.replies,
        clusters = config.clusters,
        links = config.links,
        modes = MODES_START,
    }
    VtReset(v)
    return true
}

// Everything as at power on (`ESC c`): both screens blank, no history, default modes, tab stops every 8 columns.
VtReset :: proc(v: ^Vt) {
    for &cell in v.main {
        cell = BLANK
    }
    for &cell in v.alt {
        cell = BLANK
    }
    v.in_alt = false
    v.link, v.run_valid = 0, false
    if v.kept_count == 0 {
        v.cluster_count, v.link_count = 0, 0             // else cells copied out still use entries: a full table is swept as usual
    }
    v.history_head, v.history_count, v.history_pullable = 0, 0, 0
    v.cursor = {}
    v.saved = {}
    v.saved_main = {}
    v.modes = MODES_START
    v.top, v.bottom = 0, v.rows - 1
    TabsDefault(v)
    v.state = .GROUND
    v.utf8_left = 0
    v.cursor_shape = 0
    v.extended_keys = 0
    v.passing, v.dcs_prefix = false, -1
}

@(private)
TabsDefault :: proc(v: ^Vt) {
    for column in 0 ..< COLUMNS_MAX {
        v.tabs[column] = column % 8 == 0
    }
}

// The rows of the screen that is shown, `columns` cells each.
VtRow :: proc(v: ^Vt, y: int) -> []tui.Cell {
    screen: []tui.Cell = v.alt if v.in_alt else v.main
    return screen[y * v.columns:(y + 1) * v.columns]
}

VtCell :: proc(v: ^Vt, x: int, y: int) -> tui.Cell {
    return VtRow(v, y)[x]
}

VtModes :: proc(v: ^Vt) -> Modes {
    return v.modes
}

VtTitle :: proc(v: ^Vt) -> string {
    return string(v.title[:v.title_length])
}

// The name of the last `ESC k` (a view into the emulator); `rename_version` says when one came. "" asks for the automatic name again.
VtRename :: proc(v: ^Vt) -> string {
    return string(v.rename[:v.rename_length])
}

// The folder the program last reported with OSC 7 (shells do when told to), "" when it never did.
VtFolder :: proc(v: ^Vt) -> string {
    return string(v.folder[:v.folder_length])
}

// What the program was answered since the last call (bytes for its input: write them to the pty), then forgotten.
VtTakeReplies :: proc(v: ^Vt) -> []byte {
    taken: []byte = v.replies[:v.reply_length]
    v.reply_length = 0
    return taken
}

// A new size. `cells` must hold twice the new size. With `scratch` (at least `VtReflowScratch` cells) the lines that wrapped are joined and cut again at the
// new width, history included, and the cursor stays on its character (reflow.odin). Without it what fits stays where it is (no re-wrapping), the cursor and
// the scroll region are clamped, and the history is kept when the width is the same and dropped otherwise (its lines have the old width).
VtResize :: proc(v: ^Vt, columns: int, rows: int, cells: []tui.Cell, scratch: []tui.Cell = nil) -> bool {
    n: int = columns * rows
    if columns < 1 || rows < 1 || columns > COLUMNS_MAX || len(cells) < 2 * n {
        return false
    }
    new_main: []tui.Cell = cells[:n]
    new_alt: []tui.Cell = cells[n:2 * n]
    for &cell in new_main {
        cell = BLANK
    }
    for &cell in new_alt {
        cell = BLANK
    }
    if len(scratch) >= VtReflowScratch(v) && v.history_columns == v.columns {
        // the main screen and the history are made again at the new width; the alternate screen is cut or padded
        cursor: ^Cursor = &v.saved_main if v.in_alt else &v.cursor
        DoReflow(v, columns, rows, new_main, scratch, cursor)
        // the alternate one loses the lines under its cursor first, then those at the top
        gone: int = max(v.cursor.y + 1 - rows, 0) if v.in_alt else 0
        for y in 0 ..< min(rows, v.rows - gone) {
            width: int = min(columns, v.columns)
            source: int = (y + gone) * v.columns
            copy(new_alt[y * columns:y * columns + width], v.alt[source:source + width])
            FixCut(new_alt[y * columns:(y + 1) * columns], width)
        }
        v.main, v.alt = new_main, new_alt
        v.columns, v.rows = columns, rows
        if v.in_alt {
            v.cursor.x, v.cursor.y = min(v.cursor.x, columns - 1), max(v.cursor.y - gone, 0)
            v.saved_main.x, v.saved_main.y = clamp(v.saved_main.x, 0, columns - 1), clamp(v.saved_main.y, 0, rows - 1)
        } else {
            v.cursor.x, v.cursor.y = clamp(v.cursor.x, 0, columns - 1), clamp(v.cursor.y, 0, rows - 1)
        }
        if v.in_alt {
            v.cursor.pending_wrap = false
        }
        v.saved.x, v.saved.y = clamp(v.saved.x, 0, columns - 1), clamp(v.saved.y, 0, rows - 1)
        v.top, v.bottom = 0, rows - 1
        v.run_valid = false
        return true
    }
    keep: int = min(rows, v.rows)
    // when the screen gets shorter the lines that no longer fit go to the history (the bottom stays), as a terminal does
    drop: int = max(v.rows - rows, 0)
    drop = min(drop, max(v.cursor.y + 1 - rows, 0))
    if !v.in_alt {
        for y in 0 ..< drop {
            HistoryPush(v, v.main[y * v.columns:(y + 1) * v.columns])
        }
    }
    for y in 0 ..< keep {
        source_y: int = y + drop
        if source_y >= v.rows {
            break
        }
        width: int = min(columns, v.columns)
        copy(new_main[y * columns:y * columns + width], v.main[source_y * v.columns:source_y * v.columns + width])
        copy(new_alt[y * columns:y * columns + width], v.alt[source_y * v.columns:source_y * v.columns + width])
        FixCut(new_main[y * columns:(y + 1) * columns], width)
        FixCut(new_alt[y * columns:(y + 1) * columns], width)
    }
    if v.history_columns != columns {
        v.history_head, v.history_count, v.history_pullable = 0, 0, 0
        v.history_columns = columns
    }
    v.main, v.alt = new_main, new_alt
    v.columns, v.rows = columns, rows
    v.cursor.y -= drop
    v.cursor.x = min(v.cursor.x, columns - 1)
    v.cursor.y = clamp(v.cursor.y, 0, rows - 1)
    v.cursor.pending_wrap = false
    v.top, v.bottom = 0, rows - 1
    return true
}

// A wide character cut in half by the new width: blank what is left of it.
@(private)
FixCut :: proc(row: []tui.Cell, width: int) {
    if width > 0 && width <= len(row) && row[width - 1].part == .HEAD {
        row[width - 1] = {character = ' ', style = row[width - 1].style}
    }
}

// ---- history -------------------------------------------------------------------------------------------------------------------------------------------

// How many lines scrolled off the top and are kept (the oldest is 0).
VtHistoryCount :: proc(v: ^Vt) -> int {
    return v.history_count
}

VtHistoryRow :: proc(v: ^Vt, line: int) -> []tui.Cell {
    capacity: int = HistoryCapacity(v)
    slot: int = (v.history_head + line) % capacity
    return v.history[slot * v.history_columns:(slot + 1) * v.history_columns]
}

@(private)
HistoryCapacity :: proc(v: ^Vt) -> int {
    if v.history_columns == 0 {
        return 0
    }
    return len(v.history) / v.history_columns
}

@(private)
HistoryPush :: proc(v: ^Vt, row: []tui.Cell) {
    capacity: int = HistoryCapacity(v)
    if capacity == 0 {
        return
    }
    slot: int
    if v.history_count < capacity {
        slot = (v.history_head + v.history_count) % capacity
        v.history_count += 1
    } else {
        slot = v.history_head
        v.history_head = (v.history_head + 1) % capacity
    }
    copy(v.history[slot * v.history_columns:(slot + 1) * v.history_columns], row)
    v.history_total += 1
    v.history_pullable = min(v.history_pullable + 1, v.history_count)
}

// ---- grid operations ----------------------------------------------------------------------------------------------------------------------------------

// What an erase leaves: a blank in the background color of the pen.
@(private)
Erased :: proc(v: ^Vt) -> tui.Cell {
    return {style = {bg = v.cursor.style.bg}}
}

@(private)
ClearCells :: proc(v: ^Vt, row: []tui.Cell, from: int, to: int) {
    blank: tui.Cell = Erased(v)
    for x in max(from, 0) ..< min(to, len(row)) {
        row[x] = blank
    }
    // a wide character that was cut at either end leaves a half: blank it too
    if from > 0 && from <= len(row) && row[from - 1].part == .HEAD && from < len(row) && row[from].part != .TAIL {
        row[from - 1] = blank
    }
    if to < len(row) && to > 0 && row[to].part == .TAIL {
        row[to] = blank
    }
}

// Moves the lines of the scroll region up by `n`, blank lines come in at the bottom. The top line goes to the history when the region starts at the
// top of the main screen.
@(private)
ScrollUp :: proc(v: ^Vt, top: int, bottom: int, n: int) {
    count: int = min(n, bottom - top + 1)
    if count <= 0 {
        return
    }
    if top == 0 && !v.in_alt {
        for y in 0 ..< count {
            HistoryPush(v, VtRow(v, y))
        }
    }
    screen: []tui.Cell = v.alt if v.in_alt else v.main
    columns: int = v.columns
    copy(screen[top * columns:(bottom + 1 - count) * columns], screen[(top + count) * columns:(bottom + 1) * columns])
    for y in bottom + 1 - count ..= bottom {
        ClearCells(v, VtRow(v, y), 0, columns)
    }
}

@(private)
ScrollDown :: proc(v: ^Vt, top: int, bottom: int, n: int) {
    count: int = min(n, bottom - top + 1)
    if count <= 0 {
        return
    }
    screen: []tui.Cell = v.alt if v.in_alt else v.main
    columns: int = v.columns
    copy(screen[(top + count) * columns:(bottom + 1) * columns], screen[top * columns:(bottom + 1 - count) * columns])
    for y in top ..< top + count {
        ClearCells(v, VtRow(v, y), 0, columns)
    }
}

// A line feed: down one line, scrolling the region when the cursor is on its last line.
@(private)
LineFeed :: proc(v: ^Vt) {
    if v.cursor.y == v.bottom {
        ScrollUp(v, v.top, v.bottom, 1)
    } else if v.cursor.y < v.rows - 1 {
        v.cursor.y += 1
    }
    v.cursor.pending_wrap = false
}

@(private)
ReverseIndex :: proc(v: ^Vt) {
    if v.cursor.y == v.top {
        ScrollDown(v, v.top, v.bottom, 1)
    } else if v.cursor.y > 0 {
        v.cursor.y -= 1
    }
    v.cursor.pending_wrap = false
}

// DEC special graphics: `q` is a horizontal line and so on.
@(rodata)
LINE_DRAWING := [31]rune{
    '◆', '▒', '␉', '␌', '␍', '␊', '°', '±', '␤', '␋', '┘', '┐', '┌', '└', '┼', '⎺',
    '⎻', '─', '⎼', '⎽', '├', '┤', '┴', '┬', '│', '≤', '≥', 'π', '≠', '£', '·',
}

// One printable character at the cursor.
@(private)
Print :: proc(v: ^Vt, character: rune) {
    c: rune = character
    charset: Charset = v.cursor.charsets[1 if v.cursor.shifted else 0]
    if charset == .LINES && c >= 0x60 && c <= 0x7e {
        c = LINE_DRAWING[c - 0x60]
    }
    // A code point that continues the character before it (an accent, a joiner, a skin tone, the second half of a flag) goes into that cell's cluster.
    if v.run_valid && RunContinues(v) {
        if !unicode.GraphemeBreak(&v.grapheme, c) {
            RunExtend(v, c)
            return
        }
    } else {
        v.grapheme = {}
        unicode.GraphemeBreak(&v.grapheme, c)
    }
    v.run_valid = false
    width: int = unicode.RuneWidth(c)
    if width == 0 {
        return                                           // marks and joiners with nothing to belong to have no cell of their own
    }
    if v.cursor.pending_wrap {
        if .WRAP in v.modes {
            VtRow(v, v.cursor.y)[v.columns - 1].link |= WRAP_BIT     // the line goes on in the next row (reflow joins it again)
            v.cursor.x = 0
            LineFeed(v)
        }
        v.cursor.pending_wrap = false
    }
    if width == 2 && v.cursor.x == v.columns - 1 {
        if .WRAP not_in v.modes {
            return
        }
        VtRow(v, v.cursor.y)[v.cursor.x] = {style = {bg = v.cursor.style.bg}, link = WRAP_BIT}      // the half that does not fit stays blank
        v.cursor.x = 0
        LineFeed(v)
    }
    row: []tui.Cell = VtRow(v, v.cursor.y)
    x: int = v.cursor.x
    if .INSERT in v.modes {
        InsertCells(v, row, x, width)
    }
    DetachAt(v, row, x)
    if width == 2 {
        DetachAt(v, row, x + 1)
        row[x] = {character = c, style = v.cursor.style, part = .HEAD, link = v.link}
        row[x + 1] = {character = 0, style = v.cursor.style, part = .TAIL, link = v.link}
    } else {
        row[x] = {character = c, style = v.cursor.style, link = v.link}
    }
    v.last_printed = c
    v.run_valid, v.run[0], v.run_count, v.run_x, v.run_y, v.run_width = true, c, 1, x, v.cursor.y, width
    if x + width >= v.columns {
        v.cursor.x = v.columns - 1
        v.cursor.pending_wrap = true
    } else {
        v.cursor.x = x + width
    }
}

// Overwriting one half of a wide character blanks the other half.
@(private)
DetachAt :: proc(v: ^Vt, row: []tui.Cell, x: int) {
    switch row[x].part {
    case .TAIL:
        if x > 0 {
            row[x - 1] = {character = ' ', style = row[x - 1].style}
        }
    case .HEAD:
        if x + 1 < len(row) {
            row[x + 1] = {character = ' ', style = row[x + 1].style}
        }
    case .NARROW:
    }
}

@(private)
InsertCells :: proc(v: ^Vt, row: []tui.Cell, x: int, count: int) {
    n: int = min(count, len(row) - x)
    if n <= 0 {
        return
    }
    copy(row[x + n:], row[x:len(row) - n])
    for i in x ..< x + n {
        row[i] = Erased(v)
    }
    FixCut(row, len(row))
}

// ICH (n blanks pushed in) is `InsertCells`; DCH (n cells removed, blanks come in from the right):
@(private)
DeleteCells :: proc(v: ^Vt, row: []tui.Cell, x: int, count: int) {
    n: int = min(count, len(row) - x)
    if n <= 0 {
        return
    }
    copy(row[x:], row[x + n:])
    for i in len(row) - n ..< len(row) {
        row[i] = Erased(v)
    }
    if x > 0 && row[x - 1].part == .HEAD && row[x].part != .TAIL {
        row[x - 1] = Erased(v)
    }
    if row[x].part == .TAIL {
        row[x] = Erased(v)
    }
}

// The text of a row, for tests and for copying: wide characters once, trailing blanks cut.
VtRowText :: proc(v: ^Vt, y: int, allocator := context.temp_allocator) -> string {
    return CellsText(VtRow(v, y), allocator)
}

VtHistoryText :: proc(v: ^Vt, line: int, allocator := context.temp_allocator) -> string {
    return CellsText(VtHistoryRow(v, line), allocator)
}

@(private)
CellsText :: proc(row: []tui.Cell, allocator := context.temp_allocator) -> string {
    runes: [dynamic]rune = make([dynamic]rune, allocator)
    for cell in row {
        if cell.part == .TAIL {
            continue
        }
        append(&runes, ' ' if cell.character == 0 else cell.character)
    }
    for len(runes) > 0 && runes[len(runes) - 1] == ' ' {
        pop(&runes)
    }
    return string_from_runes(runes[:], allocator)
}

@(private)
string_from_runes :: proc(runes: []rune, allocator := context.temp_allocator) -> string {
    bytes: [dynamic]byte = make([dynamic]byte, allocator)
    for r in runes {
        encoded, size := utf8.encode_rune(r)
        append(&bytes, ..encoded[:size])
    }
    return string(bytes[:])
}

// What the program copied last with OSC 52 (a view into the emulator: valid until the next write); `clipboard_version` says when it changed.
VtClipboard :: proc(v: ^Vt) -> string {
    return string(v.clipboard[:v.clipboard_length])
}

// Decodes the base64 of an OSC 52. Anything that is not valid base64, longer than the buffer, or a question mark leaves the clipboard alone.
@(private)
ClipboardSet :: proc(v: ^Vt, data: string) {
    if data == "?" {
        return
    }
    decoded: [CLIPBOARD_MAX]byte                         // the clipboard keeps its text when the data turns out to be bad
    bits, count, length: int
    for b in transmute([]u8)data {
        digit: int
        switch {
        case b >= 'A' && b <= 'Z':
            digit = int(b - 'A')
        case b >= 'a' && b <= 'z':
            digit = int(b - 'a') + 26
        case b >= '0' && b <= '9':
            digit = int(b - '0') + 52
        case b == '+' || b == '-':
            digit = 62
        case b == '/' || b == '_':
            digit = 63
        case b == '=':
            continue
        case:
            return
        }
        bits = bits << 6 | digit
        count += 6
        if count >= 8 {
            count -= 8
            if length >= len(decoded) {
                return
            }
            decoded[length] = u8(bits >> uint(count) & 0xff)
            length += 1
        }
    }
    copy(v.clipboard[:length], decoded[:length])
    v.clipboard_length = length
    v.clipboard_version += 1
}

// Forgets the lines that scrolled off (tmux's `clear-history`).
VtClearHistory :: proc(v: ^Vt) {
    v.history_head, v.history_count, v.history_pullable = 0, 0, 0
}
