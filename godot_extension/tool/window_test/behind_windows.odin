package main

import win "core:sys/windows"

// Godot has no setting that opens a window behind the others (window/size/no_focus keeps the focus away, not the place on top), so the windows of its class that appear
// during a run are put at the bottom, each once. Those that were open before (an editor) are left where they are.
GodotWindows :: struct {
    handles: [64]win.HWND,
    count: int,
    move: bool,
}

// Looks for Godot windows that were not seen yet; `move` false only remembers them
godotWindows :: proc(seen: ^GodotWindows) {
    win.EnumWindows(proc "system" (hwnd: win.HWND, parameter: win.LPARAM) -> win.BOOL {
        seen: ^GodotWindows = cast(^GodotWindows)uintptr(parameter)
        name: [8]u16
        if win.GetClassNameW(hwnd, &name[0], len(name)) != 6 || !win.IsWindowVisible(hwnd) { return true }
        class: [6]u16 = {'E', 'n', 'g', 'i', 'n', 'e'}
        for letter, i in class {
            if name[i] != letter { return true }
        }
        for known in seen.handles[:seen.count] {
            if known == hwnd { return true }
        }
        if seen.count >= len(seen.handles) { return true }
        seen.handles[seen.count] = hwnd
        seen.count += 1
        if seen.move { win.SetWindowPos(hwnd, win.HWND_BOTTOM, 0, 0, 0, 0, win.SWP_NOMOVE | win.SWP_NOSIZE | win.SWP_NOACTIVATE) }
        return true
    }, win.LPARAM(uintptr(seen)))
}
