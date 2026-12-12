#+build linux, darwin, freebsd, openbsd, netbsd
package mux

import "core:sys/posix"

// The echo of the terminal, which `-CC` turns off: a terminal program would read its own commands back.
@(private)
ControlEcho :: struct {
    mode: posix.termios,
    terminal: bool,
}

@(private)
ControlEchoOff :: proc() -> (saved: ControlEcho) {
    saved.terminal = posix.tcgetattr(posix.STDIN_FILENO, &saved.mode) == .OK
    if saved.terminal {
        quiet: posix.termios = saved.mode
        quiet.c_lflag -= {.ECHO}
        posix.tcsetattr(posix.STDIN_FILENO, .TCSANOW, &quiet)
    }
    return
}

@(private)
ControlEchoRestore :: proc(saved: ControlEcho) {
    if saved.terminal {
        mode: posix.termios = saved.mode
        posix.tcsetattr(posix.STDIN_FILENO, .TCSANOW, &mode)
    }
}
