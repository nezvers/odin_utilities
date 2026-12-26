package main

// How late messages arrive, on a simulated line: two Links over an in memory transport with a set delay, jitter and loss, on simulated time (the same numbers every run, no network).
//
//     odin run peer_to_peer/tool/bench
//
// Each side sends like a game: one message every 16 ms, reliable or not, and calls LinkUpdate once a frame. A message the Link refuses (window full) waits and is tried again, and its delay
// counts from when the game wanted to send it.

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:net"
import p2p "../.."

IN_FLIGHT :: 4096
MESSAGES :: 3000                // per side
SEND_EVERY_MS :: 16
QUEUE_MS :: 200                 // the buffer of the limited line
BULK_MS :: 20000

Datagram :: struct {
    arrives_ms: i64,
    length: int,
    data: [1500]byte,
}

End :: struct {
    other: ^End,
    endpoint: net.Endpoint,
    queue: [IN_FLIGHT]Datagram,     // on the way to this end
    count: int,
    packets, bytes: int,            // sent from this end
    free_at_us: i64,                // when the limited line has passed on everything sent from this end
}

Line :: struct {
    now: i64,
    delay_ms, jitter_ms: int,
    loss_percent: int,
    state: u32,                     // of the pseudo random numbers
    bytes_per_ms: int,              // 0: no limit; else a datagram waits for the ones before it, and is dropped when that wait would pass QUEUE_MS
    ends: [2]End,
}

line: ^Line

random :: proc(below: int) -> int {
    line.state ~= line.state << 13
    line.state ~= line.state >> 17
    line.state ~= line.state << 5
    return int(line.state % u32(max(below, 1)))
}

send :: proc(user: rawptr, to: net.Endpoint, data: []byte) {
    from: ^End = cast(^End)user
    if to != from.other.endpoint { return }
    from.packets += 1
    from.bytes += len(data) + 28        // the UDP and IPv4 headers
    if random(100) < line.loss_percent || from.other.count >= IN_FLIGHT { return }
    queued_ms: i64
    if line.bytes_per_ms > 0 {
        start_us: i64 = max(from.free_at_us, line.now * 1000)
        if start_us - line.now * 1000 > QUEUE_MS * 1000 { return }
        from.free_at_us = start_us + i64((len(data) + 28) * 1000 / line.bytes_per_ms)
        queued_ms = from.free_at_us / 1000 - line.now
    }
    slot: ^Datagram = &from.other.queue[from.other.count]
    from.other.count += 1
    slot.arrives_ms = line.now + queued_ms + i64(line.delay_ms + random(line.jitter_ms + 1))
    slot.length = copy(slot.data[:], data)
}

receive :: proc(user: rawptr, buffer: []byte) -> (length: int, from: net.Endpoint, ok: bool) {
    end: ^End = cast(^End)user
    best: int = -1
    for i in 0 ..< end.count {
        if end.queue[i].arrives_ms <= line.now && (best < 0 || end.queue[i].arrives_ms < end.queue[best].arrives_ms) { best = i }
    }
    if best < 0 { return }
    length = copy(buffer, end.queue[best].data[:end.queue[best].length])
    end.count -= 1
    end.queue[best] = end.queue[end.count]
    return length, end.other.endpoint, true
}

Case :: struct {
    delay_ms, jitter_ms, loss_percent, size, frame_ms: int,
    reliable: bool,
    no_repeat: bool,
    repairs: bool,
}

Result :: struct {
    delivered, wanted: int,
    p50, p95, p99, worst: int,      // one way delay of a message, ms
    packets_per_second, kilobytes_per_second: f32,      // of one side, headers included
}

// in place: `line^ = {...}` would build the whole line (12 MB) on the stack first
line_reset :: proc(delay_ms, jitter_ms: int) {
    mem.zero_item(line)
    line.delay_ms, line.jitter_ms, line.state = delay_ms, jitter_ms, 12345
}

connect :: proc(a, b: ^p2p.Link, config: p2p.LinkConfig) -> bool {
    for &end, i in line.ends {
        end.endpoint = {address = net.IP4_Address{10, 0, 0, u8(i + 1)}, port = 4000 + i}
        end.other = &line.ends[1 - i]
    }
    p2p.LinkInitTransport(a, {user = &line.ends[0], send = send, receive = receive}, 4000, config)
    p2p.LinkInitTransport(b, {user = &line.ends[1], send = send, receive = receive}, 4001, config)
    p2p.LinkAddCandidate(a, line.ends[0].endpoint)
    p2p.LinkAddCandidate(b, line.ends[1].endpoint)
    p2p.LinkHost(a, "a")
    if !p2p.LinkJoin(b, p2p.LinkMakeInvite(a), "b", line.now) { return false }
    if _, ok := p2p.LinkAcceptReply(a, p2p.LinkMakeInvite(b), line.now); !ok { return false }
    for _ in 0 ..< 20000 {
        line.now += 1
        p2p.LinkUpdate(a, line.now)
        p2p.LinkUpdate(b, line.now)
        if a.peers[0].state == .CONNECTED && b.peers[0].state == .CONNECTED { return true }
    }
    return false
}

run :: proc(test: Case) -> (result: Result, ok: bool) {
    line_reset(test.delay_ms, test.jitter_ms)
    a, b: ^p2p.Link = new(p2p.Link), new(p2p.Link)
    defer { free(a); free(b) }
    connect(a, b, {no_repeat = test.no_repeat, repairs = test.repairs}) or_return       // without loss: only the traffic is measured
    line.loss_percent = test.loss_percent
    for &end in line.ends { end.packets, end.bytes = 0, 0 }

    links: [2]^p2p.Link = {a, b}
    sent: [2]int
    wanted_at: [dynamic]i64
    delays: [dynamic]int
    defer { delete(wanted_at); delete(delays) }
    message, received: [p2p.MAX_PAYLOAD]byte
    start: i64 = line.now
    for line.now - start < MESSAGES * SEND_EVERY_MS + 5000 {
        line.now += 1
        for link, side in links {
            // the two games do not run their frames at the same moment
            if (line.now - start + i64(side * test.frame_ms / 2)) % i64(test.frame_ms) != 0 { continue }
            p2p.LinkUpdate(link, line.now)
            for {
                _, length, got := p2p.LinkReceive(link, received[:])
                if !got { break }
                if length < 4 { continue }
                wanted: i64 = i64(received[0]) | i64(received[1]) << 8 | i64(received[2]) << 16 | i64(received[3]) << 24
                append(&delays, int(line.now - start - wanted))
            }
            for sent[side] < MESSAGES && i64(sent[side] * SEND_EVERY_MS) <= line.now - start {
                wanted: int = sent[side] * SEND_EVERY_MS
                message[0], message[1], message[2], message[3] = u8(wanted), u8(wanted >> 8), u8(wanted >> 16), u8(wanted >> 24)
                if !p2p.LinkSend(link, 0, message[:test.size], test.reliable, line.now) { break }
                sent[side] += 1
            }
        }
    }
    slice.sort(delays[:])
    result.wanted = 2 * MESSAGES
    result.delivered = len(delays)
    if len(delays) > 0 {
        result.p50 = delays[len(delays) / 2]
        result.p95 = delays[len(delays) * 95 / 100]
        result.p99 = delays[len(delays) * 99 / 100]
        result.worst = delays[len(delays) - 1]
    }
    seconds: f32 = f32(line.now - start) / 1000
    result.packets_per_second = f32(line.ends[0].packets) / seconds
    result.kilobytes_per_second = f32(line.ends[0].bytes) / seconds / 1000
    return result, true
}

// One side sends full size reliable messages as fast as the Link takes them (a file transfer).
SMALL_EVERY_MS :: 500

bulk :: proc(delay_ms, loss_percent, bytes_per_ms: int, update_ms: i64 = 16, size: int = p2p.MAX_PAYLOAD, repairs: bool = false) {
    line_reset(delay_ms, 5)
    a, b: ^p2p.Link = new(p2p.Link), new(p2p.Link)
    defer { free(a); free(b) }
    if !connect(a, b, {repairs = repairs}) { return }
    line.loss_percent, line.bytes_per_ms = loss_percent, bytes_per_ms
    for &end in line.ends { end.packets, end.bytes = 0, 0 }
    message, received: [p2p.MAX_PAYLOAD]byte
    delivered: int
    // a small message (what a chat or a game sends) now and then, on the same lane: how long the download makes it wait
    SMALL :: 40
    small: [SMALL]byte
    delays: [BULK_MS / SMALL_EVERY_MS + 1]int
    count: int
    asked_at: i64
    waiting, queued: bool
    start: i64 = line.now
    for line.now - start < BULK_MS {
        line.now += 1
        if line.now % update_ms != 0 { continue }
        p2p.LinkUpdate(a, line.now)
        p2p.LinkUpdate(b, line.now)
        for {
            _, length, got := p2p.LinkReceive(b, received[:])
            if !got { break }
            delivered += length
            if length == SMALL {
                delays[count] = int(line.now - asked_at)
                count += 1
                waiting = false
            }
        }
        if !waiting && line.now - asked_at >= SMALL_EVERY_MS { asked_at, waiting, queued = line.now, true, false }
        if waiting && !queued { queued = p2p.LinkSend(a, 0, small[:], true, line.now) }
        for p2p.LinkSend(a, 0, message[:size], true, line.now) {}
    }
    limit: string = fmt.tprintf("%d kB/s", bytes_per_ms) if bytes_per_ms > 0 else "no limit"
    slice.sort(delays[:count])
    // one still on the way at the end counts too: else a stuck one would not show
    worst: int = max(delays[count - 1] if count > 0 else 0, int(line.now - asked_at) if waiting else 0)
    fmt.printfln("bulk  %3d ms, %d%% loss, line %-9s, %4d byte, update %2d ms | arrived %6.1f kB/s | sent %6.1f kB/s | small message %4d ms median, %5d worst | resent %d, repairs %d%s%s", delay_ms, loss_percent, limit, size, update_ms, f32(delivered) / BULK_MS,
        f32(line.ends[0].bytes) / BULK_MS, delays[count / 2], worst, a.peers[0].resent, a.peers[0].repairs_sent, " (repairs on)" if repairs else "", "" if a.peers[0].state == .CONNECTED else " | CONNECTION LOST")
}

main :: proc() {
    line = new(Line)
    defer free(line)
    fmt.println("one way delay of a message in ms, a message every 16 ms each way, LinkUpdate every frame")
    fmt.println("kind        line (delay+jitter, loss)  bytes frame | delivered   p50   p95   p99 worst | packets/s  kB/s")
    cases: []Case = {
        {delay_ms = 40, jitter_ms = 5, loss_percent = 0, size = 100, frame_ms = 16, reliable = true},
        {delay_ms = 40, jitter_ms = 5, loss_percent = 2, size = 100, frame_ms = 16, reliable = true},
        {delay_ms = 40, jitter_ms = 5, loss_percent = 5, size = 100, frame_ms = 16, reliable = true},
        {delay_ms = 40, jitter_ms = 5, loss_percent = 10, size = 100, frame_ms = 16, reliable = true},
        {delay_ms = 100, jitter_ms = 10, loss_percent = 2, size = 100, frame_ms = 16, reliable = true},
        {delay_ms = 150, jitter_ms = 10, loss_percent = 2, size = 100, frame_ms = 16, reliable = true},
        {delay_ms = 40, jitter_ms = 5, loss_percent = 5, size = 30, frame_ms = 16, reliable = true},
        {delay_ms = 100, jitter_ms = 10, loss_percent = 2, size = 30, frame_ms = 16, reliable = true},
        {delay_ms = 40, jitter_ms = 5, loss_percent = 5, size = 100, frame_ms = 16, reliable = true, no_repeat = true},
        {delay_ms = 100, jitter_ms = 10, loss_percent = 2, size = 100, frame_ms = 16, reliable = true, no_repeat = true},
        {delay_ms = 40, jitter_ms = 5, loss_percent = 5, size = 100, frame_ms = 1, reliable = true},
        {delay_ms = 40, jitter_ms = 5, loss_percent = 2, size = 100, frame_ms = 16, reliable = true, repairs = true},
        {delay_ms = 40, jitter_ms = 5, loss_percent = 5, size = 100, frame_ms = 16, reliable = true, repairs = true},
        {delay_ms = 40, jitter_ms = 5, loss_percent = 10, size = 100, frame_ms = 16, reliable = true, repairs = true},
        {delay_ms = 100, jitter_ms = 10, loss_percent = 2, size = 100, frame_ms = 16, reliable = true, repairs = true},
        {delay_ms = 40, jitter_ms = 5, loss_percent = 5, size = 100, frame_ms = 1, reliable = true, repairs = true},
        {delay_ms = 40, jitter_ms = 5, loss_percent = 0, size = 20, frame_ms = 16},
        {delay_ms = 40, jitter_ms = 5, loss_percent = 5, size = 20, frame_ms = 16},
    }
    for test in cases {
        result, ok := run(test)
        if !ok {
            fmt.println("no connection")
            continue
        }
        fmt.printfln("%-10s  %3d+%-2d ms, %2d%% loss      %5d %5d | %8.1f%% %5d %5d %5d %5d | %9.0f %5.1f", "repairs" if test.repairs else "no copies" if test.no_repeat else "reliable" if test.reliable else "unreliable", test.delay_ms, test.jitter_ms,
            test.loss_percent, test.size, test.frame_ms, f32(result.delivered) * 100 / f32(result.wanted), result.p50, result.p95, result.p99, result.worst, result.packets_per_second,
            result.kilobytes_per_second)
        free_all(context.temp_allocator)
    }
    bulk(40, 0, 0)
    bulk(40, 2, 0)
    bulk(40, 2, 0, repairs = true)
    bulk(40, 5, 0)
    bulk(40, 5, 0, repairs = true)
    bulk(40, 0, 1000)
    bulk(40, 0, 200)
    bulk(40, 0, 50)
    bulk(100, 2, 200)
    bulk(100, 2, 200, repairs = true)
    bulk(40, 5, 1000)
    bulk(40, 5, 1000, repairs = true)
    // a fast program with small chunks on a slow line: where a stale round trip once let the sender bury the line
    bulk(40, 0, 50, update_ms = 5, size = 830)
}
