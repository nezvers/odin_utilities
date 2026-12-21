#+build !js
package box3d_odin

// The smoke test of the samples, for the tests of every sample package: each registered sample is created, simulated, drawn into the draw list
// and has its controls, keys and a restart run, without a window. `keys = false` leaves the key presses out (a run on a slow machine: big benchmarks). It returns what went wrong, one line each.

import "core:fmt"
import "core:sync"

import b3 "box3d"

// Box3D world creation is not thread safe, the draw list is one global and the test runner is multi threaded: the callers take turns
@(private="file")
smoke_lock: sync.Mutex

@(private="file")
null_backend: Backend = {
    rect = proc(rect: Rect, color: Color) {},
    rect_outline = proc(rect: Rect, color: Color) {},
    text = proc(text: string, position: Vec2, size: f32, color: Color) {},
    text_width = proc(text: string, size: f32) -> f32 { return 0 },
}

SmokeTest :: proc(frames: int = 60, keys: bool = true, allocator := context.allocator) -> (failures: [dynamic]string) {
    sync.guard(&smoke_lock)
    failures = make([dynamic]string, allocator)
    if SampleCount() == 0 {
        append(&failures, "no sample is registered")
        return
    }
    host: ^SampleHost = new(SampleHost)
    defer free(host)
    HostInit(host, null_backend, {1280, 720})

    for index in 0 ..< SampleCount() {
        sample: ^Sample = GetSample(index)
        if sample.create == nil {
            append(&failures, fmt.aprintf("%s/%s has no create", sample.category, sample.name, allocator = allocator))
            continue
        }
        HostSelect(host, index)
        for _ in 0 ..< frames {
            HostFrame(host, 1.0 / 60)
            HostPanels(host)
        }
        if host.ctx.step_count != frames {
            append(&failures, fmt.aprintf("%s/%s stepped %d times, not %d", sample.category, sample.name, host.ctx.step_count, frames, allocator = allocator))
        }
        if draw_list.tri_count == 0 && draw_list.line_count == 0 {
            append(&failures, fmt.aprintf("%s/%s drew nothing", sample.category, sample.name, allocator = allocator))
        }
        // the keys of the sample must not break it; the keys of the host (restart, pause, navigation) are left out
        for key in Key {
            if !keys { break }
            #partial switch key {
            case .NONE, .R, .P, .TAB, .PERIOD, .LEFT_BRACKET, .RIGHT_BRACKET, .PAGE_UP, .PAGE_DOWN, .HOME, .F: continue
            }
            host.input.key_pressed[key] = true
            HostFrame(host, 1.0 / 60)
            host.input.key_pressed[key] = false
        }
        // a restart must not break the sample either
        host.input.key_pressed[.R] = true
        HostFrame(host, 1.0 / 60)
        host.input.key_pressed[.R] = false
        HostFrame(host, 1.0 / 60)
    }

    // a key selects another sample in the middle of a frame: the rest of that frame belongs to the new sample (a walk once round)
    HostSelect(host, 0)
    for _ in 0 ..< SampleCount() {
        for _ in 0 ..< 3 { HostFrame(host, 1.0 / 60) }
        host.input.key_pressed[.RIGHT_BRACKET] = true
        HostFrame(host, 1.0 / 60)
        host.input.key_pressed[.RIGHT_BRACKET] = false
    }
    if host.selected != 0 { append(&failures, "the walk with the bracket key did not come round to the first sample") }

    // several worker threads (Box3D starts its own) and the SSE2 path: the world is made again by the request of the slider
    host.ctx.worker_count = 4
    host.ctx.enable_sse2_fallback = true
    host.ctx.restart_requested = true
    HostFrame(host, 1.0 / 60)
    for _ in 0 ..< 30 { HostFrame(host, 1.0 / 60) }
    if !b3.World_IsValid(host.ctx.world) || host.ctx.step_count < 30 {
        append(&failures, fmt.aprintf("the world did not run with 4 workers (%d steps)", host.ctx.step_count, allocator = allocator))
    }
    host.ctx.worker_count = 1
    host.ctx.enable_sse2_fallback = false
    HostShutdown(host)
    return
}
