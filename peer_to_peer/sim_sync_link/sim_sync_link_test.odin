#+build !js
package sim_sync_link

import "core:fmt"
import "core:net"
import "core:time"
import "core:testing"
import p2p ".."
import sim "../sim_sync"

// Two real Links over a simulated line (delay, loss, simulated time), the same line as the sample game's test

@(private)
Datagram :: struct {
    arrives_ms: i64,
    length:     int,
    data:       [1400]byte,
}

@(private)
End :: struct {
    line:     ^Line,
    other:    ^End,
    endpoint: net.Endpoint,
    queue:    [256]Datagram,
    count:    int,
}

@(private)
Line :: struct {
    now:                      i64,
    delay_ms, loss_percent:   int,
    state:                    u32,
    ends:                     [2]End,
}

@(private)
LineSend :: proc(user: rawptr, to: net.Endpoint, data: []byte) {
    from: ^End = cast(^End)user
    line: ^Line = from.line
    line.state = line.state * 1664525 + 1013904223
    if to != from.other.endpoint || int(line.state >> 16) % 100 < line.loss_percent || from.other.count >= len(from.other.queue) { return }
    slot: ^Datagram = &from.other.queue[from.other.count]
    from.other.count += 1
    slot.arrives_ms = line.now + i64(line.delay_ms + int(line.state >> 8) % 20)
    slot.length = copy(slot.data[:], data)
}

@(private)
LineReceive :: proc(user: rawptr, buffer: []byte) -> (length: int, from: net.Endpoint, ok: bool) {
    end: ^End = cast(^End)user
    for i in 0 ..< end.count {
        if end.queue[i].arrives_ms > end.line.now { continue }
        length = copy(buffer, end.queue[i].data[:end.queue[i].length])
        end.count -= 1
        end.queue[i] = end.queue[end.count]
        return length, end.other.endpoint, true
    }
    return
}

@(test)
SyncOverLinkTest :: proc(t: ^testing.T) {
    line := new(Line)
    defer free(line)
    line.delay_ms = 60
    links: [2]^p2p.Link = {new(p2p.Link), new(p2p.Link)}
    defer { free(links[0]); free(links[1]) }
    for &end, i in line.ends {
        end.line = line
        end.endpoint = {address = net.IP4_Address{10, 0, 0, u8(i + 1)}, port = 4000 + i}
        end.other = &line.ends[1 - i]
        p2p.LinkInitTransport(links[i], {user = &end, send = LineSend, receive = LineReceive}, 4000 + i)
        p2p.LinkAddCandidate(links[i], end.endpoint)
    }
    p2p.LinkHost(links[0], "a")
    testing.expect(t, p2p.LinkJoin(links[1], p2p.LinkMakeInvite(links[0]), "b", line.now))
    _, accepted := p2p.LinkAcceptReply(links[0], p2p.LinkMakeInvite(links[1]), line.now)
    testing.expect(t, accepted)
    for _ in 0 ..< 60 {
        line.now += 16
        p2p.LinkUpdate(links[0], line.now)
        p2p.LinkUpdate(links[1], line.now)
    }
    // the peer index each side has for the other
    peer_of_a: int = -1
    peer_of_b: int = -1
    for i in 0 ..< p2p.MAX_PEERS {
        if links[1].peers[i].state == .CONNECTED { peer_of_a = i }
        if links[0].peers[i].state == .CONNECTED { peer_of_b = i }
    }
    testing.expect(t, peer_of_a >= 0 && peer_of_b >= 0, "connected")

    syncs: [2]^sim.TestSync32 = {new(sim.TestSync32), new(sim.TestSync32)}
    defer { free(syncs[0]); free(syncs[1]) }
    for s in syncs { sim.SyncInit(s, sim.TestWorld{random = 12345}, sim.TestStep) }
    nets: [2][p2p.MAX_PEERS]sim.SyncNet
    for i in 0 ..< 2 { for &n in nets[i] { sim.SyncNetInit(&n, 0, 0) } }
    // a (links[0]) plays players 0 and 2, b plays 1; each net is indexed by that side's peer index of the other
    sim.SyncNetInit(&nets[1][peer_of_a], 0b010, 0b101)
    sim.SyncNetInit(&nets[0][peer_of_b], 0b101, 0b010)

    DELAY :: 2
    UNTIL :: 200
    for tick in 0 ..< DELAY {
        sim.SyncInput(syncs[0], 0, tick, sim.TestPress(0, tick)); sim.SyncInput(syncs[0], 2, tick, sim.TestPress(2, tick))
        sim.SyncInput(syncs[1], 1, tick, sim.TestPress(1, tick))
    }
    line.loss_percent = 15
    frames: int
    for frames = 0; frames < 4000; frames += 1 {
        if sim.SyncConfirmedTick(syncs[0]) >= UNTIL && sim.SyncConfirmedTick(syncs[1]) >= UNTIL { break }
        line.now += 16
        p2p.LinkUpdate(links[0], line.now)
        p2p.LinkUpdate(links[1], line.now)
        if sim.SyncCanAdvance(syncs[0]) {
            sim.SyncInputLocal(syncs[0], 0, sim.TestPress(0, syncs[0].tick + DELAY), DELAY)
            sim.SyncInputLocal(syncs[0], 2, sim.TestPress(2, syncs[0].tick + DELAY), DELAY)
            sim.SyncAdvance(syncs[0])
        }
        if sim.SyncCanAdvance(syncs[1]) {
            sim.SyncInputLocal(syncs[1], 1, sim.TestPress(1, syncs[1].tick + DELAY), DELAY)
            sim.SyncAdvance(syncs[1])
        }
        SyncLinkPump(syncs[0], links[0], nets[0][:], line.now)
        SyncLinkPump(syncs[1], links[1], nets[1][:], line.now)
    }
    testing.expect(t, frames < 4000, "both confirmed the ticks")
    want := sim.TestReference(UNTIL + 1)
    hash_a, ok_a := sim.SyncHash(syncs[0], UNTIL)
    hash_b, ok_b := sim.SyncHash(syncs[1], UNTIL)
    testing.expect(t, ok_a && ok_b, "hashes in the ring")
    testing.expect_value(t, hash_a, want)
    testing.expect_value(t, hash_b, want)
    testing.expect_value(t, nets[0][peer_of_b].desync_tick, -1)
    testing.expect_value(t, nets[1][peer_of_a].desync_tick, -1)
}

// The same sync over real UDP sockets on the loopback: the code that the simulated line cannot reach (socket
// buffers, real datagram sizes, the Link's real send path).
@(test)
SyncOverLoopbackSocketsTest :: proc(t: ^testing.T) {
    links: [2]^p2p.Link = {new(p2p.Link), new(p2p.Link)}
    defer { free(links[0]); free(links[1]) }
    for l in links {
        if !p2p.LinkInit(l, {include_loopback = true}) {
            fmt.println("SKIPPED: no UDP socket on the loopback")
            return
        }
    }
    defer { p2p.LinkClose(links[0]); p2p.LinkClose(links[1]) }
    now: i64
    pump :: proc(links: [2]^p2p.Link, now: ^i64) {
        now^ += 10
        p2p.LinkUpdate(links[0], now^)
        p2p.LinkUpdate(links[1], now^)
        // protocol time is fake, the datagrams need a moment of real time
        time.sleep(time.Millisecond)
    }
    p2p.LinkGatherBegin(links[0], nil, now)
    p2p.LinkGatherBegin(links[1], nil, now)
    for _ in 0 ..< 5 { pump(links, &now) }
    testing.expect(t, p2p.LinkGathered(links[0]) && p2p.LinkGathered(links[1]))
    p2p.LinkHost(links[0], "a")
    testing.expect(t, p2p.LinkJoin(links[1], p2p.LinkMakeInvite(links[0]), "b", now))
    _, accepted := p2p.LinkAcceptReply(links[0], p2p.LinkMakeInvite(links[1]), now)
    testing.expect(t, accepted)
    for _ in 0 ..< 80 { pump(links, &now) }
    peer_of_a: int = -1
    peer_of_b: int = -1
    for i in 0 ..< p2p.MAX_PEERS {
        if links[1].peers[i].state == .CONNECTED { peer_of_a = i }
        if links[0].peers[i].state == .CONNECTED { peer_of_b = i }
    }
    if !testing.expect(t, peer_of_a >= 0 && peer_of_b >= 0, "connected") { return }

    syncs: [2]^sim.TestSync32 = {new(sim.TestSync32), new(sim.TestSync32)}
    defer { free(syncs[0]); free(syncs[1]) }
    for s in syncs { sim.SyncInit(s, sim.TestWorld{random = 12345}, sim.TestStep) }
    nets: [2][p2p.MAX_PEERS]sim.SyncNet
    for i in 0 ..< 2 { for &n in nets[i] { sim.SyncNetInit(&n, 0, 0) } }
    sim.SyncNetInit(&nets[1][peer_of_a], 0b010, 0b101)
    sim.SyncNetInit(&nets[0][peer_of_b], 0b101, 0b010)
    DELAY :: 2
    UNTIL :: 300
    for tick in 0 ..< DELAY {
        sim.SyncInput(syncs[0], 0, tick, sim.TestPress(0, tick)); sim.SyncInput(syncs[0], 2, tick, sim.TestPress(2, tick))
        sim.SyncInput(syncs[1], 1, tick, sim.TestPress(1, tick))
    }
    frames: int
    for frames = 0; frames < 3000; frames += 1 {
        if sim.SyncConfirmedTick(syncs[0]) >= UNTIL && sim.SyncConfirmedTick(syncs[1]) >= UNTIL { break }
        pump(links, &now)
        for i in 0 ..< 2 {
            if sim.SyncCanAdvance(syncs[i]) {
                if i == 0 { sim.SyncInputLocal(syncs[0], 0, sim.TestPress(0, syncs[0].tick + DELAY), DELAY); sim.SyncInputLocal(syncs[0], 2, sim.TestPress(2, syncs[0].tick + DELAY), DELAY) } else { sim.SyncInputLocal(syncs[1], 1, sim.TestPress(1, syncs[1].tick + DELAY), DELAY) }
                sim.SyncAdvance(syncs[i])
            }
            SyncLinkPump(syncs[i], links[i], nets[i][:], now)
        }
    }
    testing.expect(t, frames < 3000, "both confirmed the ticks")
    want := sim.TestReference(UNTIL + 1)
    hash_a, ok_a := sim.SyncHash(syncs[0], UNTIL)
    hash_b, ok_b := sim.SyncHash(syncs[1], UNTIL)
    testing.expect(t, ok_a && ok_b)
    testing.expect_value(t, hash_a, want)
    testing.expect_value(t, hash_b, want)
}

// A spectator joins three members' match 700 ticks in: its donor sends the checkpoint world and the inputs since, a second member only reports the chain head, and then the
// newcomer takes the live packets and ends in step. Real sockets on the loopback, a star (a Link is a host with guests): no other member is reachable, so no referee.
@(test)
LateJoinOverLinkTest :: proc(t: ^testing.T) {
    links: [3]^p2p.Link
    for &l in links { l = new(p2p.Link) }
    defer { for l in links { free(l) } }
    for l in links {
        if !p2p.LinkInit(l, {include_loopback = true}) {
            fmt.println("SKIPPED: no UDP socket on the loopback")
            return
        }
    }
    defer { for l in links { p2p.LinkClose(l) } }
    now: i64
    pump :: proc(links: [3]^p2p.Link, now: ^i64) {
        now^ += 10
        for l in links { p2p.LinkUpdate(l, now^) }
        time.sleep(time.Millisecond)
    }
    for l in links { p2p.LinkGatherBegin(l, nil, now) }
    for _ in 0 ..< 5 { pump(links, &now) }
    // 1 and 2 join 0, 2 joins 1 too: every pair is connected
    p2p.LinkHost(links[0], "m")
    connect :: proc(t: ^testing.T, host, guest: ^p2p.Link, now: i64) {
        testing.expect(t, p2p.LinkJoin(guest, p2p.LinkMakeInvite(host), "g", now))
        _, accepted := p2p.LinkAcceptReply(host, p2p.LinkMakeInvite(guest), now)
        testing.expect(t, accepted)
    }
    connect(t, links[0], links[1], now)
    connect(t, links[0], links[2], now)
    for _ in 0 ..< 100 { pump(links, &now) }
    peer_of :: proc(from, to: ^p2p.Link) -> int {
        for i in 0 ..< p2p.MAX_PEERS { if from.peers[i].state == .CONNECTED && from.peers[i].id == to.id { return i } }
        return -1
    }
    // a = 0 plays players 0 and 2, b = 1 plays player 1, c = 2 plays none
    a_b, a_c := peer_of(links[0], links[1]), peer_of(links[0], links[2])
    b_a := peer_of(links[1], links[0])
    c_a := peer_of(links[2], links[0])
    if !testing.expect(t, a_b >= 0 && a_c >= 0 && b_a >= 0 && c_a >= 0, "connected") { return }
    syncs: [3]^sim.TestSync32
    for &s in syncs { s = new(sim.TestSync32) }
    defer { for s in syncs { free(s) } }
    for s, i in syncs { sim.SyncInit(s, i == 2 ? sim.TestWorld{} : sim.TestWorld{random = 12345}, sim.TestStep) }
    nets: [3][p2p.MAX_PEERS]sim.SyncNet
    for i in 0 ..< 3 { for &n in nets[i] { sim.SyncNetInit(&n, 0, 0) } }
    sim.SyncNetInit(&nets[0][a_b], 0b101, 0b010)
    sim.SyncNetInit(&nets[1][b_a], 0b010, 0b101)
    sim.SyncNetInit(&nets[0][a_c], 0b111, 0)         // the host forwards the guest b to the spectator as its own
    sim.SyncNetInit(&nets[2][c_a], 0, 0b111)

    joins: [3]^Join
    worlds: [3]^sim.TestWorld
    scratch: [3][64]byte
    for i in 0 ..< 3 {
        joins[i], worlds[i] = new(Join), new(sim.TestWorld)
        JoinInit(joins[i], worlds[i], scratch[i][:])
    }
    defer { for i in 0 ..< 3 { free(joins[i]); free(worlds[i]) } }

    DELAY :: 2
    for tick in 0 ..< DELAY {
        sim.SyncInput(syncs[0], 0, tick, sim.TestPress(0, tick)); sim.SyncInput(syncs[0], 2, tick, sim.TestPress(2, tick))
        sim.SyncInput(syncs[1], 1, tick, sim.TestPress(1, tick))
    }
    UNTIL :: 1000
    started := false
    frames: int
    for frames = 0; frames < 8000; frames += 1 {
        confirmed_c := sim.SyncConfirmedTick(syncs[2])
        if started && joins[2].state == .DONE && confirmed_c >= UNTIL { break }
        if started && joins[2].state == .FAILED { break }
        pump(links, &now)
        if !started && sim.SyncConfirmedTick(syncs[0]) >= 700 && sim.SyncConfirmedTick(syncs[1]) >= 700 {
            JoinStart(joins[2], c_a, 0)
            started = true
        }
        for i in 0 ..< 3 {
            can := sim.SyncCanAdvance(syncs[i]) && (i < 2 || joins[2].state == .DONE)
            if can {
                if i == 0 { sim.SyncInputLocal(syncs[0], 0, sim.TestPress(0, syncs[0].tick + DELAY), DELAY); sim.SyncInputLocal(syncs[0], 2, sim.TestPress(2, syncs[0].tick + DELAY), DELAY) }
                if i == 1 { sim.SyncInputLocal(syncs[1], 1, sim.TestPress(1, syncs[1].tick + DELAY), DELAY) }
                sim.SyncAdvance(syncs[i])
            }
            SyncLinkPump(syncs[i], links[i], nets[i][:], now, joins[i])
        }
    }
    testing.expect_value(t, joins[2].state, JoinState.DONE)
    testing.expect_value(t, joins[2].fault, JoinFault.NONE)
    at := sim.SyncConfirmedTick(syncs[2])
    testing.expect(t, at >= UNTIL, "the newcomer is in step")
    want := sim.TestReference(UNTIL + 1)
    for s in syncs {
        got, ok := sim.SyncHash(s, UNTIL)
        testing.expect(t, ok)
        testing.expect_value(t, got, want)
    }
    testing.expect_value(t, nets[2][c_a].desync_tick, -1)
}
