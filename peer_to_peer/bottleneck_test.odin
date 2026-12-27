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
BottleneckRun :: proc(t: ^testing.T, repairs: bool, rate: int, queue_bytes: int, cross_rate: int, cross_burst_ms: int, cross_every_ms: int) -> (result: BottleneckResult) {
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
    // the repairs need the loss measured by the probes: both runs probe, so that what differs is the repairs
    LinkProbeSet(host, PROBE_DEFAULT_MS)
    LinkProbeSet(guest, PROBE_DEFAULT_MS)
    testing.expect(t, BottleneckOpen(line, {address = net.IP4_Loopback, port = host.local_port}, rate, queue_bytes, 20))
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
// Three lines: one too slow for the traffic (the game sends about 27 kB/s) and one that a neighbour blocks in long bursts are full lines, where the queue grows (the round trip with
// it) and repairs would only be more packets for it: they must rest, and the loss must be no worse than without them. One with room and a small queue, which a neighbour overflows for
// a moment now and then, is the loss repairs are for: they go out there.
@(test)
LinkDeliversOverALineThatLosesByItselfTest :: proc(t: ^testing.T) {
    Scenario :: struct { name: string, rate, queue_bytes, cross_rate, cross_burst_ms, cross_every_ms: int, repairs_expected: bool }
    for scenario in ([?]Scenario{
        {"too slow", 20_000, 3000, 0, 0, 0, false},
        {"blocked in long bursts", 40_000, 3000, 100_000, 120, 400, false},
        {"short overflows, room to spare", 80_000, 700, 400_000, 20, 250, true},
    }) {
        // loopback sockets deliver when the kernel gets to it, so a busy computer changes which packets meet a full queue: the claims are about what happens, so a run that misses one is made again (twice at most) before the test fails
        ATTEMPTS :: 3
        for attempt in 0 ..< ATTEMPTS {
            last := attempt == ATTEMPTS - 1
            good: bool = true
            check :: proc(t: ^testing.T, last: bool, good: ^bool, ok: bool, message: string, args: ..any) {
                if !ok { good^ = false }
                if !ok && last { testing.expectf(t, false, message, ..args) }
            }
            plain := BottleneckRun(t, false, scenario.rate, scenario.queue_bytes, scenario.cross_rate, scenario.cross_burst_ms, scenario.cross_every_ms)
            lost_plain := plain.lost_to_host + plain.lost_to_guest
            check(t, last, &good, plain.delivered == 400, "plain run delivered %d of 400", plain.delivered)
            check(t, last, &good, lost_plain > 0, "the queue of the line lost packets")
            fmt.printfln("%s, no repairs: %d lost by the queue (%d forwarded), %d resends", scenario.name, lost_plain, plain.forwarded, plain.resent)
            if !REPAIRS { break }
            repaired := BottleneckRun(t, true, scenario.rate, scenario.queue_bytes, scenario.cross_rate, scenario.cross_burst_ms, scenario.cross_every_ms)
            lost := repaired.lost_to_host + repaired.lost_to_guest
            check(t, last, &good, repaired.delivered == 400, "repaired run delivered %d of 400", repaired.delivered)
            fmt.printfln("%s, repairs: %d lost by the queue (%d forwarded), %d resends, %d repairs sent, %d messages came back through one", scenario.name, lost, repaired.forwarded, repaired.resent, repaired.repairs_sent, repaired.repairs_used)
            if scenario.repairs_expected {
                check(t, last, &good, repaired.repairs_sent > 0, "repairs went out")
                check(t, last, &good, repaired.repairs_used > 0, "a message came back through a repair")
                check(t, last, &good, repaired.resent < plain.resent, "fewer resends with repairs: %d against %d", repaired.resent, plain.resent)
            } else {
                // a full line: the repairs rest, and what the queue loses is what it lost without them
                check(t, last, &good, repaired.repairs_sent <= 20, "repairs on a full line: %d", repaired.repairs_sent)
                check(t, last, &good, lost <= lost_plain + lost_plain / 4, "repairs made the queue lose more: %d against %d", lost, lost_plain)
            }
            if good { break }
        }
    }
    if !REPAIRS { fmt.println("SKIPPED: the runs with repairs, built without them (P2P_REPAIRS=false)") }
}
