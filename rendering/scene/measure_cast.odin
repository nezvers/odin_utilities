package render_scene

// The cost of casting shadows for a hook that draws its own things (particles, splats): two cases, casting off and on, in turns of blocks, the
// way `Measure` does it for the drawer's settings. The caller waits for the GPU, takes the clock, renders, waits again, and calls
// `CastMeasureEnd`; the first CAST_SETTLE frames of a block are not timed. The report is the median of each case and the difference.

import "core:fmt"
import "core:slice"
import "core:time"

CAST_WARM :: 60
CAST_BLOCK :: 30
CAST_SETTLE :: 5
CAST_ROUNDS :: 4
CAST_FRAMES :: CAST_ROUNDS * 2 * (CAST_SETTLE + CAST_BLOCK)

CastMeasure :: struct {
    frame:  int,
    timing: int,           // the case being timed (0 off, 1 on), -1 when the frame is not timed
    start:  time.Tick,
    times:  [2][CAST_ROUNDS * CAST_BLOCK]f64,
    counts: [2]int,
}

// Before the render of a frame: sets `casting` for the case whose turn it is, answers whether the frame is timed
CastMeasureBegin :: proc(m: ^CastMeasure, casting: ^bool) -> (timed: bool) {
    m.timing = -1
    if m.frame >= CAST_FRAMES { return false }
    block: int = m.frame / (CAST_SETTLE + CAST_BLOCK)
    in_block: int = m.frame % (CAST_SETTLE + CAST_BLOCK)
    m.frame += 1
    casting^ = block % 2 == 1
    if in_block < CAST_SETTLE { return false }
    m.timing = block % 2
    return true
}

CastMeasureEnd :: proc(m: ^CastMeasure) {
    if m.timing < 0 { return }
    n: int = m.counts[m.timing]
    if n >= len(m.times[m.timing]) { return }
    m.times[m.timing][n] = time.duration_milliseconds(time.tick_since(m.start))
    m.counts[m.timing] = n + 1
}

CastMeasureDone :: proc(m: ^CastMeasure) -> bool {
    return m.counts[0] == CAST_ROUNDS * CAST_BLOCK && m.counts[1] == CAST_ROUNDS * CAST_BLOCK
}

CastMeasureReport :: proc(m: ^CastMeasure, what, drawer: string, size: [2]int, off_label: string = "casting off", on_label: string = "casting on") {
    medians: [2]f64
    for i in 0 ..< 2 {
        times: []f64 = m.times[i][:m.counts[i]]
        if len(times) == 0 { continue }
        slice.sort(times)
        medians[i] = times[len(times) / 2]
    }
    fmt.printfln("[MEASURE] %s, %s, %d x %d, median of %d frames per case (ms per render, GPU included)", what, drawer, size.x, size.y, CAST_ROUNDS * CAST_BLOCK)
    fmt.printfln("[MEASURE]   %-24s %7.3f", off_label, medians[0])
    fmt.printfln("[MEASURE]   %-24s %7.3f   (%+.3f)", on_label, medians[1], medians[1] - medians[0])
}
