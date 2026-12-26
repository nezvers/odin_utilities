#+build !js
package demo_common

// The rollback game in real windows, one program per player (tool/pair_windows starts them). Each window plays the scripted input of one player inside the app, so
// nobody's mouse or keyboard is used: the host chooses the rollback mode, hosts through the real relay, writes its code into a shared folder, starts the match once the
// guests are there; a guest reads the code from that folder and joins like a person pasting it. At tick ROLLBACK_AT every window writes the hash of that tick into the
// folder: the tool compares them.

import "core:fmt"
import "core:os"
import "core:strings"
import kit "../../demo_kit"
import p2p ".."
import sim "../sim_sync"

PAIR_PLAY_FRAMES :: 40          // frames a key is held before the next direction
ROLLBACK_TICK_CHECK :: 900      // the tick whose world hash every window reports

pair_directory: string
pair_role: string               // "host", "guest1", "guest2"
pair_players: int
pair_steps: [160]kit.Step
pair_demo: kit.Demo

pair_path :: proc(name: string) -> string {
    return fmt.aprintf("%s/%s", pair_directory, name)
}

pair_write :: proc(name: string, text: string) -> bool {
    return os.write_entire_file(pair_path(name), transmute([]byte)text) == nil
}

pair_guest_count :: proc() -> int {
    if game.link == nil { return 0 }
    count: int
    for &peer in game.link.peers { if peer.state == .CONNECTED { count += 1 } }
    return count
}

pair_ready :: proc(ctx: ^kit.Context) -> bool {
    return game.rb != nil && sim.SyncConfirmedTick(&game.rb.sync) >= ROLLBACK_TICK_CHECK
}

// What this window reports: the hash of the tick all windows compare, and what the network did.
pair_report :: proc(ctx: ^kit.Context) -> bool {
    rb: ^Rollback = game.rb
    if rb == nil { return false }
    hash, ok := sim.SyncHash(&rb.sync, ROLLBACK_TICK_CHECK)
    if !ok { return false }
    stats: p2p.PeerStats = p2p.LinkPeerStats(game.link, rb.peer, p2p.LinkNow())
    text: string = fmt.tprintf("%016x rollbacks %d again %d waited %d delay %d ping %.0f path %v", hash, rb.sync.rollbacks, rb.sync.resimulated, rb.stalled, rb.delay, stats.rtt_ms, p2p.LinkPeerPath(game.link, rb.peer))
    return pair_write(fmt.tprintf("%s.hash", pair_role), text)
}

pair_code_written :: proc(ctx: ^kit.Context) -> bool {
    return pair_write("code.txt", string(game.code[:game.code_length]))
}

pair_code_exists :: proc(ctx: ^kit.Context) -> bool {
    return os.exists(pair_path("code.txt"))
}

pair_join :: proc(ctx: ^kit.Context) -> bool {
    data, err := os.read_entire_file(pair_path("code.txt"), context.temp_allocator)
    if err != nil { return false }
    join(string(data))
    return game.screen == .CONNECTING
}

pair_everyone_reported :: proc(ctx: ^kit.Context) -> bool {
    for number in 1 ..< pair_players {
        if !os.exists(pair_path(fmt.tprintf("guest%d.hash", number))) { return false }
    }
    return true
}

pair_hosting_ready :: proc(ctx: ^kit.Context) -> bool { return game.code_length > 0 }
pair_guests_here :: proc(ctx: ^kit.Context) -> bool { return pair_guest_count() >= pair_players - 1 }
pair_match_runs :: proc(ctx: ^kit.Context) -> bool { return game.rb != nil }
pair_rollback_mode :: proc(ctx: ^kit.Context) -> bool { return game.rollback }
pair_in_step :: proc(ctx: ^kit.Context) -> bool { return game.rb != nil && rollback_in_step(game.rb) }

// A demo that plays one side of a rollback match. `role`: "host", "guest1", "guest2"; `directory` is shared by the windows; `players` counts the host.
PairDemo :: proc(role: string, directory: string, players: int) -> kit.Demo {
    pair_role, pair_directory, pair_players = role, directory, players
    count: int
    add :: proc(count: ^int, step: kit.Step) {
        pair_steps[count^] = step
        count^ += 1
    }
    if role == "host" {
        add(&count, kit.Wait(5))
        add(&count, kit.Click({MODE_BUTTON.x + 40, MODE_BUTTON.y + 20}))
        add(&count, kit.Wait(2))
        add(&count, kit.Check(pair_rollback_mode, "the host chose the rollback mode"))
        add(&count, kit.Click({HOST_BUTTON.x + 40, HOST_BUTTON.y + 20}))
        add(&count, kit.WaitUntil(pair_hosting_ready, "the host got its code from the relay", 90))
        add(&count, kit.Check(pair_code_written, "the code is in the shared folder"))
        add(&count, kit.WaitUntil(pair_guests_here, "every guest connected", 120))
        add(&count, kit.Wait(30))
        add(&count, kit.Click({ARENA_AT.x + ARENA.x / 2, ARENA_AT.y + ARENA.y / 2 + 4}))       // Start the match
        add(&count, kit.WaitUntil(pair_match_runs, "the match started", 30))
    } else {
        add(&count, kit.Wait(5))
        add(&count, kit.WaitUntil(pair_code_exists, "the host's code is there", 120))
        add(&count, kit.Wait(10))
        add(&count, kit.Check(pair_join, "joined with the host's code"))
        add(&count, kit.WaitUntil(pair_match_runs, "the host started the match", 120))
    }
    // moves in every direction so that the players meet coins and each other
    keys: [4]kit.Key = {.D, .S, .A, .W} if role != "guest2" else {.A, .W, .D, .S}
    for round in 0 ..< 12 {
        add(&count, kit.Hold(keys[(round + len(role)) % 4], PAIR_PLAY_FRAMES))
    }
    add(&count, kit.WaitUntil(pair_ready, "the match reached the compared tick", 120))
    add(&count, kit.Check(pair_report, "the hash is written"))
    add(&count, kit.Check(pair_in_step, "this window is in step with the others"))
    if role == "host" {
        // the host stays until every guest has its own tick, else they would be left without its buttons
        add(&count, kit.WaitUntil(pair_everyone_reported, "every guest reported", 120))
    }
    pair_demo = demo_coins
    pair_demo.name = strings.concatenate({"coin grab, ", role})
    pair_demo.script = pair_steps[:count]
    return pair_demo
}
