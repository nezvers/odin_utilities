#+build js
// The demo of the library in a web page (a web_build package: init, step, shutdown): the same demo as demo_karl2d. Build it with `odin run sound_effects/demo_web/build_web` (from odin_utilities).
package game

import "../../../karl2d"
import kit "../../../demo_kit"
import kit_karl2d "../../../demo_kit/glue_karl2d"
import demo_common "../../demo_common"

foreign import web "sfx_report"

@(default_calling_convention = "contextless")
foreign web {
	report :: proc(volume: f32) ---
}

WINDOW_SIZE :: [2]int{1280, 720}

runner: kit.Runner
backend: kit.Backend
state: kit_karl2d.State

init :: proc() {
	karl2d.init(WINDOW_SIZE.x, WINDOW_SIZE.y, "sound_effects", options = {window_mode = .Windowed_Resizable})
	kit_karl2d.Init(&backend, &state)
	kit.RunnerInit(&runner, demo_common.demos[:], &backend)
	runner.escape_exits = false
}

step :: proc() -> bool {
	running: bool = kit.RunnerStep(&runner)
	report(demo_common.DamageVolume())
	return running
}

shutdown :: proc() {
	kit.RunnerShutdown(&runner)
}
