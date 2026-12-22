package demo_karl2d

import "../../karl2d"
import kit_karl2d "../../demo_kit/glue_karl2d"
import demo_common "../demo_common"

// `odin run demo_karl2d`. The GPU renderer of the viewer needs the CUSTOM Karl2D fork (its 3D layer), see gpu.odin and `rendering/glue_karl2d`.
// `-define:DEMO_TEST=true` plays the script of the demo with simulated input and exits with 1 on a failure.
main :: proc() {
    gpuInstall()
    // depth_test: the 3D layer shares the depth buffer of Karl2D
    kit_karl2d.Run("meshoptimizer", demo_common.demos[:], options = karl2d.Init_Options{window_mode = .Windowed_Resizable, depth_test = true})
}
