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
