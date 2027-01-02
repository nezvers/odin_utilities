package demo_raylib

import kit_raylib "../../demo_kit/glue_raylib"
import demo_common "../demo_common"

// `odin run immediate_ui/demo_raylib`. `-define:DEMO_TEST=true` plays the scripts of the demos with simulated input and exits with 1 on a failure.
main :: proc() {
	demo_common.outline_text = outline_text()
	demo_common.smooth_picture = smooth_picture()
	kit_raylib.Run("immediate_ui", demo_common.demos[:])
}
