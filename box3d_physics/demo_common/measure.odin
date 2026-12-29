package demo_common

// The cost of the GPU scene's drawing, per render setting: `-define:B3_MEASURE="Large Pyramid"` (a sample name) with `-define:DEMO_TEST=true
// -define:DEMO_VSYNC=false -o:speed` plays this script instead of the tests: the sample runs MEASURE_WARM frames, is paused (every case then
// draws the same scene), and every frame times the drawer's render between two GPU waits (`SceneDrawer.wait`: whatever was queued before is
// not counted, and the GPU work of the render is). The cases take turns in blocks of MEASURE_BLOCK frames, MEASURE_ROUNDS rounds, so a clock
// or temperature drift touches all of them alike; the first MEASURE_SETTLE frames of a block are not recorded (a new setting may make
// targets). The report is the median of each case and its difference to the first. CPU work of the render (instance upload) is in it too.

import "core:fmt"
import "core:slice"
import "core:time"
import b3_odin ".."
import rlight "../../rendering/lighting"
import kit "../../demo_kit"

B3_MEASURE :: #config(B3_MEASURE, "")

@(private)
MEASURE_WARM :: 120
@(private)
MEASURE_BLOCK :: 30
@(private)
MEASURE_SETTLE :: 5
@(private)
MEASURE_ROUNDS :: 4

@(private)
MeasureCase :: struct {
    name:    string,
    ao:      bool,
    quality: rlight.GtaoQuality,
    resolution: b3_odin.GpuAoResolution,
    float_target: bool,     // false: tone mapped per fragment, no float target (what the target and its pass cost)
    msaa:    bool,          // false: a single sample float target with blended silhouettes (what the 4 samples and the resolve cost)
    msaa_prepass: bool,     // false: no depth only pass into the multisampled target first (what it saves on the shading)
}

@(private)
MEASURE_CASES :: [?]MeasureCase{
    {"AO off", false, .High, .FULL, true, true, true}, {"AO Medium", true, .Medium, .FULL, true, true, true}, {"AO High", true, .High, .FULL, true, true, true},
    {"AO Ultra", true, .Ultra, .FULL, true, true, true}, {"AO Medium half", true, .Medium, .HALF, true, true, true}, {"AO High half", true, .High, .HALF, true, true, true},
    {"AO off, no MSAA", false, .High, .FULL, true, false, true}, {"AO High, no MSAA", true, .High, .FULL, true, false, true},
    {"AO off, no float target", false, .High, .FULL, false, false, true}, {"AO High, no float target", true, .High, .FULL, false, false, true},
    {"AO off, no MSAA prepass", false, .High, .FULL, true, true, false}, {"AO High, no MSAA prepass", true, .High, .FULL, true, true, false},
}

@(private)
measure_host: ^b3_odin.SampleHost   // set by the samples demo when its drawer started and can wait
@(private)
measure_cursor: int                 // the block that runs next, round after round
@(private)
measure_case: int = -1              // the case being recorded, -1 between blocks
@(private)
measure_start: time.Tick
@(private)
measure_times: [len(MEASURE_CASES)][MEASURE_ROUNDS * MEASURE_BLOCK]f64
@(private)
measure_counts: [len(MEASURE_CASES)]int
@(private)
measure_size: [2]int

// Writes the measuring script into `steps` and answers how many steps it has
@(private)
measureScript :: proc(steps: []kit.Step) -> int {
    count: int
    add :: proc(steps: []kit.Step, count: ^int, step: kit.Step) {
        steps[count^] = step
        count^ += 1
    }
    add(steps, &count, kit.Check(proc(ctx: ^kit.Context) -> bool {
        if measure_host == nil { return false }
        for index in 0 ..< b3_odin.SampleCount() {
            if b3_odin.GetSample(index).name == B3_MEASURE {
                b3_odin.HostSelect(measure_host, index)
                return true
            }
        }
        return false
    }, "the GPU drawer started, can wait for the GPU, and the sample to measure exists"))
    add(steps, &count, kit.Wait(MEASURE_WARM))
    add(steps, &count, kit.Check(proc(ctx: ^kit.Context) -> bool {
        measure_host.ctx.pause = true
        // the warm frames ran with the default resolution, AUTO: what it chose on this machine
        a: rlight.GtaoAuto = b3_odin.gpu_ao_auto
        fmt.printfln("[MEASURE] AO resolution auto: %s (full resolution passes %.3f ms, budget %.1f)", "half" if rlight.GtaoAutoHalf(a) else "full" if a.decided else "not decided", rlight.GtaoAutoMedian(a), rlight.GTAO_AUTO_BUDGET_MS)
        return true
    }, "the sample is paused: every case draws the same scene"))
    for _ in 0 ..< MEASURE_ROUNDS * len(MEASURE_CASES) {
        add(steps, &count, kit.Check(proc(ctx: ^kit.Context) -> bool {
            cases: [len(MEASURE_CASES)]MeasureCase = MEASURE_CASES
            c: MeasureCase = cases[measure_cursor % len(cases)]
            b3_odin.gpu_render.ao = c.ao
            b3_odin.gpu_render.ao_quality = c.quality
            b3_odin.gpu_render.ao_resolution = c.resolution
            b3_odin.gpu_render.float_target = c.float_target
            b3_odin.gpu_render.msaa = c.msaa
            b3_odin.gpu_render.msaa_prepass = c.msaa_prepass
            return true
        }, "the next case is set"))
        add(steps, &count, kit.Wait(MEASURE_SETTLE))
        add(steps, &count, kit.Check(proc(ctx: ^kit.Context) -> bool {
            measure_case = measure_cursor % len(MEASURE_CASES)
            return true
        }, "its frames are recorded"))
        add(steps, &count, kit.Wait(MEASURE_BLOCK))
        add(steps, &count, kit.Check(proc(ctx: ^kit.Context) -> bool {
            measure_case = -1
            measure_cursor += 1
            return true
        }, "the block ends"))
    }
    add(steps, &count, kit.Check(proc(ctx: ^kit.Context) -> bool {
        measureReport()
        b3_odin.gpu_render = b3_odin.GPU_RENDER_DEFAULT
        return true
    }, "the medians are printed"))
    return count
}

@(private)
measureBegin :: proc() {
    if measure_case < 0 { return }
    scene_drawer.wait()
    measure_start = time.tick_now()
}

@(private)
measureEnd :: proc(width, height: int) {
    if measure_case < 0 { return }
    scene_drawer.wait()
    n: int = measure_counts[measure_case]
    if n >= len(measure_times[measure_case]) { return }
    measure_times[measure_case][n] = time.duration_milliseconds(time.tick_since(measure_start))
    measure_counts[measure_case] = n + 1
    measure_size = {width, height}
}

@(private)
measureReport :: proc() {
    cases: [len(MEASURE_CASES)]MeasureCase = MEASURE_CASES
    fmt.printfln("[MEASURE] %s, %s, %d x %d, median of %d frames per case (ms per render, GPU included)", B3_MEASURE, scene_drawer.name, measure_size.x, measure_size.y, MEASURE_ROUNDS * (MEASURE_BLOCK))
    first: f64
    for c, i in cases {
        times: []f64 = measure_times[i][:measure_counts[i]]
        if len(times) == 0 { continue }
        slice.sort(times)
        median: f64 = times[len(times) / 2]
        if i == 0 { first = median }
        fmt.printfln("[MEASURE]   %-24s %7.3f   (+%.3f; fastest %.3f, slowest %.3f)", c.name, median, median - first, times[0], times[len(times) - 1])
    }
}
