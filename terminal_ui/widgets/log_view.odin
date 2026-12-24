package widgets

import "core:strconv"
import "core:strings"
import "core:fmt"
import "core:testing"
import "core:unicode/utf8"
import tui ".."

// A view of streaming lines (logs, build output, chat) that follows the tail. The lines live in two buffers of the caller: bytes, and one entry
// (start, length) per line, both used as rings. When either is full the oldest lines are dropped, so the log never grows and never allocates.
// A line is always one piece of the byte buffer (a line that would cross its end starts at the front and leaves the rest unused), so it can be
// handed out as a string without a copy.

LOG_QUERY_MAX :: 64                                      // bytes of the filter
LOG_WHEEL_STEP :: 3

LogEntry :: struct {
    start: int,
    length: int,
}

// The zero value holds nothing and refuses every append: call `LogInit` with buffers first.
LogState :: struct {
    data: []u8,
    entries: []LogEntry,
    head: int,                                           // entry of the oldest line
    count: int,                                          // lines kept
    write: int,                                          // where the next line goes in `data`
    appended: int,                                       // lines appended since the start (or LogClear): the number of the next line

    // Where the view is while it is not following the tail: the number of the top line (as counted by `appended`, so it holds still while old
    // lines drop off) and how many of its wrapped rows are scrolled past.
    paused: bool,
    top: int,
    top_row: int,
    unseen: int,                                         // lines appended while paused
    bar: int,                                            // the scrollbar's offset (its identity while dragged)

    query: [LOG_QUERY_MAX]u8,                            // only lines that contain it (ignoring ASCII case) are shown
    query_length: int,
    editing: bool,                                       // the keys type the query

    // A selection made with the mouse (drag with the left button; Shift+drag is the terminal's own selection): cells of the screen, so it is
    // dropped when the view moves. Released: the text goes to the clipboard (OSC 52).
    selecting: bool,                                     // the button is down
    selected: bool,                                      // there is something to show
    sel_from_x, sel_from_y, sel_to_x, sel_to_y: int,
    sel_appended, sel_top, sel_top_row: int,             // what the view was when it began
    sel_copy: bool,                                      // the button went up: copy after drawing
    soft: [LOG_SOFT_ROWS]u8,                             // per row of the body: a wrap ended it (1), with a space dropped (2): a copy joins such rows
}

LOG_SOFT_ROWS :: 256

LogOptions :: struct {
    name: string,                                        // what a screen reader calls the log; "" is "Log"
    wrap: Wrap,                                          // WORD by default; CLIP or ELLIPSIS cut long lines off instead
    markup: bool,                                        // lines carry [markup]; off by default, as log text often has brackets
    scrollbar: bool,                                     // in the rightmost column, when the lines do not fit
    hang: int,                                           // cells the wrapped rows of a line are indented by
}

LogInit :: proc(state: ^LogState, data: []u8, entries: []LogEntry) {
    state^ = {data = data, entries = entries}
}

// Appends `text` as one line per "\n" (a final "\n" does not start an empty line, "\r" before one is dropped). A line longer than the byte
// buffer is cut. False only when the state has no buffers.
LogAppend :: proc(state: ^LogState, text: string) -> bool {
    if len(state.data) == 0 || len(state.entries) == 0 {
        return false
    }
    rest: string = strings.trim_suffix(text, "\n")
    for {
        newline: int = strings.index_byte(rest, '\n')
        line: string = rest if newline < 0 else rest[:newline]
        LogPush(state, strings.trim_suffix(line, "\r"))
        if newline < 0 {
            break
        }
        rest = rest[newline + 1:]
    }
    return true
}

// Lines kept (at most what the entry buffer holds).
LogCount :: proc(state: ^LogState) -> int {
    return state.count
}

// The number of the oldest kept line: lines are numbered from 0 in the order they were appended.
LogFirst :: proc(state: ^LogState) -> int {
    return state.appended - state.count
}

// The line with this number (LogFirst ..< state.appended).
LogText :: proc(state: ^LogState, number: int) -> string {
    entry: LogEntry = state.entries[(state.head + number - LogFirst(state)) % len(state.entries)]
    return string(state.data[entry.start:entry.start + entry.length])
}

// Drops every line and goes back to following the tail; the filter stays.
LogClear :: proc(state: ^LogState) {
    state.head, state.count, state.write, state.appended = 0, 0, 0, 0
    LogFollow(state)
}

// Takes the newest lines away again, from line `number` on (as counted by `state.appended`): for what is drawn anew while it grows, a table say.
LogTruncate :: proc(state: ^LogState, number: int) {
    for state.count > 0 && state.appended > max(number, 0) {
        state.write = state.entries[(state.head + state.count - 1) % len(state.entries)].start
        state.count -= 1
        state.appended -= 1
        state.unseen = max(state.unseen - 1, 0)
    }
}

LogFollow :: proc(state: ^LogState) {
    state.paused = false
    state.unseen = 0
}

@(private)
LogPush :: proc(state: ^LogState, text: string) {
    line: string = text
    if len(line) > len(state.data) {
        cut: int = len(state.data)
        for cut > 0 && !utf8.rune_start(line[cut]) {
            cut -= 1
        }
        line = line[:cut]
    }
    // An empty line takes one byte, so that "the write position is at the oldest line" always means "full".
    need: int = max(len(line), 1)
    if state.count == len(state.entries) {
        LogDropOldest(state)
    }
    for {
        if state.count == 0 {
            state.write = 0
        }
        free: int
        if state.count == 0 {
            free = len(state.data)
        } else {
            oldest: int = state.entries[state.head].start
            if state.write > oldest {
                free = len(state.data) - state.write
                if free < need {
                    state.write = 0                      // go on at the front: [0, oldest) is free
                    free = oldest
                }
            } else {
                free = oldest - state.write
            }
        }
        if free >= need {
            break
        }
        LogDropOldest(state)
    }
    copy(state.data[state.write:], line)
    state.entries[(state.head + state.count) % len(state.entries)] = {state.write, len(line)}
    state.write += need
    state.count += 1
    state.appended += 1
    if state.paused {
        state.unseen += 1
    }
}

@(private)
LogDropOldest :: proc(state: ^LogState) {
    state.head = (state.head + 1) % len(state.entries)
    state.count -= 1
}

// ---- filter ---------------------------------------------------------------------------------------------------------------------------------------------

@(private)
LogQuery :: proc(state: ^LogState) -> string {
    return string(state.query[:state.query_length])
}

@(private)
LogLower :: proc(c: u8) -> u8 {
    return c + 32 if c >= 'A' && c <= 'Z' else c
}

// Where `query` first occurs in `text` (ASCII case ignored), or -1.
@(private)
LogFind :: proc(text: string, query: string) -> int {
    if len(query) == 0 {
        return 0
    }
    for start in 0 ..< len(text) - len(query) + 1 {
        found: bool = true
        for offset in 0 ..< len(query) {
            if LogLower(text[start + offset]) != LogLower(query[offset]) {
                found = false
                break
            }
        }
        if found {
            return start
        }
    }
    return -1
}

@(private)
LogMatches :: proc(state: ^LogState, number: int) -> bool {
    return state.query_length == 0 || LogFind(LogText(state, number), LogQuery(state)) >= 0
}

// The first shown line from `number` on (0 when not filtering: any line), or -1.
@(private)
LogShownFrom :: proc(state: ^LogState, number: int) -> int {
    for n := max(number, LogFirst(state)); n < state.appended; n += 1 {
        if LogMatches(state, n) {
            return n
        }
    }
    return -1
}

// The last shown line up to `number`, or -1.
@(private)
LogShownBefore :: proc(state: ^LogState, number: int) -> int {
    for n := min(number, state.appended - 1); n >= LogFirst(state); n -= 1 {
        if LogMatches(state, n) {
            return n
        }
    }
    return -1
}

// ---- rows -----------------------------------------------------------------------------------------------------------------------------------------------

// What scrolling needs to measure lines: how many rows one takes depends on the width.
@(private)
LogCursor :: struct {
    ui: ^Ui,
    state: ^LogState,
    width: int,
    height: int,
    options: LogOptions,
}

// Writes a line through the pen, with the filter's matches in theme.match (markup lines are written as they are).
@(private)
LogWrite :: proc(p: ^Pen, ui: ^Ui, state: ^LogState, line: string, options: LogOptions, show_matches: bool) {
    if options.markup {
        PenMarkup(p, line)
        return
    }
    query: string = LogQuery(state)
    rest: string = line
    for show_matches && len(query) > 0 {
        at: int = LogFind(rest, query)
        if at < 0 {
            break
        }
        PenWrite(p, rest[:at])
        PenWrite(p, rest[at:at + len(query)], ui.theme.match)
        rest = rest[at + len(query):]
    }
    PenWrite(p, rest)
}

@(private)
LogRows :: proc(c: ^LogCursor, number: int) -> int {
    p: Pen = PenBegin(nil, {0, 0, c.width, 0}, c.ui.glyphs[:], c.options.wrap)
    p.hang = c.options.hang
    LogWrite(&p, c.ui, c.state, LogText(c.state, number), c.options, false)
    PenNewline(&p)
    return max(p.lines, 1)
}

// The top of the view that shows the last line at the bottom.
@(private)
LogAnchor :: proc(c: ^LogCursor) -> (top: int, top_row: int) {
    last: int = LogShownBefore(c.state, c.state.appended - 1)
    if last < 0 {
        return LogFirst(c.state), 0
    }
    rows: int
    n: int = last
    for n >= 0 {
        rows += LogRows(c, n)
        top = n
        if rows >= c.height {
            break
        }
        n = LogShownBefore(c.state, n - 1)
    }
    return top, max(rows - c.height, 0)
}

// Where the view is now.
@(private)
LogTop :: proc(c: ^LogCursor) -> (top: int, top_row: int) {
    state: ^LogState = c.state
    if !state.paused {
        return LogAnchor(c)
    }
    // The line the view holds may have dropped off the ring since.
    if state.top < LogFirst(state) {
        state.top, state.top_row = LogFirst(state), 0
    }
    shown: int = LogShownFrom(state, state.top)
    if shown < 0 {
        LogFollow(state)
        return LogAnchor(c)
    }
    if shown != state.top {
        state.top, state.top_row = shown, 0
    }
    state.top_row = clamp(state.top_row, 0, LogRows(c, state.top) - 1)
    return state.top, state.top_row
}

// Scrolls by `delta` rows (up is negative). Scrolling down to the tail follows it again.
@(private)
LogScroll :: proc(c: ^LogCursor, delta: int) {
    state: ^LogState = c.state
    if !state.paused {
        if delta >= 0 {
            return
        }
        state.top, state.top_row = LogAnchor(c)
        state.paused = true
    }
    top, top_row := LogTop(c)
    moves: int = delta
    for moves < 0 {
        if top_row > 0 {
            top_row -= 1
        } else {
            previous: int = LogShownBefore(state, top - 1)
            if previous < 0 {
                break
            }
            top = previous
            top_row = LogRows(c, top) - 1
        }
        moves += 1
    }
    for moves > 0 {
        if top_row + 1 < LogRows(c, top) {
            top_row += 1
        } else {
            next: int = LogShownFrom(state, top + 1)
            if next < 0 {
                break
            }
            top = next
            top_row = 0
        }
        moves -= 1
    }
    state.top, state.top_row = top, top_row
    LogCheckTail(c)
}

// A view that reached the bottom follows the tail again.
@(private)
LogCheckTail :: proc(c: ^LogCursor) {
    state: ^LogState = c.state
    at, at_row := LogAnchor(c)
    if state.top > at || (state.top == at && state.top_row >= at_row) {
        LogFollow(state)
    }
}

// Puts line `number` (or the next shown one) at the top.
@(private)
LogSeek :: proc(c: ^LogCursor, number: int) {
    state: ^LogState = c.state
    shown: int = LogShownFrom(state, clamp(number, LogFirst(state), max(state.appended - 1, 0)))
    if shown < 0 {
        LogFollow(state)
        return
    }
    state.paused = true
    state.top, state.top_row = shown, 0
    LogCheckTail(c)
}

@(private)
LogNote :: proc(state: ^LogState, buffer: []u8) -> string {
    prefix: string = "↓ "
    copy(buffer, prefix)
    digits: string = strconv.write_int(buffer[len(prefix):], i64(state.unseen), 10)
    suffix: string = " new"
    copy(buffer[len(prefix) + len(digits):], suffix)
    return string(buffer[:len(prefix) + len(digits) + len(suffix)])
}

// Where the "N new lines" note goes: the bottom row of the body, on the right. Empty when there is nothing to say.
@(private)
LogNoteRect :: proc(state: ^LogState, body: tui.Rect) -> tui.Rect {
    if !state.paused || state.unseen <= 0 || body.height <= 0 {
        return {}
    }
    buffer: [48]u8
    width: int = min(TextCells(LogNote(state, buffer[:])) + 2, body.width)
    return {body.x + body.width - width, body.y + body.height - 1, width, 1}
}

// The log. Scrolling up (Up k, PageUp, Home g, the wheel, the scrollbar) holds the view still while lines keep coming and shows how many arrived
// since; End or G, scrolling back to the bottom, or a click on that note follows the tail again. Down j PageDown scroll down. `/` types a
// filter (Enter keeps it, Escape clears it); only lines that contain it, ignoring ASCII case, are shown, with the match in theme.match, and a
// changed filter follows the tail. A click focuses the view; keys work while it is focused.
//
// The scrollbar counts lines, not rows, so a log with long wrapped lines may scroll without one while it has fewer lines than rows.
LogView :: proc(ui: ^Ui, area: tui.Rect, state: ^LogState, options: LogOptions = {}) {
    if area.width <= 0 || area.height <= 0 {
        return
    }
    body: tui.Rect = area
    query_row: tui.Rect
    if (state.editing || state.query_length > 0) && body.height > 1 {
        body, query_row = LogCutBottom(body)
    }
    bar: tui.Rect
    if options.scrollbar && state.count > body.height && body.width > 1 {
        bar, body = tui.TuiRectCutRight(body, 1)
    }
    c: LogCursor = {ui, state, body.width, body.height, options}

    old_query: int = state.query_length
    key_it: EventIter
    for key, index in UiNextKey(ui, state, &key_it) {
        used: bool = true
        page: int = max(c.height - 1, 1)
        filtering: bool = state.editing
        switch {
        case filtering && key.code == .ENTER:
            state.editing = false
        case filtering && key.code == .ESCAPE:
            state.editing, state.query_length = false, 0
        case filtering && key.code == .BACKSPACE:
            if state.query_length > 0 {
                state.query_length -= 1
                for state.query_length > 0 && !utf8.rune_start(state.query[state.query_length]) {
                    state.query_length -= 1
                }
            }
        case filtering && key.code == .CHARACTER && key.modifiers - {.SHIFT} == {}:
            encoded, size := utf8.encode_rune(key.character)
            if state.query_length + size <= LOG_QUERY_MAX {
                copy(state.query[state.query_length:], encoded[:size])
                state.query_length += size
            }
        case key.code == .UP || (!filtering && LogPlain(key, 'k')):
            LogScroll(&c, -1)
        case key.code == .DOWN || (!filtering && LogPlain(key, 'j')):
            LogScroll(&c, 1)
        case key.code == .PAGE_UP:
            LogScroll(&c, -page)
        case key.code == .PAGE_DOWN:
            LogScroll(&c, page)
        case key.code == .HOME || (!filtering && LogPlain(key, 'g')):
            LogSeek(&c, LogFirst(state))
        case key.code == .END || (!filtering && LogPlain(key, 'G')):
            LogFollow(state)
        case !filtering && LogPlain(key, '/'):
            state.editing = true
        case !filtering && key.code == .ESCAPE && state.query_length > 0:
            state.query_length = 0
        case:
            used = false
        }
        if used {
            UiConsume(ui, index)
        }
    }
    if state.query_length != old_query {
        LogFollow(state)
    }

    note: tui.Rect = LogNoteRect(state, body)
    mouse_area: tui.Rect = {area.x, area.y, area.width - bar.width, area.height}
    mouse_it: EventIter
    for mouse, index in UiNextMouse(ui, nil, mouse_area, &mouse_it) {
        #partial switch mouse.kind {
        case .WHEEL_UP:
            LogScroll(&c, -LOG_WHEEL_STEP)
            UiConsume(ui, index)
        case .WHEEL_DOWN:
            LogScroll(&c, LOG_WHEEL_STEP)
            UiConsume(ui, index)
        case .PRESS:
            UiFocus(ui, state)
            state.selected, state.selecting = false, false
            if mouse.button == .LEFT && tui.TuiRectContains(note, mouse.x, mouse.y) {
                LogFollow(state)
                UiConsume(ui, index)
            } else if mouse.button == .LEFT && mouse.modifiers - {.SHIFT} == {} && .SHIFT not_in mouse.modifiers && tui.TuiRectContains(body, mouse.x, mouse.y) {
                state.selecting, ui.active = true, state
                state.sel_from_x, state.sel_from_y, state.sel_to_x, state.sel_to_y = mouse.x, mouse.y, mouse.x, mouse.y
                UiConsume(ui, index)
            }
        }
    }
    sel_it: EventIter
    for mouse, index in UiNextMouse(ui, state, mouse_area, &sel_it) {
        if !state.selecting || ui.active != state {
            break
        }
        #partial switch mouse.kind {
        case .DRAG, .RELEASE:
            state.sel_to_x, state.sel_to_y = clamp(mouse.x, body.x, body.x + body.width - 1), clamp(mouse.y, body.y, body.y + body.height - 1)
            if mouse.kind == .RELEASE {
                state.selecting, ui.active = false, nil
                state.selected = state.sel_to_x != state.sel_from_x || state.sel_to_y != state.sel_from_y
                state.sel_copy = state.selected
                state.sel_appended, state.sel_top, state.sel_top_row = state.appended, state.top, state.top_row
            }
            UiConsume(ui, index)
        }
    }

    top, top_row := LogTop(&c)
    shown: int
    if state.count > 0 {
        p: Pen = PenBegin(ui.t, body, ui.glyphs[:], options.wrap, base = ui.theme.text, scroll = top_row)
        p.hang = options.hang
        state.soft = {}
        p.soft = state.soft[:min(body.height, LOG_SOFT_ROWS)]
        for n := LogShownFrom(state, top); n >= 0 && !PenOverflowed(&p); n = LogShownFrom(state, n + 1) {
            LogWrite(&p, ui, state, LogText(state, n), options, true)
            PenNewline(&p)
            shown += 1
        }
        PenFinish(&p)
    }
    LogSelection(ui, state, body)
    log_range: int = state.count - max(shown, 1)
    UiAccess(ui, {role = .VIEW, name = options.name if options.name != "" else "Log", text = LogQuery(state), value = f32(clamp(f64(top - LogFirst(state)) / f64(log_range), 0, 1)) if log_range > 0 else 0, rect = area, focusable = true, focused = UiFocused(ui, state)})
    if shown == 0 && state.query_length > 0 {
        TextDraw(ui.t, body.x, body.y, "no lines match", ui.theme.muted, body.width)
    }

    if bar.width > 0 {
        offset: int = top - LogFirst(state)
        if state.query_length > 0 {
            DrawScrollTrack(ui, bar, state.count, max(shown, 1), offset, true)
        } else {
            state.bar = offset
            if Scrollbar(ui, bar, state.count, max(shown, 1), &state.bar) {
                LogSeek(&c, LogFirst(state) + state.bar)
            }
        }
    }
    if note.width > 0 {
        buffer: [48]u8
        tui.TuiFill(ui.t, note, ' ', ui.theme.selected)
        TextDraw(ui.t, note.x + 1, note.y, LogNote(state, buffer[:]), ui.theme.selected, note.width - 2)
    }
    if query_row.width > 0 {
        tui.TuiFill(ui.t, query_row, ' ', ui.theme.muted)
        x: int = query_row.x + TextDraw(ui.t, query_row.x, query_row.y, "/", ui.theme.key, query_row.width)
        x += TextDraw(ui.t, x, query_row.y, LogQuery(state), ui.theme.text, query_row.x + query_row.width - x)
        if state.editing && UiFocused(ui, state) {
            tui.TuiCursor(ui.t, x, query_row.y, true)
        }
    }
}

// Shows the selection (reversed in theme.selected) and, when the button just went up, copies its text. The view moving or new lines drop it.
@(private)
LogSelection :: proc(ui: ^Ui, state: ^LogState, body: tui.Rect) {
    if !state.selecting && !state.selected {
        return
    }
    if state.selected && (state.appended != state.sel_appended || state.top != state.sel_top || state.top_row != state.sel_top_row) {
        state.selected, state.sel_copy = false, false
        return
    }
    ax, ay, bx, by: int = state.sel_from_x, state.sel_from_y, state.sel_to_x, state.sel_to_y
    if by < ay || (by == ay && bx < ax) {
        ax, ay, bx, by = bx, by, ax, ay
    }
    t: ^tui.Tui = ui.t
    text: [CLIPBOARD_MAX]byte
    length: int
    for y in ay ..= by {
        first: int = ax if y == ay else body.x
        last: int = bx if y == by else body.x + body.width - 1
        for x in first ..= last {
            if x >= 0 && y >= 0 && x < t.columns && y < t.rows {
                t.back[y * t.columns + x].style = ui.theme.selected
            }
        }
        if state.sel_copy {
            row: string = tui.TuiRowTextRange(t, y, first, last, text[length:])
            row = strings.trim_right(row, " ")
            if y > ay && first == body.x && y - 1 - body.y >= 0 && y - 1 - body.y < LOG_SOFT_ROWS && state.soft[y - 1 - body.y] != 0 {
                row = strings.trim_left(row, " ")        // the indent of a wrapped row is not text
            }
            length += len(row)
            if y < by && length < len(text) {
                // a row that a wrap ended goes on in the next one: the line is copied whole (a space where the wrap dropped one)
                soft: u8 = state.soft[y - body.y] if y - body.y >= 0 && y - body.y < LOG_SOFT_ROWS else 0
                switch soft {
                case 0:
                    text[length] = '\n'
                    length += 1
                case 2:
                    text[length] = ' '
                    length += 1
                }
            }
        }
    }
    if state.sel_copy {
        state.sel_copy = false
        UiCopy(ui, string(text[:length]))
    }
}

// The area above a one row strip at the bottom, and the strip.
@(private)
LogCutBottom :: proc(area: tui.Rect) -> (rest: tui.Rect, strip: tui.Rect) {
    strip, rest = tui.TuiRectCutBottom(area, 1)
    return rest, strip
}

@(private)
LogPlain :: proc(key: tui.Key, character: rune) -> bool {
    return key.code == .CHARACTER && key.character == character && key.modifiers - {.SHIFT} == {}
}

@(test)
LogViewTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 8)
    defer UiRigDestroy(rig)

    data: [64]u8
    entries: [8]LogEntry
    log: LogState
    testing.expect(t, !LogAppend(&log, "nothing to hold it"))
    LogInit(&log, data[:], entries[:])
    frame :: proc(rig: ^UiRig, area: tui.Rect, log: ^LogState, options: LogOptions = {}) {
        UiRigBegin(rig)
        LogView(&rig.ui, area, log, options)
        UiRigEnd(rig)
    }
    area: tui.Rect = {0, 0, 20, 4}

    // lines appear from the top, then the view sticks to the bottom
    LogAppend(&log, "one\ntwo\r\nthree\n")
    testing.expect_value(t, log.count, 3)
    frame(rig, area, &log)
    testing.expect_value(t, UiRigRow(rig, 0), "one")
    testing.expect_value(t, UiRigRow(rig, 2), "three")
    testing.expect_value(t, UiRigRow(rig, 3), "")
    LogAppend(&log, "four")
    LogAppend(&log, "five")
    frame(rig, area, &log)
    testing.expect_value(t, UiRigRow(rig, 0), "two")
    testing.expect_value(t, UiRigRow(rig, 3), "five")

    // scrolling up needs the focus; then the view holds still and counts what arrives
    UiRigKey(rig, .UP)
    frame(rig, area, &log)
    testing.expect(t, !log.paused)
    UiFocus(&rig.ui, &log)
    UiRigKey(rig, .UP)
    frame(rig, area, &log)
    testing.expect(t, log.paused)
    testing.expect_value(t, UiRigRow(rig, 0), "one")
    LogAppend(&log, "six")
    LogAppend(&log, "seven")
    frame(rig, area, &log)
    testing.expect_value(t, UiRigRow(rig, 0), "one")
    testing.expect_value(t, UiRigRow(rig, 3), "four        ↓ 2 new")
    testing.expect_value(t, UiRigCell(rig, 11, 3).style.bg, THEME_DEFAULT.selected.bg)
    // End follows again
    UiRigKey(rig, .END)
    frame(rig, area, &log)
    testing.expect(t, !log.paused && log.unseen == 0)
    testing.expect_value(t, UiRigRow(rig, 3), "seven")
    // the wheel scrolls without focus, down to the tail ends the pause by itself
    UiFocus(&rig.ui, nil)
    UiRigMouse(rig, .WHEEL_UP, 3, 1, .NONE)
    frame(rig, area, &log)
    testing.expect(t, log.paused)
    testing.expect_value(t, UiRigRow(rig, 0), "one")
    UiRigMouse(rig, .WHEEL_DOWN, 3, 1, .NONE)
    frame(rig, area, &log)
    testing.expect(t, !log.paused)
    // a click on the note follows the tail, and focuses
    UiRigKey(rig, .HOME)
    UiFocus(&rig.ui, &log)
    frame(rig, area, &log)
    LogAppend(&log, "eight")
    frame(rig, area, &log)
    testing.expect_value(t, log.unseen, 1)
    UiRigMouse(rig, .PRESS, 18, 3)
    frame(rig, area, &log)
    testing.expect(t, !log.paused)

    // the ring forgets the oldest lines when either buffer is full: 8 entries, 64 bytes
    LogClear(&log)
    for _ in 0 ..< 20 {
        LogAppend(&log, "0123456789")
    }
    testing.expect_value(t, log.count, 6)                // 64 bytes hold six lines of ten
    testing.expect_value(t, log.appended, 20)
    testing.expect_value(t, LogText(&log, 19), "0123456789")
    testing.expect_value(t, LogFirst(&log), 14)
    LogClear(&log)
    for index in 0 ..< 30 {
        LogAppend(&log, "")                                // empty lines: limited by the entries
        _ = index
    }
    testing.expect_value(t, log.count, 8)
    LogClear(&log)
    LogAppend(&log, "abcdefghij")
    LogAppend(&log, "0123456789012345678901234567890123456789012345678901234567890123456789")   // longer than the buffer: cut
    testing.expect_value(t, log.count, 1)
    testing.expect_value(t, len(LogText(&log, 1)), 64)

    // the newest lines taken away again, also across the end of the byte buffer
    small: LogState
    small_bytes: [16]u8
    slots: [8]LogEntry
    LogInit(&small, small_bytes[:], slots[:])
    LogAppend(&small, "aaaaaa\nbbbbbb")
    LogAppend(&small, "cccccc")                          // goes to the front, "aaaaaa" is dropped
    LogTruncate(&small, 2)
    testing.expect(t, LogCount(&small) == 1 && small.appended == 2)
    testing.expect_value(t, LogText(&small, 1), "bbbbbb")
    LogAppend(&small, "dddddd")
    testing.expect_value(t, LogText(&small, 1), "bbbbbb")
    testing.expect_value(t, LogText(&small, 2), "dddddd")

    // wrapped rows indented
    LogClear(&log)
    LogAppend(&log, "> one two three four")
    frame(rig, {0, 0, 9, 4}, &log, {hang = 2})
    testing.expect_value(t, UiRigRow(rig, 0), "> one two")
    testing.expect_value(t, UiRigRow(rig, 1), "  three")
    testing.expect_value(t, UiRigRow(rig, 2), "  four")

    // wrapping, ellipsis, markup
    LogClear(&log)
    LogAppend(&log, "aaaa bbbb cccc dddd")
    frame(rig, {0, 0, 9, 4}, &log)
    testing.expect_value(t, UiRigRow(rig, 0), "aaaa bbbb")
    testing.expect_value(t, UiRigRow(rig, 1), "cccc dddd")
    frame(rig, {0, 0, 9, 4}, &log, {wrap = .ELLIPSIS})
    testing.expect_value(t, UiRigRow(rig, 0), "aaaa bbb…")
    LogClear(&log)
    LogAppend(&log, "[b]bold[/] [1/3]")
    frame(rig, area, &log, {markup = true})
    testing.expect_value(t, UiRigRow(rig, 0), "bold [1/3]")
    testing.expect(t, .BOLD in UiRigCell(rig, 0, 0).style.attrs)
    frame(rig, area, &log)
    testing.expect_value(t, UiRigRow(rig, 0), "[b]bold[/] [1/3]")

    // a wrapped last line stays whole at the bottom; scrolling up goes row by row
    LogClear(&log)
    LogAppend(&log, "first")
    LogAppend(&log, "aaaa bbbb cccc dddd eeee ffff")
    frame(rig, {0, 0, 9, 2}, &log)
    testing.expect_value(t, UiRigRow(rig, 0), "cccc dddd")
    testing.expect_value(t, UiRigRow(rig, 1), "eeee ffff")
    UiRigKey(rig, .PAGE_UP)
    frame(rig, {0, 0, 9, 2}, &log)
    testing.expect_value(t, UiRigRow(rig, 0), "aaaa bbbb")
    testing.expect_value(t, UiRigRow(rig, 1), "cccc dddd")
    UiRigKey(rig, .PAGE_UP)
    frame(rig, {0, 0, 9, 2}, &log)
    testing.expect_value(t, UiRigRow(rig, 0), "first")
    testing.expect_value(t, UiRigRow(rig, 1), "aaaa bbbb")

    // wide characters
    LogClear(&log)
    LogAppend(&log, "世界世界")
    frame(rig, {0, 0, 5, 4}, &log)
    testing.expect_value(t, UiRigRow(rig, 0), "世界")
    testing.expect_value(t, UiRigRow(rig, 1), "世界")

    // the filter: / types, matches show in theme.match, a changed filter follows
    LogClear(&log)
    LogAppend(&log, "Error: disk")
    LogAppend(&log, "info: ok")
    LogAppend(&log, "error again")
    UiFocus(&rig.ui, &log)
    UiRigKey(rig, .CHARACTER, '/')
    UiRigType(rig, "ERR")
    frame(rig, area, &log)
    frame(rig, area, &log)                               // the query row appears one frame after the key
    testing.expect_value(t, UiRigRow(rig, 0), "Error: disk")
    testing.expect_value(t, UiRigRow(rig, 1), "error again")
    testing.expect_value(t, UiRigRow(rig, 3), "/ERR")
    testing.expect(t, .UNDERLINE in UiRigCell(rig, 0, 0).style.attrs)
    testing.expect(t, .UNDERLINE not_in UiRigCell(rig, 6, 0).style.attrs)
    UiRigKey(rig, .BACKSPACE)
    UiRigKey(rig, .ENTER)
    UiRigKey(rig, .CHARACTER, 'j')                       // not typing any more: j scrolls
    frame(rig, area, &log)
    testing.expect_value(t, UiRigRow(rig, 3), "/ER")
    testing.expect(t, !log.editing)
    UiRigKey(rig, .ESCAPE)
    frame(rig, area, &log)
    testing.expect_value(t, UiRigRow(rig, 1), "info: ok")
    UiRigKey(rig, .CHARACTER, '/')
    UiRigType(rig, "zzz")
    frame(rig, area, &log)
    testing.expect_value(t, UiRigRow(rig, 0), "no lines match")

    // a drag selects and copies; the view moving drops the selection
    LogClear(&log)
    log.query_length, log.editing = 0, false
    LogAppend(&log, "alpha beta")
    LogAppend(&log, "gamma")
    frame(rig, area, &log)
    UiRigMouse(rig, .PRESS, 6, 0)
    frame(rig, area, &log)
    UiRigMouse(rig, .DRAG, 2, 1)
    frame(rig, area, &log)
    testing.expect_value(t, UiRigCell(rig, 7, 0).style, THEME_DEFAULT.selected)
    testing.expect(t, UiRigCell(rig, 3, 0).style != THEME_DEFAULT.selected)
    UiRigMouse(rig, .RELEASE, 2, 1)
    frame(rig, area, &log)
    testing.expect_value(t, UiClipboard(&rig.ui), "beta\ngam")
    LogAppend(&log, "more")
    frame(rig, area, &log)
    testing.expect(t, !log.selected)
    // a line that wrapped is copied whole: a space where the wrap dropped one, nothing where it cut a word
    LogClear(&log)
    LogAppend(&log, "alpha beta gamma delta epsilon")
    LogAppend(&log, "abcdefghijklmnopqrstuvwxyz")
    frame(rig, area, &log)
    testing.expect_value(t, UiRigRow(rig, 1), "delta epsilon")
    UiRigMouse(rig, .PRESS, 0, 0)
    frame(rig, area, &log)
    UiRigMouse(rig, .DRAG, 5, 3)
    frame(rig, area, &log)
    UiRigMouse(rig, .RELEASE, 5, 3)
    frame(rig, area, &log)
    testing.expect_value(t, UiClipboard(&rig.ui), "alpha beta gamma delta epsilon\nabcdefghijklmnopqrstuvwxyz")
    // Shift+drag is left to the terminal
    UiRigPush(rig, tui.Mouse{kind = .PRESS, button = .LEFT, x = 0, y = 0, modifiers = {.SHIFT}})
    frame(rig, area, &log)
    testing.expect(t, !log.selecting)

    // a scrollbar when the lines do not fit
    LogClear(&log)
    log.query_length, log.editing = 0, false
    for _ in 0 ..< 6 {
        LogAppend(&log, "line")
    }
    frame(rig, area, &log, {scrollbar = true})
    testing.expect_value(t, UiRigCell(rig, 19, 3).character, '┃')

    // edges: zero size, one column, one row with a filter
    frame(rig, {0, 0, 0, 3}, &log)
    frame(rig, {0, 0, 3, 0}, &log)
    frame(rig, {0, 0, 1, 1}, &log)
    log.query_length = 2
    frame(rig, {0, 0, 5, 1}, &log)
    testing.expect_value(t, rig.screen.clip_count, 0)
}

@(test)
LogViewScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        log: LogState,
        data: [1024]u8,
        entries: [64]LogEntry,
    }
    program: ^Program = new(Program)
    defer free(program)
    LogInit(&program.log, program.data[:], program.entries[:])
    for number in 0 ..< 30 {
        LogAppend(&program.log, fmt.tprintf("line %d", number))
    }
    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        LogView(ui, {0, 0, 20, 5}, &program.log, {name = "Events", scrollbar = true})
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 24, 6)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .VIEW, "Events")
            return ok && node.value == 1 && node.focusable && !node.focused && node.rect == tui.Rect{0, 0, 20, 5}
        }, "the log lists itself, following the tail"),
        Expect(proc(c: ^ScriptContext) -> bool { return RowHas(c, 4, "line 29") }, "the newest line is at the bottom"),
        Expect(proc(c: ^ScriptContext) -> bool { return ThingShown(c, .SCROLLBAR, "Scrollbar") }, "its scrollbar is listed"),
        ClickOn(.VIEW, "Events"),
        Key(.HOME),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { return IsFocused(c, .VIEW, "Events") }, "the click gave it the focus"),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, _ := UiAccessFind(c.ui, .VIEW, "Events")
            return RowHas(c, 0, "line 0") && node.value == 0
        }, "Home shows the first line"),
        Key(.PAGE_DOWN),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { return RowHas(c, 0, "line 4") }, "PageDown moves by a page less one"),
        Key(.END),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, _ := UiAccessFind(c.ui, .VIEW, "Events")
            return RowHas(c, 4, "line 29") && node.value == 1
        }, "End follows the tail again"),
        Scroll(3, 2, -2),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, _ := UiAccessFind(c.ui, .VIEW, "Events")
            return RowHas(c, 0, "line 19") && node.value > 0 && node.value < 1
        }, "the wheel scrolls up six lines"),
        KeyChar('/'),
        Type("12"),
        Key(.ENTER),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, _ := UiAccessFind(c.ui, .VIEW, "Events")
            return TextShown(c, 0, "line 12") && !TextShown(c, 0, "line 11") && node.text == "12"
        }, "the filter keeps the matching lines and the view lists the query"),
        Key(.ESCAPE),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, _ := UiAccessFind(c.ui, .VIEW, "Events")
            return node.text == "" && TextShown(c, 0, "line 29")
        }, "Escape clears the filter"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        testing.expectf(t, false, "step %d: %s", report.failures[index].step, FailureMessage(&report.failures[index]))
    }
    testing.expect(t, report.ok && report.finished)
}
