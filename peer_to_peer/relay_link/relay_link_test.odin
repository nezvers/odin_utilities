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

// The host disappears for good. The relay keeps the room (its guests wait), the elected guest claims it (generation 1), hosts on a new Link, the other guest follows onto
// a new Link, and the match goes on without the first player, the same world on both.
@(test)
test_the_match_goes_on_with_a_guest_as_the_new_host :: proc(t: ^testing.T) {
    server: ^relay.TcpServer = new(relay.TcpServer)
    defer free(server)
    port, bound := relay.TcpServerInit(server, net.IP4_Loopback, 0)
    testing.expect(t, bound)
    if !bound { return }
    defer relay.TcpServerClose(server)
    now: i64 = 1000
    host_secret, _ := relay.RelayCreateRoom(&server.relay, "match6", now)
    client_secret, _ := relay.RelayJoin(&server.relay, "match6")
    clients: [3]^Client
    links: [3]^p2p.Link
    spare_clients: [3]^Client                          // the clients and Links of the handoff
    spare_links: [3]^p2p.Link
    for i in 0 ..< 3 {
        clients[i], links[i] = new(Client), new(p2p.Link)
        spare_clients[i], spare_links[i] = new(Client), new(p2p.Link)
    }
    // `clients` and `links` change places with the spare ones at the handoff: free what was allocated
    owned_clients, owned_links := clients, links
    defer { for i in 0 ..< 3 { ClientClose(owned_clients[i]); ClientClose(spare_clients[i]); free(owned_clients[i]); free(owned_links[i]); free(spare_clients[i]); free(spare_links[i]) } }
    testing.expect(t, ClientOpenHost(clients[0], links[0], net.IP4_Loopback, port, "match6", host_secret))
    alive: [3]bool = {true, true, true}
    step :: proc(server: ^relay.TcpServer, clients: ^[3]^Client, links: ^[3]^p2p.Link, alive: ^[3]bool, now: ^i64) {
        now^ += 16
        relay.TcpServerUpdate(server, now^)
        for i in 0 ..< 3 {
            if alive[i] && clients[i].room_length > 0 && !clients[i].stopped {
                ClientUpdate(clients[i], links[i], now^)
                p2p.LinkUpdate(links[i], now^)
            }
        }
        time.sleep(time.Millisecond)
    }
    for guest in 1 ..= 2 {
        testing.expect(t, ClientOpenGuest(clients[guest], links[guest], net.IP4_Loopback, port, "match6", client_secret))
        for _ in 0 ..< 300 {
            step(server, &clients, &links, &alive, &now)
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
    play :: proc(games: [3]^demo.Rollback, alive: [3]bool, frame: int, now: i64) {
        pattern := [?]demo.Buttons{demo.RIGHT, demo.DOWN, demo.LEFT, demo.UP, demo.RIGHT | demo.DOWN, demo.LEFT | demo.UP}
        for game, i in games {
            if alive[i] { demo.rollback_update(game, pattern[(frame / (30 + 7 * i) + i) % len(pattern)], 0.016, now) }
        }
    }
    for frame in 0 ..< 300 {
        step(server, &clients, &links, &alive, &now)
        play(games, alive, frame, now)
    }
    // the host's computer is gone: its relay connection ends, its Link goes silent
    ClientClose(clients[0])
    alive[0] = false
    migrated: [3]bool
    new_client_secret: relay.Secret
    generation: int = -1
    for frame in 300 ..< 2500 {
        step(server, &clients, &links, &alive, &now)
        play(games, alive, frame, now)
        for guest in 1 ..= 2 {
            if migrated[guest] || !demo.rollback_host_lost(games[guest]) { continue }
            if demo.rollback_next_host(games[guest]) == guest {
                // the elected guest: claim the room, host on a new Link
                new_host_secret, new_secret, claimed_generation, fault := relay.RelayClaim(&server.relay, "match6", client_secret, u32(guest), 0, now)
                testing.expect_value(t, fault, relay.Fault.NONE)
                testing.expect_value(t, claimed_generation, 1)
                new_client_secret, generation = new_secret, claimed_generation
                ClientClose(clients[guest])
                testing.expect(t, ClientOpenHost(spare_clients[guest], spare_links[guest], net.IP4_Loopback, port, "match6", new_host_secret))
                clients[guest], links[guest] = spare_clients[guest], spare_links[guest]
                if !demo.rollback_become_host(games[guest], links[guest]) {
                    testing.expect(t, false, "no checkpoint to hand over")
                    return
                }
                migrated[guest] = true
            } else if generation >= 0 {
                // the others, once the room is handed over: a new Link for the new host
                ClientAttach(clients[guest], spare_links[guest], new_client_secret)
                links[guest] = spare_links[guest]
                testing.expect(t, demo.rollback_follow(games[guest], links[guest]))
                migrated[guest] = true
            }
        }
        if migrated[1] && migrated[2] && frame > 1500 { break }
    }
    testing.expect(t, migrated[1] && migrated[2], "both guests switched")
    for frame in 0 ..< 600 {
        step(server, &clients, &links, &alive, &now)
        play(games, alive, 2500 + frame, now)
    }
    a, b := &games[1].sync, &games[2].sync
    testing.expect(t, games[1].is_host && !games[2].is_host)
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
