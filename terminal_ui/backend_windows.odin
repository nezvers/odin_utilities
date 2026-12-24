#+build windows
package tui

import "core:os"
import "core:sys/windows"
import "core:testing"

// The console of Windows: cmd.exe, PowerShell and the Windows Terminal, all through the same console API. Keys, the mouse and focus come as
// console events (no guessing from escape sequences: Shift+Enter, Ctrl+letter and Alt are exact), the screen is written as escape sequences
// (Windows 10 and later; an older console is refused with a reason). Text is written as UTF-8 (the output code page is set for the run).
// Nothing is allocated; the state is this struct (keep it alive until `TuiClose`).

NativeBackend :: struct {
    input: windows.HANDLE,
    output: windows.HANDLE,
    saved_input: windows.DWORD,
    saved_output: windows.DWORD,
    saved_code_page: windows.CODEPAGE,
    opened: bool,
    focus: bool,                                         // the options ask for focus events
    high_surrogate: u16,
    buttons: windows.DWORD,                              // the mouse buttons that were down at the last mouse event
    window_x, window_y: int,                             // the top left cell of the visible part, mouse positions are relative to the buffer
    records: [128]windows.INPUT_RECORD,
    legacy: bool,                                        // no escape sequences: the screen is written with WriteConsoleOutput
    default_attributes: u16,                             // the console's colors before the program, for the default colors
    cursor_info: windows.CONSOLE_CURSOR_INFO,            // the cursor as it was found
    first_output: windows.HANDLE,                        // the screen buffer before the alternate one of a legacy console
    saved_title: [260]u16,
    title_changed: bool,
    row: [LEGACY_ROW_MAX]LegacyCell,
    chars: [LEGACY_ROW_MAX]CharInfo,
}

LEGACY_ROW_MAX :: 512                                    // cells written with one call (a longer row goes in pieces)

CharInfo :: struct {
    character: u16,
    attributes: u16,
}

foreign import kernel32 "system:Kernel32.lib"
@(default_calling_convention = "system")
foreign kernel32 {
    WriteConsoleOutputW :: proc(output: windows.HANDLE, buffer: [^]CharInfo, size: windows.COORD, from: windows.COORD, region: ^windows.SMALL_RECT) -> windows.BOOL ---
    ReadConsoleOutputW :: proc(output: windows.HANDLE, buffer: [^]CharInfo, size: windows.COORD, from: windows.COORD, region: ^windows.SMALL_RECT) -> windows.BOOL ---
    CreateConsoleScreenBuffer :: proc(access: windows.DWORD, share: windows.DWORD, security: rawptr, flags: windows.DWORD, data: rawptr) -> windows.HANDLE ---
    SetConsoleActiveScreenBuffer :: proc(output: windows.HANDLE) -> windows.BOOL ---
    SetConsoleTitleW :: proc(title: [^]u16) -> windows.BOOL ---
    GetConsoleTitleW :: proc(title: [^]u16, size: windows.DWORD) -> windows.DWORD ---
    GetCurrentConsoleFontEx :: proc(output: windows.HANDLE, maximum_window: windows.BOOL, font: ^CONSOLE_FONT_INFOEX) -> windows.BOOL ---
}

// The window is closed, the user logs off: the console keeps the modes a program left in it, so they are given back first.
@(private = "file")
console_input: windows.HANDLE
@(private = "file")
console_output: windows.HANDLE
@(private = "file")
console_saved_input: windows.DWORD
@(private = "file")
console_saved_output: windows.DWORD

@(private = "file")
CloseRestore :: proc "system" (kind: windows.DWORD) -> windows.BOOL {
    windows.SetConsoleMode(console_input, console_saved_input)
    windows.SetConsoleMode(console_output, console_saved_output)
    return false
}

TuiNativeBackend :: proc(state: ^NativeBackend) -> Backend {
    return {
        state = state,
        reports_keys = true,
        open = WindowsOpen,
        close = WindowsClose,
        size = WindowsSize,
        read = WindowsRead,
        write = WindowsWrite,
        glyphs = proc(state: rawptr) -> GlyphSupport {
            return WindowsGlyphs()
        },
        legacy = proc(state: rawptr) -> bool {
            return (cast(^NativeBackend)state).legacy
        },
        draw = WindowsDraw,
        suspend = proc(state: rawptr) {},
        mouse = WindowsMouseMode,
        resumed = proc(state: rawptr) -> bool {
            return false
        },
    }
}

// The window of the classic console (cmd.exe or PowerShell started on their own) is of the class "ConsoleWindowClass" and draws with one
// font: Consolas has the box lines and arrows (BASIC), Lucida Console and the raster fonts little more than code page 437 (NARROW). Windows
// Terminal, VS Code and other hosts give a program a "PseudoConsoleWindow" and have fallback fonts. The variable TUI_GLYPHS ("full", "basic"
// or "narrow") overrides.
@(private = "file")
WindowsGlyphs :: proc() -> GlyphSupport {
    switch os.get_env("TUI_GLYPHS", context.temp_allocator) {
    case "full":
        return .FULL
    case "basic":
        return .BASIC
    case "narrow":
        return .NARROW
    }
    name: [64]u16
    window: windows.HWND = windows.GetConsoleWindow()
    if window == nil {
        return .FULL
    }
    length: int = int(windows.GetClassNameW(window, raw_data(name[:]), len(name)))
    if !WideIs(name[:length], "ConsoleWindowClass") {
        return .FULL
    }
    font: CONSOLE_FONT_INFOEX = {size = size_of(CONSOLE_FONT_INFOEX)}
    if !GetCurrentConsoleFontEx(windows.GetStdHandle(windows.STD_OUTPUT_HANDLE), false, &font) {
        return .BASIC
    }
    face: []u16 = font.face[:]
    for c, index in face {
        if c == 0 {
            face = face[:index]
            break
        }
    }
    return .BASIC if WideIs(face, "Consolas") else .NARROW
}

@(private = "file")
WideIs :: proc(wide: []u16, text: string) -> bool {
    if len(wide) != len(text) {
        return false
    }
    for c, index in transmute([]u8)text {
        if wide[index] != u16(c) {
            return false
        }
    }
    return true
}

// Not in core:sys/windows.
@(private = "file")
CONSOLE_FONT_INFOEX :: struct {
    size: windows.ULONG,
    font: windows.DWORD,
    font_size: windows.COORD,
    family: windows.UINT,
    weight: windows.UINT,
    face: [32]u16,
}

@(private = "file")
WindowsMouseMode :: proc(state: rawptr, on: bool) {
    b: ^NativeBackend = cast(^NativeBackend)state
    mode: windows.DWORD
    if !b.opened || !windows.GetConsoleMode(b.input, &mode) {
        return
    }
    // with the mouse taken the console's own selection (quick edit) is off, without it it is on
    if on {
        mode = (mode | windows.ENABLE_MOUSE_INPUT) & ~windows.ENABLE_QUICK_EDIT_MODE
    } else {
        mode = (mode & ~windows.ENABLE_MOUSE_INPUT) | windows.ENABLE_QUICK_EDIT_MODE | ENABLE_EXTENDED_FLAGS
    }
    windows.SetConsoleMode(b.input, mode)
}

ENABLE_EXTENDED_FLAGS :: windows.DWORD(0x80)             // without it the console's quick edit (selecting with the mouse) stays on and takes the mouse

@(private = "file")
WindowsOpen :: proc(state: rawptr, options: OptionSet) -> (reason: string, ok: bool) {
    b: ^NativeBackend = cast(^NativeBackend)state
    b.input = windows.GetStdHandle(windows.STD_INPUT_HANDLE)
    b.output = windows.GetStdHandle(windows.STD_OUTPUT_HANDLE)
    if !windows.GetConsoleMode(b.input, &b.saved_input) || !windows.GetConsoleMode(b.output, &b.saved_output) {
        return "stdin and stdout must be a console (not a file or a pipe)", false
    }
    // Ctrl+C is a key here (no PROCESSED_INPUT); line mode and echo are off; resizes are reported; the mouse only when asked for
    input_mode: windows.DWORD = (b.saved_input & ~(windows.ENABLE_LINE_INPUT | windows.ENABLE_ECHO_INPUT | windows.ENABLE_PROCESSED_INPUT | windows.ENABLE_QUICK_EDIT_MODE | windows.ENABLE_VIRTUAL_TERMINAL_INPUT))
    input_mode |= ENABLE_EXTENDED_FLAGS | windows.ENABLE_WINDOW_INPUT
    if .MOUSE in options {
        input_mode |= windows.ENABLE_MOUSE_INPUT
    } else {
        input_mode |= windows.ENABLE_QUICK_EDIT_MODE
    }
    // A console without escape sequences (before Windows 10) or the option: the cells are written with the console API
    b.legacy = .LEGACY_CONSOLE in options
    if !b.legacy {
        output_mode: windows.DWORD = b.saved_output | windows.ENABLE_PROCESSED_OUTPUT | windows.ENABLE_VIRTUAL_TERMINAL_PROCESSING | windows.DISABLE_NEWLINE_AUTO_RETURN
        if !windows.SetConsoleMode(b.output, output_mode) {
            output_mode = b.saved_output | windows.ENABLE_VIRTUAL_TERMINAL_PROCESSING
            b.legacy = !windows.SetConsoleMode(b.output, output_mode)
        }
    }
    if !windows.SetConsoleMode(b.input, input_mode) {
        windows.SetConsoleMode(b.output, b.saved_output)
        return "cannot take the console's input", false
    }
    b.saved_code_page = windows.GetConsoleOutputCP()
    if b.legacy {
        WindowsLegacyOpen(b, options)
    } else {
        windows.SetConsoleOutputCP(.UTF8)
    }
    b.focus = .FOCUS in options
    b.opened = true
    console_input, console_output = b.input, b.output
    console_saved_input, console_saved_output = b.saved_input, b.saved_output
    windows.SetConsoleCtrlHandler(CloseRestore, true)
    return "", true
}

// A legacy console: the colors it has now are the default ones, the alternate screen is a buffer of its own that is switched to.
@(private = "file")
WindowsLegacyOpen :: proc(b: ^NativeBackend, options: OptionSet) {
    info: windows.CONSOLE_SCREEN_BUFFER_INFO
    if windows.GetConsoleScreenBufferInfo(b.output, &info) {
        b.default_attributes = u16(info.wAttributes) & 0xFF
    }
    windows.GetConsoleCursorInfo(b.output, &b.cursor_info)
    GetConsoleTitleW(&b.saved_title[0], len(b.saved_title))
    if .ALT_SCREEN in options {
        GENERIC_READ_WRITE :: windows.DWORD(0xC0000000)
        SHARE_READ_WRITE :: windows.DWORD(3)
        CONSOLE_TEXTMODE_BUFFER :: windows.DWORD(1)
        screen: windows.HANDLE = CreateConsoleScreenBuffer(GENERIC_READ_WRITE, SHARE_READ_WRITE, nil, CONSOLE_TEXTMODE_BUFFER, nil)
        if screen != windows.INVALID_HANDLE_VALUE && SetConsoleActiveScreenBuffer(screen) {
            b.first_output, b.output = b.output, screen
        }
    }
}

@(private = "file")
WindowsLegacyClose :: proc(b: ^NativeBackend) {
    if b.first_output != nil {
        SetConsoleActiveScreenBuffer(b.first_output)
        windows.CloseHandle(b.output)
        b.output, b.first_output = b.first_output, nil
    }
    windows.SetConsoleCursorInfo(b.output, &b.cursor_info)
    if b.title_changed {
        SetConsoleTitleW(&b.saved_title[0])
    }
}

// The characters (UTF-16 units) the console shows on row `y` of the screen of the program, read back from the console: a test of what was
// written. Returns how many it put into `into` (at most the screen's width); 0 when it cannot read.
TuiNativeRow :: proc(b: ^NativeBackend, y: int, into: []u16) -> int {
    count: int = min(len(into), len(b.chars))
    if count == 0 {
        return 0
    }
    left: i16 = i16(b.window_x)
    top: i16 = i16(b.window_y + y)
    region: windows.SMALL_RECT = {left, top, left + i16(count) - 1, top}
    if !ReadConsoleOutputW(b.output, &b.chars[0], {i16(count), 1}, {0, 0}, &region) {
        return 0
    }
    read: int = int(region.Right - region.Left) + 1
    for index in 0 ..< read {
        into[index] = b.chars[index].character
    }
    return read
}

// What the console shows against the cells of the last frame presented (`t.front`), for a test in a real console: every single cell ASCII
// character must be on the screen. Wide characters (the console keeps the character in both halves) and replaced characters are left out.
// Returns how many cells differ and the first of them; not `read` when the console could not be read.
TuiNativeCompare :: proc(b: ^NativeBackend, t: ^Tui) -> (differ: int, x: int, y: int, shown: rune, want: rune, read: bool) {
    row: [LEGACY_ROW_MAX]u16
    for line in 0 ..< t.rows {
        count: int = TuiNativeRow(b, line, row[:min(t.columns, len(row))])
        if count == 0 {
            return
        }
        for column in 0 ..< min(count, t.columns) {
            cell: Cell = t.front[line * t.columns + column]
            character: rune = TuiCharacter(cell)
            if cell.part == .TAIL || character <= 0 || character >= 0x7F || rune(row[column]) == character {
                continue
            }
            if differ == 0 {
                x, y, shown, want = column, line, rune(row[column]), character
            }
            differ += 1
        }
    }
    return differ, x, y, shown, want, true
}

// The cells that differ from the screen, row by row as character and attribute pairs; then the cursor and the title.
@(private = "file")
WindowsDraw :: proc(state: rawptr, t: ^Tui) -> bool {
    b: ^NativeBackend = cast(^NativeBackend)state
    if !b.legacy {
        return false
    }
    WindowsSize(b)
    for y in 0 ..< t.rows {
        x: int
        for x < t.columns {
            if t.back[y * t.columns + x] == t.front[y * t.columns + x] {
                x += 1
                continue
            }
            end: int = x
            for end < t.columns && end - x < LEGACY_ROW_MAX && t.back[y * t.columns + end] != t.front[y * t.columns + end] {
                end += 1
            }
            count: int = LegacyRow(t, y, x, end, b.default_attributes, b.row[:])
            for index in 0 ..< count {
                b.chars[index] = {b.row[index].character, b.row[index].attributes}
            }
            left: i16 = i16(b.window_x + x)
            top: i16 = i16(b.window_y + y)
            region: windows.SMALL_RECT = {left, top, left + i16(count) - 1, top}
            WriteConsoleOutputW(b.output, &b.chars[0], {i16(count), 1}, {0, 0}, &region)
            x = end
        }
    }
    cursor: windows.CONSOLE_CURSOR_INFO = b.cursor_info
    cursor.bVisible = windows.BOOL(t.cursor_visible)
    switch t.cursor_shape {
    case .DEFAULT:
    case .BLOCK:
        cursor.dwSize = 100
    case .UNDERLINE:
        cursor.dwSize = 12
    case .BAR:
        cursor.dwSize = 25
    }
    windows.SetConsoleCursorInfo(b.output, &cursor)
    if t.cursor_visible {
        windows.SetConsoleCursorPosition(b.output, {i16(b.window_x + clamp(t.cursor_x, 0, t.columns - 1)), i16(b.window_y + clamp(t.cursor_y, 0, t.rows - 1))})
    }
    if t.title_dirty {
        units: [TITLE_MAX + 1]u16
        length: i32 = windows.MultiByteToWideChar(windows.CP_UTF8, 0, raw_data(t.title[:t.title_length]), i32(t.title_length), &units[0], TITLE_MAX)
        units[max(length, 0)] = 0
        SetConsoleTitleW(&units[0])
        b.title_changed = true
    }
    return true
}

@(private = "file")
WindowsClose :: proc(state: rawptr) {
    b: ^NativeBackend = cast(^NativeBackend)state
    if b.opened {
        b.opened = false
        if b.legacy {
            WindowsLegacyClose(b)
        }
        windows.SetConsoleMode(b.input, b.saved_input)
        windows.SetConsoleMode(b.output, b.saved_output)
        windows.SetConsoleOutputCP(b.saved_code_page)
        windows.SetConsoleCtrlHandler(CloseRestore, false)
    }
}

// The visible part of the console window (not the whole buffer behind it).
@(private = "file")
WindowsSize :: proc(state: rawptr) -> (columns: int, rows: int) {
    b: ^NativeBackend = cast(^NativeBackend)state
    info: windows.CONSOLE_SCREEN_BUFFER_INFO
    if !windows.GetConsoleScreenBufferInfo(b.output, &info) {
        return 80, 24
    }
    b.window_x, b.window_y = int(info.srWindow.Left), int(info.srWindow.Top)
    return int(info.srWindow.Right - info.srWindow.Left) + 1, int(info.srWindow.Bottom - info.srWindow.Top) + 1
}

@(private = "file")
WindowsRead :: proc(state: rawptr, t: ^Tui, timeout_ms: int) -> int {
    b: ^NativeBackend = cast(^NativeBackend)state
    wait: windows.DWORD = windows.INFINITE if timeout_ms < 0 else windows.DWORD(timeout_ms)
    if windows.WaitForSingleObject(b.input, wait) != windows.WAIT_OBJECT_0 {
        return 0
    }
    read: windows.DWORD
    if !windows.ReadConsoleInputW(b.input, &b.records[0], len(b.records), &read) {
        return 0
    }
    handed: int
    for record, index in b.records[:read] {
        #partial switch record.EventType {
        case .KEY_EVENT:
            if reply, is_reply := WindowsReply(record.Event.KeyEvent); is_reply {
                TuiParserByte(t, reply)                  // the terminal answers our questions as key events of no key (see WindowsReply)
                handed += 1
            } else if key, ok := WindowsKey(record.Event.KeyEvent, &b.high_surrogate); ok {
                if key.code == .ENTER && key.modifiers == {} {
                    key.followed = WindowsTextWaits(b, b.records[index + 1:read])
                }
                for _ in 0 ..< min(max(int(record.Event.KeyEvent.wRepeatCount), 1), 4) {
                    TuiPushEvent(t, key)
                    handed += 1
                }
            }
        case .MOUSE_EVENT:
            WindowsSize(b)                               // where the window is now
            if mouse, ok := WindowsMouse(record.Event.MouseEvent, &b.buttons, b.window_x, b.window_y); ok {
                TuiPushEvent(t, mouse)
                handed += 1
            }
        case .FOCUS_EVENT:
            if b.focus {
                TuiPushEvent(t, Focus{gained = bool(record.Event.FocusEvent.bSetFocus)})
                handed += 1
            }
        case .WINDOW_BUFFER_SIZE_EVENT:
            handed += 1                                  // `TuiPoll` looks at the size after every read
        }
    }
    return handed
}

// Is typed text waiting behind the records looked at so far: in the rest of what was read, or still in the console's queue?
@(private = "file")
WindowsTextWaits :: proc(b: ^NativeBackend, rest: []windows.INPUT_RECORD) -> bool {
    if WindowsHasText(rest) {
        return true
    }
    ahead: [16]windows.INPUT_RECORD
    count: windows.DWORD
    return bool(windows.PeekConsoleInputW(b.input, &ahead[0], len(ahead), &count)) && WindowsHasText(ahead[:count])
}

// A key that goes down and types a character.
WindowsHasText :: proc(records: []windows.INPUT_RECORD) -> bool {
    for record in records {
        if record.EventType == .KEY_EVENT && bool(record.Event.KeyEvent.bKeyDown) && u16(record.Event.KeyEvent.uChar.UnicodeChar) >= 0x20 {
            return true
        }
    }
    return false
}

@(private = "file")
WindowsWrite :: proc(state: rawptr, bytes: []byte) {
    b: ^NativeBackend = cast(^NativeBackend)state
    rest: []byte = bytes
    for len(rest) > 0 {
        written: windows.DWORD
        if !windows.WriteFile(b.output, raw_data(rest), windows.DWORD(len(rest)), &written, nil) || written == 0 {
            return
        }
        rest = rest[written:]
    }
}

// The console puts what the terminal answers to our questions (DA1, the cell size, a kitty graphics reply) into the input as key events without
// a key (virtual key code 0) that carry the bytes as characters, one down and one up each. Real keys always have a code (an IME or a pasted
// character comes as VK_PACKET), so these are fed to the parser as bytes. (Checked in a console: `ESC [ ? 1 ; 0 c` came as seven such events.)
WindowsReply :: proc(record: windows.KEY_EVENT_RECORD) -> (b: byte, ok: bool) {
    unit: u16 = u16(record.uChar.UnicodeChar)
    if !record.bKeyDown || record.wVirtualKeyCode != 0 || unit == 0 || unit >= 0x80 {
        return 0, false
    }
    return byte(unit), true
}

// A key event of the console: the key that went down (a release is nothing), with its modifiers. A character keeps its text (an accent, a
// Chinese character, a pair of surrogates is one character); Ctrl+letter is the letter with CTRL, AltGr (Ctrl and Alt together) is only the
// character it makes. A key that is only a modifier, or has no meaning here, is not an event.
WindowsKey :: proc(record: windows.KEY_EVENT_RECORD, high_surrogate: ^u16) -> (key: Key, ok: bool) {
    if !record.bKeyDown {
        return {}, false
    }
    state: windows.Control_Key_State = record.dwControlKeyState
    shift: bool = .SHIFT_PRESSED in state
    ctrl: bool = .LEFT_CTRL_PRESSED in state || .RIGHT_CTRL_PRESSED in state
    alt: bool = .LEFT_ALT_PRESSED in state || .RIGHT_ALT_PRESSED in state
    unit: u16 = u16(record.uChar.UnicodeChar)
    if ctrl && alt && unit >= 0x20 {
        ctrl, alt = false, false                         // AltGr: the character is what was meant
    }
    modifiers: Modifiers
    if shift {
        modifiers += {.SHIFT}
    }
    if alt {
        modifiers += {.ALT}
    }
    if ctrl {
        modifiers += {.CTRL}
    }
    code: KeyCode
    switch record.wVirtualKeyCode {
    case windows.VK_RETURN:
        code = .ENTER
    case windows.VK_TAB:
        code = .TAB
    case windows.VK_BACK:
        code = .BACKSPACE
    case windows.VK_ESCAPE:
        code = .ESCAPE
    case windows.VK_UP:
        code = .UP
    case windows.VK_DOWN:
        code = .DOWN
    case windows.VK_LEFT:
        code = .LEFT
    case windows.VK_RIGHT:
        code = .RIGHT
    case windows.VK_HOME:
        code = .HOME
    case windows.VK_END:
        code = .END
    case windows.VK_PRIOR:
        code = .PAGE_UP
    case windows.VK_NEXT:
        code = .PAGE_DOWN
    case windows.VK_INSERT:
        code = .INSERT
    case windows.VK_DELETE:
        code = .DELETE
    case windows.VK_F1 ..= windows.VK_F12:
        code = KeyCode(int(KeyCode.F1) + int(record.wVirtualKeyCode - windows.VK_F1))
    }
    if code != .NONE {
        return {code = code, modifiers = modifiers}, true
    }
    switch {
    case unit == 0:
        if ctrl && record.wVirtualKeyCode == windows.VK_SPACE {
            return {code = .CHARACTER, character = ' ', modifiers = modifiers}, true
        }
        return {}, false                                 // Shift, Ctrl, a lock key, a key with no text
    case unit >= 0xD800 && unit < 0xDC00:
        high_surrogate^ = unit
        return {}, false
    case unit >= 0xDC00 && unit < 0xE000:
        if high_surrogate^ == 0 {
            return {}, false
        }
        character: rune = 0x10000 + (rune(high_surrogate^) - 0xD800) << 10 + (rune(unit) - 0xDC00)
        high_surrogate^ = 0
        return {code = .CHARACTER, character = character, modifiers = modifiers}, true
    case ctrl && unit >= 1 && unit <= 26:
        return {code = .CHARACTER, character = rune('a' + unit - 1), modifiers = modifiers}, true      // the console makes Ctrl+A into code 1
    case unit < 0x20 || unit == 0x7f:
        return {}, false
    }
    return {code = .CHARACTER, character = rune(unit), modifiers = modifiers - {.SHIFT}}, true         // Shift is in the character already
}

// A mouse event of the console. The console says which buttons are down, so a press and a release are found by comparing with the last event.
WindowsMouse :: proc(record: windows.MOUSE_EVENT_RECORD, buttons: ^windows.DWORD, origin_x: int, origin_y: int) -> (mouse: Mouse, ok: bool) {
    mouse.x = max(int(record.dwMousePosition.X) - origin_x, 0)
    mouse.y = max(int(record.dwMousePosition.Y) - origin_y, 0)
    if record.dwControlKeyState & 0x0010 != 0 {
        mouse.modifiers += {.SHIFT}
    }
    if record.dwControlKeyState & (0x0001 | 0x0002) != 0 {
        mouse.modifiers += {.ALT}
    }
    if record.dwControlKeyState & (0x0004 | 0x0008) != 0 {
        mouse.modifiers += {.CTRL}
    }
    MOUSE_MOVED :: 0x1
    MOUSE_WHEELED :: 0x4
    MOUSE_HWHEELED :: 0x8
    down: windows.DWORD = record.dwButtonState & 0x7
    switch {
    case record.dwEventFlags & MOUSE_WHEELED != 0:
        mouse.kind = .WHEEL_UP if i32(record.dwButtonState) > 0 else .WHEEL_DOWN
        return mouse, true
    case record.dwEventFlags & MOUSE_HWHEELED != 0:
        mouse.kind = .WHEEL_RIGHT if i32(record.dwButtonState) > 0 else .WHEEL_LEFT
        return mouse, true
    }
    pressed: windows.DWORD = down & ~buttons^
    released: windows.DWORD = buttons^ & ~down
    buttons^ = down
    button_of :: proc(bits: windows.DWORD) -> MouseButton {
        switch {
        case bits & 0x1 != 0:
            return .LEFT
        case bits & 0x2 != 0:
            return .RIGHT                                // the console numbers the right button second
        case bits & 0x4 != 0:
            return .MIDDLE
        }
        return .NONE
    }
    switch {
    case pressed != 0:
        mouse.kind, mouse.button = .PRESS, button_of(pressed)
    case released != 0:
        mouse.kind, mouse.button = .RELEASE, button_of(released)
    case record.dwEventFlags & MOUSE_MOVED != 0:
        mouse.button = button_of(down)
        mouse.kind = .DRAG if mouse.button != .NONE else .MOVE
    case:
        return {}, false                                 // a double click report of a press that was told already
    }
    return mouse, true
}

@(test)
WindowsInputTest :: proc(t: ^testing.T) {
    press :: proc(vk: windows.WORD, unit: u16, state: windows.Control_Key_State = {}) -> windows.KEY_EVENT_RECORD {
        return {bKeyDown = true, wRepeatCount = 1, wVirtualKeyCode = vk, uChar = {UnicodeChar = windows.WCHAR(unit)}, dwControlKeyState = state}
    }
    // answers of the terminal: a down event of virtual key 0 with an ASCII character; keys and releases are not
    reply, is_reply := WindowsReply(press(0, 0x1b))
    testing.expect(t, is_reply && reply == 0x1b)
    _, is_reply = WindowsReply(press(0x41, 'a'))
    testing.expect(t, !is_reply)
    answer_up: windows.KEY_EVENT_RECORD = press(0, 'c')
    answer_up.bKeyDown = false
    _, is_reply = WindowsReply(answer_up)
    testing.expect(t, !is_reply)
    _, is_reply = WindowsReply(press(0, 0xE4))
    testing.expect(t, !is_reply)
    high: u16
    // text, an accent, Shift is part of the letter
    key, ok := WindowsKey(press(0x41, 'h'), &high)
    testing.expect_value(t, key, Key{code = .CHARACTER, character = 'h'})
    key, _ = WindowsKey(press(0x41, 'H', {.SHIFT_PRESSED}), &high)
    testing.expect_value(t, key, Key{code = .CHARACTER, character = 'H'})
    key, _ = WindowsKey(press(0x41, 0xE4), &high)
    testing.expect_value(t, key.character, 'ä')
    // Enter with and without Shift and Ctrl, Backspace, Tab with Shift, Escape, cursor keys, Delete, F5
    key, _ = WindowsKey(press(windows.VK_RETURN, 13, {.SHIFT_PRESSED}), &high)
    testing.expect_value(t, key, Key{code = .ENTER, modifiers = {.SHIFT}})
    key, _ = WindowsKey(press(windows.VK_RETURN, 13, {.LEFT_CTRL_PRESSED}), &high)
    testing.expect_value(t, key, Key{code = .ENTER, modifiers = {.CTRL}})
    key, _ = WindowsKey(press(windows.VK_BACK, 8), &high)
    testing.expect_value(t, key, Key{code = .BACKSPACE})
    key, _ = WindowsKey(press(windows.VK_TAB, 9, {.SHIFT_PRESSED}), &high)
    testing.expect_value(t, key, Key{code = .TAB, modifiers = {.SHIFT}})
    key, _ = WindowsKey(press(windows.VK_ESCAPE, 27), &high)
    testing.expect_value(t, key, Key{code = .ESCAPE})
    key, _ = WindowsKey(press(windows.VK_LEFT, 0, {.LEFT_CTRL_PRESSED, .ENHANCED_KEY}), &high)
    testing.expect_value(t, key, Key{code = .LEFT, modifiers = {.CTRL}})
    key, _ = WindowsKey(press(windows.VK_DELETE, 0), &high)
    testing.expect_value(t, key.code, KeyCode.DELETE)
    key, _ = WindowsKey(press(windows.VK_F1 + 4, 0), &high)
    testing.expect_value(t, key.code, KeyCode.F5)
    // Ctrl+C is a key (the console makes it code 3), Ctrl+Space, AltGr makes a character, Alt+x
    key, _ = WindowsKey(press(0x43, 3, {.LEFT_CTRL_PRESSED}), &high)
    testing.expect_value(t, key, Key{code = .CHARACTER, character = 'c', modifiers = {.CTRL}})
    key, _ = WindowsKey(press(windows.VK_SPACE, 0, {.LEFT_CTRL_PRESSED}), &high)
    testing.expect_value(t, key, Key{code = .CHARACTER, character = ' ', modifiers = {.CTRL}})
    key, _ = WindowsKey(press(0x51, '@', {.LEFT_CTRL_PRESSED, .RIGHT_ALT_PRESSED}), &high)
    testing.expect_value(t, key, Key{code = .CHARACTER, character = '@'})
    key, _ = WindowsKey(press(0x58, 'x', {.LEFT_ALT_PRESSED}), &high)
    testing.expect_value(t, key, Key{code = .CHARACTER, character = 'x', modifiers = {.ALT}})
    // a modifier alone, a release, half of a surrogate pair are no events; the pair is one character
    _, ok = WindowsKey(press(windows.VK_SHIFT, 0, {.SHIFT_PRESSED}), &high)
    testing.expect(t, !ok)
    released: windows.KEY_EVENT_RECORD = press(0x41, 'a')
    released.bKeyDown = false
    _, ok = WindowsKey(released, &high)
    testing.expect(t, !ok)
    _, ok = WindowsKey(press(0, 0xD83D), &high)
    testing.expect(t, !ok)
    key, ok = WindowsKey(press(0, 0xDE00), &high)
    testing.expect_value(t, key.character, '😀')
    // the mouse: press and release of the left button, a drag, the right button, the wheel, relative to the window
    buttons: windows.DWORD
    mouse, mouse_ok := WindowsMouse({dwMousePosition = {12, 7}, dwButtonState = 1}, &buttons, 2, 3)
    testing.expect_value(t, mouse, Mouse{kind = .PRESS, button = .LEFT, x = 10, y = 4})
    mouse, mouse_ok = WindowsMouse({dwMousePosition = {13, 7}, dwButtonState = 1, dwEventFlags = 1}, &buttons, 2, 3)
    testing.expect_value(t, mouse, Mouse{kind = .DRAG, button = .LEFT, x = 11, y = 4})
    mouse, mouse_ok = WindowsMouse({dwMousePosition = {13, 7}, dwButtonState = 0}, &buttons, 2, 3)
    testing.expect_value(t, mouse, Mouse{kind = .RELEASE, button = .LEFT, x = 11, y = 4})
    mouse, mouse_ok = WindowsMouse({dwMousePosition = {0, 0}, dwButtonState = 2}, &buttons, 0, 0)
    testing.expect_value(t, mouse.button, MouseButton.RIGHT)
    mouse, mouse_ok = WindowsMouse({dwMousePosition = {0, 0}, dwButtonState = 0, dwEventFlags = 1}, &buttons, 0, 0)
    testing.expect_value(t, mouse.kind, MouseKind.RELEASE)
    mouse, mouse_ok = WindowsMouse({dwMousePosition = {5, 5}, dwButtonState = 0, dwEventFlags = 1}, &buttons, 0, 0)
    testing.expect_value(t, mouse.kind, MouseKind.MOVE)
    mouse, mouse_ok = WindowsMouse({dwMousePosition = {5, 5}, dwButtonState = 0xFF880000, dwEventFlags = 4}, &buttons, 0, 0)
    testing.expect_value(t, mouse.kind, MouseKind.WHEEL_DOWN)
    mouse, mouse_ok = WindowsMouse({dwMousePosition = {5, 5}, dwButtonState = 0x00780000, dwEventFlags = 4}, &buttons, 0, 0)
    testing.expect_value(t, mouse.kind, MouseKind.WHEEL_UP)
    _ = mouse_ok
}
