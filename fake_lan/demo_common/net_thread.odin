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
test_gaps: struct {
    count, short: int,
    last: time.Tick,
}

// The steps come on their own, most of them a millisecond or two apart where a frame or a coarse Windows timer would give 15 ms or more, and none after the stop.
// Counted in steps and not in a fixed time: a loaded computer may take long to start the thread at all (GitHub's Windows: not within 300 ms).
@(test)
test_the_net_thread_steps_on_its_own :: proc(t: ^testing.T) {
    net: NetThread
    net_thread_start(&net, proc() {
        now: time.Tick = time.tick_now()
        if test_gaps.count > 0 && time.tick_diff(test_gaps.last, now) < 8 * time.Millisecond { test_gaps.short += 1 }
        test_gaps.last = now
        test_gaps.count += 1
    })
    started: time.Tick = time.tick_now()
    count, short: int
    for count < 200 && time.tick_since(started) < 20 * time.Second {
        time.sleep(10 * time.Millisecond)
        if sync.guard(&net.mutex) { count, short = test_gaps.count, test_gaps.short }
    }
    net_thread_stop(&net)
    testing.expectf(t, count >= 200, "%d steps in 20 s", count)
    testing.expectf(t, short >= 20, "%d of %d gaps under 8 ms", short, count)
    after: int = test_gaps.count
    time.sleep(20 * time.Millisecond)
    testing.expect_value(t, test_gaps.count, after)
}
