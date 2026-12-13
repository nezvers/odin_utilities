package tui

import "core:testing"

// What the terminal says it can do, asked once at the start (`Options.QUERY`; the Windows console hands the answers over as key events without a key, see `WindowsReply`): three
// questions (cell size, kitty graphics, kitty keyboard, name and version, DA1) in one write, answers come as input bytes the parser takes (`TuiTerminal` shows what has arrived). The last question is DA1, which
// every terminal answers, so `answered` tells that the others were answered too or are not understood.
Terminal :: struct {
    answered: bool,                                      // the terminal answered (false: not yet, or it does not talk back)
    sixel: bool,                                         // DA1 lists attribute 4
    kitty_graphics: bool,                                // answered the graphics query of kitty (also WezTerm, Ghostty and others)
    cell_width: int,                                     // pixels of a cell (XTWINOPS 16), 0 when unknown
    cell_height: int,
    kitty_keyboard: bool,                                // answered the kitty keyboard query (keys with all modifiers and releases are possible)
    version: [TERMINAL_VERSION_MAX]u8,                   // the name and version the terminal gave (XTVERSION, `xterm(388)`, `kitty(0.35.2)`, `WezTerm ...`)
    version_length: int,
}

TERMINAL_VERSION_MAX :: 48

// The terminal's name and version, "" when it did not tell. (A reference into `info`: keep it alive.)
TerminalVersion :: proc(info: ^Terminal) -> string {
    return string(info.version[:info.version_length])
}

TuiTerminal :: proc(t: ^Tui) -> Terminal {
    return t.terminal
}

// Asks (again): the cell size, a one pixel kitty image, the kitty keyboard flags, the name and version, then DA1.
TuiQueryTerminal :: proc(t: ^Tui) {
    t.terminal = {}
    TuiWrite(t, "\x1b[16t\x1b_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\x1b\\\x1b[?u\x1b[>0q\x1b[c")
}

@(test)
TerminalTest :: proc(t: ^testing.T) {
    cells: [2 * 4 * 2]Cell
    output: [256]byte
    events: [4]Event
    paste: [8]byte
    memory: MemoryBackend
    MemoryBackendInit(&memory, 4, 2)
    defer MemoryBackendDestroy(&memory)
    screen: Tui
    _, ok := TuiInit(&screen, {backend = TuiMemoryBackend(&memory), options = OPTIONS_DEFAULT, cells = cells[:], output = output[:], events = events[:], paste = paste[:]})
    testing.expect(t, ok)
    written: string = string(memory.written[:])
    testing.expect(t, len(written) > 0 && written[len(written) - 3:] == "\x1b[c")        // DA1 is asked last
    testing.expect(t, !TuiTerminal(&screen).answered)
    // a terminal with kitty graphics and sixel, 9 x 18 pixel cells; the answers also hold a key that must still come out
    TuiFeedBytes(&screen, transmute([]byte)string("\x1b[6;18;9t\x1b_Gi=31;OK\x1b\\\x1b[?62;4;22cx"))
    info: Terminal = TuiTerminal(&screen)
    testing.expect_value(t, info, Terminal{answered = true, sixel = true, kitty_graphics = true, cell_width = 9, cell_height = 18})
    event, has := TuiNextEvent(&screen)
    testing.expect(t, has)
    key, is_key := event.(Key)
    testing.expect(t, is_key && key.character == 'x')
    _, more := TuiNextEvent(&screen)
    testing.expect(t, !more)
    // the name and the keyboard protocol
    TuiQueryTerminal(&screen)
    TuiFeedBytes(&screen, transmute([]byte)string("\x1b[?0u\x1bP>|WezTerm 20240203\x1b\\\x1b[?65;4c"))
    info = TuiTerminal(&screen)
    testing.expect(t, info.kitty_keyboard && info.sixel && info.answered)
    testing.expect_value(t, TerminalVersion(&info), "WezTerm 20240203")
    // Alt+Shift+P is no answer
    TuiFeedBytes(&screen, transmute([]byte)string("\x1bPx"))
    event, has = TuiNextEvent(&screen)
    key, is_key = event.(Key)
    testing.expect(t, has && is_key && key.character == 'P' && key.modifiers == {.ALT})
    event, has = TuiNextEvent(&screen)
    key, is_key = event.(Key)
    testing.expect(t, has && is_key && key.character == 'x')
    // a plain terminal: only DA1
    TuiQueryTerminal(&screen)
    TuiFeedBytes(&screen, transmute([]byte)string("\x1b[?1;2c"))
    testing.expect_value(t, TuiTerminal(&screen), Terminal{answered = true})
}
