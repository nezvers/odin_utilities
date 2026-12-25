#+build !js
package demo_common

import "core:testing"
import kit "../../demo_kit"
import b3_odin ".."

// Every demo of the library with simulated input and its checks, without a window
@(test)
test_demos_run_their_scripts :: proc(t: ^testing.T) {
    state: kit.HeadlessState
    backend: kit.Backend
    kit.HeadlessInit(&backend, &state)
    for demo in demos {
        report: kit.Report = kit.TestDemo(demo, &backend)
        for failure in report.failures[:min(report.failed, kit.MAX_FAILURES)] {
            testing.expectf(t, false, "%s, frame %d: %s", demo.name, failure.frame, failure.message)
        }
        testing.expectf(t, report.finished, "%s: the script did not reach its end", demo.name)
        testing.expectf(t, report.draw_calls > 0, "%s: nothing was drawn", demo.name)
    }
}

// The samples are in the order of the C++ browser (sorted by category, then name), whatever order the compiler runs the @(init) procs
// of their packages in: that order moved with an unrelated import once, and with it the settings a sample leaves to the next ones
@(test)
test_samples_are_sorted_as_in_the_cpp_browser :: proc(t: ^testing.T) {
    testing.expect(t, b3_odin.SampleCount() > 200, "every sample package registers its samples")
    first: ^b3_odin.Sample = b3_odin.GetSample(0)
    testing.expectf(t, first.category == "Benchmark" && first.name == "Buoyancy", "the first sample is %s / %s", first.category, first.name)
    for index in 1 ..< b3_odin.SampleCount() {
        a: ^b3_odin.Sample = b3_odin.GetSample(index - 1)
        b: ^b3_odin.Sample = b3_odin.GetSample(index)
        in_order: bool = a.category < b.category || (a.category == b.category && a.name < b.name)
        testing.expectf(t, in_order, "%s / %s comes before %s / %s", a.category, a.name, b.category, b.name)
    }
}
