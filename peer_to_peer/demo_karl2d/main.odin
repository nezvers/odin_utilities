package demo_karl2d

import "core:os"
import kit_karl2d "../../demo_kit/glue_karl2d"
import demo_common "../demo_common"
import relay_link "../relay_link"

// `odin run demo_karl2d`, or `odin run demo_karl2d -- <code or link>` to join at once, or `-- --relay 127.0.0.1 --room NAME` for the relay buttons of the menu (a room of `tool/relay`). The same game as demo_raylib and the web page.
main :: proc() {
	args: []string = relay_link.RelayDriverFromArgs(os.args[1:])
	if len(args) > 0 {
		demo_common.JoinCode = args[0]
	}
	kit_karl2d.Run("peer_to_peer", demo_common.demos[:])
}
