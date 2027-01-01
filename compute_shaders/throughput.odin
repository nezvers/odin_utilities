#+build !js
package compute

// The throughput mode: a stream of jobs with up to `in_flight` of them submitted at once, so the CPU encodes and submits the next one and reads
// the last result back while the GPU runs the current one. With one in flight a job is submit, run, read back, and the GPU idles in between;
// with more the GPU always has the next job queued. Each job is the same graph and copies `bytes` of `source` into a ring slot.

import "core:time"

IN_FLIGHT_MAX :: 16

ThroughputResult :: struct {
    jobs:        int,
    total_ms:    f64,
    jobs_per_s:  f64,
    latency:     Stats, // milliseconds from the submit of a job to its result in memory
}

// `latencies` (caller storage, `jobs` long) gets the latency of each job. The ring needs `in_flight` slots of at least `bytes`.
ThroughputRun :: proc(ring: ^Ring, g: Graph, source: Buffer, bytes: u64, jobs: int, in_flight: int, latencies: []f64) -> (result: ThroughputResult) {
    assert(in_flight >= 1 && in_flight <= IN_FLIGHT_MAX && in_flight <= len(ring.slots) && len(latencies) >= jobs && jobs > 0)
    starts: [IN_FLIGHT_MAX]time.Tick
    submitted, done: int
    begin := time.tick_now()
    for done < jobs {
        for submitted < jobs && ring.in_use < in_flight {
            slot, ok := RingSubmit(ring, g, source, bytes)
            assert(ok)
            starts[slot] = time.tick_now()
            submitted += 1
        }
        slot, ready := RingPoll(ring, true)
        assert(ready)
        latencies[done] = f64(time.tick_since(starts[slot])) / 1e6
        RingRelease(ring, slot)
        done += 1
    }
    result.jobs = jobs
    result.total_ms = f64(time.tick_since(begin)) / 1e6
    result.jobs_per_s = f64(jobs) / (result.total_ms / 1000)
    result.latency = StatsOf(latencies[:jobs])
    return
}

// The throughput test through a `Batcher`: `jobs` jobs of `g` (result `source`), at most `outstanding` added and not yet back at a time (the
// caller's own concurrency: a game's systems, audio blocks, requests). Latency is from the add to the batch's result in memory.
BatcherRun :: proc(b: ^Batcher, g: Graph, source: Buffer, jobs: int, outstanding: int, latencies: []f64) -> (result: ThroughputResult) {
    STARTS :: BATCH_JOBS_MAX * (IN_FLIGHT_MAX + 1)
    assert(outstanding >= 1 && outstanding <= STARTS && len(latencies) >= jobs && jobs > 0 && b.count == 0 && b.ring.in_use == 0)
    starts: [STARTS]time.Tick
    base := b.next_job
    added, done: int
    begin := time.tick_now()
    progress := begin
    for done < jobs {
        for added < jobs && added - done < outstanding {
            job, ok := BatcherAdd(b, g, source)
            if !ok { break }
            starts[(job - base) % STARTS] = time.tick_now()
            added += 1
        }
        BatcherPump(b)
        slot, batch, _, ready := BatcherPoll(b, false)
        if !ready {
            // The polling above never blocks, so the limit of `RingPoll` does not cover this loop.
            assert(time.tick_since(progress) < RING_WAIT_LIMIT, "no batch came back within the wait limit")
            continue
        }
        progress = time.tick_now()
        now := time.tick_now()
        for j in batch.first ..< batch.first + batch.count {
            latencies[j - base] = f64(time.tick_diff(starts[(j - base) % STARTS], now)) / 1e6
        }
        BatcherRelease(b, slot)
        done += batch.count
    }
    result.jobs = jobs
    result.total_ms = f64(time.tick_since(begin)) / 1e6
    result.jobs_per_s = f64(jobs) / (result.total_ms / 1000)
    result.latency = StatsOf(latencies[:jobs])
    return
}
