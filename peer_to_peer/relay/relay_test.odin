#+build !js
package relay

import "core:testing"

// A transport that writes down what the relay says
Log :: struct {
    sent:   [64]Sent,
    count:  int,
    kicked: [64]u32,
    kicks:  int,
}

Sent :: struct {
    to:   u32,
    data: [32]u8,
    size: int,
}

log_send :: proc(user: rawptr, connection: u32, data: []byte) {
    log: ^Log = cast(^Log)user
    if log.count >= len(log.sent) { return }
    entry: ^Sent = &log.sent[log.count]
    entry.to, entry.size = connection, min(len(data), len(entry.data))
    copy(entry.data[:], data[:entry.size])
    log.count += 1
}

log_kick :: proc(user: rawptr, connection: u32) {
    log: ^Log = cast(^Log)user
    if log.kicks < len(log.kicked) { log.kicked[log.kicks] = connection }
    log.kicks += 1
}

// Messages to `connection` with the first byte `kind`
count_to :: proc(log: ^Log, connection: u32, kind: Server) -> int {
    n: int
    for i in 0 ..< log.count {
        if log.sent[i].to == connection && log.sent[i].size > 0 && log.sent[i].data[0] == u8(kind) { n += 1 }
    }
    return n
}

was_kicked :: proc(log: ^Log, connection: u32) -> bool {
    for i in 0 ..< min(log.kicks, len(log.kicked)) { if log.kicked[i] == connection { return true } }
    return false
}

auth :: proc(relay: ^Relay, id: u32, name: string, secret: Secret, now: i64 = 0) {
    message: [2 + NAME_MAX + SECRET_LENGTH]u8
    message[0], message[1] = AUTH, u8(len(name))
    copy(message[2:], name)
    secret: Secret = secret
    copy(message[2 + len(name):], secret[:])
    RelayReceive(relay, id, message[:2 + len(name) + SECRET_LENGTH], now)
}

make_relay :: proc(log: ^Log) -> ^Relay {
    relay: ^Relay = new(Relay)
    RelayInit(relay, log, log_send, log_kick)
    return relay
}

@(test)
test_a_host_and_a_guest_talk_through_the_relay :: proc(t: ^testing.T) {
    log: Log
    relay: ^Relay = make_relay(&log)
    defer free(relay)
    host_secret, fault := RelayCreateRoom(relay, "room", 0)
    testing.expect_value(t, fault, Fault.NONE)
    guest_secret, _ := RelayJoin(relay, "room")

    host: u32 = RelayConnected(relay)
    guest: u32 = RelayConnected(relay)
    auth(relay, host, "room", host_secret)
    auth(relay, guest, "room", guest_secret)
    testing.expect_value(t, count_to(&log, host, .AUTHENTICATED), 1)
    testing.expect_value(t, count_to(&log, guest, .AUTHENTICATED), 1)
    testing.expect_value(t, count_to(&log, host, .CLIENT_CONNECTED), 1)

    RelayReceive(relay, guest, {7, 8, 9}, 0)
    last: Sent = log.sent[log.count - 1]
    testing.expect(t, last.to == host && last.data[0] == u8(Server.CLIENT_DATA) && last.data[5] == 7 && last.size == 8)

    message: [8]u8 = {u8(Host.SEND_ONE), u8(guest), u8(guest >> 8), u8(guest >> 16), u8(guest >> 24), 1, 2, 3}
    RelayReceive(relay, host, message[:], 0)
    last = log.sent[log.count - 1]
    testing.expect(t, last.to == guest && last.size == 3 && last.data[0] == 1)

    RelayDisconnected(relay, guest, 10)
    testing.expect_value(t, count_to(&log, host, .CLIENT_DISCONNECTED), 1)
    stats: Stats = RelayStats(relay)
    testing.expect_value(t, stats.rooms, 1)
    testing.expect_value(t, stats.players, 1)
}

@(test)
test_a_wrong_secret_or_a_short_frame_is_refused :: proc(t: ^testing.T) {
    log: Log
    relay: ^Relay = make_relay(&log)
    defer free(relay)
    RelayCreateRoom(relay, "room", 0)
    id: u32 = RelayConnected(relay)
    auth(relay, id, "room", Secret{})
    auth(relay, id, "nope", Secret{})
    RelayReceive(relay, id, {AUTH}, 0)
    RelayReceive(relay, id, {1, 2, 3}, 0)
    testing.expect_value(t, count_to(&log, id, .AUTHENTICATION_FAILED), 4)
    testing.expect_value(t, count_to(&log, id, .AUTHENTICATED), 0)
    RelayReceive(relay, 12345, {1}, 0)     // an id nobody has
}

@(test)
test_a_name_with_players_cannot_be_made_again_an_empty_one_can :: proc(t: ^testing.T) {
    log: Log
    relay: ^Relay = make_relay(&log)
    defer free(relay)
    host_secret, _ := RelayCreateRoom(relay, "room", 0)
    _, fault := RelayCreateRoom(relay, "room", 0)
    testing.expect_value(t, fault, Fault.NONE)    // nobody was admitted yet: made again
    host_secret, _ = RelayCreateRoom(relay, "room", 0)
    host: u32 = RelayConnected(relay)
    auth(relay, host, "room", host_secret)
    _, fault = RelayCreateRoom(relay, "room", 0)
    testing.expect_value(t, fault, Fault.EXISTS)
    _, fault = RelayCreateRoom(relay, "", 0)
    testing.expect_value(t, fault, Fault.BAD_NAME)
}

@(test)
test_a_guest_waits_for_the_host :: proc(t: ^testing.T) {
    log: Log
    relay: ^Relay = make_relay(&log)
    defer free(relay)
    host_secret, _ := RelayCreateRoom(relay, "room", 0)
    guest_secret, _ := RelayJoin(relay, "room")
    guest: u32 = RelayConnected(relay)
    auth(relay, guest, "room", guest_secret)
    testing.expect_value(t, count_to(&log, guest, .AUTHENTICATED), 0)
    testing.expect_value(t, RelayStats(relay).players, 0)

    host: u32 = RelayConnected(relay)
    auth(relay, host, "room", host_secret)
    testing.expect_value(t, count_to(&log, guest, .AUTHENTICATED), 1)
    testing.expect_value(t, count_to(&log, host, .CLIENT_CONNECTED), 1)

    // a waiting guest does not keep a room alive: make it again and it is put out
    log = {}
    RelayDisconnected(relay, host, 5)
    testing.expect(t, was_kicked(&log, guest))
}

@(test)
test_a_room_made_again_puts_out_the_guests_that_waited :: proc(t: ^testing.T) {
    log: Log
    relay: ^Relay = make_relay(&log)
    defer free(relay)
    RelayCreateRoom(relay, "room", 0)
    guest_secret, _ := RelayJoin(relay, "room")
    guest: u32 = RelayConnected(relay)
    auth(relay, guest, "room", guest_secret)
    _, fault := RelayCreateRoom(relay, "room", 1)
    testing.expect_value(t, fault, Fault.NONE)
    testing.expect(t, was_kicked(&log, guest))
}

@(test)
test_a_host_that_comes_back_replaces_the_old_connection :: proc(t: ^testing.T) {
    log: Log
    relay: ^Relay = make_relay(&log)
    defer free(relay)
    host_secret, _ := RelayCreateRoom(relay, "room", 0)
    guest_secret, _ := RelayJoin(relay, "room")
    first: u32 = RelayConnected(relay)
    auth(relay, first, "room", host_secret)
    guest: u32 = RelayConnected(relay)
    auth(relay, guest, "room", guest_secret)

    second: u32 = RelayConnected(relay)
    auth(relay, second, "room", host_secret, 5)
    testing.expect(t, was_kicked(&log, first))
    testing.expect(t, was_kicked(&log, guest))
    testing.expect_value(t, count_to(&log, second, .AUTHENTICATED), 1)

    // the old connection is gone: its messages mean nothing
    before: int = log.count
    RelayReceive(relay, first, {u8(Host.SEND_ONE), 0, 0, 0, 0, 1}, 6)
    testing.expect_value(t, log.count, before)
    testing.expect_value(t, RelayStats(relay).players, 1)
}

@(test)
test_a_replaced_host_without_guests_keeps_its_room :: proc(t: ^testing.T) {
    log: Log
    relay: ^Relay = make_relay(&log)
    defer free(relay)
    host_secret, _ := RelayCreateRoom(relay, "room", 0)
    first: u32 = RelayConnected(relay)
    auth(relay, first, "room", host_secret)
    second: u32 = RelayConnected(relay)
    auth(relay, second, "room", host_secret)
    testing.expect_value(t, count_to(&log, second, .AUTHENTICATED), 1)
}

@(test)
test_an_empty_room_is_removed_after_the_timeout :: proc(t: ^testing.T) {
    log: Log
    relay: ^Relay = make_relay(&log)
    defer free(relay)
    RelayCreateRoom(relay, "room", 1000)
    RelayUpdate(relay, 1000 + EMPTY_TIMEOUT_MS - 1)
    testing.expect_value(t, RelayStats(relay).rooms, 1)
    RelayUpdate(relay, 1000 + EMPTY_TIMEOUT_MS)
    testing.expect_value(t, RelayStats(relay).rooms, 0)
    testing.expect(t, RelayEmpty(relay))
}

@(test)
test_a_host_loss_keeps_the_room_for_a_claim :: proc(t: ^testing.T) {
    log: Log
    relay: ^Relay = make_relay(&log)
    defer free(relay)
    host_secret, _ := RelayCreateRoom(relay, "room", 0)
    guest_secret, _ := RelayJoin(relay, "room")
    host: u32 = RelayConnected(relay)
    guest: u32 = RelayConnected(relay)
    auth(relay, host, "room", host_secret)
    auth(relay, guest, "room", guest_secret)

    RelayDisconnected(relay, host, 100)
    testing.expect(t, was_kicked(&log, guest))
    testing.expect_value(t, RelayStats(relay).rooms, 1)

    // the guests' secret takes a room whose host is gone; a stale generation does not
    _, _, _, fault := RelayClaim(relay, "room", guest_secret, 0, 3, 200)
    testing.expect_value(t, fault, Fault.GENERATION_MISMATCH)
    new_host, new_guest, generation, fault2 := RelayClaim(relay, "room", guest_secret, 0, 0, 200)
    testing.expect_value(t, fault2, Fault.NONE)
    testing.expect_value(t, generation, 1)
    // the old secrets are dead, the new ones work
    _, _, _, fault = RelayClaim(relay, "room", guest_secret, 0, -1, 201)
    testing.expect_value(t, fault, Fault.INVALID_SECRET)
    next: u32 = RelayConnected(relay)
    auth(relay, next, "room", new_host, 300)
    testing.expect_value(t, count_to(&log, next, .AUTHENTICATED), 1)
    other: u32 = RelayConnected(relay)
    auth(relay, other, "room", new_guest, 300)
    testing.expect_value(t, count_to(&log, other, .AUTHENTICATED), 1)
}

@(test)
test_a_guest_secret_cannot_take_a_room_with_a_host :: proc(t: ^testing.T) {
    log: Log
    relay: ^Relay = make_relay(&log)
    defer free(relay)
    host_secret, _ := RelayCreateRoom(relay, "room", 0)
    guest_secret, _ := RelayJoin(relay, "room")
    host: u32 = RelayConnected(relay)
    auth(relay, host, "room", host_secret)
    _, _, _, fault := RelayClaim(relay, "room", guest_secret, 0, -1, 1)
    testing.expect_value(t, fault, Fault.HOST_CONNECTED)
}

@(test)
test_an_authorization_hands_the_room_over_once_within_a_minute :: proc(t: ^testing.T) {
    log: Log
    relay: ^Relay = make_relay(&log)
    defer free(relay)
    host_secret, _ := RelayCreateRoom(relay, "room", 0)
    guest_secret, _ := RelayJoin(relay, "room")
    host: u32 = RelayConnected(relay)
    guest: u32 = RelayConnected(relay)
    auth(relay, host, "room", host_secret)
    auth(relay, guest, "room", guest_secret)

    _, _, bad := RelayAuthorize(relay, "room", Secret{}, 0, 0)
    testing.expect_value(t, bad, Fault.INVALID_SECRET)
    token, generation, fault := RelayAuthorize(relay, "room", host_secret, 0, 1000)
    testing.expect_value(t, fault, Fault.NONE)

    _, _, _, late := RelayClaim(relay, "room", token, 0, generation, 1000 + AUTHORIZATION_MS)
    testing.expect_value(t, late, Fault.INVALID_SECRET)
    new_host, _, now_generation, ok := RelayClaim(relay, "room", token, 0, generation, 2000)
    testing.expect_value(t, ok, Fault.NONE)
    testing.expect_value(t, now_generation, generation + 1)
    testing.expect(t, was_kicked(&log, host))

    // the guest stayed and waits; it is admitted when the new host comes
    before: int = count_to(&log, guest, .AUTHENTICATED)
    next: u32 = RelayConnected(relay)
    auth(relay, next, "room", new_host, 3000)
    testing.expect_value(t, count_to(&log, guest, .AUTHENTICATED), before + 1)
    testing.expect_value(t, count_to(&log, next, .CLIENT_CONNECTED), 1)
    testing.expect(t, count_to(&log, next, .AUTHENTICATED) == 1)

    // the token is used up
    _, _, _, again := RelayClaim(relay, "room", token, 0, -1, 3001)
    testing.expect_value(t, again, Fault.INVALID_SECRET)
}

@(test)
test_a_draining_relay_makes_no_rooms_and_a_retired_one_takes_nobody :: proc(t: ^testing.T) {
    log: Log
    relay: ^Relay = make_relay(&log)
    defer free(relay)
    host_secret, _ := RelayCreateRoom(relay, "room", 0)
    host: u32 = RelayConnected(relay)
    auth(relay, host, "room", host_secret)
    RelayDrain(relay)
    _, fault := RelayCreateRoom(relay, "other", 0)
    testing.expect_value(t, fault, Fault.DRAINING)
    testing.expect(t, !RelayRetire(relay))          // still holds a room
    RelayDisconnected(relay, host, 1)
    RelayUpdate(relay, 2)                           // draining: the empty room goes at once
    testing.expect(t, RelayRetire(relay))
    testing.expect_value(t, RelayConnected(relay), u32(0))
}

@(test)
test_a_host_kicks_a_guest :: proc(t: ^testing.T) {
    log: Log
    relay: ^Relay = make_relay(&log)
    defer free(relay)
    host_secret, _ := RelayCreateRoom(relay, "room", 0)
    guest_secret, _ := RelayJoin(relay, "room")
    host: u32 = RelayConnected(relay)
    guest: u32 = RelayConnected(relay)
    auth(relay, host, "room", host_secret)
    auth(relay, guest, "room", guest_secret)
    message: [5]u8 = {u8(Host.KICK), u8(guest), u8(guest >> 8), u8(guest >> 16), u8(guest >> 24)}
    RelayReceive(relay, host, message[:], 0)
    testing.expect(t, was_kicked(&log, guest))
    testing.expect_value(t, RelayStats(relay).players, 1)
    // a guest cannot send to another guest or kick: its bytes only go to the host
    RelayReceive(relay, guest, {u8(Host.KICK), 1, 0, 0, 0}, 0)
}

@(test)
test_a_full_table_refuses :: proc(t: ^testing.T) {
    log: Log
    relay: ^Relay = make_relay(&log)
    defer free(relay)
    for i in 0 ..< MAX_ROOMS {
        name: [8]u8
        name[0], name[1] = 'r', u8('a' + i % 26)
        name[2], name[3] = u8('a' + i / 26 % 26), u8('a' + i / 676)
        _, fault := RelayCreateRoom(relay, string(name[:4]), 0)
        testing.expect_value(t, fault, Fault.NONE)
    }
    _, fault := RelayCreateRoom(relay, "one more", 0)
    testing.expect_value(t, fault, Fault.FULL)
}

@(test)
test_a_room_takes_at_most_max_guests :: proc(t: ^testing.T) {
    log: Log
    relay: ^Relay = make_relay(&log)
    defer free(relay)
    host_secret, _ := RelayCreateRoom(relay, "room", 0)
    guest_secret, _ := RelayJoin(relay, "room")
    host: u32 = RelayConnected(relay)
    auth(relay, host, "room", host_secret)
    last: u32
    for _ in 0 ..< MAX_GUESTS + 1 {
        last = RelayConnected(relay)
        auth(relay, last, "room", guest_secret)
    }
    testing.expect_value(t, count_to(&log, last, .AUTHENTICATED), 0)
    testing.expect(t, was_kicked(&log, last))
    stats: Stats = RelayStats(relay)
    testing.expect_value(t, stats.room_full, u64(1))
    testing.expect_value(t, stats.players, MAX_GUESTS + 1)
}
