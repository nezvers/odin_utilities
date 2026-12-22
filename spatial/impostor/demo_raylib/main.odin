package demo_raylib

import kit_raylib "../../../demo_kit/glue_raylib"
import demo_common "../demo_common"

main :: proc() {
	cardsInstall()
	kit_raylib.Run("impostor", demo_common.demos[:])
}
