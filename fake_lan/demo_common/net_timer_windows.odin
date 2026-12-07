package demo_common

// `Sleep` lasts up to 15.6 ms on Windows unless the whole process asks for a finer clock. A high resolution waitable timer keeps a millisecond by itself.

import "core:time"
import "core:sys/windows"

NetTimer :: windows.HANDLE

net_timer_open :: proc() -> NetTimer {
    return windows.CreateWaitableTimerExW(nil, nil, windows.CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, windows.TIMER_ALL_ACCESS)
}

net_timer_wait :: proc(timer: NetTimer, period: time.Duration) {
    due: windows.LARGE_INTEGER = windows.LARGE_INTEGER(-(period / (100 * time.Nanosecond)))      // negative: from now, in 100 ns
    // an older Windows has no such timer: a plain sleep then, coarse but working
    if timer == nil || !windows.SetWaitableTimerEx(timer, &due, 0, nil, nil, nil, 0) {
        time.sleep(period)
        return
    }
    windows.WaitForSingleObject(timer, windows.INFINITE)
}

net_timer_close :: proc(timer: NetTimer) {
    if timer != nil { windows.CloseHandle(timer) }
}
