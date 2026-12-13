package demo_raylib

import "core:os"
import kit_raylib "../../demo_kit/glue_raylib"
import demo_common "../demo_common"

// `odin run demo_raylib`, or `odin run demo_raylib -- <code or link>` to join at once. The same game as demo_karl2d.
main :: proc() {
	if len(os.args) > 1 {
		demo_common.JoinCode = os.args[1]
	}
	kit_raylib.Run("peer_to_peer", demo_common.demos[:])
}
