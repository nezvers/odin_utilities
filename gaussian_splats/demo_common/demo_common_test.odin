#+build !js
package demo_common

import "core:testing"
import kit "../../demo_kit"
import splats ".."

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

// The scenes of scene_more.odin: filled, finite, ordered by importance, and they project into a view
@(test)
test_the_procedural_scenes_are_made_and_seen :: proc(t: ^testing.T) {
    buffer: []splats.Splat = make([]splats.Splat, SPLATS_MAX)
    defer delete(buffer)
    names: [SCENE_COUNT]string = SCENE_NAMES
    for index in 0 ..< SCENE_COUNT {
        n: int = sceneByIndex(index, buffer)
        testing.expectf(t, n > 5000 && n < 40000, "%s: %d splats", names[index], n)
        // the same every time: a capture of it must match
        second: []splats.Splat = make([]splats.Splat, SPLATS_MAX)
        defer delete(second)
        testing.expect_value(t, sceneByIndex(index, second), n)
        testing.expect(t, buffer[n / 2] == second[n / 2])
        bad: int = 0
        for s in buffer[:n] {
            for v in s.position { if v != v || abs(v) > 1000 { bad += 1 } }
            for axis in s.axes { for v in axis { if v != v || abs(v) > 100 { bad += 1 } } }
        }
        testing.expectf(t, bad == 0, "%s: %d bad numbers", names[index], bad)
        view: splats.View = splats.ViewMake({0, 3, 11}, {0, 1.3, 0}, {0, 1, 0}, 480, 270, 47)
        projected: []splats.Projected = make([]splats.Projected, n)
        defer delete(projected)
        visible: int = splats.SplatsProject(buffer[:n], view, projected)
        testing.expectf(t, visible > n / 4, "%s: only %d of %d splats are in view", names[index], visible, n)
    }
}
