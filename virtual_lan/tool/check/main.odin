// Checks fake_lan over a real network with two programs, no game needed: the host runs a stand in game (a TCP server that answers in upper case, a UDP server that answers "pong",
// a game that announces itself on a UDP port) and the guest talks to it through the fake LAN. One computer for each, or both on one computer with `--shift`.
//
//   host:  odin run tool/check -- host [--guests 2] [--no-relay] [--relay-only]       prints "CODE: ..." and waits for the guests (the same code serves all of them)
//   guest: odin run tool/check -- join <code or @file> [--shift 1000] [--no-relay]
//   sniff: odin run tool/check -- sniff 8888 4445 224.0.2.60@4445 ...     prints every datagram that arrives on those UDP ports (broadcast or a multicast group), to learn what a game announces
//
// The exit code is 0 when the guest got the TCP answer, the UDP answer and the announcement (the host: when it served TCP and UDP). `--shift` moves the guest's ports up (the host's
// stand in servers hold the game's ports on the same computer); `--relay-only` makes the host's code carry only the relay, so the traffic cannot take a direct path.
package main

import "core:fmt"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import p2p "../../../peer_to_peer"
import fake_lan "../.."

TCP_PORT :: 47751
UDP_PORT :: 47752
ANNOUNCE_PORT :: 47753
RELAY_SERVER :: 4                   // the relay the host starts with (the library replaces a relay that stays down)
TIMEOUT_MS :: 180000

Options :: struct {
    host: bool,
    code: string,
    shift: int,
    relay: bool,
    relay_only: bool,
    guests: int,                    // host: how many guests have to be served
}

main :: proc() {
    options: Options = {relay = true, guests = 1}
    args: []string = os.args[1:]
    if len(args) < 1 { usage() }
    switch args[0] {
    case "host":
        options.host = true
    case "sniff":
        os.exit(sniff(args[1:]))
    case "learn":
        os.exit(learnPorts(args[1:]))
    case "join":
        if len(args) < 2 { usage() }
        options.code = args[1]
        if strings.has_prefix(options.code, "@") {
            data, error := os.read_entire_file(options.code[1:], context.allocator)
            if error != nil { fmt.eprintln("cannot read", options.code[1:]); os.exit(2) }
            options.code = strings.trim_space(string(data))
        }
    case:
        usage()
    }
    for i := 1; i < len(args); i += 1 {
        switch args[i] {
        case "--no-relay": options.relay = false
        case "--relay-only": options.relay_only = true
        case "--guests":
            if i + 1 >= len(args) { usage() }
            i += 1
            options.guests, _ = strconv.parse_int(args[i])
        case "--shift":
            if i + 1 >= len(args) { usage() }
            i += 1
            options.shift, _ = strconv.parse_int(args[i])
        }
    }
    os.exit(runHost(options) if options.host else runGuest(options))
}

// The demo's "learn from game" without the window: listens on a range of UDP ports for 30 s and lists where a broadcast arrived (start the game as the host meanwhile)
learnPorts :: proc(args: []string) -> int {
    first, last: int = 1024, 9999
    if len(args) >= 2 { first, _ = strconv.parse_int(args[0]); last, _ = strconv.parse_int(args[1]) }
    learn: ^fake_lan.Learn = new(fake_lan.Learn)
    started: time.Tick = time.tick_now()
    opened: int = fake_lan.LearnBegin(learn, first, last)
    _ = fake_lan.LearnAddGroup(learn, {224, 0, 2, 60}, 4445)       // Minecraft Java announces to this group
    fmt.printfln("listening on %d UDP ports (%d..%d), opened in %v; start the game as the host now", opened, first, last, time.tick_since(started))
    for time.duration_seconds(time.tick_since(started)) < 30 {
        fake_lan.LearnUpdate(learn)
        time.sleep(20 * time.Millisecond)
    }
    for &entry in learn.heard[:learn.heard_count] {
        text: [fake_lan.LEARN_SAMPLE]u8
        fmt.printfln("UDP %d%s: %d datagrams, first %d bytes from %d.%d.%d.%d: %s", entry.port, " (group 224.0.2.60)" if entry.group != {} else "", entry.count, entry.length, entry.from[0], entry.from[1], entry.from[2], entry.from[3], fake_lan.LearnSampleText(&entry, text[:]))
    }
    if learn.heard_count == 0 { fmt.println("nothing heard") }
    fake_lan.LearnEnd(learn)
    return 0
}

// Listens on UDP ports (`4445`, or `group@port` to join a multicast group) and prints the sender and the first bytes of each datagram: what a game announces, for a preset
sniff :: proc(specs: []string) -> int {
    if len(specs) == 0 { usage() }
    sockets: [dynamic]net.UDP_Socket
    ports: [dynamic]int
    for spec in specs {
        group: [4]u8
        text: string = spec
        if at := strings.index_byte(spec, '@'); at >= 0 {
            address, parsed := fake_lan.Ip4Parse(spec[:at])
            if !parsed { fmt.eprintln("not an address:", spec[:at]); return 2 }
            group, text = address, spec[at + 1:]
        }
        port, port_ok := strconv.parse_int(text)
        if !port_ok || port < 1 || port > 65535 { fmt.eprintln("not a port:", text); return 2 }
        socket, opened := fake_lan.UdpOpen(u16(port), group)
        if !opened { fmt.eprintln("cannot listen on UDP", port, "(in use, or the group cannot be joined)"); continue }
        append(&sockets, socket)
        append(&ports, port)
        fmt.printfln("listening on UDP %d%s", port, " (multicast group)" if group != {} else "")
    }
    buffer: [2048]byte
    for {
        for socket, i in sockets {
            n, from, error := net.recv_udp(socket, buffer[:])
            if error != nil || n <= 0 { continue }
            fmt.printfln("port %d from %v: %d bytes", ports[i], net.endpoint_to_string(from, context.temp_allocator), n)
            shown: int = min(n, 96)
            hex: [96 * 3]u8
            for k in 0 ..< shown { _ = fmt.bprintf(hex[k * 3:k * 3 + 3], "%02x ", buffer[k]) }
            fmt.printfln("  hex   %s", string(hex[:shown * 3]))
            text: [96]u8
            for k in 0 ..< shown { text[k] = buffer[k] if buffer[k] >= 32 && buffer[k] < 127 else '.' }
            fmt.printfln("  ascii %s", string(text[:shown]))
        }
        time.sleep(2 * time.Millisecond)
    }
}

usage :: proc() {
    fmt.eprintln("usage: check host [--guests N] [--no-relay] [--relay-only]   |   check join <code|@file> [--shift N] [--no-relay]   |   check sniff <port | group@port> ...")
    os.exit(2)
}

// A link that has gathered its addresses (and, with a relay, connected to it)
startLink :: proc(options: Options, relay_server: int) -> ^p2p.Link {
    link: ^p2p.Link = new(p2p.Link)
    config: p2p.LinkConfig = {derp_only = options.relay_only && options.host}
    if !p2p.LinkInit(link, config) { fmt.eprintln("cannot open a UDP socket"); os.exit(1) }
    servers: [p2p.STUN_MAX_SERVERS]net.Endpoint
    count: int = p2p.LinkResolveStun(servers[:])
    fmt.printfln("STUN servers: %d", count)
    if options.relay && relay_server > 0 {
        fmt.printfln("relay server %d: %v", relay_server, p2p.LinkDerpBegin(link, relay_server, p2p.LinkNow()))
    }
    p2p.LinkGatherBegin(link, servers[:count], p2p.LinkNow())
    for !p2p.LinkGathered(link) || link.derp.state == .CONNECTING {
        p2p.LinkUpdate(link, p2p.LinkNow())
        time.sleep(10 * time.Millisecond)
    }
    p2p.LinkProbeSet(link, p2p.PROBE_DEFAULT_MS)          // ping and loss for the result lines
    fmt.printfln("gathered: %d candidates, nat %v / %v, relay %v", link.candidate_count, link.nat_mapping, link.nat_filtering, link.derp.state)
    if link.derp.failure != "" { fmt.printfln("relay failure: %s", link.derp.failure) }
    return link
}

// A figure that was not measured is -1 (no answered probe, too little traffic)
figure :: proc(value: f32, scale: f32, unit: string) -> string {
    return "--" if value < 0 else fmt.tprintf("%.1f%s", value * scale, unit)
}

// Ping and loss of every connected peer as one line each
printStats :: proc(link: ^p2p.Link, who: string) {
    for peer in 0 ..< p2p.MAX_PEERS {
        if link.peers[peer].state != .CONNECTED { continue }
        stats: p2p.PeerStats = p2p.LinkPeerStats(link, peer, p2p.LinkNow())
        fmt.printfln("%s link to %s: ping %s (reliable %.0f ms) jitter %s, loss out %s in %s round %s (%d probes), resent %d, %s", who, p2p.LinkPeerName(link, peer), figure(stats.rtt_ms, 1, " ms"), stats.reliable_rtt_ms, figure(stats.jitter_ms, 1, " ms"), figure(stats.loss_out, 100, "%"), figure(stats.loss_in, 100, "%"), figure(stats.loss_round, 100, "%"), stats.probes, stats.resent, "relayed" if stats.via_relay else "direct")
    }
}

pump :: proc(link: ^p2p.Link, lan: ^fake_lan.FakeLan, host: bool) {
    now: i64 = p2p.LinkNow()
    p2p.LinkUpdate(link, now)
    for {
        event, ok := p2p.LinkPollEvent(link)
        if !ok { break }
        #partial switch event.kind {
        case .PEER_CONNECTED:
            fmt.printfln("connected: %s (%s)", p2p.LinkPeerName(link, event.peer), "relayed" if link.peers[event.peer].via_relay else "direct")
            if host { fake_lan.LanPeerConnected(lan, link, event.peer, now) }
        case .PEER_FAILED:
            fmt.printfln("could not reach %s", p2p.LinkPeerName(link, event.peer))
        case .PEER_LOST:
            fmt.printfln("%s left", p2p.LinkPeerName(link, event.peer))
            fake_lan.LanPeerLost(lan, event.peer)
        case .DERP_FAILED:
            fmt.printfln("relay failed: %s", link.derp.failure)
        }
    }
    fake_lan.LanUpdate(lan, link, now)
}

// The stand in game's UDP server: "ping<rest>" is answered with "pong<rest>". Returns how many it answered.
echoUdp :: proc(udp: net.UDP_Socket) -> (answered: int) {
    buffer: [128]byte
    for _ in 0 ..< 64 {
        n, from, error := net.recv_udp(udp, buffer[:])
        if error != nil || n < 4 || string(buffer[:4]) != "ping" { break }
        copy(buffer[:4], "pong")
        net.send_udp(udp, buffer[:n], from)
        answered += 1
    }
    return
}

anyConnected :: proc(link: ^p2p.Link) -> bool {
    for &peer in link.peers { if peer.state == .CONNECTED { return true } }
    return false
}

// The stand in game announces itself twice a second
advertise :: proc(advertiser: net.UDP_Socket, last: ^i64) {
    now: i64 = p2p.LinkNow()
    if now - last^ <= 500 { return }
    last^ = now
    advert: string = "game here"
    net.send_udp(advertiser, transmute([]byte)advert, {net.IP4_Loopback, ANNOUNCE_PORT})
}

runHost :: proc(options: Options) -> int {
    link: ^p2p.Link = startLink(options, RELAY_SERVER)
    lan: ^fake_lan.FakeLan = new(fake_lan.FakeLan)
    p2p.LinkHost(link, "host")
    profile, parsed := fake_lan.ProfileParse(fmt.tprintf("t%d u%d a%d", TCP_PORT, UDP_PORT, ANNOUNCE_PORT), "check game")
    assert(parsed)
    fake_lan.LanHost(lan, profile)

    // the stand in game
    server, listen_ok := fake_lan.TcpListen(TCP_PORT)
    udp, udp_ok := fake_lan.UdpOpen(UDP_PORT)
    advertiser, advertiser_ok := fake_lan.UdpOpen(0)
    if !listen_ok || !udp_ok || !advertiser_ok { fmt.eprintln("the stand in game ports are in use"); return 1 }
    text: [p2p.CODE_TEXT_MAX]byte
    code, _ := p2p.InviteEncode(p2p.LinkMakeInvite(link), text[:])
    fmt.printfln("CODE: %s", code)

    served: [8]net.TCP_Socket
    served_count, tcp_done, udp_done: int
    started: i64 = p2p.LinkNow()
    last_advert: i64
    for p2p.LinkNow() - started < TIMEOUT_MS {
        pump(link, lan, true)
        advertise(advertiser, &last_advert)
        if connection, _, error := net.accept_tcp(server); error == nil && served_count < len(served) {
            _ = net.set_blocking(connection, false)
            served[served_count] = connection
            served_count += 1
        }
        buffer: [128]byte
        for i in 0 ..< served_count {
            if served[i] == {} { continue }
            n, _ := net.recv_tcp(served[i], buffer[:])
            if n > 0 {
                for k in 0 ..< n { if buffer[k] >= 'a' && buffer[k] <= 'z' { buffer[k] -= 32 } }
                _, _ = net.send_tcp(served[i], buffer[:n])
                tcp_done += 1
                fmt.printfln("tcp served: %d bytes", n)
            }
        }
        if echoUdp(udp) > 0 && udp_done == 0 { udp_done = 1; fmt.printfln("udp served") }
        if tcp_done >= options.guests && udp_done >= options.guests {
            // the guest still waits for the announcement: stay until it has left (it ends when it has everything) or 30 s
            until: i64 = p2p.LinkNow() + 30000
            last_print: i64 = p2p.LinkNow()
            for p2p.LinkNow() < until && anyConnected(link) {
                pump(link, lan, true)
                if p2p.LinkNow() - last_print >= 4000 { last_print = p2p.LinkNow(); printStats(link, "host") }
                _ = echoUdp(udp)
                advertise(advertiser, &last_advert)
                time.sleep(time.Millisecond)
            }
            fmt.printfln("RESULT PASS: served tcp %d udp %d, announcements forwarded %d", tcp_done, udp_done, lan.stats.announces)
            return 0
        }
        time.sleep(time.Millisecond)
    }
    fmt.printfln("RESULT FAIL: served tcp %d udp %d", tcp_done, udp_done)
    return 1
}

// 50 pings a second for ten seconds: "ping" + sequence number (u32) + padding to 64 bytes, answered with "pong" + the same
echoStream :: proc(link: ^p2p.Link, lan: ^fake_lan.FakeLan, socket: net.UDP_Socket, shift: int) {
    SECONDS :: 10
    sent_at: [1024]i64
    sent, got: int
    sum_ms, max_ms: f32
    started: i64 = p2p.LinkNow()
    next_ms: i64 = started
    buffer: [128]byte
    for p2p.LinkNow() - started < SECONDS * 1000 + 1500 {
        pump(link, lan, false)
        now: i64 = p2p.LinkNow()
        if now >= next_ms && now - started < SECONDS * 1000 {
            next_ms += 20
            packet: [64]byte
            copy(packet[:4], "ping")
            packet[4], packet[5], packet[6], packet[7] = byte(sent >> 24), byte(sent >> 16), byte(sent >> 8), byte(sent)
            sent_at[sent % len(sent_at)] = now
            sent += 1
            net.send_udp(socket, packet[:], {net.IP4_Loopback, UDP_PORT + shift})
        }
        for {
            n, _, error := net.recv_udp(socket, buffer[:])
            if error != nil || n < 8 || string(buffer[:4]) != "pong" { break }
            seq: int = int(buffer[4]) << 24 | int(buffer[5]) << 16 | int(buffer[6]) << 8 | int(buffer[7])
            rtt: f32 = f32(now - sent_at[seq % len(sent_at)])
            got += 1
            sum_ms += rtt
            max_ms = max(max_ms, rtt)
        }
        time.sleep(time.Millisecond)
    }
    fmt.printfln("udp stream: sent %d, answered %d, lost %.1f%%, round trip mean %.0f ms max %.0f ms", sent, got, 100 * (1 - f32(got) / f32(max(sent, 1))), sum_ms / f32(max(got, 1)), max_ms)
}

runGuest :: proc(options: Options) -> int {
    invite, ok := p2p.InviteDecode(options.code)
    if !ok || invite.kind != .INVITE { fmt.eprintln("that is not an invite code"); return 2 }
    link: ^p2p.Link = startLink(options, int(invite.derp_server))
    lan: ^fake_lan.FakeLan = new(fake_lan.FakeLan)
    fmt.printfln("join: %v", p2p.LinkJoin(link, invite, "guest", p2p.LinkNow()))
    fake_lan.LanGuest(lan)
    lan.port_shift = options.shift
    started: i64 = p2p.LinkNow()
    retries: int
    for !fake_lan.LanReady(lan) && p2p.LinkNow() - started < TIMEOUT_MS {
        pump(link, lan, false)
        // a punching round ends after 20 s: start again while the host has no reply (a person carries the code by hand without the relay)
        if link.peers[0].state == .FAILED && p2p.LinkPeerRetry(link, 0, p2p.LinkNow()) { retries += 1; fmt.printfln("retry %d", retries) }
        time.sleep(time.Millisecond)
    }
    if !fake_lan.LanReady(lan) { fmt.println("RESULT FAIL: the room's settings never arrived"); return 1 }
    fmt.println("room settings received")

    announce_listener, announce_ok := fake_lan.UdpOpen(u16(ANNOUNCE_PORT + options.shift))
    udp_client, udp_client_ok := fake_lan.UdpOpen(0)
    if !announce_ok || !udp_client_ok { fmt.eprintln("a port is in use here"); return 1 }
    client: net.TCP_Socket
    tcp_ok, udp_ok, announce_seen, sent_tcp, sent_udp: bool
    last_ping: i64
    for p2p.LinkNow() - started < TIMEOUT_MS && !(tcp_ok && udp_ok && announce_seen) {
        pump(link, lan, false)
        now: i64 = p2p.LinkNow()
        if client == {} {
            connection, dial_ok := fake_lan.TcpDialLocal(u16(TCP_PORT + options.shift))
            if dial_ok { client = connection; _ = net.set_blocking(client, false) }
        }
        if client != {} && !sent_tcp {
            hello: string = "hello fake lan"
            _, _ = net.send_tcp(client, transmute([]byte)hello)
            sent_tcp = true
        }
        buffer: [128]byte
        if client != {} && !tcp_ok {
            n, _ := net.recv_tcp(client, buffer[:])
            if n > 0 && string(buffer[:n]) == "HELLO FAKE LAN" { tcp_ok = true; fmt.println("tcp answer ok") }
        }
        if !udp_ok && now - last_ping > 1000 {
            last_ping = now
            ping: string = "ping"
            net.send_udp(udp_client, transmute([]byte)ping, {net.IP4_Loopback, UDP_PORT + options.shift})
            sent_udp = true
        }
        if n, _, error := net.recv_udp(udp_client, buffer[:]); error == nil && string(buffer[:n]) == "pong" && !udp_ok { udp_ok = true; fmt.println("udp answer ok") }
        if n, _, error := net.recv_udp(announce_listener, buffer[:]); error == nil && string(buffer[:n]) == "game here" && !announce_seen { announce_seen = true; fmt.println("announcement seen") }
        time.sleep(time.Millisecond)
    }
    _ = sent_udp
    // a stream of UDP pings through the fake LAN for ten seconds, as a game would send its state: how many come back and how long it takes. The probes of the link run meanwhile.
    if tcp_ok && udp_ok && announce_seen {
        echoStream(link, lan, udp_client, options.shift)
        printStats(link, "guest")
    }
    path: string = "relayed" if link.peers[0].via_relay else "direct"
    if tcp_ok && udp_ok && announce_seen {
        fmt.printfln("RESULT PASS: tcp, udp and the announcement came through (%s)", path)
        return 0
    }
    fmt.printfln("RESULT FAIL: tcp %v udp %v announcement %v (%s)", tcp_ok, udp_ok, announce_seen, path)
    return 1
}
