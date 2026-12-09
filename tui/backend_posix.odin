#+build !windows
package tui

import "core:os"
import "core:sys/posix"
import "core:terminal"

// The terminal of Linux, macOS and the BSDs: raw input from stdin, escape sequences to stdout. Nothing is allocated; the state is this struct
// (keep it alive until `TuiClose`).

NativeBackend :: struct {
    saved: posix.termios,
    opened: bool,
    input: [1024]byte,
}

// The program ends by a signal (Ctrl+C when the terminal did not report it as a key, a closed terminal): the terminal gets its modes back first.
@(private = "file")
signal_saved: posix.termios
@(private = "file")
signal_armed: bool

@(private = "file")
RESET_TEXT :: "\x1b[<u\x1b[>4m\x1b[?1004l\x1b[?2004l\x1b[?1006l\x1b[?1002l\x1b[?1000l\x1b[0m\x1b[?25h\x1b[?1049l"

@(private = "file")
SignalRestore :: proc "c" (signal: posix.Signal) {
    text: string = RESET_TEXT
    posix.write(posix.STDOUT_FILENO, raw_data(text), uint(len(text)))
    posix.tcsetattr(posix.STDIN_FILENO, .TCSANOW, &signal_saved)
    posix.raise(signal)                                  // the handler is gone (RESETHAND): the signal does what it would have done
}

TuiNativeBackend :: proc(state: ^NativeBackend) -> Backend {
    return {
        state = state,
        reports_keys = false,
        open = PosixOpen,
        close = PosixClose,
        size = PosixSize,
        read = PosixRead,
        write = PosixWrite,
    }
}

@(private = "file")
PosixOpen :: proc(state: rawptr, options: OptionSet) -> (reason: string, ok: bool) {
    b: ^NativeBackend = cast(^NativeBackend)state
    if !posix.isatty(posix.STDIN_FILENO) || !posix.isatty(posix.STDOUT_FILENO) {
        return "stdin and stdout must be a terminal", false
    }
    if posix.tcgetattr(posix.STDIN_FILENO, &b.saved) != .OK {
        return "cannot read the terminal's mode", false
    }
    mode: posix.termios = b.saved
    mode.c_lflag -= {.ICANON, .ECHO, .ISIG, .IEXTEN}     // keys at once, no echo; Ctrl+C and Ctrl+Z are keys for the program
    mode.c_iflag -= {.ICRNL, .IXON, .INLCR, .ISTRIP}     // Enter is CR and Ctrl+J is LF; Ctrl+S and Ctrl+Q are keys
    mode.c_cc[.VMIN] = 1
    mode.c_cc[.VTIME] = 0
    if posix.tcsetattr(posix.STDIN_FILENO, .TCSADRAIN, &mode) != .OK {
        return "cannot put the terminal in raw mode", false
    }
    b.opened = true
    signal_saved, signal_armed = b.saved, true
    action: posix.sigaction_t
    action.sa_handler = SignalRestore
    action.sa_flags = {.RESETHAND}
    for signal in ([?]posix.Signal{.SIGINT, .SIGTERM, .SIGHUP}) {
        posix.sigaction(signal, &action, nil)
    }
    return "", true
}

@(private = "file")
PosixClose :: proc(state: rawptr) {
    b: ^NativeBackend = cast(^NativeBackend)state
    if b.opened {
        b.opened = false
        posix.tcsetattr(posix.STDIN_FILENO, .TCSANOW, &b.saved)
    }
}

@(private = "file")
PosixSize :: proc(state: rawptr) -> (columns: int, rows: int) {
    width, height, ok := terminal.get_terminal_size()
    if !ok {
        return 80, 24
    }
    return width, height
}

@(private = "file")
PosixRead :: proc(state: rawptr, t: ^Tui, timeout_ms: int) -> int {
    b: ^NativeBackend = cast(^NativeBackend)state
    ready: posix.pollfd = {fd = posix.STDIN_FILENO, events = {.IN}}
    if posix.poll(&ready, 1, i32(timeout_ms)) <= 0 || .IN not_in ready.revents {
        return 0
    }
    count, error := os.read(os.stdin, b.input[:])
    if error != nil || count <= 0 {
        return 0
    }
    TuiFeedBytes(t, b.input[:count])
    return count
}

@(private = "file")
PosixWrite :: proc(state: rawptr, bytes: []byte) {
    rest: []byte = bytes
    for len(rest) > 0 {
        written, error := os.write(os.stdout, rest)
        if error != nil || written <= 0 {
            return
        }
        rest = rest[written:]
    }
}
