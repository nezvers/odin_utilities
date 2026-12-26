#+build !js
package relay

// The rooms and the forwarding of a relay (peer_to_peer/RELAY.md, steps 1 to 3 and the room rules of 1.2), with no transport and no HTTP: whatever carries the connections (a
// Link per peer, a WebSocket, a WebRTC channel) calls `RelayConnected`, `RelayReceive` and `RelayDisconnected`, whatever offers the HTTP API calls `RelayCreateRoom`,
// `RelayJoin`, `RelayAuthorize` and `RelayClaim`. The relay answers through two callbacks: `send` and `kick`.
//
// The model is PurrRelay's: a room has a host and guests; the first message of a connection is the authentication (room name and a secret); the host's secret makes the host, the
// guests' secret makes a guest. Guests talk to the host only, the host talks to one guest at a time. The relay looks at no payload.
//
// Rules (from PurrRelay's lifecycle tests, `PurrLay.Tests`):
//  - a room name that has admitted players cannot be created again; an empty one can, and its waiting guests are put out;
//  - a guest that arrives while the room has no host is held, not authenticated, until a host arrives; such a guest does not keep a room alive;
//  - a host that arrives with the host secret while another host connection exists replaces it (its guests are put out, they join again);
//  - a room that has had no admitted player for `empty_timeout_ms` is removed;
//  - a host that goes takes its room's guests with it (they see the host lost); the room stays for `empty_timeout_ms` when it had guests, so one of them can claim it;
//  - a claim (host migration) makes new secrets and the next generation. It takes the host's secret, a one time authorization from the host (60 s), or, when the host is gone,
//    the guests' secret; an expected generation guards against two claims that race;
//  - a draining relay makes no new rooms, a retired one takes no new connection.
//
// Fixed capacities (MAX_CONNECTIONS, MAX_ROOMS: `-define:RELAY_CONNECTIONS=n`, `RELAY_ROOMS=n`), no allocation after `RelayInit`; a full table refuses. One thread owns a Relay (or the
// caller locks): there is no lock inside. Not done: rate limits, per connection output queues (the transport's job), WebRTC and WebSocket framing, the directory of several relays.

import "core:crypto"

MAX_CONNECTIONS :: #config(RELAY_CONNECTIONS, 1024)
MAX_ROOMS :: #config(RELAY_ROOMS, 256)
NAME_MAX :: 64
SECRET_LENGTH :: 32                           // hex characters of 16 random bytes
EMPTY_TIMEOUT_MS :: 300_000
AUTHORIZATION_MS :: 60_000
MAX_GUESTS :: #config(RELAY_GUESTS, 64)       // admitted and waiting guests of one room

// The first byte of the first message of a connection: AUTH, [name length u8][name][secret]
AUTH :: u8(0xA0)

// Relay to a connection
Server :: enum u8 {
    CLIENT_CONNECTED,                         // to the host: [guest id u32]
    CLIENT_DISCONNECTED,                      // to the host: [guest id u32]
    CLIENT_DATA,                              // to the host: [guest id u32][data]
    AUTHENTICATED,
    AUTHENTICATION_FAILED,
}

// Host to relay
Host :: enum u8 {
    KEEPALIVE,
    SEND_ONE,                                 // [guest id u32][data]
    KICK,                                     // [guest id u32]
}

Fault :: enum u8 {
    NONE,
    DRAINING,
    RETIRED,
    BAD_NAME,
    EXISTS,                                   // the room has admitted players
    FULL,
    NOT_FOUND,
    INVALID_SECRET,
    HOST_CONNECTED,                           // a claim by the guests' secret while a host is there
    GENERATION_MISMATCH,
}

Secret :: [SECRET_LENGTH]u8

Connection :: struct {
    id:       u32,                            // the slot and a serial number: an id that was used before is never taken for a new connection
    used:     bool,
    room:     int,                            // -1: not authenticated
    is_host:  bool,
    waiting:  bool,                           // a guest held until a host arrives
}

Room :: struct {
    used:         bool,
    name:         [NAME_MAX]u8,
    name_length:  int,
    host_secret:  Secret,
    client_secret: Secret,
    host:         u32,                        // connection id of the host, 0: none
    guests:       int,                        // admitted guests
    waiting:      int,
    empty_since:  i64,                        // when the last admitted player went (or the room was made); -1: has players
    generation:   int,
    token:        Secret,                     // the one time authorization of a handoff
    token_until:  i64,
    token_player: u32,                        // 0: any
    has_token:    bool,
}

Stats :: struct {
    rooms:      int,
    players:    int,                          // admitted, hosts included
    connections: int,
    joins:      int,
    received:   u64,                          // bytes from connections
    relayed:    u64,                          // bytes handed on
    failures:   u64,                          // authentications that failed (wrong secret, no room, bad frame)
    room_full:  u64,                          // guests refused because the room had MAX_GUESTS
    refused:    u64,                          // connections the transport refused (banned address, no slot)
    rate_limited: u64,                        // connections the transport closed for sending too much
}

Relay :: struct {
    connections: [MAX_CONNECTIONS]Connection,
    rooms:       [MAX_ROOMS]Room,
    serial:      u32,
    draining:    bool,
    retired:     bool,
    empty_timeout_ms: i64,
    joins:       int,
    received:    u64,
    relayed:     u64,
    failures:    u64,
    room_full:   u64,
    refused:     u64,                         // set by the transport
    rate_limited: u64,                        // set by the transport
    user:        rawptr,
    send:        proc(user: rawptr, connection: u32, data: []byte),
    kick:        proc(user: rawptr, connection: u32),
}

RelayInit :: proc(relay: ^Relay, user: rawptr, send: proc(user: rawptr, connection: u32, data: []byte), kick: proc(user: rawptr, connection: u32)) {
    relay^ = {user = user, send = send, kick = kick, empty_timeout_ms = EMPTY_TIMEOUT_MS}
    for &connection in relay.connections { connection.room = -1 }
}

// ---- the operator

// No new rooms; what runs goes on
RelayDrain :: proc(relay: ^Relay) { relay.draining = true }

// Nothing new at all. Only when the relay holds nothing (`RelayEmpty`) is it safe to stop.
RelayRetire :: proc(relay: ^Relay) -> bool {
    if !RelayEmpty(relay) { return false }
    relay.retired = true
    return true
}

RelayEmpty :: proc(relay: ^Relay) -> bool {
    for &room in relay.rooms { if room.used { return false } }
    for &connection in relay.connections { if connection.used { return false } }
    return true
}

RelayStats :: proc(relay: ^Relay) -> (stats: Stats) {
    for &room in relay.rooms {
        if !room.used { continue }
        stats.rooms += 1
        stats.players += room.guests + (1 if room.host != 0 else 0)
    }
    for &connection in relay.connections { if connection.used { stats.connections += 1 } }
    stats.joins, stats.received, stats.relayed = relay.joins, relay.received, relay.relayed
    stats.failures, stats.room_full, stats.refused, stats.rate_limited = relay.failures, relay.room_full, relay.refused, relay.rate_limited
    return
}

// ---- the HTTP side: rooms and handoffs

// Makes a room and returns the secret of its host. A name that has admitted players is refused; an empty one is made again (its waiting guests are put out).
RelayCreateRoom :: proc(relay: ^Relay, name: string, now_ms: i64) -> (host_secret: Secret, fault: Fault) {
    if relay.retired { return {}, .RETIRED }
    if relay.draining { return {}, .DRAINING }
    if len(name) == 0 || len(name) > NAME_MAX { return {}, .BAD_NAME }
    index: int = room_find(relay, name)
    if index >= 0 {
        room: ^Room = &relay.rooms[index]
        if room.host != 0 || room.guests > 0 { return {}, .EXISTS }
        room_remove(relay, index)
    }
    index = -1
    for &room, i in relay.rooms {
        if !room.used { index = i; break }
    }
    if index < 0 { return {}, .FULL }
    room: ^Room = &relay.rooms[index]
    room^ = {used = true, empty_since = now_ms}
    room.name_length = copy(room.name[:], name)
    new_secret(&room.host_secret)
    new_secret(&room.client_secret)
    return room.host_secret, .NONE
}

// What a guest needs to connect: the guests' secret of the room
RelayJoin :: proc(relay: ^Relay, name: string) -> (client_secret: Secret, fault: Fault) {
    if relay.retired { return {}, .RETIRED }
    index: int = room_find(relay, name)
    if index < 0 { return {}, .NOT_FOUND }
    return relay.rooms[index].client_secret, .NONE
}

// The host lets one player (0: any) take the room over once within a minute
RelayAuthorize :: proc(relay: ^Relay, name: string, host_secret: Secret, player: u32, now_ms: i64) -> (token: Secret, generation: int, fault: Fault) {
    index: int = room_find(relay, name)
    if index < 0 { return {}, 0, .NOT_FOUND }
    room: ^Room = &relay.rooms[index]
    if !equal(room.host_secret, host_secret) { return {}, room.generation, .INVALID_SECRET }
    new_secret(&room.token)
    room.has_token, room.token_until, room.token_player = true, now_ms + AUTHORIZATION_MS, player
    return room.token, room.generation, .NONE
}

// A handoff: new secrets, the next generation. `expected` < 0: any generation. The old host connection goes; the guests stay and wait for the new host.
RelayClaim :: proc(relay: ^Relay, name: string, secret: Secret, player: u32, expected: int, now_ms: i64) -> (host_secret: Secret, client_secret: Secret, generation: int, fault: Fault) {
    index: int = room_find(relay, name)
    if index < 0 { return {}, {}, 0, .NOT_FOUND }
    room: ^Room = &relay.rooms[index]
    by_host: bool = equal(room.host_secret, secret)
    by_token: bool = room.has_token && equal(room.token, secret) && now_ms < room.token_until && (room.token_player == 0 || room.token_player == player)
    by_guest: bool = equal(room.client_secret, secret)
    if !by_host && !by_token && !by_guest { return {}, {}, room.generation, .INVALID_SECRET }
    // the guests' secret is given to everybody who joins: alone it takes a room whose host is gone
    if !by_host && !by_token && room.host != 0 { return {}, {}, room.generation, .HOST_CONNECTED }
    if expected >= 0 && room.generation != expected { return {}, {}, room.generation, .GENERATION_MISMATCH }
    new_secret(&room.host_secret)
    new_secret(&room.client_secret)
    room.generation += 1
    room.has_token = false
    old_host: u32 = room.host
    if old_host != 0 {
        connection: ^Connection = connection_get(relay, old_host)
        room.host = 0
        if connection != nil { connection.room, connection.is_host = -1, false }
        relay.kick(relay.user, old_host)
    }
    // the guests that stay wait for the next host (they were told nothing of the old one going: the host that comes announces them)
    for &c in relay.connections {
        if c.used && c.room == index && !c.is_host && !c.waiting {
            c.waiting = true
            room.guests -= 1
            room.waiting += 1
        }
    }
    room_check_empty(relay, index, now_ms)
    return room.host_secret, room.client_secret, room.generation, .NONE
}

// ---- the transport side

// A new connection of any transport. 0: refused (retired or full).
RelayConnected :: proc(relay: ^Relay) -> u32 {
    if relay.retired { return 0 }
    for &connection, i in relay.connections {
        if connection.used { continue }
        relay.serial += 1
        connection = {used = true, room = -1, id = u32(i) | (relay.serial & 0xFFFF) << 16}
        if connection.id == 0 { connection.id = u32(i) | 1 << 16 }
        return connection.id
    }
    return 0
}

RelayDisconnected :: proc(relay: ^Relay, id: u32, now_ms: i64) {
    connection: ^Connection = connection_get(relay, id)
    if connection == nil { return }
    room_index: int = connection.room
    was_host: bool = connection.is_host
    was_waiting: bool = connection.waiting
    connection^ = {room = -1}
    if room_index < 0 || !relay.rooms[room_index].used { return }
    room: ^Room = &relay.rooms[room_index]
    if was_host {
        host_lost(relay, room_index, now_ms, false)
        return
    }
    if was_waiting {
        room.waiting -= 1
    } else {
        room.guests -= 1
        if room.host != 0 { announce(relay, room.host, .CLIENT_DISCONNECTED, id, nil) }
    }
    room_check_empty(relay, room_index, now_ms)
}

// The host of a room is gone: its guests go too (they see the host lost). The room stays for a claim when it had any, or when `keep` (a host that is replaced).
@(private)
host_lost :: proc(relay: ^Relay, room_index: int, now_ms: i64, keep: bool) {
    room: ^Room = &relay.rooms[room_index]
    room.host = 0
    had: int = room.guests + room.waiting
    for &c in relay.connections {
        if c.used && c.room == room_index && !c.is_host {
            other: u32 = c.id
            c = {room = -1}
            relay.kick(relay.user, other)
        }
    }
    room.guests, room.waiting = 0, 0
    if had == 0 && !keep {
        room_remove(relay, room_index)
        return
    }
    room.empty_since = now_ms
}

// A message of a connection (the whole message: the transport frames it)
RelayReceive :: proc(relay: ^Relay, id: u32, data: []u8, now_ms: i64) {
    connection: ^Connection = connection_get(relay, id)
    if connection == nil || len(data) == 0 { return }
    relay.received += u64(len(data))
    if connection.room < 0 {
        authenticate(relay, connection, data, now_ms)
        return
    }
    if connection.waiting { return }
    room: ^Room = &relay.rooms[connection.room]
    if connection.is_host {
        switch Host(data[0]) {
        case .KEEPALIVE:
        case .SEND_ONE:
            if len(data) < 5 { return }
            target: ^Connection = connection_get(relay, get_u32(data[1:]))
            if target == nil || target.room != connection.room || target.is_host || target.waiting { return }
            relay.send(relay.user, target.id, data[5:])
            relay.relayed += u64(len(data) - 5)
        case .KICK:
            if len(data) < 5 { return }
            target: ^Connection = connection_get(relay, get_u32(data[1:]))
            if target == nil || target.room != connection.room || target.is_host { return }
            kicked: u32 = target.id
            RelayDisconnected(relay, kicked, now_ms)
            relay.kick(relay.user, kicked)
        }
        return
    }
    if room.host == 0 { return }
    announce(relay, room.host, .CLIENT_DATA, id, data)
    relay.relayed += u64(len(data))
}

// ---- the work

@(private)
authenticate :: proc(relay: ^Relay, connection: ^Connection, data: []u8, now_ms: i64) {
    fail :: proc(relay: ^Relay, id: u32) {
        relay.failures += 1
        relay.send(relay.user, id, {u8(Server.AUTHENTICATION_FAILED)})
        relay.kick(relay.user, id)
    }
    if data[0] != AUTH || len(data) < 2 { fail(relay, connection.id); return }
    name_length: int = int(data[1])
    if name_length == 0 || len(data) != 2 + name_length + SECRET_LENGTH { fail(relay, connection.id); return }
    name: string = string(data[2:2 + name_length])
    secret: Secret
    copy(secret[:], data[2 + name_length:])
    index: int = room_find(relay, name)
    if index < 0 { fail(relay, connection.id); return }
    room: ^Room = &relay.rooms[index]
    id: u32 = connection.id
    if equal(room.client_secret, secret) {
        if room.guests + room.waiting >= MAX_GUESTS {
            relay.room_full += 1
            relay.send(relay.user, id, {u8(Server.AUTHENTICATION_FAILED)})
            relay.kick(relay.user, id)
            return
        }
        connection.room = index
        relay.joins += 1
        if room.host == 0 {
            connection.waiting = true
            room.waiting += 1
            return                                // held: not told anything until a host is there
        }
        room.guests += 1
        room.empty_since = -1
        relay.send(relay.user, id, {u8(Server.AUTHENTICATED)})
        announce(relay, room.host, .CLIENT_CONNECTED, id, nil)
        return
    }
    if equal(room.host_secret, secret) {
        if room.host != 0 {
            // the host is back on a new connection: the old one goes, with the guests of it
            old: u32 = room.host
            oc: ^Connection = connection_get(relay, old)
            if oc != nil { oc^ = {room = -1} }
            host_lost(relay, index, now_ms, true)
            relay.kick(relay.user, old)
        }
        connection.room, connection.is_host = index, true
        room.host = id
        room.empty_since = -1
        relay.joins += 1
        relay.send(relay.user, id, {u8(Server.AUTHENTICATED)})
        // the guests that waited are admitted now
        for &c in relay.connections {
            if !c.used || c.room != index || !c.waiting { continue }
            c.waiting = false
            room.waiting -= 1
            room.guests += 1
            relay.send(relay.user, c.id, {u8(Server.AUTHENTICATED)})
            announce(relay, id, .CLIENT_CONNECTED, c.id, nil)
        }
        return
    }
    fail(relay, id)
}

// A message to the host: [kind][guest id u32][data]
@(private)
announce :: proc(relay: ^Relay, host: u32, kind: Server, guest: u32, data: []u8) {
    message: [1 + 4 + 1500]u8
    message[0] = u8(kind)
    put_u32(message[1:], guest)
    n: int = 5
    if kind == .CLIENT_DATA && len(data) > 0 {
        // the guest's message as it came (a transport that carries a delivery method byte keeps it as the first byte of data)
        n += copy(message[5:], data)
    }
    relay.send(relay.user, host, message[:n])
}

// A room with nobody admitted starts its timeout
@(private)
room_check_empty :: proc(relay: ^Relay, index: int, now_ms: i64) {
    room: ^Room = &relay.rooms[index]
    if room.host == 0 && room.guests == 0 { room.empty_since = now_ms }
}

// Call now and then (every 30 s is plenty): removes the rooms that have been empty for `empty_timeout_ms`, and the guests that waited in them
RelayUpdate :: proc(relay: ^Relay, now_ms: i64) {
    for &room, i in relay.rooms {
        if !room.used || room.empty_since < 0 || room.host != 0 || room.guests > 0 { continue }
        // a draining relay does not wait for a room nobody is in: it is what retiring needs
        if relay.draining || now_ms - room.empty_since >= relay.empty_timeout_ms { room_remove(relay, i) }
    }
}

// Takes a room out, with the guests that waited for its host
@(private)
room_remove :: proc(relay: ^Relay, index: int) {
    for &c in relay.connections {
        if c.used && c.room == index {
            id: u32 = c.id
            c.room, c.is_host, c.waiting = -1, false, false
            relay.kick(relay.user, id)
        }
    }
    relay.rooms[index] = {}
}

@(private)
room_find :: proc(relay: ^Relay, name: string) -> int {
    for &room, i in relay.rooms {
        if room.used && string(room.name[:room.name_length]) == name { return i }
    }
    return -1
}

@(private)
connection_get :: proc(relay: ^Relay, id: u32) -> ^Connection {
    if id == 0 { return nil }
    index: int = int(id & 0xFFFF)
    if index >= MAX_CONNECTIONS { return nil }
    connection: ^Connection = &relay.connections[index]
    if !connection.used || connection.id != id { return nil }
    return connection
}

@(private)
new_secret :: proc(secret: ^Secret) {
    random: [SECRET_LENGTH / 2]u8
    crypto.rand_bytes(random[:])
    digits: string = "0123456789abcdef"
    for b, i in random {
        secret[2 * i], secret[2 * i + 1] = digits[b >> 4], digits[b & 15]
    }
}

// Constant time
@(private)
equal :: proc(a: Secret, b: Secret) -> bool {
    difference: u8
    for i in 0 ..< SECRET_LENGTH { difference |= a[i] ~ b[i] }
    return difference == 0
}

@(private)
get_u32 :: proc(data: []u8) -> u32 {
    return u32(data[0]) | u32(data[1]) << 8 | u32(data[2]) << 16 | u32(data[3]) << 24
}

@(private)
put_u32 :: proc(out: []u8, value: u32) {
    out[0], out[1], out[2], out[3] = u8(value), u8(value >> 8), u8(value >> 16), u8(value >> 24)
}
