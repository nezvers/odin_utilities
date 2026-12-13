package demo_kit

import win32 "core:sys/windows"

foreign import kernel32 "system:Kernel32.lib"

@(default_calling_convention = "system", private = "file")
foreign kernel32 {
    IsDebuggerPresent :: proc() -> win32.BOOL ---
    GetConsoleProcessList :: proc(processes: [^]win32.DWORD, count: win32.DWORD) -> win32.DWORD ---
}

// Closes the console that Windows opened just for this program (it was started from Explorer, a shortcut, a debugger's button): a demo built without
// -subsystem:windows has no black window beside it then. A console shared with a terminal stays, and so does one whose output goes to a file or a pipe
// (a tool that started the demo reads it), or that a debugger watches. The glues call it first thing in Run.
CloseOwnConsole :: proc() -> (closed: bool) {
    if IsDebuggerPresent() { return }
    kind: win32.DWORD = win32.GetFileType(win32.GetStdHandle(win32.STD_OUTPUT_HANDLE))
    if kind == win32.FILE_TYPE_PIPE || kind == win32.FILE_TYPE_DISK { return }
    processes: [2]win32.DWORD
    if GetConsoleProcessList(&processes[0], 2) != 1 { return }
    return bool(win32.FreeConsole())
}
