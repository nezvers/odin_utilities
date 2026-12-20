// The live tests of `freenet` need nodes: `freenet/tool/room` starts three of its own on loopback addresses (never the node of the person who runs this) and runs the tests against them.
// The stage runs when the freenet package is tested and the node program is there (`FREENET_BIN`, else `freenet` in the PATH); without it the package's live tests print SKIPPED and
// this stage says so once.
package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

freenetLive :: proc(selected: map[string]bool, affected: []string, failures: ^int) {
    if !selected["freenet"] && !slice.contains(affected, "freenet") && !selected["freenet/local_node"] && !slice.contains(affected, "freenet/local_node") { return }
    if exit_code, _, err := runToFile({command = {"odin", "run", "freenet/tool/room", "-out:freenet_room_check.exe", "--", "check"}}, "freenet_room_check.log"); err != nil || exit_code != 0 {
        os.remove("freenet_room_check.exe")
        fmt.println("skip freenet live                 no node program (set FREENET_BIN, or put `freenet` in the PATH): the live tests were not run against nodes")
        return
    }
    os.remove("freenet_room_check.exe")
    exit_code, output, err := runToFile({command = {"odin", "run", "freenet/tool/room", "-out:freenet_room_run.exe"}}, "freenet_room_run.log")
    os.remove("freenet_room_run.exe")
    if err != nil || exit_code != 0 {
        fmt.printfln("FAIL freenet live: nodes started by freenet/tool/room, exit %d %v\n%s", exit_code, err, output)
        failures^ += 1
        return
    }
    // a test that printed SKIPPED did not run against the nodes: that is a failure of this stage, not a pass
    if strings.contains(output, "SKIPPED") || !strings.contains(output, "All tests were successful") {
        fmt.printfln("FAIL freenet live: the tests did not all run against the nodes\n%s", output)
        failures^ += 1
        return
    }
    fmt.printfln("ok   %-28s the live tests ran against three nodes of their own", "freenet live")
}
