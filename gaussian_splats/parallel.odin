#+build !js
package splats

// The per frame fill of the instance arrays of the GPU draws (one record per splat, a gather from the cloud in sorted order) is the biggest
// CPU cost of a frame beyond 100 000 splats, and every splat is independent. `ParallelRange` splits it over a `thread_lanes.Pool` whose threads
// stay alive between frames (a `thread_lanes.Run` starts its threads on every call, about a millisecond for 8 on Windows). A small count stays
// on the calling thread.

import "core:os"
import "core:testing"
import lanes "../thread_lanes"

// Under this many items the wake up of the threads costs more than it saves (the fill is 0.2 ms at 4 000 splats, 4 ms at 61 000)
PARALLEL_MIN :: 30000
PARALLEL_LANES_MAX :: 8

ParallelPool :: struct {
    pool: lanes.Pool,
}

ParallelJob :: struct {
    body: proc(first, last: int, user: rawptr),
    user: rawptr,
    count: int,
}

// Starts the threads (one per core, at most PARALLEL_LANES_MAX with the caller). Nil when there is one core or a thread could not be made:
// ParallelRange then runs on the caller. The pool is on the heap because the threads hold its address; end it with ParallelStop.
ParallelStart :: proc() -> ^ParallelPool {
    size: int = min(max(1, os.get_processor_core_count()), PARALLEL_LANES_MAX)
    if size == 1 {
        return nil
    }
    pool: ^ParallelPool = new(ParallelPool)
    if !lanes.PoolInit(&pool.pool, size) {
        free(pool)
        return nil
    }
    return pool
}

ParallelStop :: proc(pool: ^ParallelPool) {
    if pool == nil {
        return
    }
    lanes.PoolFinit(&pool.pool)
    free(pool)
}

// Calls `body(first, last, user)` for contiguous ranges that together are 0 ..< count, on the pool's threads when `count` is large (a nil pool
// or a small count runs on the caller). The ranges are disjoint, so a body that writes only its own range needs no lock. One caller at a time.
ParallelRange :: proc(pool: ^ParallelPool, count: int, body: proc(first, last: int, user: rawptr), user: rawptr) {
    ParallelRangeMin(pool, count, PARALLEL_MIN, body, user)
}

// The same with the smallest count that is worth the threads given by the caller (a few hundred rows of pixels cost far more each than an instance record)
ParallelRangeMin :: proc(pool: ^ParallelPool, count, minimum: int, body: proc(first, last: int, user: rawptr), user: rawptr) {
    if pool == nil || count < minimum {
        body(0, count, user)
        return
    }
    job: ParallelJob = {body, user, count}
    lanes.PoolRun(&pool.pool, pool.pool.size, proc(lane: ^lanes.Lane, user: rawptr) {
        job: ^ParallelJob = (^ParallelJob)(user)
        range: lanes.Range = lanes.LaneRange(lane, job.count)
        job.body(range.start, range.end, job.user)
    }, rawptr(&job)) // the pool keeps the pointer only until PoolRun returns
}

@(test)
test_parallel_range_covers_every_item_once :: proc(t: ^testing.T) {
    pool: ^ParallelPool = ParallelStart()
    defer ParallelStop(pool)
    // the same pool for every count, and none at all
    for count in ([?]int{0, 5, PARALLEL_MIN - 1, PARALLEL_MIN, 100003, 100003}) {
        hits: []u8 = make([]u8, count)
        defer delete(hits)
        ParallelRange(pool, count, proc(first, last: int, user: rawptr) {
            hits: ^[]u8 = (^[]u8)(user)
            for i in first ..< last { hits[i] += 1 }
        }, &hits)
        ParallelRange(nil, count, proc(first, last: int, user: rawptr) {
            hits: ^[]u8 = (^[]u8)(user)
            for i in first ..< last { hits[i] += 1 }
        }, &hits)
        for h, i in hits {
            if h != 2 {
                testing.expectf(t, false, "item %d of %d was visited %d times", i, count, h)
                break
            }
        }
    }
}
