package demo_raylib

import kit_raylib "../../../demo_kit/glue_raylib"
import demo_common "../demo_common"

main :: proc() {
	particlesInstall()
	sceneInstall()
	kit_raylib.Run("particles_gpu_3d", demo_common.demos[:])
}
