package main

// A guest without a window that plays like a bot: it joins the code (or room) of a host, walks to the nearest coin for some seconds and says how the connection went. For trying the
// arena between two computers on different networks: the host runs `tool/server --derp --internet`, this runs on the other computer.
//
//   odin run spacetimedb/arena/tool/join -- CODE [--room] [--seconds N] [--internet] [--relay-only] [--name NAME] [--relays a,b]
//
// CODE is the invite code printed by the server; with `--room` it is the room name instead. Prints the path of the connection (same network, direct over the internet, or through a
// relay), the round trip in milliseconds and the coins taken. Exit code 0 when the guest connected, saw the field and took a coin, 1 when not.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:time"

import p2p "../../../../peer_to_peer"
import game_lib "../../game"
import session "../../session"

main :: proc() {
    code: string
    room: bool
    seconds: int = 20
    options: session.GuestOptions = {name = "bot"}
    for i := 1; i < len(os.args); i += 1 {
        switch os.args[i] {
        case "--room": room = true
        case "--internet": options.internet = true
        case "--relay-only": options.relay_only = true
        case "--seconds", "--name", "--relays":
            flag: string = os.args[i]
            i += 1
            if i >= len(os.args) {
                fmt.eprintfln("%s needs a value", flag)
                os.exit(2)
            }
            switch flag {
            case "--seconds": seconds, _ = strconv.parse_int(os.args[i])
            case "--name": options.name = os.args[i]
            case "--relays": options.relays = os.args[i]
            }
        case:
            if code != "" || len(os.args[i]) > 1 && os.args[i][:2] == "--" {
                fmt.eprintfln("unknown argument %s (see the top of this file)", os.args[i])
                os.exit(2)
            }
            code = os.args[i]
        }
    }
    if code == "" {
        fmt.eprintln("give the invite code (or the room name with --room) of the host")
        os.exit(2)
    }

    guest: ^session.Guest = new(session.Guest)
    began: bool = session.GuestBeginRoom(guest, code, options) if room else session.GuestBegin(guest, code, options)
    if !began {
        fmt.eprintln("join:", guest.error)
        os.exit(1)
    }
    started: time.Tick = time.tick_now()
    for !session.GuestConnected(guest) {
        session.GuestUpdate(guest)
        if guest.stage == .FAILED || time.duration_seconds(time.tick_since(started)) > 60 {
            fmt.eprintfln("join: the connection was not made (%s) %s", guest.error, session.GuestNotice(guest))
            os.exit(1)
        }
        time.sleep(time.Millisecond)
    }
    fmt.printfln("connected after %d ms", session.GuestElapsedMs(guest))
    if !session.GuestStartTunnel(guest) {
        fmt.eprintln("join: the tunnel did not start:", guest.error)
        os.exit(1)
    }
    session.SetIdle(guest)
    game: ^game_lib.Game = new(game_lib.Game)
    if !game_lib.GameOpen(game, session.GuestEndpoint(guest), options.name) {
        fmt.eprintln("join: the game did not open:", game.error)
        os.exit(1)
    }

    playing_since: time.Tick = time.tick_now()
    reported: f64
    path_seen: p2p.PeerPath
    ping_ms: f32 = -1
    best_score: u32
    saw_field: bool
    for time.duration_seconds(time.tick_since(playing_since)) < f64(seconds) {
        session.GuestUpdate(guest)
        game_lib.GamePoll(game)
        if me, found := game_lib.GameMe(game); found {
            saw_field = true
            best_score = max(best_score, me.score)
            nearest: int = -1
            nearest_distance: f32 = 1e30
            for c in 0 ..< game.coin_count {
                ox, oy: f32 = game.coins[c].x - me.x, game.coins[c].y - me.y
                if ox * ox + oy * oy < nearest_distance { nearest_distance, nearest = ox * ox + oy * oy, c }
            }
            if nearest >= 0 {
                dx, dy := game_lib.GameSteer(me.x, me.y, game.coins[nearest].x, game.coins[nearest].y)
                game_lib.GameInput(game, dx, dy)
            }
        }
        now: i64 = p2p.LinkNow()
        for peer in 0 ..< p2p.MAX_PEERS {
            if path := p2p.LinkPeerPath(guest.link, peer); path != .NONE {
                path_seen = path
                stats: p2p.PeerStats = p2p.LinkPeerStats(guest.link, peer, now)
                if stats.rtt_ms >= 0 { ping_ms = stats.rtt_ms }
            }
        }
        elapsed: f64 = time.duration_seconds(time.tick_since(playing_since))
        if elapsed - reported >= 2 {
            reported = elapsed
            fmt.printfln("t %2d s: path %v, link round trip %.0f ms, input delay %.0f ms, %d players, %d coins on the field, coins taken %d%s", int(elapsed), path_seen, ping_ms, game.input_delay_ms, game.player_count, game.coin_count, best_score, " (error: " if game.error != "" else "")
            if game.error != "" { fmt.println(game.error, ")") }
        }
        time.sleep(time.Millisecond)
    }
    game_lib.GameClose(game)
    session.ClearIdle()
    session.GuestStop(guest)
    ok: bool = saw_field && best_score >= 1
    fmt.printfln("%s: path %v, link round trip %.0f ms, coins taken %d", "ok" if ok else "FAILED", path_seen, ping_ms, best_score)
    os.exit(0 if ok else 1)
}
