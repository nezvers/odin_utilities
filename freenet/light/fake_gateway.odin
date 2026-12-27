#+build !js
package light

// A gateway of our own on loopback UDP, written from the same wire facts as the client (the other end of the session). It is a test double,
// kept in the package so that the tests of programs that use the light node (a private messaging program) can run against it without the internet. It keeps
// rooms (the merge of the room contract through freenet.RoomNotesMerge), answers Connect, Get, Put by hash (NeedCode until it has seen the
// code), Put as a stream and Update, sends big states as a stream of fragments and drops the first copy of some client packets, so
// retransmission is part of every run. Not for any use but tests: it has no limits worth the name and trusts every client.
//
// With `FakeGatewayBlobs` it also runs the blob contract (`chunk_contract`): one state per contract, the newest version (the first 8 bytes) wins,
// the whole state comes back for a Get (a stream of fragments paced over several pumps, the first one shorter above 64 kB as the public network
// does it). Any contract whose code hash is not the blob's stays a room.
//
// FakeGatewayStart opens it on a loopback port (0: one the system picks, see FakeGatewayAddress), `public_hex` is the key for `Gateway.key_hex`; FakeGatewayPump (every loop of the test) serves it.

import "core:crypto"
import "core:crypto/aes"
import "core:crypto/chacha20poly1305"
import "core:crypto/x25519"
import "core:fmt"
import "core:net"

import fn ".."

FakeSession :: struct {
    used: bool,
    endpoint: net.Endpoint,
    gateway_ctx: aes.Context_GCM,       // decrypts what the client sends (the key we gave it)
    client_ctx: aes.Context_GCM,        // encrypts what we send (the key the client gave us)
    counter: u64,
    next_id: u32,
    owed: [64]u32,
    owed_count: int,
    dropped: [32768]bool,
    seen: [32768]bool,
    put_active: bool,
    put_tx: [35]u8,
    put_total: int,
    put_got: int,
    put_stream: u32,
    transport_streams: u32,
    put_key: [64]u8,
    put_buffer: [LIGHT_SEND]u8,             // the stream of a put of a blob, put together
    put_seen: [FRAGMENTS + 2]bool,
    tx_buffer: [LIGHT_RECEIVE + 64]u8,      // an answer on its way (a blob state), sent a few fragments per pump
    tx_total: int,
    tx_next: int,
    tx_stream: u32,
    tx_named: bool,
}

FakeBlob :: struct {
    used: bool,
    id: [32]u8,
    length: int,
    data: [LIGHT_RECEIVE]u8,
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
    address: [24]u8,                 // "127.0.0.1:port" of the bound socket (FakeGatewayAddress)
    address_length: int,
    sessions: [32]FakeSession,
    rooms: [4]FakeRoom,
    blobs: [16]FakeBlob,
    blob_hash: [32]u8,
    blob_enabled: bool,
    code_known: bool,
    refuse_intros: int,
    dropped: int,
    streamed_puts: int,
    streamed_answers: int,
    intros: int,
}

// The code hash of the contracts that are blobs (bytes 8 to 40 of the contract file of `chunk_contract`).
FakeGatewayBlobs :: proc(gateway: ^FakeGateway, contract_file: []u8) {
    copy(gateway.blob_hash[:], contract_file[8:40])
    gateway.blob_enabled = true
}

fakeIsBlob :: proc(gateway: ^FakeGateway, key: []u8) -> bool {
    return gateway.blob_enabled && len(key) == 64 && string(key[32:64]) == string(gateway.blob_hash[:])
}

fakeBlob :: proc(gateway: ^FakeGateway, id: []u8, create: bool) -> ^FakeBlob {
    for i in 0 ..< len(gateway.blobs) {
        if gateway.blobs[i].used && string(gateway.blobs[i].id[:]) == string(id) {
            return &gateway.blobs[i]
        }
    }
    if create {
        for i in 0 ..< len(gateway.blobs) {
            if !gateway.blobs[i].used {
                gateway.blobs[i].used = true
                copy(gateway.blobs[i].id[:], id)
                return &gateway.blobs[i]
            }
        }
    }
    return nil
}

fakeVersion :: proc(state: []u8) -> u64 {
    value: u64
    for i in 0 ..< min(8, len(state)) {
        value |= u64(state[i]) << uint(8 * i)
    }
    return value if len(state) >= 8 else 0
}

// The contract of the blob: the newest version replaces the state, an equal or older one is dropped.
fakeBlobPut :: proc(blob: ^FakeBlob, state: []u8) {
    if len(state) <= len(blob.data) && (blob.length == 0 || fakeVersion(state) > fakeVersion(blob.data[:blob.length])) {
        copy(blob.data[:], state)
        blob.length = len(state)
    }
}

// Answers a Get of a blob: the state is copied into the session and goes out a few fragments per pump (a burst of a hundred would overflow
// the socket buffer of the client on loopback).
fakeBlobAnswer :: proc(gateway: ^FakeGateway, session: ^FakeSession, tx: []u8, id: []u8, blob: ^FakeBlob) {
    state: []u8 = blob.data[:blob.length]
    out: Out
    if len(state) >= 64_000 {
        // ResponseCodeHashStreaming: a stream the operation names, key, StoreResponse { state, no contract }
        OutInit(&out, session.tx_buffer[:])
        zeros: [64]u8
        outBytes(&out, zeros[:])
        outU8(&out, 1)
        outBlob(&out, state)
        outU8(&out, 0)
        session.transport_streams += 1
        session.tx_named = true
        session.tx_stream = STREAM_NAMED_BIT | (1000 + session.transport_streams)
    } else {
        OutInit(&out, session.tx_buffer[:])
        outU32(&out, 0)
        outU32(&out, NET_GET)
        outU32(&out, 5)
        outBytes(&out, tx)
        outBytes(&out, id)
        outBytes(&out, id)
        zeros: [32]u8
        outBytes(&out, zeros[:])
        outBlob(&out, state)
        outBlob(&out, zeros[:])
        outU64(&out, 4)
        session.transport_streams += 1
        session.tx_named = false
        session.tx_stream = session.transport_streams
        if out.length <= 1000 {
            fakeShort(gateway, session, OutResult(&out))
            return
        }
    }
    session.tx_total = out.length
    session.tx_next = 0
    gateway.streamed_answers += 1
}

// Sends the next fragments of the answer that is on its way.
fakePaceAnswer :: proc(gateway: ^FakeGateway, session: ^FakeSession) {
    if session.tx_total == 0 {
        return
    }
    first: int = 965 if session.tx_named else FRAGMENT
    for _ in 0 ..< 10 {
        if session.tx_next >= session.tx_total {
            session.tx_total = 0
            return
        }
        // fragment number n carries bytes from `from`; the first of a named stream is shorter
        from: int = session.tx_next
        length: int = min(first if from == 0 else FRAGMENT, session.tx_total - from)
        number: int = 1 if from == 0 else (from - first) / FRAGMENT + 2
        body: [FRAGMENT + 40]u8
        out: Out
        OutInit(&out, body[:])
        outU32(&out, session.tx_stream)
        outU64(&out, u64(session.tx_total))
        outU32(&out, u32(number))
        outBlob(&out, session.tx_buffer[from:from + length])
        outU8(&out, 0)
        fakeSend(gateway, session, PAYLOAD_STREAM_FRAGMENT, OutResult(&out), false)
        session.tx_next += length
    }
}

// Where the gateway listens: start it on port 0 and the system picks a free one, so test programs run side by side never clash on a fixed port.
FakeGatewayAddress :: proc(gateway: ^FakeGateway) -> string {
    return string(gateway.address[:gateway.address_length])
}

FakeGatewayStart :: proc(gateway: ^FakeGateway, port: int, refuse: int = 0) -> bool {
    socket, error := net.make_bound_udp_socket(net.IP4_Loopback, port)
    if error != nil {
        fmt.println("fake gateway: no socket", error)
        return false
    }
    net.set_blocking(socket, false)
    gateway.socket = socket
    bound, bound_error := net.bound_endpoint(socket)
    if bound_error != nil {
        net.close(socket)
        return false
    }
    gateway.address_length = len(fmt.bprintf(gateway.address[:], "127.0.0.1:%d", bound.port))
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
        if blob: ^FakeBlob = fakeBlob(gateway, id, false); blob != nil {
            fakeBlobAnswer(gateway, session, tx, id, blob)
            return
        }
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
                if fakeIsBlob(gateway, key) {
                    fakeBlob(gateway, key[:32], true)
                } else {
                    fakeRoom(gateway, key[:32], true)
                }
                fakeReply(gateway, session, NET_PUT, 1, tx, proc(out: ^Out, room: ^FakeRoom, id: []u8) {
                    outBytes(out, id)
                    outU64(out, 10)
                }, nil, key)
            }
        case 2:
            session.put_stream = inU32(&in_)
            key: []u8 = inBytes(&in_, 64)
            copy(session.put_key[:], key)
            if !fakeIsBlob(gateway, key) {
                fakeRoom(gateway, key[:32], true)
            }
            session.put_total = int(inU64(&in_))
            session.put_got = 0
            session.put_seen = {}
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

// The put of a blob is whole: its body is ContractContainer (version 0 twice, code, hash, parameters, key), related contracts, the state.
fakeBlobFromPut :: proc(gateway: ^FakeGateway, session: ^FakeSession) {
    in_: In = {data = session.put_buffer[:session.put_total]}
    _ = inU32(&in_)
    _ = inU32(&in_)
    _ = inBlob(&in_)
    _ = inBytes(&in_, 32)
    _ = inBlob(&in_)
    _ = inBytes(&in_, 64)
    _ = inU64(&in_)
    state: []u8 = inBlob(&in_)
    if in_.failed {
        return
    }
    if blob: ^FakeBlob = fakeBlob(gateway, session.put_key[:32], true); blob != nil {
        fakeBlobPut(blob, state)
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
        number: u32 = inU32(&in_)
        payload: []u8 = inBlob(&in_)
        if session.put_active && stream == session.put_stream && !in_.failed {
            at: int = int(number - 1) * FRAGMENT
            if number == 0 || at + len(payload) > len(session.put_buffer) {
                return
            }
            copy(session.put_buffer[at:], payload)
            session.put_got += len(payload)
            if session.put_got == session.put_total {
                session.put_active = false
                gateway.code_known = true
                if fakeIsBlob(gateway, session.put_key[:]) {
                    fakeBlobFromPut(gateway, session)
                }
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

FakeGatewayPump :: proc(gateway: ^FakeGateway) {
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
        if session.used {
            fakePaceAnswer(gateway, session)
        }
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
