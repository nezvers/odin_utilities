package p2p

// The DERP protocol without a connection: the relays, the frames, the failures. derp.odin connects over TCP and TLS, derp_web.odin over
// the WebSocket of a browser; Tailscale's relays accept both and forward between them.

import "core:strings"

DERP_FRAME_SERVER_KEY :: u8(0x01)
DERP_FRAME_CLIENT_INFO :: u8(0x02)
DERP_FRAME_SERVER_INFO :: u8(0x03)
DERP_FRAME_SEND_PACKET :: u8(0x04)
DERP_FRAME_RECV_PACKET :: u8(0x05)
DERP_FRAME_KEEP_ALIVE :: u8(0x06)
DERP_FRAME_PEER_GONE :: u8(0x08)
DERP_FRAME_PING :: u8(0x12)
DERP_FRAME_PONG :: u8(0x13)
DERP_FRAME_HEALTH :: u8(0x14)
DERP_FRAME_RESTARTING :: u8(0x15)

DERP_MAGIC :: "DERP\xf0\x9f\x94\x91"
DERP_FRAME_MAX :: 2048                   // bigger frames (other people's packets) are skipped, ours stay under MAX_PAYLOAD
DERP_PACKET_OVERHEAD :: BOX_NONCE_SIZE + BOX_AUTH_SIZE
DERP_TIMEOUT_MS :: 8000
DERP_PING_MS :: 25000                    // a Ping to the server now and then keeps NATs and the relay from forgetting us

// One node per region (https://login.tailscale.com/derpmap/default). Two peers must use the same entry (same region is enough for
// Tailscale, the nodes of a region forward to each other, but one host is the simplest and the only thing tested). The index travels in
// invites: never reorder, only append.
DerpServer :: struct {
    host: string,
    place: string,
}

DERP_SERVERS := [?]DerpServer{
    {"derp1f.tailscale.com", "New York"},
    {"derp2d.tailscale.com", "San Francisco"},
    {"derp3e.tailscale.com", "Singapore"},
    {"derp4f.tailscale.com", "Frankfurt"},
    {"derp5e.tailscale.com", "Sydney"},
    {"derp6b.tailscale.com", "Mumbai"},
    {"derp7e.tailscale.com", "Tokyo"},
    {"derp8e.tailscale.com", "London"},
    {"derp9d.tailscale.com", "Dallas"},
    {"derp10b.tailscale.com", "Seattle"},
    {"derp11e.tailscale.com", "Sao Paulo"},
    {"derp12d.tailscale.com", "Chicago"},
    {"derp13b.tailscale.com", "Denver"},
    {"derp14b.tailscale.com", "Amsterdam"},
    {"derp15b.tailscale.com", "Johannesburg"},
    {"derp16b.tailscale.com", "Miami"},
    {"derp17b.tailscale.com", "Los Angeles"},
    {"derp18b.tailscale.com", "Paris"},
    {"derp19b.tailscale.com", "Madrid"},
    {"derp20b.tailscale.com", "Hong Kong"},
    {"derp21b.tailscale.com", "Toronto"},
    {"derp22b.tailscale.com", "Warsaw"},
    {"derp23b.tailscale.com", "Dubai"},
    {"derp24b.tailscale.com", "Honolulu"},
    {"derp25b.tailscale.com", "Nairobi"},
    {"derp26b.tailscale.com", "Nuremberg"},
    {"derp27b.tailscale.com", "Ashburn"},
    {"derp28b.tailscale.com", "Helsinki"},
}

// Why a connection failed, so a program (and the person) can tell "my network" from "the relay is gone or changed".
DerpFailure :: enum {
    NONE,
    NO_NETWORK,                          // the name does not resolve or TCP to the relay did not connect
    TLS,                                 // connected, but no TLS 1.3 handshake
    TIMEOUT,                             // it stopped answering
    NOT_DERP,                            // an answer, but not the DERP protocol (it moved, an error page, no longer offered there)
    REFUSED,                             // DERP, but it did not accept this client
    CLOSED,                              // an established connection ended
}

DerpAdvice :: proc(kind: DerpFailure) -> string {
    switch kind {
    case .NONE:
        return ""
    case .NO_NETWORK:
        return "No connection to the relay. Check the network: a firewall must allow outgoing TCP 443 and the name must resolve. Behind a proxy set HTTPS_PROXY=http://[user:password@]host:port or ALL_PROXY=socks5://host:port (also https://, socks4://, NTLM logins: peer_to_peer/README.md) (NO_PROXY lists what goes direct). If this relay is gone, use another one (--derp N, or --derp-host name for any DERP server)."
    case .TLS:
        return "The relay did not complete a TLS 1.3 handshake. It may be down, overloaded, or something on the network interferes with HTTPS. If the failure text names the certificate: check the date and time of this computer, a revoked certificate needs a new one on the relay (P2P_TLS_REVOCATION=off skips the check), a program that inspects HTTPS (a company proxy) needs its authority added with P2P_CA_FILE=<pem file>, and a relay with a certificate nobody can vouch for needs P2P_TLS_VERIFY=off. Otherwise try another relay."
    case .TIMEOUT:
        return "The relay stopped answering in time. It may be overloaded or the network drops this traffic. Try another relay."
    case .NOT_DERP:
        return "The server answered, but not with the DERP protocol: it has moved or no longer offers DERP at that address. Get the current list with `odin run peer_to_peer/tool/derp -- map`, or run your own relay (derper, see peer_to_peer/README.md) and pass it with --derp-host."
    case .REFUSED:
        return "The relay speaks DERP but refused this client, possibly because it now only accepts devices of its own network. A relay of your own (derper accepts anybody by default) or another public one will work; direct connections and pasted codes still work without any relay."
    case .CLOSED:
        return "The relay connection ended. It is reconnected automatically; if that keeps failing the relay is down or the network changed."
    }
    return ""
}

DerpState :: enum {
    IDLE,
    CONNECTING,                          // the thread is doing DNS / TCP / TLS / handshake
    READY,
    FAILED,                              // see `failure`
    CLOSED,
}

DerpPacket :: struct {
    from: BoxKey,                        // the sender's public key
    length: int,                         // bytes of the opened packet in `data`
}

// ---------------------------------------------------------------------------------------------------------------- frames (pure)

DerpFrameHeader :: proc(buffer: []byte, kind: u8, length: int) {
    buffer[0] = kind
    buffer[1] = u8(length >> 24)
    buffer[2] = u8(length >> 16)
    buffer[3] = u8(length >> 8)
    buffer[4] = u8(length)
}

// A ClientInfo frame: our key, then the JSON sealed to the server. Returns its length.
DerpClientInfo :: proc(out: []byte, private: BoxKey, public: BoxKey, server_public: BoxKey, nonce: [BOX_NONCE_SIZE]byte) -> int {
    info: string = `{"version":2}`
    length: int = 32 + BOX_NONCE_SIZE + BOX_AUTH_SIZE + len(info)
    DerpFrameHeader(out, DERP_FRAME_CLIENT_INFO, length)
    public_copy: BoxKey = public
    copy(out[5:], public_copy[:])
    nonce_copy: [BOX_NONCE_SIZE]byte = nonce
    copy(out[5 + 32:], nonce_copy[:])
    BoxSeal(out[5 + 32 + BOX_NONCE_SIZE:], transmute([]byte)info, nonce, BoxShared(private, server_public))
    return 5 + length
}

// A SendPacket frame towards `peer`: the data is sealed for that peer. `shared` is BoxShared(our private, peer public).
DerpSendFrame :: proc(out: []byte, peer: BoxKey, shared: BoxKey, nonce: [BOX_NONCE_SIZE]byte, data: []byte) -> int {
    length: int = 32 + DERP_PACKET_OVERHEAD + len(data)
    assert(len(out) >= 5 + length)
    DerpFrameHeader(out, DERP_FRAME_SEND_PACKET, length)
    peer_copy: BoxKey = peer
    copy(out[5:], peer_copy[:])
    nonce_copy: [BOX_NONCE_SIZE]byte = nonce
    copy(out[5 + 32:], nonce_copy[:])
    BoxSeal(out[5 + 32 + BOX_NONCE_SIZE:], data, nonce, shared)
    return 5 + length
}

@(private)
DerpNow :: proc() -> i64 {
    return LinkNow()
}

// "name" or "name:port" (443 when no port).
DerpSplitHost :: proc(host_and_port: string) -> (host: string, port: int) {
    colon: int = strings.last_index_byte(host_and_port, ':')
    if colon <= 0 || colon == len(host_and_port) - 1 {
        return host_and_port, 443
    }
    number: int
    for c in host_and_port[colon + 1:] {
        if c < '0' || c > '9' || number > 65535 {
            return host_and_port, 443
        }
        number = number * 10 + int(c - '0')
    }
    return host_and_port[:colon], number if number > 0 && number < 65536 else 443
}

// The body of a RECV_PACKET frame: the sender's key, a nonce, the packet sealed for us. False when it is not shaped like one, does not
// fit `out` or does not verify.
@(private)
DerpOpenPacket :: proc(derp: ^Derp, body: []byte, out: []byte) -> (packet: DerpPacket, ok: bool) {
    if len(body) < 32 + DERP_PACKET_OVERHEAD || len(body) - 32 - DERP_PACKET_OVERHEAD > len(out) {
        return
    }
    from: BoxKey
    copy(from[:], body[:32])
    nonce: [BOX_NONCE_SIZE]byte
    copy(nonce[:], body[32:32 + BOX_NONCE_SIZE])
    if !derp.has_peer || derp.peer != from {
        derp.peer = from
        derp.peer_shared = BoxShared(derp.private, from)
        derp.has_peer = true
    }
    if !BoxOpen(out, body[32 + BOX_NONCE_SIZE:], nonce, derp.peer_shared) {
        return
    }
    derp.received += u64(len(body))
    return {from = from, length = len(body) - 32 - DERP_PACKET_OVERHEAD}, true
}
