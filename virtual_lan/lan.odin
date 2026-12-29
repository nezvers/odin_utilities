package fake_lan

import "core:fmt"
import "core:net"
import "core:strconv"
import "core:testing"
import "core:time"
import p2p "../peer_to_peer"

// A fake LAN over a p2p Link, without a network driver: the game of the room owner (the host) is reached by the guests as if it ran on their own network.
//
//   TCP        a guest listens on the TCP ports of the profile; a connection of a game client there is carried to the same port of the host's computer (127.0.0.1) and back
//   UDP        the same for datagrams, one session per client of the guest and one socket per session on the host (replies find their way back)
//   Announce   what the host's game broadcasts (or sends to a multicast group) is caught on the host and sent again on the network of every guest, so the game browser of a guest
//              lists the game; the address it shows is the guest's own, where the listeners above wait
//
// Limits: the guests reach the host, not each other; a game that puts the host's address inside its packets needs `ip` in its profile (rewrite.odin), one that finds the server in another way than the profile lists is not served;
// a guest's computer must have the profile's ports free. One thread: LanUpdate is called from the frame loop right after p2p.LinkUpdate and polls everything, nothing blocks but the connect to
// the game on the loopback. Fixed storage (about 33 MB, `new(FakeLan)`; the system gives only the pages that are used), no allocation while it runs.

TCP_CONNS :: 16                     // game connections per guest
UDP_SESSIONS :: 16                  // game clients per guest
LISTENERS :: 24                     // TCP ports a guest listens on: the profile's and the ones announcements name
DYNAMIC_MAX :: 4
TCP_AHEAD :: 256 * 1024             // bytes of a connection that may be on the way to the other game and not taken by it yet: the sender waits then, and the receiver can hold them all
TOOK_REPORT :: TCP_AHEAD / 4        // what a game took is reported in steps of this: few messages, and the sender never waits for the last step
UDP_IDLE_MS :: 60_000
RECV_PER_UPDATE :: 32               // datagrams or chunks read from one socket in one update
LOG_LINES :: 12
LOG_WIDTH :: 110

Role :: enum u8 {
    NONE,
    HOST,
    GUEST,
}

TcpConn :: struct {
    id: u16,                        // 0 = free
    socket: net.TCP_Socket,
    pending: [CHUNK]byte,           // read from the game, the link had no room for it yet
    pending_length: int,
    out: ^[TCP_AHEAD]byte,          // from the link, the game did not take it yet (`FakeLan.held`)
    out_length: int,
    ahead: int,                     // sent and not reported as taken by the other side
    taken: int,                     // taken by our game and not reported yet
    closing: bool,                  // the other side closed: closed here when `out` is empty
}

UdpSession :: struct {
    id: u16,                        // 0 = free
    port: u16,
    socket: net.UDP_Socket,         // host: the socket that talks to the game
    client: net.Endpoint,           // guest: the game client behind the session
    last_ms: i64,
}

Side :: struct {
    tcp: [TCP_CONNS]TcpConn,
    udp: [UDP_SESSIONS]UdpSession,
    next_id: u16,
    waits: bool,                    // the other side reports what its game takes
}

TcpListener :: struct {
    port: u16,
    socket: net.TCP_Socket,
    open: bool,
}

UdpListener :: struct {
    port: u16,
    socket: net.UDP_Socket,
    open: bool,
}

Capture :: struct {
    socket: net.UDP_Socket,
    open: bool,
}

Stats :: struct {
    tcp_connections: int,
    tcp_bytes_up, tcp_bytes_down: int,      // up: guest to host
    udp_up, udp_down: int,                  // datagrams
    announces: int,
    dropped: int,                           // data that could not be carried (too big, no room)
    window_full: int,                       // times the reliable window of a peer was full when TCP data wanted to go (the game slows down; a lossy or slow link makes it grow)
    rewritten: int,                 // host: addresses replaced (rewrite.odin)
}

FakeLan :: struct {
    role: Role,
    profile: Profile,
    has_profile: bool,
    sides: [p2p.MAX_PEERS]Side,             // host: one per guest; guest: [0] is the host
    held: [p2p.MAX_PEERS][TCP_CONNS][TCP_AHEAD]byte,        // by side and connection, apart so that a `TcpConn` stays small
    tcp_listeners: [LISTENERS]TcpListener,
    udp_listeners: [PORTS_MAX]UdpListener,
    captures: [ANNOUNCE_MAX]Capture,        // host
    port_shift: int,                        // guest: listens (and announces) on the game's port plus this; the host's game still gets the game's own port. For one computer playing both roles (tests, debugging)
    emit: net.UDP_Socket,                   // guest: sends the announcements again
    emit_open: bool,
    local_broadcast_heard: bool,            // a datagram to `LOCAL_BROADCAST` comes back to this computer (not on Android)
    broadcast_blocked: bool,                // this computer does not receive its own broadcasts (a firewall): the guest also delivers announcements to the local addresses
    learned: [DYNAMIC_MAX]u16,              // TCP ports the announcements named (host: allowed, guest: listening)
    learned_count: int,
    rewrite: Rewrite,                       // host: its addresses, replaced in what its game sends when the profile asks (rewrite.odin)
    stats: Stats,
    log: [LOG_LINES][LOG_WIDTH]u8,
    log_lengths: [LOG_LINES]int,
    log_count: int,
}

// The local ports of the emit sockets of every FakeLan of this process: what the host's capture hears from them is not a game's announcement (a host and a guest on one computer, tests)
@(private)
emit_ports: [4]u16

LanLog :: proc(lan: ^FakeLan, format: string, args: ..any) {
    slot: int = lan.log_count % LOG_LINES
    text: string = fmt.bprintf(lan.log[slot][:], format, ..args)
    lan.log_lengths[slot] = len(text)
    lan.log_count += 1
}

// The `age`-th newest log line (0 = the newest)
LanLogLine :: proc(lan: ^FakeLan, age: int) -> (line: string, ok: bool) {
    if age < 0 || age >= min(lan.log_count, LOG_LINES) { return "", false }
    slot: int = (lan.log_count - 1 - age) % LOG_LINES
    return string(lan.log[slot][:lan.log_lengths[slot]]), true
}

// The room owner: opens the sockets that catch the announcements of the profile's game. A capture that cannot be opened is logged and left out.
LanHost :: proc(lan: ^FakeLan, profile: Profile) -> bool {
    LanClose(lan)
    lan.role, lan.profile, lan.has_profile = .HOST, profile, true
    lan.rewrite.count = 0
    if profile.rewrite_ip {
        RewriteGather(&lan.rewrite)
        LanLog(lan, "replacing %d addresses of this computer in what the game sends", lan.rewrite.count)
    }
    for i in 0 ..< lan.profile.announce_count {
        announce: Announce = lan.profile.announce[i]
        socket, ok := UdpOpen(announce.port, announce.group)
        lan.captures[i] = {socket, ok}
        if !ok { LanLog(lan, "cannot listen for announcements on UDP %d (in use?)", announce.port) }
    }
    if lan.profile.announce_count > 0 && !BroadcastHeard() {
        // the host's capture is on the receiving end of the same firewall, only the user can open it
        lan.broadcast_blocked = true
        LanLog(lan, "a firewall drops this computer's own broadcasts")
        broadcastAdvice(lan, lan.profile.announce[0].port)
    }
    return true
}

// A guest: waits for the profile of the room
LanGuest :: proc(lan: ^FakeLan) {
    LanClose(lan)
    lan.role = .GUEST
    lan.rewrite.count = 0
}

// A guest of the room is connected: it gets the profile (call on the PEER_CONNECTED event of the Link)
LanPeerConnected :: proc(lan: ^FakeLan, link: ^p2p.Link, peer: int, now_ms: i64) {
    if lan.role != .HOST { return }
    message: [p2p.MAX_PAYLOAD]byte
    length: int = ProfileEncode(&lan.profile, message[:])
    p2p.LinkSend(link, peer, message[:length], true, now_ms)
    tookSend(link, peer, 0, 0, now_ms)
    LanLog(lan, "%s joined", p2p.LinkPeerName(link, peer))
}

// A guest left (PEER_LOST): its connections end. For a guest that is the host: everything stops.
LanPeerLost :: proc(lan: ^FakeLan, peer: int) {
    if lan.role == .GUEST {
        guestStop(lan)
        return
    }
    sideClear(&lan.sides[peer])
}

LanClose :: proc(lan: ^FakeLan) {
    guestStop(lan)
    for &side in lan.sides { sideClear(&side) }
    for &capture in lan.captures {
        if capture.open { net.close(capture.socket) }
        capture = {}
    }
    lan.role, lan.has_profile, lan.learned_count = .NONE, false, 0
}

// Whether the guest side has opened its ports yet (the profile arrived)
LanReady :: proc(lan: ^FakeLan) -> bool {
    return lan.has_profile
}

// Pump the whole engine: the messages of the Link, then every socket. Call every frame after p2p.LinkUpdate.
LanUpdate :: proc(lan: ^FakeLan, link: ^p2p.Link, now_ms: i64) {
    if lan.role == .NONE { return }
    inbox: [p2p.MAX_PAYLOAD]byte
    for {
        peer, length, ok := p2p.LinkReceive(link, inbox[:])
        if !ok { break }
        if length > 0 { lanHandle(lan, link, peer, inbox[:length], now_ms) }
    }
    switch lan.role {
    case .HOST:
        capturePump(lan, link, now_ms)
        for peer in 0 ..< p2p.MAX_PEERS {
            if link.peers[peer].state != .CONNECTED { continue }
            hostUdpPump(lan, link, peer, now_ms)
            tcpPump(lan, link, peer, now_ms)
        }
    case .GUEST:
        if lan.has_profile {
            guestAccept(lan, link, now_ms)
            guestUdpPump(lan, link, now_ms)
            tcpPump(lan, link, 0, now_ms)
        }
    case .NONE:
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------------------
// Messages

@(private)
lanHandle :: proc(lan: ^FakeLan, link: ^p2p.Link, peer: int, data: []byte, now_ms: i64) {
    kind: MsgKind = MsgKind(data[0])
    body: []byte = data[1:]
    switch kind {
    case .PROFILE:
        if lan.role != .GUEST { return }
        profile, ok := ProfileDecode(data)
        if ok { guestApply(lan, profile) }
    case .TCP_OPEN:
        if lan.role != .HOST || len(body) < 4 { return }
        id, port: u16 = wireGet16(body), wireGet16(body[2:])
        hostOpen(lan, link, peer, id, port, now_ms)
    case .TCP_DATA:
        if len(body) < 3 { return }
        conn: ^TcpConn = tcpFind(&lan.sides[peer], wireGet16(body))
        if conn == nil { return }
        if !connWrite(conn, body[2:]) {
            lan.stats.dropped += len(body) - 2
            connClose(link, conn, peer, now_ms, true)
            return
        }
        lan.stats.tcp_bytes_down += len(body) - 2 if lan.role == .GUEST else 0
        lan.stats.tcp_bytes_up += len(body) - 2 if lan.role == .HOST else 0
    case .TCP_CLOSE:
        if len(body) < 2 { return }
        conn: ^TcpConn = tcpFind(&lan.sides[peer], wireGet16(body))
        if conn != nil { conn.closing = true }
    case .TCP_TOOK:
        if len(body) < 6 { return }
        side: ^Side = &lan.sides[peer if lan.role == .HOST else 0]
        id: u16 = wireGet16(body)
        if id == 0 {
            // the guest answers the host's hello, once
            if lan.role == .GUEST && !side.waits { tookSend(link, peer, 0, 0, now_ms) }
            side.waits = true
        } else if conn := tcpFind(side, id); conn != nil {
            conn.ahead = max(conn.ahead - (int(wireGet16(body[2:])) << 16 | int(wireGet16(body[4:]))), 0)
        }
    case .UDP:
        if len(body) < 4 { return }
        if lan.role == .HOST { hostUdp(lan, peer, wireGet16(body), wireGet16(body[2:]), body[4:], now_ms) } else { guestUdp(lan, wireGet16(body), body[4:]) }
    case .ANNOUNCE:
        if lan.role != .GUEST || len(body) < 1 { return }
        guestAnnounce(lan, int(body[0]), body[1:])
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------------------
// TCP, both sides

@(private)
tcpFind :: proc(side: ^Side, id: u16) -> ^TcpConn {
    if id == 0 { return nil }
    for &conn in side.tcp { if conn.id == id { return &conn } }
    return nil
}

@(private)
tcpFree :: proc(side: ^Side) -> (conn: ^TcpConn, index: int) {
    for &free, i in side.tcp { if free.id == 0 { return &free, i } }
    return nil, 0
}

@(private)
tookSend :: proc(link: ^p2p.Link, peer: int, id: u16, count: int, now_ms: i64) -> bool {
    message: [7]byte = {byte(MsgKind.TCP_TOOK), 0, 0, 0, 0, 0, 0}
    wirePut16(message[1:], id)
    wirePut16(message[3:], u16(count >> 16))
    wirePut16(message[5:], u16(count))
    return p2p.LinkSend(link, peer, message[:], true, now_ms)
}

@(private)
sideNextId :: proc(side: ^Side) -> u16 {
    side.next_id += 1
    if side.next_id == 0 { side.next_id = 1 }
    return side.next_id
}

@(private)
sideClear :: proc(side: ^Side) {
    for &conn in side.tcp {
        if conn.id != 0 { net.close(conn.socket) }
        conn.id = 0
    }
    for &session in side.udp {
        if session.id != 0 && session.socket != {} { net.close(session.socket) }
        session.id = 0
    }
    side.waits = false
}

// Ends a connection here; `tell` sends the other side a TCP_CLOSE
@(private)
connClose :: proc(link: ^p2p.Link, conn: ^TcpConn, peer: int, now_ms: i64, tell: bool) {
    if tell {
        message: [3]byte = {byte(MsgKind.TCP_CLOSE), 0, 0}
        wirePut16(message[1:], conn.id)
        p2p.LinkSend(link, peer, message[:], true, now_ms)
    }
    net.close(conn.socket)
    conn^ = {}
}

// Bytes for the game: straight to its socket, what it does not take waits in `out`. False when even that is full.
@(private)
connWrite :: proc(conn: ^TcpConn, data: []byte) -> bool {
    rest: []byte = data
    if conn.out_length == 0 {
        written, error := net.send_tcp(conn.socket, rest)
        if error != nil && error != .Would_Block { return false }
        rest = rest[written:]
        conn.taken += written
    }
    if conn.out_length + len(rest) > TCP_AHEAD { return false }      // a side that waits for our reports never gets here
    copy(conn.out[conn.out_length:], rest)
    conn.out_length += len(rest)
    return true
}

// One side's connections: flush what the game has not taken, read what the game says and send it
@(private)
tcpPump :: proc(lan: ^FakeLan, link: ^p2p.Link, peer: int, now_ms: i64) {
    side: ^Side = &lan.sides[peer]
    for &conn in side.tcp {
        if conn.id == 0 { continue }
        if conn.out_length > 0 {
            written, error := net.send_tcp(conn.socket, conn.out[:conn.out_length])
            if error != nil && error != .Would_Block {
                connClose(link, &conn, peer, now_ms, true)
                continue
            }
            if written > 0 { copy(conn.out[:], conn.out[written:conn.out_length]) }       // a game that reads nothing must not cost a move of it all every time
            conn.out_length -= written
            conn.taken += written
        }
        if conn.closing {
            if conn.out_length == 0 { connClose(link, &conn, peer, now_ms, false) }
            continue
        }
        if side.waits && conn.taken >= TOOK_REPORT && tookSend(link, peer, conn.id, conn.taken, now_ms) { conn.taken = 0 }
        for _ in 0 ..< RECV_PER_UPDATE {
            if side.waits && conn.ahead + CHUNK > TCP_AHEAD { break }       // the other game is behind: ours slows down
            if conn.pending_length == 0 {
                got, error := net.recv_tcp(conn.socket, conn.pending[:])
                if error == .Would_Block { break }
                if error != nil || got == 0 {
                    connClose(link, &conn, peer, now_ms, true)
                    break
                }
                conn.pending_length = got
                if lan.role == .HOST { lan.stats.rewritten += RewriteApply(&lan.rewrite, conn.pending[:got]) }
            }
            message: [p2p.MAX_PAYLOAD]byte
            message[0] = byte(MsgKind.TCP_DATA)
            wirePut16(message[1:], conn.id)
            copy(message[3:], conn.pending[:conn.pending_length])
            if !p2p.LinkSend(link, peer, message[:3 + conn.pending_length], true, now_ms) {     // the window is full: the game's data waits, the socket fills up and the game slows down
                lan.stats.window_full += 1
                break
            }
            if lan.role == .GUEST { lan.stats.tcp_bytes_up += conn.pending_length } else { lan.stats.tcp_bytes_down += conn.pending_length }
            conn.ahead += conn.pending_length
            conn.pending_length = 0
        }
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------------------
// Host

@(private)
hostAllows :: proc(lan: ^FakeLan, port: u16) -> bool {
    if ProfileHasTcp(&lan.profile, port) { return true }
    for i in 0 ..< lan.learned_count { if lan.learned[i] == port { return true } }
    return false
}

// A guest's game client connected: connect to the game here, if the profile allows that port
@(private)
hostOpen :: proc(lan: ^FakeLan, link: ^p2p.Link, peer: int, id, port: u16, now_ms: i64) {
    side: ^Side = &lan.sides[peer]
    reply :: proc(link: ^p2p.Link, peer: int, id: u16, now_ms: i64) {
        message: [3]byte = {byte(MsgKind.TCP_CLOSE), 0, 0}
        wirePut16(message[1:], id)
        p2p.LinkSend(link, peer, message[:], true, now_ms)
    }
    conn, index := tcpFree(side)
    if !hostAllows(lan, port) || conn == nil || tcpFind(side, id) != nil {
        LanLog(lan, "refused a connection to TCP %d", port)
        reply(link, peer, id, now_ms)
        return
    }
    socket, ok := TcpDialLocal(port)
    if !ok {
        LanLog(lan, "the game does not answer on TCP %d", port)
        reply(link, peer, id, now_ms)
        return
    }
    conn^ = {id = id, socket = socket, out = &lan.held[peer][index]}
    lan.stats.tcp_connections += 1
}

// A datagram of a guest's game client for the game here
@(private)
hostUdp :: proc(lan: ^FakeLan, peer: int, id, port: u16, payload: []byte, now_ms: i64) {
    side: ^Side = &lan.sides[peer]
    session: ^UdpSession
    for &candidate in side.udp { if candidate.id == id && id != 0 { session = &candidate } }
    if session == nil {
        if !ProfileHasUdp(&lan.profile, port) || id == 0 { return }
        session = udpFreeSession(side, now_ms)
        socket, ok := UdpOpen(0)
        if !ok { return }
        session^ = {id = id, port = port, socket = socket, last_ms = now_ms}
    }
    session.last_ms = now_ms
    net.send_udp(session.socket, payload, {net.IP4_Loopback, int(session.port)})
    lan.stats.udp_up += 1
}

// A free session, or the one that was not used for the longest time
@(private)
udpFreeSession :: proc(side: ^Side, now_ms: i64) -> ^UdpSession {
    oldest: ^UdpSession = &side.udp[0]
    for &session in side.udp {
        if session.id == 0 { return &session }
        if session.last_ms < oldest.last_ms { oldest = &session }
    }
    if oldest.socket != {} { net.close(oldest.socket) }
    oldest.id = 0
    return oldest
}

// What the games of the guests answer, back to them; sessions that were quiet for a minute end
@(private)
hostUdpPump :: proc(lan: ^FakeLan, link: ^p2p.Link, peer: int, now_ms: i64) {
    side: ^Side = &lan.sides[peer]
    datagram: [p2p.MAX_PAYLOAD]byte
    for &session in side.udp {
        if session.id == 0 { continue }
        if now_ms - session.last_ms > UDP_IDLE_MS {
            net.close(session.socket)
            session.id = 0
            continue
        }
        for _ in 0 ..< RECV_PER_UPDATE {
            length, _, error := net.recv_udp(session.socket, datagram[5:])
            if error != nil { break }
            lan.stats.rewritten += RewriteApply(&lan.rewrite, datagram[5:5 + length])
            datagram[0] = byte(MsgKind.UDP)
            wirePut16(datagram[1:], session.id)
            wirePut16(datagram[3:], session.port)
            p2p.LinkSend(link, peer, datagram[:5 + length], false, now_ms)
            lan.stats.udp_down += 1
        }
    }
}

// The announcements of the host's game: sent to every guest (the datagram is cut by the buffer when it is longer than a message)
@(private)
capturePump :: proc(lan: ^FakeLan, link: ^p2p.Link, now_ms: i64) {
    datagram: [p2p.MAX_PAYLOAD]byte
    for index in 0 ..< lan.profile.announce_count {
        if !lan.captures[index].open { continue }
        for _ in 0 ..< RECV_PER_UPDATE {
            length, from, error := net.recv_udp(lan.captures[index].socket, datagram[2:])
            if error != nil { break }
            if isEmitPort(u16(from.port)) { continue }          // our own guest's copy of an announcement, on this same computer
            lan.stats.rewritten += RewriteApply(&lan.rewrite, datagram[2:2 + length])
            datagram[0] = byte(MsgKind.ANNOUNCE)
            datagram[1] = byte(index)
            if lan.profile.announce[index].flags != {} {
                if port, found := announcedPort(datagram[2:2 + length], lan.profile.announce[index].flags); found { dynamicAdd(lan, port) }
            }
            p2p.LinkBroadcast(link, datagram[:2 + length], false, now_ms)
            lan.stats.announces += 1
        }
    }
}

@(private)
isEmitPort :: proc(port: u16) -> bool {
    for known in emit_ports { if known == port && port != 0 { return true } }
    return false
}

@(private)
dynamicAdd :: proc(lan: ^FakeLan, port: u16) -> bool {
    for i in 0 ..< lan.learned_count { if lan.learned[i] == port { return false } }
    if lan.learned_count >= DYNAMIC_MAX {
        copy(lan.learned[:], lan.learned[1:])           // the oldest goes
        lan.learned_count -= 1
    }
    lan.learned[lan.learned_count] = port
    lan.learned_count += 1
    return true
}

// The TCP port an announcement names: Minecraft `[MOTD]text[/MOTD][AD]25565[/AD]`, Terraria the number after its magic
announcedPort :: proc(data: []byte, flags: bit_set[ProfileFlag; u8]) -> (port: u16, ok: bool) {
    if .TCP_PORT_TERRARIA in flags {
        if len(data) < 8 || data[0] != 0xf2 || data[1] != 0x03 || data[2] != 0 || data[3] != 0 { return 0, false }
        number: int = int(data[4]) | int(data[5]) << 8 | int(data[6]) << 16 | int(data[7]) << 24
        return u16(number), number > 0 && number < 65536
    }
    text: []byte = data
    open: string = "[AD]"
    shut: string = "[/AD]"
    s: string = string(text)
    start: int = -1
    for i in 0 ..< len(s) - len(open) + 1 { if s[i:i + len(open)] == open { start = i + len(open); break } }
    if start < 0 { return 0, false }
    for i in start ..< len(s) - len(shut) + 1 {
        if s[i:i + len(shut)] == shut {
            number, parsed := strconv.parse_int(s[start:i])
            return u16(number), parsed && number > 0 && number < 65536
        }
    }
    return 0, false
}

// ---------------------------------------------------------------------------------------------------------------------------------------------
// Guest

// The ports of the room's profile are opened here
@(private)
guestApply :: proc(lan: ^FakeLan, profile: Profile) {
    guestStop(lan)
    lan.profile, lan.has_profile = profile, true
    LanLog(lan, "room: %s", ProfileName(&lan.profile))
    for i in 0 ..< lan.profile.tcp_count { guestListenTcp(lan, lan.profile.tcp[i]) }
    for i in 0 ..< lan.profile.udp_count {
        port: u16 = lan.profile.udp[i]
        socket, ok := UdpOpen(u16(int(port) + lan.port_shift))
        lan.udp_listeners[i] = {port, socket, ok}
        if !ok { LanLog(lan, "cannot listen on UDP %d (in use?)", port) }
    }
    if lan.profile.announce_count > 0 || lan.profile.udp_count > 0 {
        lan.emit, lan.emit_open = UdpOpen(0)
        if lan.emit_open { emitPortAdd(UdpPort(lan.emit)) }
    }
    lan.broadcast_blocked = lan.profile.announce_count > 0 && !BroadcastHeard()
    lan.local_broadcast_heard = BroadcastHeard(LOCAL_BROADCAST)
    if lan.broadcast_blocked { LanLog(lan, "firewall: announcements go to local addresses too") }
}

@(private)
emitPortAdd :: proc(port: u16) {
    for &known in emit_ports { if known == 0 { known = port; return } }
}

@(private)
guestListenTcp :: proc(lan: ^FakeLan, port: u16) {
    for listener in lan.tcp_listeners { if listener.open && listener.port == port { return } }
    for &listener in lan.tcp_listeners {
        if listener.open { continue }
        socket, ok := TcpListen(u16(int(port) + lan.port_shift))
        listener = {port, socket, ok}
        if !ok { LanLog(lan, "cannot listen on TCP %d (in use?)", port) }
        return
    }
    LanLog(lan, "no room for TCP %d", port)
}

// Closes every port and connection of the guest side
@(private)
guestStop :: proc(lan: ^FakeLan) {
    for &listener in lan.tcp_listeners {
        if listener.open { net.close(listener.socket) }
        listener = {}
    }
    for &listener in lan.udp_listeners {
        if listener.open { net.close(listener.socket) }
        listener = {}
    }
    if lan.emit_open {
        port: u16 = UdpPort(lan.emit)
        for &known in emit_ports { if known == port { known = 0 } }
        net.close(lan.emit)
    }
    lan.emit_open = false
    sideClear(&lan.sides[0])
    if lan.role == .GUEST { lan.has_profile = false }
}

// Game clients that connected to the forwarded ports: each becomes a connection to the host
@(private)
guestAccept :: proc(lan: ^FakeLan, link: ^p2p.Link, now_ms: i64) {
    side: ^Side = &lan.sides[0]
    for &listener in lan.tcp_listeners {
        if !listener.open { continue }
        for _ in 0 ..< 4 {
            client, _, error := net.accept_tcp(listener.socket)
            if error != nil { break }
            conn, index := tcpFree(side)
            if conn == nil || net.set_blocking(client, false) != nil {
                net.close(client)
                lan.stats.dropped += 1
                continue
            }
            _ = net.set_option(client, .TCP_Nodelay, true)
            id: u16 = sideNextId(side)
            message: [5]byte = {byte(MsgKind.TCP_OPEN), 0, 0, 0, 0}
            wirePut16(message[1:], id)
            wirePut16(message[3:], listener.port)
            if !p2p.LinkSend(link, 0, message[:], true, now_ms) {
                net.close(client)
                lan.stats.dropped += 1
                continue
            }
            conn^ = {id = id, socket = client, out = &lan.held[0][index]}
            lan.stats.tcp_connections += 1
        }
    }
}

// Datagrams of the guest's game clients go to the host; a client is a session
@(private)
guestUdpPump :: proc(lan: ^FakeLan, link: ^p2p.Link, now_ms: i64) {
    side: ^Side = &lan.sides[0]
    datagram: [p2p.MAX_PAYLOAD]byte
    for &session in side.udp {
        if session.id != 0 && now_ms - session.last_ms > UDP_IDLE_MS { session.id = 0 }
    }
    for listener in lan.udp_listeners {
        if !listener.open { continue }
        for _ in 0 ..< RECV_PER_UPDATE {
            length, from, error := net.recv_udp(listener.socket, datagram[5:])
            if error != nil { break }
            if isEmitPort(u16(from.port)) { continue }          // our own announcement, heard by our own listener
            session: ^UdpSession
            for &candidate in side.udp {
                if candidate.id != 0 && candidate.port == listener.port && candidate.client == from { session = &candidate }
            }
            if session == nil {
                session = udpFreeSession(side, now_ms)
                session^ = {id = sideNextId(side), port = listener.port, client = from}
            }
            session.last_ms = now_ms
            datagram[0] = byte(MsgKind.UDP)
            wirePut16(datagram[1:], session.id)
            wirePut16(datagram[3:], session.port)
            p2p.LinkSend(link, 0, datagram[:5 + length], false, now_ms)
            lan.stats.udp_up += 1
        }
    }
}

// An answer of the host's game for one of the guest's clients
@(private)
guestUdp :: proc(lan: ^FakeLan, id: u16, payload: []byte) {
    for &session in lan.sides[0].udp {
        if session.id != id || id == 0 { continue }
        for listener in lan.udp_listeners {
            if listener.open && listener.port == session.port {
                net.send_udp(listener.socket, payload, session.client)
                lan.stats.udp_down += 1
            }
        }
        return
    }
}

// An announcement of the host's game, sent again here: by broadcast or to its multicast group
@(private)
guestAnnounce :: proc(lan: ^FakeLan, index: int, payload: []byte) {
    if !lan.has_profile || !lan.emit_open || index >= lan.profile.announce_count { return }
    announce: Announce = lan.profile.announce[index]
    target: net.IP4_Address = {255, 255, 255, 255}
    if announce.group != {} { target = net.IP4_Address(announce.group) }
    port: int = int(announce.port) + lan.port_shift
    net.send_udp(lan.emit, payload, {target, port})
    if lan.broadcast_blocked {
        // the copy above never reaches the game on this computer. The loopback is let through (`LOCAL_BROADCAST`); a multicast sent over the loopback does not arrive
        // (measured), a plain datagram does
        local: net.IP4_Address = LOCAL_BROADCAST if announce.group == {} else net.IP4_Loopback
        net.send_udp(lan.emit, payload, {local, port})
        // a system that takes a send to 127.255.255.255 and delivers it nowhere (Android, measured) gets the plain loopback too
        if !lan.local_broadcast_heard && local != net.IP4_Loopback { net.send_udp(lan.emit, payload, {net.IP4_Loopback, port}) }
    }
    lan.stats.announces += 1
    if announce.flags != {} {
        if named, found := announcedPort(payload, announce.flags); found { guestListenTcp(lan, named) }
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------------------
// Tests: host and guest in one process over loopback with stand in games. The guest listens 1000 ports higher (`port_shift`) because the stand in server holds the game's own ports on this
// same computer. The ports are high and made for the test; no other program should hold them.

@(private="file")
TEST_TCP :: 47731
@(private="file")
TEST_UDP :: 47732
@(private="file")
TEST_ANNOUNCE :: 47733
@(private="file")
TEST_SHIFT :: 1000
// the test with several guests runs at the same time as the one above: ports of its own
@(private="file")
MANY_TCP :: 47741
@(private="file")
MANY_ANNOUNCE :: 47743

@(private="file")
testConnect :: proc(t: ^testing.T, host: ^p2p.Link, guest: ^p2p.Link, now: ^i64) -> bool {
    p2p.LinkGatherBegin(host, nil, now^)
    p2p.LinkGatherBegin(guest, nil, now^)
    for _ in 0 ..< 4 { testPump(host, guest, nil, nil, now) }
    p2p.LinkHost(host, "Room owner")
    text: [p2p.CODE_TEXT_MAX]byte
    invite_text, ok := p2p.InviteEncode(p2p.LinkMakeInvite(host), text[:])
    invite, invite_ok := p2p.InviteDecode(invite_text)
    testing.expect(t, ok && invite_ok && p2p.LinkJoin(guest, invite, "Friend", now^))
    reply_text: [p2p.CODE_TEXT_MAX]byte
    reply_code, reply_ok := p2p.InviteEncode(p2p.LinkMakeInvite(guest), reply_text[:])
    reply, decoded := p2p.InviteDecode(reply_code)
    testing.expect(t, reply_ok && decoded)
    _, accepted := p2p.LinkAcceptReply(host, reply, now^)
    testing.expect(t, accepted)
    return accepted
}

// One step: both links, both engines, a moment of real time for the loopback datagrams
@(private="file")
testPump :: proc(host: ^p2p.Link, guest: ^p2p.Link, host_lan: ^FakeLan, guest_lan: ^FakeLan, now: ^i64) {
    now^ += 10
    p2p.LinkUpdate(host, now^)
    p2p.LinkUpdate(guest, now^)
    for {
        event, ok := p2p.LinkPollEvent(host)
        if !ok { break }
        if event.kind == .PEER_CONNECTED && host_lan != nil { LanPeerConnected(host_lan, host, event.peer, now^) }
    }
    for { _, ok := p2p.LinkPollEvent(guest); if !ok { break } }
    if host_lan != nil { LanUpdate(host_lan, host, now^) }
    if guest_lan != nil { LanUpdate(guest_lan, guest, now^) }
    time.sleep(time.Millisecond)
}

// Pump until `done` says so (at most `steps` steps); true when it did
@(private="file")
testUntil :: proc(host: ^p2p.Link, guest: ^p2p.Link, host_lan: ^FakeLan, guest_lan: ^FakeLan, now: ^i64, done: proc(user: rawptr) -> bool, user: rawptr, steps: int = 300) -> bool {
    for _ in 0 ..< steps {
        testPump(host, guest, host_lan, guest_lan, now)
        if done(user) { return true }
    }
    return false
}

@(private="file")
TestState :: struct {
    served, client: net.TCP_Socket,
    udp_client: net.UDP_Socket,
    udp_server: net.UDP_Socket,
    server: net.TCP_Socket,
    buffer: [64]byte,
    got: int,
    from: net.Endpoint,
    listener: net.UDP_Socket,
}

@(test)
test_a_game_is_reached_through_the_fake_lan :: proc(t: ^testing.T) {
    host: ^p2p.Link = new(p2p.Link)
    guest: ^p2p.Link = new(p2p.Link)
    host_lan: ^FakeLan = new(FakeLan)
    guest_lan: ^FakeLan = new(FakeLan)
    defer { free(host); free(guest); free(host_lan); free(guest_lan) }
    config: p2p.LinkConfig = {loopback_only = true}
    testing.expect(t, p2p.LinkInit(host, config) && p2p.LinkInit(guest, config))
    defer { p2p.LinkClose(host); p2p.LinkClose(guest) }
    now: i64 = 1000
    if !testConnect(t, host, guest, &now) { return }

    // the stand in game of the room owner: a TCP server and a UDP server
    state: TestState
    server, listen_error := net.listen_tcp({net.IP4_Loopback, TEST_TCP})
    testing.expect(t, listen_error == nil)
    if listen_error != nil { return }
    defer net.close(server)
    _ = net.set_blocking(server, false)
    state.server = server
    udp_server, udp_ok := UdpOpen(TEST_UDP)
    testing.expect(t, udp_ok)
    defer net.close(udp_server)
    state.udp_server = udp_server

    profile, parsed := ProfileParse("t47731 u47732 a47733", "test game")
    testing.expect(t, parsed)
    testing.expect(t, LanHost(host_lan, profile))
    // as if the profile asked for it and this were the host's address: what the game sends changes, what the guest sends does not
    RewriteAdd(&host_lan.rewrite, {192, 168, 1, 5})
    LanGuest(guest_lan)
    guest_lan.port_shift = TEST_SHIFT
    defer { LanClose(host_lan); LanClose(guest_lan) }
    testing.expect(t, testUntil(host, guest, host_lan, guest_lan, &now, proc(user: rawptr) -> bool { return false }, nil, 60) || LanReady(guest_lan), "the profile reached the guest")

    // TCP: a client of the guest's side connects to the guest's port, the server of the host accepts, both talk
    client, dial_error := net.dial_tcp_from_endpoint({net.IP4_Loopback, TEST_TCP + TEST_SHIFT})
    testing.expect(t, dial_error == nil)
    if dial_error != nil { return }
    defer net.close(client)
    _ = net.set_blocking(client, false)
    state.client = client
    testing.expect(t, testUntil(host, guest, host_lan, guest_lan, &now, proc(user: rawptr) -> bool {
        state: ^TestState = cast(^TestState)user
        connection, _, error := net.accept_tcp(state.server)
        if error == nil { state.served = connection; _ = net.set_blocking(connection, false) }
        return state.served != {}
    }, &state), "the game's server got the connection")
    if state.served == {} { return }
    defer net.close(state.served)
    greeting: string = "hello 192.168.1.5"
    _, _ = net.send_tcp(client, transmute([]byte)greeting)
    testing.expect(t, testUntil(host, guest, host_lan, guest_lan, &now, proc(user: rawptr) -> bool {
        state: ^TestState = cast(^TestState)user
        n, _ := net.recv_tcp(state.served, state.buffer[state.got:])
        state.got += max(n, 0)
        return state.got >= len("hello 192.168.1.5")
    }, &state), "the server got what the client said")
    testing.expect_value(t, string(state.buffer[:state.got]), greeting)
    answer: string = "join 192.168.1.5"
    _, _ = net.send_tcp(state.served, transmute([]byte)answer)
    state.got = 0
    testing.expect(t, testUntil(host, guest, host_lan, guest_lan, &now, proc(user: rawptr) -> bool {
        state: ^TestState = cast(^TestState)user
        n, _ := net.recv_tcp(state.client, state.buffer[state.got:])
        state.got += max(n, 0)
        return state.got >= len("join 192.168.1.5")
    }, &state), "the client got the answer")
    testing.expect_value(t, string(state.buffer[:state.got]), "join 127.100.0.1")
    // a game that does not listen: the connection is closed again, and a port outside the profile is refused
    net.close(state.served)
    state.served = {}
    state.got = 0
    testing.expect(t, testUntil(host, guest, host_lan, guest_lan, &now, proc(user: rawptr) -> bool {
        state: ^TestState = cast(^TestState)user
        n, error := net.recv_tcp(state.client, state.buffer[:])
        return error != nil && error != .Would_Block || (error == nil && n == 0)
    }, &state), "the server's end closing reaches the client")

    // UDP: a client sends to the guest's port, the host's game sees a datagram and answers it
    udp_client, udp_client_ok := UdpOpen(0)
    testing.expect(t, udp_client_ok)
    defer net.close(udp_client)
    state.udp_client = udp_client
    ping: string = "ping"
    net.send_udp(udp_client, transmute([]byte)ping, {net.IP4_Loopback, TEST_UDP + TEST_SHIFT})
    state.got = 0
    testing.expect(t, testUntil(host, guest, host_lan, guest_lan, &now, proc(user: rawptr) -> bool {
        state: ^TestState = cast(^TestState)user
        n, from, error := net.recv_udp(state.udp_server, state.buffer[:])
        if error != nil { return false }
        state.got, state.from = n, from
        return true
    }, &state), "the game's UDP server got the datagram")
    testing.expect_value(t, string(state.buffer[:state.got]), ping)
    pong: string = "pong 192.168.1.5"
    net.send_udp(udp_server, transmute([]byte)pong, state.from)
    state.got = 0
    testing.expect(t, testUntil(host, guest, host_lan, guest_lan, &now, proc(user: rawptr) -> bool {
        state: ^TestState = cast(^TestState)user
        n, _, error := net.recv_udp(state.udp_client, state.buffer[:])
        if error != nil { return false }
        state.got = n
        return true
    }, &state), "the answer reached the client")
    testing.expect_value(t, string(state.buffer[:state.got]), "pong 127.100.0.1")
    testing.expect_value(t, host_lan.stats.rewritten, 2)

    // an announcement of the game: caught by the host, sent again by the guest on the guest's network (here to port 47733 + shift)
    listener, listener_ok := UdpOpen(TEST_ANNOUNCE + TEST_SHIFT)
    testing.expect(t, listener_ok)
    defer net.close(listener)
    state.listener = listener
    advertiser, advertiser_ok := UdpOpen(0)
    testing.expect(t, advertiser_ok)
    defer net.close(advertiser)
    advert: string = "game here"
    net.send_udp(advertiser, transmute([]byte)advert, {net.IP4_Loopback, TEST_ANNOUNCE})
    state.got = 0
    testing.expect(t, testUntil(host, guest, host_lan, guest_lan, &now, proc(user: rawptr) -> bool {
        state: ^TestState = cast(^TestState)user
        n, _, error := net.recv_udp(state.listener, state.buffer[:])
        if error != nil { return false }
        state.got = n
        return true
    }, &state), "the announcement came out on the guest's network")
    testing.expect_value(t, string(state.buffer[:state.got]), advert)
    testing.expect(t, host_lan.stats.announces >= 1 && guest_lan.stats.announces >= 1)
}

// Several guests: every guest has its own connections on the host's side, the answers go back to the guest that asked, and an announcement reaches all of them
@(private="file")
testPumpMany :: proc(host: ^p2p.Link, guests: []^p2p.Link, host_lan: ^FakeLan, guest_lans: []^FakeLan, now: ^i64) {
    now^ += 10
    p2p.LinkUpdate(host, now^)
    for guest in guests { p2p.LinkUpdate(guest, now^) }
    for {
        event, ok := p2p.LinkPollEvent(host)
        if !ok { break }
        if event.kind == .PEER_CONNECTED { LanPeerConnected(host_lan, host, event.peer, now^) }
    }
    for guest in guests { for { _, ok := p2p.LinkPollEvent(guest); if !ok { break } } }
    LanUpdate(host_lan, host, now^)
    for guest_lan, i in guest_lans { LanUpdate(guest_lan, guests[i], now^) }
    time.sleep(time.Millisecond)
}

@(test)
test_two_guests_reach_one_game_and_get_their_own_answers :: proc(t: ^testing.T) {
    GUESTS :: 2
    host: ^p2p.Link = new(p2p.Link)
    host_lan: ^FakeLan = new(FakeLan)
    guests: [GUESTS]^p2p.Link
    guest_lans: [GUESTS]^FakeLan
    for i in 0 ..< GUESTS { guests[i], guest_lans[i] = new(p2p.Link), new(FakeLan) }
    defer { free(host); free(host_lan); for i in 0 ..< GUESTS { free(guests[i]); free(guest_lans[i]) } }
    config: p2p.LinkConfig = {loopback_only = true}
    testing.expect(t, p2p.LinkInit(host, config))
    defer p2p.LinkClose(host)
    for guest in guests { testing.expect(t, p2p.LinkInit(guest, config)) }
    defer { for guest in guests { p2p.LinkClose(guest) } }
    now: i64 = 1000
    p2p.LinkGatherBegin(host, nil, now)
    for guest in guests { p2p.LinkGatherBegin(guest, nil, now) }
    for _ in 0 ..< 4 {
        now += 10
        p2p.LinkUpdate(host, now)
        for guest in guests { p2p.LinkUpdate(guest, now) }
        time.sleep(time.Millisecond)
    }
    p2p.LinkHost(host, "Room owner")
    text: [p2p.CODE_TEXT_MAX]byte
    invite_text, _ := p2p.InviteEncode(p2p.LinkMakeInvite(host), text[:])
    invite, invite_ok := p2p.InviteDecode(invite_text)
    testing.expect(t, invite_ok)
    // the same invite code serves every guest
    for guest in guests {
        testing.expect(t, p2p.LinkJoin(guest, invite, "Friend", now))
        reply_text: [p2p.CODE_TEXT_MAX]byte
        reply_code, _ := p2p.InviteEncode(p2p.LinkMakeInvite(guest), reply_text[:])
        reply, _ := p2p.InviteDecode(reply_code)
        _, accepted := p2p.LinkAcceptReply(host, reply, now)
        testing.expect(t, accepted)
    }

    server, listen_error := net.listen_tcp({net.IP4_Loopback, MANY_TCP})
    testing.expect(t, listen_error == nil)
    if listen_error != nil { return }
    defer net.close(server)
    _ = net.set_blocking(server, false)
    profile, _ := ProfileParse("t47741 a47743", "test game")
    testing.expect(t, LanHost(host_lan, profile))
    defer LanClose(host_lan)
    for guest_lan, i in guest_lans {
        LanGuest(guest_lan)
        guest_lan.port_shift = TEST_SHIFT + i * 100       // two guests on one computer need ports of their own
    }
    defer { for guest_lan in guest_lans { LanClose(guest_lan) } }
    ready: bool
    for _ in 0 ..< 300 {
        testPumpMany(host, guests[:], host_lan, guest_lans[:], &now)
        ready = LanReady(guest_lans[0]) && LanReady(guest_lans[1])
        if ready { break }
    }
    testing.expect(t, ready, "the profile reached both guests")
    if !ready { return }

    clients: [GUESTS]net.TCP_Socket
    for i in 0 ..< GUESTS {
        client, dial_error := net.dial_tcp_from_endpoint({net.IP4_Loopback, MANY_TCP + TEST_SHIFT + i * 100})
        testing.expect(t, dial_error == nil)
        if dial_error != nil { return }
        _ = net.set_blocking(client, false)
        clients[i] = client
    }
    defer { for client in clients { net.close(client) } }
    greetings: [GUESTS]string = {"from guest zero", "from guest one"}
    for i in 0 ..< GUESTS { _, _ = net.send_tcp(clients[i], transmute([]byte)greetings[i]) }
    // the game's server accepts both and answers each connection with what it heard, in upper case
    served: [GUESTS]net.TCP_Socket
    heard: [GUESTS][64]byte
    heard_length: [GUESTS]int
    served_count: int
    for _ in 0 ..< 400 {
        testPumpMany(host, guests[:], host_lan, guest_lans[:], &now)
        connection, _, accept_error := net.accept_tcp(server)
        if accept_error == nil && served_count < GUESTS { _ = net.set_blocking(connection, false); served[served_count] = connection; served_count += 1 }
        done: bool = served_count == GUESTS
        for i in 0 ..< served_count {
            n, _ := net.recv_tcp(served[i], heard[i][heard_length[i]:])
            heard_length[i] += max(n, 0)
            if heard_length[i] < len(greetings[0]) - 1 { done = false }
        }
        if done { break }
    }
    defer { for connection in served { if connection != {} { net.close(connection) } } }
    testing.expect_value(t, served_count, GUESTS)
    if served_count != GUESTS { return }
    heard_ok: [GUESTS]bool
    for i in 0 ..< GUESTS {
        text: string = string(heard[i][:heard_length[i]])
        for k in 0 ..< GUESTS { if text == greetings[k] { heard_ok[k] = true } }
        // the answer goes back through the connection it came from: each client must get its own greeting back
        reply: [64]byte
        for k in 0 ..< len(text) { reply[k] = text[k] - 32 if text[k] >= 'a' && text[k] <= 'z' else text[k] }
        _, _ = net.send_tcp(served[i], reply[:len(text)])
    }
    testing.expect(t, heard_ok[0] && heard_ok[1], "the server heard each guest's own words")
    got: [GUESTS][64]byte
    got_length: [GUESTS]int
    for _ in 0 ..< 400 {
        testPumpMany(host, guests[:], host_lan, guest_lans[:], &now)
        done: bool = true
        for i in 0 ..< GUESTS {
            n, _ := net.recv_tcp(clients[i], got[i][got_length[i]:])
            got_length[i] += max(n, 0)
            if got_length[i] < len(greetings[i]) { done = false }
        }
        if done { break }
    }
    for i in 0 ..< GUESTS {
        upper: [64]byte
        for k in 0 ..< len(greetings[i]) { c: byte = greetings[i][k]; upper[k] = c - 32 if c >= 'a' && c <= 'z' else c }
        testing.expect_value(t, string(got[i][:got_length[i]]), string(upper[:len(greetings[i])]))
    }

    // an announcement caught by the host comes out on both guests' networks
    listeners: [GUESTS]net.UDP_Socket
    for i in 0 ..< GUESTS {
        listener, listener_ok := UdpOpen(u16(MANY_ANNOUNCE + TEST_SHIFT + i * 100))
        testing.expect(t, listener_ok)
        listeners[i] = listener
    }
    defer { for listener in listeners { net.close(listener) } }
    advertiser, advertiser_ok := UdpOpen(0)
    testing.expect(t, advertiser_ok)
    defer net.close(advertiser)
    advert: string = "game here"
    net.send_udp(advertiser, transmute([]byte)advert, {net.IP4_Loopback, MANY_ANNOUNCE})
    came: [GUESTS]bool
    for _ in 0 ..< 300 {
        testPumpMany(host, guests[:], host_lan, guest_lans[:], &now)
        buffer: [64]byte
        for i in 0 ..< GUESTS {
            n, _, error := net.recv_udp(listeners[i], buffer[:])
            if error == nil && string(buffer[:n]) == advert { came[i] = true }
        }
        if came[0] && came[1] { break }
    }
    testing.expect(t, came[0] && came[1], "both guests saw the announcement")
}

@(test)
test_the_tcp_port_is_read_from_a_terraria_beacon_and_a_minecraft_text :: proc(t: ^testing.T) {
    // the first bytes of a real Terraria beacon (2026-12-06): magic, 7777, the world name
    terraria: []byte = {0xf2, 0x03, 0x00, 0x00, 0x61, 0x1e, 0x00, 0x00, 0x19, 'D', 'e', 'r', 'a'}
    port, ok := announcedPort(terraria, {.TCP_PORT_TERRARIA})
    testing.expect(t, ok)
    testing.expect_value(t, port, 7777)
    _, wrong_magic := announcedPort({0xf3, 0x03, 0x00, 0x00, 0x61, 0x1e, 0x00, 0x00}, {.TCP_PORT_TERRARIA})
    testing.expect(t, !wrong_magic)
    _, too_short := announcedPort({0xf2, 0x03, 0x00}, {.TCP_PORT_TERRARIA})
    testing.expect(t, !too_short)
    minecraft: string = "[MOTD]a world[/MOTD][AD]25565[/AD]"
    port, ok = announcedPort(transmute([]byte)minecraft, {.TCP_PORT_IN_TEXT})
    testing.expect(t, ok)
    testing.expect_value(t, port, 25565)
    profile, parsed := ProfileParse("t7777 a8888!tr", "terraria")
    testing.expect(t, parsed && .TCP_PORT_TERRARIA in profile.announce[0].flags)
}

// A game that stops reading (it is loading) keeps its connection: the other side waits, and every byte arrives once it reads again
@(test)
test_a_game_that_stops_reading_keeps_its_connection :: proc(t: ^testing.T) {
    STALL_TCP :: 47761
    TOTAL :: 6 * 1024 * 1024                // more than the buffers of the sockets and of the engine hold together
    host: ^p2p.Link = new(p2p.Link)
    guest: ^p2p.Link = new(p2p.Link)
    host_lan: ^FakeLan = new(FakeLan)
    guest_lan: ^FakeLan = new(FakeLan)
    defer { free(host); free(guest); free(host_lan); free(guest_lan) }
    config: p2p.LinkConfig = {loopback_only = true}
    testing.expect(t, p2p.LinkInit(host, config) && p2p.LinkInit(guest, config))
    defer { p2p.LinkClose(host); p2p.LinkClose(guest) }
    now: i64 = 1000
    if !testConnect(t, host, guest, &now) { return }
    server, listen_error := net.listen_tcp({net.IP4_Loopback, STALL_TCP})
    testing.expect(t, listen_error == nil)
    defer net.close(server)
    _ = net.set_blocking(server, false)
    profile, parsed := ProfileParse("t47761")
    testing.expect(t, parsed && LanHost(host_lan, profile))
    defer LanClose(host_lan)
    LanGuest(guest_lan)
    guest_lan.port_shift = TEST_SHIFT
    defer LanClose(guest_lan)
    LanPeerConnected(host_lan, host, 0, now)
    for _ in 0 ..< 300 {
        testPump(host, guest, host_lan, guest_lan, &now)
        if LanReady(guest_lan) { break }
    }
    client, dial_error := net.dial_tcp_from_endpoint({net.IP4_Loopback, STALL_TCP + TEST_SHIFT})
    testing.expect(t, dial_error == nil)
    if dial_error != nil { return }
    defer net.close(client)
    _ = net.set_blocking(client, false)
    served: net.TCP_Socket
    for _ in 0 ..< 300 {
        testPump(host, guest, host_lan, guest_lan, &now)
        if connection, _, error := net.accept_tcp(server); error == nil { served = connection; break }
    }
    testing.expect(t, served != {})
    if served == {} { return }
    defer net.close(served)
    _ = net.set_blocking(served, false)

    sent, got, wrong: int
    broken: bool
    chunk: [8192]byte
    send_some :: proc(served: net.TCP_Socket, chunk: []byte, sent: ^int) {
        for &value, i in chunk { value = byte((sent^ + i) % 251) }
        n, _ := net.send_tcp(served, chunk[:min(len(chunk), TOTAL - sent^)])
        sent^ += n
    }
    // nobody reads
    for _ in 0 ..< 600 {
        if sent < TOTAL { send_some(served, chunk[:], &sent) }
        testPump(host, guest, host_lan, guest_lan, &now)
    }
    testing.expect_value(t, guest_lan.stats.dropped, 0)
    // now the game reads again
    for step := 0; step < 8000 && got < TOTAL && !broken; step += 1 {
        if sent < TOTAL { send_some(served, chunk[:], &sent) }
        testPump(host, guest, host_lan, guest_lan, &now)
        sink: [65536]byte
        for {
            n, error := net.recv_tcp(client, sink[:])
            if error == .Would_Block { break }
            if error != nil || n == 0 { broken = true; break }
            for value, i in sink[:n] { if value != byte((got + i) % 251) { wrong += 1 } }
            got += n
        }
    }
    testing.expect(t, !broken, "the connection stayed")
    testing.expect_value(t, got, TOTAL)
    testing.expect_value(t, wrong, 0)
}
