#+build !js
package local_node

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

import fn ".."
import p2p "../../peer_to_peer"
import st "../../spacetimedb"

ROOM_RECEIVE :: 64 * 1024
ROOM_SEND :: 128 * 1024                 // the put carries the whole contract

Room :: struct {
    socket: st.WebSocket,
    key: fn.ContractKey,
    parameters: [fn.HASH_SIZE]u8,
    notes: fn.RoomNotes,
    subscribed: bool,
    put_done: bool,
    error: string,                      // the last thing the node refused or that went wrong, "" when nothing
    receive: [ROOM_RECEIVE]u8,
    message: [ROOM_RECEIVE]u8,
    send: [ROOM_SEND]u8,
}

// Connects to the node at `endpoint` (the node's own default is 127.0.0.1:7509) and puts and subscribes the room's contract.
// A node on another computer is the same call with its address (`secure` for TLS behind a proxy); the node itself only answers sources that it trusts (its own network, or the ones the
// operator allowed). `token` is the credential of a hosted node, sent as `Authorization: Bearer <token>` ("": none, what a node of your own wants).
// False when the node does not answer; `room.error` says why (a refused token has its own text, see `RoomCloseReason`).
RoomOpen :: proc(room: ^Room, name: string, endpoint: st.Endpoint = {host = "127.0.0.1", port = 7509}, token: string = "") -> bool {
    assert(len(name) > 0)
    room^ = {}
    contract, ok := fn.ContractFileParse(fn.ROOM_CONTRACT)
    assert(ok)
    room.parameters = fn.RoomParameters(name)
    room.key = fn.ContractKeyOf(contract.code_hash, room.parameters[:])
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
    request: []u8 = fn.RequestPut(room.send[:], contract, room.parameters[:], empty[:], true)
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
        request: []u8 = fn.RequestClose(room.send[:])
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
            roomHandle(room, fn.ResponseParse(payload))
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
roomHandle :: proc(room: ^Room, response: fn.Response) {
    switch response.kind {
    case .FAILED:
        room.error = response.message
    case .PUT:
        room.put_done = true
        request: []u8 = fn.RequestSubscribe(room.send[:], room.key)
        st.WebSocketSend(&room.socket, .BINARY, request)
    case .SUBSCRIBED:
        room.subscribed = response.flag
    case .NOTIFICATION, .GET:
        fn.RoomNotesMerge(&room.notes, response.state)
    case .NOT_FOUND, .OK, .UPDATED, .UNSUBSCRIBED, .INVALID:
    }
}

// Leaves the note `key` (the latest of that key replaces the others) for everybody in the room.
RoomPost :: proc(room: ^Room, key: u32, data: []u8) -> bool {
    if !room.socket.open || len(data) > fn.ROOM_NOTE_MAX {
        return false
    }
    stamp: u64 = fn.RoomWallMs()
    fn.RoomNotesPut(&room.notes, key, stamp, data)
    state: [fn.ROOM_NOTE_STATE_MAX]u8
    request: []u8 = fn.RequestUpdate(room.send[:], room.key, fn.RoomNoteState(state[:], key, stamp, data))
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
    return fn.RoomNotesFetch(&(cast(^Room)user).notes, index, out)
}
