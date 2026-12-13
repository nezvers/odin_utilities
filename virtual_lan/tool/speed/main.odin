// How fast the fake LAN is: a real host and guest FakeLan, two Links over an in memory line with a set one way delay (no loss, no bandwidth limit), game sockets on the
// loopback. A TCP download from the host's game, then the round trip of a small datagram, with `LanUpdate` called every 1 ms (a network thread) and every 16.7 ms
// (once a frame of a 60 fps window). About a minute, prints one line per case.
//
//     odin run tool/speed          (from fake_lan)
//
package main

import "core:fmt"
import "core:net"
import "core:slice"
import "core:time"
import p2p "../../../peer_to_peer"
import fl "../.."

QUEUE :: 4096
Datagram :: struct { due: time.Tick, length: int, data: [1400]byte }
End :: struct { other: ^End, endpoint: net.Endpoint, delay: time.Duration, head, count: int, queue: [QUEUE]Datagram }

send :: proc(user: rawptr, to: net.Endpoint, data: []byte) {
    from: ^End = cast(^End)user
    other: ^End = from.other
    if to != other.endpoint || other.count >= QUEUE { return }
    slot: ^Datagram = &other.queue[(other.head + other.count) % QUEUE]
    slot.due = time.tick_add(time.tick_now(), from.delay)
    slot.length = copy(slot.data[:], data)
    other.count += 1
}
receive :: proc(user: rawptr, buffer: []byte) -> (length: int, from: net.Endpoint, ok: bool) {
    end: ^End = cast(^End)user
    if end.count == 0 || time.tick_diff(end.queue[end.head].due, time.tick_now()) < 0 { return }
    length = copy(buffer, end.queue[end.head].data[:end.queue[end.head].length])
    end.head = (end.head + 1) % QUEUE
    end.count -= 1
    return length, end.other.endpoint, true
}

TCP_PORT :: 47991
UDP_PORT :: 47992
SHIFT :: 1000
SECONDS :: 4.0

run :: proc(delay_ms: int, period_us: int) {
    ends: [2]^End = {new(End), new(End)}
    links: [2]^p2p.Link = {new(p2p.Link), new(p2p.Link)}
    lans: [2]^fl.FakeLan = {new(fl.FakeLan), new(fl.FakeLan)}
    for i in 0 ..< 2 {
        ends[i].other = ends[1 - i]
        ends[i].endpoint = {address = net.IP4_Address{10, 0, 0, u8(i + 1)}, port = 4000 + i}
        ends[i].delay = time.Duration(delay_ms) * time.Millisecond
        p2p.LinkInitTransport(links[i], {user = ends[i], send = send, receive = receive}, 4000 + i)
        p2p.LinkAddCandidate(links[i], ends[i].endpoint)
    }
    defer {
        // close both before freeing either: a goodbye is written into the other end
        for i in 0 ..< 2 { fl.LanClose(lans[i]); p2p.LinkClose(links[i]) }
        for i in 0 ..< 2 { free(ends[i]); free(links[i]); free(lans[i]) }
    }

    profile, parsed := fl.ProfileParse(fmt.tprintf("t%d u%d", TCP_PORT, UDP_PORT))
    assert(parsed)
    assert(fl.LanHost(lans[0], profile))
    fl.LanGuest(lans[1])
    lans[1].port_shift = SHIFT
    p2p.LinkHost(links[0], "host")
    assert(p2p.LinkJoin(links[1], p2p.LinkMakeInvite(links[0]), "guest", p2p.LinkNow()))
    _, accepted := p2p.LinkAcceptReply(links[0], p2p.LinkMakeInvite(links[1]), p2p.LinkNow())
    assert(accepted)

    server, listen_error := net.listen_tcp({net.IP4_Loopback, TCP_PORT})
    assert(listen_error == nil)
    defer net.close(server)
    net.set_blocking(server, false)
    echo, echo_error := net.make_bound_udp_socket(net.IP4_Loopback, UDP_PORT)
    assert(echo_error == nil)
    defer net.close(echo)
    net.set_blocking(echo, false)

    next: time.Tick = time.tick_now()
    pump :: proc(links: [2]^p2p.Link, lans: [2]^fl.FakeLan, next: ^time.Tick, period_us: int) {
        if time.tick_diff(next^, time.tick_now()) < 0 { return }
        next^ = time.tick_add(time.tick_now(), time.Duration(period_us) * time.Microsecond)
        for i in 0 ..< 2 {
            now: i64 = p2p.LinkNow()
            p2p.LinkUpdate(links[i], now)
            for {
                event := p2p.LinkPollEvent(links[i]) or_break
                if event.kind == .PEER_CONNECTED && i == 0 { fl.LanPeerConnected(lans[i], links[i], event.peer, now) }
            }
            fl.LanUpdate(lans[i], links[i], now)
        }
    }
    started: time.Tick = time.tick_now()
    for !fl.LanReady(lans[1]) && time.tick_since(started) < 5 * time.Second { pump(links, lans, &next, period_us) }
    assert(fl.LanReady(lans[1]), "no profile")

    client, dial_error := net.dial_tcp_from_endpoint({net.IP4_Loopback, TCP_PORT + SHIFT})
    assert(dial_error == nil)
    defer net.close(client)
    net.set_blocking(client, false)
    served: net.TCP_Socket
    started = time.tick_now()
    for time.tick_since(started) < 5 * time.Second {
        pump(links, lans, &next, period_us)
        socket, _, error := net.accept_tcp(server)
        if error == nil { served = socket; break }
    }
    assert(served != 0, "not accepted")
    defer net.close(served)
    net.set_blocking(served, false)

    // the host's game sends as fast as it is taken (a world download), the guest's game reads
    chunk, sink: [65536]byte
    got: int
    started = time.tick_now()
    for time.duration_seconds(time.tick_since(started)) < SECONDS {
        pump(links, lans, &next, period_us)
        net.send_tcp(served, chunk[:4096])
        for {
            n, error := net.recv_tcp(client, sink[:])
            if error != nil || n <= 0 { break }
            got += n
        }
    }
    megabytes: f64 = f64(got) / 1e6 / time.duration_seconds(time.tick_since(started))

    // let it drain, then time a datagram there and back
    started = time.tick_now()
    for time.tick_since(started) < time.Second {
        pump(links, lans, &next, period_us)
        net.recv_tcp(client, sink[:])
    }
    game, game_error := net.make_bound_udp_socket(net.IP4_Loopback, 0)
    assert(game_error == nil)
    defer net.close(game)
    net.set_blocking(game, false)
    times: [dynamic]f64
    defer delete(times)
    last_sent: time.Tick
    started = time.tick_now()
    sequence: u32
    sent_at: [4096]time.Tick
    for time.duration_seconds(time.tick_since(started)) < SECONDS {
        pump(links, lans, &next, period_us)
        if time.tick_since(last_sent) >= 23 * time.Millisecond {         // not a multiple of the frame, so that every phase is met
            last_sent = time.tick_now()
            sequence += 1
            sent_at[sequence % 4096] = last_sent
            message: [64]byte
            (cast(^u32)&message[0])^ = sequence
            net.send_udp(game, message[:], {net.IP4_Loopback, UDP_PORT + SHIFT})
        }
        buffer: [1500]byte
        if n, from, error := net.recv_udp(echo, buffer[:]); error == nil && n > 0 { net.send_udp(echo, buffer[:n], from) }
        if n, _, error := net.recv_udp(game, buffer[:]); error == nil && n >= 4 {
            answered: u32 = (cast(^u32)&buffer[0])^
            append(&times, time.duration_milliseconds(time.tick_since(sent_at[answered % 4096])))
        }
    }
    slice.sort(times[:])
    fmt.printfln("one way %3d ms, update every %5.1f ms: TCP %6.2f MB/s; UDP round trip median %5.1f p95 %5.1f ms (line alone %d), %d answers", delay_ms,
        f64(period_us) / 1000, megabytes, times[len(times) / 2], times[len(times) * 95 / 100], delay_ms * 2, len(times))
}

main :: proc() {
    for delay in ([?]int{0, 10, 40}) {
        for period in ([?]int{1000, 16667}) {
            run(delay, period)
        }
    }
}
