#+build !windows
package main

import "core:sys/posix"

// A terminal here reads UTF-8 already.
ConsoleUtf8 :: proc() {
}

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
    mode.c_cc[.VMIN] = 1
    mode.c_cc[.VTIME] = 0
    if posix.tcsetattr(posix.STDIN_FILENO, .TCSADRAIN, &mode) != .OK {
        return false
    }
    changed = true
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
        posix.tcsetattr(posix.STDIN_FILENO, .TCSANOW, &saved)
        changed = false
    }
}

@(private = "file")
ConsoleSignal :: proc "c" (signal: posix.Signal) {
    posix.tcsetattr(posix.STDIN_FILENO, .TCSANOW, &saved)
    posix.raise(signal)
}
