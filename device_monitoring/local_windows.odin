#+build windows
package device_monitor

import win "core:sys/windows"

foreign import kernel32 "system:Kernel32.lib"

@(default_calling_convention = "system")
foreign kernel32 {
    GetSystemTimes :: proc(idle: ^win.FILETIME, kernel: ^win.FILETIME, user: ^win.FILETIME) -> win.BOOL ---
    GetTickCount64 :: proc() -> u64 ---
}

@(private)
fileTimeTicks :: proc(time: win.FILETIME) -> u64 {
    return u64(time.dwHighDateTime) << 32 | u64(time.dwLowDateTime)
}

@(private)
localWindows :: proc(time_s: f64) -> (sample: Sample, ok: bool) {
    sample.time_s = time_s
    sample.uptime_s = f64(GetTickCount64()) / 1000
    sample.known += {.UPTIME}
    idle, kernel, user: win.FILETIME
    if GetSystemTimes(&idle, &kernel, &user) {
        // kernel time includes the idle time; the unit is 100 ns, the counters of Linux are 10 ms
        total: u64 = (fileTimeTicks(kernel) + fileTimeTicks(user)) / 100_000
        sample.cpu_total = total
        sample.cpu_busy = total - min(total, fileTimeTicks(idle) / 100_000)
        sample.known += {.CPU}
    }
    memory: win.MEMORYSTATUSEX = {dwLength = size_of(win.MEMORYSTATUSEX)}
    if win.GlobalMemoryStatusEx(&memory) {
        sample.memory_total_kb = i64(memory.ullTotalPhys / 1024)
        sample.memory_available_kb = i64(memory.ullAvailPhys / 1024)
        sample.known += {.MEMORY}
    }
    return sample, true
}
