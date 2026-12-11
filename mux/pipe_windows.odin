#+build windows
package mux

import "core:os"
import win32 "core:sys/windows"

foreign import kernel32 "system:Kernel32.lib"

@(default_calling_convention = "system", private = "file")
foreign kernel32 {
    SetNamedPipeHandleState :: proc(pipe: win32.HANDLE, mode: ^win32.DWORD, collect_count: ^win32.DWORD, collect_timeout: ^win32.DWORD) -> win32.BOOL ---
}

@(private = "file")
PIPE_NOWAIT :: 1
@(private = "file")
PIPE_BYTES :: 64 * 1024

// A pipe whose writing end does not wait. Neither end is inherited by a program: `JobProcessStart` hands out a copy of the reading one.
@(private)
PipeMake :: proc() -> (input: ^os.File, to: ^os.File, ok: bool) {
    read, write: win32.HANDLE
    if !win32.CreatePipe(&read, &write, nil, PIPE_BYTES) {
        return
    }
    mode: win32.DWORD = PIPE_NOWAIT
    if !SetNamedPipeHandleState(write, &mode, nil, nil) {
        win32.CloseHandle(read)
        win32.CloseHandle(write)
        return
    }
    return os.new_file(uintptr(read), "pipe"), os.new_file(uintptr(write), "pipe"), true
}

// What fits now (0: nothing). False when the reading side is gone.
@(private)
PipeWrite :: proc(to: ^os.File, data: []byte) -> (written: int, ok: bool) {
    count: win32.DWORD
    if !win32.WriteFile(win32.HANDLE(os.fd(to)), raw_data(data), win32.DWORD(len(data)), &count, nil) {
        return 0, false
    }
    return int(count), true
}
