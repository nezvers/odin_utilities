package render_scene

// The cost of a drawer's render per setting, frame by frame: every frame `MeasureBegin` sets the settings of the case whose turn it is and
// answers whether the frame is timed; the caller waits for the GPU, takes the clock (`measure.start`), renders, waits again and calls
// `MeasureEnd` (whatever was queued before is not counted, and the GPU work of the render is). The cases take turns in blocks of
// MEASURE_BLOCK frames, MEASURE_ROUNDS rounds, so a clock or temperature drift touches all of them alike; the first MEASURE_SETTLE frames of a
// block are not timed (a new setting may make targets). The report is the median of each case and its difference to the first. CPU work of
// the render (instance upload) is in it too. The scene should stay the same while it runs (box3d pauses its sample).

import "core:fmt"
import "core:slice"
import "core:time"
import rlight "../lighting"

MEASURE_WARM :: 120         // frames a caller lets pass before it starts (the AO resolution AUTO decides in them)
MEASURE_BLOCK :: 30
MEASURE_SETTLE :: 5
MEASURE_ROUNDS :: 4

MeasureCase :: struct {
    name:         string,
    ao:           bool,
    quality:      rlight.GtaoQuality,
    resolution:   AoResolution,
    float_target: bool,     // false: tone mapped per fragment, no float target (what the target and its pass cost)
    msaa:         bool,     // false: a single sample float target with blended silhouettes (what the 4 samples and the resolve cost)
    msaa_prepass: bool,     // false: no depth only pass into the multisampled target first (what it saves on the shading)
}

MEASURE_CASES :: [?]MeasureCase{
    {"AO off", false, .High, .FULL, true, true, true}, {"AO Medium", true, .Medium, .FULL, true, true, true}, {"AO High", true, .High, .FULL, true, true, true},
    {"AO Ultra", true, .Ultra, .FULL, true, true, true}, {"AO Medium half", true, .Medium, .HALF, true, true, true}, {"AO High half", true, .High, .HALF, true, true, true},
    {"AO off, no MSAA", false, .High, .FULL, true, false, true}, {"AO High, no MSAA", true, .High, .FULL, true, false, true},
    {"AO off, no float target", false, .High, .FULL, false, false, true}, {"AO High, no float target", true, .High, .FULL, false, false, true},
    {"AO off, no MSAA prepass", false, .High, .FULL, true, true, false}, {"AO High, no MSAA prepass", true, .High, .FULL, true, true, false},
}

MEASURE_CASE_COUNT :: len(MEASURE_CASES)
// the frames from the first `MeasureBegin` until `MeasureDone`
MEASURE_FRAMES :: MEASURE_ROUNDS * MEASURE_CASE_COUNT * (MEASURE_SETTLE + MEASURE_BLOCK)

Measure :: struct {
    frame:  int,                // frames begun
    timing: int,                // the case of the frame being timed, -1 when it is not
    start:  time.Tick,          // the caller's clock after its first GPU wait
    times:  [MEASURE_CASE_COUNT][MEASURE_ROUNDS * MEASURE_BLOCK]f64,
    counts: [MEASURE_CASE_COUNT]int,
    size:   [2]int,             // the size of the timed renders
}

// Before the render of a frame: sets `settings` to the case whose turn it is and answers whether this frame is timed
MeasureBegin :: proc(m: ^Measure, settings: ^Settings) -> (timed: bool) {
    m.timing = -1
    if m.frame >= MEASURE_FRAMES { return false }
    block: int = m.frame / (MEASURE_SETTLE + MEASURE_BLOCK)
    in_block: int = m.frame % (MEASURE_SETTLE + MEASURE_BLOCK)
    cases: [MEASURE_CASE_COUNT]MeasureCase = MEASURE_CASES
    index: int = block % MEASURE_CASE_COUNT
    c: MeasureCase = cases[index]
    settings.ao = c.ao
    settings.ao_quality = c.quality
    settings.ao_resolution = c.resolution
    settings.float_target = c.float_target
    settings.msaa = c.msaa
    settings.msaa_prepass = c.msaa_prepass
    m.frame += 1
    if in_block >= MEASURE_SETTLE { m.timing = index }
    return m.timing >= 0
}

// After the render of a timed frame and the caller's second GPU wait: records the time since `m.start`
MeasureEnd :: proc(m: ^Measure, width, height: int) {
    MeasureAdd(m, time.duration_milliseconds(time.tick_since(m.start)), width, height)
}

// Records `ms` for the frame `MeasureBegin` timed
MeasureAdd :: proc(m: ^Measure, ms: f64, width, height: int) {
    if m.timing < 0 { return }
    n: int = m.counts[m.timing]
    if n >= len(m.times[m.timing]) { return }
    m.times[m.timing][n] = ms
    m.counts[m.timing] = n + 1
    m.size = {width, height}
}

MeasureDone :: proc(m: ^Measure) -> bool {
    return m.frame >= MEASURE_FRAMES
}

// The median of each case (sorts the recorded times), 0 for a case without times
MeasureMedians :: proc(m: ^Measure) -> (medians: [MEASURE_CASE_COUNT]f64) {
    for i in 0 ..< MEASURE_CASE_COUNT {
        times: []f64 = m.times[i][:m.counts[i]]
        if len(times) == 0 { continue }
        slice.sort(times)
        medians[i] = times[len(times) / 2]
    }
    return
}

// Prints the medians as `[MEASURE]` lines: `what` is the scene, `drawer` the framework
MeasureReport :: proc(m: ^Measure, what, drawer: string) {
    medians: [MEASURE_CASE_COUNT]f64 = MeasureMedians(m)
    cases: [MEASURE_CASE_COUNT]MeasureCase = MEASURE_CASES
    fmt.printfln("[MEASURE] %s, %s, %d x %d, median of %d frames per case (ms per render, GPU included)", what, drawer, m.size.x, m.size.y, MEASURE_ROUNDS * MEASURE_BLOCK)
    for c, i in cases {
        times: []f64 = m.times[i][:m.counts[i]]
        if len(times) == 0 { continue }
        fmt.printfln("[MEASURE]   %-24s %7.3f   (%+.3f; fastest %.3f, slowest %.3f)", c.name, medians[i], medians[i] - medians[0], times[0], times[len(times) - 1])
    }
}

// What the AO resolution AUTO chose in the warm frames, as a `[MEASURE]` line
MeasureReportAuto :: proc(auto: rlight.GtaoAuto) {
    fmt.printfln("[MEASURE] AO resolution auto: %s (full resolution passes %.3f ms, budget %.1f)", "half" if rlight.GtaoAutoHalf(auto) else "full" if auto.decided else "not decided", rlight.GtaoAutoMedian(auto), rlight.GTAO_AUTO_BUDGET_MS)
}
