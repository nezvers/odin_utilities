package demo_common

// The cost of the GPU scene's drawing on a Box3D sample, per render setting: `-define:B3_MEASURE="Large Pyramid"` (a sample name) with
// `-define:DEMO_TEST=true -define:DEMO_VSYNC=false -o:speed` plays this script instead of the tests. The measure itself (the cases, the blocks
// and rounds, the medians) is rendering's (`rendering/scene/measure.odin`, which rendering's Scene demo plays on its own scene with
// `-define:R_MEASURE=true`); here the sample runs rscene.MEASURE_WARM frames and is paused, so every case draws the same scene.

import "core:time"
import b3_odin ".."
import rscene "../../rendering/scene"
import kit "../../demo_kit"

B3_MEASURE :: #config(B3_MEASURE, "")

@(private)
measure_host: ^b3_odin.SampleHost   // set by the samples demo when its drawer started and can wait
@(private)
measure: rscene.Measure
@(private)
measuring: bool

// Writes the measuring script into `steps` and answers how many steps it has
@(private)
measureScript :: proc(steps: []kit.Step) -> int {
    script: []kit.Step = {
        kit.Check(proc(ctx: ^kit.Context) -> bool {
            if measure_host == nil { return false }
            for index in 0 ..< b3_odin.SampleCount() {
                if b3_odin.GetSample(index).name == B3_MEASURE {
                    b3_odin.HostSelect(measure_host, index)
                    return true
                }
            }
            return false
        }, "the GPU drawer started, can wait for the GPU, and the sample to measure exists"),
        kit.Wait(rscene.MEASURE_WARM),
        kit.Check(proc(ctx: ^kit.Context) -> bool {
            measure_host.ctx.pause = true
            // the warm frames ran with the default resolution, AUTO: what it chose on this machine
            rscene.MeasureReportAuto(b3_odin.gpu_ao_auto)
            measuring = true
            return true
        }, "the sample is paused: every case draws the same scene"),
        kit.Wait(rscene.MEASURE_FRAMES + 2),
        kit.Check(proc(ctx: ^kit.Context) -> bool {
            rscene.MeasureReport(&measure, B3_MEASURE, scene_drawer.name)
            measuring = false
            b3_odin.gpu_render = b3_odin.GPU_RENDER_DEFAULT
            return rscene.MeasureDone(&measure)
        }, "every case was timed and the medians are printed"),
    }
    return copy(steps, script)
}

// Before the render: the settings of the case whose turn it is, and the clock after a GPU wait when the frame is timed
@(private)
measureBegin :: proc() {
    if !measuring || !rscene.MeasureBegin(&measure, &b3_odin.gpu_render.scene) { return }
    scene_drawer.wait()
    measure.start = time.tick_now()
}

@(private)
measureEnd :: proc(width, height: int) {
    if !measuring || measure.timing < 0 { return }
    scene_drawer.wait()
    rscene.MeasureEnd(&measure, width, height)
}
