#+build !js
package relay_link

import "core:net"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import p2p "../"
import demo "../demo_common"
import relay "../relay"
import sim "../sim_sync"
import sim_link "../sim_sync_link"

// The rollback match of the demos, played by a host and a guest that only know a relay on this computer: the same hashes at both ends is the proof that the Link works over it
@(test)
test_rollback_match_through_the_relay :: proc(t: ^testing.T) {
    server: ^relay.TcpServer = new(relay.TcpServer)
    defer free(server)
    port, bound := relay.TcpServerInit(server, net.IP4_Loopback, 0)
    testing.expect(t, bound)
    if !bound { return }
    defer relay.TcpServerClose(server)
    now: i64 = 1000
    host_secret, fault := relay.RelayCreateRoom(&server.relay, "match", now)
    testing.expect_value(t, fault, relay.Fault.NONE)
    client_secret, join_fault := relay.RelayJoin(&server.relay, "match")
    testing.expect_value(t, join_fault, relay.Fault.NONE)

    clients: [2]^Client = {new(Client), new(Client)}
    links: [2]^p2p.Link = {new(p2p.Link), new(p2p.Link)}
    defer { for i in 0 ..< 2 { ClientClose(clients[i]); free(clients[i]); free(links[i]) } }
    testing.expect(t, ClientOpenHost(clients[0], links[0], net.IP4_Loopback, port, "match", host_secret))
    testing.expect(t, ClientOpenGuest(clients[1], links[1], net.IP4_Loopback, port, "match", client_secret))

    step :: proc(server: ^relay.TcpServer, clients: [2]^Client, links: [2]^p2p.Link, now: ^i64) {
        now^ += 16
        relay.TcpServerUpdate(server, now^)
        for i in 0 ..< 2 {
            ClientUpdate(clients[i], links[i], now^)
            p2p.LinkUpdate(links[i], now^)
        }
        time.sleep(time.Millisecond)
    }
    for _ in 0 ..< 200 {
        step(server, clients, links, &now)
        if p2p.LinkPeerCount(links[0]) == 1 && p2p.LinkPeerCount(links[1]) == 1 { break }
    }
    testing.expect(t, p2p.LinkPeerCount(links[0]) == 1, "the host sees its guest")
    testing.expect(t, p2p.LinkPeerCount(links[1]) == 1, "the guest sees the host")

    games: [2]^demo.Rollback = {new(demo.Rollback), new(demo.Rollback)}
    defer { free(games[0]); free(games[1]) }
    roster: [p2p.MAX_PEERS]int
    testing.expect_value(t, demo.rollback_start_host(games[0], links[0], 99, &roster), 2)
    testing.expect(t, demo.rollback_start_guest(games[1], links[1], 99, 1, 2))
    pattern := [?]demo.Buttons{demo.RIGHT, demo.DOWN, demo.LEFT, demo.UP, demo.RIGHT | demo.DOWN, demo.LEFT | demo.UP}
    for frame in 0 ..< 600 {
        step(server, clients, links, &now)
        demo.rollback_update(games[0], pattern[(frame / 30) % len(pattern)], 0.016, now)
        demo.rollback_update(games[1], pattern[(frame / 37 + 2) % len(pattern)], 0.016, now)
    }
    a, b := &games[0].sync, &games[1].sync
    confirmed: int = min(sim.SyncConfirmedTick(a), sim.SyncConfirmedTick(b))
    testing.expect(t, confirmed > 300, "most of the match is confirmed on both")
    hash_a, ok_a := sim.SyncHash(a, confirmed)
    hash_b, ok_b := sim.SyncHash(b, confirmed)
    testing.expect(t, ok_a && ok_b, "hashes in the ring")
    testing.expect_value(t, hash_a, hash_b)
    testing.expect(t, demo.rollback_in_step(games[0]) && demo.rollback_in_step(games[1]), "no desync reported")
}

// Three players: the host forwards for two guests, each guest has its own slot and made up endpoint
@(test)
test_three_player_rollback_match_through_the_relay :: proc(t: ^testing.T) {
    server: ^relay.TcpServer = new(relay.TcpServer)
    defer free(server)
    port, bound := relay.TcpServerInit(server, net.IP4_Loopback, 0)
    testing.expect(t, bound)
    if !bound { return }
    defer relay.TcpServerClose(server)
    now: i64 = 1000
    host_secret, _ := relay.RelayCreateRoom(&server.relay, "match3", now)
    client_secret, _ := relay.RelayJoin(&server.relay, "match3")

    clients: [3]^Client
    links: [3]^p2p.Link
    for i in 0 ..< 3 { clients[i], links[i] = new(Client), new(p2p.Link) }
    defer { for i in 0 ..< 3 { ClientClose(clients[i]); free(clients[i]); free(links[i]) } }
    testing.expect(t, ClientOpenHost(clients[0], links[0], net.IP4_Loopback, port, "match3", host_secret))

    step :: proc(server: ^relay.TcpServer, clients: [3]^Client, links: [3]^p2p.Link, now: ^i64) {
        now^ += 16
        relay.TcpServerUpdate(server, now^)
        for i in 0 ..< 3 {
            if clients[i].open {
                ClientUpdate(clients[i], links[i], now^)
                p2p.LinkUpdate(links[i], now^)
            }
        }
        time.sleep(time.Millisecond)
    }
    // the guests come one after the other, so guest 1 is slot 0 and player 1
    for guest in 1 ..= 2 {
        testing.expect(t, ClientOpenGuest(clients[guest], links[guest], net.IP4_Loopback, port, "match3", client_secret))
        for _ in 0 ..< 300 {
            step(server, clients, links, &now)
            if p2p.LinkPeerCount(links[0]) == guest && p2p.LinkPeerCount(links[guest]) == 1 { break }
        }
        testing.expect_value(t, p2p.LinkPeerCount(links[0]), guest)
        testing.expect_value(t, p2p.LinkPeerCount(links[guest]), 1)
    }

    games: [3]^demo.Rollback
    for i in 0 ..< 3 { games[i] = new(demo.Rollback) }
    defer { for game in games { free(game) } }
    roster: [p2p.MAX_PEERS]int
    testing.expect_value(t, demo.rollback_start_host(games[0], links[0], 5, &roster), 3)
    for player in roster {
        if player == 0 { continue }
        testing.expect(t, demo.rollback_start_guest(games[player], links[player], 5, player, 3))
    }
    pattern := [?]demo.Buttons{demo.RIGHT, demo.DOWN, demo.LEFT, demo.UP, demo.RIGHT | demo.DOWN, demo.LEFT | demo.UP}
    for frame in 0 ..< 600 {
        step(server, clients, links, &now)
        for game, i in games { demo.rollback_update(game, pattern[(frame / (30 + 7 * i) + i) % len(pattern)], 0.016, now) }
    }
    confirmed: int = min(sim.SyncConfirmedTick(&games[0].sync), sim.SyncConfirmedTick(&games[1].sync), sim.SyncConfirmedTick(&games[2].sync))
    testing.expect(t, confirmed > 300, "most of the match is confirmed on all three")
    first, ok_first := sim.SyncHash(&games[0].sync, confirmed)
    testing.expect(t, ok_first, "the host holds the hash")
    for game in games[1:] {
        hash, ok := sim.SyncHash(&game.sync, confirmed)
        testing.expect(t, ok, "a guest holds the hash")
        testing.expect_value(t, hash, first)
    }
    for game in games { testing.expect(t, demo.rollback_in_step(game), "no desync reported") }
}

// The network under the match drops: first the guest's relay connection, later the host's. Both come back on their own and the match goes on in step.
@(test)
test_the_match_survives_lost_relay_connections :: proc(t: ^testing.T) {
    server: ^relay.TcpServer = new(relay.TcpServer)
    defer free(server)
    port, bound := relay.TcpServerInit(server, net.IP4_Loopback, 0)
    testing.expect(t, bound)
    if !bound { return }
    defer relay.TcpServerClose(server)
    now: i64 = 1000
    host_secret, _ := relay.RelayCreateRoom(&server.relay, "match4", now)
    client_secret, _ := relay.RelayJoin(&server.relay, "match4")
    clients: [3]^Client
    links: [3]^p2p.Link
    for i in 0 ..< 3 { clients[i], links[i] = new(Client), new(p2p.Link) }
    defer { for i in 0 ..< 3 { ClientClose(clients[i]); free(clients[i]); free(links[i]) } }
    testing.expect(t, ClientOpenHost(clients[0], links[0], net.IP4_Loopback, port, "match4", host_secret))
    step :: proc(server: ^relay.TcpServer, clients: [3]^Client, links: [3]^p2p.Link, now: ^i64) {
        now^ += 16
        relay.TcpServerUpdate(server, now^)
        for i in 0 ..< 3 {
            if !clients[i].stopped && clients[i].room_length > 0 {
                ClientUpdate(clients[i], links[i], now^)
                p2p.LinkUpdate(links[i], now^)
            }
        }
        time.sleep(time.Millisecond)
    }
    for guest in 1 ..= 2 {
        testing.expect(t, ClientOpenGuest(clients[guest], links[guest], net.IP4_Loopback, port, "match4", client_secret))
        for _ in 0 ..< 300 {
            step(server, clients, links, &now)
            if p2p.LinkPeerCount(links[0]) == guest && p2p.LinkPeerCount(links[guest]) == 1 { break }
        }
    }
    games: [3]^demo.Rollback
    for i in 0 ..< 3 { games[i] = new(demo.Rollback) }
    defer { for game in games { free(game) } }
    roster: [p2p.MAX_PEERS]int
    testing.expect_value(t, demo.rollback_start_host(games[0], links[0], 5, &roster), 3)
    for player in roster {
        if player == 0 { continue }
        testing.expect(t, demo.rollback_start_guest(games[player], links[player], 5, player, 3))
    }
    pattern := [?]demo.Buttons{demo.RIGHT, demo.DOWN, demo.LEFT, demo.UP, demo.RIGHT | demo.DOWN, demo.LEFT | demo.UP}
    for frame in 0 ..< 900 {
        // the cable of guest 2 at frame 150, the cable of the host at frame 400
        if frame == 150 { net.close(clients[2].socket) }
        if frame == 400 { net.close(clients[0].socket) }
        step(server, clients, links, &now)
        for game, i in games { demo.rollback_update(game, pattern[(frame / (30 + 7 * i) + i) % len(pattern)], 0.016, now) }
    }
    testing.expect(t, clients[2].reconnects >= 1, "the guest came back")
    testing.expect(t, clients[0].reconnects >= 1, "the host came back")
    testing.expect_value(t, p2p.LinkPeerCount(links[0]), 2)
    confirmed: int = min(sim.SyncConfirmedTick(&games[0].sync), sim.SyncConfirmedTick(&games[1].sync), sim.SyncConfirmedTick(&games[2].sync))
    testing.expect(t, confirmed > 300, "the match went on after both outages")
    first, ok_first := sim.SyncHash(&games[0].sync, confirmed)
    testing.expect(t, ok_first, "the host holds the hash")
    for game in games[1:] {
        hash, ok := sim.SyncHash(&game.sync, confirmed)
        testing.expect(t, ok, "a guest holds the hash")
        testing.expect_value(t, hash, first)
    }
    for game in games { testing.expect(t, demo.rollback_in_step(game), "no desync reported") }
}

@(private = "file")
Server :: struct {
    tcp:  ^relay.TcpServer,
    http: ^relay.HttpServer,
    stop: bool,
}

// The relay's thread: TCP and HTTP side on one thread, as the program does (the clients call HTTP and block, so the relay must run while they wait)
@(private = "file")
server_run :: proc(data: rawptr) {
    server: ^Server = cast(^Server)data
    start: time.Tick = time.tick_now()
    for !sync.atomic_load(&server.stop) {
        now: i64 = i64(time.duration_milliseconds(time.tick_since(start))) + 1000
        relay.TcpServerUpdate(server.tcp, now)
        relay.HttpServerUpdate(server.http, now)
        time.sleep(time.Millisecond)
    }
}

// The host disappears for good. The elected guest claims the room (generation 1), hosts on a new Link, the other guest follows onto a new Link, and the match goes on without the
// first player, the same world on both. The game's side of it is `RelayMatch` (match.odin): the test only plays and stops the host.
@(test)
test_the_match_goes_on_with_a_guest_as_the_new_host :: proc(t: ^testing.T) {
    handoff_match(t, "match6", false)
}

// The player first in line cannot reach the relay's HTTP side: after SUCCESSOR_MS the next one takes the room, and the first follows once it can call again.
@(test)
test_a_silent_successor_is_passed_over :: proc(t: ^testing.T) {
    handoff_match(t, "match7", true)
}

// The host leaves on purpose and names the second guest, not the lowest player: it takes the room long before a silent host would be given up (SUCCESSOR_MS).
@(test)
test_a_host_hands_the_match_to_a_named_guest :: proc(t: ^testing.T) {
    handoff_match(t, "match9", false, 2)
}

@(private = "file")
handoff_match :: proc(t: ^testing.T, room: string, first_blocked: bool, named: int = 0) {
    server: Server
    server.tcp, server.http = new(relay.TcpServer), new(relay.HttpServer)
    defer { free(server.tcp); free(server.http) }
    port, tcp_ok := relay.TcpServerInit(server.tcp, net.IP4_Loopback, 0)
    http_port, http_ok := relay.HttpServerInit(server.http, &server.tcp.relay, net.IP4_Loopback, 0, "")
    testing.expect(t, tcp_ok && http_ok)
    if !tcp_ok || !http_ok { return }
    defer relay.TcpServerClose(server.tcp)
    defer relay.HttpServerClose(server.http)
    worker: ^thread.Thread = thread.create_and_start_with_data(&server, server_run)
    defer { sync.atomic_store(&server.stop, true); thread.join(worker); thread.destroy(worker) }

    matches: [3]RelayMatch
    games: [3]^demo.Rollback
    for i in 0 ..< 3 { games[i] = new(demo.Rollback) }
    defer { for i in 0 ..< 3 { RelayMatchClose(&matches[i]); free(games[i]) } }
    testing.expect(t, RelayMatchHost(&matches[0], games[0], net.IP4_Loopback, port, http_port, room))
    now: i64 = 1000
    step :: proc(matches: ^[3]RelayMatch, alive: [3]bool, now: ^i64) {
        now^ += 16
        for i in 0 ..< 3 {
            if alive[i] && matches[i].client != nil { RelayMatchUpdate(&matches[i], now^) }
        }
        time.sleep(time.Millisecond)
    }
    alive: [3]bool = {true, true, true}
    for guest in 1 ..= 2 {
        testing.expect(t, RelayMatchGuest(&matches[guest], games[guest], net.IP4_Loopback, port, http_port, room))
        for _ in 0 ..< 600 {
            step(&matches, alive, &now)
            if p2p.LinkPeerCount(matches[0].link) == guest && p2p.LinkPeerCount(matches[guest].link) == 1 { break }
        }
    }
    roster: [p2p.MAX_PEERS]int
    testing.expect_value(t, demo.rollback_start_host(games[0], matches[0].link, 5, &roster), 3)
    for player in roster {
        if player == 0 { continue }
        testing.expect(t, demo.rollback_start_guest(games[player], matches[player].link, 5, player, 3))
    }
    play :: proc(games: [3]^demo.Rollback, alive: [3]bool, frame: int, now: i64) {
        pattern := [?]demo.Buttons{demo.RIGHT, demo.DOWN, demo.LEFT, demo.UP, demo.RIGHT | demo.DOWN, demo.LEFT | demo.UP}
        for game, i in games {
            if alive[i] { demo.rollback_update(game, pattern[(frame / (30 + 7 * i) + i) % len(pattern)], 0.016, now) }
        }
    }
    for frame in 0 ..< 300 {
        step(&matches, alive, &now)
        play(games, alive, frame, now)
    }
    if named > 0 {
        testing.expect(t, RelayMatchHandOver(&matches[0], named, now))
        // the host stays on while the message goes out and the named guest takes the room, which ends the host's connection
        // (a made up clock over real sockets: a loaded computer needs more frames, so stay until the named guest has the room)
        for frame in 300 ..< 2000 {
            step(&matches, alive, &now)
            play(games, alive, frame, now)
            if frame >= 330 && matches[named].handoffs >= 1 { break }
        }
        testing.expect(t, matches[named].handoffs >= 1, "the named guest took the room while the host was still there, without waiting for a silence")
    }
    // the host's computer is gone: its relay connection ends, its Link goes silent
    ClientClose(matches[0].client)
    alive[0] = false
    matches[1].http_blocked = first_blocked
    taker: int = named if named > 0 else (2 if first_blocked else 1)
    for frame in 330 ..< 3500 {
        step(&matches, alive, &now)
        play(games, alive, frame, now)
        if first_blocked && matches[2].handoffs == 1 { matches[1].http_blocked = false }
        if matches[1].handoffs >= 1 && matches[2].handoffs >= 1 && !matches[1].claimed && !matches[2].claimed && games[1].link == matches[1].link && games[2].link == matches[2].link && !games[1].following && !games[2].following && frame > 600 { break }
    }
    testing.expect_value(t, matches[2].handoffs, 1)
    testing.expect_value(t, matches[taker].generation, 1)
    // real sockets and a made up clock: a loaded computer needs more frames for the same ticks, so wait for the progress, not for a frame count
    for frame in 0 ..< 6000 {
        step(&matches, alive, &now)
        play(games, alive, 3500 + frame, now)
        if frame >= 600 && min(sim.SyncConfirmedTick(&games[1].sync), sim.SyncConfirmedTick(&games[2].sync)) > 600 { break }
    }
    testing.expect_value(t, matches[1].handoffs, 1)
    a, b := &games[1].sync, &games[2].sync
    testing.expect(t, games[taker].is_host && !games[3 - taker].is_host)
    testing.expect_value(t, games[1].count, 2)
    testing.expect_value(t, games[2].count, 2)
    testing.expect_value(t, a.active, u32(0b110))
    testing.expect_value(t, b.active, u32(0b110))
    confirmed: int = min(sim.SyncConfirmedTick(a), sim.SyncConfirmedTick(b))
    testing.expect(t, confirmed > 600, "the match went on after the handoff")
    hash_a, ok_a := sim.SyncHash(a, confirmed)
    hash_b, ok_b := sim.SyncHash(b, confirmed)
    testing.expect(t, ok_a && ok_b, "hashes in the ring")
    testing.expect_value(t, hash_a, hash_b)
    testing.expect(t, demo.rollback_in_step(games[1]) && demo.rollback_in_step(games[2]), "no desync reported")
}

// The host is lost, then the guest that took over is lost too: four players, two handoffs in one match. The second one reuses the Links the first one left as spares (the old
// guest Link of the player that hosts now, the old host Link of the one that follows), and the two that remain play on in the same world.
@(test)
test_the_match_survives_two_lost_hosts :: proc(t: ^testing.T) {
    server: Server
    server.tcp, server.http = new(relay.TcpServer), new(relay.HttpServer)
    defer { free(server.tcp); free(server.http) }
    port, tcp_ok := relay.TcpServerInit(server.tcp, net.IP4_Loopback, 0)
    http_port, http_ok := relay.HttpServerInit(server.http, &server.tcp.relay, net.IP4_Loopback, 0, "")
    testing.expect(t, tcp_ok && http_ok)
    if !tcp_ok || !http_ok { return }
    defer relay.TcpServerClose(server.tcp)
    defer relay.HttpServerClose(server.http)
    worker: ^thread.Thread = thread.create_and_start_with_data(&server, server_run)
    defer { sync.atomic_store(&server.stop, true); thread.join(worker); thread.destroy(worker) }

    PLAYERS :: 4
    matches: [PLAYERS]RelayMatch
    games: [PLAYERS]^demo.Rollback
    for i in 0 ..< PLAYERS { games[i] = new(demo.Rollback) }
    defer { for i in 0 ..< PLAYERS { RelayMatchClose(&matches[i]); free(games[i]) } }
    testing.expect(t, RelayMatchHost(&matches[0], games[0], net.IP4_Loopback, port, http_port, "match8"))
    now: i64 = 1000
    alive: [PLAYERS]bool = true
    step :: proc(matches: ^[PLAYERS]RelayMatch, alive: [PLAYERS]bool, now: ^i64) {
        now^ += 16
        for i in 0 ..< PLAYERS {
            if alive[i] && matches[i].client != nil { RelayMatchUpdate(&matches[i], now^) }
        }
        time.sleep(time.Millisecond)
    }
    for guest in 1 ..< PLAYERS {
        testing.expect(t, RelayMatchGuest(&matches[guest], games[guest], net.IP4_Loopback, port, http_port, "match8"))
        for _ in 0 ..< 600 {
            step(&matches, alive, &now)
            if p2p.LinkPeerCount(matches[0].link) == guest && p2p.LinkPeerCount(matches[guest].link) == 1 { break }
        }
    }
    roster: [p2p.MAX_PEERS]int
    testing.expect_value(t, demo.rollback_start_host(games[0], matches[0].link, 5, &roster), PLAYERS)
    for player in roster {
        if player == 0 { continue }
        testing.expect(t, demo.rollback_start_guest(games[player], matches[player].link, 5, player, PLAYERS))
    }
    play :: proc(games: [PLAYERS]^demo.Rollback, alive: [PLAYERS]bool, frame: int, now: i64) {
        pattern := [?]demo.Buttons{demo.RIGHT, demo.DOWN, demo.LEFT, demo.UP, demo.RIGHT | demo.DOWN, demo.LEFT | demo.UP}
        for game, i in games {
            if alive[i] { demo.rollback_update(game, pattern[(frame / (30 + 7 * i) + i) % len(pattern)], 0.016, now) }
        }
    }
    frame: int
    for ; frame < 300; frame += 1 {
        step(&matches, alive, &now)
        play(games, alive, frame, now)
    }
    // first loss: the host
    ClientClose(matches[0].client)
    alive[0] = false
    for ; frame < 3500; frame += 1 {
        step(&matches, alive, &now)
        play(games, alive, frame, now)
        if frame > 600 && games[1].is_host && !matches[1].claimed && !games[2].following && !games[3].following && matches[2].handoffs == 1 && matches[3].handoffs == 1 { break }
    }
    testing.expect(t, games[1].is_host, "the first handoff happened")
    for _ in 0 ..< 300 {
        step(&matches, alive, &now)
        play(games, alive, frame, now)
        frame += 1
    }
    // second loss: the new host
    ClientClose(matches[1].client)
    alive[1] = false
    for ; frame < 8000; frame += 1 {
        step(&matches, alive, &now)
        play(games, alive, frame, now)
        if games[2].is_host && !matches[2].claimed && !games[3].following && matches[3].handoffs == 2 && matches[2].handoffs == 2 && frame > 300 { break }
    }
    for settle in 0 ..< 6000 {
        step(&matches, alive, &now)
        play(games, alive, frame, now)
        frame += 1
        if settle >= 600 && min(sim.SyncConfirmedTick(&games[2].sync), sim.SyncConfirmedTick(&games[3].sync)) > 1000 { break }
    }
    testing.expect(t, games[2].is_host && !games[3].is_host)
    testing.expect_value(t, matches[2].handoffs, 2)
    testing.expect_value(t, matches[3].handoffs, 2)
    testing.expect_value(t, matches[2].generation, 2)
    a, b := &games[2].sync, &games[3].sync
    testing.expect_value(t, a.active, u32(0b1100))
    testing.expect_value(t, b.active, u32(0b1100))
    confirmed: int = min(sim.SyncConfirmedTick(a), sim.SyncConfirmedTick(b))
    testing.expect(t, confirmed > 1000, "the match went on after the second handoff")
    hash_a, ok_a := sim.SyncHash(a, confirmed)
    hash_b, ok_b := sim.SyncHash(b, confirmed)
    testing.expect(t, ok_a && ok_b, "hashes in the ring")
    testing.expect_value(t, hash_a, hash_b)
    testing.expect(t, demo.rollback_in_step(games[2]) && demo.rollback_in_step(games[3]), "no desync reported")
}

// A watcher is in the room when the host is lost: it follows the room to the new host, is welcomed again, takes the world again and plays on, in the same match.
@(test)
test_a_watcher_follows_the_match_to_the_new_host :: proc(t: ^testing.T) {
    server: Server
    server.tcp, server.http = new(relay.TcpServer), new(relay.HttpServer)
    defer { free(server.tcp); free(server.http) }
    port, tcp_ok := relay.TcpServerInit(server.tcp, net.IP4_Loopback, 0)
    http_port, http_ok := relay.HttpServerInit(server.http, &server.tcp.relay, net.IP4_Loopback, 0, "")
    testing.expect(t, tcp_ok && http_ok)
    if !tcp_ok || !http_ok { return }
    defer relay.TcpServerClose(server.tcp)
    defer relay.HttpServerClose(server.http)
    worker: ^thread.Thread = thread.create_and_start_with_data(&server, server_run)
    defer { sync.atomic_store(&server.stop, true); thread.join(worker); thread.destroy(worker) }

    PLAYERS :: 4
    matches: [PLAYERS]RelayMatch
    games: [PLAYERS]^demo.Rollback
    for i in 0 ..< PLAYERS { games[i] = new(demo.Rollback) }
    defer { for i in 0 ..< PLAYERS { RelayMatchClose(&matches[i]); free(games[i]) } }
    testing.expect(t, RelayMatchHost(&matches[0], games[0], net.IP4_Loopback, port, http_port, "match10"))
    now: i64 = 1000
    alive: [PLAYERS]bool = true
    step :: proc(matches: ^[PLAYERS]RelayMatch, alive: [PLAYERS]bool, now: ^i64) {
        now^ += 16
        for i in 0 ..< PLAYERS {
            if alive[i] && matches[i].client != nil { RelayMatchUpdate(&matches[i], now^) }
        }
        time.sleep(time.Millisecond)
    }
    play :: proc(games: [PLAYERS]^demo.Rollback, alive: [PLAYERS]bool, frame: int, now: i64) {
        pattern := [?]demo.Buttons{demo.RIGHT, demo.DOWN, demo.LEFT, demo.UP, demo.RIGHT | demo.DOWN, demo.LEFT | demo.UP}
        for game, i in games {
            if alive[i] && game.link != nil { demo.rollback_update(game, pattern[(frame / (30 + 7 * i) + i) % len(pattern)] if game.me >= 0 else demo.Buttons(0), 0.016, now) }
        }
    }
    for guest in 1 ..= 2 {
        testing.expect(t, RelayMatchGuest(&matches[guest], games[guest], net.IP4_Loopback, port, http_port, "match10"))
        for _ in 0 ..< 600 {
            step(&matches, alive, &now)
            if p2p.LinkPeerCount(matches[0].link) == guest && p2p.LinkPeerCount(matches[guest].link) == 1 { break }
        }
    }
    roster: [p2p.MAX_PEERS]int
    testing.expect_value(t, demo.rollback_start_host(games[0], matches[0].link, 5, &roster), 3)
    for player in roster {
        if player == 0 { continue }
        testing.expect(t, demo.rollback_start_guest(games[player], matches[player].link, 5, player, 3))
    }
    frame: int
    for ; frame < 900; frame += 1 {
        step(&matches, alive, &now)
        play(games, alive, frame, now)
    }
    // the watcher comes in
    testing.expect(t, RelayMatchGuest(&matches[3], games[3], net.IP4_Loopback, port, http_port, "match10"))
    for _ in 0 ..< 600 {
        step(&matches, alive, &now)
        play(games, alive, frame, now)
        frame += 1
        if p2p.LinkPeerCount(matches[3].link) == 1 { break }
    }
    testing.expect(t, demo.rollback_start_spectator(games[3], matches[3].link, 5, 3))
    games[3].asked = true            // it never asks to play: it stays a watcher
    // the checkpoint comes over real sockets while the clock is made up: a loaded computer needs more frames, so wait for the state, not for a frame count
    for _ in 0 ..< 4000 {
        step(&matches, alive, &now)
        play(games, alive, frame, now)
        frame += 1
        if games[3].join.state == .DONE && frame > 1300 { break }
    }
    testing.expect_value(t, games[3].join.state, sim_link.JoinState.DONE)
    // the host is lost
    ClientClose(matches[0].client)
    alive[0] = false
    for ; frame < 20000; frame += 1 {
        step(&matches, alive, &now)
        play(games, alive, frame, now)
        if frame > 1500 && matches[1].handoffs == 1 && matches[2].handoffs == 1 && matches[3].handoffs == 1 && games[3].join.state == .DONE && !games[3].following { break }
    }
    // the watcher asks the new host to play: wait for the admission (a state, not a frame count: real sockets, made up clock), then some frames in step
    settled: int
    for _ in 0 ..< 10000 {
        step(&matches, alive, &now)
        play(games, alive, frame, now)
        frame += 1
        if games[3].me == 0 && games[3].join.state == .DONE { settled += 1 }
        if settled >= 300 && min(sim.SyncConfirmedTick(&games[1].sync), sim.SyncConfirmedTick(&games[2].sync), sim.SyncConfirmedTick(&games[3].sync)) > 1300 { break }
    }
    testing.expect_value(t, matches[3].handoffs, 1)
    testing.expect(t, games[1].is_host)
    testing.expect_value(t, games[3].me, 0)        // welcomed again, in step, it asked to play and the new host admitted it into the lowest free slot (the old host's)
    testing.expect_value(t, games[3].join.state, sim_link.JoinState.DONE)
    confirmed: int = min(sim.SyncConfirmedTick(&games[1].sync), sim.SyncConfirmedTick(&games[2].sync), sim.SyncConfirmedTick(&games[3].sync))
    testing.expect(t, confirmed > 1300, "the watcher is as far as the players")
    first, ok_first := sim.SyncHash(&games[1].sync, confirmed)
    testing.expect(t, ok_first)
    for game in games[2:] {
        hash, ok := sim.SyncHash(&game.sync, confirmed)
        testing.expect(t, ok)
        testing.expect_value(t, hash, first)
    }
}

@(private = "file")
HttpRun :: struct {
    http: ^relay.HttpServer,
    stop: bool,
}

@(private = "file")
http_run :: proc(data: rawptr) {
    run: ^HttpRun = cast(^HttpRun)data
    now: i64 = 5000
    for !sync.atomic_load(&run.stop) {
        now += 5
        relay.HttpServerUpdate(run.http, now)
        time.sleep(time.Millisecond)
    }
}

// The HTTP calls of a client over a real connection: the room's secret, a handoff by the guests' secret (generation 0 to 1), a second try with a stale generation or secret is refused
@(test)
test_a_client_claims_a_room_over_http :: proc(t: ^testing.T) {
    tcp: ^relay.TcpServer = new(relay.TcpServer)
    defer free(tcp)
    http: ^relay.HttpServer = new(relay.HttpServer)
    defer free(http)
    _, tcp_ok := relay.TcpServerInit(tcp, net.IP4_Loopback, 0)
    port, http_ok := relay.HttpServerInit(http, &tcp.relay, net.IP4_Loopback, 0, "")
    testing.expect(t, tcp_ok && http_ok)
    if !tcp_ok || !http_ok { return }
    defer relay.TcpServerClose(tcp)
    defer relay.HttpServerClose(http)
    host_secret, _ := relay.RelayCreateRoom(&tcp.relay, "claimed", 1000)
    run: HttpRun = {http = http}
    worker: ^thread.Thread = thread.create_and_start_with_data(&run, http_run)
    defer { sync.atomic_store(&run.stop, true); thread.join(worker); thread.destroy(worker) }

    joined, joined_ok := HttpJoin(net.IP4_Loopback, port, "claimed")
    testing.expect(t, joined_ok)
    // a room without a host (its host is gone) is taken with the guests' secret; a generation the room has not reached is refused (409)
    _, _, _, stale_status := HttpClaim(net.IP4_Loopback, port, "claimed", joined, 1, 5)
    testing.expect_value(t, stale_status, 409)
    new_host, new_client, generation, status := HttpClaim(net.IP4_Loopback, port, "claimed", joined, 1, 0)
    testing.expect_value(t, status, 200)
    testing.expect_value(t, generation, 1)
    testing.expect(t, new_host != host_secret && new_client != joined, "new secrets")
    // the guests' old secret is worth nothing now, and the room is at generation 1
    _, _, _, old_status := HttpClaim(net.IP4_Loopback, port, "claimed", joined, 2, 1)
    testing.expect_value(t, old_status, 403)
    again, _, again_generation, again_status := HttpClaim(net.IP4_Loopback, port, "claimed", new_host, 0, 1)
    testing.expect_value(t, again_status, 200)                     // the host's own secret hands over too
    testing.expect_value(t, again_generation, 2)
    testing.expect(t, again != new_host)
    current, current_ok := HttpJoin(net.IP4_Loopback, port, "claimed")
    testing.expect(t, current_ok && current != joined, "join gives the current secret")
}
