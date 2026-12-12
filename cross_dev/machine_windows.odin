// Starting a program that stays after this one ends
package cross_dev

import "core:fmt"
import "core:strings"
import win32 "core:sys/windows"

// Runs `command` with its output in the file `log_path` and leaves it running. The program gets these handles and no other one: with `os.process_start` it also keeps a copy of the pipe
// that this program writes into, and whoever reads that pipe waits until the emulator ends.
@(private)
start_detached :: proc(command: []string, log_path: string) -> bool {
    security: win32.SECURITY_ATTRIBUTES = {nLength = size_of(win32.SECURITY_ATTRIBUTES), bInheritHandle = true}
    share: win32.DWORD = win32.FILE_SHARE_READ | win32.FILE_SHARE_WRITE
    log: win32.HANDLE = win32.CreateFileW(win32.utf8_to_wstring(log_path), win32.GENERIC_WRITE, share, &security, win32.CREATE_ALWAYS, win32.FILE_ATTRIBUTE_NORMAL, nil)
    if log == win32.INVALID_HANDLE_VALUE {
        fmt.eprintln("cannot write", log_path)
        return false
    }
    defer win32.CloseHandle(log)
    none: win32.HANDLE = win32.CreateFileW(win32.L("NUL"), win32.GENERIC_READ, share, &security, win32.OPEN_EXISTING, win32.FILE_ATTRIBUTE_NORMAL, nil)
    if none == win32.INVALID_HANDLE_VALUE { return false }
    defer win32.CloseHandle(none)

    size: win32.SIZE_T
    win32.InitializeProcThreadAttributeList(nil, 1, 0, &size)
    list: win32.LPPROC_THREAD_ATTRIBUTE_LIST = raw_data(make([]u8, int(size), context.temp_allocator))
    if !win32.InitializeProcThreadAttributeList(list, 1, 0, &size) { return false }
    defer win32.DeleteProcThreadAttributeList(list)
    handles: [2]win32.HANDLE = {log, none}
    HANDLE_LIST :: 0x00020002       // PROC_THREAD_ATTRIBUTE_HANDLE_LIST
    if !win32.UpdateProcThreadAttribute(list, 0, HANDLE_LIST, &handles, size_of(handles), nil, nil) { return false }

    line: strings.Builder = strings.builder_make(context.temp_allocator)
    for argument, i in command {
        if i > 0 { strings.write_byte(&line, ' ') }
        quoted: bool = argument == "" || strings.contains_any(argument, " \t")
        if quoted { strings.write_byte(&line, '"') }
        strings.write_string(&line, argument)
        if quoted { strings.write_byte(&line, '"') }
    }
    startup: win32.STARTUPINFOEXW = {
        StartupInfo = {cb = size_of(win32.STARTUPINFOEXW), dwFlags = win32.STARTF_USESTDHANDLES, hStdInput = none, hStdOutput = log, hStdError = log},
        lpAttributeList = list,
    }
    started: win32.PROCESS_INFORMATION
    flags: win32.DWORD = win32.EXTENDED_STARTUPINFO_PRESENT | win32.CREATE_NO_WINDOW | win32.CREATE_NEW_PROCESS_GROUP
    if !win32.CreateProcessW(nil, win32.utf8_to_wstring(strings.to_string(line)), nil, nil, true, flags, nil, nil, &startup.StartupInfo, &started) {
        fmt.eprintfln("cannot start %s: error %d", command[0], win32.GetLastError())
        return false
    }
    win32.CloseHandle(started.hThread)
    win32.CloseHandle(started.hProcess)
    return true
}
