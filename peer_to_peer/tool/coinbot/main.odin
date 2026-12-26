// Plays the sample game "coin grab" without a window: the game's own connecting, ticks and netcode, with the keys pressed by a bot that
// goes for the nearest coin. For playing one computer against another (or two terminals of one) and reading what the network did.
//
//   odin run tool/coinbot -- --host [--seconds 60]      prints the code, waits for a guest, plays        (from p2p)
//   odin run tool/coinbot -- --join <code> [--seconds 60]
//   add --rollback (host and guest) to play the no-referee mode (demo_common/rollback.odin): the buttons are a fixed pattern of the tick, and each end prints the hash of
//   the match at tick ROLLBACK_AT once confirmed: equal lines on the two computers mean they played the same game.
//
//   --relay IP[:port[:http]] --room NAME (with --rollback; --host, or no --join for a guest) plays through the relay buttons of the menu: the same code the windows use, so a
//   handoff can be tried headless: `--die-at-tick N` ends a host's process abruptly, `--leave-at-tick N` is the Leave button (the host names a successor).
// A guest can also be a person: start the game itself with the printed code. Exit code 0: a match was played to the end.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:time"
import p2p "../.."
import demo_common "../../demo_common"
import relay_link "../../relay_link"
import sim "../../sim_sync"

WAIT_SECONDS :: 90              // for the other side to show up
REPORT_EVERY :: 10              // seconds

Measured :: struct {
    ping_sum, ping_worst: f32,
    ping_count: int,
    corrected: int,             // snapshots that moved the guest's own square
    correction_worst: f32,
    quiet_worst: f64,           // the longest a guest went without a snapshot, seconds
    waiting_sum, waiting_count: int,        // host: inputs of the guest received and not applied yet, sampled once a loop (ticks)
}

main :: proc() {
    hosting, rollback: bool
    relay: string
    room: string
    code: string
    seconds: int = 60
    for i := 1; i < len(os.args); i += 1 {
        value: string = os.args[i + 1] if i + 1 < len(os.args) else ""
        switch os.args[i] {
        case "--host": hosting = true
        case "--rollback": rollback = true
        case "--join":
            code = value
            i += 1
        case "--relay":
            relay = value
            i += 1
        case "--room":
            room = value
            i += 1
        case "--players":
            Players = strconv.parse_int(value) or_else 2
            i += 1
        case "--die-at-tick":
            DieAt = strconv.parse_int(value) or_else 0
            i += 1
        case "--leave-at-tick":
            LeaveAt = strconv.parse_int(value) or_else 0
            i += 1
        case "--seconds":
            seconds = strconv.parse_int(value) or_else seconds
            i += 1
        case:
            fmt.eprintln("unknown argument", os.args[i])
            os.exit(2)
        }
    }
    if relay != "" || room != "" {
        if relay == "" || room == "" || !rollback { fmt.eprintln("--relay IP and --room NAME go together, with --rollback"); os.exit(2) }
        relay_link.RelayDriverFromArgs({"--relay", relay, "--room", room})
        if !demo_common.relay_available() { fmt.eprintln("bad --relay address"); os.exit(2) }
    } else if hosting == (code != "") {
        fmt.eprintln("one of --host or --join <code>")
        os.exit(2)
    }
    if rollback { os.exit(play_rollback(hosting, code, f64(seconds))) }
    os.exit(play(hosting, code, f64(seconds)))
}

// the keys that bring `from` to the nearest coin
steer :: proc(from: [2]f32, coins: [][2]f32) -> (buttons: demo_common.Buttons) {
    nearest: [2]f32
    best: f32 = max(f32)
    for coin in coins {
        away: [2]f32 = coin - from
        distance: f32 = away.x * away.x + away.y * away.y
        if distance < best {
            best, nearest = distance, coin
        }
    }
    DEAD :: f32(4)              // closer than a tick's step on an axis: do not jitter around it
    if nearest.x > from.x + DEAD { buttons |= demo_common.RIGHT }
    if nearest.x < from.x - DEAD { buttons |= demo_common.LEFT }
    if nearest.y > from.y + DEAD { buttons |= demo_common.DOWN }
    if nearest.y < from.y - DEAD { buttons |= demo_common.UP }
    return
}

play :: proc(hosting: bool, code: string, seconds: f64) -> int {
    if hosting {
        demo_common.host()
    } else {
        demo_common.join(code)
    }
    defer demo_common.leave()
    game := &demo_common.game
    session: ^demo_common.Session = &game.session

    opened: time.Tick = time.tick_now()
    last: time.Tick = opened
    began, heard: time.Tick
    started, printed: bool
    measured: Measured
    snapshots: int
    scores: [demo_common.MAX_PLAYERS]u16
    next_report: f64 = REPORT_EVERY
    for {
        demo_common.network()
        if game.screen == .MENU {
            break                                   // the notice says why
        }
        now: time.Tick = time.tick_now()
        delta: f32 = f32(time.duration_seconds(time.tick_diff(last, now)))
        last = now
        if hosting && !printed && game.code_length > 0 {
            printed = true
            fmt.println("CODE:", string(game.code[:game.code_length]))
            os.flush(os.stdout)
        }
        buttons: demo_common.Buttons
        if started && session.me >= 0 {
            from: [2]f32 = session.match.players[session.me].position if hosting else session.predicted
            buttons = steer(from, session.match.coins[:])
        }
        if game.screen == .PLAYING {
            demo_common.session_update(session, buttons, delta, p2p.LinkNow())
        }

        there: bool = game.screen == .PLAYING && (session.match.players[1].present if hosting else session.me >= 0)
        if there && !started {
            started, began, heard = true, now, now
            fmt.printfln("playing as player %d after %.1f s", session.me, time.duration_seconds(time.tick_diff(opened, now)))
        }
        if !started {
            if time.duration_seconds(time.tick_diff(opened, now)) > WAIT_SECONDS {
                fmt.println("nobody came")
                return 1
            }
        } else {
            elapsed: f64 = time.duration_seconds(time.tick_diff(began, now))
            if hosting && !there {
                fmt.printfln("the guest left after %.0f s", elapsed)
                break
            }
            if hosting {
                remote: ^demo_common.Remote = &session.remotes[0]
                measured.waiting_sum += int(remote.newest) - int(remote.applied)
                measured.waiting_count += 1
            }
            // the others' last seen scores stay for the summary after they leave
            for player, i in session.match.players {
                if player.present { scores[i] = player.score }
            }
            if session.snapshots != snapshots {
                snapshots = session.snapshots
                measured.quiet_worst = max(measured.quiet_worst, time.duration_seconds(time.tick_diff(heard, now)))
                heard = now
                if session.correction > 0.5 {
                    measured.corrected += 1
                    measured.correction_worst = max(measured.correction_worst, session.correction)
                }
            }
            if elapsed >= next_report {
                next_report += REPORT_EVERY
                stats: p2p.PeerStats = p2p.LinkPeerStats(game.link, 0, p2p.LinkNow())
                if stats.rtt_ms >= 0 {
                    measured.ping_sum += f32(stats.rtt_ms)
                    measured.ping_worst = max(measured.ping_worst, f32(stats.rtt_ms))
                    measured.ping_count += 1
                }
                fmt.printfln("%3.0f s: coins %d : %d, ping %.0f ms, loss %.1f%% in %.1f%% out, path %v", elapsed, scores[0], scores[1], stats.rtt_ms,
                    stats.loss_in * 100, stats.loss_out * 100, p2p.LinkPeerPath(game.link, 0))
                os.flush(os.stdout)
            }
            // the guest ends the match; the host stays a little longer so that it is the one told
            if elapsed >= seconds + (10 if hosting else 0) {
                break
            }
        }
        free_all(context.temp_allocator)
        time.sleep(time.Millisecond)
    }
    if notice := string(game.notice[:game.notice_length]); notice != "" {
        fmt.println("notice:", notice)
    }
    if !started {
        return 1
    }
    elapsed: f64 = time.duration_seconds(time.tick_diff(began, last))
    fmt.printfln("RESULT coins host %d : guest %d in %.0f s, ping mean %.0f worst %.0f ms", scores[0], scores[1], elapsed,
        measured.ping_sum / f32(max(measured.ping_count, 1)), measured.ping_worst)
    if hosting {
        waiting: f32 = f32(measured.waiting_sum) / f32(max(measured.waiting_count, 1))
        fmt.printfln("RESULT the guest's keys wait %.1f ticks (%.0f ms) at the host before they move it", waiting, waiting * 1000 / demo_common.TICK)
    } else {
        fmt.printfln("RESULT %d snapshots (%.1f a second), longest gap %.0f ms, own square corrected %d times (worst %.1f units)", snapshots,
            f64(snapshots) / elapsed, measured.quiet_worst * 1000, measured.corrected, measured.correction_worst)
    }
    return 0 if elapsed >= min(seconds, 5) else 1
}

Players: int = 2             // the host starts the match when this many are there
DieAt, LeaveAt: int          // a relay host ends (abruptly, or by naming a successor) at this tick of the match
ROLLBACK_AT :: 900              // the tick whose hash is printed

// The rollback mode of the sample game: the host's code, the guest joins, the host starts the match when the guest is there. The buttons are a function of the tick, so a run is
// the same every time; each end prints the hash of the world at tick ROLLBACK_AT (the first confirmed tick at or after it must be this one: it is read as soon as it is confirmed).
play_rollback :: proc(hosting: bool, code: string, seconds: f64) -> int {
    game := &demo_common.game
    game.rollback = true
    if demo_common.relay_available() {
        if hosting { demo_common.relay_host() } else { demo_common.relay_join() }
        if game.screen == .MENU { fmt.println(string(game.notice[:game.notice_length])); return 1 }
    } else if hosting { demo_common.host() } else { demo_common.join(code) }
    defer demo_common.leave()
    pattern := [?]demo_common.Buttons{demo_common.RIGHT, demo_common.DOWN, demo_common.LEFT, demo_common.UP, demo_common.RIGHT | demo_common.DOWN, demo_common.LEFT | demo_common.UP}
    opened: time.Tick = time.tick_now()
    last: time.Tick = opened
    began: time.Tick
    printed_code, playing: bool
    hash: u64
    have_hash: bool
    stats: p2p.PeerStats
    stalled: int
    path: p2p.PeerPath
    for {
        demo_common.network()
        if game.screen == .MENU {
            break
        }
        now: time.Tick = time.tick_now()
        delta: f32 = f32(time.duration_seconds(time.tick_diff(last, now)))
        last = now
        if hosting && !printed_code && game.code_length > 0 {
            printed_code = true
            fmt.println("CODE:", string(game.code[:game.code_length]))
            os.flush(os.stdout)
        }
        if hosting && game.rb == nil && game.screen == .PLAYING && p2p.LinkPeerCount(game.link) >= Players - 1 { demo_common.rollback_begin_host() }
        if !hosting && game.rb == nil && game.screen == .PLAYING {
            // the referee session is what reads the host's word that the match is played the other way
            demo_common.session_update(&game.session, 0, delta, p2p.LinkNow())
            demo_common.rollback_guest_switch()
        }
        rb: ^demo_common.Rollback = game.rb
        if rb != nil {
            if hosting && rb.is_host && DieAt > 0 && rb.sync.tick >= DieAt {
                fmt.println("the host dies at tick", rb.sync.tick)
                os.exit(3)
            }
            if hosting && rb.is_host && LeaveAt > 0 && rb.sync.tick >= LeaveAt && game.leave_at_ms == 0 {
                fmt.println("the host leaves at tick", rb.sync.tick)
                demo_common.relay_leave()
            }
            if !playing {
                playing, began = true, now
                fmt.printfln("playing as player %d of %d after %.1f s", rb.me, rb.count, time.duration_seconds(time.tick_diff(opened, now)))
            }
            demo_common.rollback_update(rb, pattern[(rb.sync.tick / (25 + 7 * rb.me) + rb.me) % len(pattern)], delta, p2p.LinkNow())
            if !have_hash && sim.SyncConfirmedTick(&rb.sync) >= ROLLBACK_AT {
                hash, have_hash = sim.SyncHash(&rb.sync, ROLLBACK_AT)
                // read now: the host stays on for 10 s and the guest has left by the end, which showed as waiting ticks, no ping and no path
                stats = p2p.LinkPeerStats(game.link, rb.peer, p2p.LinkNow())
                stalled = rb.stalled
                path = p2p.LinkPeerPath(game.link, rb.peer)
            }
            // the host stays a little longer so that the guest is not left without inputs
            if have_hash && time.duration_seconds(time.tick_diff(began, now)) >= seconds + (10 if hosting else 0) { break }
        } else if time.duration_seconds(time.tick_diff(opened, now)) > WAIT_SECONDS {
            fmt.println("nobody came")
            return 1
        }
        free_all(context.temp_allocator)
        time.sleep(time.Millisecond)
    }
    if hosting && LeaveAt > 0 && playing {
        fmt.println("the host left the match")
        return 0
    }
    if !playing || !have_hash {
        fmt.println("the match did not get to tick", ROLLBACK_AT)
        return 1
    }
    rb: ^demo_common.Rollback = game.rb
    fmt.printfln("RESULT rollback tick %d hash %016x", ROLLBACK_AT, hash)
    fmt.printfln("RESULT in step %v, rollbacks %d, ticks played again %d, ticks waited %d, delay %d, ping %.0f ms, path %v", demo_common.rollback_in_step(rb), rb.sync.rollbacks,
        rb.sync.resimulated, stalled, rb.delay, stats.rtt_ms, path)
    return 0 if demo_common.rollback_in_step(rb) else 1
}
