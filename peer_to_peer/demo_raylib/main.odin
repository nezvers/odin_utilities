package demo_raylib

import "core:os"
import "core:strconv"
import kit "../../demo_kit"
import kit_raylib "../../demo_kit/glue_raylib"
import demo_common "../demo_common"
import relay_link "../relay_link"

// `odin run demo_raylib`, or `odin run demo_raylib -- <code or link>` to join at once, `-- --relay 127.0.0.1 --room NAME` adds the relay buttons to the menu. The same game as demo_karl2d.
// `-- --pair <host|guest1|guest2> <folder> <players>`: one window of a rollback match played by scripted input (tool/pair_windows starts them).
main :: proc() {
	if len(os.args) > 4 && os.args[1] == "--pair" {
		players, _ := strconv.parse_int(os.args[4])
		demos: [1]kit.Demo = {demo_common.PairDemo(os.args[2], os.args[3], players)}
		kit_raylib.Run("peer_to_peer", demos[:])
		return
	}
	args: []string = relay_link.RelayDriverFromArgs(os.args[1:])
	if len(args) > 0 {
		demo_common.JoinCode = args[0]
	}
	kit_raylib.Run("peer_to_peer", demo_common.demos[:])
}
