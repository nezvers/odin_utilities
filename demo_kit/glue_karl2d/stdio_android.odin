#+build linux:android
package demo_kit_karl2d

import "core:strings"
import "core:sys/android"
import "core:sys/linux"
import "core:thread"
import "core:time"

// An Android program has no console: what a scripted demo prints (the result of every check, the failed ones with their reason) would vanish. Under DEMO_TEST the output of the
// program is therefore turned into lines of the system log (tag `demo_kit`), which `adb logcat -s demo_kit` shows and `cross_dev android apk --script` reads.
ANDROID_LOG_TAG :: "demo_kit"

@(private)
log_pipe: linux.Fd

// Called first in `Run` of a test run: stdout and stderr write into a pipe, a thread of the program forwards its lines to the log
@(private)
stdioToLog :: proc() {
    ends: [2]linux.Fd
    if linux.pipe2(&ends, {}) != nil { return }
    linux.dup2(ends[1], 1)
    linux.dup2(ends[1], 2)
    log_pipe = ends[0]
    thread.run(proc() {
        buffer: [4096]u8
        line: [dynamic]u8
        for {
            count, error := linux.read(log_pipe, buffer[:])
            if error != nil || count <= 0 { return }
            for b in buffer[:count] {
                if b == '\n' {
                    append(&line, 0)
                    android.__android_log_write(.INFO, ANDROID_LOG_TAG, cstring(raw_data(line[:])))
                    clear(&line)
                } else if len(line) < 2000 {
                    append(&line, b)
                }
            }
        }
    })
}

// The last line of a run: the result, and a moment for the thread to pass on what was printed before the process ends
@(private)
stdioFlush :: proc(passed: bool) {
    text: string = "DEMO_TEST_RESULT PASSED" if passed else "DEMO_TEST_RESULT FAILED"
    android.__android_log_write(.INFO, ANDROID_LOG_TAG, strings.clone_to_cstring(text, context.temp_allocator))
    time.sleep(300 * time.Millisecond)
}
