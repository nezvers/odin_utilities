package demo_raylib

import kit_raylib "../../demo_kit/glue_raylib"
import demo_common "../demo_common"

main :: proc() {
	sceneInstall()
	kit_raylib.Run("box3d_physics", demo_common.demos[:])
}
