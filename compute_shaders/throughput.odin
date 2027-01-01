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
