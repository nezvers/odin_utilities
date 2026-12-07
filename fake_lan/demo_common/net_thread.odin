package demo_common

// The networking of the room on a thread of its own. Stepped once a frame it added up to a frame to every packet, each way and at both ends, and a dragged or
// stalled window stopped the game's traffic. `mutex` guards everything the step and the frame share: the step runs under it, the frame takes it around update and draw.

import "base:intrinsics"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

NET_PERIOD :: time.Millisecond

NetThread :: struct {
    mutex: sync.Mutex,
    handle: ^thread.Thread,
    step: proc(),
    stop: bool,
}

net_thread_start :: proc(net: ^NetThread, step: proc()) {
    net.step, net.stop = step, false
    net.handle = thread.create_and_start_with_poly_data(net, proc(net: ^NetThread) {
        timer: NetTimer = net_timer_open()
        defer net_timer_close(timer)
        for !intrinsics.atomic_load(&net.stop) {
            if sync.guard(&net.mutex) { net.step() }
            free_all(context.temp_allocator)
            net_timer_wait(timer, NET_PERIOD)
        }
    })
}

// Waits for the running step to end; safe to call when the thread was never started
net_thread_stop :: proc(net: ^NetThread) {
    if net.handle == nil { return }
    intrinsics.atomic_store(&net.stop, true)
    thread.join(net.handle)
    thread.destroy(net.handle)
    net.handle = nil
}

@(private="file")
test_steps: int

// The steps come far more often than frames would, without anybody calling for them, and none after the stop
@(test)
test_the_net_thread_steps_on_its_own :: proc(t: ^testing.T) {
    net: NetThread
    net_thread_start(&net, proc() { test_steps += 1 })
    time.sleep(300 * time.Millisecond)
    steps: int
    if sync.guard(&net.mutex) { steps = test_steps }
    net_thread_stop(&net)
    // 18 would be one a frame at 60 fps; a coarse Windows timer would give about 20
    testing.expectf(t, steps > 60, "%d steps in 300 ms", steps)
    after: int = test_steps
    time.sleep(20 * time.Millisecond)
    testing.expect_value(t, test_steps, after)
}
