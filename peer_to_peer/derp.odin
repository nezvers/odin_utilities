#+build !js
// A DERP client: Tailscale's public relays as a free, account-less relay for p2p. Same idea as the derpnet reference
// (https://github.com/mmozeiko/derpnet, Windows only, SChannel TLS); here it runs on Windows, Linux and macOS through tls13.odin.
//
// What DERP is: a server that forwards small packets between clients that are addressed by their Curve25519 PUBLIC KEY (no account,
// no registration: a client just proves it owns a key). Two peers that know each other's public key and are connected to the same
// relay can exchange packets even when both are behind NAT. The relay only sees who talks to whom and how much, the content is sealed
// end to end with NaCl box (nacl.odin): [nonce 24][auth 16][ciphertext], the same layout as derpnet and Tailscale use.
// It is a relay of last resort (a few hundred KB/s, a detour through a data center): p2p uses it to get connected and keeps trying a
// direct path, like with TURN.
//
// Connection: TCP 443 -> TLS 1.3 -> "GET /derp" with "Upgrade: DERP" and "Derp-Fast-Start: 1" -> frames [type u8][length u32 BE][body].
//   server: ServerKey(1) = magic "DERP" + key emoji bytes (8) + server public key (32)
//   client: ClientInfo(2) = our public key (32) + nonce (24) + box({"version":2}) sealed to the server key
//   server: ServerInfo(3) = nonce (24) + box(...) : proves the server holds the key it announced
//   then SendPacket(4) = destination key (32) + packet; RecvPacket(5) = source key (32) + packet
//   also KeepAlive(6), PeerGone(8), Ping(0x12) which must be answered with Pong(0x13) carrying the same 8 bytes, Health(0x14), Restarting(0x15)
//
// The handshake blocks (DNS, TCP connect, TLS, a few round trips, up to about 10 s): DerpBegin runs it on a thread and the Link polls
// DerpState; after that DerpSend / DerpPoll are non blocking and called from one thread.
package p2p

import "core:fmt"
import "base:runtime"
import "core:net"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "core:os"
import "core:testing"

Derp :: struct {
    state: DerpState,                    // written by the connect thread, read through DerpGetState
    tls: Tls,
    socket: net.TCP_Socket,
    private: BoxKey,
    public: BoxKey,
    server_public: BoxKey,
    host: [64]byte,
    host_length: int,
    failure: string,
    failure_kind: DerpFailure,
    http_status: int,                    // when the server answered HTTP instead of DERP: its status code
    thread: ^thread.Thread,
    frame: [5 + DERP_FRAME_MAX]byte,     // the frame being assembled
    frame_length: int,
    skip: int,                           // bytes of an oversized frame still to throw away
    peer: BoxKey,                        // the shared key of the last peer talked to (computing it costs a scalar multiplication)
    peer_shared: BoxKey,
    has_peer: bool,
    ping_ms: i64,
    sent: u64,
    received: u64,
    connect_ms: i64,                     // how long the connection took, for reports
    abandoned: bool,                     // DerpRace: nobody wants this connection any more (atomic)
    references: int,                     // DerpRace: the race and the connect thread each hold one; the last one to let go frees the memory (atomic)
    closed: bool,                        // the connection was closed already, by whoever came first (atomic)
}

DerpGetState :: proc(derp: ^Derp) -> DerpState {
    return sync.atomic_load(&derp.state)
}

@(private)
DerpSetState :: proc(derp: ^Derp, state: DerpState) {
    sync.atomic_store(&derp.state, state)
}

// ---------------------------------------------------------------------------------------------------------------- connecting

// Blocking. Resolves, connects, TLS, upgrade, key exchange. `private` is our identity (BoxKeyGenerate, or any 32 bytes you keep).
DerpOpen :: proc(derp: ^Derp, host: string, private: BoxKey) -> bool {
    derp^ = {private = private}
    derp.host_length = min(len(host), len(derp.host))
    copy(derp.host[:derp.host_length], host)
    return DerpConnect(derp)
}

// The connection itself, for the host and key already stored in `derp` (DerpOpen and the thread of DerpBegin both end up here).
@(private)
DerpConnect :: proc(derp: ^Derp) -> bool {
    host_and_port: string = string(derp.host[:derp.host_length])
    host, port := DerpSplitHost(host_and_port)
    derp.public = BoxPublicKey(derp.private)
    derp.failure = ""
    derp.failure_kind = .NONE
    derp.http_status = 0
    DerpSetState(derp, .CONNECTING)
    start: time.Tick = time.tick_now()
    fail :: proc(derp: ^Derp, kind: DerpFailure, why: string) -> bool {
        derp.failure = why
        derp.failure_kind = kind
        if derp.tls.socket != {} {
            net.close(derp.tls.socket)
        }
        DerpSetState(derp, .FAILED)
        return false
    }

    // through the HTTP proxy of the environment when there is one (proxy.odin)
    socket, dial_error, dial_ok := TcpDial(host, port)
    if !dial_ok {
        return fail(derp, .NO_NETWORK, dial_error)
    }
    derp.socket = socket
    net.set_option(socket, .Receive_Timeout, time.Millisecond * DERP_TIMEOUT_MS)
    net.set_option(socket, .Send_Timeout, time.Millisecond * DERP_TIMEOUT_MS)
    tls: ^Tls = &derp.tls
    if !TlsConnect(tls, socket, host) {
        net.close(socket)
        derp.failure = tls.failure
        derp.failure_kind = .TIMEOUT if strings.contains(tls.failure, "stopped answering") else .TLS
        DerpSetState(derp, .FAILED)
        return false
    }
    request: string = fmt.tprintf("GET /derp HTTP/1.1\r\nHost: %s\r\nConnection: Upgrade\r\nUpgrade: DERP\r\nDerp-Fast-Start: 1\r\n\r\n", host_and_port)
    if !TlsWrite(tls, transmute([]byte)request) {
        return fail(derp, .CLOSED, "cannot send the upgrade request")
    }

    // ServerKey
    kind, length, ok := DerpReadFirst(derp)
    if derp.http_status != 0 && derp.http_status != 101 {
        return fail(derp, .NOT_DERP, fmt.aprintf("the server answered HTTP %d instead of DERP", derp.http_status))
    }
    if !ok && tls.failure != "" && strings.contains(tls.failure, "stopped answering") {
        return fail(derp, .TIMEOUT, "the relay did not send its key in time")
    }
    if !ok || kind != DERP_FRAME_SERVER_KEY || length < 8 + 32 || string(derp.frame[5:13]) != DERP_MAGIC {
        return fail(derp, .NOT_DERP, "the server did not send a DERP key (not a DERP server, or the protocol changed)")
    }
    copy(derp.server_public[:], derp.frame[13:13 + 32])

    info: [5 + 32 + BOX_NONCE_SIZE + BOX_AUTH_SIZE + 32]byte
    info_length: int = DerpClientInfo(info[:], derp.private, derp.public, derp.server_public, BoxNonce())
    if !TlsWrite(tls, info[:info_length]) {
        return fail(derp, .CLOSED, "cannot send our key to the relay")
    }

    // ServerInfo: opening it proves the server owns the key it announced (and that ours was accepted)
    derp.frame_length = 0
    kind, length, ok = DerpReadFrameBlocking(derp)
    if !ok || kind != DERP_FRAME_SERVER_INFO || length < BOX_NONCE_SIZE + BOX_AUTH_SIZE {
        return fail(derp, .REFUSED, "the relay refused our key (it closed the connection or sent no ServerInfo)")
    }
    nonce: [BOX_NONCE_SIZE]byte
    copy(nonce[:], derp.frame[5:5 + BOX_NONCE_SIZE])
    opened: [DERP_FRAME_MAX]byte
    if !BoxOpen(opened[:], derp.frame[5 + BOX_NONCE_SIZE:5 + length], nonce, BoxShared(derp.private, derp.server_public)) {
        return fail(derp, .REFUSED, "the relay answer does not verify")
    }
    derp.frame_length = 0
    net.set_blocking(socket, false)
    derp.connect_ms = i64(time.duration_milliseconds(time.tick_since(start)))
    derp.ping_ms = DerpNow()
    DerpSetState(derp, .READY)
    return true
}

// The status code of an HTTP answer ("HTTP/1.1 302 Found"), 0 when it is not one.
DerpHttpStatus :: proc(head: []byte) -> int {
    if len(head) < 12 || string(head[:5]) != "HTTP/" {
        return 0
    }
    space: int = -1
    for i in 5 ..< len(head) {
        if head[i] == ' ' {
            space = i
            break
        }
    }
    if space < 0 || space + 4 > len(head) {
        return 0
    }
    status: int
    for i in space + 1 ..< space + 4 {
        if head[i] < '0' || head[i] > '9' {
            return 0
        }
        status = status * 10 + int(head[i] - '0')
    }
    return status
}

// The first thing a relay sends. Normally a ServerKey frame (we asked for "fast start"), but a server without that feature answers
// "101 Switching Protocols" first, and a server that changed or moved answers an error page: both are recognised and reported.
@(private)
DerpReadFirst :: proc(derp: ^Derp) -> (kind: u8, length: int, ok: bool) {
    derp.frame_length = 0
    for derp.frame_length < 5 {
        count: int = TlsRead(&derp.tls, derp.frame[derp.frame_length:5], true)
        if count <= 0 {
            return
        }
        derp.frame_length += count
    }
    if string(derp.frame[:4]) == "HTTP" {
        head: [2048]byte
        copy(head[:5], derp.frame[:5])
        used: int = 5
        for used < len(head) && !(used >= 4 && string(head[used - 4:used]) == "\r\n\r\n") {
            count: int = TlsRead(&derp.tls, head[used:used + 1], true)
            if count <= 0 {
                return
            }
            used += count
        }
        derp.http_status = DerpHttpStatus(head[:used])
        if derp.http_status != 101 {
            return
        }
        derp.frame_length = 0
    }
    return DerpReadFrameBlocking(derp)
}

// One whole frame into derp.frame (header included), waiting for it. Only for the handshake.
@(private)
DerpReadFrameBlocking :: proc(derp: ^Derp) -> (kind: u8, length: int, ok: bool) {
    for derp.frame_length < 5 {
        count: int = TlsRead(&derp.tls, derp.frame[derp.frame_length:5], true)
        if count <= 0 {
            return
        }
        derp.frame_length += count
    }
    kind = derp.frame[0]
    length = int(derp.frame[1]) << 24 | int(derp.frame[2]) << 16 | int(derp.frame[3]) << 8 | int(derp.frame[4])
    if length > DERP_FRAME_MAX {
        return
    }
    for derp.frame_length < 5 + length {
        count: int = TlsRead(&derp.tls, derp.frame[derp.frame_length:5 + length], true)
        if count <= 0 {
            return
        }
        derp.frame_length += count
    }
    return kind, length, true
}

@(private)
DerpThread :: proc(data: rawptr) {
    derp: ^Derp = cast(^Derp)data
    DerpConnect(derp)
    if sync.atomic_load(&derp.abandoned) {
        DerpCloseConnection(derp)
    }
    DerpRelease(derp)
}

// A Derp made by DerpRace is shared by the race and its connect thread: whoever lets go last frees it
@(private)
DerpRelease :: proc(derp: ^Derp) {
    if derp.references > 0 && sync.atomic_sub(&derp.references, 1) == 1 {
        free(derp, runtime.heap_allocator())
    }
}

// Closes the TLS connection and the socket once, whoever asks first (the connect thread of a lost race, or its owner).
@(private)
DerpCloseConnection :: proc(derp: ^Derp) {
    if DerpGetState(derp) != .READY || sync.atomic_exchange(&derp.closed, true) {
        return
    }
    TlsClose(&derp.tls)
    net.close(derp.socket)
    DerpSetState(derp, .CLOSED)
}

// Which relay answers fastest from here: connects to the candidates (server numbers, 1 = the first of DERP_SERVERS) all at once and
// returns the first that is ready, 0 when none was within `timeout_ms`.
DerpRace :: proc(candidates: []int, timeout_ms: i64) -> int {
    hosts: [DERP_RACE_MAX]string
    numbers: [DERP_RACE_MAX]int
    count: int
    for candidate in candidates {
        if candidate < 1 || candidate > len(DERP_SERVERS) || count >= DERP_RACE_MAX {
            continue
        }
        hosts[count], numbers[count] = DERP_SERVERS[candidate - 1].host, candidate
        count += 1
    }
    winner: int = DerpRaceHosts(hosts[:count], timeout_ms)
    return numbers[winner] if winner >= 0 else 0
}

DERP_RACE_MAX :: 8

// The same for relays by name ("derp.example.com" or "name:port", your own): the place in `hosts` of the first that is ready, -1 when
// none was within `timeout_ms` (sooner when every one has failed). Only the first DERP_RACE_MAX are tried. The attempts that lose
// close themselves when they finish; their memory (about 110 KB each) is given back by whoever finishes last, the race or the thread.
DerpRaceHosts :: proc(hosts: []string, timeout_ms: i64) -> int {
    clients: [DERP_RACE_MAX]^Derp
    count: int = min(len(hosts), len(clients))
    for i in 0 ..< count {
        private, public: BoxKey
        BoxKeyGenerate(&private, &public)
        clients[i] = new(Derp, runtime.heap_allocator())          // freed by another thread: not through the allocator of the caller
        DerpBegin(clients[i], hosts[i], private, detached = true)
    }
    winner: int = -1
    start: time.Tick = time.tick_now()
    for winner < 0 && i64(time.duration_milliseconds(time.tick_since(start))) < timeout_ms {
        failed: int
        for i in 0 ..< count {
            state: DerpState = DerpGetState(clients[i])
            if state == .READY {
                winner = i
                break
            }
            if state == .FAILED {
                failed += 1
            }
        }
        if failed == count {
            break
        }
        if winner < 0 {
            time.sleep(10 * time.Millisecond)
        }
    }
    for i in 0 ..< count {
        sync.atomic_store(&clients[i].abandoned, true)
        DerpCloseConnection(clients[i])
        DerpRelease(clients[i])
    }
    return winner
}

// Starts connecting on a thread. Poll DerpGetState: READY, or FAILED with `failure`.
// `detached`: nobody will join the thread (DerpRace): it frees itself when it ends, and the Derp is shared (`references`).
DerpBegin :: proc(derp: ^Derp, host: string, private: BoxKey, detached: bool = false) {
    derp^ = {private = private}
    derp.host_length = min(len(host), len(derp.host))
    copy(derp.host[:derp.host_length], host)
    DerpSetState(derp, .CONNECTING)
    if detached {
        derp.references = 2
        thread.create_and_start_with_data(derp, DerpThread, self_cleanup = true)
        return
    }
    derp.thread = thread.create_and_start_with_data(derp, DerpThread)
}

DerpClose :: proc(derp: ^Derp) {
    if derp.thread != nil {
        thread.join(derp.thread)
        thread.destroy(derp.thread)
        derp.thread = nil
    }
    DerpCloseConnection(derp)
    DerpSetState(derp, .CLOSED)
}

// ---------------------------------------------------------------------------------------------------------------- send / receive

// Sealed packet towards a peer (identified by its public key). False: the connection is gone or the packet is too big.
DerpSend :: proc(derp: ^Derp, peer: BoxKey, data: []byte) -> bool {
    if DerpGetState(derp) != .READY || len(data) > DERP_FRAME_MAX - 5 - 32 - DERP_PACKET_OVERHEAD {
        return false
    }
    if !derp.has_peer || derp.peer != peer {
        derp.peer = peer
        derp.peer_shared = BoxShared(derp.private, peer)
        derp.has_peer = true
    }
    frame: [5 + DERP_FRAME_MAX]byte
    length: int = DerpSendFrame(frame[:], peer, derp.peer_shared, BoxNonce(), data)
    if !TlsWrite(&derp.tls, frame[:length]) {
        derp.failure = derp.tls.failure
        DerpSetState(derp, .FAILED)
        return false
    }
    derp.sent += u64(len(data))
    return true
}

// The next packet from a peer, opened into `out`. ok=false: nothing now. closed=true: the relay connection ended (reconnect to go on).
// Packets that do not verify (a peer that guessed our key, damaged data) are dropped. Answers the relay's Ping on the way.
DerpPoll :: proc(derp: ^Derp, out: []byte) -> (packet: DerpPacket, ok: bool, closed: bool) {
    if DerpGetState(derp) != .READY {
        return {}, false, DerpGetState(derp) != .CONNECTING
    }
    now: i64 = DerpNow()
    if now - derp.ping_ms >= DERP_PING_MS {
        derp.ping_ms = now
        ping: [5 + 8]byte
        DerpFrameHeader(ping[:], DERP_FRAME_PING, 8)
        for i in 0 ..< 8 {
            ping[5 + i] = u8(now >> uint(8 * i))
        }
        TlsWrite(&derp.tls, ping[:])
    }
    for {
        // bytes of the frame in progress
        if derp.skip > 0 {
            count: int = TlsReadSkip(derp)
            if count < 0 {
                return {}, false, DerpFail(derp)
            }
            if derp.skip > 0 {
                return {}, false, false
            }
        }
        want: int = 5
        if derp.frame_length >= 5 {
            length: int = int(derp.frame[1]) << 24 | int(derp.frame[2]) << 16 | int(derp.frame[3]) << 8 | int(derp.frame[4])
            if length > DERP_FRAME_MAX {
                // not ours to read: throw the body away without buffering it
                derp.skip = length - (derp.frame_length - 5)
                derp.frame_length = 0
                continue
            }
            want = 5 + length
        }
        if derp.frame_length < want {
            count: int = TlsRead(&derp.tls, derp.frame[derp.frame_length:want], false)
            if count < 0 {
                return {}, false, DerpFail(derp)
            }
            if count == 0 {
                return {}, false, false
            }
            derp.frame_length += count
            continue
        }
        // a whole frame
        kind: u8 = derp.frame[0]
        body: []byte = derp.frame[5:want]
        derp.frame_length = 0
        switch kind {
        case DERP_FRAME_RECV_PACKET:
            if received, opened := DerpOpenPacket(derp, body, out); opened {
                return received, true, false
            }
        case DERP_FRAME_PING:
            if len(body) == 8 {
                pong: [5 + 8]byte
                DerpFrameHeader(pong[:], DERP_FRAME_PONG, 8)
                copy(pong[5:], body)
                TlsWrite(&derp.tls, pong[:])
            }
        case DERP_FRAME_RESTARTING:
            return {}, false, DerpFail(derp)
        }
        // KeepAlive, PeerGone, Health, Pong and unknown frames need nothing
    }
}

@(private)
DerpFail :: proc(derp: ^Derp) -> bool {
    derp.failure = derp.tls.failure
    DerpSetState(derp, .FAILED)
    return true
}

// Throws away the rest of an oversized frame.
@(private)
TlsReadSkip :: proc(derp: ^Derp) -> int {
    scratch: [512]byte
    for derp.skip > 0 {
        count: int = TlsRead(&derp.tls, scratch[:min(len(scratch), derp.skip)], false)
        if count < 0 {
            return -1
        }
        if count == 0 {
            return 0
        }
        derp.skip -= count
    }
    return 0
}

// Gives up a connection that is still being made, without waiting for it: its thread closes it when it ends.
@(private)
DerpAbandon :: proc(derp: ^Derp) {
    sync.atomic_store(&derp.abandoned, true)         // leaks its memory, only in the case of a relay that hangs
}

// ---------------------------------------------------------------------------------------------------------------- tests

@(test)
DerpFramesTest :: proc(t: ^testing.T) {
    alice, alice_public, bob, bob_public, server, server_public: BoxKey
    testing.expect(t, BoxKeyGenerate(&alice, &alice_public))
    testing.expect(t, BoxKeyGenerate(&bob, &bob_public))
    testing.expect(t, BoxKeyGenerate(&server, &server_public))

    // ClientInfo: the server (who knows its private key) opens what the client sealed
    info: [5 + 32 + 24 + 16 + 32]byte
    nonce: [BOX_NONCE_SIZE]byte = BoxNonce()
    length: int = DerpClientInfo(info[:], alice, alice_public, server_public, nonce)
    testing.expect_value(t, info[0], DERP_FRAME_CLIENT_INFO)
    testing.expect_value(t, int(info[4]), length - 5)
    testing.expect_value(t, string(info[5:37]), string(alice_public[:]))
    opened: [64]byte
    testing.expect(t, BoxOpen(opened[:], info[5 + 32 + 24:length], nonce, BoxShared(server, alice_public)))
    testing.expect_value(t, string(opened[:13]), `{"version":2}`)

    // SendPacket towards bob: the layout of derpnet, and bob can open it
    data: string = "hello through the relay"
    frame: [256]byte
    sent: int = DerpSendFrame(frame[:], bob_public, BoxShared(alice, bob_public), nonce, transmute([]byte)data)
    testing.expect_value(t, frame[0], DERP_FRAME_SEND_PACKET)
    testing.expect_value(t, sent, 5 + 32 + 24 + 16 + len(data))
    testing.expect_value(t, int(frame[3]) << 8 | int(frame[4]), sent - 5)
    testing.expect_value(t, string(frame[5:37]), string(bob_public[:]))
    packet: [64]byte
    testing.expect(t, BoxOpen(packet[:], frame[5 + 32 + 24:sent], nonce, BoxShared(bob, alice_public)))
    testing.expect_value(t, string(packet[:len(data)]), data)
    // a third party cannot read it
    stranger, stranger_public: BoxKey
    testing.expect(t, BoxKeyGenerate(&stranger, &stranger_public))
    testing.expect(t, !BoxOpen(packet[:], frame[5 + 32 + 24:sent], nonce, BoxShared(stranger, alice_public)))
}

// Against a real public relay, only when asked for (P2P_LIVE=1): the network is not part of the normal test run.
@(test)
DerpLiveTest :: proc(t: ^testing.T) {
    if os.get_env("P2P_LIVE", context.temp_allocator) == "" {
        fmt.println("SKIPPED: a live relay test, set P2P_LIVE=1")
        return
    }
    private_a, public_a, private_b, public_b: BoxKey
    testing.expect(t, BoxKeyGenerate(&private_a, &public_a))
    testing.expect(t, BoxKeyGenerate(&private_b, &public_b))
    a: ^Derp = new(Derp)
    b: ^Derp = new(Derp)
    defer free(a)
    defer free(b)
    host: string = DERP_SERVERS[3].host
    testing.expect(t, DerpOpen(a, host, private_a))
    testing.expect(t, DerpOpen(b, host, private_b))
    defer DerpClose(a)
    defer DerpClose(b)
    message: string = "through a real relay"
    testing.expect(t, DerpSend(a, public_b, transmute([]byte)message))
    buffer: [256]byte
    for _ in 0 ..< 3000 {
        packet, ok, _ := DerpPoll(b, buffer[:])
        if ok {
            testing.expect_value(t, string(buffer[:packet.length]), message)
            testing.expect_value(t, packet.from, public_a)
            return
        }
        time.sleep(time.Millisecond)
    }
    testing.expect(t, false, "nothing arrived through the relay")
}
