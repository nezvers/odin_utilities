#+build !js
package light

// A light Freenet node: the UDP client of a public gateway, all in this package (no node program, no WebSocket). It behaves like a peer
// that has no ring connections: the gateway serves its GET, PUT and UPDATE (measured, see FINDINGS.md).
// What it gives an application is the same room as `local_node`: small notes by key that everybody who knows the room's name can read
// and leave, as the meeting place of `peer_to_peer` (the glue that makes it a `p2p.Rendezvous` lives there).
//
//     light := new(Light)                                // about 600 kB: on the heap
//     if LightOpen(light, "a long secret room name") {
//         LightUpdate(light, now_ms)                     // every frame: sockets are non blocking, nothing waits
//         if LightReady(light) { LightPost(light, key, data) }
//         length, ok := LightFetch(light, 0, out)
//     }
//
// The room is the contract of `freenet` (one per name, parameter = hash of the name). The first member finds it missing (GET: not
// found) and puts it: by its code hash, and when the gateway does not know the code yet as a stream of its 92 kB. Everybody then polls
// with GET and merges the states into `light.notes` with the rule of the contract. A subscription would tell about changes, but no
// notification ever reached a client without ring connections, so polling it is (`poll_ms`).
//
// Versions: we announce 0.2.168 on purpose. From 0.2.169 on a peer may compress messages with zstd for us, and we have no zstd. A gateway
// drops the intro of a version below its floor without a word, so silence is all we see of that: `error` says what it may mean.
//
// Cost of being polite: one session at a time, an intro is sent six times over six seconds at most, two tries per gateway, a pause
// between tries, and after a whole round of the list 30 s of silence before the next.

import "core:crypto"
import "core:crypto/aes"
import "core:crypto/chacha20poly1305"
import "core:crypto/x25519"
import "core:mem"
import "core:net"
import "core:sync"

import fn ".."

PACKET_MAX :: 1200
DATA_MAX :: PACKET_MAX - 1 - 12 - 16         // plaintext of one packet
FRAGMENT :: 1130                             // payload of a stream fragment: DATA_MAX minus the 41 bytes around it
SHORT_MAX :: 1000
SHORTS :: 8
FRAGMENTS :: 128
LIGHT_RECEIVE :: 128 * 1024                  // the biggest answer (a stream of fragments) that is put together
LIGHT_SEND :: 128 * 1024                     // the body of the put of the room contract (92 kB)
POLL_MS_DEFAULT :: 3000
PING_MS :: 5000
SILENCE_MS :: 30_000                         // the gateway pings every 5 s: this long nothing at all means the session is gone
LONG_AGO :: i64(-1) << 40

// Packet payload tags in wire order (SymmetricMessage).
PAYLOAD_ACK_CONNECTION :: 0
PAYLOAD_SHORT_MESSAGE :: 1
PAYLOAD_STREAM_FRAGMENT :: 2
PAYLOAD_NOOP :: 3
PAYLOAD_PING :: 4
PAYLOAD_PONG :: 5
PAYLOAD_ACK_V2 :: 6
PAYLOAD_UPGRADE :: 7

VERSION_PATCH :: 168
VERSION_FLOOR :: 157

INTRO_SENDS: [6]i64 = {0, 300, 600, 1600, 2600, 4600}
INTRO_GIVE_UP_MS :: 6600

LightOptions :: struct {
    gateways: []Gateway,            // empty: GATEWAYS_DEFAULT. The slice must outlive the Light.
    poll_ms: i64,                   // how often the room is read (0: 3000)
    blob_contract: []u8,            // a contract file whose state is one blob instead of the room notes (`LightBlobPut`, `LightBlob`); empty: the room
    give_up_ms: i64,                // how long an intro is repeated before the next gateway is tried (0: 6600; shorter in tests)
}

LightState :: enum {
    CLOSED,
    BEGIN,                          // start an attempt at the next gateway
    INTRO,                          // the intro is out, waiting for the ack
    CONNECTED,
    WAIT,                           // pause between two attempts
}

// What the room is doing on the open session.
RoomStage :: enum {
    CONNECT,                        // say hello as a joiner
    GET,                            // does the room exist?
    PUT,                            // no: put it (by code hash)
    STREAM,                         // the gateway needs the code: stream it
    READY,                          // poll, merge, post
}

Short :: struct {
    used: bool,
    id: u32,
    length: int,
    tries: int,
    sent_ms: i64,
    data: [SHORT_MAX]u8,
}

Light :: struct {
    state: LightState,
    stage: RoomStage,
    error: string,                  // the last thing that went wrong, "" when nothing; stays until a session is up again
    options: LightOptions,
    poll_ms: i64,
    notes: fn.RoomNotes,            // the cache of the room, merged by the rule of the contract
    blob_mode: bool,                // a blob contract: `blob` is the state of the last answer, `notes` stay empty
    blob: [LIGHT_RECEIVE]u8,
    blob_length: int,
    blob_changes: int,              // how many answers brought a state different from the one before
    put_state: []u8,                // the state a stream put carries (the caller's memory, valid until the put is stored)

    gateways: []Gateway,
    gateway_patch, gateway_floor: u16,  // the version the gateway of this session runs and the lowest it accepts (0 = not known yet)
    attempts: int,                  // sessions tried so far, two per gateway
    wait_until: i64,
    now_ms: i64,                    // the clock of the last LightUpdate
    socket: net.UDP_Socket,
    endpoint: net.Endpoint,
    intro: [73]u8,
    intro_started: i64,
    intro_sent: int,
    session_key: [16]u8,
    recv_ctx: aes.Context_GCM,      // the key we gave the gateway: what it sends us is encrypted with it
    send_ctx: aes.Context_GCM,      // the key the gateway gave us
    nonce_prefix: [4]u8,
    nonce_counter: u64,
    next_id: u32,
    last_in_ms: i64,
    last_ping_ms: i64,
    last_flush_ms: i64,
    ping_sequence: u64,
    owed: [64]u32,                  // packet ids we still have to confirm
    owed_count: int,
    shorts: [SHORTS]Short,          // short messages that wait for their receipt (re-sent with the same packet id)

    identity: [32]u8,               // a joiner is named by a key; nobody checks that we hold its secret
    key: fn.ContractKey,
    parameters: [fn.HASH_SIZE]u8,
    wasm: []u8,
    stage_ms: i64,                  // when the current request went out
    stage_started_ms: i64,
    poll_sent_ms: i64,

    stream_id: u32,
    stream_count: int,
    stream_next: int,
    stream_tries: int,
    stream_sent_ms: i64,
    stream_ids: [FRAGMENTS]u32,
    stream_acked: [FRAGMENTS]bool,
    stream_length: int,
    stream_counter: u32,
    send_body: [LIGHT_SEND]u8,

    rx_stream: u32,
    rx_total: int,
    rx_got: int,
    rx_active: bool,
    rx_seen: [LIGHT_RECEIVE / FRAGMENT + 2]bool,
    rx_buffer: [LIGHT_RECEIVE + FRAGMENT]u8,
    rx_last_ms: i64,                // when the last fragment of the stream in progress came
    rx_first: int,                  // length of fragment 1: a stream that an operation announced carries the message in it, so it holds less

    error_text: [200]u8,
}

// Starts the session to the gateways in `options` (or the public ones) and the room `name`. No network traffic yet: LightUpdate does it.
LightOpen :: proc(light: ^Light, name: string, options: LightOptions = {}) -> bool {
    assert(len(name) > 0)
    mem.zero_item(light)
    contract, ok := fn.ContractFileParse(options.blob_contract if len(options.blob_contract) > 0 else fn.ROOM_CONTRACT)
    assert(ok)
    light.wasm = contract.wasm
    light.parameters = fn.RoomParameters(name)
    light.key = fn.ContractKeyOf(contract.code_hash, light.parameters[:])
    light.options = options
    light.blob_mode = len(options.blob_contract) > 0
    light.poll_ms = options.poll_ms if options.poll_ms > 0 else POLL_MS_DEFAULT
    light.gateways = options.gateways if len(options.gateways) > 0 else GATEWAYS_DEFAULT[:]
    crypto.rand_bytes(light.identity[:])
    light.state = .BEGIN
    return true
}

// The latest state of a blob contract (what the last answer held) and how many different ones came so far.
LightBlob :: proc(light: ^Light) -> (state: []u8, changes: int) {
    return light.blob[:light.blob_length], light.blob_changes
}

// Puts a new state of a blob contract as a stream (the contract goes along: the gateway may not know it): up to LIGHT_SEND bytes with the code.
// `state` must stay as it is until `LightBlobStored` says it arrived. False when the session is not ready or the state is too big.
LightBlobPut :: proc(light: ^Light, state: []u8, now_ms: i64) -> bool {
    if !light.blob_mode || !LightReady(light) || light.stage != .READY || len(state) + len(light.wasm) + 256 > LIGHT_SEND {
        return false
    }
    light.put_state = state
    lightStreamStart(light, now_ms)
    return light.stage == .STREAM
}

// True while a blob put is on its way (false again when the gateway answered "stored").
LightBlobSending :: proc(light: ^Light) -> bool {
    return light.stage == .STREAM || light.stage == .PUT
}

LightClose :: proc(light: ^Light) {
    if light.state == .INTRO || light.state == .CONNECTED {
        net.close(light.socket)
    }
    light.state = .CLOSED
}

// How often the room is read from now on (0: the default). A mailbox in use wants it faster: its notes are the connection.
LightSetPollMs :: proc(light: ^Light, poll_ms: i64) {
    light.poll_ms = poll_ms if poll_ms > 0 else POLL_MS_DEFAULT
}

// True once the room exists on the network and the cache has been read at least once: posts are accepted from then on.
LightReady :: proc(light: ^Light) -> bool {
    return light.state == .CONNECTED && light.stage == .READY
}

// Leaves the note `key` (the latest of that key replaces the others) for everybody in the room. False when not ready or the queue is full.
LightPost :: proc(light: ^Light, key: u32, data: []u8) -> bool {
    if !LightReady(light) || len(data) > fn.ROOM_NOTE_MAX {
        return false
    }
    state: [fn.ROOM_NOTE_STATE_MAX]u8
    message: [SHORT_MAX]u8
    stamp: u64 = fn.RoomWallMs()
    request: []u8 = MessageUpdate(message[:], TransactionNew(NET_UPDATE, stamp), light.key, fn.RoomNoteState(state[:], key, stamp, data))
    if request == nil || !lightQueue(light, request, light.now_ms) {
        return false
    }
    fn.RoomNotesPut(&light.notes, key, stamp, data)
    return true
}

// The index-th fresh note of the room: what a Rendezvous fetch answers.
LightFetch :: proc(light: ^Light, index: int, out: []u8) -> (length: int, ok: bool) {
    return fn.RoomNotesFetch(&light.notes, index, out)
}

// Whether the writer of that note (numbered as LightFetch does) was seen renewing it: see fn.RoomNotesLive.
LightLive :: proc(light: ^Light, index: int) -> bool {
    return fn.RoomNotesLive(&light.notes, index)
}

// Call it every frame with a clock in milliseconds (any origin, it only has to run forward). Reads the socket, sends what is due.
LightUpdate :: proc(light: ^Light, now_ms: i64) {
    light.now_ms = now_ms
    switch light.state {
    case .CLOSED:
    case .WAIT:
        if now_ms >= light.wait_until {
            light.state = .BEGIN
        }
    case .BEGIN:
        lightBegin(light, now_ms)
    case .INTRO:
        lightIntro(light, now_ms)
    case .CONNECTED:
        lightConnected(light, now_ms)
    }
}

lightSetError :: proc(light: ^Light, text: string) {
    count: int = copy(light.error_text[:], text)
    light.error = string(light.error_text[:count])
}

// An attempt failed: the next one goes to the next gateway after the second try, a whole round of the list is followed by a long pause.
lightFailAttempt :: proc(light: ^Light, now_ms: i64, text: string) {
    net.close(light.socket)
    light.attempts += 1
    round: int = 2 * len(light.gateways)
    light.state = .WAIT
    light.wait_until = now_ms + 1000
    if light.attempts % round == 0 {
        light.wait_until = now_ms + 30_000
    }
    lightSetError(light, text)
}

// The last address each gateway name resolved to, for the whole process: a member that opens a node again (after it gave way to another host) has
// resolved these names a moment ago, and one failed lookup right then cost a whole round of attempts (seen 2026-12-20). Fixed table, one lock.
RESOLVED_MAX :: 8
@(private = "file")
resolved_names: [RESOLVED_MAX][64]u8
@(private = "file")
resolved_lengths: [RESOLVED_MAX]int
@(private = "file")
resolved_endpoints: [RESOLVED_MAX]net.Endpoint
@(private = "file")
resolved_lock: sync.Mutex

@(private)
resolvedKeep :: proc(name: string, endpoint: net.Endpoint) {
    if len(name) > 64 {
        return
    }
    sync.mutex_guard(&resolved_lock)
    slot: int = -1
    for i in 0 ..< RESOLVED_MAX {
        if resolved_lengths[i] == len(name) && string(resolved_names[i][:resolved_lengths[i]]) == name {
            slot = i
            break
        }
        if slot < 0 && resolved_lengths[i] == 0 {
            slot = i
        }
    }
    if slot < 0 {
        return
    }
    copy(resolved_names[slot][:], name)
    resolved_lengths[slot] = len(name)
    resolved_endpoints[slot] = endpoint
}

@(private)
resolvedFind :: proc(name: string) -> (endpoint: net.Endpoint, found: bool) {
    sync.mutex_guard(&resolved_lock)
    for i in 0 ..< RESOLVED_MAX {
        if resolved_lengths[i] == len(name) && string(resolved_names[i][:resolved_lengths[i]]) == name {
            return resolved_endpoints[i], true
        }
    }
    return
}

// What the version of the gateway says about us ("" = fine or unknown): a floor above the version we announce means every intro would be dropped.
LightVersionNote :: proc(light: ^Light) -> string {
    if light.gateway_floor > VERSION_PATCH {
        return "the gateway accepts only newer versions than this node announces: update the library (freenet/light/AGENTS.md, version floor)"
    }
    return ""
}

NO_ANSWER :: "the gateway did not answer: its minimum version may have moved past ours (see FINDINGS)"

lightBegin :: proc(light: ^Light, now_ms: i64) {
    gateway: Gateway = light.gateways[(light.attempts / 2) % len(light.gateways)]
    endpoint, resolve_error := net.resolve_ip4(gateway.address)
    if resolve_error == nil {
        resolvedKeep(gateway.address, endpoint)
    } else if cached, found := resolvedFind(gateway.address); found {
        endpoint, resolve_error = cached, nil           // a name server that hiccups must not stop a node that reached this gateway before
    }
    if resolve_error != nil {
        light.attempts += 1
        light.state = .WAIT
        light.wait_until = now_ms + 5000
        lightSetError(light, "the address of the gateway could not be found")
        return
    }
    light.endpoint = endpoint
    key: [32]u8
    lightHexDecode(gateway.key_hex, key[:])
    secret, public, shared: [32]u8
    crypto.rand_bytes(secret[:])
    x25519.scalarmult_basepoint(public[:], secret[:])
    x25519.scalarmult(shared[:], secret[:], key[:])
    crypto.rand_bytes(light.session_key[:])
    // [format byte 0xFF, 0, 2, version, floor, 1, session key]: the plain text of the intro packet
    plain: [24]u8
    plain[0], plain[1], plain[2] = 0xFF, 0, 2
    plain[3], plain[4] = 0, VERSION_PATCH
    plain[5], plain[6] = 0, VERSION_FLOOR
    plain[7] = 1
    copy(plain[8:], light.session_key[:])
    light.intro[0] = 0x01
    copy(light.intro[1:33], public[:])
    seal: chacha20poly1305.Context
    chacha20poly1305.init(&seal, shared[:])
    nonce: [12]u8                           // zero: the key is new for every intro
    tag: [16]u8
    chacha20poly1305.seal(&seal, light.intro[33:57], tag[:], nonce[:], nil, plain[:])
    copy(light.intro[57:], tag[:])

    socket, socket_error := net.make_unbound_udp_socket(.IP4)
    if socket_error != nil {
        light.attempts += 1
        light.state = .WAIT
        light.wait_until = now_ms + 5000
        lightSetError(light, "no socket")
        return
    }
    // a gateway on this computer (the fake one of the tests) needs no more than the loopback address; an unbound socket would take all interfaces at
    // its first send, and Windows asks the person about the firewall for that (once per exe path)
    if endpoint.address == net.Address(net.IP4_Loopback) {
        net.bind(socket, {address = net.IP4_Loopback, port = 0})
    }
    net.set_blocking(socket, false)
    light.socket = socket
    aes.init_gcm(&light.recv_ctx, light.session_key[:])
    light.intro_started = now_ms
    light.intro_sent = 0
    light.state = .INTRO
}

lightHexDecode :: proc(text: string, out: []u8) {
    digit :: proc(c: u8) -> u8 {
        switch c {
        case '0' ..= '9': return c - '0'
        case 'a' ..= 'f': return c - 'a' + 10
        case 'A' ..= 'F': return c - 'A' + 10
        }
        return 0
    }
    for i in 0 ..< len(out) {
        out[i] = digit(text[2 * i]) << 4 | digit(text[2 * i + 1])
    }
}

lightIntro :: proc(light: ^Light, now_ms: i64) {
    buffer: [1500]u8
    for _ in 0 ..< 16 {
        count, _, receive_error := net.recv_udp(light.socket, buffer[:])
        if receive_error != nil || count == 0 {
            break
        }
        if lightAck(light, buffer[:count], now_ms) {
            return
        }
        if light.state != .INTRO {
            return
        }
    }
    for light.intro_sent < len(INTRO_SENDS) && now_ms - light.intro_started >= INTRO_SENDS[light.intro_sent] {
        net.send_udp(light.socket, light.intro[:], light.endpoint)
        light.intro_sent += 1
    }
    give_up: i64 = light.options.give_up_ms if light.options.give_up_ms > 0 else INTRO_GIVE_UP_MS
    if now_ms - light.intro_started > give_up {
        lightFailAttempt(light, now_ms, NO_ANSWER)
    }
}

// The gateway's answer to the intro: AckConnectionV2 (or the old AckConnection) with the key we encrypt with, or a refusal.
lightAck :: proc(light: ^Light, packet: []u8, now_ms: i64) -> bool {
    plain: [PACKET_MAX]u8
    message, ok := lightDecrypt(light, packet, plain[:])
    if !ok {
        return false
    }
    in_: In = {data = message}
    _ = inU32(&in_)
    _ = inBlob(&in_)                    // receipts: none in an ack
    tag: u32 = inU32(&in_)
    key: []u8
    switch tag {
    case PAYLOAD_ACK_V2:
        key = inBytes(&in_, 16)
        // then our address as the gateway sees it (SocketAddr: tag 0 + 4 bytes, or 1 + 16 bytes, then the port) and its version:
        // [0xff, 0, 2, patch u16 BE, floor u16 BE, format]
        _ = inBytes(&in_, 4 if inU32(&in_) == 0 else 16)
        _ = inU16(&in_)
        version: []u8 = inBytes(&in_, 8)
        if !in_.failed && version[0] == 0xff {
            light.gateway_patch = u16(version[3]) << 8 | u16(version[4])
            light.gateway_floor = u16(version[5]) << 8 | u16(version[6])
        }
    case PAYLOAD_ACK_CONNECTION:
        if inU32(&in_) != 0 {           // Result::Err(text)
            lightFailAttempt(light, now_ms, "the gateway refused us (a version that it does not accept any more?)")
            return false
        }
        key = inBytes(&in_, 16)
    case:
        return false
    }
    if in_.failed {
        return false
    }
    aes.init_gcm(&light.send_ctx, key)
    crypto.rand_bytes(light.nonce_prefix[:])
    light.nonce_counter = 1 << 62       // far from any other process counter under the same key: only we use this key
    light.next_id = 1                   // 0 is the gateway's ack
    light.owed = {}
    light.owed_count = 0
    light.shorts = {}
    light.state = .CONNECTED
    light.stage = .CONNECT
    light.error = ""
    light.last_in_ms = now_ms
    light.last_ping_ms = now_ms
    light.stream_count = 0
    light.rx_active = false
    // The gateway counts the handshake done at the first packet that decrypts under its key: confirm its packet 0.
    light.owed[0] = 0
    light.owed_count = 1
    lightSend(light, light.next_id, PAYLOAD_NOOP, nil, true)
    light.next_id += 1
    return true
}

lightDecrypt :: proc(light: ^Light, packet: []u8, plain: []u8) -> ([]u8, bool) {
    if len(packet) < 29 || packet[0] != 0x02 {
        return nil, false
    }
    body: []u8 = packet[13:len(packet) - 16]
    if len(body) > len(plain) {
        return nil, false
    }
    if !aes.open_gcm(&light.recv_ctx, plain[:len(body)], packet[1:13], nil, body, packet[len(packet) - 16:]) {
        return nil, false
    }
    return plain[:len(body)], true
}

// One packet: id, receipts (those of `owed` when `receipts`), payload tag, payload. Receipts are left out of stream fragments, which
// have no room for them.
lightSend :: proc(light: ^Light, id: u32, tag: u32, body: []u8, receipts: bool) -> bool {
    data: [DATA_MAX]u8
    out: Out
    OutInit(&out, data[:])
    outU32(&out, id)
    count: int = min(light.owed_count, 32) if receipts else 0
    outU64(&out, u64(count))
    for i in 0 ..< count {
        outU32(&out, light.owed[i])
    }
    copy(light.owed[:], light.owed[count:light.owed_count])
    light.owed_count -= count
    outU32(&out, tag)
    outBytes(&out, body)
    if out.failed {
        return false
    }
    nonce: [12]u8
    copy(nonce[:4], light.nonce_prefix[:])
    counter: u64 = light.nonce_counter
    light.nonce_counter += 1
    for i in 0 ..< 8 {
        nonce[4 + i] = u8(counter >> uint(8 * i))
    }
    packet: [PACKET_MAX]u8
    packet[0] = 0x02
    copy(packet[1:13], nonce[:])
    tag_bytes: [16]u8
    aes.seal_gcm(&light.send_ctx, packet[13:13 + out.length], tag_bytes[:], nonce[:], nil, data[:out.length])
    copy(packet[13 + out.length:], tag_bytes[:])
    _, send_error := net.send_udp(light.socket, packet[:13 + out.length + 16], light.endpoint)
    return send_error == nil
}

// A short message (one NetMessage): sent now, re-sent with the same packet id until the gateway confirms it, a few times.
lightQueue :: proc(light: ^Light, message: []u8, now_ms: i64) -> bool {
    for i in 0 ..< SHORTS {
        short: ^Short = &light.shorts[i]
        if short.used {
            continue
        }
        body: [SHORT_MAX + 8]u8
        out: Out
        OutInit(&out, body[:])
        outBlob(&out, message)
        if out.failed {
            return false
        }
        short.used = true
        short.id = light.next_id
        light.next_id += 1
        short.length = copy(short.data[:], message)
        short.tries = 1
        short.sent_ms = now_ms
        lightSend(light, short.id, PAYLOAD_SHORT_MESSAGE, OutResult(&out), true)
        return true
    }
    return false
}

lightResend :: proc(light: ^Light, short: ^Short, now_ms: i64) {
    body: [SHORT_MAX + 8]u8
    out: Out
    OutInit(&out, body[:])
    outBlob(&out, short.data[:short.length])
    lightSend(light, short.id, PAYLOAD_SHORT_MESSAGE, OutResult(&out), true)
    short.tries += 1
    short.sent_ms = now_ms
}

lightConnected :: proc(light: ^Light, now_ms: i64) {
    buffer: [1500]u8
    for _ in 0 ..< 64 {
        count, from, receive_error := net.recv_udp(light.socket, buffer[:])
        if receive_error != nil || count == 0 {
            break
        }
        if from.address != light.endpoint.address {
            continue
        }
        plain: [PACKET_MAX]u8
        message, ok := lightDecrypt(light, buffer[:count], plain[:])
        if ok {
            light.last_in_ms = now_ms
            lightHandle(light, message, now_ms)
        }
    }
    if now_ms - light.last_in_ms > SILENCE_MS {
        light.stage = .CONNECT
        lightFailAttempt(light, now_ms, "the session to the gateway went silent")
        return
    }
    if now_ms - light.last_ping_ms >= PING_MS {
        light.last_ping_ms = now_ms
        ping: [8]u8
        out: Out
        OutInit(&out, ping[:])
        outU64(&out, light.ping_sequence)
        light.ping_sequence += 1
        lightSend(light, lightNextId(light), PAYLOAD_PING, OutResult(&out), true)
    }
    if light.owed_count > 0 && now_ms - light.last_flush_ms >= 50 {
        light.last_flush_ms = now_ms
        lightSend(light, lightNextId(light), PAYLOAD_NOOP, nil, true)
    }
    for i in 0 ..< SHORTS {
        short: ^Short = &light.shorts[i]
        if short.used && now_ms - short.sent_ms >= 800 {
            if short.tries >= 4 {
                short.used = false          // a poll or the next post replaces it
            } else {
                lightResend(light, short, now_ms)
            }
        }
    }
    lightStreamStep(light, now_ms)
    lightRoom(light, now_ms)
}

lightNextId :: proc(light: ^Light) -> u32 {
    id: u32 = light.next_id
    light.next_id += 1
    return id
}

// One packet from the gateway.
lightHandle :: proc(light: ^Light, message: []u8, now_ms: i64) {
    in_: In = {data = message}
    id: u32 = inU32(&in_)
    receipts: u64 = inU64(&in_)
    for _ in 0 ..< min(receipts, 400) {
        lightReceipt(light, inU32(&in_))
    }
    tag: u32 = inU32(&in_)
    if in_.failed {
        return
    }
    // Only data earns a receipt: NoOps carry receipts (acking them would make an endless exchange), Ping and Pong are never acked.
    if (tag == PAYLOAD_SHORT_MESSAGE || tag == PAYLOAD_STREAM_FRAGMENT || tag == PAYLOAD_UPGRADE) && id != 0 && light.owed_count < len(light.owed) {
        light.owed[light.owed_count] = id
        light.owed_count += 1
    }
    switch tag {
    case PAYLOAD_PING:
        sequence: [8]u8
        out: Out
        OutInit(&out, sequence[:])
        outU64(&out, inU64(&in_))
        if !in_.failed {
            lightSend(light, lightNextId(light), PAYLOAD_PONG, OutResult(&out), true)
        }
    case PAYLOAD_SHORT_MESSAGE:
        body: []u8 = inBlob(&in_)
        if !in_.failed {
            lightAnswer(light, MessageParse(body), now_ms)
        }
    case PAYLOAD_STREAM_FRAGMENT:
        stream: u32 = inU32(&in_)
        total: u64 = inU64(&in_)
        number: u32 = inU32(&in_)
        payload: []u8 = inBlob(&in_)
        if !in_.failed {
            lightFragment(light, stream, total, number, payload, now_ms)
        }
    }
}

lightReceipt :: proc(light: ^Light, id: u32) {
    for i in 0 ..< SHORTS {
        if light.shorts[i].used && light.shorts[i].id == id {
            light.shorts[i].used = false
        }
    }
    for i in 0 ..< light.stream_count {
        if light.stream_ids[i] == id {
            light.stream_acked[i] = true
        }
    }
}

// A piece of a long message. Only the streams of the transport (top bit clear) are put together: the whole NetMessage is in them.
lightFragment :: proc(light: ^Light, stream: u32, total: u64, number: u32, payload: []u8, now_ms: i64) {
    if total > LIGHT_RECEIVE {
        lightSetError(light, "an answer of the gateway is bigger than this client keeps")
        return
    }
    // One stream at a time: the answers of polls that overlap would restart each other for ever. A stream that made no progress for 2 s is left.
    if light.rx_active && light.rx_stream != stream && now_ms - light.rx_last_ms < 2000 {
        return
    }
    light.rx_last_ms = now_ms
    if !light.rx_active || light.rx_stream != stream {
        light.rx_active = true
        light.rx_stream = stream
        light.rx_total = int(total)
        light.rx_got = 0
        light.rx_first = 0
        light.rx_seen = {}
    }
    if number == 0 || int(number) >= len(light.rx_seen) || light.rx_seen[number] {
        return
    }
    // Every fragment lands at (number - 1) * FRAGMENT; when the first one was short the others move up to it once the stream is whole.
    offset: int = int(number - 1) * FRAGMENT
    if offset + len(payload) > light.rx_total + FRAGMENT {
        return
    }
    copy(light.rx_buffer[offset:], payload)
    light.rx_seen[number] = true
    light.rx_got += len(payload)
    if number == 1 {
        light.rx_first = len(payload)
    }
    if light.rx_got == light.rx_total {
        light.rx_active = false
        if light.rx_first > 0 && light.rx_first < FRAGMENT && light.rx_total > light.rx_first {
            copy(light.rx_buffer[light.rx_first:light.rx_total], light.rx_buffer[FRAGMENT:FRAGMENT + light.rx_total - light.rx_first])
        }
        if stream & STREAM_NAMED_BIT != 0 {
            // a stream that an operation announced: for us only the state of a GET (ResponseCodeHashStreaming, answers above 64 kB)
            if state, ok := MessageParseStreamedState(light.rx_buffer[:light.rx_total]); ok {
                lightAnswer(light, {kind = .GET_FOUND, state = state}, now_ms)
            }
            return
        }
        lightAnswer(light, MessageParse(light.rx_buffer[:light.rx_total]), now_ms)
    }
}

// What an answer means for the room.
lightAnswer :: proc(light: ^Light, answer: Answer, now_ms: i64) {
    #partial switch answer.kind {
    case .GET_FOUND:
        if light.blob_mode {
            if len(answer.state) <= len(light.blob) && !(len(answer.state) == light.blob_length && mem.compare(answer.state, light.blob[:light.blob_length]) == 0) {
                copy(light.blob[:], answer.state)
                light.blob_length = len(answer.state)
                light.blob_changes += 1
            }
        } else {
            fn.RoomNotesMerge(&light.notes, answer.state)
        }
        if light.stage == .GET || light.stage == .PUT {
            light.stage = .READY
            light.error = ""
        }
    case .GET_NOT_FOUND:
        if light.stage == .GET || light.stage == .READY {
            light.stage = .PUT
            light.stage_ms = LONG_AGO
        }
    case .PUT_NEED_CODE:
        if light.stage == .PUT {
            lightStreamStart(light, now_ms)
        }
    case .PUT_STORED:
        if light.stage == .PUT || light.stage == .STREAM {
            light.put_state = nil
            light.stage = .READY
            light.poll_sent_ms = LONG_AGO
            light.stream_count = 0
        }
    case .PUT_ERROR:
        lightSetError(light, "the gateway refused the room")
    }
}

lightRoom :: proc(light: ^Light, now_ms: i64) {
    message: [SHORT_MAX]u8
    switch light.stage {
    case .CONNECT:
        location: f64 = 0.5
        lightQueue(light, MessageConnect(message[:], TransactionNew(NET_CONNECT, fn.RoomWallMs()), light.identity, location, HTL), now_ms)
        light.stage = .GET
        light.stage_ms = LONG_AGO
        light.stage_started_ms = now_ms
    case .GET:
        if now_ms - light.stage_ms >= 1500 {
            light.stage_ms = now_ms
            lightQueue(light, MessageGet(message[:], TransactionNew(NET_GET, fn.RoomWallMs()), light.key.id, false), now_ms)
        }
    case .PUT:
        if now_ms - light.stage_ms >= 3000 {
            light.stage_ms = now_ms
            empty: [2]u8
            lightQueue(light, MessagePutCodeHash(message[:], TransactionNew(NET_PUT, fn.RoomWallMs()), light.key, light.parameters[:], empty[:]), now_ms)
        }
    case .STREAM:
        if now_ms - light.stage_started_ms > 40_000 {   // the put never finished: start over
            lightStreamRestart(light, now_ms)
        }
    case .READY:
        // no new poll while the answer of the last one is still arriving (a big state takes longer than a short poll interval)
        receiving: bool = light.rx_active && now_ms - light.rx_last_ms < 2000
        if !receiving && now_ms - light.poll_sent_ms >= light.poll_ms {
            light.poll_sent_ms = now_ms
            lightQueue(light, MessageGet(message[:], TransactionNew(NET_GET, fn.RoomWallMs()), light.key.id, false), now_ms)
        }
    }
}

// A put that did not get through. A state of a blob that is on its way is sent again as a whole new stream (the code hash put would answer
// "stored" without it: the state would be lost, found by the wipe of a transfer whose announcement was dropped). Else from the code hash.
lightStreamRestart :: proc(light: ^Light, now_ms: i64) {
    if light.blob_mode && light.put_state != nil {
        lightStreamStart(light, now_ms)
        return
    }
    light.stage = .PUT
    light.stage_ms = LONG_AGO
    light.stream_count = 0
}

// The put of the contract as a stream: an announcing message, then the fragments of the body (see lightStreamStep).
lightStreamStart :: proc(light: ^Light, now_ms: i64) {
    empty: [2]u8
    body: []u8 = MessagePutBody(light.send_body[:], light.wasm, light.key, light.parameters[:], light.put_state if light.put_state != nil else empty[:])
    if body == nil {
        lightSetError(light, "the contract does not fit the send buffer")
        return
    }
    light.stream_counter += 1
    light.stream_id = STREAM_NAMED_BIT | light.stream_counter
    light.stream_length = len(body)
    light.stream_count = (len(body) + FRAGMENT - 1) / FRAGMENT
    assert(light.stream_count <= FRAGMENTS)
    light.stream_next = 0
    light.stream_tries = 0
    light.stream_ids = {}
    light.stream_acked = {}
    light.stream_sent_ms = now_ms
    light.stage = .STREAM
    light.stage_started_ms = now_ms
    message: [SHORT_MAX]u8
    lightQueue(light, MessagePutAnnounce(message[:], TransactionNew(NET_PUT, fn.RoomWallMs()), light.stream_id, light.key, len(body)), now_ms)
}

lightFragmentSend :: proc(light: ^Light, index: int) {
    data: [FRAGMENT + 40]u8
    out: Out
    OutInit(&out, data[:])
    from: int = index * FRAGMENT
    outU32(&out, light.stream_id)
    outU64(&out, u64(light.stream_length))
    outU32(&out, u32(index + 1))
    outBlob(&out, light.send_body[from:min(from + FRAGMENT, light.stream_length)])
    outU8(&out, 0)                      // no metadata: the announcement went as a message of its own
    if light.stream_ids[index] == 0 {
        light.stream_ids[index] = lightNextId(light)
    }
    lightSend(light, light.stream_ids[index], PAYLOAD_STREAM_FRAGMENT, OutResult(&out), false)
}

// Sends the fragments in groups per call (the gateway drops a stream slower than 32 kB/s, so not one per frame), then re-sends the
// ones that were not confirmed every 700 ms, eight times at most.
lightStreamStep :: proc(light: ^Light, now_ms: i64) {
    if light.stage != .STREAM || light.stream_count == 0 {
        return
    }
    if light.stream_next < light.stream_count {
        for _ in 0 ..< 8 {
            if light.stream_next >= light.stream_count {
                break
            }
            lightFragmentSend(light, light.stream_next)
            light.stream_next += 1
        }
        light.stream_sent_ms = now_ms
        return
    }
    if now_ms - light.stream_sent_ms >= 700 {
        light.stream_sent_ms = now_ms
        light.stream_tries += 1
        if light.stream_tries > 8 {
            lightStreamRestart(light, now_ms)
            return
        }
        for i in 0 ..< light.stream_count {
            if !light.stream_acked[i] {
                lightFragmentSend(light, i)
            }
        }
    }
}
