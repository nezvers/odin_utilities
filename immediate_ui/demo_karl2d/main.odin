package demo_karl2d

import kit_karl2d "../../demo_kit/glue_karl2d"
import demo_common "../demo_common"

// `odin run immediate_ui/demo_karl2d`, the same demos as demo_raylib. `-define:DEMO_TEST=true` plays their scripts.
main :: proc() {
	demo_common.outline_text = outline_text()
	demo_common.smooth_picture = smooth_picture()
	kit_karl2d.Run("immediate_ui", demo_common.demos[:])
}
