package demo_karl2d

import "core:os"
import kit_karl2d "../../demo_kit/glue_karl2d"
import demo_common "../demo_common"

// `odin run demo_karl2d`, or `odin run demo_karl2d -- <code or link>` to join at once. The same game as demo_raylib and the web page.
main :: proc() {
	if len(os.args) > 1 {
		demo_common.JoinCode = os.args[1]
	}
	kit_karl2d.Run("peer_to_peer", demo_common.demos[:])
}
