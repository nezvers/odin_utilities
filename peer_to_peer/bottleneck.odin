#+build !js
package p2p

// A line that loses packets by itself: two real UDP sockets on this computer that forward datagrams between a guest and a host through a narrow, slow line with a small queue
// (a router's buffer). Nothing is thrown away on purpose: a packet is lost when it finds the queue full, which is how a real line loses them, in runs, when something else uses
// the line (`cross_rate` bytes a second for `cross_burst_ms` of every `cross_every_ms` is that something else: it takes the line's time and is not forwarded). The Links under test use their own sockets and
// know nothing about it; the test points the guest's invite at `guest_side` and the guest's reply at `host_side`.
//
//   BottleneckOpen(b, host_endpoint, rate, queue_bytes, delay_ms)       then call BottleneckUpdate(b, now_ms) as often as the Links are updated
//
// Time is the caller's (`now_ms`, like a Link's), so a test runs on simulated time with real sockets. Limits: one guest, IPv4, packets up to 1500 bytes, the queue holds 256 packets.

import "core:net"

BOTTLENECK_QUEUE :: 256
BOTTLENECK_PACKET :: 1500

@(private)
BottleneckPacket :: struct {
    length:    int,         // 0: cross traffic (takes the line's time, goes nowhere)
    taken:     int,         // bytes of the line it takes (cross traffic: its size)
    finish_ms: i64,         // when the line has sent it
    due_ms:    i64,         // when it arrives (finish + the delay)
    data:      [BOTTLENECK_PACKET]u8,
}

@(private)
BottleneckLine :: struct {
    packets:    [BOTTLENECK_QUEUE]BottleneckPacket,
    head:       int,
    count:      int,
    busy_until: i64,        // the line is sending until then
    forwarded:  u64,
    lost:       u64,        // found the queue full
}

Bottleneck :: struct {
    guest_socket:   net.UDP_Socket,      // the guest sends here
    host_socket:    net.UDP_Socket,      // the host sends here, and this one sends to the host
    guest_side:     net.Endpoint,        // what the guest dials as the host
    host_side:      net.Endpoint,        // what the host dials as the guest
    host_endpoint:  net.Endpoint,
    guest_endpoint: net.Endpoint,        // learned from the first datagram
    has_guest:      bool,
    rate:           int,                 // bytes per second, each way
    queue_bytes:    int,                 // what may wait in front of the line, each way
    delay_ms:       int,                 // the way through, each way
    cross_rate:     int,                 // another user of the line sends this many bytes a second, both ways, ...
    cross_burst_ms: int,                 // ... for this long ...
    cross_every_ms: int,                 // ... at the start of every period of this length
    cross_last_ms:  i64,
    cross_owed:     int,                 // bytes of the other user not yet put in the queue (less than a piece)
    lines:          [2]BottleneckLine,   // 0 guest to host, 1 host to guest
}

BottleneckOpen :: proc(b: ^Bottleneck, host_endpoint: net.Endpoint, rate: int, queue_bytes: int, delay_ms: int) -> bool {
    assert(rate > 0)
    b^ = {host_endpoint = host_endpoint, rate = rate, queue_bytes = queue_bytes, delay_ms = delay_ms}
    open :: proc() -> (socket: net.UDP_Socket, endpoint: net.Endpoint, ok: bool) {
        made, error := net.make_unbound_udp_socket(.IP4)
        if error != nil { return {}, {}, false }
        if net.bind(made, {address = net.IP4_Loopback, port = 0}) != nil || net.set_blocking(made, false) != nil {
            net.close(made)
            return {}, {}, false
        }
        bound, bound_error := net.bound_endpoint(made)
        if bound_error != nil {
            net.close(made)
            return {}, {}, false
        }
        return made, bound, true
    }
    ok: bool
    b.guest_socket, b.guest_side, ok = open()
    if !ok { return false }
    b.host_socket, b.host_side, ok = open()
    if !ok {
        net.close(b.guest_socket)
        return false
    }
    return true
}

BottleneckClose :: proc(b: ^Bottleneck) {
    net.close(b.guest_socket)
    net.close(b.host_socket)
}

BottleneckLost :: proc(b: ^Bottleneck) -> (to_host: u64, to_guest: u64) {
    return b.lines[0].lost, b.lines[1].lost
}

BottleneckForwarded :: proc(b: ^Bottleneck) -> (to_host: u64, to_guest: u64) {
    return b.lines[0].forwarded, b.lines[1].forwarded
}

// Bytes in front of the line now: what it has not sent yet
@(private)
bottleneck_waiting :: proc(b: ^Bottleneck, line: ^BottleneckLine, now_ms: i64) -> (bytes: int) {
    for i in 0 ..< line.count {
        packet: ^BottleneckPacket = &line.packets[(line.head + i) % BOTTLENECK_QUEUE]
        // what it still has to send: the time left on the line, in bytes
        left_ms: i64 = max(0, packet.finish_ms - now_ms)
        bytes += min(packet.taken, int(left_ms * i64(b.rate) / 1000))
    }
    return
}

@(private)
bottleneck_enqueue :: proc(b: ^Bottleneck, line: ^BottleneckLine, data: []u8, taken: int, now_ms: i64) {
    if line.count == BOTTLENECK_QUEUE || bottleneck_waiting(b, line, now_ms) + taken > b.queue_bytes {
        if len(data) > 0 { line.lost += 1 }           // cross traffic that finds no room is somebody else's loss
        return
    }
    start: i64 = max(now_ms, line.busy_until)
    finish: i64 = start + i64(taken) * 1000 / i64(b.rate)
    line.busy_until = finish
    packet: ^BottleneckPacket = &line.packets[(line.head + line.count) % BOTTLENECK_QUEUE]
    packet.length, packet.taken, packet.finish_ms, packet.due_ms = len(data), taken, finish, finish + i64(b.delay_ms)
    copy(packet.data[:], data)
    line.count += 1
}

// Adds the other user's traffic, takes in what arrived (behind it), sends what is due. Call it every time the Links are updated.
BottleneckUpdate :: proc(b: ^Bottleneck, now_ms: i64) {
    if b.cross_every_ms > 0 && b.cross_rate > 0 {
        if b.cross_last_ms == 0 { b.cross_last_ms = now_ms }
        if now_ms % i64(b.cross_every_ms) < i64(b.cross_burst_ms) {
            // the other user's packets come as fast as it sends: when the queue has no room they are its own loss
            b.cross_owed += int(i64(now_ms - b.cross_last_ms) * i64(b.cross_rate) / 1000)
            for b.cross_owed >= 100 {
                for &line in b.lines { bottleneck_enqueue(b, &line, nil, 100, now_ms) }
                b.cross_owed -= 100
            }
        } else {
            b.cross_owed = 0
        }
        b.cross_last_ms = now_ms
    }
    buffer: [BOTTLENECK_PACKET]u8
    for {
        length, from, error := net.recv_udp(b.guest_socket, buffer[:])
        if error != nil || length <= 0 { break }
        b.guest_endpoint, b.has_guest = from, true
        bottleneck_enqueue(b, &b.lines[0], buffer[:length], length, now_ms)
    }
    for {
        length, _, error := net.recv_udp(b.host_socket, buffer[:])
        if error != nil || length <= 0 { break }
        bottleneck_enqueue(b, &b.lines[1], buffer[:length], length, now_ms)
    }
    for index in 0 ..< 2 {
        line: ^BottleneckLine = &b.lines[index]
        for line.count > 0 && line.packets[line.head].due_ms <= now_ms {
            packet: ^BottleneckPacket = &line.packets[line.head]
            if packet.length > 0 && (index == 1 && b.has_guest || index == 0) {
                if index == 0 {
                    _, _ = net.send_udp(b.host_socket, packet.data[:packet.length], b.host_endpoint)
                } else {
                    _, _ = net.send_udp(b.guest_socket, packet.data[:packet.length], b.guest_endpoint)
                }
                line.forwarded += 1
            }
            line.head = (line.head + 1) % BOTTLENECK_QUEUE
            line.count -= 1
        }
    }
}
