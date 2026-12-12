#+build windows
package mux

import "core:sys/windows"

// The echo of the terminal, which `-CC` turns off: a terminal program would read its own commands back.
@(private)
ControlEcho :: struct {
    mode: windows.DWORD,
    console: bool,
}

@(private)
ControlEchoOff :: proc() -> (saved: ControlEcho) {
    input: windows.HANDLE = windows.GetStdHandle(windows.STD_INPUT_HANDLE)
    saved.console = bool(windows.GetConsoleMode(input, &saved.mode))
    if saved.console {
        windows.SetConsoleMode(input, saved.mode & ~windows.ENABLE_ECHO_INPUT)
    }
    return
}

@(private)
ControlEchoRestore :: proc(saved: ControlEcho) {
    if saved.console {
        windows.SetConsoleMode(windows.GetStdHandle(windows.STD_INPUT_HANDLE), saved.mode)
    }
}
