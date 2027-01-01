#+build !js
package compute

// The real time mode: a job every `period_ms` (an audio block), one block in flight, the result read back on the ring. A block's latency
// runs from the moment it was due (not from when the program got to it, so a late start counts) to the moment its result is in
// memory; over `deadline_ms` it is a miss. Misses are counted and reported, never hidden. `warm` is an optional graph that is
// submitted every `warm_ms` while waiting for the next block, which keeps the GPU's clocks up (a first block after an idle
// took 0.7 to 1.4 ms on the measured PC and Steam Deck against 0.05 to 0.1 ms warm: `docs/DESIGN.md`).

import "core:time"

RealtimeConfig :: struct {
    period_ms:   f64,
    deadline_ms: f64, // usually the period: the block must be back before the next one is due
    blocks:      int,
    warm_ms:     f64, // 0: no keep warm work
}

RealtimeResult :: struct {
    latency:    Stats, // milliseconds from due to result, over the blocks run
    misses:     int,
    first_miss: int,   // index of the first block that missed, -1 when none
}

// Runs `cfg.blocks` blocks of `g`; `latencies` (caller storage, `cfg.blocks` long) gets each block's latency. The ring needs one slot
// of `bytes`. `warm` may be empty (count 0) when `cfg.warm_ms` is 0.
RealtimeRun :: proc(d: ^Device, ring: ^Ring, g: Graph, source: Buffer, bytes: u64, warm: Graph, cfg: RealtimeConfig, latencies: []f64) -> (result: RealtimeResult) {
    assert(len(latencies) >= cfg.blocks && cfg.blocks > 0 && cfg.period_ms > 0)
    result.first_miss = -1
    period := time.Duration(cfg.period_ms * f64(time.Millisecond))
    warm_every := time.Duration(cfg.warm_ms * f64(time.Millisecond))
    begin := time.tick_now()
    next_warm: time.Duration
    for block in 0 ..< cfg.blocks {
        due := time.Duration(block) * period
        // Wait for the block's time; the warm graph keeps the GPU busy meanwhile.
        for {
            now := time.tick_diff(begin, time.tick_now())
            if now >= due { break }
            if warm_every > 0 && warm.count > 0 && now >= next_warm {
                GraphSubmit(d, warm)
                next_warm = now + warm_every
            }
            remaining := due - now
            time.accurate_sleep(min(remaining, warm_every > 0 ? warm_every / 2 : remaining))
        }
        _, submitted := RingSubmit(ring, g, source, bytes)
        assert(submitted, "one block in flight: the ring has a free slot")
        slot, ready := RingPoll(ring, true)
        assert(ready)
        latency := f64(time.tick_diff(begin, time.tick_now()) - due) / 1e6
        RingRelease(ring, slot)
        latencies[block] = latency
        if latency > cfg.deadline_ms {
            result.misses += 1
            if result.first_miss < 0 { result.first_miss = block }
        }
    }
    result.latency = StatsOf(latencies[:cfg.blocks])
    return
}
