package demo_raylib

import kit_raylib "../../demo_kit/glue_raylib"
import demo_common "../demo_common"
import noise_raylib "../glue_raylib"

// `odin run demo_raylib`. `-define:DEMO_TEST=true` plays the scripts of the demos with simulated input and exits with 1 on a failure.
main :: proc() {
	demo_common.GpuRender = noise_raylib.NoiseGpuRenderFloatSource
	demo_common.GpuFlavor = .FLOAT_TARGET
	kit_raylib.Run("noise", demo_common.demos[:])
}
