#+build !js
package thread_lanes

// Lanes: SPMD fan out for non realtime work, after the RAD Debugger (references/raddebugger/src/base/base_thread_context.c). Every thread of a
// group runs the SAME procedure; the lane index and a barrier are all they need to divide the work and to wait for each other, there is no task queue
// and no allocation while it runs:
//
//     Work :: proc(lane: ^thread_lanes.Lane, user: rawptr) {
//         range := thread_lanes.LaneRange(lane, len(items))               // this lane's part of the items
//         for i in range.start ..< range.end { Process(&items[i]) }
//         thread_lanes.LaneSync(lane)                                      // everybody is done with the first stage
//         total: int = 0
//         if thread_lanes.LaneIndex(lane) == 0 { total = Summarize(items) }
//         thread_lanes.LaneBroadcast(lane, &total, 0)                      // now every lane has what lane 0 computed
//     }
//     thread_lanes.Run(8, Work, nil)                                       // the caller is lane 0, seven threads more
//
// Not for the audio thread (it creates threads and waits on a barrier): that needs a realtime pool.
// Offline bounce of tracks, batch checks, asset conversion, tests that need many threads at once.

import "core:sync"
import "core:testing"
import "core:thread"

LANES_MAX :: 64
BROADCAST_BYTES :: 64

Group :: struct {
    count: int,
    barrier: sync.Barrier,
    broadcast: [BROADCAST_BYTES]u8,
    work: proc(lane: ^Lane, user: rawptr),
    user: rawptr,
}

Lane :: struct {
    index: int,
    group: ^Group,
}

Range :: struct {
    start, end: int,
}

// Runs `work` on `count` lanes at the same time (the calling thread is lane 0) and returns when all are done
Run :: proc(count: int, work: proc(lane: ^Lane, user: rawptr), user: rawptr = nil) {
    assert(count >= 1 && count <= LANES_MAX)
    group: Group = {count = count, work = work, user = user}
    sync.barrier_init(&group.barrier, count)
    lanes: [LANES_MAX]Lane
    threads: [LANES_MAX]^thread.Thread
    for i in 0 ..< count { lanes[i] = {index = i, group = &group} }
    for i in 1 ..< count {
        threads[i] = thread.create_and_start_with_poly_data(&lanes[i], proc(lane: ^Lane) {
            lane.group.work(lane, lane.group.user)
        })
    }
    work(&lanes[0], user)
    for i in 1 ..< count {
        thread.join(threads[i])
        thread.destroy(threads[i])
    }
}

// ---------------------------------------------------------------- Pool

// A group of threads that stays alive between runs: `Run` starts and joins its threads on every call (about a millisecond for 8 on Windows),
// which a per frame job cannot pay. The workers sleep on a semaphore, so an idle pool costs no CPU. One caller at a time: two threads that call
// `PoolRun` on the same pool at once would share its group. Not a task queue, a run is still the SPMD call of `Run`.
Pool :: struct {
    group: Group,
    lanes: [LANES_MAX]Lane,
    threads: [LANES_MAX]^thread.Thread,
    starts: [LANES_MAX]sync.Sema,       // post of worker i: a run has begun and worker i takes part
    done: sync.Sema,                    // every worker that took part posts once when its lane has finished
    size: int,                          // lanes available: the caller and size - 1 threads
    quit: bool,
}

#assert(offset_of(Pool, group) == 0)

// Starts the threads (`size` lanes in all, the caller is lane 0). The pool must not move afterwards: the threads hold its address.
// False when a thread could not be made (the pool is then not usable and needs no PoolFinit).
PoolInit :: proc(pool: ^Pool, size: int) -> bool {
    assert(size >= 1 && size <= LANES_MAX)
    pool^ = {}
    pool.size = size
    for i in 0 ..< size {
        pool.lanes[i] = {index = i, group = &pool.group}
    }
    for i in 1 ..< size {
        pool.threads[i] = thread.create_and_start_with_poly_data(&pool.lanes[i], proc(lane: ^Lane) {
            pool: ^Pool = (^Pool)(lane.group)    // Group is the first field of Pool
            for {
                sync.sema_wait(&pool.starts[lane.index])
                if pool.quit { return }
                lane.group.work(lane, lane.group.user)
                sync.sema_post(&pool.done)
            }
        })
        if pool.threads[i] == nil {
            pool.size = i
            PoolFinit(pool)
            return false
        }
    }
    return true
}

// Ends the threads and waits for them. Not while a run is going.
PoolFinit :: proc(pool: ^Pool) {
    pool.quit = true
    for i in 1 ..< pool.size {
        sync.sema_post(&pool.starts[i])
    }
    for i in 1 ..< pool.size {
        thread.join(pool.threads[i])
        thread.destroy(pool.threads[i])
    }
    pool.size = 0
}

// `Run` on the threads of the pool: `count` lanes (at most `pool.size`, the caller is lane 0) run `work` and the call returns when all are done.
PoolRun :: proc(pool: ^Pool, count: int, work: proc(lane: ^Lane, user: rawptr), user: rawptr = nil) {
    assert(count >= 1 && count <= pool.size)
    pool.group.count = count
    pool.group.work = work
    pool.group.user = user
    sync.barrier_init(&pool.group.barrier, count)
    // the semaphore posts publish the group fields to the workers, the waits on `done` publish their writes back
    for i in 1 ..< count {
        sync.sema_post(&pool.starts[i])
    }
    work(&pool.lanes[0], user)
    for _ in 1 ..< count {
        sync.sema_wait(&pool.done)
    }
}

LaneIndex :: proc(lane: ^Lane) -> int {
    return lane.index
}

LaneCount :: proc(lane: ^Lane) -> int {
    return lane.group.count
}

// All lanes wait here until every lane has arrived
LaneSync :: proc(lane: ^Lane) {
    sync.barrier_wait(&lane.group.barrier)
}

// This lane's part of `count` items: contiguous ranges that differ in size by at most one item and together are all of them
LaneRange :: proc(lane: ^Lane, count: int) -> Range {
    lanes: int = lane.group.count
    base: int = count / lanes
    extra: int = count % lanes
    start: int = lane.index * base + min(lane.index, extra)
    return {start, start + base + (1 if lane.index < extra else 0)}
}

// The value of `value` in lane `source` is copied to all the other lanes (a small value: at most BROADCAST_BYTES bytes). Every lane calls it.
LaneBroadcast :: proc(lane: ^Lane, value: ^$T, source: int) where size_of(T) <= BROADCAST_BYTES {
    group: ^Group = lane.group
    if lane.index == source { (^T)(&group.broadcast[0])^ = value^ }
    sync.barrier_wait(&group.barrier)
    if lane.index != source { value^ = (^T)(&group.broadcast[0])^ }
    sync.barrier_wait(&group.barrier)           // nobody reads the buffer while the next broadcast writes it
}

// ---------------------------------------------------------------- Tests

@(test)
test_device_lanes_split_the_items_and_sum_them :: proc(t: ^testing.T) {
    Shared :: struct { items: [1000]int, partial: [LANES_MAX]int, total: [LANES_MAX]int }
    shared: ^Shared = new(Shared)
    defer free(shared)
    for i in 0 ..< len(shared.items) { shared.items[i] = i + 1 }
    Run(7, proc(lane: ^Lane, user: rawptr) {
        shared: ^Shared = (^Shared)(user)
        range: Range = LaneRange(lane, len(shared.items))
        sum: int = 0
        for i in range.start ..< range.end { sum += shared.items[i] }
        shared.partial[lane.index] = sum
        LaneSync(lane)
        total: int = 0
        if lane.index == 0 {
            for i in 0 ..< LaneCount(lane) { total += shared.partial[i] }
        }
        LaneBroadcast(lane, &total, 0)
        shared.total[lane.index] = total
    }, shared)
    for i in 0 ..< 7 { testing.expectf(t, shared.total[i] == 500500, "lane %d saw %d", i, shared.total[i]) }
}

@(test)
test_ranges_cover_everything_once :: proc(t: ^testing.T) {
    group: Group = {count = 6}
    for count in ([?]int{0, 1, 5, 6, 7, 100, 1001}) {
        covered: int = 0
        previous_end: int = 0
        for index in 0 ..< 6 {
            lane: Lane = {index = index, group = &group}
            range: Range = LaneRange(&lane, count)
            testing.expect_value(t, range.start, previous_end)
            covered += range.end - range.start
            previous_end = range.end
        }
        testing.expect_value(t, covered, count)
    }
}

@(test)
test_device_many_syncs_and_one_lane :: proc(t: ^testing.T) {
    Shared :: struct { stages: [8]int }
    shared: Shared
    Run(4, proc(lane: ^Lane, user: rawptr) {
        shared: ^Shared = (^Shared)(user)
        for stage in 0 ..< 8 {
            if lane.index == stage % 4 { shared.stages[stage] = stage + 1 }
            LaneSync(lane)
        }
    }, &shared)
    for stage in 0 ..< 8 { testing.expect_value(t, shared.stages[stage], stage + 1) }
    // a group of one lane is the caller alone
    ran: int
    Run(1, proc(lane: ^Lane, user: rawptr) {
        (^int)(user)^ += 1
        LaneSync(lane)
        LaneRange(lane, 10)
    }, &ran)
    testing.expect_value(t, ran, 1)
}

@(test)
test_device_a_pool_runs_many_times_on_the_same_threads :: proc(t: ^testing.T) {
    pool: ^Pool = new(Pool)
    defer free(pool)
    if !testing.expect(t, PoolInit(pool, 5)) { return }
    defer PoolFinit(pool)
    Shared :: struct { items: [1000]int, ids: [LANES_MAX]u64 }
    shared: ^Shared = new(Shared)
    defer free(shared)
    first_ids: [LANES_MAX]u64
    for round in 0 ..< 50 {
        // a run of fewer lanes than the pool has leaves the other workers asleep
        count: int = 5 if round % 3 != 2 else 2
        shared.items = {}
        PoolRun(pool, count, proc(lane: ^Lane, user: rawptr) {
            shared: ^Shared = (^Shared)(user)
            range: Range = LaneRange(lane, len(shared.items))
            for i in range.start ..< range.end { shared.items[i] += 1 }
            shared.ids[lane.index] = u64(sync.current_thread_id())
            LaneSync(lane)
            total: int = 0
            if lane.index == 0 { total = 7 }
            LaneBroadcast(lane, &total, 0)
            assert(total == 7)
        }, shared)
        for i in 0 ..< len(shared.items) {
            if shared.items[i] != 1 {
                testing.expectf(t, false, "round %d: item %d was visited %d times", round, i, shared.items[i])
                return
            }
        }
        if round == 0 { first_ids = shared.ids }
        for lane in 0 ..< count {
            testing.expectf(t, shared.ids[lane] == first_ids[lane], "round %d: lane %d ran on another thread than in round 0", round, lane)
        }
    }
}

@(test)
test_device_a_pool_of_one_is_the_caller_alone :: proc(t: ^testing.T) {
    pool: ^Pool = new(Pool)
    defer free(pool)
    testing.expect(t, PoolInit(pool, 1))
    defer PoolFinit(pool)
    ran: int
    PoolRun(pool, 1, proc(lane: ^Lane, user: rawptr) { (^int)(user)^ += 1 }, &ran)
    PoolRun(pool, 1, proc(lane: ^Lane, user: rawptr) { (^int)(user)^ += 1 }, &ran)
    testing.expect_value(t, ran, 2)
}
