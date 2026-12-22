package demo_karl2d

import "../../karl2d"
import kit_karl2d "../../demo_kit/glue_karl2d"
import demo_common "../demo_common"

// `odin run demo_karl2d`.
// `-define:DEMO_TEST=true` plays the script of the demo with simulated input and exits with 1 on a failure.
main :: proc() {
    kit_karl2d.Run("meshoptimizer", demo_common.demos[:], options = karl2d.Init_Options{window_mode = .Windowed_Resizable})
}
