#+build !js
package device_monitor

// A sample of the computer the program runs on. Linux reads /proc and sysfs through the same parsers a remote device uses; Windows asks kernel32 (no temperature
// there: that needs a driver or WMI, so TEMPERATURE stays unknown); other systems give nothing (a poll counts as a miss).
LocalSample :: proc(time_s: f64 = 0) -> (sample: Sample, ok: bool) {
    when ODIN_OS == .Linux {
        return localLinux(time_s)
    } else when ODIN_OS == .Windows {
        return localWindows(time_s)
    } else {
        return
    }
}

// A poll of this computer into the history
LocalPoll :: proc(history: ^History, time_s: f64) -> Events {
    sample, ok := LocalSample(time_s)
    if !ok { return HistoryMiss(history) }
    return HistoryAdd(history, sample)
}
