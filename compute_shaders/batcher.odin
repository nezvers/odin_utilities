#+build !js
package compute

// The batcher: many small jobs, one submission. A job costs the CPU about 70 microseconds through a submit of its own (`docs/DESIGN.md`), and
// most of what is left is the driver's 80 microseconds from a submit to done, so jobs are collected into one graph and one copy out, and
// `in_flight` such batches are on the GPU at once. Nothing waits for a fixed count: a batch goes at once when the GPU has a free slot and
// nothing in flight (an idle GPU is never kept waiting), else when it is full or its first job has waited `budget`. So a lone job pays no
// batching latency, and under load the batches grow by themselves while the earlier ones run.
// Every job gives `result_bytes` of one buffer; the results of a batch come back in one slot, job i of it at `i * result_bytes`.

import "core:time"

BATCH_JOBS_MAX :: 64

Batch :: struct {
    first: int, // id of its first job
    count: int,
}

Batcher :: struct {
    ring:         ^Ring, // slots of at least `max_jobs * result_bytes`
    graph:        Graph, // the steps of the jobs collected so far
    sources:      [BATCH_JOBS_MAX]Buffer,
    count:        int,   // jobs collected, not yet submitted
    max_jobs:     int,
    result_bytes: u64,
    budget:       time.Duration,
    in_flight:    int,
    first_tick:   time.Tick, // when the oldest collected job was added
    next_job:     int,       // id of the next job
    batches:      [IN_FLIGHT_MAX]Batch, // by ring slot
}

// `steps` is the storage of the collected graph (the steps of `max_jobs` jobs).
BatcherInit :: proc(b: ^Batcher, ring: ^Ring, steps: []Step, result_bytes: u64, max_jobs: int, budget_ms: f64, in_flight: int = 2) {
    assert(max_jobs >= 1 && max_jobs <= BATCH_JOBS_MAX && in_flight >= 1 && in_flight <= len(ring.slots) && in_flight <= IN_FLIGHT_MAX)
    assert(result_bytes * u64(max_jobs) <= ring.size, "a ring slot holds the results of a whole batch")
    b^ = {ring = ring, max_jobs = max_jobs, result_bytes = result_bytes, budget = time.Duration(budget_ms * 1e6), in_flight = in_flight}
    GraphInit(&b.graph, steps)
}

// Adds a job: the steps of `g`, then `result_bytes` of `source` are its result. Returns its id (counting from 0 for the batcher's life), or
// false when the batch is full (call `BatcherPump`, and `BatcherPoll` when that does not take it): the caller keeps the job and tries again.
BatcherAdd :: proc(b: ^Batcher, g: Graph, source: Buffer) -> (job: int, ok: bool) {
    if b.count == b.max_jobs || g.count > len(b.graph.steps) - b.graph.count { return -1, false }
    assert(source.size >= b.result_bytes)
    for s in g.steps[:g.count] { GraphAdd(&b.graph, s) }
    if b.count == 0 { b.first_tick = time.tick_now() }
    b.sources[b.count] = source
    b.count += 1
    job = b.next_job
    b.next_job += 1
    return job, true
}

// Submits the collected jobs when the rule above says so. Call it every time round the caller's loop.
BatcherPump :: proc(b: ^Batcher) -> (submitted: bool) {
    if b.count == 0 || b.ring.in_use >= b.in_flight { return false }
    if b.ring.in_use != 0 && b.count < b.max_jobs && time.tick_since(b.first_tick) < b.budget { return false }
    slot, ok := RingSubmitMany(b.ring, b.graph, b.sources[:b.count], b.result_bytes)
    assert(ok)
    b.batches[slot] = {first = b.next_job - b.count, count = b.count}
    GraphClear(&b.graph)
    b.count = 0
    return true
}

// The oldest batch that has come back, with its results (`batch.count` of `result_bytes`, valid until `BatcherRelease`). With `wait` it blocks
// on the batch in flight, which also holds back a batch that reached its budget meanwhile: poll without `wait` in a loop that pumps.
BatcherPoll :: proc(b: ^Batcher, wait: bool) -> (slot: int, batch: Batch, data: []byte, ok: bool) {
    slot, ok = RingPoll(b.ring, wait)
    if !ok { return }
    return slot, b.batches[slot], RingData(b.ring, slot), true
}

BatcherRelease :: proc(b: ^Batcher, slot: int) {
    RingRelease(b.ring, slot)
}
