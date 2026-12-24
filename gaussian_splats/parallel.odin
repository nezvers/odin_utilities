#+build !js
package splats

// The per frame fill of the instance arrays of the GPU draws (one record per splat, a gather from the cloud in sorted order) is the biggest
// CPU cost of a frame beyond 100 000 splats, and every splat is independent. `ParallelRange` splits it over `thread_lanes`. Not realtime:
// `thread_lanes.Run` starts its threads on every call (about a millisecond for 8 on Windows), which is why a small count stays on the
// calling thread. A pool that keeps its threads would lift that (limit of this version).

import "core:os"
import "core:testing"
import lanes "../thread_lanes"

// Under this many items the thread start costs more than it saves (measured: the fill is 0.2 ms at 4 000 splats, 4 ms at 61 000)
PARALLEL_MIN :: 30000
PARALLEL_LANES_MAX :: 8

ParallelJob :: struct {
    body: proc(first, last: int, user: rawptr),
    user: rawptr,
    count: int,
}

// Calls `body(first, last, user)` for contiguous ranges that together are 0 ..< count, on several threads when `count` is large. The ranges
// are disjoint, so a body that writes only its own range needs no lock.
ParallelRange :: proc(count: int, body: proc(first, last: int, user: rawptr), user: rawptr) {
    lane_count: int = min(max(1, os.get_processor_core_count()), PARALLEL_LANES_MAX)
    if count < PARALLEL_MIN || lane_count == 1 {
        body(0, count, user)
        return
    }
    job: ParallelJob = {body, user, count}
    lanes.Run(lane_count, proc(lane: ^lanes.Lane, user: rawptr) {
        job: ^ParallelJob = (^ParallelJob)(user)
        range: lanes.Range = lanes.LaneRange(lane, job.count)
        job.body(range.start, range.end, job.user)
    }, &job)
}

@(test)
test_parallel_range_covers_every_item_once :: proc(t: ^testing.T) {
    for count in ([?]int{0, 5, PARALLEL_MIN - 1, PARALLEL_MIN, 100003}) {
        hits: []u8 = make([]u8, count)
        defer delete(hits)
        ParallelRange(count, proc(first, last: int, user: rawptr) {
            hits: ^[]u8 = (^[]u8)(user)
            for i in first ..< last { hits[i] += 1 }
        }, &hits)
        for h, i in hits {
            if h != 1 {
                testing.expectf(t, false, "item %d of %d was visited %d times", i, count, h)
                break
            }
        }
    }
}
