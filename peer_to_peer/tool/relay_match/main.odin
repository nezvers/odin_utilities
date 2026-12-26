// Plays a rollback match of the sample game through a relay, in one process per player, and can lose its host on purpose: the proof that the handoff
// (relay_link/match.odin) works over real sockets and real processes. Start `odin run tool/relay -- serve` first, then (from p2p):
//
//   odin run tool/relay_match -- --host ROOM --players 3 [--die-at-tick 300 | --leave-at-tick 300 --successor 2]
//   odin run tool/relay_match -- --guest ROOM --player 1 --players 3        (one process per guest, player 1 first, then 2)
//
// Flags: --relay IP (127.0.0.1), --port N (7777), --http-port N (7778; as `tool/relay`'s defaults), --seconds N (60, give up). Every process that is still playing
// at the end prints RESULT lines with the hash of tick ROLLBACK_AT: equal lines mean the same match, also across the loss of the host (`--die-at-tick` ends the host
// process abruptly); `--leave-at-tick` is the graceful way: the host names `--successor` (default: the last player), plays on for half a second while it takes the room, and ends. Exit code 0: the match reached the tick and, when the host died, the handoff happened.
package main

import "core:fmt"
import "core:net"
import "core:os"
import "core:strconv"
import "core:time"
import p2p "../.."
import demo "../../demo_common"
import link "../../relay_link"
import sim "../../sim_sync"

ROLLBACK_AT :: 900              // the tick whose hash is printed

main :: proc() {
    host, guest: string
    relay_address: net.IP4_Address = net.IP4_Loopback
    port, http_port, players, player, die_at, leave_at, successor, seconds: int = 7777, 7778, 2, 0, 0, 0, 0, 60
    for i := 1; i < len(os.args); i += 1 {
        value: string = os.args[i + 1] if i + 1 < len(os.args) else ""
        number: int = strconv.parse_int(value) or_else 0
        switch os.args[i] {
        case "--host": host = value
        case "--guest": guest = value
        case "--relay":
            address, ok := net.parse_ip4_address(value)
            if !ok { fmt.eprintln("bad address", value); os.exit(2) }
            relay_address = address
        case "--port": port = number
        case "--http-port": http_port = number
        case "--players": players = number
        case "--player": player = number
        case "--die-at-tick": die_at = number
        case "--leave-at-tick": leave_at = number
        case "--successor": successor = number
        case "--seconds": seconds = number
        case:
            fmt.eprintln("unknown argument", os.args[i])
            os.exit(2)
        }
        i += 1
    }
    if (host == "") == (guest == "") || players < 2 || players > demo.ROLLBACK_PLAYERS || (guest != "" && (player < 1 || player >= players)) {
        fmt.eprintln("one of --host ROOM or --guest ROOM --player N, with --players 2..4")
        os.exit(2)
    }
    if successor == 0 { successor = players - 1 }
    if leave_at > 0 && (host == "" || successor < 1 || successor >= players) {
        fmt.eprintln("--leave-at-tick is for the host, --successor 1..players-1")
        os.exit(2)
    }
    os.exit(play(relay_address, port, http_port, host if host != "" else guest, host != "", players, player, die_at, leave_at, successor, f64(seconds)))
}

play :: proc(address: net.IP4_Address, port, http_port: int, room: string, hosting: bool, players, player, die_at, leave_at, successor: int, seconds: f64) -> int {
    game: ^demo.Rollback = new(demo.Rollback)
    match: link.RelayMatch
    defer { link.RelayMatchClose(&match); free(game) }
    opened: bool
    if hosting { opened = link.RelayMatchHost(&match, game, address, port, http_port, room) } else { opened = link.RelayMatchGuest(&match, game, address, port, http_port, room) }
    if !opened {
        fmt.println("cannot open the room", room)
        return 1
    }
    fmt.println("in room", room, "as", "the host" if hosting else "a guest")
    pattern := [?]demo.Buttons{demo.RIGHT, demo.DOWN, demo.LEFT, demo.UP, demo.RIGHT | demo.DOWN, demo.LEFT | demo.UP}
    start: time.Tick = time.tick_now()
    started, have_hash: bool
    hash: u64
    roster: [p2p.MAX_PEERS]int
    handed_ms: i64
    for time.duration_seconds(time.tick_since(start)) < seconds {
        now: i64 = i64(time.duration_milliseconds(time.tick_since(start))) + 1000
        link.RelayMatchUpdate(&match, now)
        if !started {
            // the host begins when every guest is on its Link; a guest when it is connected to the host
            if hosting && p2p.LinkPeerCount(match.link) == players - 1 { started = demo.rollback_start_host(game, match.link, 5, &roster) == players }
            if !hosting && p2p.LinkPeerCount(match.link) == 1 { started = demo.rollback_start_guest(game, match.link, 5, player, players) }
            if started { fmt.println("playing") }
        } else {
            me: int = game.me
            demo.rollback_update(game, pattern[(game.sync.tick / (30 + 7 * me) + me) % len(pattern)], 0.016, now)
            if hosting && die_at > 0 && game.sync.tick >= die_at {
                fmt.println("the host dies at tick", game.sync.tick)
                os.exit(3)
            }
            if hosting && leave_at > 0 && handed_ms == 0 && game.sync.tick >= leave_at {
                if !link.RelayMatchHandOver(&match, successor, now) {
                    fmt.println("cannot hand the match over")
                    return 1
                }
                handed_ms = now
                fmt.println("the host names player", successor, "at tick", game.sync.tick)
            }
            if handed_ms > 0 && now - handed_ms > 500 {
                fmt.println("the host leaves")
                return 0
            }
            if !have_hash && sim.SyncConfirmedTick(&game.sync) >= ROLLBACK_AT {
                hash, have_hash = sim.SyncHash(&game.sync, ROLLBACK_AT)
                break
            }
        }
        time.sleep(16 * time.Millisecond)
    }
    if !have_hash {
        fmt.println("the match did not get to tick", ROLLBACK_AT)
        return 1
    }
    fmt.printfln("RESULT rollback tick %d hash %016x", ROLLBACK_AT, hash)
    fmt.printfln("RESULT player %d, host now %v, handoffs %d, in step %v", game.me, game.is_host, match.handoffs, demo.rollback_in_step(game))
    // stay a little so that the others still have our inputs and a new host its guests
    time.sleep(3 * time.Second)
    return 0
}
