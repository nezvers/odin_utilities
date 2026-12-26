#+build !js
package p2p

import "core:fmt"
import "core:net"
import "core:testing"

BottleneckResult :: struct {
    resent, repairs_sent, repairs_used: u64,
    delivered:    int,
    lost_to_host, lost_to_guest: u64,
    forwarded:    u64,
}

@(private = "file")
line_pump :: proc(a, b: ^Link, now: ^i64, steps: int) {
    for _ in 0 ..< steps {
        now^ += 10
        LinkUpdate(a, now^)
        LinkUpdate(b, now^)
    }
}

// Two Links on real loopback sockets with a narrow line between them (bottleneck.odin): 400 reliable messages of 200 bytes, one every 10 ms of simulated time, a line of `rate`
// and a queue of 3 kB, `rate` bytes a second and a neighbour that fills the line for a while now and then. The loss is whatever the queue does.
@(private = "file")
BottleneckRun :: proc(t: ^testing.T, repairs: bool, rate: int, cross_rate: int, cross_burst_ms: int, cross_every_ms: int) -> (result: BottleneckResult) {
    host := new(Link)
    defer free(host)
    guest := new(Link)
    defer free(guest)
    line := new(Bottleneck)
    defer free(line)
    testing.expect(t, LinkInit(host, {include_loopback = true, repairs = repairs}))
    testing.expect(t, LinkInit(guest, {include_loopback = true, repairs = repairs}))
    defer LinkClose(host)
    defer LinkClose(guest)
    testing.expect(t, BottleneckOpen(line, {address = net.IP4_Loopback, port = host.local_port}, rate, 3000, 20))
    defer BottleneckClose(line)
    line.cross_rate, line.cross_burst_ms, line.cross_every_ms = cross_rate, cross_burst_ms, cross_every_ms

    now: i64
    LinkGatherBegin(host, nil, now)
    LinkGatherBegin(guest, nil, now)
    line_pump(host, guest, &now, 2)
    LinkHost(host, "Host")
    text: [CODE_TEXT_MAX]byte
    invite_text, invite_encoded := InviteEncode(LinkMakeInvite(host), text[:])
    testing.expect(t, invite_encoded)
    invite, invite_ok := InviteDecode(invite_text)
    testing.expect(t, invite_ok)
    // the guest dials the line, not the host
    invite.candidates[0], invite.candidate_count = line.guest_side, 1
    testing.expect(t, LinkJoin(guest, invite, "Guest", now))
    reply_text: [CODE_TEXT_MAX]byte
    reply_code, reply_encoded := InviteEncode(LinkMakeInvite(guest), reply_text[:])
    testing.expect(t, reply_encoded)
    reply, reply_ok := InviteDecode(reply_code)
    testing.expect(t, reply_ok)
    reply.candidates[0], reply.candidate_count = line.host_side, 1
    _, accepted := LinkAcceptReply(host, reply, now)
    testing.expect(t, accepted)
    for _ in 0 ..< 100 {
        line_pump(host, guest, &now, 1)
        BottleneckUpdate(line, now)
        if LinkPeerCount(host) == 1 && LinkPeerCount(guest) == 1 { break }
    }
    if LinkPeerCount(host) != 1 || LinkPeerCount(guest) != 1 { return }

    TOTAL :: 400
    sent: int
    buffer: [MAX_PAYLOAD]byte
    for _ in 0 ..< 6000 {
        if sent < TOTAL {
            message: [200]byte
            message[0], message[1] = byte(sent), byte(sent >> 8)
            for i in 2 ..< len(message) { message[i] = byte(sent * 7 + i) }
            if LinkSend(host, 0, message[:], true, now) { sent += 1 }
        }
        line_pump(host, guest, &now, 1)
        BottleneckUpdate(line, now)
        for {
            _, length, ok := LinkReceive(guest, buffer[:])
            if !ok { break }
            testing.expect_value(t, length, 200)
            testing.expect_value(t, int(buffer[0]) | int(buffer[1]) << 8, result.delivered)
            result.delivered += 1
        }
        if result.delivered == TOTAL { break }
    }
    result.resent, result.repairs_sent, result.repairs_used = host.peers[0].resent, host.peers[0].repairs_sent, guest.peers[0].repairs_used
    result.lost_to_host, result.lost_to_guest = BottleneckLost(line)
    to_host, to_guest := BottleneckForwarded(line)
    result.forwarded = to_host + to_guest
    return
}

// The queue loses packets and the Link still delivers every message once, in order, with and without repairs; the numbers are printed to compare.
// A line that is too slow for the traffic (the game sends about 27 kB/s) and a line with room that a neighbour blocks in bursts are the two ways a queue loses.
@(test)
LinkDeliversOverALineThatLosesByItselfTest :: proc(t: ^testing.T) {
    Scenario :: struct { name: string, rate, cross_rate, cross_burst_ms, cross_every_ms: int }
    for scenario in ([?]Scenario{{"too slow", 20_000, 0, 0, 0}, {"blocked in bursts", 40_000, 100_000, 120, 400}}) {
        plain := BottleneckRun(t, false, scenario.rate, scenario.cross_rate, scenario.cross_burst_ms, scenario.cross_every_ms)
        testing.expect_value(t, plain.delivered, 400)
        testing.expect(t, plain.lost_to_host + plain.lost_to_guest > 0, "the queue of the line lost packets")
        fmt.printfln("%s, no repairs: %d lost by the queue (%d forwarded), %d resends", scenario.name, plain.lost_to_host + plain.lost_to_guest, plain.forwarded, plain.resent)
        if !REPAIRS { continue }
        repaired := BottleneckRun(t, true, scenario.rate, scenario.cross_rate, scenario.cross_burst_ms, scenario.cross_every_ms)
        testing.expect_value(t, repaired.delivered, 400)
        testing.expect(t, repaired.lost_to_host + repaired.lost_to_guest > 0, "the queue of the line lost packets")
        testing.expect(t, repaired.repairs_sent > 0, "repairs went out")
        fmt.printfln("%s, repairs: %d lost by the queue (%d forwarded), %d resends, %d repairs sent, %d messages came back through one", scenario.name, repaired.lost_to_host + repaired.lost_to_guest, repaired.forwarded, repaired.resent, repaired.repairs_sent, repaired.repairs_used)
    }
    if !REPAIRS { fmt.println("SKIPPED: the runs with repairs, built without them (P2P_REPAIRS=false)") }
}
