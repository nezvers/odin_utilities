#+build !js
package relay_link

import "core:net"
import "core:testing"
import "core:time"
import p2p "../"
import demo "../demo_common"
import relay "../relay"
import sim "../sim_sync"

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
