#+build !windows
package main

import "core:os"
import "core:sys/posix"

// A terminal here reads UTF-8 already.
ConsoleUtf8 :: proc() {
}

// What the terminal is asked for while amsg takes the keys: bracketed paste (a paste comes between markers), the kitty keyboard protocol
// and xterm's modifyOtherKeys (Shift+Enter and Ctrl+key come as their own codes). A terminal that knows none of them ignores the lines.
@(private = "file")
KEYS_ON :: "\x1b[?2004h\x1b[>1u\x1b[>4;2m"
@(private = "file")
KEYS_OFF :: "\x1b[?2004l\x1b[<u\x1b[>4m"

@(private = "file")
saved: posix.termios
@(private = "file")
changed: bool

// The terminal's line mode keeps about 4095 bytes of a line and drops the rest, so a long prompt would arrive cut.
// Returns true when the terminal now hands over every key: the caller then echoes and edits (ai.LineEdit).
// Only a real terminal is changed; a pipe is left alone. ConsoleRestore puts it back (also on Ctrl-C and a closed window).
ConsoleKeys :: proc() -> bool {
    if !posix.isatty(posix.STDIN_FILENO) || posix.tcgetattr(posix.STDIN_FILENO, &saved) != .OK {
        return false
    }
    mode: posix.termios = saved
    mode.c_lflag -= {.ICANON, .ECHO}
    mode.c_iflag -= {.ICRNL}                             // Enter is CR and Ctrl+J is LF: the two differ (a new line)
    mode.c_cc[.VMIN] = 1
    mode.c_cc[.VTIME] = 0
    if posix.tcsetattr(posix.STDIN_FILENO, .TCSADRAIN, &mode) != .OK {
        return false
    }
    changed = true
    os.write(os.stdout, transmute([]byte)string(KEYS_ON))
    action: posix.sigaction_t
    action.sa_handler = ConsoleSignal
    action.sa_flags = {.RESETHAND}                       // the second delivery (our own raise) kills as it would have
    for signal in ([?]posix.Signal{.SIGINT, .SIGTERM, .SIGHUP}) {
        posix.sigaction(signal, &action, nil)
    }
    return true
}

ConsoleRestore :: proc() {
    if changed {
        changed = false
        os.write(os.stdout, transmute([]byte)string(KEYS_OFF))
        posix.tcsetattr(posix.STDIN_FILENO, .TCSANOW, &saved)
    }
}

// What the keyboard sent: the bytes of the terminal in both modes.
ConsoleRead :: proc(buffer: []byte, keys: bool) -> (length: int, ok: bool) {
    count, error := os.read(os.stdin, buffer)
    return count, error == nil && count > 0
}

@(private = "file")
ConsoleSignal :: proc "c" (signal: posix.Signal) {
    off: string = KEYS_OFF
    posix.write(posix.STDOUT_FILENO, raw_data(off), uint(len(off)))
    posix.tcsetattr(posix.STDIN_FILENO, .TCSANOW, &saved)
    posix.raise(signal)
}
