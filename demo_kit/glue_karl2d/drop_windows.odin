#+build windows
package demo_kit_karl2d

// Files dropped on the window of Windows (Karl2D reports none): the window is made a drop target and its message procedure is chained, so WM_DROPFILES reaches us.
// The window handle is not public in Karl2D; the program has one window, found among the windows of the main thread.

import "base:runtime"
import win "core:sys/windows"
import kit ".."

foreign import user32 "system:User32.lib"

@(default_calling_convention = "system")
foreign user32 {
    EnumThreadWindows :: proc(thread: win.DWORD, callback: proc "system" (hwnd: win.HWND, lparam: win.LPARAM) -> win.BOOL, lparam: win.LPARAM) -> win.BOOL ---
}

@(private = "file")
drop_backend: ^kit.Backend
@(private = "file")
drop_window: win.HWND

dropInstall :: proc(backend: ^kit.Backend) -> bool {
    drop_backend = backend
    drop_window = nil
    EnumThreadWindows(win.GetCurrentThreadId(), proc "system" (hwnd: win.HWND, _: win.LPARAM) -> win.BOOL {
        drop_window = hwnd
        return win.FALSE
    }, 0)
    if drop_window == nil { return false }
    win.SetWindowSubclass(drop_window, dropProc, 1, 0)
    win.DragAcceptFiles(drop_window, true)
    backend.drop_supported = true
    return true
}

@(private = "file")
dropProc :: proc "system" (hwnd: win.HWND, message: win.UINT, wparam: win.WPARAM, lparam: win.LPARAM, id: win.UINT_PTR, ref: win.DWORD_PTR) -> win.LRESULT {
    if message == win.WM_DROPFILES {
        context = runtime.default_context()
        drop: win.HDROP = win.HDROP(wparam)
        count: win.UINT = win.DragQueryFileW(drop, 0xFFFFFFFF, nil, 0)
        for i in 0 ..< count {
            wide: [kit.DROP_PATH_MAX]u16
            length: win.UINT = win.DragQueryFileW(drop, i, raw_data(wide[:]), kit.DROP_PATH_MAX)
            if length == 0 { continue }
            utf8: [kit.DROP_PATH_MAX]u8
            text: string = win.utf16_to_utf8(utf8[:], wide[:length])
            kit.DropPush(drop_backend, text)
        }
        win.DragFinish(drop)
        return 0
    }
    return win.DefSubclassProc(hwnd, message, wparam, lparam)
}
