#+build !js
package freenet

// A room on a local Freenet node: small notes by key, shared by everybody who knows the room's name, as a `p2p.Rendezvous` (the
// meeting place of peer_to_peer: a host leaves its invite, guests leave their replies, both read the notes of the others).
//
//     room := new(Room)                                  // about 270 kB: on the heap
//     if RoomOpen(room, "a long secret room name") {
//         p2p.LinkRendezvousUpdate(link, RoomProvider(room), &state, "name", now_ms)
//         RoomUpdate(room)                               // every frame: reads what the node says
//     }
//
// The room is one contract per name (the name's hash is the contract's parameter, so the node does not see the name), the Wasm is
// `room_contract.wasm`. Every member puts the contract (a put of an existing one merges) and subscribes; a note is an update with
// one note, the node merges it into the state and tells the other members. The cache here is merged by the same rule as the contract:
// the higher stamp of a key wins. Stamps are the writer's wall clock in milliseconds, so notes older than ROOM_NOTE_AGE_MS are not
// handed out (a host that left): the clocks of the members must agree to within that.

import "core:fmt"
import "core:time"

import p2p "../peer_to_peer"
import blake3 "../openid_connect/blake3_hash"
import st "../spacetimedb"

ROOM_NOTES :: 32
ROOM_NOTE_MAX :: 512
ROOM_NOTE_AGE_MS :: 30_000
ROOM_RECEIVE :: 64 * 1024
ROOM_SEND :: 128 * 1024                 // the put carries the whole contract

RoomNote :: struct {
    used: bool,
    key: u32,
    stamp: u64,
    length: int,
    data: [ROOM_NOTE_MAX]u8,
}

Room :: struct {
    socket: st.WebSocket,
    key: ContractKey,
    parameters: [HASH_SIZE]u8,
    notes: [ROOM_NOTES]RoomNote,
    subscribed: bool,
    put_done: bool,
    error: string,                      // the last thing the node refused or that went wrong, "" when nothing
    receive: [ROOM_RECEIVE]u8,
    message: [ROOM_RECEIVE]u8,
    send: [ROOM_SEND]u8,
}

// The parameter of a room's contract: a hash of its name.
RoomParameters :: proc(name: string) -> (parameters: [HASH_SIZE]u8) {
    hasher: blake3.Blake3Hasher
    blake3.Blake3Init(&hasher)
    prefix: string = "freenet-room-v1:"
    blake3.Blake3Update(&hasher, transmute([]u8)prefix)
    blake3.Blake3Update(&hasher, transmute([]u8)name)
    blake3.Blake3Final(&hasher, parameters[:])
    return
}

// Connects to the node at `endpoint` (the node's own default is 127.0.0.1:7509) and puts and subscribes the room's contract.
// A node on another computer is the same call with its address (`secure` for TLS behind a proxy); the node itself only answers sources that it trusts (its own network, or the ones the
// operator allowed). `token` is the credential of a hosted node, sent as `Authorization: Bearer <token>` ("": none, what a node of your own wants).
// False when the node does not answer; `room.error` says why (a refused token has its own text, see `RoomCloseReason`).
RoomOpen :: proc(room: ^Room, name: string, endpoint: st.Endpoint = {host = "127.0.0.1", port = 7509}, token: string = "") -> bool {
    assert(len(name) > 0)
    room^ = {}
    contract, ok := ContractFileParse(ROOM_CONTRACT)
    assert(ok)
    room.parameters = RoomParameters(name)
    room.key = ContractKeyOf(contract.code_hash, room.parameters[:])
    bearer: string
    headers: []st.HttpHeader
    if token != "" {
        bearer = fmt.tprintf("Bearer %s", token)
        headers = {{"Authorization", bearer}}
    }
    if !st.WebSocketOpen(&room.socket, endpoint, "/v1/contract/command?encodingProtocol=native", nil, headers, room.receive[:], room.message[:]) {
        room.error = room.socket.error
        return false
    }
    empty: [2]u8                            // count 0
    request: []u8 = RequestPut(room.send[:], contract, room.parameters[:], empty[:], true)
    if request == nil || !st.WebSocketSend(&room.socket, .BINARY, request) {
        room.error = "the put did not go out"
        return false
    }
    return true
}

// What a close code of the node says (the node uses the private range 4000..4999 for a credential that it does not take).
RoomCloseReason :: proc(code: u16) -> string {
    switch code {
    case 4401: return "the node does not take the token (it is stale, or the node is full): ask it for a new one"
    case 4403: return "the token is not usable at this node"
    case 4503: return "the node cannot check tokens just now: try again later"
    }
    return "the node closed the connection"
}

RoomClose :: proc(room: ^Room) {
    if room.socket.open {
        request: []u8 = RequestClose(room.send[:])
        st.WebSocketSend(&room.socket, .BINARY, request)
        st.WebSocketClose(&room.socket)
    }
}

RoomIsOpen :: proc(room: ^Room) -> bool {
    return room.socket.open
}

// True once the node accepted the subscription: notes of the others come in from then on.
RoomReady :: proc(room: ^Room) -> bool {
    return room.socket.open && room.subscribed
}

// Reads what the node has said since the last call (never waits).
RoomUpdate :: proc(room: ^Room) {
    for {
        event, payload := st.WebSocketPoll(&room.socket)
        #partial switch event {
        case .BINARY:
            roomHandle(room, ResponseParse(payload))
        case .NONE:
            return
        case .CLOSED, .ERROR:
            room.error = RoomCloseReason(room.socket.close_code)
            return
        case:
        }
    }
}

@(private)
roomHandle :: proc(room: ^Room, response: Response) {
    switch response.kind {
    case .FAILED:
        room.error = response.message
    case .PUT:
        room.put_done = true
        request: []u8 = RequestSubscribe(room.send[:], room.key)
        st.WebSocketSend(&room.socket, .BINARY, request)
    case .SUBSCRIBED:
        room.subscribed = response.flag
    case .NOTIFICATION, .GET:
        roomMerge(room, response.state)
    case .NOT_FOUND, .OK, .UPDATED, .UNSUBSCRIBED, .INVALID:
    }
}

// Merges an encoded state (count u16, then per note key u32, stamp u64, length u16, bytes: the layout of the contract) into the cache.
@(private)
roomMerge :: proc(room: ^Room, state: []u8) {
    if len(state) < 2 {
        return
    }
    count: int = int(state[0]) | int(state[1]) << 8
    at: int = 2
    for _ in 0 ..< count {
        if at + 14 > len(state) {
            return
        }
        key: u32 = u32(state[at]) | u32(state[at + 1]) << 8 | u32(state[at + 2]) << 16 | u32(state[at + 3]) << 24
        stamp: u64
        for i in 0 ..< 8 {
            stamp |= u64(state[at + 4 + i]) << uint(8 * i)
        }
        length: int = int(state[at + 12]) | int(state[at + 13]) << 8
        at += 14
        if length > ROOM_NOTE_MAX || at + length > len(state) {
            return
        }
        roomPut(room, key, stamp, state[at:at + length])
        at += length
    }
}

// The rule of the contract: per key the higher stamp wins, equal stamps the larger bytes. Full cache: the oldest note makes room.
@(private)
roomPut :: proc(room: ^Room, key: u32, stamp: u64, data: []u8) {
    free_slot: int = -1
    oldest: int = 0
    for i in 0 ..< ROOM_NOTES {
        note: ^RoomNote = &room.notes[i]
        if !note.used {
            if free_slot < 0 {
                free_slot = i
            }
            continue
        }
        if note.key == key {
            if stamp < note.stamp {
                return
            }
            free_slot = i
            break
        }
        if note.stamp < room.notes[oldest].stamp || !room.notes[oldest].used {
            oldest = i
        }
    }
    if free_slot < 0 {
        free_slot = oldest
    }
    note: ^RoomNote = &room.notes[free_slot]
    note.used = true
    note.key = key
    note.stamp = stamp
    note.length = len(data)
    copy(note.data[:], data)
}

@(private)
roomWallMs :: proc() -> u64 {
    return u64(time.to_unix_nanoseconds(time.now()) / 1_000_000)
}

// Leaves the note `key` (the latest of that key replaces the others) for everybody in the room.
RoomPost :: proc(room: ^Room, key: u32, data: []u8) -> bool {
    if !room.socket.open || len(data) > ROOM_NOTE_MAX {
        return false
    }
    stamp: u64 = roomWallMs()
    roomPut(room, key, stamp, data)
    state: [14 + ROOM_NOTE_MAX + 2]u8
    state[0] = 1
    for i in 0 ..< 4 {
        state[2 + i] = u8(key >> uint(8 * i))
    }
    for i in 0 ..< 8 {
        state[6 + i] = u8(stamp >> uint(8 * i))
    }
    state[14] = u8(len(data))
    state[15] = u8(len(data) >> 8)
    copy(state[16:], data)
    request: []u8 = RequestUpdate(room.send[:], room.key, state[:16 + len(data)])
    return request != nil && st.WebSocketSend(&room.socket, .BINARY, request)
}

// The room as the meeting place of a Link. One provider serves the one room the Room was opened with.
RoomProvider :: proc(room: ^Room) -> p2p.Rendezvous {
    return {user = room, post = roomProviderPost, fetch = roomProviderFetch}
}

@(private)
roomProviderPost :: proc(user: rawptr, room_name: string, key: u32, data: []u8) -> bool {
    return RoomPost(cast(^Room)user, key, data)
}

@(private)
roomProviderFetch :: proc(user: rawptr, room_name: string, index: int, out: []u8) -> (length: int, ok: bool) {
    room: ^Room = cast(^Room)user
    now: u64 = roomWallMs()
    seen: int
    for i in 0 ..< ROOM_NOTES {
        note: ^RoomNote = &room.notes[i]
        if !note.used || now > note.stamp + ROOM_NOTE_AGE_MS || len(out) < note.length {
            continue
        }
        if seen == index {
            copy(out, note.data[:note.length])
            return note.length, true
        }
        seen += 1
    }
    return 0, false
}
