#+build !js
package light

// A gateway of our own on loopback UDP, written from the same wire facts as the client (the test is the other end of the session), and a
// live test against the real ones. The fake keeps rooms (the merge of the room contract through freenet.RoomNotesMerge), answers
// Connect, Get, Put by hash (NeedCode until it has seen the code), Put as a stream and Update, sends big states as a stream of fragments
// and drops the first copy of some client packets, so retransmission is part of every run.

import "core:crypto"
import "core:crypto/aes"
import "core:crypto/chacha20poly1305"
import "core:crypto/x25519"
import "core:fmt"
import "core:net"
import "core:os"
import "core:testing"
import "core:time"

import fn ".."

FAKE_PORT :: 3295           // fixed port of this file (tool/test checks that no two files share one)
SECOND_PORT :: 3294         // the second fake gateway (tests run side by side)
DEAD_PORT :: 3298           // nobody listens here

FakeSession :: struct {
    used: bool,
    endpoint: net.Endpoint,
    gateway_ctx: aes.Context_GCM,       // decrypts what the client sends (the key we gave it)
    client_ctx: aes.Context_GCM,        // encrypts what we send (the key the client gave us)
    counter: u64,
    next_id: u32,
    owed: [64]u32,
    owed_count: int,
    dropped: [4096]bool,
    seen: [4096]bool,
    put_active: bool,
    put_tx: [35]u8,
    put_total: int,
    put_got: int,
    put_stream: u32,
    transport_streams: u32,
}

FakeRoom :: struct {
    used: bool,
    id: [32]u8,
    notes: fn.RoomNotes,
}

FakeGateway :: struct {
    socket: net.UDP_Socket,
    secret: [32]u8,
    public_hex: [64]u8,
    sessions: [4]FakeSession,
    rooms: [4]FakeRoom,
    code_known: bool,
    refuse_intros: int,
    dropped: int,
    streamed_puts: int,
    streamed_answers: int,
    intros: int,
}

fakeStart :: proc(gateway: ^FakeGateway, port: int, refuse: int = 0) -> bool {
    socket, error := net.make_bound_udp_socket(net.IP4_Loopback, port)
    if error != nil {
        fmt.println("fake gateway: no socket", error)
        return false
    }
    net.set_blocking(socket, false)
    gateway.socket = socket
    gateway.refuse_intros = refuse
    public: [32]u8
    crypto.rand_bytes(gateway.secret[:])
    x25519.scalarmult_basepoint(public[:], gateway.secret[:])
    digits: string = "0123456789abcdef"
    for b, i in public {
        gateway.public_hex[2 * i] = digits[b >> 4]
        gateway.public_hex[2 * i + 1] = digits[b & 15]
    }
    return true
}

fakeSend :: proc(gateway: ^FakeGateway, session: ^FakeSession, tag: u32, body: []u8, receipts: bool, id_in: u32 = 0) {
    data: [DATA_MAX]u8
    out: Out
    OutInit(&out, data[:])
    id: u32 = id_in
    if id == 0 {
        id = session.next_id
        session.next_id += 1
    }
    outU32(&out, id)
    count: int = min(session.owed_count, 32) if receipts else 0
    outU64(&out, u64(count))
    for i in 0 ..< count {
        outU32(&out, session.owed[i])
    }
    copy(session.owed[:], session.owed[count:session.owed_count])
    session.owed_count -= count
    outU32(&out, tag)
    outBytes(&out, body)
    assert(!out.failed)
    nonce: [12]u8
    session.counter += 1
    for i in 0 ..< 8 {
        nonce[4 + i] = u8(session.counter >> uint(8 * i))
    }
    packet: [PACKET_MAX]u8
    packet[0] = 0x02
    copy(packet[1:13], nonce[:])
    tag_bytes: [16]u8
    aes.seal_gcm(&session.client_ctx, packet[13:13 + out.length], tag_bytes[:], nonce[:], nil, data[:out.length])
    copy(packet[13 + out.length:], tag_bytes[:])
    net.send_udp(gateway.socket, packet[:13 + out.length + 16], session.endpoint)
}

fakeShort :: proc(gateway: ^FakeGateway, session: ^FakeSession, message: []u8) {
    if len(message) <= 1000 {
        body: [1100]u8
        out: Out
        OutInit(&out, body[:])
        outBlob(&out, message)
        fakeSend(gateway, session, PAYLOAD_SHORT_MESSAGE, OutResult(&out), true)
        return
    }
    // A long answer goes as a stream of the transport: id without the top bit, the whole NetMessage inside, 1130 bytes a fragment.
    session.transport_streams += 1
    gateway.streamed_answers += 1
    count: int = (len(message) + FRAGMENT - 1) / FRAGMENT
    for index in 0 ..< count {
        from: int = index * FRAGMENT
        body: [FRAGMENT + 40]u8
        out: Out
        OutInit(&out, body[:])
        outU32(&out, session.transport_streams)
        outU64(&out, u64(len(message)))
        outU32(&out, u32(index + 1))
        outBlob(&out, message[from:min(from + FRAGMENT, len(message))])
        outU8(&out, 0)
        fakeSend(gateway, session, PAYLOAD_STREAM_FRAGMENT, OutResult(&out), false)
    }
}

fakeRoom :: proc(gateway: ^FakeGateway, id: []u8, create: bool) -> ^FakeRoom {
    for i in 0 ..< len(gateway.rooms) {
        if gateway.rooms[i].used && string(gateway.rooms[i].id[:]) == string(id) {
            return &gateway.rooms[i]
        }
    }
    if !create {
        return nil
    }
    for i in 0 ..< len(gateway.rooms) {
        if !gateway.rooms[i].used {
            gateway.rooms[i].used = true
            copy(gateway.rooms[i].id[:], id)
            return &gateway.rooms[i]
        }
    }
    return nil
}

// The state of a room as the contract keeps it: count u16, then key u32, stamp u64, length u16, bytes.
fakeState :: proc(room: ^FakeRoom, buffer: []u8) -> []u8 {
    out: Out
    OutInit(&out, buffer)
    count: u16
    for i in 0 ..< fn.ROOM_NOTES {
        if room.notes.notes[i].used {
            count += 1
        }
    }
    outU16(&out, count)
    for i in 0 ..< fn.ROOM_NOTES {
        note: ^fn.RoomNote = &room.notes.notes[i]
        if note.used {
            outU32(&out, note.key)
            outU64(&out, note.stamp)
            outU16(&out, u16(note.length))
            outBytes(&out, note.data[:note.length])
        }
    }
    return OutResult(&out)
}

fakeReply :: proc(gateway: ^FakeGateway, session: ^FakeSession, operation: u32, variant: u32, tx: []u8, build: proc(out: ^Out, room: ^FakeRoom, id: []u8), room: ^FakeRoom, id: []u8) {
    message: [4000]u8
    out: Out
    OutInit(&out, message[:])
    outU32(&out, 0)
    outU32(&out, operation)
    outU32(&out, variant)
    outBytes(&out, tx)
    build(&out, room, id)
    fakeShort(gateway, session, OutResult(&out))
}

fakeHandleMessage :: proc(gateway: ^FakeGateway, session: ^FakeSession, message: []u8) {
    in_: In = {data = message}
    _ = inU32(&in_)
    operation: u32 = inU32(&in_)
    variant: u32 = inU32(&in_)
    tx: []u8 = inBytes(&in_, 35)
    if in_.failed {
        return
    }
    switch operation {
    case NET_CONNECT:
        fakeReply(gateway, session, NET_CONNECT, 2, tx, proc(out: ^Out, room: ^FakeRoom, id: []u8) {
            outAddrV4(out, {127, 0, 0, 1}, 4000)
        }, nil, nil)
    case NET_GET:
        id: []u8 = inBytes(&in_, 32)
        room: ^FakeRoom = fakeRoom(gateway, id, false)
        if room == nil {
            fakeReply(gateway, session, NET_GET, 1, tx, proc(out: ^Out, room: ^FakeRoom, id: []u8) {
                outBytes(out, id)
                outU32(out, 1)
                outU64(out, 4)
            }, nil, id)
        } else {
            fakeReply(gateway, session, NET_GET, 5, tx, proc(out: ^Out, room: ^FakeRoom, id: []u8) {
                outBytes(out, id)
                outBytes(out, id)
                zeros: [32]u8
                outBytes(out, zeros[:])
                state: [4000]u8
                outBlob(out, fakeState(room, state[:]))
                outBlob(out, zeros[:])
                outU64(out, 4)
            }, room, id)
        }
    case NET_PUT:
        switch variant {
        case 9:
            key: []u8 = inBytes(&in_, 64)
            if !gateway.code_known {
                fakeReply(gateway, session, NET_PUT, 10, tx, proc(out: ^Out, room: ^FakeRoom, id: []u8) {
                    outBytes(out, id)
                }, nil, key[32:64])
            } else {
                fakeRoom(gateway, key[:32], true)
                fakeReply(gateway, session, NET_PUT, 1, tx, proc(out: ^Out, room: ^FakeRoom, id: []u8) {
                    outBytes(out, id)
                    outU64(out, 10)
                }, nil, key)
            }
        case 2:
            session.put_stream = inU32(&in_)
            key: []u8 = inBytes(&in_, 64)
            fakeRoom(gateway, key[:32], true)
            session.put_total = int(inU64(&in_))
            session.put_got = 0
            session.put_active = true
            copy(session.put_tx[:], tx)
        }
    case NET_UPDATE:
        key: []u8 = inBytes(&in_, 64)
        _ = inU64(&in_)
        state: []u8 = inBlob(&in_)
        room: ^FakeRoom = fakeRoom(gateway, key[:32], false)
        if room != nil && !in_.failed {
            fn.RoomNotesMerge(&room.notes, state)
        }
    }
}

fakeHandlePacket :: proc(gateway: ^FakeGateway, session: ^FakeSession, message: []u8) {
    in_: In = {data = message}
    id: u32 = inU32(&in_)
    receipts: u64 = inU64(&in_)
    for _ in 0 ..< receipts {
        _ = inU32(&in_)
    }
    tag: u32 = inU32(&in_)
    if in_.failed || id >= u32(len(session.seen)) {
        return
    }
    // Every other id that ends in 3 loses its first copy: the client has to send it again with the same packet id.
    if id % 5 == 3 && !session.dropped[id] && (tag == PAYLOAD_SHORT_MESSAGE || tag == PAYLOAD_STREAM_FRAGMENT) {
        session.dropped[id] = true
        gateway.dropped += 1
        return
    }
    data: bool = tag == PAYLOAD_SHORT_MESSAGE || tag == PAYLOAD_STREAM_FRAGMENT
    if data && session.owed_count < len(session.owed) {
        session.owed[session.owed_count] = id
        session.owed_count += 1
    }
    if session.seen[id] {
        return
    }
    session.seen[id] = true
    switch tag {
    case PAYLOAD_PING:
        sequence: [8]u8
        out: Out
        OutInit(&out, sequence[:])
        outU64(&out, inU64(&in_))
        fakeSend(gateway, session, PAYLOAD_PONG, OutResult(&out), false)
    case PAYLOAD_SHORT_MESSAGE:
        fakeHandleMessage(gateway, session, inBlob(&in_))
    case PAYLOAD_STREAM_FRAGMENT:
        stream: u32 = inU32(&in_)
        _ = inU64(&in_)
        _ = inU32(&in_)
        payload: []u8 = inBlob(&in_)
        if session.put_active && stream == session.put_stream && !in_.failed {
            session.put_got += len(payload)
            if session.put_got == session.put_total {
                session.put_active = false
                gateway.code_known = true
                gateway.streamed_puts += 1
                fakeReply(gateway, session, NET_PUT, 1, session.put_tx[:], proc(out: ^Out, room: ^FakeRoom, id: []u8) {
                    zeros: [64]u8
                    outBytes(out, zeros[:])
                    outU64(out, 10)
                }, nil, nil)
            }
        }
    }
}

fakePump :: proc(gateway: ^FakeGateway) {
    buffer: [1500]u8
    for _ in 0 ..< 64 {
        count, from, error := net.recv_udp(gateway.socket, buffer[:])
        if error != nil || count == 0 {
            break
        }
        if buffer[0] == 0x01 && count == 73 {
            fakeIntro(gateway, buffer[:count], from)
            continue
        }
        for i in 0 ..< len(gateway.sessions) {
            session: ^FakeSession = &gateway.sessions[i]
            if session.used && session.endpoint.port == from.port && buffer[0] == 0x02 && count > 29 {
                plain: [PACKET_MAX]u8
                body: []u8 = buffer[13:count - 16]
                if aes.open_gcm(&session.gateway_ctx, plain[:len(body)], buffer[1:13], nil, body, buffer[count - 16:count]) {
                    fakeHandlePacket(gateway, session, plain[:len(body)])
                }
            }
        }
    }
    for i in 0 ..< len(gateway.sessions) {
        session: ^FakeSession = &gateway.sessions[i]
        if session.used && session.owed_count > 0 {
            fakeSend(gateway, session, PAYLOAD_NOOP, nil, true)
        }
    }
}

fakeIntro :: proc(gateway: ^FakeGateway, packet: []u8, from: net.Endpoint) {
    shared: [32]u8
    public: [32]u8
    copy(public[:], packet[1:33])
    x25519.scalarmult(shared[:], gateway.secret[:], public[:])
    context_: chacha20poly1305.Context
    chacha20poly1305.init(&context_, shared[:])
    nonce: [12]u8
    plain: [24]u8
    if !chacha20poly1305.open(&context_, plain[:], nonce[:], nil, packet[33:57], packet[57:73]) {
        return
    }
    gateway.intros += 1
    // The client announces version 0.2.168 and a floor, in the plain text: [0xFF, 0, 2, 0, 168, 0, 157, 1, key].
    assert(plain[4] == VERSION_PATCH)
    session: ^FakeSession
    for i in 0 ..< len(gateway.sessions) {
        if gateway.sessions[i].used && gateway.sessions[i].endpoint.port == from.port {
            session = &gateway.sessions[i]
        }
    }
    if session == nil {
        for i in 0 ..< len(gateway.sessions) {
            if !gateway.sessions[i].used {
                session = &gateway.sessions[i]
                break
            }
        }
    }
    assert(session != nil)
    session^ = {}
    session.used = true
    session.endpoint = from
    session.next_id = 1
    aes.init_gcm(&session.client_ctx, plain[8:24])
    inbound: [16]u8
    crypto.rand_bytes(inbound[:])
    aes.init_gcm(&session.gateway_ctx, inbound[:])
    body: [64]u8
    out: Out
    OutInit(&out, body[:])
    if gateway.refuse_intros > 0 {
        gateway.refuse_intros -= 1
        outU32(&out, 1)                 // Result::Err
        outBlob(&out, transmute([]u8)string("remote is using a different protocol version"))
        fakeSendAck(gateway, session, PAYLOAD_ACK_CONNECTION, OutResult(&out))
        session.used = false
        return
    }
    outBytes(&out, inbound[:])
    outAddrV4(&out, {127, 0, 0, 1}, u16(from.port))
    version: [8]u8 = {0xFF, 0, 2, 0, 178, 0, 157, 1}
    outBytes(&out, version[:])
    // The ack has packet id 0 and the payload tag AckConnectionV2.
    fakeSendAck(gateway, session, PAYLOAD_ACK_V2, OutResult(&out))
}

fakeSendAck :: proc(gateway: ^FakeGateway, session: ^FakeSession, tag: u32, body: []u8) {
    session.next_id = 1
    data: [200]u8
    out: Out
    OutInit(&out, data[:])
    outU32(&out, 0)
    outU64(&out, 0)
    outU32(&out, tag)
    outBytes(&out, body)
    nonce: [12]u8
    crypto.rand_bytes(nonce[:])
    packet: [PACKET_MAX]u8
    packet[0] = 0x02
    copy(packet[1:13], nonce[:])
    tag_bytes: [16]u8
    aes.seal_gcm(&session.client_ctx, packet[13:13 + out.length], tag_bytes[:], nonce[:], nil, data[:out.length])
    copy(packet[13 + out.length:], tag_bytes[:])
    net.send_udp(gateway.socket, packet[:13 + out.length + 16], session.endpoint)
}

nowMs :: proc(start: time.Tick) -> i64 {
    return i64(time.duration_milliseconds(time.tick_since(start)))
}

// Runs the fake and the lights until `done` says so or 15 s passed.
runUntil :: proc(gateway: ^FakeGateway, lights: []^Light, done: proc(lights: []^Light) -> bool) -> bool {
    start: time.Tick = time.tick_now()
    for nowMs(start) < 15_000 {
        fakePump(gateway)
        for light in lights {
            LightUpdate(light, nowMs(start))
        }
        if done(lights) {
            return true
        }
        time.sleep(2 * time.Millisecond)
    }
    return false
}

hasNote :: proc(light: ^Light, key: u32, text: string) -> bool {
    for i in 0 ..< fn.ROOM_NOTES {
        note: ^fn.RoomNote = &light.notes.notes[i]
        if note.used && note.key == key && string(note.data[:note.length]) == text {
            return true
        }
    }
    return false
}

@(test)
TwoLightsExchangeNotesThroughAFakeGatewayTest :: proc(t: ^testing.T) {
    gateway := new(FakeGateway)
    a := new(Light)
    b := new(Light)
    defer free(gateway)
    defer free(a)
    defer free(b)
    if !fakeStart(gateway, FAKE_PORT) {
        testing.fail_now(t, "the fake gateway could not bind")
    }
    defer net.close(gateway.socket)
    list: [1]Gateway = {{"127.0.0.1:3295", string(gateway.public_hex[:])}}
    options: LightOptions = {gateways = list[:], poll_ms = 100}
    testing.expect(t, LightOpen(a, "a room for the test", options))
    testing.expect(t, LightOpen(b, "a room for the test", options))
    both: [2]^Light = {a, b}
    testing.expect(t, runUntil(gateway, both[:], proc(lights: []^Light) -> bool { return LightReady(lights[0]) && LightReady(lights[1]) }), "both lights get ready")
    // The gateway did not know the code: the first light put the contract as a stream (82 fragments, some of them lost once).
    testing.expect(t, gateway.streamed_puts >= 1, "the contract was put as a stream")
    testing.expect(t, gateway.dropped > 0, "the fake dropped packets on purpose")

    data: string = "from a"
    testing.expect(t, LightPost(a, 0, transmute([]u8)data))
    more: string = "from b"
    testing.expect(t, LightPost(b, 7, transmute([]u8)more))
    testing.expect(t, runUntil(gateway, both[:], proc(lights: []^Light) -> bool {
        return hasNote(lights[0], 7, "from b") && hasNote(lights[1], 0, "from a")
    }), "each light reads the note of the other")
    out: [64]u8
    length, ok := LightFetch(b, 0, out[:])
    testing.expect(t, ok && length > 0, "a note is handed out")

    // Bigger than one packet: the state comes as a stream of fragments.
    big: [400]u8
    for i in 0 ..< len(big) {
        big[i] = 'x'
    }
    for key in u32(10) ..< 14 {
        testing.expect(t, LightPost(a, key, big[:]))
    }
    testing.expect(t, runUntil(gateway, both[:], proc(lights: []^Light) -> bool {
        count: int
        for i in 0 ..< fn.ROOM_NOTES {
            note: ^fn.RoomNote = &lights[1].notes.notes[i]
            if note.used && note.length == 400 {
                count += 1
            }
        }
        return count == 4
    }), "four notes of 400 bytes arrive as a stream")
    testing.expect(t, gateway.streamed_answers > 0, "the fake sent a long answer as fragments")
    testing.expect_value(t, a.error, "")
    LightClose(a)
    LightClose(b)
}

@(test)
ASilentAndARefusingGatewayAreSkippedTest :: proc(t: ^testing.T) {
    gateway := new(FakeGateway)
    light := new(Light)
    defer free(gateway)
    defer free(light)
    if !fakeStart(gateway, SECOND_PORT, 1) {
        testing.fail_now(t, "the fake gateway could not bind")
    }
    defer net.close(gateway.socket)
    list: [3]Gateway = {
        {"127.0.0.1:3298", "00000000000000000000000000000000000000000000000000000000000000ff"},
        {"127.0.0.1:3294", string(gateway.public_hex[:])},
        {"127.0.0.1:3294", string(gateway.public_hex[:])},
    }
    // The first gateway never answers, the second refuses once (the ack says Err) and then takes us. Two tries each.
    options: LightOptions = {gateways = list[:], poll_ms = 100, give_up_ms = 400}
    testing.expect(t, LightOpen(light, "another room", options))
    seen_silence: bool
    start: time.Tick = time.tick_now()
    for nowMs(start) < 20_000 && !LightReady(light) {
        fakePump(gateway)
        LightUpdate(light, nowMs(start))
        if light.error == NO_ANSWER {
            seen_silence = true
        }
        time.sleep(2 * time.Millisecond)
    }
    testing.expect(t, seen_silence, "silence is reported with the text about the version")
    testing.expect(t, LightReady(light), "the light gets ready at the working gateway")
    testing.expect_value(t, light.error, "")
    LightClose(light)
}

@(test)
LiveGatewaysKeepANoteTest :: proc(t: ^testing.T) {
    if os.get_env("FREENET_LIVE", context.temp_allocator) != "1" {
        fmt.println("SKIPPED: a live test against the public gateways, set FREENET_LIVE=1")
        return
    }
    random: [6]u8
    crypto.rand_bytes(random[:])
    name: string = fmt.tprintf("odin-light-live-%02x%02x%02x%02x%02x%02x", random[0], random[1], random[2], random[3], random[4], random[5])
    first := new(Light)
    second := new(Light)
    defer free(first)
    defer free(second)
    // One connection at a time: the first leaves its note and goes, the second reads it from the network.
    start: time.Tick = time.tick_now()
    testing.expect(t, LightOpen(first, name, {poll_ms = 1000}))
    for nowMs(start) < 60_000 && !LightReady(first) {
        LightUpdate(first, nowMs(start))
        time.sleep(5 * time.Millisecond)
    }
    if !LightReady(first) {
        fmt.println("live: the first light did not get ready:", first.error)
    }
    testing.expect(t, LightReady(first), "the first light gets ready")
    text: string = "a note through the real gateway"
    testing.expect(t, LightPost(first, 5, transmute([]u8)text))
    for _ in 0 ..< 200 {                    // give the update time to leave and be confirmed
        LightUpdate(first, nowMs(start))
        time.sleep(5 * time.Millisecond)
    }
    LightClose(first)
    time.sleep(3 * time.Second)
    testing.expect(t, LightOpen(second, name, {poll_ms = 1000}))
    for nowMs(start) < 120_000 && !hasNote(second, 5, text) {
        LightUpdate(second, nowMs(start))
        time.sleep(5 * time.Millisecond)
    }
    if !hasNote(second, 5, text) {
        fmt.println("live: the second light did not read the note:", second.error)
    }
    testing.expect(t, hasNote(second, 5, text), "the second light reads the note back")
    LightClose(second)
}
