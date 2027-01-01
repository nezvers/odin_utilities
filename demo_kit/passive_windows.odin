#+build windows
package demo_kit

// A window of a scripted test (`-define:DEMO_TEST=true`) must not take the computer from the person who works on it: the input is simulated, so the window needs neither the focus nor the mouse.
// PassiveWindowBegin is called before the window opens and remembers the window that has the focus; PassiveWindowEnd after it opened: the window stops being activatable and stops taking
// clicks (the mouse goes through it to what lies below) and goes behind the other windows, then the focus goes back to the remembered window. A picture is taken from the window's own back
// buffer, so what lies over it does not matter. To watch a run, -define:DEMO_ON_TOP=true or the environment variable DEMO_ON_TOP leaves the window where it opened.

import "core:fmt"
import "core:os"
import win "core:sys/windows"

DEMO_ON_TOP :: #config(DEMO_ON_TOP, false)

foreign import kernel32 "system:Kernel32.lib"

// Not in core:sys/windows
@(private = "file", default_calling_convention = "system")
foreign kernel32 {
    CreateMutexW :: proc(attributes: rawptr, initial_owner: win.BOOL, name: cstring16) -> win.HANDLE ---
    ReleaseMutex :: proc(mutex: win.HANDLE) -> win.BOOL ---
}

// Held from PassiveWindowBegin to PassiveWindowEnd by one test program of the computer at a time: a second one that opened its window in between would remember the window of
// the first as the focused one and hand the focus to it at the end, away from the person.
@(private = "file")
opening: win.HANDLE

// The window that has the focus now
PassiveWindowBegin :: proc() -> rawptr {
    opening = CreateMutexW(nil, false, win.L("odin_utilities_demo_test_window"))
    // a program that ended in between gives it up by itself; after the time limit the run goes on, a focus that may be lost is better than no test
    if opening != nil { win.WaitForSingleObject(opening, 20_000) }
    return rawptr(win.GetForegroundWindow())
}

// Make the windows of this process passive and give the focus back. Prints one line that says what happened, so a run shows that the test did not keep the focus.
PassiveWindowEnd :: proc(previous: rawptr) {
    Search :: struct {
        process: win.DWORD,
        count: int,
        behind: bool,
    }
    search: Search = {process = win.GetCurrentProcessId(), behind = !DEMO_ON_TOP && os.get_env("DEMO_ON_TOP", context.temp_allocator) == ""}
    win.EnumWindows(proc "system" (hwnd: win.HWND, parameter: win.LPARAM) -> win.BOOL {
        search: ^Search = cast(^Search)uintptr(parameter)
        process: win.DWORD
        win.GetWindowThreadProcessId(hwnd, &process)
        if process != search.process || !win.IsWindowVisible(hwnd) { return true }
        style: win.LONG_PTR = win.GetWindowLongPtrW(hwnd, win.GWL_EXSTYLE)
        // NOACTIVATE: a click does not take the focus; LAYERED + TRANSPARENT: the mouse passes through the window (it must be layered for that)
        style |= win.LONG_PTR(win.WS_EX_NOACTIVATE | win.WS_EX_LAYERED | win.WS_EX_TRANSPARENT)
        win.SetWindowLongPtrW(hwnd, win.GWL_EXSTYLE, style)
        win.SetLayeredWindowAttributes(hwnd, 0, 255, win.LWA_ALPHA)
        flags: win.UINT = win.SWP_NOMOVE | win.SWP_NOSIZE | win.SWP_NOACTIVATE | win.SWP_FRAMECHANGED
        if !search.behind { flags |= win.SWP_NOZORDER }
        win.SetWindowPos(hwnd, win.HWND_BOTTOM, 0, 0, 0, 0, flags)
        search.count += 1
        return true
    }, win.LPARAM(uintptr(&search)))
    kept: bool = true
    if previous != nil {
        win.SetForegroundWindow(win.HWND(previous))
        kept = win.GetForegroundWindow() == win.HWND(previous)
    }
    if opening != nil {
        ReleaseMutex(opening)
        win.CloseHandle(opening)
        opening = nil
    }
    fmt.printfln("[DEMO TEST] window made passive (%d)%s, focus %s", search.count, ", behind the others" if search.behind else "", "given back" if kept else "NOT given back")
}
