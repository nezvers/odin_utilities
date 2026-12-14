#+build !js
package demo_kit

// A powered down screen (a Steam Deck left alone, driven from another computer): a window draws nothing anyone can see, a screenshot shows what was there before, and Steam holds
// a game it was asked to start. What opens a window for a test wakes it first. Linux desktop only (tried on KDE); elsewhere both procs say the screen is on.

import "core:fmt"
import "core:os"
import "core:time"

SCREENS_FOLDER :: "/sys/class/drm"

// Is every connected display powered down?
ScreenAsleep :: proc() -> bool {
    when ODIN_OS != .Linux { return false }
    return screensAsleep(SCREENS_FOLDER)
}

// Wakes the screen when it is asleep, and waits (5 s at most) until it is on. True when it had to be woken.
ScreenWake :: proc() -> (woken: bool) {
    if !ScreenAsleep() { return false }
    // in a container (distrobox) the desktop's tools are the host's
    contained: bool = os.exists("/run/.containerenv")
    wake: [2][]string = {
        {"kscreen-doctor", "--dpms", "on"},
        {"busctl", "--user", "call", "org.freedesktop.ScreenSaver", "/ScreenSaver", "org.freedesktop.ScreenSaver", "SimulateUserActivity"},
    }
    for command in wake {
        full: [dynamic]string
        full.allocator = context.temp_allocator
        if contained { append(&full, "distrobox-host-exec", "--yes") }
        append(&full, ..command)
        _, _, _, _ = os.process_exec({command = full[:]}, context.temp_allocator)
    }
    for i := 0; i < 50 && ScreenAsleep(); i += 1 { time.sleep(100 * time.Millisecond) }
    return !ScreenAsleep()
}

// The connectors of the kernel: `<card>-<output>/status` says whether a display is there, `dpms` whether it is powered
screensAsleep :: proc(folder: string) -> bool {
    infos, error := os.read_all_directory_by_path(folder, context.temp_allocator)
    if error != nil { return false }
    connected: int
    for info in infos {
        status, status_error := os.read_entire_file(fmt.tprintf("%s/%s/status", folder, info.name), context.temp_allocator)
        if status_error != nil || string(status) != "connected\n" { continue }
        dpms, dpms_error := os.read_entire_file(fmt.tprintf("%s/%s/dpms", folder, info.name), context.temp_allocator)
        if dpms_error != nil || string(dpms) == "On\n" { return false }
        connected += 1
    }
    return connected > 0
}
