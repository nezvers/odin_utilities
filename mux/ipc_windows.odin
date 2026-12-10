#+build windows
package mux

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/windows"

// The local connection between the server and its clients, a named pipe. Only the owner (and the system) may open it, remote machines are refused, the first
// instance must be ours (nobody else made a pipe of that name before), and a client lets a server that is not ours identify it but not act as it. All reads and
// the server's writes return at once.

@(private = "file")
PIPE_ACCESS_DUPLEX :: 0x00000003
@(private = "file")
FILE_FLAG_FIRST_PIPE_INSTANCE :: 0x00080000
@(private = "file")
PIPE_NOWAIT :: 0x00000001
@(private = "file")
PIPE_REJECT_REMOTE_CLIENTS :: 0x00000008
@(private = "file")
SECURITY_SQOS_PRESENT :: 0x00100000
@(private = "file")
SECURITY_IDENTIFICATION :: 0x00010000
@(private = "file")
ERROR_NO_DATA :: 232
@(private = "file")
ERROR_PIPE_CONNECTED :: 535
@(private = "file")
PIPE_BUFFER :: 64 * 1024

foreign import advapi32 "system:Advapi32.lib"

@(default_calling_convention = "system", private = "file")
foreign advapi32 {
    ConvertStringSecurityDescriptorToSecurityDescriptorW :: proc(text: [^]u16, revision: windows.DWORD, descriptor: ^rawptr, size: ^windows.ULONG) -> windows.BOOL ---
}

IpcConn :: struct {
    handle: windows.HANDLE,
    open: bool,
    server: bool,
}

IpcListener :: struct {
    pending: windows.HANDLE,                             // the instance that waits for the next client
    name: [256]u16,
    descriptor: rawptr,
    open: bool,
}

@(private = "file")
PipeName :: proc(name: string, into: []u16) -> bool {
    owner: string = os.get_env("USERNAME", context.temp_allocator)
    full: string = fmt.tprintf(`\\.\pipe\mux-%s-%s`, owner, name)
    wide := windows.utf8_to_utf16(full, context.temp_allocator)
    if len(wide) >= len(into) {
        return false
    }
    copy(into, wide)
    into[len(wide)] = 0
    return true
}

@(private = "file")
PipeInstance :: proc(l: ^IpcListener, first: bool) -> windows.HANDLE {
    attributes: windows.SECURITY_ATTRIBUTES = {nLength = size_of(windows.SECURITY_ATTRIBUTES), lpSecurityDescriptor = l.descriptor}
    open_mode: windows.DWORD = PIPE_ACCESS_DUPLEX | (FILE_FLAG_FIRST_PIPE_INSTANCE if first else 0)
    return windows.CreateNamedPipeW(cstring16(&l.name[0]), open_mode, PIPE_NOWAIT | PIPE_REJECT_REMOTE_CLIENTS, 255, PIPE_BUFFER, PIPE_BUFFER, 0, &attributes)
}

IpcListen :: proc(l: ^IpcListener, name: string) -> (reason: string, ok: bool) {
    l^ = {}
    if !PipeName(name, l.name[:]) {
        return "the name is too long", false
    }
    // protected list, the owner and the system have all rights, nobody else any
    sddl := windows.utf8_to_utf16("D:P(A;;GA;;;OW)(A;;GA;;;SY)", context.temp_allocator)
    terminated: []u16 = make([]u16, len(sddl) + 1, context.temp_allocator)
    copy(terminated, sddl)
    if !ConvertStringSecurityDescriptorToSecurityDescriptorW(raw_data(terminated), 1, &l.descriptor, nil) {
        return "cannot make the security descriptor", false
    }
    l.pending = PipeInstance(l, true)
    if l.pending == windows.INVALID_HANDLE_VALUE {
        windows.LocalFree(l.descriptor)
        return "a server of this name runs already", false
    }
    l.open = true
    return "", true
}

// A client that has connected since the last call.
IpcAccept :: proc(l: ^IpcListener) -> (conn: IpcConn, ok: bool) {
    if !l.open {
        return
    }
    connected: bool = bool(windows.ConnectNamedPipe(l.pending, nil))
    error: u32 = u32(windows.GetLastError())
    if !connected && error == ERROR_NO_DATA {
        windows.DisconnectNamedPipe(l.pending)           // it left before we looked
        return
    }
    if !connected && error != ERROR_PIPE_CONNECTED {
        return
    }
    next: windows.HANDLE = PipeInstance(l, false)
    if next == windows.INVALID_HANDLE_VALUE {
        return
    }
    conn = {l.pending, true, true}
    l.pending = next
    return conn, true
}

IpcListenerClose :: proc(l: ^IpcListener) {
    if l.open {
        windows.CloseHandle(l.pending)
        windows.LocalFree(l.descriptor)
        l.open = false
    }
}

IpcConnect :: proc(name: string) -> (conn: IpcConn, ok: bool) {
    wide: [256]u16
    if !PipeName(name, wide[:]) {
        return
    }
    for _ in 0 ..< 20 {
        handle: windows.HANDLE = windows.CreateFileW(cstring16(&wide[0]), windows.GENERIC_READ | windows.GENERIC_WRITE, 0, nil, windows.OPEN_EXISTING, SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION, nil)
        if handle != windows.INVALID_HANDLE_VALUE {
            return {handle, true, false}, true
        }
        if windows.GetLastError() != windows.ERROR_PIPE_BUSY {
            return
        }
        windows.Sleep(10)
    }
    return
}

// What is there to read now: 0 with `ok` when nothing, `ok` false when the other side is gone.
IpcRead :: proc(c: ^IpcConn, buffer: []byte) -> (count: int, ok: bool) {
    if !c.open {
        return 0, false
    }
    available: windows.DWORD
    if !windows.PeekNamedPipe(c.handle, nil, 0, nil, &available, nil) {
        return 0, false
    }
    if available == 0 {
        return 0, true
    }
    got: windows.DWORD
    if !windows.ReadFile(c.handle, raw_data(buffer), windows.DWORD(min(len(buffer), int(available))), &got, nil) {
        return 0, false
    }
    return int(got), true
}

// Writes what fits now (the server's side), `ok` false when the other side is gone.
IpcWrite :: proc(c: ^IpcConn, data: []byte) -> (count: int, ok: bool) {
    if !c.open {
        return 0, false
    }
    written: windows.DWORD
    if !windows.WriteFile(c.handle, raw_data(data), windows.DWORD(min(len(data), PIPE_BUFFER / 2)), &written, nil) {
        return 0, false
    }
    return int(written), true
}

IpcClose :: proc(c: ^IpcConn) {
    if c.open {
        windows.CloseHandle(c.handle)
        c.open = false
    }
}

// Starts this program again with `arguments`, on its own: no console, not ended with the terminal it was started from.
IpcSpawnDetached :: proc(arguments: []string) -> bool {
    path: [1024]u16
    length: windows.DWORD = windows.GetModuleFileNameW(nil, &path[0], len(path))
    if length == 0 || length >= len(path) {
        return false
    }
    exe, _ := windows.utf16_to_utf8(path[:length], context.temp_allocator)
    line: strings.Builder = strings.builder_make(context.temp_allocator)
    fmt.sbprintf(&line, `"%s"`, exe)
    for argument in arguments {
        fmt.sbprintf(&line, ` "%s"`, argument)
    }
    wide := windows.utf8_to_utf16(strings.to_string(line), context.temp_allocator)
    command: []u16 = make([]u16, len(wide) + 1, context.temp_allocator)
    copy(command, wide)
    startup: windows.STARTUPINFOW = {cb = size_of(windows.STARTUPINFOW)}
    info: windows.PROCESS_INFORMATION
    flags: windows.DWORD = windows.CREATE_NO_WINDOW | windows.CREATE_NEW_PROCESS_GROUP
    CREATE_BREAKAWAY_FROM_JOB :: 0x01000000
    // a terminal may put its programs in a job that ends them with it: leave the job when it allows that
    if !windows.CreateProcessW(nil, cstring16(raw_data(command)), nil, nil, false, flags | CREATE_BREAKAWAY_FROM_JOB, nil, nil, &startup, &info) {
        if !windows.CreateProcessW(nil, cstring16(raw_data(command)), nil, nil, false, flags, nil, nil, &startup, &info) {
            return false
        }
    }
    windows.CloseHandle(info.hThread)
    windows.CloseHandle(info.hProcess)
    return true
}

IpcSleep :: proc(milliseconds: int) {
    windows.Sleep(windows.DWORD(milliseconds))
}
