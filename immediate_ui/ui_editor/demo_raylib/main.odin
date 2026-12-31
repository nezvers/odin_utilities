package demo_raylib

import kit_raylib "../../../demo_kit/glue_raylib"
import demo_common "../demo_common"

// `odin run demo_raylib` opens a copy of the example (my_example, git ignored), `odin run demo_raylib -- <folder>` the layouts of a project. `-define:DEMO_TEST=true` plays the scripts with simulated input.
main :: proc() {
	kit_raylib.Run("ui_editor", demo_common.demos[:])
}
