package demo_karl2d

import "../../karl2d"
import kit_karl2d "../../demo_kit/glue_karl2d"
import demo_common "../demo_common"

main :: proc() {
	sceneInstall()
	// depth_test: the 3D layer of the GPU drawer shares the depth buffer of Karl2D (without it r3d_init fails and the samples fall back to
	// the software list)
	kit_karl2d.Run("box3d_physics", demo_common.demos[:], options = karl2d.Init_Options{window_mode = .Windowed_Resizable, depth_test = true})
}
