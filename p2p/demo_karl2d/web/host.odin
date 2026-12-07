#+build js
// The sample game in a web page (a web_build package: init, step, shutdown): the same game as demo_karl2d. Build it with `odin run demo_karl2d/build_web`.
// Opened plainly it shows the menu; opened as ".../#<code>" it joins that game.
package game

import "core:fmt"
import "../../../karl2d"
import kit "../../../demo_kit"
import kit_karl2d "../../../demo_kit/glue_karl2d"
import p2p "../.."
import demo_common "../../demo_common"

runner: kit.Runner
backend: kit.Backend
state: kit_karl2d.State
said: int

init :: proc() {
    karl2d.init(1280, 720, "Coin grab", options = {window_mode = .Windowed_Resizable})
    kit_karl2d.Init(&backend, &state)
    kit.RunnerInit(&runner, demo_common.demos[:], &backend)
    runner.escape_exits = false
}

step :: proc() -> bool {
    running: bool = kit.RunnerStep(&runner)
    // a line in the console now and then: what build_web --play (and a curious player) can see
    if snapshots := demo_common.game.session.snapshots; snapshots >= said + 60 {
        said = snapshots
        link: ^p2p.Link = demo_common.game.link
        stats: p2p.PeerStats = p2p.LinkPeerStats(link, 0, p2p.LinkNow())
        fmt.printfln("coins: playing as player %d, snapshots %d, correction %.2f, route %v, ping %.0f", demo_common.game.session.me, snapshots, demo_common.game.session.correction,
            p2p.LinkPeerPath(link, 0), stats.rtt_ms)
    }
    return running
}

shutdown :: proc() {
    kit.RunnerShutdown(&runner)
}
