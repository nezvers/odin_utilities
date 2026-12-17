package demo_karl2d

import kit_karl2d "../../demo_kit/glue_karl2d"
import demo_common "../demo_common"
import noise_karl2d "../glue_karl2d"

// `odin run demo_karl2d`, the same demos as demo_raylib. `-define:DEMO_TEST=true` plays their scripts.
main :: proc() {
	demo_common.GpuDraw = noise_karl2d.NoiseGpuDraw
	demo_common.GpuFlavor = .IMAGE_KARL2D
	kit_karl2d.Run("noise", demo_common.demos[:])
}
