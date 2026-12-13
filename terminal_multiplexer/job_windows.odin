#+build windows
// A line for the shell, running beside the server (job.odin). The command line is made here and not by `os.process_start`: that one quotes the way the C runtime
// reads, which cmd.exe does not (`/s` takes everything between the first and the last quote as it is written). A job object holds what the shell starts, so that a
// job that took too long is stopped whole.
package mux

import "core:os"
import "core:strings"
import win32 "core:sys/windows"
import pty_lib "../pseudo_terminal"

foreign import kernel32 "system:Kernel32.lib"

@(default_calling_convention = "system", private = "file")
foreign kernel32 {
    CreateJobObjectW :: proc(attributes: rawptr, name: [^]u16) -> win32.HANDLE ---
    AssignProcessToJobObject :: proc(job: win32.HANDLE, process: win32.HANDLE) -> win32.BOOL ---
    TerminateJobObject :: proc(job: win32.HANDLE, exit_code: u32) -> win32.BOOL ---
}

JobProcess :: struct {
    process: win32.HANDLE,
    tree: win32.HANDLE,                                  // nil: Windows refused one, only the shell can be stopped
}

// `environment` are changes to ours ("NAME=value", "NAME" takes it away). `output` gets what it writes, also to the error stream with `errors_too`;
// `input` is what it reads. nil: nothing.
@(private)
JobProcessStart :: proc(p: ^JobProcess, line: string, folder: string, environment: []string, input: ^os.File, output: ^os.File, errors_too: bool) -> bool {
    inherited: win32.SECURITY_ATTRIBUTES = {nLength = size_of(win32.SECURITY_ATTRIBUTES), bInheritHandle = true}
    nothing: win32.HANDLE = win32.CreateFileW(win32.utf8_to_wstring("NUL", context.temp_allocator), win32.GENERIC_READ | win32.GENERIC_WRITE,
        win32.FILE_SHARE_READ | win32.FILE_SHARE_WRITE, &inherited, win32.OPEN_EXISTING, 0, nil)
    if nothing == win32.INVALID_HANDLE_VALUE {
        return false
    }
    defer win32.CloseHandle(nothing)
    // copies the program inherits, `nothing` where there is no file
    self: win32.HANDLE = win32.GetCurrentProcess()
    out, into: win32.HANDLE = nothing, nothing
    if output != nil && !win32.DuplicateHandle(self, win32.HANDLE(os.fd(output)), self, &out, 0, true, win32.DUPLICATE_SAME_ACCESS) {
        return false
    }
    defer if out != nothing {
        win32.CloseHandle(out)
    }
    if input != nil && !win32.DuplicateHandle(self, win32.HANDLE(os.fd(input)), self, &into, 0, true, win32.DUPLICATE_SAME_ACCESS) {
        return false
    }
    defer if into != nothing {
        win32.CloseHandle(into)
    }

    startup: win32.STARTUPINFOW = {cb = size_of(win32.STARTUPINFOW), dwFlags = win32.STARTF_USESTDHANDLES}
    startup.hStdInput, startup.hStdOutput, startup.hStdError = into, out, out if errors_too else nothing
    text: string = strings.concatenate({`"`, pty_lib.DefaultShell(), `" /d /s /c "`, line, `"`}, context.temp_allocator)
    directory: win32.wstring
    if folder != "" {
        directory = win32.utf8_to_wstring(folder, context.temp_allocator)
    }
    block: []u16 = pty_lib.EnvironmentBlock(environment)
    information: win32.PROCESS_INFORMATION
    // suspended until it is in the job object: what it starts is in it from the first
    flags: win32.DWORD = win32.CREATE_NO_WINDOW | win32.CREATE_UNICODE_ENVIRONMENT | win32.CREATE_SUSPENDED
    if !win32.CreateProcessW(nil, win32.utf8_to_wstring(text, context.temp_allocator), nil, nil, true, flags, raw_data(block), directory, &startup, &information) {
        return false
    }
    p^ = {process = information.hProcess, tree = CreateJobObjectW(nil, nil)}
    if p.tree != nil && !AssignProcessToJobObject(p.tree, p.process) {
        win32.CloseHandle(p.tree)
        p.tree = nil
    }
    win32.ResumeThread(information.hThread)
    win32.CloseHandle(information.hThread)
    return true
}

// Has the shell ended? What it left running is then left alone.
@(private)
JobProcessEnded :: proc(p: ^JobProcess) -> (ended: bool, code: int) {
    if win32.WaitForSingleObject(p.process, 0) != win32.WAIT_OBJECT_0 {
        return
    }
    exit: win32.DWORD
    win32.GetExitCodeProcess(p.process, &exit)
    JobProcessClose(p)
    return true, int(exit)
}

// Stops the shell and everything it started.
@(private)
JobProcessKill :: proc(p: ^JobProcess) {
    if p.process == nil {
        return
    }
    if p.tree != nil {
        TerminateJobObject(p.tree, 1)
    } else {
        win32.TerminateProcess(p.process, 1)
    }
    win32.WaitForSingleObject(p.process, 3000)
    JobProcessClose(p)
}

@(private = "file")
JobProcessClose :: proc(p: ^JobProcess) {
    if p.tree != nil {
        win32.CloseHandle(p.tree)
    }
    win32.CloseHandle(p.process)
    p^ = {}
}
