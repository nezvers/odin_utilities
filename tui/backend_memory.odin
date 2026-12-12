package tui

import "base:runtime"

// A terminal that is only memory: what the program writes is kept, input is what the test (or the program that hosts it) puts in, the size is a
// field. For tests, for rendering frames without a terminal, and as the model of a backend for a terminal program of our own.
// It allocates (the written bytes grow): the allocator is the one given to `MemoryBackendInit`.

MemoryBackend :: struct {
    columns, rows: int,
    written: [dynamic]byte,
    input: [dynamic]byte,                                // bytes the terminal "sends": the next `read` hands them over
    opened: bool,
    closed: bool,
    legacy: bool,                                        // pretend to be a console without escape sequences
    basic_glyphs: bool,                                  // pretend to have a font without the finer symbols
    draws: int,                                          // frames `draw` was asked to show
    suspends: int,                                       // how often the program was suspended
    mouse: bool,                                         // what the program last asked of the mouse reports
    resume: bool,                                        // set it: the next `TuiPoll` sees a continuation
    refuse: string,                                      // when not empty `open` fails with this reason
}

MemoryBackendInit :: proc(m: ^MemoryBackend, columns: int, rows: int, allocator: runtime.Allocator = context.allocator) {
    m^ = {
        columns = columns,
        rows = rows,
        written = make([dynamic]byte, 0, 4096, allocator),
        input = make([dynamic]byte, 0, 256, allocator),
    }
}

MemoryBackendDestroy :: proc(m: ^MemoryBackend) {
    delete(m.written)
    delete(m.input)
}

// Bytes the terminal sends the program (a key, a mouse report, a paste).
MemoryBackendSend :: proc(m: ^MemoryBackend, text: string) {
    append(&m.input, text)
}

TuiMemoryBackend :: proc(m: ^MemoryBackend) -> Backend {
    return {
        state = m,
        reports_keys = false,
        open = proc(state: rawptr, options: OptionSet) -> (string, bool) {
            m: ^MemoryBackend = cast(^MemoryBackend)state
            if m.refuse != "" {
                return m.refuse, false
            }
            m.opened, m.closed = true, false
            return "", true
        },
        close = proc(state: rawptr) {
            (cast(^MemoryBackend)state).closed = true
        },
        size = proc(state: rawptr) -> (int, int) {
            m: ^MemoryBackend = cast(^MemoryBackend)state
            return m.columns, m.rows
        },
        read = proc(state: rawptr, t: ^Tui, timeout_ms: int) -> int {
            m: ^MemoryBackend = cast(^MemoryBackend)state
            count: int = len(m.input)
            TuiFeedBytes(t, m.input[:])
            clear(&m.input)
            return count
        },
        write = proc(state: rawptr, bytes: []byte) {
            append(&(cast(^MemoryBackend)state).written, ..bytes)
        },
        suspend = proc(state: rawptr) {
            (cast(^MemoryBackend)state).suspends += 1
        },
        mouse = proc(state: rawptr, on: bool) {
            (cast(^MemoryBackend)state).mouse = on
        },
        basic_glyphs = proc(state: rawptr) -> bool {
            return (cast(^MemoryBackend)state).basic_glyphs
        },
        legacy = proc(state: rawptr) -> bool {
            return (cast(^MemoryBackend)state).legacy
        },
        draw = proc(state: rawptr, t: ^Tui) -> bool {
            (cast(^MemoryBackend)state).draws += 1
            return true
        },
        resumed = proc(state: rawptr) -> bool {
            m: ^MemoryBackend = cast(^MemoryBackend)state
            was: bool = m.resume
            m.resume = false
            return was
        },
    }
}
