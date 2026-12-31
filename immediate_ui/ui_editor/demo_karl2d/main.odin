package demo_karl2d

import kit_karl2d "../../../demo_kit/glue_karl2d"
import demo_common "../demo_common"

// `odin run demo_karl2d -- <folder>`, the same editor as demo_raylib. `-define:DEMO_TEST=true` plays its scripts.
main :: proc() {
	kit_karl2d.Run("ui_editor", demo_common.demos[:])
}
