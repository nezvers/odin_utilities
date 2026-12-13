#+build !js
package p2p

// The direct channel with a fake driver: two links that only know the relay of the simulation (as two pages do) open a channel through
// it, move onto it, and come back when it dies.

import "core:net"
import "core:testing"

FakeRtc :: struct {
    other: ^FakeRtc,
    handle: i32,                    // of the current attempt, 0: closed
    opened: int,
    remote_ok: bool,                // got the other side's description
    broken: bool,                   // the channel reports itself closed
    swallowing: bool,               // it says open and carries nothing
    never_opens: bool,
    queue: [64][1100]byte,
    lengths: [64]int,
    count: int,
    carried: int,
}

// A description as long as a real one with many candidates: it needs several pieces
FAKE_SDP_LENGTH :: 2500

fake_sdp_byte :: proc(i: int, offer: bool) -> byte {
    return byte(i * 7 + (1 if offer else 2))
}

fake_driver :: proc(fake: ^FakeRtc) -> RtcDriver {
    check :: proc(fake: ^FakeRtc, description: []byte, offer: bool) -> bool {
        if len(description) != FAKE_SDP_LENGTH {
            return false
        }
        for value, i in description {
            if value != fake_sdp_byte(i, offer) {
                return false
            }
        }
        return true
    }
    return {
        user = fake,
        open = proc(user: rawptr, offer: []byte) -> i32 {
            fake: ^FakeRtc = cast(^FakeRtc)user
            fake.opened += 1
            fake.handle = i32(fake.opened)
            fake.count = 0
            fake.remote_ok = len(offer) > 0 && check(fake, offer, true)
            return fake.handle
        },
        local = proc(user: rawptr, handle: i32, buffer: []byte) -> int {
            fake: ^FakeRtc = cast(^FakeRtc)user
            offer: bool = !fake.remote_ok          // the answering side has the offer already
            for i in 0 ..< FAKE_SDP_LENGTH {
                buffer[i] = fake_sdp_byte(i, offer)
            }
            return FAKE_SDP_LENGTH
        },
        answer = proc(user: rawptr, handle: i32, description: []byte) {
            fake: ^FakeRtc = cast(^FakeRtc)user
            fake.remote_ok = check(fake, description, false)
        },
        state = proc(user: rawptr, handle: i32) -> RtcState {
            fake: ^FakeRtc = cast(^FakeRtc)user
            if fake.broken {
                return .CLOSED
            }
            return .OPEN if !fake.never_opens && fake.remote_ok && fake.other.remote_ok && fake.other.handle != 0 else .CONNECTING
        },
        send = proc(user: rawptr, handle: i32, data: []byte) {
            fake: ^FakeRtc = cast(^FakeRtc)user
            other: ^FakeRtc = fake.other
            if fake.broken || fake.swallowing || other.handle == 0 || other.count >= len(other.queue) {
                return
            }
            other.lengths[other.count] = copy(other.queue[other.count][:], data)
            other.count += 1
            fake.carried += 1
        },
        receive = proc(user: rawptr, handle: i32, buffer: []byte) -> int {
            fake: ^FakeRtc = cast(^FakeRtc)user
            if fake.count == 0 {
                return 0
            }
            length: int = copy(buffer, fake.queue[0][:fake.lengths[0]])
            for i in 1 ..< fake.count {
                fake.queue[i - 1], fake.lengths[i - 1] = fake.queue[i], fake.lengths[i]
            }
            fake.count -= 1
            return length
        },
        close = proc(user: rawptr, handle: i32) {
            fake: ^FakeRtc = cast(^FakeRtc)user
            fake.handle, fake.remote_ok, fake.count = 0, false, 0
        },
    }
}

RtcPair :: struct {
    sim: ^Sim,
    a, b: ^Link,
    fake: [2]FakeRtc,
    now: i64,
}

// Two links without a single address, as two pages: only the relay, plus the fake channel when `channel`.
rtc_pair :: proc(t: ^testing.T, channel_a, channel_b: bool) -> ^RtcPair {
    pair: ^RtcPair = new(RtcPair)
    pair.sim = new(Sim)
    SimInit(pair.sim)
    pair.a = SimLink(SimAddHost(pair.sim, SimAddNat(pair.sim, SimConfigOf(.FULL_CONE))))
    pair.b = SimLink(SimAddHost(pair.sim, SimAddNat(pair.sim, SimConfigOf(.FULL_CONE))))
    pair.fake[0].other, pair.fake[1].other = &pair.fake[1], &pair.fake[0]
    if channel_a {
        LinkRtcDriver(pair.a, fake_driver(&pair.fake[0]))
    }
    if channel_b {
        LinkRtcDriver(pair.b, fake_driver(&pair.fake[1]))
    }
    testing.expect(t, SimConnectDerp(pair.sim, pair.a, pair.b, &pair.now, .ONLY) >= 0)
    return pair
}

rtc_pair_free :: proc(pair: ^RtcPair) {
    free(pair.a)
    free(pair.b)
    free(pair.sim)
    free(pair)
}

// Sends `count` reliable messages each way over `steps` of 10 ms and returns how many arrived.
rtc_chat :: proc(pair: ^RtcPair, count, steps: int) -> (arrived: int) {
    sent_a, sent_b: int
    buffer: [MAX_PAYLOAD]byte
    for _ in 0 ..< steps {
        if sent_a < count && LinkSend(pair.a, 0, buffer[:100], true, pair.now) {
            sent_a += 1
        }
        if sent_b < count && LinkSend(pair.b, 0, buffer[:100], true, pair.now) {
            sent_b += 1
        }
        SimPump(pair.a, pair.b, &pair.now, 1)
        for link in ([?]^Link{pair.a, pair.b}) {
            for {
                _, _, ok := LinkReceive(link, buffer[:])
                if !ok {
                    break
                }
                arrived += 1
            }
        }
    }
    return
}

@(test)
RtcMovesTheConnectionAndBackTest :: proc(t: ^testing.T) {
    pair: ^RtcPair = rtc_pair(t, true, true)
    defer rtc_pair_free(pair)
    SimPump(pair.a, pair.b, &pair.now, 400)
    testing.expect_value(t, LinkPeerPath(pair.a, 0), PeerPath.DIRECT)
    testing.expect_value(t, LinkPeerPath(pair.b, 0), PeerPath.DIRECT)

    // the traffic is on the channel, not on the relay
    relayed, carried: int = pair.sim.derp_relayed, pair.fake[0].carried
    testing.expect_value(t, rtc_chat(pair, 50, 200), 100)
    testing.expect_value(t, pair.sim.derp_relayed, relayed)
    testing.expect(t, pair.fake[0].carried > carried + 50)

    // it dies without a word: back to the relay, nothing is lost
    pair.fake[0].swallowing, pair.fake[1].swallowing = true, true
    testing.expect_value(t, rtc_chat(pair, 20, 600), 40)
    testing.expect_value(t, LinkPeerPath(pair.a, 0), PeerPath.RELAY)
    testing.expect_value(t, LinkPeerPath(pair.b, 0), PeerPath.RELAY)

    // it carries again: back to the channel
    pair.fake[0].swallowing, pair.fake[1].swallowing = false, false
    SimPump(pair.a, pair.b, &pair.now, 200)
    testing.expect_value(t, LinkPeerPath(pair.a, 0), PeerPath.DIRECT)
    testing.expect_value(t, LinkPeerPath(pair.b, 0), PeerPath.DIRECT)

    // it reports that it closed: the relay at once, and a new channel after a pause
    opened: int = pair.fake[0].opened + pair.fake[1].opened
    pair.fake[0].broken, pair.fake[1].broken = true, true
    SimPump(pair.a, pair.b, &pair.now, 2)
    testing.expect_value(t, LinkPeerPath(pair.a, 0), PeerPath.RELAY)
    testing.expect_value(t, LinkPeerPath(pair.b, 0), PeerPath.RELAY)
    testing.expect_value(t, rtc_chat(pair, 20, 100), 40)
    pair.fake[0].broken, pair.fake[1].broken = false, false
    SimPump(pair.a, pair.b, &pair.now, (RTC_RETRY_MS + 3000) / 10)
    testing.expect_value(t, LinkPeerPath(pair.a, 0), PeerPath.DIRECT)
    testing.expect_value(t, LinkPeerPath(pair.b, 0), PeerPath.DIRECT)
    testing.expect_value(t, pair.fake[0].opened + pair.fake[1].opened, opened + 2)
}

@(test)
RtcGivesUpAndStaysOnTheRelayTest :: proc(t: ^testing.T) {
    // a channel that never opens, and a peer that has none at all (a desktop program)
    for with_other in ([?]bool{true, false}) {
        pair: ^RtcPair = rtc_pair(t, true, with_other)
        defer rtc_pair_free(pair)
        pair.fake[0].never_opens, pair.fake[1].never_opens = true, true
        arrived: int = rtc_chat(pair, 100, (RTC_TIMEOUT_MS + RTC_RETRY_MS) * (RTC_ATTEMPTS + 2) / 10)
        testing.expect_value(t, arrived, 200)
        testing.expect_value(t, LinkPeerPath(pair.a, 0), PeerPath.RELAY)
        testing.expect_value(t, LinkPeerPath(pair.b, 0), PeerPath.RELAY)
        testing.expect(t, pair.fake[0].opened <= RTC_ATTEMPTS && pair.fake[1].opened <= RTC_ATTEMPTS)
        testing.expect_value(t, pair.fake[0].handle, 0)
    }
}

// Leaving is heard at once, over the relay and over the channel (a goodbye that came only after the silence limit would take 8 s).
@(test)
RtcLeavingIsHeardAtOnceTest :: proc(t: ^testing.T) {
    for channel in ([?]bool{false, true}) {
        pair: ^RtcPair = rtc_pair(t, channel, channel)
        defer rtc_pair_free(pair)
        SimPump(pair.a, pair.b, &pair.now, 400)
        testing.expect_value(t, LinkPeerPath(pair.a, 0), PeerPath.DIRECT if channel else PeerPath.RELAY)
        LinkClose(pair.a)
        for _ in 0 ..< 10 {
            pair.now += 10
            LinkUpdate(pair.b, pair.now)
        }
        testing.expect_value(t, pair.b.peers[0].state, PeerState.LOST)
    }
}

// An offer, as the other side of `slot` 0 would seal it: one piece of one byte, enough to start (and here fail) an attempt.
rtc_offer :: proc(pair: ^RtcPair, from: ^Link, to: net.Endpoint, generation: u8, relay: bool) {
    body: [RTC_HEADER + 1]byte = {u8(RtcSignal.OFFER), generation, 0, 1, 0, 1, 'x'}
    LinkSendPacket(from, &from.peers[0], to, .RTC, body[:], nil, relay)
}

// A description that comes through the channel itself could close that channel while it is being read; they only ever travel by the relay,
// so one from the channel is not looked at. (With the desktop's driver it ended the program.)
@(test)
RtcIgnoresDescriptionsFromTheChannelTest :: proc(t: ^testing.T) {
    pair: ^RtcPair = rtc_pair(t, true, true)
    defer rtc_pair_free(pair)
    SimPump(pair.a, pair.b, &pair.now, 800)
    testing.expect_value(t, LinkPeerPath(pair.a, 0), PeerPath.DIRECT)
    answerer: int = 0 if pair.a.id > pair.b.id else 1
    links: [2]^Link = {pair.a, pair.b}
    opened, handle := pair.fake[answerer].opened, pair.fake[answerer].handle
    rtc_offer(pair, links[1 - answerer], RtcEndpoint(0), links[answerer].rtc.peers[0].generation + 1, false)
    SimPump(pair.a, pair.b, &pair.now, 5)
    testing.expect_value(t, pair.fake[answerer].opened, opened)
    testing.expect_value(t, pair.fake[answerer].handle, handle)
}

// Every new attempt costs keys and sends packets to addresses the other side names: a peer cannot ask for them one after another.
@(test)
RtcLimitsNewAttemptsTest :: proc(t: ^testing.T) {
    pair: ^RtcPair = rtc_pair(t, true, true)
    defer rtc_pair_free(pair)
    SimPump(pair.a, pair.b, &pair.now, 800)
    answerer: int = 0 if pair.a.id > pair.b.id else 1
    links: [2]^Link = {pair.a, pair.b}
    opened: int = pair.fake[answerer].opened
    generation: u8 = links[answerer].rtc.peers[0].generation
    for i in 1 ..= 10 {
        rtc_offer(pair, links[1 - answerer], DerpEndpoint(0), generation + u8(i), true)
        SimPump(pair.a, pair.b, &pair.now, 10)
    }
    testing.expect_value(t, pair.fake[answerer].opened, opened + 1)
}

// The same offer again, after the attempt it made has failed, is a new attempt too and waits its turn
@(test)
RtcLimitsRepeatedOffersTest :: proc(t: ^testing.T) {
    pair: ^RtcPair = rtc_pair(t, true, true)
    defer rtc_pair_free(pair)
    SimPump(pair.a, pair.b, &pair.now, 800)
    answerer: int = 0 if pair.a.id > pair.b.id else 1
    links: [2]^Link = {pair.a, pair.b}
    pair.fake[answerer].broken = true
    opened: int = pair.fake[answerer].opened
    generation: u8 = links[answerer].rtc.peers[0].generation + 1
    for _ in 0 ..< 30 {
        rtc_offer(pair, links[1 - answerer], DerpEndpoint(0), generation, true)
        SimPump(pair.a, pair.b, &pair.now, 4)
    }
    testing.expect_value(t, pair.fake[answerer].opened, opened + 1)
}
