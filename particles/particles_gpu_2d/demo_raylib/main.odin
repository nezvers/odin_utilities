package demo_raylib

import kit_raylib "../../../demo_kit/glue_raylib"
import demo_common "../demo_common"

main :: proc() {
	particlesInstall()
	kit_raylib.Run("particles_gpu_2d", demo_common.demos[:])
}
