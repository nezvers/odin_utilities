#+build !js
package demo_common

import "core:testing"
import kit "../../demo_kit"
import splats ".."
import rcam "../../rendering/camera"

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

@(test)
mesh_objects_clean_turns_empty_pixels_into_the_background :: proc(t: ^testing.T) {
    color: [8]u8 = {1, 2, 3, 255, 9, 9, 9, 255}
    depth: [2]f32 = {max(f32), 4}
    meshObjectsClean(color[:], depth[:], {30, 34, 40})
    testing.expect_value(t, depth[0], splats.DEPTH_FAR)
    testing.expect_value(t, depth[1], f32(4))
    testing.expect_value(t, color[0], u8(30))
    testing.expect_value(t, color[4], u8(9))
}

@(test)
mesh_objects_depth_is_the_distance_along_the_view :: proc(t: ^testing.T) {
    defer meshObjectsFree()
    // looking straight down the orbit at the torus' hole: the middle pixel sees what is at the target, its depth is about the distance
    camera: rcam.Camera = meshObjectsCamera({0, 1.3, 0}, 0.6, 0.3, 9, 47)
    color: [64 * 64 * 4]u8
    depth: [64 * 64]f32
    meshObjectsRender(camera, 64, 64, {30, 34, 40}, color[:], depth[:])
    middle: f32 = depth[32 * 64 + 32]
    testing.expect(t, middle < splats.DEPTH_FAR, "the torus covers the middle")
    testing.expect(t, middle > 6 && middle < 10, "its depth is near the camera distance")
    corner: f32 = depth[1 * 64 + 1]
    testing.expect(t, corner > 0, "the sky corner has a depth")
}
