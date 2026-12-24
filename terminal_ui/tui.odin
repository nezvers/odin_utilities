package tui

import "core:testing"

// A terminal as a screen of cells: draw into the back buffer, `TuiPresent` writes what changed. Keys, the mouse, a paste and a resize come back
// as events. The terminal itself is a `Backend` (a table of procedures, like the platform interface of Karl2D): the native one for this system
// (`TuiNativeBackend`: a Windows console or a POSIX terminal), or the memory one for tests and for a terminal program of our own.
//
// Memory: the caller owns all of it. `TuiConfig` takes the cells, the output buffer, the event ring and the paste buffer; nothing here allocates.
// The cells need room for two screens of the biggest size the program wants (2 * columns * rows); a terminal bigger than that is cut.

Options :: enum u8 {
    ALT_SCREEN,                                          // a screen of its own, the shell's text comes back at the end
    MOUSE,                                               // clicks, drags and the wheel as events
    BRACKETED_PASTE,                                     // a paste is one event instead of many keys
    FOCUS,                                               // the window gains or loses focus
    KITTY_KEYBOARD,                                      // ask the terminal for Shift+Enter, Ctrl+letter and the like as their own codes
    SYNC_UPDATE,                                         // a frame appears at once (terminals that do not know it ignore it)
    QUERY,                                               // ask what the terminal can do at the start (`TuiTerminal`: sixel, kitty graphics, the pixels of a cell)
    LEGACY_CONSOLE,                                      // Windows: no escape sequences even where the console has them (16 colors, `WriteConsoleOutput`); chosen by itself when the console has none
}

OptionSet :: bit_set[Options;u8]

OPTIONS_DEFAULT :: OptionSet{.ALT_SCREEN, .BRACKETED_PASTE, .KITTY_KEYBOARD, .SYNC_UPDATE, .QUERY, .MOUSE}

// What a terminal has to be able to do. `state` is whatever the backend keeps (see the structs of the backends).
Backend :: struct #all_or_none {
    state: rawptr,

    // The console tells modifiers and keys by itself (Windows): the program need not ask the terminal for the kitty keyboard protocol.
    reports_keys: bool,

    // Takes the terminal over (raw input, the console mode, mouse and focus reports as the options say). False with a reason when it cannot
    // (not a terminal, too old a console).
    open: proc(state: rawptr, options: OptionSet) -> (reason: string, ok: bool),
    // Gives it back as it was found. Safe to call twice.
    close: proc(state: rawptr),
    // The visible size in cells.
    size: proc(state: rawptr) -> (columns: int, rows: int),
    // Waits up to `timeout_ms` (0 = do not wait, -1 = until something comes) for input and hands it over with `TuiFeedBytes` (what a terminal sends)
    // or `TuiPushEvent` (a console that has events of its own). Returns how many bytes or events it handed over.
    read: proc(state: rawptr, tui: ^Tui, timeout_ms: int) -> int,
    write: proc(state: rawptr, bytes: []byte),
    // Stops the program like Ctrl+Z in a shell (POSIX: the terminal is given back, the process sleeps until the shell continues it); nothing
    // elsewhere. The terminal is taken over again by `TuiPoll` when `resumed` says so.
    suspend: proc(state: rawptr),
    // True once after the program was continued from a suspension (the backend has put the terminal's input mode back already).
    resumed: proc(state: rawptr) -> bool,
    // True when the terminal does not understand escape sequences (an old Windows console): what the program writes as bytes is dropped, and
    // `draw` shows the frame instead. Asked once after `open`.
    legacy: proc(state: rawptr) -> bool,
    // Shows the back buffer of a legacy terminal (the cells that differ from the front buffer); false (and nothing done) for the others.
    draw: proc(state: rawptr, t: ^Tui) -> bool,
    // The mouse reports are switched on or off while running (the console modes of a native console; escape sequences are the caller's, `TuiMouse`).
    mouse: proc(state: rawptr, on: bool),
    // What the terminal's font has when it has no fallback (the classic Windows console): `BasicGlyph` replaces what it lacks.
    glyphs: proc(state: rawptr) -> GlyphSupport,
}

// FULL: a terminal with fallback fonts. BASIC: one font with the box lines, blocks and arrows (Consolas). NARROW: one font with little more than
// code page 437 (Lucida Console, the raster fonts): heavy and rounded lines, small triangles and the large dot are replaced too.
GlyphSupport :: enum u8 {
    FULL,
    BASIC,
    NARROW,
}

TuiConfig :: struct {
    backend: Backend,
    options: OptionSet,
    cells: []Cell,                                       // 2 * columns * rows of the biggest screen
    output: []byte,                                      // one frame is written in pieces of this size (a few KB is enough, more means fewer writes)
    events: []Event,                                     // events that wait to be read (the oldest are kept, new ones are dropped when it is full)
    paste: []byte,                                       // the text of a paste (a longer one arrives cut)
    links: []Link,                                       // the table of urls cells can link to, at most LINK_POOL_MAX entries; empty: no hyperlinks
    clusters: []Cluster,                                 // the table of characters that are drawn together (an accent on a letter, a flag, an emoji sequence), at most CLUSTER_POOL_MAX entries; empty: only the first character of such a cluster is drawn
}

Rect :: struct {
    x, y, width, height: int,
}

CLIP_MAX :: 8

Tui :: struct {
    backend: Backend,
    options: OptionSet,
    open: bool,
    columns, rows: int,                                  // the screen of the program (cut to what the storage holds)
    terminal_columns, terminal_rows: int,                // the terminal as it is
    capacity: int,                                       // cells of one screen the storage can hold
    storage: []Cell,
    front: []Cell,                                       // what the terminal shows
    back: []Cell,                                        // what the program draws
    output: []byte,
    output_length: int,
    events: []Event,
    event_head: int,
    event_count: int,
    events_dropped: int,
    parser: Parser,
    clips: [CLIP_MAX]Rect,
    clip_count: int,
    cursor_x, cursor_y: int,
    cursor_visible: bool,
    shown: ScreenState,                                  // what the terminal was last told about the cursor and colors
    clusters: []Cluster,
    cluster_count: int,
    raws: [RAW_MAX]Raw,                                  // the pictures of this frame (see raw.odin)
    raw_count: int,
    raws_shown: [RAW_MAX]Raw,                            // what the terminal shows of them
    raw_shown_count: int,
    terminal: Terminal,
    legacy: bool,                                        // see `Backend.legacy`
    basic_glyphs: bool,                                  // see `Backend.glyphs` (BASIC or NARROW); a program may set it itself
    narrow_glyphs: bool,                                 //   NARROW (only read with `basic_glyphs`)
    links: []Link,
    link_count: int,
    title: [TITLE_MAX]u8,
    title_length: int,
    title_set, title_dirty, title_pushed: bool,
    cursor_shape: CursorShape,
    cursor_blink: bool,
    cursor_colour: [CURSOR_COLOUR_MAX]u8,                // the colour asked for (OSC 12 text), `cursor_colour_length` 0: the user's choice
    cursor_colour_length: int,
}

// Opens the terminal and sets the screen to its size. False with the reason when the backend cannot.
TuiInit :: proc(t: ^Tui, config: TuiConfig) -> (reason: string, ok: bool) {
    assert(len(config.cells) >= 2 && len(config.output) >= 64 && len(config.events) >= 1 && len(config.paste) >= 1)
    t^ = {
        backend = config.backend,
        options = config.options,
        capacity = len(config.cells) / 2,
        storage = config.cells,
        output = config.output,
        events = config.events,
        clusters = config.clusters,
        links = config.links,
    }
    assert(len(config.clusters) <= CLUSTER_POOL_MAX && len(config.links) <= LINK_POOL_MAX)
    t.parser.paste = config.paste
    reason, ok = t.backend.open(t.backend.state, t.options)
    if !ok {
        return
    }
    t.open = true
    t.legacy = t.backend.legacy(t.backend.state)
    glyphs: GlyphSupport = t.backend.glyphs(t.backend.state)
    t.basic_glyphs, t.narrow_glyphs = glyphs != .FULL, glyphs == .NARROW
    TuiEnter(t)
    columns, rows := t.backend.size(t.backend.state)
    TuiResizeScreen(t, columns, rows)
    return "", true
}

// Gives the terminal back (colors, cursor, screen and input mode as they were). Safe to call twice.
TuiClose :: proc(t: ^Tui) {
    if !t.open {
        return
    }
    t.open = false
    TuiLeave(t)
    t.backend.close(t.backend.state)
}

// Waits up to `timeout_ms` for input (0: only what is there, -1: until something comes) and turns it into events (`TuiNextEvent`). A change of
// the terminal's size is an event too. Returns how many events wait.
TuiPoll :: proc(t: ^Tui, timeout_ms: int) -> int {
    handed: int = t.backend.read(t.backend.state, t, timeout_ms)
    if t.backend.resumed(t.backend.state) {
        // back from a suspension: the modes are set again, the screen is unknown and redrawn whole
        TuiEnter(t)
        t.title_dirty = t.title_set
        columns, rows := t.backend.size(t.backend.state)
        TuiResizeScreen(t, columns, rows)
        TuiPushEvent(t, Resize{t.columns, t.rows})
    }
    if handed == 0 {
        TuiParserFlush(t)                                // a lone Escape key looks like the start of a sequence until nothing follows
    }
    columns, rows := t.backend.size(t.backend.state)
    if columns != t.terminal_columns || rows != t.terminal_rows {
        TuiResizeScreen(t, columns, rows)
        TuiPushEvent(t, Resize{t.columns, t.rows})
    }
    return t.event_count
}

// Suspends the program (what Ctrl+Z does in a shell): the terminal goes back to the shell, the program sleeps, and after `fg` the next `TuiPoll`
// takes the terminal over again and pushes a `Resize` event, so the program draws the screen whole. A program that wants Ctrl+Z to suspend calls
// this when it sees the key (the terminal is in raw mode, the key is just a key). Nothing happens on the Windows console.
TuiSuspend :: proc(t: ^Tui) {
    TuiFlush(t)
    t.backend.suspend(t.backend.state)
}

// The oldest event that waits, false when there is none.
TuiNextEvent :: proc(t: ^Tui) -> (event: Event, ok: bool) {
    if t.event_count == 0 {
        return nil, false
    }
    event = t.events[t.event_head]
    t.event_head = (t.event_head + 1) % len(t.events)
    t.event_count -= 1
    return event, true
}

// For a backend (or a program that has its own source of events): an event to hand to the program.
TuiPushEvent :: proc(t: ^Tui, event: Event) {
    if t.event_count == len(t.events) {
        t.events_dropped += 1
        return
    }
    t.events[(t.event_head + t.event_count) % len(t.events)] = event
    t.event_count += 1
}

// The screen takes a new size: both buffers are cleared, the terminal is told to start over, clipping goes back to the whole screen.
TuiResizeScreen :: proc(t: ^Tui, columns: int, rows: int) {
    t.terminal_columns, t.terminal_rows = columns, rows
    t.columns = max(columns, 1)
    t.rows = max(rows, 1)
    for t.columns * t.rows > t.capacity && t.rows > 1 {
        t.rows -= 1                                      // the storage is smaller than this terminal: the bottom is left out
    }
    t.columns = min(t.columns, t.capacity / t.rows)
    cells: int = t.columns * t.rows
    t.front = t.storage[:cells]
    t.back = t.storage[cells:2 * cells]
    for &cell in t.front {
        cell = CELL_UNKNOWN
    }
    for &cell in t.back {
        cell = {}
    }
    t.clip_count = 0
    t.shown = {}
    t.raw_count, t.raw_shown_count = 0, 0               // a new size starts over: the pictures are sent again
}

// Is the terminal as big as the program asked for? (`TuiResizeScreen` cut it to what the storage holds.)
TuiScreenCut :: proc(t: ^Tui, columns: int, rows: int) -> bool {
    return t.columns < columns || t.rows < rows
}

@(test)
SuspendTest :: proc(t: ^testing.T) {
    cells: [2 * 10 * 4]Cell
    output: [256]byte
    events: [4]Event
    paste: [8]byte
    memory: MemoryBackend
    MemoryBackendInit(&memory, 10, 4)
    defer MemoryBackendDestroy(&memory)
    screen: Tui
    _, ok := TuiInit(&screen, {backend = TuiMemoryBackend(&memory), options = OPTIONS_DEFAULT, cells = cells[:], output = output[:], events = events[:], paste = paste[:]})
    testing.expect(t, ok)
    TuiClear(&screen)
    TuiText(&screen, 0, 0, "hello", {})
    TuiPresent(&screen)
    TuiSuspend(&screen)
    testing.expect_value(t, memory.suspends, 1)
    // the program is continued, and the terminal is a different size now: the modes are set again, the screen is redrawn whole
    memory.resume = true
    memory.columns, memory.rows = 12, 3
    length: int = len(memory.written)
    TuiPoll(&screen, 0)
    event, has := TuiNextEvent(&screen)
    resize, is_resize := event.(Resize)
    testing.expect(t, has && is_resize && resize == Resize{12, 3})
    entered: string = string(memory.written[length:])
    testing.expect(t, len(entered) > 8 && entered[:8] == "\x1b[?1049h")
    TuiClear(&screen)
    TuiText(&screen, 0, 0, "hello", {})
    TuiPresent(&screen)
    testing.expect(t, string(memory.written[length:]) != entered && len(memory.written) > length + len(entered))
    // not continued: nothing happens
    length = len(memory.written)
    TuiPoll(&screen, 0)
    testing.expect_value(t, len(memory.written), length)
}

@(test)
LegacyPresentTest :: proc(t: ^testing.T) {
    cells: [2 * 10 * 2]Cell
    output: [128]byte
    events: [4]Event
    paste: [8]byte
    memory: MemoryBackend
    MemoryBackendInit(&memory, 10, 2)
    defer MemoryBackendDestroy(&memory)
    memory.legacy = true
    screen: Tui
    _, ok := TuiInit(&screen, {backend = TuiMemoryBackend(&memory), options = OPTIONS_DEFAULT, cells = cells[:], output = output[:], events = events[:], paste = paste[:]})
    testing.expect(t, ok)
    testing.expect(t, screen.legacy)
    // a console without escape sequences gets no bytes at all: the backend shows the frame
    TuiClear(&screen)
    TuiText(&screen, 0, 0, "hi", {fg = COLOR_RED})
    TuiTitle(&screen, "title")
    TuiPresent(&screen)
    testing.expect_value(t, memory.draws, 1)
    testing.expect_value(t, len(memory.written), 0)
    testing.expect_value(t, screen.front[0].character, 'h')
    testing.expect(t, !screen.title_dirty)
    TuiClose(&screen)
    testing.expect_value(t, len(memory.written), 0)
}

@(test)
MouseToggleTest :: proc(t: ^testing.T) {
    cells: [2 * 10 * 2]Cell
    output: [128]byte
    events: [4]Event
    paste: [8]byte
    memory: MemoryBackend
    MemoryBackendInit(&memory, 10, 2)
    defer MemoryBackendDestroy(&memory)
    screen: Tui
    _, ok := TuiInit(&screen, {backend = TuiMemoryBackend(&memory), options = {}, cells = cells[:], output = output[:], events = events[:], paste = paste[:]})
    testing.expect(t, ok)
    clear(&memory.written)
    TuiMouse(&screen, true)
    testing.expect_value(t, string(memory.written[:]), "\x1b[?1000h\x1b[?1002h\x1b[?1006h")
    testing.expect(t, memory.mouse && .MOUSE in screen.options)
    clear(&memory.written)
    TuiMouse(&screen, true)                              // already on: nothing is sent
    testing.expect_value(t, len(memory.written), 0)
    TuiMouse(&screen, false)
    testing.expect_value(t, string(memory.written[:]), "\x1b[?1006l\x1b[?1002l\x1b[?1000l")
    testing.expect(t, !memory.mouse && .MOUSE not_in screen.options)
    TuiClose(&screen)
}
