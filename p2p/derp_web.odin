#+build js
package p2p

// The relay connection of a browser: the DERP frames of derp_proto.odin over a WebSocket (subprotocol "derp"), which Tailscale's relays
// accept from any page. The browser does DNS, TCP and TLS; the key exchange and everything after it is done here, without blocking, from
// the calls the Link makes every update. The JavaScript side is p2p.js (see README "In a browser").

foreign import p2p_web "p2p_web"

@(default_calling_convention = "contextless")
foreign p2p_web {
    p2p_ws_open :: proc(url: string) -> i32 ---                     // 0: it could not even start
    p2p_ws_state :: proc(socket: i32) -> i32 ---                    // 0 connecting, 1 open, 2 closed
    p2p_ws_send :: proc(socket: i32, data: []u8) -> i32 ---         // one binary message, 0: not sent
    p2p_ws_receive :: proc(socket: i32, buffer: []u8) -> i32 ---    // bytes of the stream copied, 0: nothing waiting
    p2p_ws_close :: proc(socket: i32) ---
    p2p_page_code :: proc(buffer: []u8) -> i32 ---                  // the part of the address after '#'
    p2p_page_share :: proc(code: string) ---
}

// Puts `code` after the '#' of the page's address, so the address is the link to give to others, and tries to copy that link (a browser
// allows copying only shortly after a click). An empty code takes it out again.
PageShare :: proc(code: string) {
    p2p_page_share(code)
}

// The code a shared link carries ("https://your.game/#<code>"): the host gives such a link, the page that opens it joins. Empty when there is none.
PageCode :: proc(buffer: []byte) -> string {
    return string(buffer[:p2p_page_code(buffer)])
}

Derp :: struct {
    state: DerpState,
    socket: i32,
    private: BoxKey,
    public: BoxKey,
    server_public: BoxKey,
    host: [64]byte,
    host_length: int,
    failure: string,
    failure_kind: DerpFailure,
    greeted: bool,                       // the server's key arrived and ours went out
    started_ms: i64,
    frame: [5 + DERP_FRAME_MAX]byte,     // the frame being assembled
    frame_length: int,
    skip: int,                           // bytes of an oversized frame still to throw away
    peer: BoxKey,                        // the shared key of the last peer talked to
    peer_shared: BoxKey,
    has_peer: bool,
    ping_ms: i64,
    sent: u64,
    received: u64,
}

DERP_FRAMES_PER_POLL :: 64

// Starts connecting; DerpGetState says how far it is. `host` is a name ("derp4f.tailscale.com") or a whole address ("ws://127.0.0.1:8000").
DerpBegin :: proc(derp: ^Derp, host: string, private: BoxKey, detached: bool = false) {
    derp^ = {private = private, public = BoxPublicKey(private), state = .CONNECTING, started_ms = DerpNow()}
    derp.host_length = min(len(host), len(derp.host))
    copy(derp.host[:derp.host_length], host)
    url: [len("wss://") + len(derp.host) + len("/derp")]byte
    length: int
    scheme: bool
    for i in 0 ..< derp.host_length - 2 {
        scheme |= derp.host[i] == ':' && derp.host[i + 1] == '/' && derp.host[i + 2] == '/'
    }
    if !scheme {
        length += copy(url[length:], "wss://")
    }
    length += copy(url[length:], derp.host[:derp.host_length])
    length += copy(url[length:], "/derp")
    derp.socket = p2p_ws_open(string(url[:length]))
    if derp.socket == 0 {
        DerpWebFail(derp, .NO_NETWORK, "the browser could not open a connection to the relay")
    }
}

DerpClose :: proc(derp: ^Derp) {
    if derp.socket != 0 {
        p2p_ws_close(derp.socket)
        derp.socket = 0
    }
    derp.state = .CLOSED
}

// Gives up a connection that is still being made: nothing waits for it here, so it is closed and freed at once.
@(private)
DerpAbandon :: proc(derp: ^Derp) {
    DerpClose(derp)
    free(derp)
}

DerpGetState :: proc(derp: ^Derp) -> DerpState {
    if derp.state == .CONNECTING {
        DerpWebConnect(derp)
    }
    return derp.state
}

@(private)
DerpWebFail :: proc(derp: ^Derp, kind: DerpFailure, why: string) {
    DerpClose(derp)
    derp.failure, derp.failure_kind, derp.state = why, kind, .FAILED
}

// The key exchange, as far as what has arrived allows.
@(private)
DerpWebConnect :: proc(derp: ^Derp) {
    if DerpNow() - derp.started_ms > DERP_TIMEOUT_MS {
        DerpWebFail(derp, .TIMEOUT, "the relay did not answer in time")
        return
    }
    socket_state: i32 = p2p_ws_state(derp.socket)
    kind, body, ok := DerpWebFrame(derp)
    if !ok {
        if socket_state == 2 {
            DerpWebFail(derp, .NOT_DERP if derp.greeted else .NO_NETWORK, "the connection to the relay closed")
        }
        return
    }
    if !derp.greeted {
        if kind != DERP_FRAME_SERVER_KEY || len(body) < 8 + 32 || string(body[:8]) != DERP_MAGIC {
            DerpWebFail(derp, .NOT_DERP, "the server did not send a DERP key (not a DERP server, or the protocol changed)")
            return
        }
        copy(derp.server_public[:], body[8:8 + 32])
        info: [5 + 32 + BOX_NONCE_SIZE + BOX_AUTH_SIZE + 32]byte
        info_length: int = DerpClientInfo(info[:], derp.private, derp.public, derp.server_public, BoxNonce())
        if p2p_ws_send(derp.socket, info[:info_length]) == 0 {
            DerpWebFail(derp, .CLOSED, "cannot send our key to the relay")
            return
        }
        derp.greeted = true
        return
    }
    // ServerInfo: opening it proves the server owns the key it announced (and that ours was accepted)
    if kind != DERP_FRAME_SERVER_INFO || len(body) < BOX_NONCE_SIZE + BOX_AUTH_SIZE {
        DerpWebFail(derp, .REFUSED, "the relay sent no ServerInfo")
        return
    }
    nonce: [BOX_NONCE_SIZE]byte
    copy(nonce[:], body[:BOX_NONCE_SIZE])
    opened: [DERP_FRAME_MAX]byte
    if !BoxOpen(opened[:], body[BOX_NONCE_SIZE:], nonce, BoxShared(derp.private, derp.server_public)) {
        DerpWebFail(derp, .REFUSED, "the relay answer does not verify")
        return
    }
    derp.ping_ms = DerpNow()
    derp.state = .READY
}

// The next whole frame that has arrived; `body` is valid until the next call.
@(private)
DerpWebFrame :: proc(derp: ^Derp) -> (kind: u8, body: []byte, ok: bool) {
    for {
        if derp.skip > 0 {
            scratch: [512]byte
            count: int = int(p2p_ws_receive(derp.socket, scratch[:min(len(scratch), derp.skip)]))
            if count <= 0 {
                return
            }
            derp.skip -= count
            continue
        }
        want: int = 5
        if derp.frame_length >= 5 {
            length: int = int(derp.frame[1]) << 24 | int(derp.frame[2]) << 16 | int(derp.frame[3]) << 8 | int(derp.frame[4])
            if length < 0 || length > DERP_FRAME_MAX {
                // not ours to read: throw the body away without buffering it
                derp.skip = max(length - (derp.frame_length - 5), 0)
                derp.frame_length = 0
                continue
            }
            want = 5 + length
        }
        if derp.frame_length < want {
            count: int = int(p2p_ws_receive(derp.socket, derp.frame[derp.frame_length:want]))
            if count <= 0 {
                return
            }
            derp.frame_length += count
            continue
        }
        derp.frame_length = 0
        return derp.frame[0], derp.frame[5:want], true
    }
}

// Sealed packet towards a peer (identified by its public key). False: the connection is gone or the packet is too big.
DerpSend :: proc(derp: ^Derp, peer: BoxKey, data: []byte) -> bool {
    if derp.state != .READY || len(data) > DERP_FRAME_MAX - 5 - 32 - DERP_PACKET_OVERHEAD {
        return false
    }
    if !derp.has_peer || derp.peer != peer {
        derp.peer = peer
        derp.peer_shared = BoxShared(derp.private, peer)
        derp.has_peer = true
    }
    frame: [5 + DERP_FRAME_MAX]byte
    length: int = DerpSendFrame(frame[:], peer, derp.peer_shared, BoxNonce(), data)
    if p2p_ws_send(derp.socket, frame[:length]) == 0 {
        DerpWebFail(derp, .CLOSED, "the connection to the relay closed")
        return false
    }
    derp.sent += u64(len(data))
    return true
}

// As in derp.odin: the next packet from a peer, opened into `out`.
DerpPoll :: proc(derp: ^Derp, out: []byte) -> (packet: DerpPacket, ok: bool, closed: bool) {
    if DerpGetState(derp) != .READY {
        return {}, false, derp.state != .CONNECTING
    }
    now: i64 = DerpNow()
    if now - derp.ping_ms >= DERP_PING_MS {
        derp.ping_ms = now
        ping: [5 + 8]byte
        DerpFrameHeader(ping[:], DERP_FRAME_PING, 8)
        for i in 0 ..< 8 {
            ping[5 + i] = u8(now >> uint(8 * i))
        }
        p2p_ws_send(derp.socket, ping[:])
    }
    for _ in 0 ..< DERP_FRAMES_PER_POLL {      // frames that give nothing (junk costs a key agreement each) must not hold the frame
        socket_state: i32 = p2p_ws_state(derp.socket)
        kind, body, got := DerpWebFrame(derp)
        if !got {
            if socket_state == 2 {
                DerpWebFail(derp, .CLOSED, "the connection to the relay closed")
                return {}, false, true
            }
            return {}, false, false
        }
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
                p2p_ws_send(derp.socket, pong[:])
            }
        case DERP_FRAME_RESTARTING:
            DerpWebFail(derp, .CLOSED, "the relay is restarting")
            return {}, false, true
        }
        // KeepAlive, PeerGone, Health, Pong and unknown frames need nothing
    }
    return {}, false, false
}
