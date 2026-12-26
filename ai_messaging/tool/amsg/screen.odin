package main

import "base:runtime"

import "core:crypto"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import ai "../.."
import p2p "../../../peer_to_peer"
import tui "../../../terminal_ui"
import widgets "../../../terminal_ui/widgets"

// What a person sees in a terminal: the log above (everything the program prints, scrollable), a line to type in under it, a status bar, and a
// modal when the agent asks before it runs or changes something. It is the `tui` library with its widgets (`LogView`, `TextArea`, `StatusBar`,
// `Modal`); the program prints through `Printfln` and friends as before, those end here (`ScreenWrite`). Only in a real terminal and without
// --json, --compact, --headless and --ask: a pipe, an agent or `AMSG_PLAIN_INPUT=1` keep the plain lines on stdin and stdout.
//
// One thread: `ScreenFrame` runs in the main loop (it replaces the pause between rounds), so nothing needs a lock.

COLUMNS_MAX :: 320                                       // a bigger terminal is cut
ROWS_MAX :: 100
INPUT_ROWS_MAX :: 6                                      // the typing area grows with the text up to this
LOG_BYTES :: 512 * 1024
LOG_LINES :: 8192
PARTIAL_MAX :: 16 * 1024
QUESTION_MAX :: 4096
HISTORY_SLOTS :: 64
HISTORY_ENTRY :: 2048                                    // a longer message is not kept for Up
PROMPT :: "> "
THOUGHT_ROWS_MAX :: 3
TABLE_ROWS_MAX :: 128
TABLES_KEPT :: 32                                        // that are drawn again when the window changes its width
TABLE_STORE :: 64 * 1024                                 // bytes of their rows
// the look of Claude Code: its orange marks the agent, what the person typed sits on a grey band
AGENT_COLOR :: "#d77757"
CODE_COLOR :: "#b1b9f9"
TYPED_STYLE :: "#e6e6e6 on #3a3a3a"

// A table that is in the log, with what it takes to draw it again: `mark`, then its rows joined by line breaks, in `Screen.table_store`.
TableKept :: struct {
    line: int,                                           // its first line in the log
    lines: int,
    start, mark, length: int,                            // in the store: the whole entry, and how much of it is the mark
    first: bool,                                         // it begins the answer: the mark goes to its first line
}

Screen :: struct {
    active: bool,
    terminal: tui.Tui,
    backend: tui.NativeBackend,
    ui: widgets.Ui,
    cells: [2 * COLUMNS_MAX * ROWS_MAX]tui.Cell,
    output: [16 * 1024]byte,
    events: [256]tui.Event,
    paste: [MAX_LINE]byte,
    clusters: [512]tui.Cluster,
    links: [16]tui.Link,

    log: widgets.LogState,
    log_data: [LOG_BYTES]u8,
    log_entries: [LOG_LINES]widgets.LogEntry,
    partial: [PARTIAL_MAX]u8,                            // the line that is being written (an answer comes in pieces)
    partial_length: int,
    agent_block: bool,                                   // what is printed now is an agent's text (`ScreenAgentBegin`)
    agent_first: bool,                                   // and its first line is still to come
    agent_appended: int,                                 // `log.appended` after the last line of an agent's text: nothing came in between while equal
    agent_fenced: bool,                                  // inside ``` of that text
    agent_prefix: [160]u8,                               // what the plain output starts it with, not shown
    agent_prefix_length: int,
    agent_label: [160]u8,                                // who, for another member's agent
    agent_label_length: int,

    log_width: int,                                      // cells of the log's rows
    drawn_width: int,                                    // what the tables in the log were drawn for
    tables: [TABLES_KEPT]TableKept,                      // oldest first
    table_count: int,
    table_store: [TABLE_STORE]u8,
    table_used: int,
    table: [16 * 1024]u8,                                // the rows of the table an agent is writing, one after the other
    table_ends: [TABLE_ROWS_MAX]int,
    table_rows: int,
    table_line: int,                                     // the log line the table starts at
    table_first: bool,                                   // it is the first thing of the answer: the dot goes to it
    reading: bool,                                       // the tool call shown last was a Read: only the count of its lines is shown
    folder: [1024]u8,                                    // the agent's folder, absolute: paths in it are shown from there
    folder_length: int,
    busy: bool,                                          // an agent works on an answer
    busy_since: time.Tick,

    input: widgets.TextAreaState,
    input_text: [MAX_LINE]u8,
    input_undo: [16 * 1024]u8,

    question: [QUESTION_MAX]u8,                          // the box the session printed, for the modal
    question_length: int,
    question_open: bool,
    question_tick: time.Tick,                            // when it came: Enter answers only after a moment
    quit_armed: bool,                                    // Ctrl+C was pressed once (`ScreenQuitPress`)
    quit_tick: time.Tick,
    stamp_next: bool,                                    // the next plain line gets the time in front (`ScreenStamp`)
    settings_open: bool,                                 // the settings page is shown (`ScreenSettings`)
    settings: SettingsState,
    buttons: [9]widgets.ButtonState,                     // 0..5: two for each waiting request (`ScreenAsks`), 6..8: the answers of the question box

    history: [HISTORY_SLOTS][HISTORY_ENTRY]u8,
    history_lengths: [HISTORY_SLOTS]int,
    history_count: int,
    history_head: int,                                   // the slot of the oldest
    browsing: int,                                       // -1: not browsing, else how many steps back from the newest
    draft: [MAX_LINE]u8,
    draft_length: int,
    history_path: string,

    // Completion of the typed command (complete.odin): the candidates for the word before the cursor, kept (copied) until the text changes
    cand: [COMPLETE_MAX]Candidate,
    cand_count: int,
    cand_buffer: [16 * 1024]u8,
    cand_used: int,
    cand_start: int,                                     // where the word that is completed starts
    cand_hash: u64,                                      // of the text and cursor the candidates are for
    cycling: bool,                                       // Tab went through the candidates: the word is the one picked
    cycle_index: int,
    cycle_length: int,                                   // bytes of the picked candidate in the text
    lists: Lists,                                        // what the program knows this frame (temp memory), for candidates found in the middle of it
    hidden_hash: u64,                                    // Escape closed the list for this text

    answered: bool,                                      // an answer is on its way: the question stays until the session has taken it
}

scr: Screen

// Takes the terminal over when this is a person at a terminal. False: plain lines (stdin and stdout) go on.
ScreenStart :: proc() -> bool {
    if json_mode || compact_mode || headless || ask_text != "" || os.get_env("AMSG_PLAIN_INPUT", context.temp_allocator) != "" {
        return false
    }
    _, ok := tui.TuiInit(&scr.terminal, {
        backend = tui.TuiNativeBackend(&scr.backend),
        options = {.ALT_SCREEN, .BRACKETED_PASTE, .KITTY_KEYBOARD, .SYNC_UPDATE, .QUERY, .MOUSE},    // the mouse is on (Ctrl+T gives the terminal's own selection back)
        cells = scr.cells[:], output = scr.output[:], events = scr.events[:], paste = scr.paste[:], clusters = scr.clusters[:], links = scr.links[:],
    })
    if !ok {
        return false
    }
    widgets.UiInit(&scr.ui, &scr.terminal)
    widgets.LogInit(&scr.log, scr.log_data[:], scr.log_entries[:])
    widgets.TextAreaInit(&scr.input, scr.input_text[:], scr.input_undo[:])
    widgets.UiFocus(&scr.ui, &scr.input)
    scr.browsing = -1
    scr.active = true
    scr.history_path = HistoryLoad()
    return true
}

// Gives the terminal back (every way out of the program goes through `Exit`).
ScreenStop :: proc() {
    if scr.active {
        scr.active = false
        tui.TuiClose(&scr.terminal)
    }
}

// What the program prints: whole lines go to the log, the rest waits in `partial` (shown above the typing area) until its line ends.
ScreenWrite :: proc(text: string) {
    rest: string = text
    for len(rest) > 0 {
        newline: int = strings.index_byte(rest, '\n')
        piece: string = rest if newline < 0 else rest[:newline]
        room: int = len(scr.partial) - scr.partial_length
        take: int = min(len(piece), room)
        for take > 0 && take < len(piece) && piece[take] & 0xC0 == 0x80 {
            take -= 1                                    // not in the middle of a character
        }
        copy(scr.partial[scr.partial_length:], piece[:take])
        scr.partial_length += take
        if newline < 0 {
            break
        }
        ScreenLine(string(scr.partial[:scr.partial_length]), scr.agent_block)
        scr.partial_length = 0
        rest = rest[newline + 1:]
    }
}

// What is printed until `ScreenAgentEnd` is an agent's text: its first line starts with `prefix` (for the plain output), `label` says whose it is.
ScreenAgentBegin :: proc(prefix: string, label: string) {
    scr.agent_block, scr.agent_first, scr.agent_fenced = true, true, false
    scr.table_rows = 0
    scr.agent_prefix_length = copy(scr.agent_prefix[:], prefix)
    scr.agent_label_length = copy(scr.agent_label[:], label)
}

// The next piece of a long reply: true when it goes on under the last one (no mark, no empty line, a ``` block or a table stays open), false
// when something else was printed since and it needs `ScreenAgentBegin`.
ScreenAgentContinue :: proc() -> bool {
    if scr.active && scr.agent_appended != scr.log.appended {
        return false
    }
    scr.agent_block, scr.agent_first = true, false
    return true
}

ScreenAgentEnd :: proc() {
    scr.agent_block = false
}

// A line of an agent's text with the little of Markdown a terminal shows well: `code`, ``` blocks, **bold** and headings. Temp memory.
AgentMarkup :: proc(line: string, fenced: ^bool) -> string {
    trimmed: string = strings.trim_left_space(line)
    if strings.has_prefix(trimmed, "```") {
        fenced^ = !fenced^
        return fmt.tprintf("[dim]%s[/]", MarkupEscape(line))
    }
    if fenced^ {
        return fmt.tprintf("[%s]%s[/]", CODE_COLOR, MarkupEscape(line))
    }
    if strings.has_prefix(trimmed, "#") && strings.has_prefix(strings.trim_left(trimmed, "#"), " ") {
        return fmt.tprintf("[b]%s[/]", MarkupEscape(strings.trim_left_space(strings.trim_left(trimmed, "#"))))
    }
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    plain: int                                           // where the text that has no style yet starts
    for i := 0; i < len(line); {
        mark: string = "`" if line[i] == '`' else "**" if strings.has_prefix(line[i:], "**") else ""
        if mark != "" {
            // a mark without its other end is just text
            if length := strings.index(line[i + len(mark):], mark); length > 0 {
                strings.write_string(&out, MarkupEscape(line[plain:i]))
                fmt.sbprintf(&out, "[%s]%s[/]", CODE_COLOR if mark == "`" else "b", MarkupEscape(line[i + len(mark):][:length]))
                i += 2 * len(mark) + length
                plain = i
                continue
            }
            i += len(mark)
            continue
        }
        i += 1
    }
    strings.write_string(&out, MarkupEscape(line[plain:]))
    return strings.to_string(out)
}

// A tool call as Claude Code titles it: "run: git status" is Bash(git status). "" when it is none of the calls known. Temp memory.
ActionTitle :: proc(line: string) -> string {
    rest: string = strings.trim_prefix(strings.trim_prefix(line, "agent: "), "agent ")
    for call in ([?][2]string{{"run: ", "Bash"}, {"read ", "Read"}, {"change ", "Update"}, {"write ", "Write"}, {"append to ", "Append"}, {"list ", "List"}, {"search for ", "Search"}, {"search ", "Search"}, {"find files ", "Glob"}}) {
        if strings.has_prefix(rest, call[0]) {
            return fmt.tprintf("%s(%s)", call[1], strings.trim_space(rest[len(call[0]):]))
        }
    }
    return ""
}

// `text` with the paths below `folder` written from there, as Claude Code shows them. Temp memory.
ShortPaths :: proc(text: string, folder: string) -> string {
    if folder == "" {
        return text
    }
    out: string = text
    for separator in ([2]string{"/", "\\"}) {
        out, _ = strings.replace_all(out, strings.concatenate({folder, separator}, context.temp_allocator), "", context.temp_allocator)
    }
    return out
}

// "Read 3 lines" for what a Read gave back (its numbered lines, cut by `ViewLines` with the count of the rest).
ReadSummary :: proc(text: string) -> string {
    rest: string = text
    lines, empty: int
    for line in strings.split_lines_iterator(&rest) {
        if strings.has_prefix(line, "(") && strings.has_suffix(line, " more lines)") {
            more, _ := strconv.parse_int(line[1:len(line) - len(" more lines)")])
            lines += more
            continue
        }
        lines += 1
        // the empty line behind the last line break of a file
        empty = empty + 1 if strings.trim_left(line, " 0123456789\t→") == "" else 0
    }
    lines -= min(empty, 1)
    return fmt.tprintf("Read %d %s", lines, "line" if lines == 1 else "lines")
}

// The folder the paths of the agent's calls are shown from: where your own agent works, or the folder a borrowed one works in here.
ScreenFolder :: proc() {
    folder: string = session.embed.folder if session.embed.borrow != .NONE else session.config.agent_dir
    full, error := os.get_absolute_path(folder if folder != "" else ".", context.temp_allocator)
    scr.folder_length = copy(scr.folder[:], full if error == nil else "")
}

// What a tool call of the agent does: a green dot and its name, and under it the lines that change.
ScreenAction :: proc(text: string) {
    if widgets.LogCount(&scr.log) > 0 {
        widgets.LogAppend(&scr.log, "")
    }
    rest: string = ShortPaths(text, string(scr.folder[:scr.folder_length]))
    first: bool = true
    for line in strings.split_lines_iterator(&rest) {
        if first {
            first = false
            title: string = ActionTitle(line)
            scr.reading = strings.has_prefix(title, "Read(")
            name, _, argument := strings.partition(title, "(")
            if title == "" {
                // (a space that does not break: a long name must not leave the dot alone on its line)
                widgets.LogAppend(&scr.log, fmt.tprintf("[green]●[/]\u00a0%s", MarkupEscape(strings.trim_prefix(line, "agent: "))))
            } else {
                widgets.LogAppend(&scr.log, fmt.tprintf("[green]●[/]\u00a0[b]%s[/](%s", name, MarkupEscape(argument)))
            }
            continue
        }
        color: string = "red" if strings.has_prefix(line, "- ") else "green" if strings.has_prefix(line, "+ ") else "dim"
        widgets.LogAppend(&scr.log, fmt.tprintf("     [%s]%s[/]", color, MarkupEscape(line)))
    }
}

// The start of what a call gave back, under it.
ScreenOutput :: proc(text: string) {
    rest: string = ShortPaths(text, string(scr.folder[:scr.folder_length]))
    if scr.reading && text != ai.AGENT_INTERRUPTED && !strings.has_prefix(text, "error") {
        rest = ReadSummary(text)
    }
    scr.reading = false
    mark: string = "  ⎿  "
    for line in strings.split_lines_iterator(&rest) {
        widgets.LogAppend(&scr.log, fmt.tprintf("[dim]%s%s[/]", mark, MarkupEscape(line)))
        mark = "     "
    }
}

// What the first line of an agent's text starts with: the orange dot, and whose it is. Temp memory.
@(private = "file")
AgentMark :: proc() -> string {
    return fmt.tprintf("[%s]●[/] [dim]%s[/]", AGENT_COLOR, MarkupEscape(string(scr.agent_label[:scr.agent_label_length])))
}

@(private = "file")
TableAdd :: proc(row: string) {
    start: int = scr.table_ends[scr.table_rows - 1] if scr.table_rows > 0 else 0
    // too long a table stays as written from here on
    if scr.table_rows >= TABLE_ROWS_MAX || start + len(row) > len(scr.table) {
        return
    }
    copy(scr.table[start:], row)
    scr.table_ends[scr.table_rows] = start + len(row)
    scr.table_rows += 1
}

// Puts the table in place of the lines it has in the log so far, once it is one.
@(private = "file")
TableShow :: proc() {
    // (a row that did not fit above is in the log already, below the table)
    if scr.table_rows < 2 || scr.table_rows >= TABLE_ROWS_MAX {
        return
    }
    text: strings.Builder = strings.builder_make(context.temp_allocator)
    for i in 0 ..< scr.table_rows {
        fmt.sbprintf(&text, "%s%s", "\n" if i > 0 else "", string(scr.table[scr.table_ends[i - 1] if i > 0 else 0:scr.table_ends[i]]))
    }
    rows: []string = strings.split_lines(strings.to_string(text), context.temp_allocator)
    if !TableDelimiter(rows[1], rows[0]) {
        return
    }
    mark: string = AgentMark()
    block: []string = TableBlock(rows, mark, scr.table_first, scr.log_width)
    widgets.LogTruncate(&scr.log, scr.table_line)
    for line in block {
        widgets.LogAppend(&scr.log, line)
    }
    TableKeep({line = scr.table_line, lines = len(block), first = scr.table_first}, mark, strings.to_string(text))
}

// The lines a table has in the log for a width: drawn, or as written when there is no room for that. Temp memory.
@(private = "file")
TableBlock :: proc(rows: []string, mark: string, first: bool, width: int) -> []string {
    lines, ok := TableLines(rows, (width if width > 0 else 80) - 2)
    if !ok {
        fenced: bool
        lines = make([]string, len(rows), context.temp_allocator)
        for row, i in rows {
            lines[i] = AgentMarkup(row, &fenced)
        }
    }
    block: []string = make([]string, len(lines), context.temp_allocator)
    for line, i in lines {
        block[i] = fmt.tprintf("%s%s", mark if i == 0 && first else "  ", line)
    }
    return block
}

// Remembers a table; one of the same line is the same table, grown. The oldest are forgotten when there is no room.
@(private = "file")
TableKeep :: proc(table: TableKept, mark: string, rows: string) {
    if scr.table_count > 0 && scr.tables[scr.table_count - 1].line == table.line {
        scr.table_count -= 1
        scr.table_used = scr.tables[scr.table_count].start
    }
    need: int = len(mark) + len(rows)
    if need > len(scr.table_store) {
        return
    }
    for scr.table_count == TABLES_KEPT || scr.table_used + need > len(scr.table_store) {
        TableForget()
    }
    kept: TableKept = table
    kept.start, kept.mark, kept.length = scr.table_used, len(mark), need
    copy(scr.table_store[scr.table_used:], mark)
    copy(scr.table_store[scr.table_used + len(mark):], rows)
    scr.table_used += need
    scr.tables[scr.table_count] = kept
    scr.table_count += 1
}

// Drops the oldest table.
@(private = "file")
TableForget :: proc() {
    gone: int = scr.tables[0].length
    copy(scr.table_store[:], scr.table_store[gone:scr.table_used])
    scr.table_used -= gone
    copy(scr.tables[:], scr.tables[1:scr.table_count])
    scr.table_count -= 1
    for i in 0 ..< scr.table_count {
        scr.tables[i].start -= gone
    }
}

// The log is as wide as `width` now: every table is drawn again for it. The log can only be added to, so it is written anew with the other lines as they
// are; a view that was scrolled up stays at the line it showed.
TablesRedraw :: proc(width: int) {
    scr.drawn_width = width
    // what the log has dropped is forgotten
    for scr.table_count > 0 && scr.tables[0].line < widgets.LogFirst(&scr.log) {
        TableForget()
    }
    if scr.table_count == 0 {
        return
    }
    first: int = widgets.LogFirst(&scr.log)
    lines: []string = make([]string, widgets.LogCount(&scr.log), context.temp_allocator)
    for &line, i in lines {
        line = strings.clone(widgets.LogText(&scr.log, first + i), context.temp_allocator)
    }
    paused: bool = scr.log.paused
    top, new_top, table_line: int = scr.log.top, 0, scr.table_line
    widgets.LogClear(&scr.log)
    next: int                                            // the table that comes
    for i := 0; i < len(lines); {
        number: int = first + i
        if next < scr.table_count && scr.tables[next].line == number {
            kept: ^TableKept = &scr.tables[next]
            entry: string = string(scr.table_store[kept.start:kept.start + kept.length])
            block: []string = TableBlock(strings.split_lines(entry[kept.mark:], context.temp_allocator), entry[:kept.mark], kept.first, width)
            if top >= number && top < number + kept.lines {
                new_top = scr.log.appended
            }
            if table_line == number {
                scr.table_line = scr.log.appended        // it is still being written
            }
            i += kept.lines
            kept.line, kept.lines = scr.log.appended, len(block)
            for line in block {
                widgets.LogAppend(&scr.log, line)
            }
            next += 1
            continue
        }
        if top == number {
            new_top = scr.log.appended
        }
        widgets.LogAppend(&scr.log, lines[i])
        i += 1
    }
    if paused {
        scr.log.paused, scr.log.top, scr.log.top_row = true, max(new_top, widgets.LogFirst(&scr.log)), 0
        scr.log.unseen = 0
    }
}

// One finished line into the log, colored by what it is. The text is the program's and other members': brackets are escaped, it is never markup.
@(private = "file")
ScreenLine :: proc(line: string, agent: bool = false) {
    clean: string = strings.trim_suffix(line, "\r")
    if agent {
        mark: string = "  "
        rest: string = clean
        first: bool = scr.agent_first
        if first {
            scr.agent_first = false
            if widgets.LogCount(&scr.log) > 0 {
                widgets.LogAppend(&scr.log, "")
            }
            rest = strings.trim_prefix(clean, string(scr.agent_prefix[:scr.agent_prefix_length]))
            mark = AgentMark()
        }
        // the rows of a table are kept: when the line under the header shows that it is one, it is drawn as a table, and anew with every row
        in_table: bool = !scr.agent_fenced && strings.has_prefix(strings.trim_left_space(rest), "|")
        if !in_table {
            scr.table_rows = 0
        } else {
            if scr.table_rows == 0 {
                scr.table_line, scr.table_first = scr.log.appended, first
            }
            TableAdd(rest)
        }
        widgets.LogAppend(&scr.log, fmt.tprintf("%s%s", mark, AgentMarkup(rest, &scr.agent_fenced)))
        if in_table {
            TableShow()
        }
        scr.agent_appended = scr.log.appended
        return
    }
    scr.table_rows = 0                                   // something else comes between
    color: string
    switch {
    case strings.has_prefix(clean, "* "):
        color = "dim"
    case strings.has_prefix(clean, "> "):
        color = TYPED_STYLE
    }
    escaped: string = MarkupEscape(clean)
    if color != "" {
        escaped = fmt.tprintf("[%s]%s[/]", color, escaped)
    }
    if scr.stamp_next {
        scr.stamp_next = false
        escaped = fmt.tprintf("[dim]%s[/] %s", ClockNow(), escaped)
    }
    widgets.LogAppend(&scr.log, escaped)
}

MarkupEscape :: proc(text: string) -> string {
    if strings.index_byte(text, '[') < 0 {
        return text
    }
    escaped, _ := strings.replace_all(text, "[", "[[", context.temp_allocator)
    return escaped
}

QUESTION_GRACE :: 600 * time.Millisecond                 // an Enter typed as the question pops up approves nothing

// The question box of the session, for the modal (the box is also in the log).
ScreenQuestion :: proc(text: string) {
    scr.question_length = min(len(text), len(scr.question))
    copy(scr.question[:], text[:scr.question_length])
    scr.answered = false
    scr.question_tick = time.tick_now()
    for &button in scr.buttons[6:9] {                    // the answer clicked last time does not wait under Enter
        if widgets.UiFocused(&scr.ui, &button) {
            widgets.UiFocus(&scr.ui, nil)
        }
    }
}

// ---- one frame -----------------------------------------------------------------------------------------------------------------------------------------

QUIT_CONFIRM :: 2 * time.Second

// Ctrl+C is pressed: the first press only warns (the status line says so for two seconds), a second one inside that time quits.
ScreenQuitPress :: proc(now: time.Tick) -> (quit: bool) {
    if scr.quit_armed && time.tick_diff(scr.quit_tick, now) <= QUIT_CONFIRM {
        return true
    }
    scr.quit_armed, scr.quit_tick = true, now
    return false
}

// "Press Ctrl+C again to quit (1.4 s)": the seconds left of the two.
QuitLabel :: proc(now: time.Tick) -> string {
    left: f64 = max(time.duration_seconds(QUIT_CONFIRM - time.tick_diff(scr.quit_tick, now)), 0)
    return fmt.tprintf("Press Ctrl+C again to quit (%.1f s)", left)
}

ScreenQuitWarning :: proc(now: time.Tick) -> bool {
    return scr.quit_armed && time.tick_diff(scr.quit_tick, now) <= QUIT_CONFIRM
}

// Waits a few milliseconds for input (this is the pause of the main loop), takes the keys and draws the frame.
ScreenFrame :: proc(m: ^ai.Messenger) {
    // A frame's strings are temporary and this runs for as long as the program: without this they piled up (near 1 GB after some hours). Only what the
    // frame took is released, and nothing it leaves behind (the queue, the history, the title) points into it.
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    t: ^tui.Tui = &scr.terminal
    ui: ^widgets.Ui = &scr.ui
    tui.TuiPoll(t, 5)
    widgets.UiBegin(ui)
    TourKeys()
    for event in ui.events {
        if key, is_key := event.(tui.Key); is_key && key.code == .CHARACTER && .CTRL in key.modifiers {
            switch key.character {
            case 'c':
                if ScreenQuitPress(time.tick_now()) {
                    Exit(130)
                }
            case 'z':
                tui.TuiSuspend(t)
            case 't':
                tui.TuiMouse(t, .MOUSE not_in t.options)     // the wheel scrolls the log, or the terminal's own selection works
            }
        }
    }
    tui.TuiTitle(t, fmt.tprintf("amsg %s", m.config.channel))
    tui.TuiClear(t)

    asking: bool = session.permission.active || session.embed.question.active
    if !asking {
        scr.question_length = 0
        scr.question_open = false
        scr.answered = false
    }
    asking = asking && !scr.answered
    ScreenCandidates(m, asking)

    rest: tui.Rect = tui.TuiScreenRect(t)
    status, input_area, separator, activity, thought, strip, log_area, under: tui.Rect
    status, rest = tui.TuiRectCutBottom(rest, 1)
    if !asking {
        under, rest = tui.TuiRectCutBottom(rest, 1)
        rows: int = clamp(widgets.TextAreaRows(&scr.input, max(rest.width - 2, 1)), 1, INPUT_ROWS_MAX)
        input_area, rest = tui.TuiRectCutBottom(rest, rows)
    }
    separator, rest = tui.TuiRectCutBottom(rest, 1)
    asks: [ASKS_MAX]Ask
    ask_count: int = ScreenAsks(m, asks[:]) if !asking else 0
    ask_area: tui.Rect
    if ask_count > 0 {
        ask_area, rest = tui.TuiRectCutBottom(rest, ask_count)
    }
    if ScreenBusy() && !asking {
        activity, rest = tui.TuiRectCutBottom(rest, 1)
        if session.thought_length > 0 {
            thought, rest = tui.TuiRectCutBottom(rest, ThoughtRows(rest.width))
        }
    }
    if scr.partial_length > 0 {
        strip, rest = tui.TuiRectCutBottom(rest, StripRows(rest.width))
    }
    log_area = rest
    scr.log_width = log_area.width - 1                   // the scrollbar takes a column
    if scr.log_width != scr.drawn_width {
        TablesRedraw(scr.log_width)
    }

    // PageUp and PageDown scroll the log while the typing area has the focus: the log takes them for this frame
    page: bool
    for event in ui.events {
        if key, is_key := event.(tui.Key); is_key && (key.code == .PAGE_UP || key.code == .PAGE_DOWN) {
            page = true
        }
    }
    if page {
        widgets.UiFocus(ui, &scr.log)
    }
    widgets.LogView(ui, log_area, &scr.log, {wrap = .WORD, markup = true, scrollbar = true, hang = 2})    // under "● " and "> "
    if !scr.settings_open {
        widgets.UiFocus(ui, &scr.input)
    }
    TourMark(.LOG, log_area)
    TourMark(.STATUS, status)
    if input_area.height > 0 {
        marked: tui.Rect = input_area
        if PopupVisible() {
            marked.y -= POPUP_ROWS_MAX + 1
            marked.height += POPUP_ROWS_MAX + 1
        }
        TourMark(.INPUT, marked)
    }

    tui.TuiFill(t, separator, '─', ui.theme.muted)
    if under.height > 0 {
        tui.TuiFill(t, under, '─', ui.theme.muted)
    }
    if thought.height > 0 {
        ScreenThought(thought)
    }
    if strip.height > 0 {
        ScreenStrip(strip)
    }
    ScreenStatus(m, status)
    if ask_count > 0 {
        ScreenAskRows(ask_area, asks[:ask_count])
    }
    if activity.height > 0 {
        ScreenActivity(activity)
    }

    if asking {
        ScreenModal(m, tui.TuiScreenRect(t))
    } else if scr.settings_open {
        ScreenSettings(tui.TuiScreenRect(t))
    } else {
        ScreenInput(input_area, false)
        ScreenPopup(input_area)
    }
    widgets.UiEnd(ui)
    TourDraw()
    tui.TuiPresent(t)
}

// True while an agent works on an answer: your own, the one lent to another device, or the one borrowed from it. Keeps the time it began.
@(private = "file")
ScreenBusy :: proc() -> bool {
    busy: bool = ai.AgentBusy(&session.agent) || (session.embed.borrow == .ACTIVE && session.embed.working) || (session.share.view == .ACTIVE || ai.AskWatching(session)) && session.share.working
    if busy && !scr.busy {
        scr.busy_since = time.tick_now()
    }
    scr.busy = busy
    return busy
}

// The thought as one paragraph, behind "∴ " (temp memory).
@(private = "file")
ThoughtText :: proc() -> string {
    line, _ := strings.replace_all(strings.trim_space(string(session.thought[:session.thought_length])), "\n", " ", context.temp_allocator)
    return fmt.tprintf("∴ %s", line)
}

@(private = "file")
ThoughtRows :: proc(width: int) -> int {
    lines, _ := widgets.PenMeasure(scr.ui.glyphs[:], ThoughtText(), max(width, 1))
    return clamp(lines, 1, THOUGHT_ROWS_MAX)
}

// The end of the summary of what the agent thinks, dim above the activity line.
@(private = "file")
ScreenThought :: proc(area: tui.Rect) {
    text: string = ThoughtText()
    lines, _ := widgets.PenMeasure(scr.ui.glyphs[:], text, max(area.width, 1))
    style: tui.Style = scr.ui.theme.muted
    style.attrs += {.ITALIC}
    pen: widgets.Pen = widgets.PenBegin(&scr.terminal, area, scr.ui.glyphs[:], .WORD, base = style, scroll = max(lines - area.height, 0))
    widgets.PenWrite(&pen, text)
    widgets.PenFinish(&pen)
}

// The line that moves while an answer is on its way: "✻ Pondering… (12s · ↓ ~200 tokens · thinking · esc to interrupt)". The word is another one each turn,
// as in Claude Code; the tokens are its estimate of the thought.
ActivityText :: proc(activity: ai.AgentActivity, seconds: int, tokens: i64, word: int) -> string {
    words: [12]string = {"Pondering", "Cogitating", "Noodling", "Percolating", "Ruminating", "Brewing", "Synthesizing", "Musing", "Churning", "Puzzling", "Simmering", "Conjuring"}
    doing: string
    switch activity {
    case .THINKING:
        doing = "thinking"
    case .WRITING:
        doing = "writing"
    case .TOOL:
        doing = "running a tool"
    }
    count: string = fmt.tprintf(" · ↓ ~%d tokens", tokens) if tokens > 0 else ""
    return fmt.tprintf("%s… (%ds%s · %s · esc to interrupt)", words[word %% len(words)], seconds, count, doing)
}

@(private = "file")
ScreenActivity :: proc(area: tui.Rect) {
    @(static, rodata)
    frames := [?]rune{'·', '✢', '✳', '✶', '✻', '✽', '✻', '✶', '✳', '✢'}
    elapsed: time.Duration = time.tick_since(scr.busy_since)
    activity: ai.AgentActivity = .THINKING
    tokens: i64
    prompted: bool = ai.AskWatching(session) && session.share.working          // a prompt of ours works in another member's session
    if session.embed.borrow != .ACTIVE && session.share.view != .ACTIVE && !prompted {
        activity = sync.atomic_load(&session.agent.activity)
        tokens = sync.atomic_load(&session.agent.thinking_tokens)
    } else {
        // a borrowed or joined agent runs on the other device, which says (an older one does not: then the text that comes shows that it writes)
        if session.share.view == .ACTIVE || prompted {
            activity, tokens = session.share.activity, session.share.thinking_tokens
        } else {
            activity, tokens = session.embed.activity, session.embed.thinking_tokens
        }
        if activity == .THINKING && scr.partial_length > 0 {
            activity = .WRITING
        }
    }
    style: tui.Style = {fg = tui.TuiColorRgb(0xd7, 0x77, 0x57)}
    tui.TuiPut(&scr.terminal, area.x, area.y, frames[int(elapsed / (120 * time.Millisecond)) % len(frames)], style)
    word: int = int(u64(scr.busy_since._nsec) / u64(time.Millisecond))
    widgets.TextDraw(&scr.terminal, area.x + 2, area.y, ActivityText(activity, int(time.duration_seconds(elapsed)), tokens, word), style, max(area.width - 2, 0))
}

STRIP_ROWS_MAX :: 4

// The line that is being written is wrapped by characters; the strip shows its last rows (up to STRIP_ROWS_MAX).
@(private = "file")
StripRows :: proc(width: int) -> int {
    cells: int = widgets.TextCells(StripText())
    return clamp((cells + max(width, 1) - 1) / max(width, 1), 1, STRIP_ROWS_MAX)
}

// The line being written as it will look in the log (temp memory).
@(private = "file")
StripText :: proc() -> string {
    line: string = string(scr.partial[:scr.partial_length])
    if !scr.agent_block {
        return line
    }
    if scr.agent_first {
        return fmt.tprintf("● %s", strings.trim_prefix(line, string(scr.agent_prefix[:scr.agent_prefix_length])))
    }
    return fmt.tprintf("  %s", line)
}

// Where each row of `text` starts when it is cut every `width` cells (a wide character that does not fit goes to the next row).
@(private = "file")
StripCut :: proc(text: string, width: int, starts: ^[dynamic]int) {
    append(starts, 0)
    cells: int
    at: int
    for at < len(text) {
        size: int = 1
        for at + size < len(text) && text[at + size] & 0xC0 == 0x80 {
            size += 1
        }
        w: int = widgets.TextCells(text[at:at + size])
        if cells + w > width {
            append(starts, at)
            cells = 0
        }
        cells += w
        at += size
    }
}

@(private = "file")
ScreenStrip :: proc(area: tui.Rect) {
    text: string = StripText()
    starts: [dynamic]int = make([dynamic]int, context.temp_allocator)
    StripCut(text, max(area.width, 1), &starts)
    first: int = max(len(starts) - area.height, 0)
    for row in 0 ..< area.height {
        index: int = first + row
        if index >= len(starts) {
            break
        }
        end: int = len(text) if index + 1 >= len(starts) else starts[index + 1]
        style: tui.Style = scr.ui.theme.text if scr.agent_block else scr.ui.theme.muted
        widgets.TextDraw(&scr.terminal, area.x, area.y + row, text[starts[index]:end], style, area.width)
    }
}

@(private = "file")
ScreenStatus :: proc(m: ^ai.Messenger, area: tui.Rect) {
    members: int
    for id in 0 ..< ai.MAX_MEMBERS {
        if ai.MessengerName(m, u8(id)) != "" {
            members += 1
        }
    }
    role: string = "…"
    #partial switch m.link.role {
    case .HOST:
        role = "HOST"
    case .GUEST:
        role = "GUEST"
    }
    agent: string = "no agent"
    switch {
    case session.share.view != .NONE:
        owner: string = string(session.share.host_name[:session.share.host_name_length])
        agent = fmt.tprintf("%s %s's agent", "joined" if session.share.view == .ACTIVE else "joining", owner)
    case session.embed.borrow == .ACTIVE:
        agent = "borrowed agent"
        if ai.UsageAny(session.embed.usage) {
            agent = fmt.tprintf("borrowed agent: %s, $%.4f", ai.UsageText(session.embed.usage), session.embed.cost)
        }
    case ai.AgentRunning(&session.agent):
        agent = "agent on"
        if session.embed.lend == .ACTIVE {
            agent = "agent lent"                         // it works for the other device: the tokens are the ones they use up here
        }
        if ai.UsageAny(session.usage) {
            agent = fmt.tprintf("%s: %s, $%.4f", agent, ai.UsageText(session.usage), session.cost)
        }
    }
    left: [3]string = {
        fmt.tprintf("%s @ %s", m.config.name, m.config.channel if m.config.channel != "" else "no group"),
        fmt.tprintf("%d %s", members, "member" if members == 1 else "members"),
        agent,
    }
    mouse: string = "Ctrl+T: terminal selection" if .MOUSE in scr.terminal.options else "Ctrl+T: mouse on"
    right: [3]string = {mouse, "PgUp PgDn scroll", "Shift+Enter newline  Ctrl+C quit"}
    now: time.Tick = time.tick_now()
    warning: bool = ScreenQuitWarning(now)
    if warning {
        right[2] = ""
    }
    widgets.StatusBar(&scr.ui, area, {mode = role, left = left[:], right = right[:]})
    if warning {
        // in the accent colour, with the time that is left, over the end of the bar
        label: string = QuitLabel(now)
        cells: int = widgets.TextCells(label) + 2
        if cells < area.width {
            badge: tui.Style = {fg = tui.COLOR_BLACK, bg = scr.ui.theme.accent.fg}
            tui.TuiFill(&scr.terminal, {area.x + area.width - cells, area.y, cells, 1}, ' ', badge)
            widgets.TextDraw(&scr.terminal, area.x + area.width - cells + 1, area.y, label, badge, cells - 2)
        }
    }
}

// The typing area with its prompt, and the keys that are not text: Enter sends, Ctrl+J or Shift+Enter is a new line, Up and Down browse what was sent.
// The keys of a frame are taken in order: the area edits the ones before a special key (so a message typed and sent by one chunk of input is whole
// when Enter acts), the special key acts, and the area gets the rest.
@(private = "file")
ScreenInput :: proc(area: tui.Rect, asking: bool) {
    if area.width <= 2 || area.height <= 0 {
        return
    }
    ui: ^widgets.Ui = &scr.ui
    tui.TuiText(&scr.terminal, area.x, area.y, PROMPT, ui.theme.accent)
    typing: tui.Rect = {area.x + 2, area.y, area.width - 2, area.height}
    options: widgets.TextAreaOptions = {placeholder = "a line for your agent or the shell, @name to chat, --help"}
    from: int
    for {
        index: int = NextSpecial(from, asking)
        if index < 0 {
            widgets.TextArea(ui, typing, &scr.input, options)
            return
        }
        saved: [widgets.EVENTS_MAX]bool                  // the area must not see the special key and what follows it yet
        later: int = len(ui.events) - index
        copy(saved[:later], ui.handled[index:])
        for k in index ..< len(ui.events) {
            ui.handled[k] = true
        }
        widgets.TextArea(ui, typing, &scr.input, options)
        copy(ui.handled[index:], saved[:later])
        if key, is_key := ui.events[index].(tui.Key); is_key && InputSpecial(key, asking) {
            widgets.UiConsume(ui, index)
        }
        from = index + 1
    }
}

// The first unused key from `from` on that may be one of the special ones (decided when its turn comes: it depends on the text then).
@(private = "file")
NextSpecial :: proc(from: int, asking: bool) -> int {
    ui: ^widgets.Ui = &scr.ui
    for index in from ..< len(ui.events) {
        if ui.handled[index] {
            continue
        }
        key, is_key := ui.events[index].(tui.Key)
        if !is_key {
            continue
        }
        if key.code == .ENTER || key.code == .UP || key.code == .DOWN || key.code == .TAB || key.code == .ESCAPE || (key.code == .CHARACTER && (key.character == 'j' || (asking && key.character >= '1' && key.character <= '3'))) {
            return index
        }
    }
    return -1
}

// True when the key was one of ours and is used up.
@(private = "file")
InputSpecial :: proc(key: tui.Key, asking: bool) -> bool {
    text: string = widgets.TextAreaText(&scr.input)
    cursor: int = scr.input.cursor
    switch {
    case key.code == .ENTER && key.followed:
        widgets.EditInsert(&scr.input.edit, "\n")          // inside a paste (the Windows console has no marks around one): not a send
        return true
    case key.code == .ENTER && key.modifiers == {} && asking && text == "" && scr.question_length > 0:
        if time.tick_since(scr.question_tick) >= QUESTION_GRACE {
            QueueLine("1")                               // the first answer
            scr.answered = true
        }
        return true
    case key.code == .ENTER && key.modifiers == {}:
        if strings.has_suffix(text, "\\") && cursor == len(text) {
            widgets.EditDelete(&scr.input.edit, len(text) - 1, len(text))
            widgets.EditInsert(&scr.input.edit, "\n")      // `\` and Enter is a new line, as it always was
        } else if index, takes := EnterChoice(); takes && !asking {
            ScreenAccept(index)                          // the list is open: Enter takes its option, the next one sends
        } else {
            ScreenSubmit(text)
        }
        return true
    case key.code == .CHARACTER && key.character == 'j' && key.modifiers == {.CTRL}:
        widgets.EditInsert(&scr.input.edit, "\n")
        return true
    case key.code == .TAB && (key.modifiers == {} || key.modifiers == {.SHIFT}):
        return ScreenTab(key.modifiers == {.SHIFT})
    case key.code == .ESCAPE && key.modifiers == {} && PopupVisible():
        scr.hidden_hash = scr.cand_hash
        return true
    case key.code == .ESCAPE && key.modifiers == {} && !asking && terminal_job.active:
        TerminalStop()
        return true
    case key.code == .ESCAPE && key.modifiers == {} && !asking && scr.busy:
        ai.SessionInterrupt(session)                     // as in Claude Code
        return true
    case (key.code == .UP || key.code == .DOWN) && key.modifiers == {} && PopupVisible() && scr.cand_count > 1:
        return ScreenTab(key.code == .UP)                // the list is open: the arrows go through it as Tab does
    case key.code == .UP && key.modifiers == {} && strings.index_byte(text[:cursor], '\n') < 0:
        HistoryBrowse(1)
        return true
    case key.code == .DOWN && key.modifiers == {} && scr.browsing >= 0 && strings.index_byte(text[cursor:], '\n') < 0:
        HistoryBrowse(-1)
        return true
    case asking && text == "" && key.code == .CHARACTER && key.modifiers == {} && (key.character == '1' || key.character == '2' || key.character == '3'):
        QueueLine(fmt.tprintf("%c", key.character))
        scr.answered = true
        return true
    }
    return false
}

// ---- completion ------------------------------------------------------------------------------------------------------------------------------------

@(private = "file")
TextHash :: proc() -> u64 {
    hash: u64 = 14695981039346656037
    for b in widgets.TextAreaText(&scr.input) {
        hash = (hash ~ u64(b)) * 1099511628211
    }
    return (hash ~ u64(scr.input.cursor)) * 1099511628211
}

// Looks at the text again when it (or the cursor) changed since the candidates were found, and keeps them (copied: the temp memory goes at the end of the round).
@(private = "file")
ScreenCandidates :: proc(m: ^ai.Messenger, asking: bool) {
    if asking {
        scr.cand_count, scr.cycling = 0, false
        return
    }
    lists: Lists
    names: [dynamic]string = make([dynamic]string, context.temp_allocator)
    me: u8 = ai.MessengerSelf(m)
    for id in 0 ..< ai.MAX_MEMBERS {
        name: string = ai.MessengerName(m, u8(id))
        if name != "" && u8(id) != me {
            append(&names, name)
        }
    }
    offers: [dynamic]string = make([dynamic]string, context.temp_allocator)
    transfers: [dynamic]string = make([dynamic]string, context.temp_allocator)
    for &in_ in m.ins {
        if in_.state == .PENDING {
            append(&offers, fmt.tprintf("%d", in_.id))
        }
        if in_.state != .FREE {
            append(&transfers, fmt.tprintf("%d", in_.id))
        }
    }
    for &out in m.outs {
        if out.state != .FREE {
            append(&transfers, fmt.tprintf("%d", out.id))
        }
    }
    rules: [dynamic]string = make([dynamic]string, context.temp_allocator)
    for i in 0 ..< session.rules.count {
        append(&rules, ai.RuleText(&session.rules.list[i]))
    }
    lists = {members = names[:], offers = offers[:], transfers = transfers[:], rules = rules[:], asked = ai.RulesAskedList(&session.rules), channels = ChannelsSeen(), names = NamesKnown(m)}
    scr.lists = lists
    if TextHash() != scr.cand_hash {
        FindCandidates(scr.lists)
    }
}

@(private = "file")
FindCandidates :: proc(lists: Lists) {
    scr.cand_hash = TextHash()
    scr.cycling = false
    scr.cand_count, scr.cand_used = 0, 0
    found: [dynamic]Candidate = make([dynamic]Candidate, context.temp_allocator)
    scr.cand_start = Complete(widgets.TextAreaText(&scr.input), scr.input.cursor, lists, true, &found)
    for candidate in found {
        size: int = len(candidate.text) + len(candidate.help)
        if scr.cand_used + size > len(scr.cand_buffer) || scr.cand_count >= COMPLETE_MAX {
            break
        }
        text_at: int = scr.cand_used
        copy(scr.cand_buffer[text_at:], candidate.text)
        copy(scr.cand_buffer[text_at + len(candidate.text):], candidate.help)
        scr.cand[scr.cand_count] = {string(scr.cand_buffer[text_at:text_at + len(candidate.text)]), string(scr.cand_buffer[text_at + len(candidate.text):text_at + size])}
        scr.cand_count += 1
        scr.cand_used += size
    }
}

// Is the list shown? Not when there is nothing to pick, when the only candidate is what is typed already, or after Escape.
@(private = "file")
PopupVisible :: proc() -> bool {
    // the candidates are for the text of the frame start: keys typed since (a Backspace) made them stale, and their word start may be past the cursor
    if scr.cand_count == 0 || scr.hidden_hash == scr.cand_hash || TextHash() != scr.cand_hash {
        return false
    }
    if scr.cand_count == 1 && !scr.cycling {
        text: string = widgets.TextAreaText(&scr.input)
        word: string = text[min(scr.cand_start, len(text)):min(max(scr.input.cursor, scr.cand_start), len(text))]
        return scr.cand[0].text != word
    }
    return true
}

// Tab: puts the first candidate in place of the word at once, pressed again the next one (Shift+Tab or Up the other way).
@(private = "file")
ScreenTab :: proc(back: bool) -> bool {
    if TextHash() != scr.cand_hash {
        FindCandidates(scr.lists)                        // keys of this frame were typed before the Tab: the candidates are for the text now
    }
    if scr.cand_count == 0 {
        return false
    }
    text: string = widgets.TextAreaText(&scr.input)
    cursor: int = scr.input.cursor
    count: int = scr.cand_count
    if !scr.cycling {
        word: string = text[scr.cand_start:cursor]
        if count == 1 {
            picked: string = scr.cand[0].text
            if picked != word {
                if !strings.has_suffix(picked, "/") {
                    picked = strings.concatenate({picked, " "}, context.temp_allocator)
                }
                widgets.EditApply(&scr.input.edit, scr.cand_start, cursor, picked)
                scr.cand_hash = TextHash()
            }
            return true
        }
        scr.cycling, scr.cycle_index, scr.cycle_length = true, -1, len(word)
        first: int = count - 1 if back else 0
        if scr.cand[first].text == word {                // the press has to change something
            scr.cycle_index = first
        }
    }
    next: int = (scr.cycle_index - 1 + count) % count if back else (scr.cycle_index + 1) % count
    if back && scr.cycle_index < 0 {
        next = count - 1
    }
    picked: string = scr.cand[next].text
    widgets.EditApply(&scr.input.edit, scr.cand_start, min(scr.cand_start + scr.cycle_length, len(widgets.TextAreaText(&scr.input))), picked)
    scr.cycle_index, scr.cycle_length = next, len(picked)
    scr.cand_hash = TextHash()                           // the same candidates stay: this is not a new word
    return true
}

// The candidate Enter takes: the one Tab or the arrows are on, else the first one when the word is unfinished. The list marks it.
@(private = "file")
EnterChoice :: proc() -> (index: int, ok: bool) {
    if TextHash() != scr.cand_hash {
        FindCandidates(scr.lists)                        // keys of this frame were typed before the Enter
    }
    if !PopupVisible() {
        return 0, false
    }
    if scr.cycling {
        return scr.cycle_index, scr.cycle_index >= 0
    }
    return 0, CompleteOnEnter(widgets.TextAreaText(&scr.input), scr.input.cursor, scr.cand_start, scr.cand[:scr.cand_count])
}

// Puts the candidate in (unless Tab did already) with a space after it, so that the next argument is listed at once. A folder gets no space:
// what is in it is listed.
@(private = "file")
ScreenAccept :: proc(index: int) {
    picked: string = scr.cand[index].text
    if !scr.cycling {
        widgets.EditApply(&scr.input.edit, scr.cand_start, scr.input.cursor, picked)
    }
    text: string = widgets.TextAreaText(&scr.input)
    cursor: int = scr.input.cursor
    if !strings.has_suffix(picked, "/") && (cursor >= len(text) || text[cursor] != ' ') {
        widgets.EditInsert(&scr.input.edit, " ")
    }
    FindCandidates(scr.lists)
}

POPUP_ROWS_MAX :: 8

// The candidates in a box above the typing area, the picked one highlighted, with what each is.
@(private = "file")
ScreenPopup :: proc(input_area: tui.Rect) {
    if TextHash() != scr.cand_hash {
        FindCandidates(scr.lists)                        // the keys of this frame changed the text
    }
    if !PopupVisible() {
        return
    }
    ui: ^widgets.Ui = &scr.ui
    t: ^tui.Tui = &scr.terminal
    rows: int = min(scr.cand_count, POPUP_ROWS_MAX, input_area.y)
    if rows <= 0 {
        return
    }
    first: int = max(scr.cycle_index - rows + 1, 0) if scr.cycling else 0
    width: int
    for i in first ..< first + rows {
        width = max(width, widgets.TextCells(scr.cand[i].text) + 2 + widgets.TextCells(scr.cand[i].help))
    }
    width = min(width + 2, t.columns - input_area.x - 2)
    x: int = input_area.x + 2
    choice, takes := EnterChoice()
    for row in 0 ..< rows {
        index: int = first + row
        picked: bool = takes && index == choice
        style: tui.Style = ui.theme.selected if picked else ui.theme.status_bar
        area: tui.Rect = {x, input_area.y - rows + row, width, 1}
        tui.TuiFill(t, area, ' ', style)
        used: int = widgets.TextDraw(t, x + 1, area.y, scr.cand[index].text, style, width - 2)
        if scr.cand[index].help != "" && used + 4 < width {
            help_style: tui.Style = style
            help_style.attrs += {.DIM}
            widgets.TextDraw(t, x + 1 + used + 2, area.y, scr.cand[index].help, help_style, width - used - 3)
        }
    }
}

// A message typed: it goes to the main loop like a line of the plain input, and shows in the log as what was said.
@(private = "file")
ScreenSubmit :: proc(text: string) {
    if text == "" {
        return
    }
    TourSubmitted(text)
    if widgets.LogCount(&scr.log) > 0 {
        widgets.LogAppend(&scr.log, "")                  // an empty line sets what was typed apart from what came before
    }
    rest: string = text
    first: bool = true
    for line in strings.split_lines_iterator(&rest) {
        if first {
            // the time it was sent, dim in front of the first line
            widgets.LogAppend(&scr.log, fmt.tprintf("[dim]%s[/] [%s]%s[/]", ClockNow(), TYPED_STYLE, MarkupEscape(fmt.tprintf("> %s", line))))
            first = false
            continue
        }
        ScreenLine(fmt.tprintf("> %s", line))
    }
    if scr.partial_length > 0 {
        ScreenLine(string(scr.partial[:scr.partial_length]), scr.agent_block)      // what is being written is not lost behind the new line
        scr.partial_length = 0
    }
    QueueLine(text)
    if asking_answer := session.permission.active || session.embed.question.active; asking_answer {
        scr.answered = true                              // any line answers a question (no, with that as the reason)
    }
    HistoryAdd(text)
    widgets.TextAreaSet(&scr.input, "")
    widgets.LogFollow(&scr.log)
}

// The next line printed by the program (a message of a member, not of an agent) starts with the time. Only for the screen.
ScreenStamp :: proc() {
    if scr.active {
        scr.stamp_next = true
    }
}

// "14:02": the time of day on this machine's clock. The offset of the time zone is asked for again every ten minutes (it changes with summer time).
ClockText :: proc(moment: time.Time, offset: time.Duration) -> string {
    stamp, ok := time.time_to_datetime(time.time_add(moment, offset))
    if !ok {
        return "--:--"
    }
    return fmt.tprintf("%02d:%02d", stamp.hour, stamp.minute)
}

@(private = "file")
clock_offset: time.Duration
@(private = "file")
clock_asked: time.Tick

ClockNow :: proc() -> string {
    if clock_asked == {} || time.tick_since(clock_asked) > 10 * time.Minute {
        clock_offset = widgets.DateLocalOffset(time.now())
        clock_asked = time.tick_now()
    }
    return ClockText(time.now(), clock_offset)
}

@(private = "file")
QueueLine :: proc(line: string) {
    if !TryPushLine(transmute([]byte)line) {
        ScreenLine("* too many lines waiting, that one was dropped")
    }
}

// ---- the question ---------------------------------------------------------------------------------------------------------------------------------

QuestionParts :: struct {
    title: string,
    body: [dynamic]string,
    options: [dynamic]string,
}

// The box of `ai.QuestionText` into its title, the lines it shows and the numbered answers (temp allocator).
QuestionSplit :: proc(text: string) -> QuestionParts {
    parts: QuestionParts
    parts.body = make([dynamic]string, context.temp_allocator)
    parts.options = make([dynamic]string, context.temp_allocator)
    rest: string = text
    for line in strings.split_lines_iterator(&rest) {
        switch {
        case strings.has_prefix(line, ai.QUESTION_BOX):
            parts.title = strings.trim(strings.trim_prefix(line, ai.QUESTION_BOX), " ─")
        case strings.has_prefix(line, "│"):
            append(&parts.body, strings.trim_prefix(strings.trim_prefix(line, "│"), "   "))
        case strings.has_prefix(line, "╰"):
        case strings.has_prefix(strings.trim_left(line, " "), "1)"), strings.has_prefix(strings.trim_left(line, " "), "2)"), strings.has_prefix(strings.trim_left(line, " "), "3)"):
            append(&parts.options, strings.trim_left(line, " "))
        }
    }
    return parts
}

// ---- the settings page ------------------------------------------------------------------------------------------------------------------------------

SETTINGS_TEXT :: 96

SettingsState :: struct {
    name, group, password: widgets.TextInputState,
    name_text, group_text, password_text: [SETTINGS_TEXT]u8,
    role: widgets.SelectState,
    lan, stun, relay, freenet, accept, rejoin, verbose: bool,
    filled: bool,                                        // the fields hold what was filled in (`source` says from what)
    source: u64,
    buttons: [5]widgets.ButtonState,
    warn_open: bool,                                     // the popup "no password on the group" is shown instead of the page
    warn_buttons: [2]widgets.ButtonState,
    warned: bool,                                        // the person chose to connect anyway: the next apply does not ask again
    apply_again: bool,                                   // applies on the next frame (the answer of the popup)
    // the second page: what other members may do with this device and its agent
    page: int,
    control, lend, share: widgets.TextInputState,
    control_text, lend_text, share_text: [SETTINGS_TEXT]u8,
    embed_allow, embed_scope, listen: widgets.SelectState,
    agent_all, others_start: bool,
    others_prompt: bool,                                 // other members may send prompts to my agent (ask.odin)
    // the third page: which agent to start, with what freedom, and where
    agent_choice: int,                                   // AGENT_CHOICES: 0 default model, 1..3 Claude Code models, 4 a custom agent
    agent_menu, allow_menu: widgets.MenuState,
    agent_pick_button, allow_pick_button: widgets.ButtonState,
    agent_command, agent_model, member: widgets.TextInputState,
    agent_command_text, agent_model_text, member_text: [SETTINGS_TEXT]u8,
    spawn_buttons: [4]widgets.ButtonState,
    message: [160]u8,                                    // what is wrong with the last attempt
    message_length: int,
}

@(rodata)
SETTINGS_ROLES := []string{"Automatic: join, or host when nobody is there", "Host: always the host", "Guest: only join"}
@(rodata)
SETTINGS_ROLE_VALUES := [3]ai.Role{.AUTO, .HOST, .GUEST}
@(rodata)
SETTINGS_PAGES := []string{"Connection", "Agents and control", "Start an agent"}
@(rodata)
AGENT_CHOICES := [5]string{"Default model", "Haiku", "Sonnet", "Opus", "Custom agent"}
@(rodata)
AGENT_MODEL_IDS := [4]string{"", "haiku", "sonnet", "opus"}       // what --spawn and --embed take; a custom agent has its own field

// The menus of the agent page: items with submenus (the widgets' menu). Ids 100.. choose the agent, 200.. the allow modes.
AGENT_MENU_CLAUDE := []widgets.MenuItem{
    {label = "&Haiku: fast and cheap", id = 101}, {label = "&Sonnet: balanced", id = 102}, {label = "&Opus: the most capable", id = 103},
}
AGENT_MENU := []widgets.MenuItem{
    {label = "&Default model", id = 100}, {label = "&Claude Code", submenu = AGENT_MENU_CLAUDE}, {separator = true},
    {label = "C&ustom agent: your own program and model", id = 104},
}
ALLOW_MENU_OWN := []widgets.MenuItem{{label = "&Ask before commands and changes", id = 200}, {label = "&Run without asking", id = 201}}
ALLOW_MENU_BORROWED := []widgets.MenuItem{
    {label = "&Ask: reading in the folder is free", id = 210}, {label = "&Read: reading only, nothing else", id = 211},
    {label = "&Edit: files in the folder are free", id = 212}, {label = "E&verything is free", id = 213},
}
ALLOW_MENU_OTHERS := []widgets.MenuItem{{label = "&Ask me first", id = 220}, {label = "&Allowed to start it", id = 221}}
ALLOW_MENU := []widgets.MenuItem{
    {label = "&My agent's tools", submenu = ALLOW_MENU_OWN}, {label = "&Borrowed agent on this device", submenu = ALLOW_MENU_BORROWED},
    {label = "&Others starting my agent", submenu = ALLOW_MENU_OTHERS},
}

// What the page keeps between openings and in the settings file: the choice and the custom agent.
AgentPick :: struct {
    choice: int,
    command, model: string,
    member: string,                                      // the member field of the agent page
}

agent_pick: AgentPick
agent_command_start: string                              // the program the session started with: what a model of Claude Code goes back to
@(rodata)
SETTINGS_SCOPE := []string{"Default: asks outside the folder", "None: no agent here", "Folder only, outside refused", "Whole device is the folder"}
SETTINGS_EMBED := []string{"Ask before everything", "Reading is free, the rest asks", "Reading and editing files is free", "Everything is free"}
@(rodata)
SETTINGS_LISTEN := []string{"Only what names it", "Every message of the group", "Nothing is pushed to it"}

// What the page is filled from: while it stays the same, an opening keeps what was typed (and not used) before.
@(private = "file")
SettingsSource :: proc() -> u64 {
    text: strings.Builder = strings.builder_make(context.temp_allocator)
    fmt.sbprint(&text, current.name, current.channel, current.password, current.role, current.lan, current.use_stun, relay_wanted, current.freenet, current.auto_accept, auto_reconnect, verbose,
        remembered_group, agent_pick.choice, agent_pick.command, agent_pick.model, sep = "\x00")
    if session != nil {
        fmt.sbprint(&text, ai.RemoteNames(session), ai.EmbedLendNames(session), session.embed.allow, session.config.listen, session.config.agent_allow_all, session.config.allow_remote, session.config.prompts_open, session.embed.scope, ai.ShareNames(session), sep = "\x00")
    }
    return hash.fnv64a(text.buf[:])
}

// Opens the page: with what was typed before when the program's settings did not change since, else with what the program uses now.
SettingsOpen :: proc() {
    s: ^SettingsState = &scr.settings
    source: u64 = SettingsSource()
    if s.filled && s.source == source {
        s.message_length = 0
        s.agent_menu, s.allow_menu = {}, {}
        SettingsShow()
        return
    }
    s.filled, s.source = true, source
    member_kept: string = strings.clone(widgets.TextInputText(&s.member), context.temp_allocator)    // what was typed there stays
    widgets.TextInputInit(&s.name, s.name_text[:])
    widgets.TextInputInit(&s.group, s.group_text[:])
    widgets.TextInputInit(&s.password, s.password_text[:])
    widgets.TextInputSet(&s.name, current.name)
    widgets.TextInputSet(&s.group, current.channel if current.channel != "" else remembered_group)
    widgets.TextInputSet(&s.password, current.password)
    s.role = {}
    for role, index in SETTINGS_ROLE_VALUES {
        if role == current.role {
            s.role.selected = index
        }
    }
    s.lan, s.stun, s.relay, s.accept, s.rejoin, s.verbose = current.lan, current.use_stun, relay_wanted, current.auto_accept, auto_reconnect, verbose
    s.freenet = current.freenet
    s.message_length = 0
    s.page = 0
    widgets.TextInputInit(&s.control, s.control_text[:])
    widgets.TextInputInit(&s.lend, s.lend_text[:])
    widgets.TextInputInit(&s.share, s.share_text[:])
    s.embed_allow, s.embed_scope, s.listen = {}, {}, {}
    s.agent_all, s.others_start, s.others_prompt = false, false, true
    if session != nil {
        widgets.TextInputSet(&s.control, ai.RemoteNames(session))
        widgets.TextInputSet(&s.lend, ai.EmbedLendNames(session))
        widgets.TextInputSet(&s.share, ai.ShareNames(session))
        s.embed_allow.selected = int(session.embed.allow)
        s.embed_scope.selected = int(session.embed.scope)
        s.listen.selected = int(session.config.listen)
        s.agent_all, s.others_start = session.config.agent_allow_all, session.config.allow_remote
        s.others_prompt = session.config.prompts_open
    }
    widgets.TextInputInit(&s.agent_command, s.agent_command_text[:])
    widgets.TextInputInit(&s.agent_model, s.agent_model_text[:])
    widgets.TextInputInit(&s.member, s.member_text[:])
    widgets.TextInputSet(&s.member, member_kept if member_kept != "" else agent_pick.member)
    s.agent_choice = clamp(agent_pick.choice, 0, len(AGENT_CHOICES) - 1)
    widgets.TextInputSet(&s.agent_command, agent_pick.command)
    widgets.TextInputSet(&s.agent_model, agent_pick.model)
    s.agent_menu, s.allow_menu = {}, {}
    if session != nil && agent_command_start == "" {
        agent_command_start = strings.clone(session.config.agent_command)
    }
    SettingsShow()
}

@(private = "file")
SettingsShow :: proc() {
    s: ^SettingsState = &scr.settings
    scr.settings_open = true
    // the field to fill first has the focus with its text selected: typing replaces it
    if idle {
        widgets.UiFocus(&scr.ui, &s.group)
        widgets.EditSelectAll(&s.group.edit)
    } else {
        widgets.UiFocus(&scr.ui, &s.name)
        widgets.EditSelectAll(&s.name.edit)
    }
}

// What the page says is used from now on; a changed group, name, password or way of finding the others joins again. False: not accepted.
@(private = "file")
SettingsApply :: proc() -> bool {
    s: ^SettingsState = &scr.settings
    name: string = strings.trim_space(widgets.TextInputText(&s.name))
    group: string = strings.trim_space(widgets.TextInputText(&s.group))
    password: string = widgets.TextInputText(&s.password)
    reject :: proc(s: ^SettingsState, text: string) -> bool {
        s.message_length = copy(s.message[:], text)
        return false
    }
    if name == "" || strings.contains_any(name, " \t") {
        return reject(s, "the name is one word")
    }
    if problem := ai.NameProblem(name); problem != "" {
        return reject(s, problem)
    }
    if strings.contains_any(group, " \t") {
        return reject(s, "the group is one word (or empty: no group)")
    }
    control: string = strings.trim_space(widgets.TextInputText(&s.control))
    lend: string = strings.trim_space(widgets.TextInputText(&s.lend))
    share: string = strings.trim_space(widgets.TextInputText(&s.share))
    if (control != "" || lend != "" || share != "") && password == "" {
        // a name alone proves nothing: the password of the group is what keeps a stranger from taking it
        return reject(s, "control, lend and share need a password on the group")
    }
    // after the checks above, so that a refusal says what is wrong first; the popup is the answer to the last thing that could stop the person
    if s.warned {
        s.warned = false
    } else if SettingsNeedsPasswordWarning() {
        s.warn_open = true
        return false
    }
    role: ai.Role = SETTINGS_ROLE_VALUES[clamp(s.role.selected, 0, len(SETTINGS_ROLE_VALUES) - 1)]
    changed: bool = name != current.name || group != current.channel || password != current.password || role != current.role ||
        s.lan != current.lan || s.stun != current.use_stun || s.relay != relay_wanted || s.freenet != current.freenet || s.accept != current.auto_accept
    if name != current.name {
        current.name = strings.clone(name)
    }
    if group != current.channel {
        current.channel = strings.clone(group)
        ChannelSeen(group)
    }
    if password != current.password {
        current.password = strings.clone(password)
    }
    current.role, current.lan, current.use_stun, current.auto_accept = role, s.lan, s.stun, s.accept
    current.freenet = s.freenet
    if s.freenet && len(current.freenet_gateways) == 0 {
        p2p.FreenetGatewaysPrefetch()       // the list is read while the group opens
    }
    relay_wanted = s.relay
    if !relay_wanted {
        current.derp_server = 0
    }
    auto_reconnect, verbose = s.rejoin, s.verbose
    launch.messenger = current
    launch.auto_reconnect, launch.verbose, launch.relay = auto_reconnect, verbose, relay_wanted
    remembered_group = strings.clone(group)               // the field's text changes with typing
    remembered_password = strings.clone(password)
    if session != nil {
        now: i64 = p2p.LinkNow()
        if control != ai.RemoteNames(session) {
            ai.RemoteNamesSet(session, control, now)
        }
        if lend != ai.EmbedLendNames(session) {
            ai.EmbedLendNamesSet(session, lend)
        }
        if share != ai.ShareNames(session) {
            ai.ShareNamesSet(session, share)
        }
        scope: ai.EmbedScope = ai.EmbedScope(clamp(s.embed_scope.selected, 0, int(max(ai.EmbedScope))))
        if scope == .FOLDER && session.embed.scope != .FOLDER {
            s.embed_allow.selected = int(ai.EmbedAllow.ASK)     // choosing folder scope pairs it with asking
        }
        session.embed.allow = ai.EmbedAllow(clamp(s.embed_allow.selected, 0, int(max(ai.EmbedAllow))))
        session.embed.scope = scope
        session.config.listen = ai.ListenMode(clamp(s.listen.selected, 0, int(max(ai.ListenMode))))
        session.config.agent_allow_all, session.config.allow_remote = s.agent_all, s.others_start
        session.config.prompts_open = s.others_prompt
    }
    AgentPickRemember()
    stored: Stored = {
        name = name, group = group, role = u8(role), lan = s.lan, stun = s.stun, relay = s.relay, freenet = s.freenet, accept = s.accept, rejoin = s.rejoin, verbose = s.verbose,
        agent_choice = u8(agent_pick.choice), agent_command = agent_pick.command, agent_model = agent_pick.model,
        password = StoredPassword(password),
        // the page "Agents and control" as it is left: used again when the program starts with no arguments
        grants = true, control = control, lend = lend, share = share, member = agent_pick.member,
        embed_allow = u8(clamp(s.embed_allow.selected, 0, int(max(ai.EmbedAllow)))), embed_scope = u8(clamp(s.embed_scope.selected, 0, int(max(ai.EmbedScope)))),
        listen = u8(clamp(s.listen.selected, 0, int(max(ai.ListenMode)))),
        agent_all = s.agent_all, others_start = s.others_start, prompts_off = !s.others_prompt,
    }
    for known in channels_seen {
        if known != "" && stored.group_count < GROUPS_KEPT {
            stored.groups[stored.group_count] = known
            stored.group_count += 1
        }
    }
    StoredSave(stored)
    switch {
    case group == "":
        leave_requested = !idle
    case changed || idle:
        reopen_requested = true
    }
    return true
}

// What the agent page holds is kept for the next opening and for the file.
@(private = "file")
AgentPickRemember :: proc() {
    s: ^SettingsState = &scr.settings
    agent_pick = {
        choice = s.agent_choice, command = strings.clone(strings.trim_space(widgets.TextInputText(&s.agent_command))),
        model = strings.clone(strings.trim_space(widgets.TextInputText(&s.agent_model))),
        member = strings.clone(strings.trim_space(widgets.TextInputText(&s.member))),
    }
}

// What the page holds goes into the settings file when it is left without Apply (Cancel, Escape, a start button): the last entered values come back
// at the next start. Nothing is applied to the session; a name or group that is not valid stays as the file had it.
@(private = "file")
SettingsDraftSave :: proc() {
    s: ^SettingsState = &scr.settings
    if !s.filled {
        return
    }
    AgentPickRemember()
    stored, _ := StoredLoad(context.temp_allocator)
    name: string = strings.trim_space(widgets.TextInputText(&s.name))
    group: string = strings.trim_space(widgets.TextInputText(&s.group))
    if name != "" && !strings.contains_any(name, " \t") && !strings.contains_any(group, " \t") {
        password: string = widgets.TextInputText(&s.password)
        stored.name, stored.group, stored.password = name, group, StoredPassword(password)
        stored.role = u8(SETTINGS_ROLE_VALUES[clamp(s.role.selected, 0, len(SETTINGS_ROLE_VALUES) - 1)])
        stored.lan, stored.stun, stored.relay, stored.accept, stored.rejoin, stored.verbose = s.lan, s.stun, s.relay, s.accept, s.rejoin, s.verbose
        stored.freenet = s.freenet
    }
    stored.agent_choice, stored.agent_command, stored.agent_model, stored.member = u8(agent_pick.choice), agent_pick.command, agent_pick.model, agent_pick.member
    stored.grants = true
    stored.control = strings.trim_space(widgets.TextInputText(&s.control))
    stored.lend = strings.trim_space(widgets.TextInputText(&s.lend))
    stored.share = strings.trim_space(widgets.TextInputText(&s.share))
    stored.embed_allow = u8(clamp(s.embed_allow.selected, 0, int(max(ai.EmbedAllow))))
    stored.embed_scope = u8(clamp(s.embed_scope.selected, 0, int(max(ai.EmbedScope))))
    stored.listen = u8(clamp(s.listen.selected, 0, int(max(ai.ListenMode))))
    stored.agent_all, stored.others_start, stored.prompts_off = s.agent_all, s.others_start, !s.others_prompt
    StoredSave(stored)
}

// The model word that --spawn and --embed take for the choice of the page ("" = the default one), and false with `message` filled when the
// custom agent is not usable.
@(private = "file")
AgentModelOfPage :: proc() -> (model: string, ok: bool) {
    s: ^SettingsState = &scr.settings
    if s.agent_choice < len(AGENT_MODEL_IDS) {
        return AGENT_MODEL_IDS[s.agent_choice], true
    }
    model = strings.trim_space(widgets.TextInputText(&s.agent_model))
    if !ai.AgentModelValid(model) || strings.has_prefix(model, "-") {
        s.message_length = copy(s.message[:], "the model id is letters, digits and . _ : - [ ] only")
        return "", false
    }
    return model, true
}

// A choice of one of the two menus of the agent page.
@(private = "file")
AgentMenuChosen :: proc(id: int) {
    s: ^SettingsState = &scr.settings
    switch id {
    case 100 ..= 104:
        s.agent_choice = id - 100
    case 200, 201:
        s.agent_all = id == 201
    case 210 ..= 213:
        s.embed_allow.selected = id - 210
    case 220, 221:
        s.others_start = id == 221
    }
}

// The short text of the menu button for the allow modes.
@(private = "file")
AllowSummary :: proc() -> string {
    s: ^SettingsState = &scr.settings
    own: string = "own tools: free" if s.agent_all else "own tools: ask"
    borrowed: [4]string = {"ask", "read", "edit", "all"}
    return fmt.tprintf("%s, borrowed: %s ▾", own, borrowed[clamp(s.embed_allow.selected, 0, 3)])
}

// What the buttons of the agent page do. `target`: 0 here (your own agent), 1 a member starts theirs, 2 borrow the agent of a member. The allow
// modes of the page and the custom program are in force from now on; the typed command does the rest, as for a person.
@(private = "file")
AgentStart :: proc(target: int) {
    s: ^SettingsState = &scr.settings
    fail :: proc(s: ^SettingsState, text: string) {
        s.message_length = copy(s.message[:], text)
    }
    if idle || session == nil {
        fail(s, "join a group first: an agent works inside one")
        return
    }
    member: string = strings.trim_space(widgets.TextInputText(&s.member))
    if target > 0 && (member == "" || strings.contains_any(member, " 	")) {
        fail(s, "name the member, one word")
        return
    }
    if target == 3 {
        // their agent as it is: no model to choose and nothing of this device to allow
        QueueLine(fmt.tprintf("--join %s", member))
        scr.settings_open = false
        return
    }
    model, usable := AgentModelOfPage()
    if !usable {
        return
    }
    SettingsDraftSave()
    session.config.agent_allow_all, session.config.allow_remote = s.agent_all, s.others_start
    session.embed.allow = ai.EmbedAllow(clamp(s.embed_allow.selected, 0, int(max(ai.EmbedAllow))))
    switch target {
    case 0:
        program: string = agent_command_start
        if s.agent_choice == 4 {
            program = agent_pick.command
        }
        if program != "" && !ai.SessionAgentCommandSet(session, program) {
            fail(s, "the program of the custom agent is empty or starts with -")
            return
        }
        QueueLine(fmt.tprintf("--spawn %s", model) if model != "" else "--spawn")
    case 1:
        QueueLine(fmt.tprintf("--spawn %s %s", member, model))
    case 2:
        QueueLine(fmt.tprintf("--embed %s %s", member, model))
    }
    scr.settings_open = false
}

// The settings of the program with what the page holds written over them (temp memory), for the line of "Copy config". Nothing is changed.
@(private = "file")
SettingsLaunch :: proc() -> ai.Launch {
    s: ^SettingsState = &scr.settings
    l: ai.Launch = RunningLaunch(session)
    m: ^ai.MessengerConfig = &l.messenger
    m.name = strings.trim_space(widgets.TextInputText(&s.name))
    m.channel = strings.trim_space(widgets.TextInputText(&s.group))
    m.password = widgets.TextInputText(&s.password)
    m.role = SETTINGS_ROLE_VALUES[clamp(s.role.selected, 0, len(SETTINGS_ROLE_VALUES) - 1)]
    m.lan, m.use_stun, m.auto_accept = s.lan, s.stun, s.accept
    m.freenet = s.freenet
    l.relay = s.relay
    if !s.relay {
        m.derp_server, m.derp_host = 0, ""
    }
    l.auto_reconnect, l.verbose = s.rejoin, s.verbose
    l.session.remote_names = strings.trim_space(widgets.TextInputText(&s.control))
    l.session.lend_names = strings.trim_space(widgets.TextInputText(&s.lend))
    l.session.share_names = strings.trim_space(widgets.TextInputText(&s.share))
    l.session.embed_allow = ai.EmbedAllow(clamp(s.embed_allow.selected, 0, int(max(ai.EmbedAllow))))
    l.session.embed_scope = ai.EmbedScope(clamp(s.embed_scope.selected, 0, int(max(ai.EmbedScope))))
    l.session.listen = ai.ListenMode(clamp(s.listen.selected, 0, int(max(ai.ListenMode))))
    l.session.agent_allow_all, l.session.allow_remote, l.session.prompts_open = s.agent_all, s.others_start, s.others_prompt
    if s.agent_choice < len(AGENT_MODEL_IDS) {
        l.session.agent_model = AGENT_MODEL_IDS[s.agent_choice]
        l.session.agent_command = agent_command_start if agent_command_start != "" else l.session.agent_command
    } else {
        l.session.agent_model = strings.trim_space(widgets.TextInputText(&s.agent_model))
        l.session.agent_command = strings.trim_space(widgets.TextInputText(&s.agent_command))
    }
    return l
}

// Where the name before the cursor starts in a field that holds names (separated by commas and spaces).
MemberWordStart :: proc(text: string, cursor: int) -> int {
    return max(strings.last_index_byte(text[:cursor], ','), strings.last_index_byte(text[:cursor], ' ')) + 1
}

// The members whose name starts with `prefix` (any case) and that are not in `text` yet (temp memory).
MemberMatches :: proc(prefix: string, text: string, members: []string) -> []string {
    out: [dynamic]string = make([dynamic]string, context.temp_allocator)
    for name in members {
        if len(name) < len(prefix) || !strings.equal_fold(name[:len(prefix)], prefix) {
            continue
        }
        taken: bool
        rest: string = text
        for word in strings.fields_iterator(&rest) {
            if strings.equal_fold(strings.trim(word, ","), name) {
                taken = true
            }
        }
        if !taken || prefix == name {
            append(&out, name)
        }
    }
    return out[:]
}

// Tab in a field of member names completes the name before the cursor to a whole name (`list`: a finished name of a list
// is followed by a comma). Nothing to complete: the Tab is left to the page, which moves on. True: it was used.
@(private = "file")
SettingsMembers :: proc(field: ^widgets.TextInputState, list: bool, members: []string) -> bool {
    ui: ^widgets.Ui = &scr.ui
    it: widgets.EventIter
    used: bool
    for key, index in widgets.UiNextKey(ui, field, &it) {
        if key.code != .TAB || key.modifiers != {} {
            continue
        }
        text: string = widgets.TextInputText(field)
        start: int = MemberWordStart(text, field.cursor)
        word: string = text[start:field.cursor]
        found: []string = MemberMatches(word, text, members) if word != "" else nil     // nothing typed: Tab moves on
        if len(found) == 0 {
            continue                                     // nothing to add: the Tab moves on
        }
        // one press gives a whole name: the one that is the word, else the first match (in the order they are listed under the page)
        chosen: string = found[0]
        for name in found {
            if strings.equal_fold(name, word) {
                chosen = name
            }
        }
        if !list && chosen == word {
            continue                                     // a finished name in a field of one: on to the next setting
        }
        widgets.EditApply(&field.edit, start, field.cursor, strings.concatenate({chosen, ", " if list else ""}, context.temp_allocator))
        widgets.UiConsume(ui, index)
        used = true
    }
    return used
}

@(private = "file")
ScreenSettings :: proc(screen: tui.Rect) {
    ui: ^widgets.Ui = &scr.ui
    s: ^SettingsState = &scr.settings
    width: int = clamp(screen.width - 2, 30, 74)
    height: int = clamp(screen.height - 2, 8, 22)
    area: tui.Rect = {screen.x + (screen.width - width) / 2, screen.y + (screen.height - height) / 2, width, height}
    if s.warn_open {
        SettingsWarning(ui, screen)
        return
    }
    inner: tui.Rect = widgets.Modal(ui, area, &scr.settings_open, "amsg settings")
    if !scr.settings_open {
        SettingsDraftSave()                              // Escape closed it
    }
    label_width: int = 11
    field_x: int = inner.x + label_width
    field_width: int = max(inner.width - label_width, 4)
    apply: bool = s.apply_again
    s.apply_again = false
    row :: proc(inner: tui.Rect, y: int, label: string) {
        widgets.TextDraw(&scr.terminal, inner.x, y, label, scr.ui.theme.muted, 10)
    }
    widgets.Tabs(ui, {inner.x, inner.y, inner.width, 1}, SETTINGS_PAGES, &s.page)
    TourMark(.SETTINGS_TABS, {inner.x, inner.y, inner.width, 1})
    y: int = inner.y + 2
    order: [20]rawptr
    count: int
    order[0] = &s.page
    count = 1
    if s.page == 0 {
        row(inner, y, "Name")
        widgets.TextInput(ui, {field_x, y, field_width, 1}, &s.name, {placeholder = "one word"})
        apply ||= s.name.submitted
        y += 1
        row(inner, y, "Group")
        TourMark(.SETTINGS_GROUP, {inner.x, y, inner.width, 2})      // group and password
        widgets.TextInput(ui, {field_x, y, field_width, 1}, &s.group, {placeholder = "the name of the group to join"})
        SettingsMembers(&s.group, false, ChannelsSeen())     // the groups of earlier runs and of this one
        apply ||= s.group.submitted
        y += 1
        row(inner, y, "Password")
        widgets.TextInput(ui, {field_x, y, field_width, 1}, &s.password, {placeholder = "optional, the same for everybody", mask = '•'})
        apply ||= s.password.submitted
        y += 1
        row(inner, y, "Role")
        TourMark(.SETTINGS_ROLE, {inner.x, y, inner.width, 1})
        widgets.Select(ui, {field_x, y, field_width, 1}, SETTINGS_ROLES, &s.role)
        y += 2
        checks: [7]struct {
            label: string,
            value: ^bool,
        } = {
            {"Find others on this network", &s.lan}, {"Put the public address in the code", &s.stun}, {"Internet: Tailscale DERP relays (free, relay fallback)", &s.relay},
            {"Internet: Freenet (direct; slow text-only fallback through Freenet itself)", &s.freenet},
            {"Accept files without asking", &s.accept}, {"Join again by itself when the host is lost", &s.rejoin}, {"Show everything that happens", &s.verbose},
        }
        TourMark(.SETTINGS_CHECKS, {inner.x, y, inner.width, len(checks)})
        for check in checks {
            widgets.Checkbox(ui, {inner.x, y, inner.width, 1}, check.label, check.value)
            y += 1
        }
        if s.freenet {
            // said before it matters: a file offered over that path is refused, the person should know why in advance
            widgets.TextDraw(&scr.terminal, inner.x, y, "Freenet: text is slow, files and folders ~100 kB/s.", ui.theme.muted, inner.width)
            y += 1
        }
        for id in ([?]rawptr{&s.name, &s.group, &s.password, &s.role, &s.lan, &s.stun, &s.relay, &s.freenet, &s.accept, &s.rejoin, &s.verbose}) {
            order[count] = id
            count += 1
        }
    } else if s.page == 2 {
        widgets.TextDraw(&scr.terminal, inner.x, y, "Which agent to start, how free it is, and where it runs.", ui.theme.muted, inner.width)
        y += 2
        row(inner, y, "Agent")
        TourMark(.SETTINGS_AGENT, {inner.x, y, inner.width, 1})
        pick: tui.Rect = {field_x, y, field_width, 1}
        if widgets.Button(ui, pick, fmt.tprintf("%s ▾", AGENT_CHOICES[clamp(s.agent_choice, 0, len(AGENT_CHOICES) - 1)]), &s.agent_pick_button) {
            widgets.MenuContextOpen(&s.agent_menu, pick.x, pick.y + 1)
        }
        if id, chosen := widgets.MenuContext(ui, {}, AGENT_MENU, &s.agent_menu); chosen {
            AgentMenuChosen(id)
        }
        y += 1
        order[count] = &s.agent_pick_button
        count += 1
        if s.agent_choice == 4 {
            row(inner, y, "Program")
            widgets.TextInput(ui, {field_x, y, field_width, 1}, &s.agent_command, {placeholder = "speaks Claude Code's stream-json, e.g. claude or a path"})
            y += 1
            row(inner, y, "Model id")
            widgets.TextInput(ui, {field_x, y, field_width, 1}, &s.agent_model, {placeholder = "passed with --model, may be empty"})
            y += 1
            order[count], order[count + 1] = &s.agent_command, &s.agent_model
            count += 2
        }
        row(inner, y, "Allow")
        TourMark(.SETTINGS_ALLOW, {inner.x, y, inner.width, 1})
        allow: tui.Rect = {field_x, y, field_width, 1}
        if widgets.Button(ui, allow, AllowSummary(), &s.allow_pick_button) {
            widgets.MenuContextOpen(&s.allow_menu, allow.x, allow.y + 1)
        }
        if id, chosen := widgets.MenuContext(ui, {}, ALLOW_MENU, &s.allow_menu); chosen {
            AgentMenuChosen(id)
        }
        y += 1
        order[count] = &s.allow_pick_button
        count += 1
        row(inner, y, "Member")
        widgets.TextInput(ui, {field_x, y, field_width, 1}, &s.member, {placeholder = "a member's name, for Ask member, Borrow, Join"})
        SettingsMembers(&s.member, false, scr.lists.members)
        y += 2
        order[count] = &s.member
        count += 1
        spawn_labels: [4]string = {" Start here ", " Ask member ", " Borrow ", " Join "}
        TourMark(.SETTINGS_SPAWN, {inner.x, y, inner.width, 1})
        x: int = inner.x
        for label, index in spawn_labels {
            button_width: int = len(label) + 2
            if widgets.Button(ui, {x, y, button_width, 1}, label, &s.spawn_buttons[index]) {
                AgentStart(index)
            }
            order[count] = &s.spawn_buttons[index]
            count += 1
            x += button_width + 1
        }
        y += 2
        widgets.TextDraw(&scr.terminal, inner.x, y, "here: your own agent  |  ask member: asks them to start theirs", ui.theme.muted, inner.width)
        widgets.TextDraw(&scr.terminal, inner.x, y + 1, "borrow: theirs works on this device  |  join: see theirs and type to it", ui.theme.muted, inner.width)
    } else {
        row(inner, y, "Control")
        TourMark(.SETTINGS_CONTROL, {inner.x, y, inner.width, 3})
        widgets.TextInput(ui, {field_x, y, field_width, 1}, &s.control, {placeholder = "members who may run commands here"})
        SettingsMembers(&s.control, true, scr.lists.members)
        apply ||= s.control.submitted
        y += 1
        row(inner, y, "Lend")
        widgets.TextInput(ui, {field_x, y, field_width, 1}, &s.lend, {placeholder = "members who may use my agent"})
        SettingsMembers(&s.lend, true, scr.lists.members)
        apply ||= s.lend.submitted
        y += 1
        row(inner, y, "Share")
        widgets.TextInput(ui, {field_x, y, field_width, 1}, &s.share, {placeholder = "members who see my agent and type to it"})
        SettingsMembers(&s.share, true, scr.lists.members)
        apply ||= s.share.submitted
        y += 1
        row(inner, y, "Borrowed")
        TourMark(.SETTINGS_BORROWED, {inner.x, y, inner.width, 2})
        widgets.Select(ui, {field_x, y, field_width, 1}, SETTINGS_EMBED, &s.embed_allow)
        y += 1
        row(inner, y, "Device")
        widgets.Select(ui, {field_x, y, field_width, 1}, SETTINGS_SCOPE, &s.embed_scope)
        y += 1
        row(inner, y, "Hears")
        widgets.Select(ui, {field_x, y, field_width, 1}, SETTINGS_LISTEN, &s.listen)
        y += 2
        widgets.Checkbox(ui, {inner.x, y, inner.width, 1}, "My agent's tools run without asking", &s.agent_all)
        y += 1
        widgets.Checkbox(ui, {inner.x, y, inner.width, 1}, "Others start my agent without asking", &s.others_start)
        y += 1
        widgets.Checkbox(ui, {inner.x, y, inner.width, 1}, "Others can send prompts to my agent", &s.others_prompt)
        y += 2
        for id in ([?]rawptr{&s.control, &s.lend, &s.share, &s.embed_allow, &s.embed_scope, &s.listen, &s.agent_all, &s.others_start, &s.others_prompt}) {
            order[count] = id
            count += 1
        }
    }
    y = inner.y + inner.height - 3
    TourMark(.SETTINGS_BUTTONS, {inner.x, y, inner.width, 1})
    labels: [5]string = {" Connect " if idle else " Apply ", " Leave group ", " Close ", " Copy config ", " Invite someone "}  // in a group nothing is connected anew unless it has to be
    x: int = inner.x
    for label, index in labels {
        button_width: int = len(label) + 2
        if widgets.Button(ui, {x, y, button_width, 1}, label, &s.buttons[index]) {
            switch index {
            case 0:
                apply = true
            case 1:
                leave_requested = true
                scr.settings_open = false
            case 2:
                SettingsDraftSave()
                scr.settings_open = false
            case 3:
                // the line that starts amsg as the page is filled in, without joining anything; it holds the passwords. It goes to the clipboard
                // and into the log, where it can be read and selected.
                filled: ai.Launch = SettingsLaunch()
                line: string = ai.LaunchLine(&filled, DefaultShell())
                if !widgets.UiCopy(ui, line) {
                    s.message_length = copy(s.message[:], "the terminal does not take a copy: select the line in the log")
                }
                PrintConfigLine(DefaultShell(), &filled, session)
                scr.settings_open = false
            case 4:
                // the same as typing --invite: the code is printed in the log by the main loop (it knows whether the group can be invited to)
                invite_requested = true
                scr.settings_open = false
            }
        }
        order[count] = &s.buttons[index]
        count += 1
        x += button_width + 1
    }
    // Tab and Shift+Tab go through the settings of the page in the order they are shown, from the last one round to the first
    widgets.UiFocusOrder(ui, order[:count])
    y += 2
    if s.message_length > 0 {
        widgets.TextDraw(&scr.terminal, inner.x, y, string(s.message[:s.message_length]), ui.theme.invalid, inner.width)
    } else if s.page == 0 && widgets.UiFocused(ui, &s.group) && len(ChannelsSeen()) > 0 {
        widgets.TextDraw(&scr.terminal, inner.x, y, fmt.tprintf("Tab completes: %s", strings.join(ChannelsSeen(), "  ", context.temp_allocator)), ui.theme.muted, inner.width)
    } else if s.page == 1 && len(scr.lists.members) > 0 {
        widgets.TextDraw(&scr.terminal, inner.x, y, fmt.tprintf("Tab completes: %s", strings.join(scr.lists.members, "  ", context.temp_allocator)), ui.theme.muted, inner.width)
    } else {
        widgets.TextDraw(&scr.terminal, inner.x, y, "Tab: next   Enter: connect   Esc: close   --settings: back" if idle else "Tab: next   Enter: apply   Esc: close   --settings: back", ui.theme.muted, inner.width)
    }
    if apply {
        s.message_length = 0
        if SettingsApply() {
            scr.settings_open = false
        }
    }
}

// Others may send prompts to the agent of a group, and a group without a password is open to anybody who learns its name: the person is told before
// joining it like that (only when it matters: connecting, or applying a changed group, password or "others can send prompts").
@(private = "file")
SettingsNeedsPasswordWarning :: proc() -> bool {
    s: ^SettingsState = &scr.settings
    group: string = strings.trim_space(widgets.TextInputText(&s.group))
    password: string = widgets.TextInputText(&s.password)
    if group == "" || password != "" || !s.others_prompt {
        return false
    }
    return idle || group != current.channel || password != current.password || (session != nil && !session.config.prompts_open)
}

// The popup: Back (also Escape) returns to the page, Connect anyway goes on. It replaces the page while it is open, so nothing under it reacts.
@(private = "file")
SettingsWarning :: proc(ui: ^widgets.Ui, screen: tui.Rect) {
    s: ^SettingsState = &scr.settings
    width: int = clamp(screen.width - 2, 30, 60)
    height: int = clamp(screen.height - 2, 9, 11)
    area: tui.Rect = {screen.x + (screen.width - width) / 2, screen.y + (screen.height - height) / 2, width, height}
    inner: tui.Rect = widgets.Modal(ui, area, &s.warn_open, "No password on this group")
    if !s.warn_open {
        return
    }
    widgets.Paragraph(ui, {inner.x, inner.y, inner.width, max(inner.height - 2, 1)},
        "Anybody who learns the name of the group can join it, and \"Others can send prompts to my agent\" is on: they could give your agent work. Set a password for the group, or switch that setting off.",
        nil, {wrap = .WORD})
    y: int = inner.y + inner.height - 1
    back: string = " Back "
    anyway: string = " Connect anyway " if idle else " Apply anyway "
    back_pressed: bool = widgets.Button(ui, {inner.x, y, len(back) + 2, 1}, back, &s.warn_buttons[0])
    anyway_pressed: bool = widgets.Button(ui, {inner.x + len(back) + 3, y, len(anyway) + 2, 1}, anyway, &s.warn_buttons[1])
    widgets.UiFocusOrder(ui, {&s.warn_buttons[0], &s.warn_buttons[1]})
    if back_pressed {
        s.warn_open = false
    } else if anyway_pressed {
        s.warn_open, s.warned, s.apply_again = false, true, true
    }
}

ASKS_MAX :: 3

// A request that waits for a yes or a no and does not stop the typing: shown as a row above the typing area, with its buttons. The commands are what
// a person would type (the same code answers them).
Ask :: struct {
    text: string,
    yes_label, no_label: string,
    yes, no: string,
}

// What waits for an answer: offered files and folders, a request to start or end your agent, a borrower of your agent (temp memory).
@(private = "file")
ScreenAsks :: proc(m: ^ai.Messenger, asks: []Ask) -> (count: int) {
    for &in_ in m.ins {
        if in_.state != .PENDING || count >= len(asks) {
            continue
        }
        name: string = ai.RemoteClean(string(in_.name[:in_.name_length]))
        what: string = fmt.tprintf("the folder %s (%d files, %d bytes)", name, in_.files, in_.size) if in_.folder else fmt.tprintf("the file %s (%d bytes)", name, in_.size)
        asks[count] = {
            text = fmt.tprintf("%s offers %s", ai.MessengerName(m, in_.from), what), yes_label = "Accept", no_label = "Decline",
            yes = fmt.tprintf("--yes %d", in_.id), no = fmt.tprintf("--no %d", in_.id),
        }
        count += 1
    }
    if session.pending.active && count < len(asks) {
        who: string = ai.MessengerName(m, session.pending.member)
        what: string = ai.RequestWhat(who, session.pending.action, string(session.pending.argument[:session.pending.argument_length]))
        asks[count] = {text = fmt.tprintf("%s asks you to %s", who, what), yes_label = "Yes", no_label = "No", yes = "--yes agent", no = "--no agent"}
        count += 1
    }
    if session.embed.join == .ASKING && count < len(asks) {
        asks[count] = {
            text = fmt.tprintf("%s asks to borrow your lent agent too (it spends your usage)", ai.MessengerName(m, session.embed.joiner)),
            yes_label = "Yes", no_label = "No", yes = "--yes agent", no = "--no agent",
        }
        count += 1
    }
    if session.embed.lend == .ASKING && count < len(asks) {
        asks[count] = {
            text = fmt.tprintf("%s asks to borrow your agent (it spends your usage)", ai.MessengerName(m, session.embed.guest)),
            yes_label = "Yes", no_label = "No", yes = "--yes agent", no = "--no agent",
        }
        count += 1
    }
    return
}

@(private = "file")
ScreenAskRows :: proc(area: tui.Rect, asks: []Ask) {
    for ask, index in asks {
        yes_width: int = len(ask.yes_label) + 4
        no_width: int = len(ask.no_label) + 4
        row: tui.Rect = {area.x, area.y + index, area.width, 1}
        no_area: tui.Rect = {row.x + row.width - no_width, row.y, no_width, 1}
        yes_area: tui.Rect = {no_area.x - yes_width - 1, row.y, yes_width, 1}
        if yes_area.x < row.x + 8 {
            continue                                     // too narrow to show it: the typed commands still work
        }
        widgets.TextDraw(&scr.terminal, row.x, row.y, fmt.tprintf("? %s", ask.text), scr.ui.theme.text, yes_area.x - row.x - 1)
        if widgets.Button(&scr.ui, yes_area, fmt.tprintf(" %s ", ask.yes_label), &scr.buttons[index * 2]) {
            QueueLine(ask.yes)
        }
        if widgets.Button(&scr.ui, no_area, fmt.tprintf(" %s ", ask.no_label), &scr.buttons[index * 2 + 1]) {
            QueueLine(ask.no)
        }
    }
}

@(private = "file")
ScreenModal :: proc(m: ^ai.Messenger, screen: tui.Rect) {
    ui: ^widgets.Ui = &scr.ui
    parts: QuestionParts = QuestionSplit(string(scr.question[:scr.question_length]))
    if parts.title == "" {
        parts.title = "A question is waiting"
    }
    width: int = clamp(screen.width - 4, 20, 90)
    inner_width: int = width - 4
    // the lines it shows, wrapped: the height follows
    source: strings.Builder = strings.builder_make(context.temp_allocator)
    for line, index in parts.body {
        if index > 0 {
            strings.write_byte(&source, '\n')
        }
        strings.write_string(&source, MarkupEscape(line))
    }
    glyphs: [256]widgets.Glyph
    shown_lines: int
    for line in parts.body {
        lines, _ := widgets.PenMeasure(glyphs[:], line, inner_width, .CHAR)
        shown_lines += max(lines, 1)
    }
    option_lines: int
    option_heights: [8]int
    for option, index in parts.options {
        lines, _ := widgets.PenMeasure(glyphs[:], option, inner_width, .WORD)
        option_heights[min(index, len(option_heights) - 1)] = max(lines, 1)
        option_lines += max(lines, 1)
    }
    height: int = clamp(shown_lines + option_lines + 6, 8, max(screen.height - 2, 8))
    area: tui.Rect = {screen.x + (screen.width - width) / 2, screen.y + (screen.height - height) / 2, width, height}
    scr.question_open = true
    inner: tui.Rect = widgets.Modal(ui, area, &scr.question_open, parts.title)
    if !scr.question_open {
        QueueLine("3")                                   // Escape is no
        scr.answered = true
        return
    }
    body: tui.Rect
    body, _ = tui.TuiRectCutTop(inner, max(inner.height - option_lines - 3, 1))
    widgets.Paragraph(ui, body, strings.to_string(source), nil, {wrap = .CHAR})
    y: int = body.y + body.height + 1
    for option, index in parts.options {
        // the number in front is the answer the session reads
        rows: int = option_heights[min(index, len(option_heights) - 1)]
        if widgets.Button(ui, {inner.x, y, inner.width, rows}, MarkupEscape(option), &scr.buttons[6 + min(index, 2)], left = true) && len(option) > 0 {
            QueueLine(option[:1])
            scr.answered = true
            return
        }
        y += rows
    }
    input_area: tui.Rect = {inner.x, inner.y + inner.height - 1, inner.width, 1}
    tui.TuiText(&scr.terminal, input_area.x, y, "Enter is the first answer, Escape is no, or type why not and press Enter.", ui.theme.muted)
    ScreenInput(input_area, true)
}

// ---- the messages sent, for Up ----------------------------------------------------------------------------------------------------------------------

@(private = "file")
HistorySlot :: proc(back: int) -> int {
    return (scr.history_head + scr.history_count - 1 - back + HISTORY_SLOTS) % HISTORY_SLOTS
}

@(private = "file")
HistoryAdd :: proc(text: string) {
    scr.browsing = -1
    if len(text) > HISTORY_ENTRY || (scr.history_count > 0 && string(scr.history[HistorySlot(0)][:scr.history_lengths[HistorySlot(0)]]) == text) {
        return
    }
    if scr.history_count == HISTORY_SLOTS {
        scr.history_head = (scr.history_head + 1) % HISTORY_SLOTS
        scr.history_count -= 1
    }
    slot: int = (scr.history_head + scr.history_count) % HISTORY_SLOTS
    copy(scr.history[slot][:], text)
    scr.history_lengths[slot] = len(text)
    scr.history_count += 1
    if scr.history_path != "" {
        HistoryKeep(scr.history_path, text)
    }
}

// Up (`step` 1) goes to the message before, Down to the one after; past the newest the unsent text comes back.
@(private = "file")
HistoryBrowse :: proc(step: int) {
    if scr.history_count == 0 {
        return
    }
    if scr.browsing < 0 {
        if step < 0 {
            return
        }
        text: string = widgets.TextAreaText(&scr.input)
        scr.draft_length = min(len(text), len(scr.draft))
        copy(scr.draft[:], text[:scr.draft_length])
    }
    next: int = scr.browsing + step
    if next >= scr.history_count {
        return
    }
    scr.browsing = next
    if next < 0 {
        widgets.TextAreaSet(&scr.input, string(scr.draft[:scr.draft_length]))
        return
    }
    slot: int = HistorySlot(next)
    widgets.TextAreaSet(&scr.input, string(scr.history[slot][:scr.history_lengths[slot]]))
}

// The messages typed in a terminal are kept between runs (Up finds them again): in the settings folder of the user, one file of `[u32 length][bytes]`
// entries. A line that starts with `--` is a command and may carry a password (`--password`, `--owner-password`), so it is not written there (it is
// still in the memory of this run), and neither is an answer of one character. Off unless AMSG_HISTORY=1: what is typed is not kept on the disk by surprise.
HistoryLoad :: proc() -> (path: string) {
    if os.get_env("AMSG_HISTORY", context.temp_allocator) != "1" {
        return ""
    }
    folder: string = SettingsFolder()
    if folder == "" {
        return ""
    }
    if !os.exists(folder) {
        os.make_directory_all(folder)
    }
    path = fmt.aprintf("%s/history_lines.bin", folder)
    data, read_error := os.read_entire_file(path, context.temp_allocator)
    if read_error != nil {
        return
    }
    at: int
    for at + 4 <= len(data) {
        length: int = int(data[at]) | int(data[at + 1]) << 8 | int(data[at + 2]) << 16 | int(data[at + 3]) << 24
        at += 4
        if length < 0 || at + length > len(data) {
            break
        }
        if length <= HISTORY_ENTRY {
            HistoryAdd(string(data[at:at + length]))
        }
        at += length
    }
    return
}

@(private = "file")
HistoryKeep :: proc(path: string, text: string) {
    if len(text) < 2 || strings.has_prefix(text, "--") {
        return
    }
    file, error := os.open(path, {.Write, .Create, .Append}, {.Read_User, .Write_User})
    if error != nil {
        return
    }
    header: [4]byte = {byte(len(text)), byte(len(text) >> 8), byte(len(text) >> 16), byte(len(text) >> 24)}
    os.write(file, header[:])
    os.write(file, transmute([]byte)text)
    os.close(file)
}

// The tests share the one `scr` of the program and the test runner has threads: one at a time.
scr_lock: sync.Mutex

// ---- tests ------------------------------------------------------------------------------------------------------------------------------------------

@(test)
QuestionSplitTest :: proc(t: ^testing.T) {
    text: string = "╭─ Run a command on this computer? ───────────────────\n│   run: git status\n│   in /work\n╰───────────────────────────────────────────────────\n  1) Yes\n  2) Yes, and don't ask again for: git status\n  3) No   (or type why not)"
    parts: QuestionParts = QuestionSplit(text)
    testing.expect_value(t, parts.title, "Run a command on this computer?")
    testing.expect_value(t, len(parts.body), 2)
    testing.expect_value(t, parts.body[0], "run: git status")
    testing.expect_value(t, len(parts.options), 3)
    testing.expect_value(t, parts.options[2], "3) No   (or type why not)")
}

@(test)
MarkupEscapeTest :: proc(t: ^testing.T) {
    testing.expect_value(t, MarkupEscape("a [b]c[/]"), "a [[b]c[[/]")
    testing.expect_value(t, MarkupEscape("plain"), "plain")
}

@(test)
ScreenWriteTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&scr_lock)
    widgets.LogInit(&scr.log, scr.log_data[:], scr.log_entries[:])
    scr.partial_length = 0
    // whole lines go to the log (colored by what they are, brackets escaped), the rest waits as the line being written
    ScreenWrite("* joined\n")
    ScreenAgentBegin("<agent> ", "")
    ScreenWrite("<agent> hi [b]there[/] `x[0]` **now**\nand **\n")
    ScreenAgentEnd()
    ScreenWrite("writ")
    testing.expect_value(t, widgets.LogCount(&scr.log), 4)             // an empty line before the report
    testing.expect_value(t, widgets.LogText(&scr.log, 0), "[dim]* joined[/]")
    testing.expect_value(t, widgets.LogText(&scr.log, 1), "")
    testing.expect_value(t, widgets.LogText(&scr.log, 2), "[#d77757]●[/] [dim][/]hi [[b]there[[/] [#b1b9f9]x[[0][/] [b]now[/]")
    testing.expect_value(t, widgets.LogText(&scr.log, 3), "  and **")
    testing.expect_value(t, string(scr.partial[:scr.partial_length]), "writ")
    ScreenWrite("ing\n")
    testing.expect_value(t, widgets.LogText(&scr.log, 4), "writing")
    testing.expect_value(t, scr.partial_length, 0)
    ScreenWrite("a\r\n\nlast\n")                         // a CR before the line break goes, an empty line stays
    testing.expect_value(t, widgets.LogText(&scr.log, 5), "a")
    testing.expect_value(t, widgets.LogText(&scr.log, 6), "")
    testing.expect_value(t, widgets.LogCount(&scr.log), 8)
    fenced: bool
    testing.expect_value(t, AgentMarkup("```", &fenced), "[dim]```[/]")
    testing.expect_value(t, AgentMarkup("a **b**", &fenced), "[#b1b9f9]a **b**[/]")
    testing.expect_value(t, AgentMarkup("```", &fenced), "[dim]```[/]")
    testing.expect_value(t, AgentMarkup("## Plan", &fenced), "[b]Plan[/]")
    testing.expect_value(t, ActivityText(.THINKING, 12, 204, 0), "Pondering… (12s · ↓ ~204 tokens · thinking · esc to interrupt)")
    testing.expect_value(t, ActivityText(.TOOL, 3, 0, 13), "Cogitating… (3s · running a tool · esc to interrupt)")
    testing.expect_value(t, ActionTitle("agent: run: git status"), "Bash(git status)")
    testing.expect_value(t, ActionTitle("agent: change a.txt"), "Update(a.txt)")
    testing.expect_value(t, ActionTitle("agent: something new"), "")
    widgets.LogClear(&scr.log)
    ScreenAction("agent: change a.txt\n- x = 1\n+ x = [2]")
    ScreenOutput("done\nfine")
    testing.expect_value(t, widgets.LogText(&scr.log, 0), "[green]●[/]\u00a0[b]Update[/](a.txt)")
    testing.expect_value(t, widgets.LogText(&scr.log, 1), "     [red]- x = 1[/]")
    testing.expect_value(t, widgets.LogText(&scr.log, 2), "     [green]+ x = [[2][/]")
    testing.expect_value(t, widgets.LogText(&scr.log, 3), "[dim]  ⎿  done[/]")
    testing.expect_value(t, widgets.LogText(&scr.log, 4), "[dim]     fine[/]")
    testing.expect_value(t, ShortPaths("Read(C:\\w\\agent\\notes.txt)", "C:\\w\\agent"), "Read(notes.txt)")
    testing.expect_value(t, ReadSummary("     1\talpha\n     2\tbeta\n     3"), "Read 2 lines")
    testing.expect_value(t, ReadSummary("1  a\n2  b\n(5 more lines)"), "Read 7 lines")
}

@(test)
ScreenTableTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&scr_lock)
    widgets.LogInit(&scr.log, scr.log_data[:], scr.log_entries[:])
    scr.partial_length, scr.log_width = 0, 40
    ScreenAgentBegin("<agent> ", "")
    ScreenWrite("<agent> | a | b |\n")
    testing.expect_value(t, widgets.LogCount(&scr.log), 1)             // not known to be a table yet
    ScreenWrite("|---|---|\n| 1 | 2 |\n")
    testing.expect_value(t, widgets.LogCount(&scr.log), 5)
    testing.expect_value(t, widgets.LogText(&scr.log, 0), "[#d77757]●[/] [dim][/][dim]┌───┬───┐[/]")
    testing.expect_value(t, widgets.LogText(&scr.log, 4), "  [dim]└───┴───┘[/]")
    ScreenWrite("| 3 | 4 |\nafter\n")
    ScreenAgentEnd()
    testing.expect_value(t, widgets.LogCount(&scr.log), 8)             // drawn anew with the row, then the text goes on
    testing.expect_value(t, widgets.LogText(&scr.log, 7), "  after")
}

@(test)
ScreenTableResizeTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&scr_lock)
    widgets.LogInit(&scr.log, scr.log_data[:], scr.log_entries[:])
    scr.partial_length, scr.log_width, scr.table_count, scr.table_used = 0, 60, 0, 0
    ScreenWrite("before\n")
    ScreenAgentBegin("<agent> ", "")
    ScreenWrite("<agent> | a | what it does |\n|---|---|\n| x | reads the whole file again |\n")
    ScreenAgentEnd()
    ScreenWrite("after\n")
    wide: int = widgets.LogCount(&scr.log)
    top: string = strings.clone(widgets.LogText(&scr.log, 2), context.temp_allocator)
    scr.log.paused, scr.log.top = true, wide - 1         // scrolled so that "after" is at the top

    TablesRedraw(26)                                     // narrow: the cell wraps, the table takes more lines
    narrow: int = widgets.LogCount(&scr.log)
    testing.expectf(t, narrow > wide, "%d %d", narrow, wide)
    testing.expect_value(t, widgets.LogText(&scr.log, 0), "before")
    testing.expect_value(t, widgets.LogText(&scr.log, narrow - 1), "after")
    testing.expect_value(t, scr.log.top, narrow - 1)
    testing.expect(t, scr.log.paused)

    TablesRedraw(8)                                      // no room: as written
    testing.expect_value(t, widgets.LogCount(&scr.log), 6)
    testing.expect_value(t, widgets.LogText(&scr.log, 4), "  | x | reads the whole file again |")
    TablesRedraw(60)                                     // and back
    testing.expect_value(t, widgets.LogCount(&scr.log), wide)
    testing.expect_value(t, widgets.LogText(&scr.log, 2), top)
}

@(test)
ScreenHistoryTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&scr_lock)
    widgets.TextAreaInit(&scr.input, scr.input_text[:], scr.input_undo[:])
    scr.history_count, scr.history_head, scr.browsing, scr.history_path = 0, 0, -1, ""
    HistoryAdd("first")
    HistoryAdd("second")
    HistoryAdd("second")                                 // the same twice is one
    testing.expect_value(t, scr.history_count, 2)
    widgets.TextAreaSet(&scr.input, "draft")
    HistoryBrowse(1)
    testing.expect_value(t, widgets.TextAreaText(&scr.input), "second")
    HistoryBrowse(1)
    testing.expect_value(t, widgets.TextAreaText(&scr.input), "first")
    HistoryBrowse(1)                                     // nothing older
    testing.expect_value(t, widgets.TextAreaText(&scr.input), "first")
    HistoryBrowse(-1)
    HistoryBrowse(-1)
    testing.expect_value(t, widgets.TextAreaText(&scr.input), "draft")   // the unsent text is back
    for index in 0 ..< HISTORY_SLOTS + 5 {
        HistoryAdd(fmt.tprintf("message %d", index))
    }
    testing.expect_value(t, scr.history_count, HISTORY_SLOTS)
    HistoryBrowse(1)
    testing.expect_value(t, widgets.TextAreaText(&scr.input), fmt.tprintf("message %d", HISTORY_SLOTS + 4))
}

@(test)
StripCutTest :: proc(t: ^testing.T) {
    starts: [dynamic]int = make([dynamic]int, context.temp_allocator)
    StripCut("abcdefgh", 3, &starts)
    testing.expect_value(t, len(starts), 3)
    testing.expect_value(t, starts[2], 6)
    clear(&starts)
    StripCut("ab世cd", 3, &starts)                        // the wide one (2 cells) does not fit after "ab"
    testing.expect_value(t, starts[1], 2)
}

@(test)
ScreenEnterTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&scr_lock)
    widgets.TextAreaInit(&scr.input, scr.input_text[:], scr.input_undo[:])
    scr.lists = {members = {"bob", "bobby"}}
    defer scr.lists = {}
    enter :: proc() -> bool {
        index, takes := EnterChoice()
        if takes {
            ScreenAccept(index)
        }
        return takes
    }
    // an unfinished word: Enter puts the first candidate in, with a space, and the list of the argument follows
    widgets.TextAreaSet(&scr.input, "--sen")
    testing.expect(t, enter())
    testing.expect_value(t, widgets.TextAreaText(&scr.input), "--send ")
    testing.expect(t, enter())
    testing.expect_value(t, widgets.TextAreaText(&scr.input), "--send bob ")
    // picked with Tab: Enter keeps it, and the one after sends
    widgets.TextAreaSet(&scr.input, "--to ")
    testing.expect(t, ScreenTab(false))
    testing.expect(t, ScreenTab(false))
    testing.expect(t, enter())
    testing.expect_value(t, widgets.TextAreaText(&scr.input), "--to bobby ")
    testing.expect(t, !enter())
    // typed in full: Enter sends, though the list has a longer name too
    widgets.TextAreaSet(&scr.input, "--to bob")
    testing.expect(t, !enter())
    // Escape closed the list: Enter sends
    widgets.TextAreaSet(&scr.input, "--to bo")
    FindCandidates(scr.lists)
    scr.hidden_hash = scr.cand_hash
    testing.expect(t, !enter())
    scr.hidden_hash = 0
}

// A paste on the Windows console is keys: an Enter with text waiting behind it is a new line of the message, the last one sends.
@(test)
ScreenPasteTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&scr_lock)
    widgets.TextAreaInit(&scr.input, scr.input_text[:], scr.input_undo[:])
    widgets.TextAreaSet(&scr.input, "first")
    testing.expect(t, InputSpecial({code = .ENTER, followed = true}, false))
    testing.expect_value(t, widgets.TextAreaText(&scr.input), "first\n")
}

@(test)
ScreenTabTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&scr_lock)
    widgets.TextAreaInit(&scr.input, scr.input_text[:], scr.input_undo[:])
    typed :: proc(text: string) {
        widgets.TextAreaSet(&scr.input, text)
        FindCandidates({members = {"bob", "bobby"}})
    }
    // the first Tab puts a whole candidate in, the next ones go through them
    typed("--allo")
    testing.expect(t, ScreenTab(false))
    testing.expect_value(t, widgets.TextAreaText(&scr.input), "--allow")
    testing.expect(t, ScreenTab(false))
    testing.expect_value(t, widgets.TextAreaText(&scr.input), "--allowed")
    testing.expect(t, ScreenTab(false))
    testing.expect_value(t, widgets.TextAreaText(&scr.input), "--allow")
    testing.expect(t, ScreenTab(true))                                     // Shift+Tab: back
    testing.expect_value(t, widgets.TextAreaText(&scr.input), "--allowed")
    // a single candidate is completed with a space, and the arguments follow at once
    typed("--sen")
    ScreenTab(false)
    testing.expect_value(t, widgets.TextAreaText(&scr.input), "--send ")
    FindCandidates({members = {"bob", "bobby"}})
    testing.expect_value(t, scr.cand_count, 3)                             // all, bob, bobby
    typed("--to ")
    ScreenTab(false)
    testing.expect_value(t, widgets.TextAreaText(&scr.input), "--to bob")  // a member's name at once, not "all" and not only a shared start
    typed("--to bo")
    ScreenTab(false)
    testing.expect_value(t, widgets.TextAreaText(&scr.input), "--to bob")
    ScreenTab(false)
    testing.expect_value(t, widgets.TextAreaText(&scr.input), "--to bobby")
    typed("--to bob")                                                      // the word is the first candidate: on to the next one
    ScreenTab(false)
    testing.expect_value(t, widgets.TextAreaText(&scr.input), "--to bobby")
    // a Backspace in the same frame: the candidates are stale and the popup is not drawn from them (it crashed on a word start past the cursor)
    typed("--to ")
    widgets.TextAreaSet(&scr.input, "--to")
    testing.expect(t, !PopupVisible())
    // nothing to complete: Tab is not taken
    typed("hello")
    testing.expect(t, !ScreenTab(false))
}

// A click on a button of a waiting question queues the line a person would type, and a click on the other one the other line.
@(test)
ScreenAskButtonsTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&scr_lock)
    @(static)
    memory: tui.MemoryBackend
    tui.MemoryBackendInit(&memory, 60, 3)
    defer tui.MemoryBackendDestroy(&memory)
    _, ok := tui.TuiInit(&scr.terminal, {
        backend = tui.TuiMemoryBackend(&memory), options = tui.OPTIONS_DEFAULT,
        cells = scr.cells[:], output = scr.output[:], events = scr.events[:], paste = scr.paste[:], clusters = scr.clusters[:], links = scr.links[:],
    })
    testing.expect(t, ok)
    widgets.UiInit(&scr.ui, &scr.terminal)
    drained: [MAX_LINE]byte
    for {
        if _, has := PopLine(drained[:]); !has {
            break
        }
    }
    click :: proc(x: int) {
        tui.TuiPushEvent(&scr.terminal, tui.Mouse{kind = .PRESS, button = .LEFT, x = x, y = 0})
        tui.TuiPushEvent(&scr.terminal, tui.Mouse{kind = .RELEASE, button = .LEFT, x = x, y = 0})
        tui.TuiClear(&scr.terminal)
        widgets.UiBegin(&scr.ui)
        ScreenAskRows({0, 0, 60, 1}, {{text = "bob offers the file x (3 bytes)", yes_label = "Accept", no_label = "Decline", yes = "--yes 7", no = "--no 7"}})
        widgets.UiEnd(&scr.ui)
    }
    click(-1)                                            // a frame to lay the buttons out
    click(40)                                            // Accept
    line: [MAX_LINE]byte
    length, has := PopLine(line[:])
    testing.expect(t, has)
    testing.expect_value(t, string(line[:length]), "--yes 7")
    click(55)                                            // Decline
    length, has = PopLine(line[:])
    testing.expect(t, has)
    testing.expect_value(t, string(line[:length]), "--no 7")
    click(5)                                             // the text is no button
    _, has = PopLine(line[:])
    testing.expect(t, !has)
    scr.terminal = {}
}

// A click on an answer of the question box queues its number, as typing it does.
@(test)
ScreenModalButtonsTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&scr_lock)
    @(static)
    memory: tui.MemoryBackend
    tui.MemoryBackendInit(&memory, 80, 24)
    defer tui.MemoryBackendDestroy(&memory)
    _, ok := tui.TuiInit(&scr.terminal, {
        backend = tui.TuiMemoryBackend(&memory), options = tui.OPTIONS_DEFAULT,
        cells = scr.cells[:], output = scr.output[:], events = scr.events[:], paste = scr.paste[:], clusters = scr.clusters[:], links = scr.links[:],
    })
    testing.expect(t, ok)
    widgets.UiInit(&scr.ui, &scr.terminal)
    widgets.TextAreaInit(&scr.input, scr.input_text[:], scr.input_undo[:])
    rules: ^ai.AllowRules = new(ai.AllowRules, context.temp_allocator)
    ScreenQuestion(ai.QuestionText(rules, "/work", .RUN, "make x", "run: make x"))
    frame :: proc() {
        tui.TuiClear(&scr.terminal)
        widgets.UiBegin(&scr.ui)
        ScreenModal(nil, tui.TuiScreenRect(&scr.terminal))
        widgets.UiEnd(&scr.ui)
    }
    row_of :: proc(text: string) -> int {
        buffer: [512]byte
        for y in 0 ..< 24 {
            if strings.contains(tui.TuiRowText(&scr.terminal, y, buffer[:]), text) {
                return y
            }
        }
        return -1
    }
    drain :: proc() {
        scratch: [MAX_LINE]byte
        for {
            if _, has := PopLine(scratch[:]); !has {
                break
            }
        }
    }
    drain()
    frame()
    for answer in ([?]struct {
        text, line: string,
    }{{"3) No", "3"}, {"1) Yes", "1"}}) {
        scr.answered = false
        y: int = row_of(answer.text)
        testing.expect(t, y >= 0, answer.text)
        tui.TuiPushEvent(&scr.terminal, tui.Mouse{kind = .PRESS, button = .LEFT, x = 40, y = y})
        tui.TuiPushEvent(&scr.terminal, tui.Mouse{kind = .RELEASE, button = .LEFT, x = 40, y = y})
        frame()
        line: [MAX_LINE]byte
        length, has := PopLine(line[:])
        testing.expect(t, has)
        testing.expect_value(t, string(line[:length]), answer.line)
        testing.expect(t, scr.answered)
        frame()
    }
    // Enter is the first answer, but not one typed as the question came; the answer clicked before does not stay under it
    line: [MAX_LINE]byte
    ScreenQuestion(ai.QuestionText(rules, "/work", .RUN, "make x", "run: make x"))
    frame()
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .ENTER})
    frame()
    _, early := PopLine(line[:])
    testing.expect(t, !early && !scr.answered)
    scr.question_tick = {}
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .ENTER})
    frame()
    length, has := PopLine(line[:])
    testing.expect(t, has && string(line[:length]) == "1" && scr.answered)
    scr.question_length = 0
    scr.terminal = {}
}

// A group without a password warns before it is joined (others can prompt the agent): Escape goes back to the page, a password makes the warning go away.
@(test)
ScreenSettingsPasswordWarningTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&scr_lock)
    @(static)
    memory: tui.MemoryBackend
    tui.MemoryBackendInit(&memory, 80, 24)
    defer tui.MemoryBackendDestroy(&memory)
    _, ok := tui.TuiInit(&scr.terminal, {
        backend = tui.TuiMemoryBackend(&memory), options = tui.OPTIONS_DEFAULT,
        cells = scr.cells[:], output = scr.output[:], events = scr.events[:], paste = scr.paste[:], clusters = scr.clusters[:], links = scr.links[:],
    })
    testing.expect(t, ok)
    widgets.UiInit(&scr.ui, &scr.terminal)
    folder: string = fmt.tprintf("%s/amsg_screen_warning_test", os.temp_dir(context.temp_allocator) or_else ".")
    os.remove_all(folder)
    os.set_env(SETTINGS_OVERRIDE, folder)
    saved_current, saved_idle, saved_group := current, idle, remembered_group
    remembered_group = ""
    defer {
        remembered_group = saved_group
        os.unset_env(SETTINGS_OVERRIDE)
        os.remove_all(folder)
        current, idle = saved_current, saved_idle
        reopen_requested = false
        scr.settings_open = false
        scr.settings.warn_open, scr.settings.warned = false, false
        scr.terminal = {}
    }
    current = {name = "alice", lan = true, role = .AUTO}
    idle = true
    reopen_requested = false
    SettingsOpen()
    frame :: proc() {
        tui.TuiClear(&scr.terminal)
        widgets.UiBegin(&scr.ui)
        ScreenSettings(tui.TuiScreenRect(&scr.terminal))
        widgets.UiEnd(&scr.ui)
    }
    frame()
    for character in "team" {
        tui.TuiPushEvent(&scr.terminal, tui.Key{code = .CHARACTER, character = character})
    }
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .ENTER})
    frame()
    testing.expect(t, scr.settings.warn_open && scr.settings_open && !reopen_requested)
    frame()
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .ESCAPE})
    frame()
    frame()
    testing.expect(t, !scr.settings.warn_open && scr.settings_open && !reopen_requested && current.channel == "")      // Back: nothing was applied
    // with a password there is nothing to warn about
    widgets.TextInputSet(&scr.settings.password, "secret")
    widgets.UiFocus(&scr.ui, &scr.settings.group)
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .ENTER})
    frame()
    testing.expect(t, !scr.settings.warn_open && !scr.settings_open && reopen_requested && current.channel == "team")
}

// The settings page: typing a group and pressing Enter applies it and asks for the connection; a bad name is refused and the page stays.
// The Freenet checkbox says in advance what the last resort path cannot do.
@(test)
ScreenSettingsFreenetHintTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&scr_lock)
    @(static)
    memory: tui.MemoryBackend
    tui.MemoryBackendInit(&memory, 80, 24)
    defer tui.MemoryBackendDestroy(&memory)
    _, ok := tui.TuiInit(&scr.terminal, {
        backend = tui.TuiMemoryBackend(&memory), options = tui.OPTIONS_DEFAULT,
        cells = scr.cells[:], output = scr.output[:], events = scr.events[:], paste = scr.paste[:], clusters = scr.clusters[:], links = scr.links[:],
    })
    testing.expect(t, ok)
    widgets.UiInit(&scr.ui, &scr.terminal)
    saved_current, saved_idle := current, idle
    defer {
        current, idle = saved_current, saved_idle
        scr.settings_open = false
        scr.settings = {}
        scr.terminal = {}
    }
    current = {name = "alice", lan = true, role = .AUTO, freenet = true}
    idle = true
    SettingsOpen()
    buffer: [512]byte
    hint: bool
    for _ in 0 ..< 2 {
        tui.TuiClear(&scr.terminal)
        widgets.UiBegin(&scr.ui)
        ScreenSettings(tui.TuiScreenRect(&scr.terminal))
        widgets.UiEnd(&scr.ui)
    }
    for y in 0 ..< 24 {
        hint ||= strings.contains(tui.TuiRowText(&scr.terminal, y, buffer[:]), "folders ~100")
    }
    testing.expect(t, hint, "the hint is on the page when Freenet is on")
}

@(test)
ScreenSettingsTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&scr_lock)
    reopen_requested = false            // other tests (not under this lock) set it as a side effect
    @(static)
    memory: tui.MemoryBackend
    tui.MemoryBackendInit(&memory, 80, 24)
    defer tui.MemoryBackendDestroy(&memory)
    _, ok := tui.TuiInit(&scr.terminal, {
        backend = tui.TuiMemoryBackend(&memory), options = tui.OPTIONS_DEFAULT,
        cells = scr.cells[:], output = scr.output[:], events = scr.events[:], paste = scr.paste[:], clusters = scr.clusters[:], links = scr.links[:],
    })
    testing.expect(t, ok)
    widgets.UiInit(&scr.ui, &scr.terminal)
    folder: string = fmt.tprintf("%s/amsg_screen_settings_test", os.temp_dir(context.temp_allocator) or_else ".")
    os.remove_all(folder)
    os.set_env(SETTINGS_OVERRIDE, folder)                // applying saves the settings: not into the real ones
    saved_current, saved_idle, saved_group := current, idle, remembered_group
    remembered_group = ""
    defer {
        remembered_group = saved_group
        os.unset_env(SETTINGS_OVERRIDE)
        os.remove_all(folder)
        current, idle = saved_current, saved_idle
        reopen_requested = false
        scr.settings_open = false
        scr.terminal = {}
    }
    current = {name = "alice", lan = true, role = .AUTO}
    idle = true
    reopen_requested = false
    SettingsOpen()
    frame :: proc() {
        tui.TuiClear(&scr.terminal)
        widgets.UiBegin(&scr.ui)
        ScreenSettings(tui.TuiScreenRect(&scr.terminal))
        widgets.UiEnd(&scr.ui)
    }
    frame()
    buffer: [512]byte
    shown: bool
    for y in 0 ..< 24 {
        shown ||= strings.contains(tui.TuiRowText(&scr.terminal, y, buffer[:]), "amsg settings")
    }
    testing.expect(t, shown)
    for character in "team" {
        tui.TuiPushEvent(&scr.terminal, tui.Key{code = .CHARACTER, character = character})
    }
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .ENTER})
    frame()
    // a group without a password: the popup asks first, Connect anyway goes on
    testing.expect(t, scr.settings.warn_open && scr.settings_open && !reopen_requested)
    frame()
    for y in 0 ..< 24 {
        line: string = tui.TuiRowText(&scr.terminal, y, buffer[:])
        if at := strings.index(line, "Connect anyway"); at >= 0 {
            x: int = widgets.TextCells(line[:at]) + 1
            tui.TuiPushEvent(&scr.terminal, tui.Mouse{kind = .PRESS, button = .LEFT, x = x, y = y})
            tui.TuiPushEvent(&scr.terminal, tui.Mouse{kind = .RELEASE, button = .LEFT, x = x, y = y})
            break
        }
    }
    frame()
    frame()
    testing.expect_value(t, current.channel, "team")
    testing.expect_value(t, current.name, "alice")
    testing.expect(t, reopen_requested)
    testing.expect(t, !scr.settings_open)
    // a name with a space is refused
    reopen_requested = false
    SettingsOpen()
    widgets.TextInputSet(&scr.settings.name, "two words")
    widgets.UiFocus(&scr.ui, &scr.settings.name)
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .ENTER})
    frame()
    testing.expect(t, scr.settings_open && !reopen_requested)
    testing.expect(t, scr.settings.message_length > 0)
}

// Clicks on the settings page: a checkbox flips and Connect applies it; Leave group asks to leave and closes the page.
@(test)
ScreenSettingsClicksTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&scr_lock)
    @(static)
    memory: tui.MemoryBackend
    tui.MemoryBackendInit(&memory, 80, 24)
    defer tui.MemoryBackendDestroy(&memory)
    _, ok := tui.TuiInit(&scr.terminal, {
        backend = tui.TuiMemoryBackend(&memory), options = tui.OPTIONS_DEFAULT,
        cells = scr.cells[:], output = scr.output[:], events = scr.events[:], paste = scr.paste[:], clusters = scr.clusters[:], links = scr.links[:],
    })
    testing.expect(t, ok)
    widgets.UiInit(&scr.ui, &scr.terminal)
    folder: string = fmt.tprintf("%s/amsg_screen_clicks_test", os.temp_dir(context.temp_allocator) or_else ".")
    os.remove_all(folder)
    os.set_env(SETTINGS_OVERRIDE, folder)
    saved_current, saved_idle, saved_relay, saved_group := current, idle, relay_wanted, remembered_group
    saved_seen_start := channels_seen
    channels_seen = {}
    defer {
        channels_seen = saved_seen_start
        remembered_group = saved_group
        os.unset_env(SETTINGS_OVERRIDE)
        os.remove_all(folder)
        current, idle, relay_wanted = saved_current, saved_idle, saved_relay
        reopen_requested, leave_requested = false, false
        scr.settings_open = false
        scr.terminal = {}
    }
    current = {name = "alice", channel = "team", lan = true, role = .AUTO}
    idle = false
    reopen_requested, leave_requested = false, false
    SettingsOpen()
    frame :: proc() {
        tui.TuiClear(&scr.terminal)
        widgets.UiBegin(&scr.ui)
        ScreenSettings(tui.TuiScreenRect(&scr.terminal))
        widgets.UiEnd(&scr.ui)
    }
    row_of :: proc(text: string) -> (y: int, x: int) {
        buffer: [512]byte
        for row in 0 ..< 24 {
            line: string = tui.TuiRowText(&scr.terminal, row, buffer[:])
            if at := strings.index(line, text); at >= 0 {
                return row, widgets.TextCells(line[:at]) + 1
            }
        }
        return -1, -1
    }
    click :: proc(x: int, y: int) {
        tui.TuiPushEvent(&scr.terminal, tui.Mouse{kind = .PRESS, button = .LEFT, x = x, y = y})
        tui.TuiPushEvent(&scr.terminal, tui.Mouse{kind = .RELEASE, button = .LEFT, x = x, y = y})
        frame()
    }
    frame()
    // the text of the first field is selected: typing replaces it
    testing.expect(t, widgets.UiFocused(&scr.ui, &scr.settings.name))
    for character in "bo" {
        tui.TuiPushEvent(&scr.terminal, tui.Key{code = .CHARACTER, character = character})
    }
    frame()
    testing.expect_value(t, widgets.TextInputText(&scr.settings.name), "bo")
    // Tab goes to the next setting, Shift+Tab back, and past the last one to the first
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .TAB, modifiers = {.SHIFT}})
    frame()
    testing.expect(t, widgets.UiFocused(&scr.ui, &scr.settings.page))          // the tabs come before the first field
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .TAB, modifiers = {.SHIFT}})
    frame()
    testing.expect(t, widgets.UiFocused(&scr.ui, &scr.settings.buttons[4]))     // back from the first to the last
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .TAB})
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .TAB})
    frame()
    testing.expect(t, widgets.UiFocused(&scr.ui, &scr.settings.name))
    order: [3]rawptr = {&scr.settings.group, &scr.settings.password, &scr.settings.role}
    for target in order {
        tui.TuiPushEvent(&scr.terminal, tui.Key{code = .TAB})
        frame()
        testing.expect(t, widgets.UiFocused(&scr.ui, target))
    }
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .TAB, modifiers = {.SHIFT}})
    frame()
    testing.expect(t, widgets.UiFocused(&scr.ui, &scr.settings.password))
    y, x := row_of("Find others on this network")
    testing.expect(t, y >= 0)
    click(x, y)
    testing.expect(t, !scr.settings.lan)                 // flipped
    click(x, y)
    testing.expect(t, scr.settings.lan)
    y, x = row_of("Accept files without asking")
    click(x, y)
    testing.expect(t, scr.settings.accept)
    y, x = row_of("Apply ")
    click(x, y)
    testing.expect(t, !scr.settings_open && current.auto_accept && current.lan)
    testing.expect(t, reopen_requested)                  // a changed option joins again
    stored, found := StoredLoad(context.temp_allocator)
    testing.expect(t, found && stored.accept && stored.group == "team")
    // Copy config: the line for what the page is filled with goes to the clipboard and the log; nothing is applied or joined
    saved_launch := launch
    defer launch = saved_launch
    launch.messenger = current
    reopen_requested = false
    SettingsOpen()
    widgets.TextInputSet(&scr.settings.name, "zed")
    widgets.TextInputSet(&scr.settings.group, "other")
    frame()
    y, x = row_of("Copy config")
    click(x, y)
    copied: string = widgets.UiClipboard(&scr.ui)
    testing.expect(t, strings.contains(copied, "other") && strings.contains(copied, "--name zed"), copied)
    testing.expect(t, !scr.settings_open && !reopen_requested && current.name != "zed" && current.channel == "team")
    // opened again the page is as it was left, until the program's own settings change
    SettingsOpen()
    testing.expect_value(t, widgets.TextInputText(&scr.settings.name), "zed")
    testing.expect_value(t, widgets.TextInputText(&scr.settings.group), "other")
    current.name = "alice2"
    SettingsOpen()
    testing.expect_value(t, widgets.TextInputText(&scr.settings.name), "alice2")
    testing.expect_value(t, widgets.TextInputText(&scr.settings.group), "team")
    // Leave group
    SettingsOpen()
    frame()
    y, x = row_of("Leave group")
    click(x, y)
    testing.expect(t, leave_requested && !scr.settings_open)
    leave_requested, reopen_requested = false, false
    SettingsOpen()
    frame()
    y, x = row_of("Invite someone")
    click(x, y)
    testing.expect(t, invite_requested && !scr.settings_open)
    invite_requested = false
    SettingsOpen()
    frame()
    // the second page: control of this device needs a password on the group, and the page stays until it is given
    current.password = ""
    SettingsOpen()
    frame()
    y, x = row_of("Agents and control")
    click(x, y)
    testing.expect_value(t, scr.settings.page, 1)
    y, x = row_of("Control")
    click(x + 12, y)
    for character in "bob" {
        tui.TuiPushEvent(&scr.terminal, tui.Key{code = .CHARACTER, character = character})
    }
    frame()
    testing.expect_value(t, widgets.TextInputText(&scr.settings.control), "bob")
    y, x = row_of("Apply ")
    click(x, y)
    testing.expect(t, scr.settings_open && scr.settings.message_length > 0)
    // Tab walks the second page: the tabs, then control, lending, ... and round to the tabs again
    scr.settings.message_length = 0
    widgets.UiFocus(&scr.ui, &scr.settings.control)
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .TAB})
    frame()
    testing.expect(t, widgets.UiFocused(&scr.ui, &scr.settings.lend))
    // member names: Tab completes the word before the cursor, and moves on when there is nothing to complete
    scr.lists.members = {"bob", "bobby", "carol"}
    defer scr.lists = {}
    widgets.UiFocus(&scr.ui, &scr.settings.lend)
    widgets.TextInputSet(&scr.settings.lend, "")
    for character in "ca" {
        tui.TuiPushEvent(&scr.terminal, tui.Key{code = .CHARACTER, character = character})
    }
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .TAB})
    frame()
    testing.expect_value(t, widgets.TextInputText(&scr.settings.lend), "carol, ")
    testing.expect(t, widgets.UiFocused(&scr.ui, &scr.settings.lend))
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .CHARACTER, character = 'b'})
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .TAB})
    frame()
    testing.expect_value(t, widgets.TextInputText(&scr.settings.lend), "carol, bob, ")  // bob and bobby: one press, the first
    for character in "bobb" {
        tui.TuiPushEvent(&scr.terminal, tui.Key{code = .CHARACTER, character = character})
    }
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .TAB})
    frame()
    testing.expect_value(t, widgets.TextInputText(&scr.settings.lend), "carol, bob, bobby, ")
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .TAB})                               // nothing typed: on to the next setting
    frame()
    testing.expect(t, widgets.UiFocused(&scr.ui, &scr.settings.share))
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .TAB})
    frame()
    testing.expect(t, widgets.UiFocused(&scr.ui, &scr.settings.embed_allow))
    // the group field completes from the groups known (earlier runs and this one)
    saved_seen := channels_seen
    defer channels_seen = saved_seen
    channels_seen = {"team", "tea-room", "lab", "", "", "", "", ""}
    scr.settings.page = 0
    widgets.TextInputSet(&scr.settings.group, "")
    widgets.UiFocus(&scr.ui, &scr.settings.group)
    for character in "te" {
        tui.TuiPushEvent(&scr.terminal, tui.Key{code = .CHARACTER, character = character})
    }
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .TAB})
    frame()
    testing.expect_value(t, widgets.TextInputText(&scr.settings.group), "team")
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .TAB})
    frame()
    testing.expect(t, widgets.UiFocused(&scr.ui, &scr.settings.password))                // a finished name: nothing to add, on to the next setting
    channels_seen = {"tea", "team", "", "", "", "", "", ""}
    widgets.TextInputSet(&scr.settings.group, "tea")
    widgets.UiFocus(&scr.ui, &scr.settings.group)
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .TAB})
    frame()
    testing.expect(t, widgets.UiFocused(&scr.ui, &scr.settings.password))
}


// Apply on the second tab with a real session: control and lending are set from the page (with a password), the options reach the session, the
// names that were there before are replaced, and without a password nothing at all is changed.
@(test)
ScreenSettingsSessionTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&scr_lock)
    @(static)
    memory: tui.MemoryBackend
    tui.MemoryBackendInit(&memory, 80, 24)
    defer tui.MemoryBackendDestroy(&memory)
    _, ok := tui.TuiInit(&scr.terminal, {
        backend = tui.TuiMemoryBackend(&memory), options = tui.OPTIONS_DEFAULT,
        cells = scr.cells[:], output = scr.output[:], events = scr.events[:], paste = scr.paste[:], clusters = scr.clusters[:], links = scr.links[:],
    })
    testing.expect(t, ok)
    widgets.UiInit(&scr.ui, &scr.terminal)
    folder: string = fmt.tprintf("%s/amsg_screen_session_test", os.temp_dir(context.temp_allocator) or_else ".")
    os.remove_all(folder)
    os.set_env(SETTINGS_OVERRIDE, folder)
    m: ^ai.Messenger = new(ai.Messenger)
    random: [6]byte
    crypto.rand_bytes(random[:])
    opened: bool = ai.MessengerOpen(m, {channel = fmt.tprintf("apply-%02x%02x%02x%02x", random[0], random[1], random[2], random[3]), name = "me", role = .HOST, lan = true}, p2p.LinkNow())
    testing.expect(t, opened)
    saved_session, saved_current, saved_idle, saved_group, saved_seen := session, current, idle, remembered_group, channels_seen
    session = new(ai.Session)
    testing.expect(t, ai.SessionInit(session, m, {}))
    channels_seen = {}
    defer {
        ai.SessionClose(session, p2p.LinkNow())
        ai.MessengerClose(m)
        free(session)
        free(m)
        session, current, idle, remembered_group, channels_seen = saved_session, saved_current, saved_idle, saved_group, saved_seen
        reopen_requested = false
        os.unset_env(SETTINGS_OVERRIDE)
        os.remove_all(folder)
        scr.settings_open = false
        scr.terminal = {}
    }
    current = {name = "me", channel = m.config.channel, lan = true, role = .HOST}
    idle = false
    reopen_requested = false
    ai.RemoteSetNames(session, "old")                    // what an earlier run left: it must go
    SettingsOpen()
    s: ^SettingsState = &scr.settings
    testing.expect_value(t, widgets.TextInputText(&s.control), "old")
    frame :: proc() {
        tui.TuiClear(&scr.terminal)
        widgets.UiBegin(&scr.ui)
        ScreenSettings(tui.TuiScreenRect(&scr.terminal))
        widgets.UiEnd(&scr.ui)
    }
    // names without a password: refused, nothing changes
    s.page = 1
    widgets.TextInputSet(&s.control, "bob, carol")
    widgets.TextInputSet(&s.lend, "dave")
    widgets.TextInputSet(&s.share, "erin")
    s.agent_all, s.others_start = true, true
    s.embed_allow.selected, s.listen.selected = int(ai.EmbedAllow.EDIT), int(ai.ListenMode.ALL)
    s.others_prompt = true
    widgets.UiFocus(&scr.ui, &s.control)
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .ENTER})
    frame()
    testing.expect(t, scr.settings_open && s.message_length > 0)
    testing.expect_value(t, ai.RemoteNames(session), "old")
    testing.expect_value(t, ai.EmbedLendNames(session), "")
    testing.expect(t, !session.config.agent_allow_all && !session.config.allow_remote && !session.config.prompts_open)
    testing.expect(t, session.embed.allow == .ASK && session.config.listen == .MENTIONS)
    // with the password of the group: everything is taken over
    s.page = 0
    widgets.TextInputSet(&s.password, "a long password")
    widgets.UiFocus(&scr.ui, &s.control)
    s.page = 1
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .ENTER})
    frame()
    testing.expect(t, !scr.settings_open)
    testing.expect_value(t, ai.RemoteNames(session), "bob, carol")
    testing.expect_value(t, ai.EmbedLendNames(session), "dave")
    testing.expect_value(t, ai.ShareNames(session), "erin")
    testing.expect(t, session.config.agent_allow_all && session.config.allow_remote && session.config.prompts_open)
    testing.expect(t, session.embed.allow == .EDIT && session.config.listen == .ALL)
    testing.expect_value(t, current.password, "a long password")
    kept, kept_found := StoredLoad(context.temp_allocator)
    testing.expect(t, kept_found && kept.password == "a long password")
    testing.expect(t, reopen_requested)                  // the password changed: the group is joined again with it
    // the page "Agents and control" is kept in the settings file too: it is what the program starts with next time
    stored, found := StoredLoad(context.temp_allocator)
    testing.expect(t, found && stored.name == "me" && stored.grants)
    testing.expect(t, stored.control == "bob, carol" && stored.lend == "dave" && stored.share == "erin")
    testing.expect(t, stored.agent_all && stored.others_start && !stored.prompts_off)
    testing.expect(t, stored.embed_allow == u8(ai.EmbedAllow.EDIT) && stored.listen == u8(ai.ListenMode.ALL))
    // the page shows what the session has when it is opened again, and an empty field takes the names back
    SettingsOpen()
    testing.expect_value(t, widgets.TextInputText(&s.control), "bob, carol")
    testing.expect_value(t, widgets.TextInputText(&s.lend), "dave")
    testing.expect_value(t, widgets.TextInputText(&s.share), "erin")
    testing.expect(t, s.agent_all && s.others_start && s.embed_allow.selected == int(ai.EmbedAllow.EDIT) && s.others_prompt)
    widgets.TextInputSet(&s.control, "")
    widgets.TextInputSet(&s.lend, "")
    widgets.TextInputSet(&s.share, "")
    s.page = 1
    widgets.UiFocus(&scr.ui, &s.control)
    tui.TuiPushEvent(&scr.terminal, tui.Key{code = .ENTER})
    frame()
    testing.expect_value(t, ai.RemoteNames(session), "")
    testing.expect_value(t, ai.EmbedLendNames(session), "")
    testing.expect_value(t, ai.ShareNames(session), "")
}

@(test)
ScreenClockTest :: proc(t: ^testing.T) {
    moment: time.Time = time.unix(1_800_000_000, 0)      // 2027-01-15 08:00:00 UTC
    testing.expect_value(t, ClockText(moment, 0), "08:00")
    testing.expect_value(t, ClockText(moment, 5 * time.Hour + 45 * time.Minute), "13:45")
    testing.expect_value(t, ClockText(moment, -9 * time.Hour), "23:00")
    // a sent message shows its time in front of the first line only
    sync.mutex_guard(&scr_lock)
    widgets.LogInit(&scr.log, scr.log_data[:], scr.log_entries[:])
    scr.partial_length = 0
    widgets.TextAreaInit(&scr.input, scr.input_text[:], scr.input_undo[:])   // submitting clears the typing area
    scr.browsing, scr.history_path = -1, ""
    saved_session := session                             // submitting looks at whether a question is open
    session = new(ai.Session)
    defer {
        free(session)
        session = saved_session
    }
    ScreenSubmit("hello\nsecond line")
    count: int = widgets.LogCount(&scr.log)
    testing.expect(t, count >= 2)
    first: string = widgets.LogText(&scr.log, count - 2)
    testing.expect(t, strings.has_prefix(first, "[dim]") && strings.contains(first, "[/] [") && strings.contains(first, "> hello"), first)
    testing.expect(t, !strings.has_prefix(widgets.LogText(&scr.log, count - 1), "[dim]"))
    testing.expect(t, strings.contains(widgets.LogText(&scr.log, count - 1), "> second line"))
}

// A long reply comes in pieces: the next one goes on under the last, unless something else was printed in between.
@(test)
ScreenAgentContinueTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&scr_lock)
    widgets.LogInit(&scr.log, scr.log_data[:], scr.log_entries[:])
    scr.partial_length = 0
    scr.active = true
    defer scr.active = false
    ScreenAgentBegin("<agent> ", "")
    ScreenWrite("<agent> first\n")
    ScreenAgentEnd()
    testing.expect(t, ScreenAgentContinue())
    ScreenWrite("second\n")
    ScreenAgentEnd()
    testing.expect_value(t, widgets.LogCount(&scr.log), 2)
    testing.expect_value(t, widgets.LogText(&scr.log, 1), "  second")
    ScreenWrite("* joined\n")
    testing.expect(t, !ScreenAgentContinue())
}

// A message of a member gets the time of arrival on its first line; what an agent says (`ScreenAgentBegin`), notes and every other line do not.
@(test)
ScreenStampReceivedTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&scr_lock)
    widgets.LogInit(&scr.log, scr.log_data[:], scr.log_entries[:])
    scr.partial_length = 0
    scr.active = true
    defer scr.active = false
    ScreenStamp()
    ScreenWrite("<bob> hi [there]\nsecond\n")
    ScreenWrite("* joined\n")
    ScreenAgentBegin("<bob's agent> ", "")
    ScreenWrite("<bob's agent> answer\n")
    ScreenAgentEnd()
    count: int = widgets.LogCount(&scr.log)
    first: string = widgets.LogText(&scr.log, 0)
    testing.expect(t, strings.has_prefix(first, "[dim]") && strings.has_suffix(first, "[/] <bob> hi [[there]"), first)
    testing.expect_value(t, widgets.LogText(&scr.log, 1), "second")
    testing.expect_value(t, widgets.LogText(&scr.log, 2), "[dim]* joined[/]")
    for i in 3 ..< count {
        line: string = widgets.LogText(&scr.log, i)
        at: int = strings.index(line, "[dim]")
        testing.expect(t, at < 0 || at + 5 >= len(line) || line[at + 5] < '0' || line[at + 5] > '9', line)     // no time in front
    }
    scr.stamp_next = false
}

@(test)
ScreenQuitPressTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&scr_lock)
    scr.quit_armed = false
    start: time.Tick = time.tick_now()
    testing.expect(t, !ScreenQuitWarning(start))
    testing.expect(t, !ScreenQuitPress(start))
    testing.expect(t, ScreenQuitWarning(start))
    testing.expect_value(t, QuitLabel(start), "Press Ctrl+C again to quit (2.0 s)")
    testing.expect_value(t, QuitLabel({start._nsec + i64(500 * time.Millisecond)}), "Press Ctrl+C again to quit (1.5 s)")
    later: time.Tick = {start._nsec + i64(3 * time.Second)}
    testing.expect(t, !ScreenQuitWarning(later))           // the warning goes away
    testing.expect(t, !ScreenQuitPress(later))             // too late: it only warns again
    again: time.Tick = {later._nsec + i64(time.Second)}
    testing.expect(t, ScreenQuitPress(again))
    scr.quit_armed = false
}

// The agent page: menus with submenus choose the agent and the allow modes, and the three buttons queue what a person would type.
@(test)
ScreenAgentPageTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&scr_lock)
    @(static)
    memory: tui.MemoryBackend
    tui.MemoryBackendInit(&memory, 100, 30)
    defer tui.MemoryBackendDestroy(&memory)
    _, ok := tui.TuiInit(&scr.terminal, {
        backend = tui.TuiMemoryBackend(&memory), options = tui.OPTIONS_DEFAULT,
        cells = scr.cells[:], output = scr.output[:], events = scr.events[:], paste = scr.paste[:], clusters = scr.clusters[:], links = scr.links[:],
    })
    testing.expect(t, ok)
    widgets.UiInit(&scr.ui, &scr.terminal)
    folder: string = fmt.tprintf("%s/amsg_screen_agent_test", os.temp_dir(context.temp_allocator) or_else ".")
    os.remove_all(folder)
    os.set_env(SETTINGS_OVERRIDE, folder)
    m: ^ai.Messenger = new(ai.Messenger)
    random: [6]byte
    crypto.rand_bytes(random[:])
    opened: bool = ai.MessengerOpen(m, {channel = fmt.tprintf("agentpage-%02x%02x%02x%02x", random[0], random[1], random[2], random[3]), name = "me", role = .HOST, lan = true}, p2p.LinkNow())
    testing.expect(t, opened)
    saved_session, saved_current, saved_idle, saved_pick, saved_start := session, current, idle, agent_pick, agent_command_start
    session = new(ai.Session)
    testing.expect(t, ai.SessionInit(session, m, {agent_command = "claude"}))
    defer {
        ai.SessionClose(session, p2p.LinkNow())
        ai.MessengerClose(m)
        free(session)
        free(m)
        session, current, idle, agent_pick, agent_command_start = saved_session, saved_current, saved_idle, saved_pick, saved_start
        os.unset_env(SETTINGS_OVERRIDE)
        os.remove_all(folder)
        scr.settings_open = false
        scr.terminal = {}
    }
    current = {name = "me", channel = m.config.channel, lan = true, role = .HOST}
    idle = false
    agent_pick, agent_command_start = {}, ""
    drained: [MAX_LINE]byte
    for {
        if _, has := PopLine(drained[:]); !has {
            break
        }
    }
    SettingsOpen()
    s: ^SettingsState = &scr.settings
    testing.expect_value(t, agent_command_start, "claude")
    frame :: proc() {
        tui.TuiClear(&scr.terminal)
        widgets.UiBegin(&scr.ui)
        ScreenSettings(tui.TuiScreenRect(&scr.terminal))
        widgets.UiEnd(&scr.ui)
    }
    row_of :: proc(text: string) -> (y: int, x: int) {
        buffer: [512]byte
        for row in 0 ..< 30 {
            line: string = tui.TuiRowText(&scr.terminal, row, buffer[:])
            if at := strings.index(line, text); at >= 0 {
                return row, widgets.TextCells(line[:at]) + 1
            }
        }
        return -1, -1
    }
    click_text :: proc(text: string) -> bool {
        y, x := row_of(text)
        if y < 0 {
            return false
        }
        tui.TuiPushEvent(&scr.terminal, tui.Mouse{kind = .PRESS, button = .LEFT, x = x, y = y})
        tui.TuiPushEvent(&scr.terminal, tui.Mouse{kind = .RELEASE, button = .LEFT, x = x, y = y})
        frame()
        return true
    }
    popped :: proc() -> string {
        line: [MAX_LINE]byte
        length, has := PopLine(line[:])
        return strings.clone(string(line[:length]), context.temp_allocator) if has else "<nothing>"
    }
    s.page = 2
    frame()
    // the agent: a menu with a submenu
    testing.expect(t, click_text("Default model ▾"))
    testing.expect(t, click_text("Claude Code"))
    testing.expect(t, click_text("Sonnet"))
    testing.expect_value(t, s.agent_choice, 2)
    // the allow modes: three submenus
    testing.expect(t, click_text("own tools: ask"))
    testing.expect(t, click_text("Borrowed agent on this device"))
    testing.expect(t, click_text("Edit: files in the folder"))
    testing.expect_value(t, s.embed_allow.selected, int(ai.EmbedAllow.EDIT))
    testing.expect(t, click_text("own tools: ask"))
    testing.expect(t, click_text("My agent's tools"))
    testing.expect(t, click_text("Run without asking"))
    testing.expect(t, s.agent_all)
    // a member's agent needs the member
    testing.expect(t, click_text("  Ask member "))
    testing.expect(t, s.message_length > 0 && scr.settings_open)
    testing.expect_value(t, popped(), "<nothing>")
    widgets.TextInputSet(&s.member, "bob")
    testing.expect(t, click_text("  Ask member "))
    testing.expect_value(t, popped(), "--spawn bob sonnet")
    testing.expect(t, !scr.settings_open)
    testing.expect(t, session.embed.allow == .EDIT && session.config.agent_allow_all)   // in force at once
    // borrowing and your own agent
    SettingsOpen()
    s.page = 2
    s.agent_choice = 4                                   // a custom agent: its own program and model
    widgets.TextInputSet(&s.agent_command, "my-agent")
    widgets.TextInputSet(&s.agent_model, "-bad")
    widgets.TextInputSet(&s.member, "bob")
    frame()
    testing.expect(t, click_text(" Borrow "))
    testing.expect(t, scr.settings_open && s.message_length > 0)             // a model id that looks like an option
    widgets.TextInputSet(&s.agent_model, "model-1")
    s.message_length = 0
    testing.expect(t, click_text(" Borrow "))
    testing.expect_value(t, popped(), "--embed bob model-1")
    SettingsOpen()
    s.page = 2
    testing.expect_value(t, s.agent_choice, 4)           // remembered
    testing.expect_value(t, widgets.TextInputText(&s.agent_command), "my-agent")
    frame()
    testing.expect(t, click_text(" Start here "))
    testing.expect_value(t, popped(), "--spawn model-1")
    testing.expect_value(t, session.config.agent_command, "my-agent")
    // a model of Claude Code goes back to the program the session started with
    SettingsOpen()
    s.page = 2
    s.agent_choice = 3
    frame()
    testing.expect(t, click_text(" Start here "))
    testing.expect_value(t, popped(), "--spawn opus")
    testing.expect_value(t, session.config.agent_command, "claude")
}

// `--allow` takes a mode when the word is one, else it is a command rule; the mode goes to the agent that is meant.
@(test)
AllowModeTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&scr_lock)                          // the session is one for every test thread
    testing.expect(t, AllowIsMode("edit") && AllowIsMode(" ALL "))
    testing.expect(t, !AllowIsMode("git status") && !AllowIsMode("") && !AllowIsMode("editor"))
    saved := session
    session = new(ai.Session)
    defer {
        free(session)
        session = saved
    }
    AllowMode("edit")                                    // no agent yet: kept for the next borrowed one
    testing.expect(t, session.embed.allow == .EDIT && !session.config.agent_allow_all)
    AllowMode("all")                                     // and for the next own agent
    testing.expect(t, session.embed.allow == .ALL && session.config.agent_allow_all)
    session.embed.borrow = .WAITING                      // a borrowed agent: only its mode changes
    AllowMode("ask")
    testing.expect(t, session.embed.allow == .ASK && session.config.agent_allow_all && session.config.allow_remote)
    session.embed.borrow = .NONE                         // with no agent at all, "ask" restricts everything
    AllowMode("ask")
    testing.expect(t, !session.config.agent_allow_all && !session.config.allow_remote && session.config.trust == .ASK)
}
