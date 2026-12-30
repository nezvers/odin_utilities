package demo_raylib

import kit_raylib "../../demo_kit/glue_raylib"
import demo_common "../demo_common"

main :: proc() {
	splatsInstall()
	sceneInstall()
	kit_raylib.Run("gaussian_splats", demo_common.demos[:])
}
