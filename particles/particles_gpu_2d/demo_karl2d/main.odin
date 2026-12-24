package demo_karl2d

import "../../../karl2d"
import kit_karl2d "../../../demo_kit/glue_karl2d"
import demo_common "../demo_common"

main :: proc() {
	particlesInstall()
	// depth_test: the 3D layer, which the glue draws through, shares the depth buffer of Karl2D
	kit_karl2d.Run("particles_gpu_2d", demo_common.demos[:], options = karl2d.Init_Options{window_mode = .Windowed_Resizable, depth_test = true})
}
