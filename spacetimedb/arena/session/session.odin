#+build !js
package arena_session

// How the players of the arena get together: the generic session of `odin_utilities/spacetimedb/session` (host with a p2p invite, guest with a tunnel, codes, rooms) with the arena's module and
// database filled in. Everything else is the generic package under the same names, so the arena code reads as before:
//
//     host:   HostStart(host, {name = "Ada"})  ->  HostInvite(host) is the code to give out  ->  HostAcceptReply(host, reply code of a guest)
//     guest:  GuestJoin(guest, invite code, "Bob") -> the reply code to send back  ->  GuestConnected(guest) -> GuestEndpoint(guest) is where the game connects
//
// A game of your own uses `spacetimedb/session` directly (or its `Lobby`) with its own module and database name.

import "core:time"
import st "../.."
import base "../../session"
import tunnel "../../tunnel"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import wait_for "../../../timed_wait"
import p2p "../../../peer_to_peer"
import game_lib "../game"
import schema "../schema"
import "../field"

ARENA_DATABASE :: "arena"

SERVER_PORT :: base.SERVER_PORT
STAGE_GATHER_MS :: base.STAGE_GATHER_MS
STAGE_RELAY_MS :: base.STAGE_RELAY_MS
STAGE_FIND_MS :: base.STAGE_FIND_MS
ROOM_WORDS :: base.ROOM_WORDS

HostOptions :: base.HostOptions
GuestOptions :: base.GuestOptions
Stage :: base.Stage
Host :: base.Host
Guest :: base.Guest
CodeKind :: base.CodeKind

HostElapsedMs :: base.HostElapsedMs
HostRoom :: base.HostRoom
HostInvite :: base.HostInvite
HostAcceptReply :: base.HostAcceptReply
HostNotice :: base.HostNotice
HostGuests :: base.HostGuests
HostConnectedGuests :: base.HostConnectedGuests
HostUpdate :: base.HostUpdate
HostStop :: base.HostStop
GuestNotice :: base.GuestNotice
GuestJoin :: base.GuestJoin
GuestBegin :: base.GuestBegin
GuestBeginRoom :: base.GuestBeginRoom
GuestElapsedMs :: base.GuestElapsedMs
GuestReply :: base.GuestReply
GuestUpdate :: base.GuestUpdate
GuestConnected :: base.GuestConnected
GuestStartTunnel :: base.GuestStartTunnel
GuestEndpoint :: base.GuestEndpoint
GuestStop :: base.GuestStop
SetIdle :: base.SetIdle
ClearIdle :: base.ClearIdle
CodeInspect :: base.CodeInspect
RoomLooksLike :: base.RoomLooksLike

// The arena's database and module are the defaults of a host
@(private)
arenaOptions :: proc(options: HostOptions) -> HostOptions {
    filled: HostOptions = options
    if filled.database == "" { filled.database = ARENA_DATABASE }
    if filled.module_path == "" { filled.module_path = st.FixturePath("arena-odin") }
    return filled
}

// Starts the server, publishes the arena module, opens the p2p side and makes the invite: `HostBegin` and then the waiting. False with `host.error` set.
HostStart :: proc(host: ^Host, options: HostOptions) -> bool {
    if !HostBegin(host, options) { return false }
    for host.stage == .GATHERING || host.stage == .RELAY {
        HostUpdate(host)
        time.sleep(10 * time.Millisecond)
    }
    return host.stage == .READY
}

// The first part: the server (blocking, a second or two), the module, the link; then the stage is GATHERING and `HostUpdate` brings it to READY. False with `host.error` set.
HostBegin :: proc(host: ^Host, options: HostOptions) -> bool {
    return base.HostBegin(host, arenaOptions(options))
}

// ============================================================ tests

// The whole chain on one computer: a host (server, module, p2p invite), a guest that joins by the codes and reaches the host's database through the tunnel, and a game client on each side
// that plays: both see both players and the coins, the guest holds a key and its player moves on the host's screen too. Skipped without the server and the module
// (`odin run spacetimedb/tool/setup`).

@(private = "file")
step :: proc(host: ^Host, guest: ^Guest, a: ^game_lib.Game, b: ^game_lib.Game) {
    HostUpdate(host)
    GuestUpdate(guest)
    game_lib.GamePoll(a)
    game_lib.GamePoll(b)
    time.sleep(time.Millisecond)
}

@(test)
test_two_players_play_through_a_p2p_tunnel :: proc(t: ^testing.T) {
    if st.FixturePath("arena-odin") == "" || !os.exists(st.ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server or module: odin run spacetimedb/tool/setup")
        return
    }
    root: string = "arena_test_host"
    defer st.ServerRemove(root)
    host := new(Host)                    // on the heap: SetIdle keeps pointers to them
    defer free(host)
    if !HostStart(host, {root = root, port = st.PORT_FREE, loopback = true, name = "Ada"}) {
        testing.fail_now(t, host.error)
    }
    defer HostStop(host)

    // the codes: the guest pastes the invite, the host pastes the reply
    guest := new(Guest)
    defer free(guest)
    testing.expect(t, GuestJoin(guest, HostInvite(host), {loopback = true, name = "Bob"}), guest.error)
    defer GuestStop(guest)
    testing.expect(t, HostAcceptReply(host, GuestReply(guest)))
    for deadline := wait_for.DeadlineStart(10); !wait_for.DeadlineExpired(&deadline); {
        HostUpdate(host)
        GuestUpdate(guest)
        time.sleep(time.Millisecond)
        if GuestConnected(guest) && HostGuests(host) == 1 { break }
    }
    testing.expect(t, GuestConnected(guest) && HostGuests(host) == 1, "the guest is connected to the host")
    testing.expect(t, GuestStartTunnel(guest))
    SetIdle(guest, host)
    defer ClearIdle()

    // a client for each: the host's one connects to its own server, the guest's one to the tunnel
    host_game := new(game_lib.Game)
    guest_game := new(game_lib.Game)
    defer free(host_game)
    defer free(guest_game)
    testing.expect(t, game_lib.GameOpen(host_game, host.server.endpoint, "Ada"), host_game.error)
    testing.expect(t, game_lib.GameOpen(guest_game, GuestEndpoint(guest), "Bob"), guest_game.error)
    defer game_lib.GameClose(host_game)
    defer game_lib.GameClose(guest_game)

    ready: bool
    for deadline := wait_for.DeadlineStart(50); !wait_for.DeadlineExpired(&deadline); {
        step(host, guest, host_game, guest_game)
        if host_game.phase == .PLAYING && guest_game.phase == .PLAYING && host_game.player_count == 2 && guest_game.player_count == 2 && host_game.coin_count > 0 && guest_game.coin_count > 0 {
            ready = true
            break
        }
    }
    testing.expectf(t, ready, "both clients see two players and the coins: host %v %d players %d coins, guest %v %d players %d coins (%s %s)", host_game.phase, host_game.player_count, host_game.coin_count, guest_game.phase, guest_game.player_count, guest_game.coin_count, host_game.error, guest_game.error)
    if !ready { return }
    testing.expect_value(t, host_game.coin_count, 8)

    // Bob holds right: his player moves, on his screen and on Ada's
    bob_before, found := game_lib.GameMe(guest_game)
    testing.expect(t, found)
    start_x: f32 = bob_before.x
    game_lib.GameInput(guest_game, 1, 0)
    moved: bool
    for deadline := wait_for.DeadlineStart(30); !wait_for.DeadlineExpired(&deadline); {
        step(host, guest, host_game, guest_game)
        game_lib.GameInput(guest_game, 1, 0)
        seen: ^schema.Player
        for i in 0 ..< host_game.player_count {
            if host_game.players[i].owner == guest_game.connection.identity { seen = &host_game.players[i] }
        }
        mine, mine_found := game_lib.GameMe(guest_game)
        if seen != nil && mine_found && (seen.x > start_x + 30 || start_x > 700) && (mine.x > start_x + 30 || start_x > 700) {
            moved = true
            break
        }
    }
    testing.expect(t, moved, "Bob moved right on both screens")

    // Bob leaves: his row goes (the database sees the disconnect)
    game_lib.GameClose(guest_game)
    gone: bool
    for deadline := wait_for.DeadlineStart(30); !wait_for.DeadlineExpired(&deadline); {
        HostUpdate(host)
        GuestUpdate(guest)
        game_lib.GamePoll(host_game)
        time.sleep(time.Millisecond)
        if host_game.player_count == 1 {
            gone = true
            break
        }
    }
    testing.expect(t, gone, "a player who leaves leaves the field")
}

// Needs the internet: `ARENA_LIVE=1 odin test spacetimedb/arena/session`. The invite names a free DERP relay and the guest joins with no reply code at all.
@(test)
test_a_guest_joins_through_a_derp_relay_without_a_reply_code :: proc(t: ^testing.T) {
    if os.get_env("ARENA_LIVE", context.temp_allocator) != "1" {
        fmt.println("SKIPPED: a live relay test, set ARENA_LIVE=1")
        return
    }
    if st.FixturePath("arena-odin") == "" || !os.exists(st.ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server or module: odin run spacetimedb/tool/setup")
        return
    }
    root: string = "arena_test_derp"
    defer st.ServerRemove(root)
    host := new(Host)
    defer free(host)
    if !HostStart(host, {root = root, port = st.PORT_FREE, internet = true, derp = true, name = "Ada"}) { testing.fail_now(t, host.error) }
    defer HostStop(host)
    guest := new(Guest)
    defer free(guest)
    testing.expect(t, GuestJoin(guest, HostInvite(host), {internet = true, name = "Bob"}), guest.error)
    defer GuestStop(guest)
    // no HostAcceptReply: the relay carries the answer
    for deadline := wait_for.DeadlineStart(45); !wait_for.DeadlineExpired(&deadline); {
        HostUpdate(host)
        GuestUpdate(guest)
        time.sleep(10 * time.Millisecond)
        if GuestConnected(guest) && HostGuests(host) == 1 { break }
    }
    testing.expect(t, GuestConnected(guest) && HostGuests(host) == 1, "connected with the one code")
}

// Needs the internet (`ARENA_LIVE=1`): the host has a room name, the guest types only that name: the relay says who hosts it, the host answers with its invite, they connect. No code at all.
@(test)
test_a_guest_joins_a_room_by_its_name :: proc(t: ^testing.T) {
    if os.get_env("ARENA_LIVE", context.temp_allocator) != "1" {
        fmt.println("SKIPPED: a live relay test, set ARENA_LIVE=1")
        return
    }
    if st.FixturePath("arena-odin") == "" || !os.exists(st.ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server or module: odin run spacetimedb/tool/setup")
        return
    }
    root: string = "arena_test_room"
    defer st.ServerRemove(root)
    host := new(Host)
    defer free(host)
    if !HostStart(host, {root = root, port = st.PORT_FREE, internet = true, derp = true, name = "Ada"}) { testing.fail_now(t, host.error) }
    defer HostStop(host)
    room: string = HostRoom(host)
    testing.expect(t, room != "" && strings.count(room, "-") == 2, "the host has a room name and the number of its relay")
    guest := new(Guest)
    defer free(guest)
    testing.expect(t, GuestBeginRoom(guest, room, {internet = true, name = "Bob"}), guest.error)
    defer GuestStop(guest)
    for deadline := wait_for.DeadlineStart(60); !wait_for.DeadlineExpired(&deadline); {
        HostUpdate(host)
        GuestUpdate(guest)
        time.sleep(10 * time.Millisecond)
        if guest.stage == .CONNECTED || guest.stage == .FAILED { break }
    }
    testing.expectf(t, guest.stage == .CONNECTED && HostGuests(host) == 1, "joined by the room name %s: %v %s", room, guest.stage, guest.error)
    // a room that nobody hosts
    lonely := new(Guest)
    defer free(lonely)
    testing.expect(t, GuestBeginRoom(lonely, "no-such-room-4", {internet = true, name = "Eve"}))
    defer GuestStop(lonely)
    _ = lonely
}

// A player who comes back with the same identity (a signed in person: the identity is the one of the account). The window that was closed leaves its connection open on the server for a while, the
// new connection joins, and when the server notices that the old one is gone the player must stay: the row belongs to the connection that joined last. (Found by a person who closed the second
// window of the game and joined again: the new player was deleted by the disconnect of the old connection.)
@(test)
test_a_player_who_comes_back_is_not_removed_by_the_old_connection :: proc(t: ^testing.T) {
    if st.FixturePath("arena-odin") == "" || !os.exists(st.ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server or module: odin run spacetimedb/tool/setup")
        return
    }
    root: string = "arena_test_rejoin"
    defer st.ServerRemove(root)
    host := new(Host)
    defer free(host)
    if !HostStart(host, {root = root, port = st.PORT_FREE, loopback = true, name = "Host"}) { testing.fail_now(t, host.error) }
    defer HostStop(host)

    // one identity for both connections: a token that the server made
    response := make([]u8, 4096)
    defer delete(response)
    _, token_view, made := st.IdentityCreate(host.server.endpoint, response)
    testing.expect(t, made)
    token: string = strings.clone(string(token_view), context.temp_allocator)

    first := new(game_lib.Game)
    second := new(game_lib.Game)
    defer free(first)
    defer free(second)
    testing.expect(t, game_lib.GameOpen(first, host.server.endpoint, "Ada", token), first.error)
    for deadline := wait_for.DeadlineStart(30); !wait_for.DeadlineExpired(&deadline); {
        game_lib.GamePoll(first)
        time.sleep(time.Millisecond)
        if _, found := game_lib.GameMe(first); found { break }
    }
    _, first_found := game_lib.GameMe(first)
    testing.expect(t, first_found, "the first connection joined")

    // the person starts the game again while the old window is still connected: the same player, taken over by the new connection
    testing.expect(t, game_lib.GameOpen(second, host.server.endpoint, "Ada", token), second.error)
    defer game_lib.GameClose(second)
    for deadline := wait_for.DeadlineStart(30); !wait_for.DeadlineExpired(&deadline); {
        game_lib.GamePoll(first)
        game_lib.GamePoll(second)
        time.sleep(time.Millisecond)
        if _, found := game_lib.GameMe(second); found && second.phase == .PLAYING { break }
    }
    _, second_found := game_lib.GameMe(second)
    testing.expect(t, second_found, "the second connection has the player")
    testing.expect_value(t, second.player_count, 1)                // one player, not two

    // now the old connection goes away (the server runs the disconnect for it): the player stays
    game_lib.GameClose(first)
    for deadline := wait_for.DeadlineStart(4.5); !wait_for.DeadlineExpired(&deadline); {
        game_lib.GamePoll(second)
        time.sleep(time.Millisecond)
    }
    _, still_there := game_lib.GameMe(second)
    testing.expect(t, still_there, "the player is still on the field after the old connection dropped")
    testing.expect_value(t, second.player_count, 1)

    // and when the connection that owns the player goes, the player leaves (nothing is left behind)
    game_lib.GameClose(second)
    third := new(game_lib.Game)
    defer free(third)
    other_response := make([]u8, 4096)
    defer delete(other_response)
    _, other_view, other_made := st.IdentityCreate(host.server.endpoint, other_response)
    testing.expect(t, other_made)
    testing.expect(t, game_lib.GameOpen(third, host.server.endpoint, "Watcher", strings.clone(string(other_view), context.temp_allocator)), third.error)
    defer game_lib.GameClose(third)
    for deadline := wait_for.DeadlineStart(30); !wait_for.DeadlineExpired(&deadline); {
        game_lib.GamePoll(third)
        time.sleep(time.Millisecond)
        if _, found := game_lib.GameMe(third); found && third.phase == .PLAYING { break }
    }
    for deadline := wait_for.DeadlineStart(15); !wait_for.DeadlineExpired(&deadline); {
        game_lib.GamePoll(third)
        time.sleep(time.Millisecond)
        if third.player_count == 1 { break }
    }
    testing.expect_value(t, third.player_count, 1)                 // only the watcher: the player of the closed connection is gone
}

// A friend whose game was closed (a crash, the window closed: nothing tells the host) joins the same host again with a new start of the game: new keys, a new reply code, the old peer is still on the host's
// link. The host must take the new one, and both go on.
@(test)
test_a_guest_can_join_again_after_the_first_one_was_closed_without_goodbye :: proc(t: ^testing.T) {
    if st.FixturePath("arena-odin") == "" || !os.exists(st.ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server or module: odin run spacetimedb/tool/setup")
        return
    }
    root: string = "arena_test_again"
    defer st.ServerRemove(root)
    host := new(Host)
    defer free(host)
    if !HostStart(host, {root = root, port = st.PORT_FREE, loopback = true, name = "Host"}) { testing.fail_now(t, host.error) }
    defer HostStop(host)

    first := new(Guest)
    defer free(first)
    testing.expect(t, GuestJoin(first, HostInvite(host), {loopback = true, name = "Ada"}), first.error)
    testing.expect(t, HostAcceptReply(host, GuestReply(first)))
    for deadline := wait_for.DeadlineStart(10); !wait_for.DeadlineExpired(&deadline); {
        HostUpdate(host)
        GuestUpdate(first)
        time.sleep(time.Millisecond)
        if GuestConnected(first) && HostGuests(host) == 1 { break }
    }
    testing.expect(t, GuestConnected(first) && HostGuests(host) == 1, "the first guest is connected")
    // the first guest is not stopped and not updated any more: its process is gone

    second := new(Guest)
    defer free(second)
    defer GuestStop(second)
    testing.expect(t, GuestJoin(second, HostInvite(host), {loopback = true, name = "Ada"}), second.error)
    testing.expect(t, HostAcceptReply(host, GuestReply(second)), "the host takes the reply of the new start")
    for deadline := wait_for.DeadlineStart(30); !wait_for.DeadlineExpired(&deadline); {
        HostUpdate(host)
        GuestUpdate(second)
        time.sleep(time.Millisecond)
        if GuestConnected(second) { break }
    }
    testing.expectf(t, GuestConnected(second), "the second start connects to the host: %v %s", second.stage, second.error)
    testing.expect(t, GuestStartTunnel(second), "and reaches the database")
    GuestStop(first)
}

// The host is another program: it serves the p2p link and the tunnel once per frame of ITS window. How long a guest takes to see the field when that frame is 16 ms (60 fps), 100 ms, 250 ms: measured with the
// host in a thread of its own, as a second process would be.
@(private = "file")
SlowHost :: struct {
    host: ^Host,
    game: ^game_lib.Game,
    interval_ms: int,
    stop: bool,
}

@(private = "file")
slowHostRun :: proc(data: rawptr) {
    slow: ^SlowHost = cast(^SlowHost)data
    for !slow.stop {
        HostUpdate(slow.host)
        game_lib.GamePoll(slow.game)
        time.sleep(time.Duration(slow.interval_ms) * time.Millisecond)
    }
}

@(test)
test_how_the_host_frame_rate_changes_the_time_to_the_field :: proc(t: ^testing.T) {
    if st.FixturePath("arena-odin") == "" || !os.exists(st.ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server or module: odin run spacetimedb/tool/setup")
        return
    }
    intervals: [3]int = {16, 100, 250}
    for interval, round in intervals {
        root: string = fmt.tprintf("arena_test_pace_%d", round)
        defer st.ServerRemove(root)
        host := new(Host)
        defer free(host)
        if !HostStart(host, {root = root, port = st.PORT_FREE, loopback = true, name = "Ada"}) { testing.fail_now(t, host.error) }
        defer HostStop(host)
        guest := new(Guest)
        defer free(guest)
        testing.expect(t, GuestJoin(guest, HostInvite(host), {loopback = true, name = "Bob"}), guest.error)
        defer GuestStop(guest)
        testing.expect(t, HostAcceptReply(host, GuestReply(guest)))
        for deadline := wait_for.DeadlineStart(10); !wait_for.DeadlineExpired(&deadline); {
            HostUpdate(host)
            GuestUpdate(guest)
            time.sleep(time.Millisecond)
            if GuestConnected(guest) && HostGuests(host) == 1 { break }
        }
        host_game := new(game_lib.Game)
        defer free(host_game)
        testing.expect(t, game_lib.GameOpen(host_game, host.server.endpoint, "Ada"), host_game.error)
        defer game_lib.GameClose(host_game)
        for deadline := wait_for.DeadlineStart(30); !wait_for.DeadlineExpired(&deadline); {
            HostUpdate(host)
            game_lib.GamePoll(host_game)
            time.sleep(time.Millisecond)
            if host_game.phase == .PLAYING { break }
        }
        slow: SlowHost = {host = host, game = host_game, interval_ms = interval}
        worker := thread.create_and_start_with_data(&slow, slowHostRun)
        started: time.Tick = time.tick_now()
        testing.expect(t, GuestStartTunnel(guest))
        SetIdle(guest, nil)                            // the guest's own link is stepped while it waits in a blocking call, as the program does; the host is another thread
        defer ClearIdle()
        guest_game := new(game_lib.Game)
        defer free(guest_game)
        testing.expect(t, game_lib.GameOpen(guest_game, GuestEndpoint(guest), "Bob"), guest_game.error)
        defer game_lib.GameClose(guest_game)
        opened_ms: f64 = time.duration_milliseconds(time.tick_since(started))
        testing.expect(t, game_lib.GameWaitingMs(guest_game) > 0, "a game that has no rows yet is waiting")
        for deadline := wait_for.DeadlineStart(60); !wait_for.DeadlineExpired(&deadline); {
            GuestUpdate(guest)
            game_lib.GamePoll(guest_game)
            time.sleep(2 * time.Millisecond)
            if guest_game.phase == .PLAYING && guest_game.player_count == 2 && guest_game.coin_count > 0 { break }
        }
        ready_ms: f64 = time.duration_milliseconds(time.tick_since(started))
        slow.stop = true
        thread.join(worker)
        thread.destroy(worker)
        fmt.printfln("[arena timing] the host runs a frame every %3d ms: game connection open after %5.0f ms, the whole field after %5.0f ms", interval, opened_ms, ready_ms)
        // the guest needs about six frames of the host: the time to the field is a few frames of the host, not seconds more. The fixed part is wide, so that a busy computer (1.2 s at a 16 ms
        // frame) is not taken for the stall of 5 s and more that this is here to find; a slow device also has ODIN_SLOW
        limit_ms: f64 = (f64(interval) * 14 + 2000) * f64(st.TimeScale)
        testing.expectf(t, ready_ms < limit_ms, "with a host frame of %d ms the field came after %.0f ms (limit %.0f ms)", interval, ready_ms, limit_ms)
        // the game says when it connected and when the first data came, and nothing is awaited any more
        testing.expect(t, guest_game.greeted_ms > 0 && guest_game.synced_ms >= guest_game.greeted_ms, "the game noted when the server answered and when the first rows came")
        testing.expect_value(t, game_lib.GameWaitingMs(guest_game), 0)
    }
}

// What a pasted text is: the window tells the person before anything starts
@(test)
test_a_pasted_text_is_told_apart :: proc(t: ^testing.T) {
    out, out_plain, out_reply: [p2p.CODE_TEXT_MAX]u8                 // a text lives in its buffer: one for each
    invite: p2p.Invite = {kind = .INVITE, session = 7, id = 9, derp_server = 4}
    p2p.InviteSetName(&invite, "Ada")
    invite_text, invite_ok := p2p.InviteEncode(invite, out[:])
    testing.expect(t, invite_ok)
    kind, from, relay := CodeInspect(invite_text)
    testing.expect_value(t, kind, CodeKind.INVITE)
    testing.expect_value(t, from, "Ada")
    testing.expect(t, relay, "an invite with a relay needs no reply")

    plain: p2p.Invite = {kind = .INVITE, session = 7, id = 9}
    p2p.InviteSetName(&plain, "Bob")
    testing.expect(t, p2p.InviteAddCandidate(&plain, {address = net.IP4_Loopback, port = 4000}))       // without a relay a code names the addresses to try
    plain_text, _ := p2p.InviteEncode(plain, out_plain[:])
    kind, from, relay = CodeInspect(plain_text)
    testing.expect_value(t, kind, CodeKind.INVITE)
    testing.expect_value(t, from, "Bob")
    testing.expect(t, !relay, "no relay: the friend sends a reply back")

    reply: p2p.Invite = {kind = .REPLY, session = 7, id = 11, derp_server = 4}
    p2p.InviteSetName(&reply, "Eve")
    reply_text, _ := p2p.InviteEncode(reply, out_reply[:])
    kind, from, _ = CodeInspect(reply_text)
    testing.expect_value(t, kind, CodeKind.REPLY)
    testing.expect_value(t, from, "Eve")

    // the way people paste: spaces and line breaks around it, any case, groups broken over lines
    kind, _, _ = CodeInspect(strings.concatenate({"  ", invite_text, "\n\n"}, context.temp_allocator))
    testing.expect_value(t, kind, CodeKind.INVITE)
    kind, _, _ = CodeInspect(strings.to_lower(invite_text, context.temp_allocator))
    testing.expect_value(t, kind, CodeKind.INVITE)

    // room names, and things that are neither
    kind, from, relay = CodeInspect("maple-otter-22")
    testing.expect_value(t, kind, CodeKind.ROOM)
    testing.expect_value(t, from, "maple-otter-22")
    testing.expect(t, relay)
    for text in ([]string{"", "   ", "\n"}) {
        kind, _, _ = CodeInspect(text)
        testing.expectf(t, kind == .EMPTY, "%q is empty", text)
    }
    for text in ([]string{"not a code", "hello", "maple-otter", "maple otter 22", "http://example.com/x?y=1", "0000", "XXXXX-XXXXX-XXXXX"}) {
        kind, _, _ = CodeInspect(text)
        testing.expectf(t, kind == .NOT_A_CODE, "%q is not a code", text)
    }
    // a code with a changed letter is not a code any more (it has a check), and one that was cut is not either
    changed := make([]u8, len(invite_text), context.temp_allocator)
    copy(changed, invite_text)
    changed[len(changed) / 2] = 'Z' if changed[len(changed) / 2] != 'Z' else 'Y'
    kind, _, _ = CodeInspect(string(changed))
    testing.expect(t, kind == .NOT_A_CODE, "a code with a changed letter is refused")
    kind, _, _ = CodeInspect(invite_text[:len(invite_text) / 2])
    testing.expect_value(t, kind, CodeKind.NOT_A_CODE)
}

// More than one guest (the tunnel and the link serve several, but the tests had one): a host and three guests, each with its own invite reply and tunnel, play in one process.
// Everyone sees four players, the guests' players move on the host's screen, and one guest leaving removes only that player. One thread steps all of them, which is slower than
// separate computers: it shows that the host's stepping reaches everyone, not how many players fit.
@(test)
test_three_guests_play_through_one_host :: proc(t: ^testing.T) {
    if st.FixturePath("arena-odin") == "" || !os.exists(st.ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server or module: odin run spacetimedb/tool/setup")
        return
    }
    GUESTS :: 3
    root: string = "arena_test_guests"
    defer st.ServerRemove(root)
    host := new(Host)
    defer free(host)
    if !HostStart(host, {root = root, port = st.PORT_FREE, loopback = true, name = "Ada"}) {
        testing.fail_now(t, host.error)
    }
    defer HostStop(host)
    guests: [GUESTS]^Guest
    games: [GUESTS]^game_lib.Game
    names: [GUESTS]string = {"Bob", "Cy", "Di"}
    for i in 0 ..< GUESTS {
        guests[i] = new(Guest)
        games[i] = new(game_lib.Game)
    }
    defer for i in 0 ..< GUESTS {
        free(guests[i])
        free(games[i])
    }
    // the same invite for everybody; each guest's reply is pasted into the host
    for i in 0 ..< GUESTS {
        testing.expect(t, GuestJoin(guests[i], HostInvite(host), {loopback = true, name = names[i]}), guests[i].error)
        testing.expect(t, HostAcceptReply(host, GuestReply(guests[i])))
        for deadline := wait_for.DeadlineStart(10); !wait_for.DeadlineExpired(&deadline); {
            HostUpdate(host)
            for k in 0 ..= i { GuestUpdate(guests[k]) }
            time.sleep(time.Millisecond)
            if GuestConnected(guests[i]) && HostConnectedGuests(host) == i + 1 { break }
        }
        testing.expectf(t, GuestConnected(guests[i]) && HostConnectedGuests(host) == i + 1, "guest %d is connected (host counts %d)", i, HostConnectedGuests(host))
    }
    defer for i in 0 ..< GUESTS { GuestStop(guests[i]) }
    testing.expect_value(t, HostGuests(host), GUESTS)

    host_game := new(game_lib.Game)
    defer free(host_game)
    testing.expect(t, game_lib.GameOpen(host_game, host.server.endpoint, "Ada"), host_game.error)
    defer game_lib.GameClose(host_game)
    // a blocking open steps its own guest and the host; the guests already open are stepped between the opens
    for i in 0 ..< GUESTS {
        testing.expect(t, GuestStartTunnel(guests[i]))
        SetIdle(guests[i], host)
        testing.expect(t, game_lib.GameOpen(games[i], GuestEndpoint(guests[i]), names[i]), games[i].error)
    }
    defer ClearIdle()
    defer for i in 0 ..< GUESTS { game_lib.GameClose(games[i]) }

    all_step :: proc(host: ^Host, guests: []^Guest, host_game: ^game_lib.Game, games: []^game_lib.Game) {
        HostUpdate(host)
        for g in guests { GuestUpdate(g) }
        game_lib.GamePoll(host_game)
        for g in games { game_lib.GamePoll(g) }
        time.sleep(time.Millisecond)
    }
    ready: bool
    for deadline := wait_for.DeadlineStart(60); !wait_for.DeadlineExpired(&deadline); {
        all_step(host, guests[:], host_game, games[:])
        everyone: bool = host_game.phase == .PLAYING && host_game.player_count == GUESTS + 1
        for g in games { everyone = everyone && g.phase == .PLAYING && g.player_count == GUESTS + 1 && g.coin_count > 0 }
        if everyone { ready = true; break }
    }
    testing.expectf(t, ready, "everyone sees four players and the coins: host %d players, guests %d %d %d (%s)", host_game.player_count, games[0].player_count, games[1].player_count, games[2].player_count, games[0].error)
    if !ready { return }

    // each guest holds a direction of its own: all three players move on the host's screen
    before: [GUESTS]f32
    for i in 0 ..< GUESTS {
        me, found := game_lib.GameMe(games[i])
        testing.expect(t, found)
        before[i] = me.x
    }
    moved: [GUESTS]bool
    for deadline := wait_for.DeadlineStart(40); !wait_for.DeadlineExpired(&deadline); {
        all_step(host, guests[:], host_game, games[:])
        for i in 0 ..< GUESTS {
            game_lib.GameInput(games[i], 1 if before[i] < 600 else -1, 0)
            for k in 0 ..< host_game.player_count {
                if host_game.players[k].owner == games[i].connection.identity && abs(host_game.players[k].x - before[i]) > 30 { moved[i] = true }
            }
        }
        if moved[0] && moved[1] && moved[2] { break }
    }
    testing.expectf(t, moved[0] && moved[1] && moved[2], "all guests moved on the host's screen: %v", moved)

    // one guest leaves: the host sees three players, the others stay
    game_lib.GameClose(games[1])
    gone: bool
    for deadline := wait_for.DeadlineStart(30); !wait_for.DeadlineExpired(&deadline); {
        HostUpdate(host)
        for g in guests { GuestUpdate(g) }
        game_lib.GamePoll(host_game)
        game_lib.GamePoll(games[0])
        game_lib.GamePoll(games[2])
        time.sleep(time.Millisecond)
        if host_game.player_count == GUESTS && games[0].player_count == GUESTS && games[2].player_count == GUESTS { gone = true; break }
    }
    testing.expect(t, gone, "one guest left, three players remain on every screen")
}

// The all time record of a person: the database keeps it when the player leaves the field. A person walks to coins, leaves, comes back with the same identity: the new player
// starts at 0 while the record still has the coins, the sessions count two and the best is the first session's.
@(test)
test_a_person_keeps_a_record_over_sessions :: proc(t: ^testing.T) {
    if st.FixturePath("arena-odin") == "" || !os.exists(st.ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server or module: odin run spacetimedb/tool/setup")
        return
    }
    root: string = "arena_test_record"
    defer st.ServerRemove(root)
    host := new(Host)
    defer free(host)
    if !HostStart(host, {root = root, port = st.PORT_FREE, loopback = true, name = "Host"}) { testing.fail_now(t, host.error) }
    defer HostStop(host)
    response := make([]u8, 4096)
    defer delete(response)
    _, token_view, made := st.IdentityCreate(host.server.endpoint, response)
    testing.expect(t, made)
    token: string = strings.clone(string(token_view), context.temp_allocator)

    first := new(game_lib.Game)
    defer free(first)
    testing.expect(t, game_lib.GameOpen(first, host.server.endpoint, "Ada", token), first.error)
    // walk toward the nearest coin until three are taken
    for deadline := wait_for.DeadlineStart(60); !wait_for.DeadlineExpired(&deadline); {
        game_lib.GamePoll(first)
        time.sleep(time.Millisecond)
        me, found := game_lib.GameMe(first)
        if !found || first.phase != .PLAYING { continue }
        if me.score >= 3 { break }
        best: int = -1
        best_distance: f32 = 1e30
        for i in 0 ..< first.coin_count {
            ox, oy: f32 = first.coins[i].x - me.x, first.coins[i].y - me.y
            if ox * ox + oy * oy < best_distance { best_distance, best = ox * ox + oy * oy, i }
        }
        if best < 0 { continue }
        dx, dy: i8 = game_lib.GameSteer(me.x, me.y, first.coins[best].x, first.coins[best].y)
        game_lib.GameInput(first, dx, dy)
    }
    me, found := game_lib.GameMe(first)
    testing.expect(t, found && me.score >= 3, "the player took three coins")
    if !found { return }
    taken: u32 = me.score
    // the record follows the pickups (the rows of the same tick arrive together)
    for deadline := wait_for.DeadlineStart(10); !wait_for.DeadlineExpired(&deadline); {
        game_lib.GamePoll(first)
        time.sleep(time.Millisecond)
        if record, has := game_lib.GameMyRecord(first); has && record.coins >= u64(taken) { break }
    }
    record, has := game_lib.GameMyRecord(first)
    testing.expect(t, has)
    if !has { return }
    testing.expect(t, record.coins >= u64(taken), "the record counts the coins")
    testing.expect_value(t, record.sessions, 1)
    testing.expect(t, record.best >= taken)
    coins_before: u64 = record.coins
    best_before: u32 = record.best
    game_lib.GameClose(first)

    // back again: a new player (score 0) and the old record, one more session
    second := new(game_lib.Game)
    defer free(second)
    testing.expect(t, game_lib.GameOpen(second, host.server.endpoint, "Ada", token), second.error)
    defer game_lib.GameClose(second)
    for deadline := wait_for.DeadlineStart(30); !wait_for.DeadlineExpired(&deadline); {
        game_lib.GamePoll(second)
        time.sleep(time.Millisecond)
        if _, joined := game_lib.GameMe(second); joined && second.phase == .PLAYING { break }
    }
    again, again_found := game_lib.GameMe(second)
    testing.expect(t, again_found)
    if !again_found { return }
    testing.expect(t, again.score < 3 || coins_before > 0, "a new player")
    record_again, has_again := game_lib.GameMyRecord(second)
    testing.expect(t, has_again)
    if !has_again { return }
    testing.expect(t, record_again.coins >= coins_before, "the coins of the first session are still counted")
    testing.expect_value(t, record_again.sessions, 2)
    testing.expect(t, record_again.best >= best_before)
    testing.expect_value(t, second.record_count, 1)
}

// A round ends after its time: the player with the most coins wins, the winner is told in the round row and counted in the record, everybody starts at 0 again. Only the owner of the
// database (the host, whose token is in the folder of the server) can shorten a round; the test does that to see one end in 10 seconds instead of a minute.
@(test)
test_a_round_ends_with_a_winner_and_only_the_owner_sets_its_length :: proc(t: ^testing.T) {
    if st.FixturePath("arena-odin") == "" || !os.exists(st.ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server or module: odin run spacetimedb/tool/setup")
        return
    }
    root: string = "arena_test_round"
    defer st.ServerRemove(root)
    host := new(Host)
    defer free(host)
    if !HostStart(host, {root = root, port = st.PORT_FREE, loopback = true, name = "Host"}) { testing.fail_now(t, host.error) }
    defer HostStop(host)
    owner_token, token_error := os.read_entire_file(fmt.tprintf("%s/owner.token", root), context.temp_allocator)
    testing.expect(t, token_error == nil)
    response := make([]u8, 4096)
    defer delete(response)
    _, stranger_view, made := st.IdentityCreate(host.server.endpoint, response)
    testing.expect(t, made)

    // somebody else asks for a one second round: refused, with the reason
    stranger := new(game_lib.Game)
    defer free(stranger)
    testing.expect(t, game_lib.GameOpen(stranger, host.server.endpoint, "Eve", strings.clone(string(stranger_view), context.temp_allocator)), stranger.error)
    defer game_lib.GameClose(stranger)
    for deadline := wait_for.DeadlineStart(30); !wait_for.DeadlineExpired(&deadline); {
        game_lib.GamePoll(stranger)
        time.sleep(time.Millisecond)
        if stranger.phase == .PLAYING { break }
    }
    schema.CallSetRoundTicks(&stranger.connection, 20)
    for deadline := wait_for.DeadlineStart(10); !wait_for.DeadlineExpired(&deadline); {
        game_lib.GamePoll(stranger)
        time.sleep(time.Millisecond)
        if stranger.error != "" { break }
    }
    testing.expect(t, strings.contains(stranger.error, "owner"), stranger.error)

    // the owner plays and sets the round to 12 seconds
    game := new(game_lib.Game)
    defer free(game)
    testing.expect(t, game_lib.GameOpen(game, host.server.endpoint, "Ada", string(owner_token)), game.error)
    defer game_lib.GameClose(game)
    for deadline := wait_for.DeadlineStart(30); !wait_for.DeadlineExpired(&deadline); {
        game_lib.GamePoll(game)
        time.sleep(time.Millisecond)
        if _, joined := game_lib.GameMe(game); joined && game.phase == .PLAYING { break }
    }
    first_round, _, has_round := game_lib.GameRound(game)
    testing.expect(t, has_round)
    if !has_round { return }
    testing.expect_value(t, first_round.number, 1)
    schema.CallSetRoundTicks(&game.connection, 240)

    // walk to the nearest coin until the round number changes; remember the best score of the round
    top: u32
    for deadline := wait_for.DeadlineStart(40); !wait_for.DeadlineExpired(&deadline); {
        game_lib.GamePoll(game)
        time.sleep(time.Millisecond)
        round, _, _ := game_lib.GameRound(game)
        if round != nil && round.number > 1 { break }
        me, found := game_lib.GameMe(game)
        if !found || game.phase != .PLAYING { continue }
        top = max(top, me.score)
        best: int = -1
        best_distance: f32 = 1e30
        for i in 0 ..< game.coin_count {
            ox, oy: f32 = game.coins[i].x - me.x, game.coins[i].y - me.y
            if ox * ox + oy * oy < best_distance { best_distance, best = ox * ox + oy * oy, i }
        }
        if best < 0 { continue }
        dx, dy: i8 = game_lib.GameSteer(me.x, me.y, game.coins[best].x, game.coins[best].y)
        game_lib.GameInput(game, dx, dy)
    }
    round, _, _ := game_lib.GameRound(game)
    testing.expect(t, round != nil && round.number == 2, "the round ended and the next began")
    if round == nil { return }
    testing.expect(t, top >= 1, "the player took a coin")
    testing.expectf(t, round.winner == "Ada" && round.winner_score >= 1, "Ada won the round: %q with %d", round.winner, round.winner_score)
    // everybody starts again at 0, the record counts the win
    for deadline := wait_for.DeadlineStart(5); !wait_for.DeadlineExpired(&deadline); {
        game_lib.GamePoll(game)
        time.sleep(time.Millisecond)
        if record, has := game_lib.GameMyRecord(game); has && record.wins >= 1 { break }
    }
    record, has_record := game_lib.GameMyRecord(game)
    testing.expect(t, has_record && record.wins == 1, "the win is in the record")
}

// A dash is a reducer with a cost: without a coin the database refuses it and says why, with one it jumps 120 units in the held direction and takes the coin from the score.
@(test)
test_a_dash_costs_a_coin_and_jumps :: proc(t: ^testing.T) {
    if st.FixturePath("arena-odin") == "" || !os.exists(st.ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server or module: odin run spacetimedb/tool/setup")
        return
    }
    root: string = "arena_test_dash"
    defer st.ServerRemove(root)
    host := new(Host)
    defer free(host)
    if !HostStart(host, {root = root, port = st.PORT_FREE, loopback = true, name = "Host"}) { testing.fail_now(t, host.error) }
    defer HostStop(host)
    game := new(game_lib.Game)
    defer free(game)
    testing.expect(t, game_lib.GameOpen(game, host.server.endpoint, "Ada"), game.error)
    defer game_lib.GameClose(game)
    for deadline := wait_for.DeadlineStart(30); !wait_for.DeadlineExpired(&deadline); {
        game_lib.GamePoll(game)
        time.sleep(time.Millisecond)
        if _, joined := game_lib.GameMe(game); joined && game.phase == .PLAYING { break }
    }
    // no direction held: refused, and with a direction but no coin: refused for the coin
    game_lib.GameDash(game)
    for deadline := wait_for.DeadlineStart(10); !wait_for.DeadlineExpired(&deadline); {
        game_lib.GamePoll(game)
        time.sleep(time.Millisecond)
        if game.error != "" { break }
    }
    testing.expect(t, strings.contains(game.error, "direction"), game.error)
    game.error = ""
    game_lib.GameInput(game, 1, 0)
    game_lib.GameDash(game)
    for deadline := wait_for.DeadlineStart(10); !wait_for.DeadlineExpired(&deadline); {
        game_lib.GamePoll(game)
        time.sleep(time.Millisecond)
        if game.error != "" { break }
    }
    testing.expect(t, strings.contains(game.error, "coin"), game.error)
    game.error = ""

    // take a coin
    for deadline := wait_for.DeadlineStart(40); !wait_for.DeadlineExpired(&deadline); {
        game_lib.GamePoll(game)
        time.sleep(time.Millisecond)
        me, found := game_lib.GameMe(game)
        if !found { continue }
        if me.score >= 1 { break }
        best: int = -1
        best_distance: f32 = 1e30
        for i in 0 ..< game.coin_count {
            ox, oy: f32 = game.coins[i].x - me.x, game.coins[i].y - me.y
            if ox * ox + oy * oy < best_distance { best_distance, best = ox * ox + oy * oy, i }
        }
        if best < 0 { continue }
        dx, dy: i8 = game_lib.GameSteer(me.x, me.y, game.coins[best].x, game.coins[best].y)
        game_lib.GameInput(game, dx, dy)
    }
    me, found := game_lib.GameMe(game)
    testing.expect(t, found && me.score >= 1, "the player took a coin")
    if !found || me.score < 1 { return }

    // The player keeps walking after the coin, so the room for the jump is judged where it stands just before the dash (judging it where the coin was taken
    // left a wall in the way about one run in three): hold a direction, wait until the row shows it, and take the next one when a wall is close (up and down too: a coin
    // can lie where walls are near on the left and on the right).
    // 160 is the jump (120) plus what is walked before the dash arrives.
    side: i8 = 1 if me.x < game_lib.FIELD_WIDTH / 2 else -1
    room: f32
    x_before, y_before, score_before: f32
    for candidate in ([?][2]i8{{side, 0}, {-side, 0}, {0, 1}, {0, -1}}) {
        game_lib.GameInput(game, candidate.x, candidate.y)
        for deadline := wait_for.DeadlineStart(10); !wait_for.DeadlineExpired(&deadline); {
            game_lib.GamePoll(game)
            time.sleep(time.Millisecond)
            if mine, has := game_lib.GameMe(game); has && mine.dx == candidate.x && mine.dy == candidate.y { break }
        }
        if mine, has := game_lib.GameMe(game); has { x_before, y_before, score_before = mine.x, mine.y, f32(mine.score) }
        x_reached, y_reached := field.Move(x_before, y_before, f32(candidate.x) * 300, f32(candidate.y) * 300)
        room = abs(x_reached - x_before) + abs(y_reached - y_before)
        if room >= 160 { break }
    }
    game_lib.GameDash(game)
    jumped: bool
    for deadline := wait_for.DeadlineStart(10); !wait_for.DeadlineExpired(&deadline); {
        game_lib.GamePoll(game)
        time.sleep(time.Millisecond)
        if mine, has := game_lib.GameMe(game); has && abs(mine.x - x_before) + abs(mine.y - y_before) >= 100 { jumped = true; break }
    }
    testing.expectf(t, jumped, "the player jumped at least 100 units (room for %.0f, %s)", room, game.error)
    after, _ := game_lib.GameMe(game)
    testing.expect(t, f32(after.score) <= score_before, "the coin was paid (a coin at the landing may give it back)")
    testing.expect_value(t, game.error, "")
}

// A player holds every direction in turn for a while, a long dash included: the row of the database is never inside a wall, and the player stays on the field. The walls
// are those of `field`, the same that the module moves with.
@(test)
test_players_do_not_walk_through_walls :: proc(t: ^testing.T) {
    if st.FixturePath("arena-odin") == "" || !os.exists(st.ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server or module: odin run spacetimedb/tool/setup")
        return
    }
    root: string = "arena_test_walls"
    defer st.ServerRemove(root)
    host := new(Host)
    defer free(host)
    if !HostStart(host, {root = root, port = st.PORT_FREE, loopback = true, name = "Ada"}) {
        testing.fail_now(t, host.error)
    }
    defer HostStop(host)
    game := new(game_lib.Game)
    defer free(game)
    testing.expect(t, game_lib.GameOpen(game, host.server.endpoint, "Ada"), game.error)
    defer game_lib.GameClose(game)
    for deadline := wait_for.DeadlineStart(20); !wait_for.DeadlineExpired(&deadline); {
        HostUpdate(host)
        game_lib.GamePoll(game)
        if _, found := game_lib.GameMe(game); found { break }
        time.sleep(time.Millisecond)
    }
    me, found := game_lib.GameMe(game)
    testing.expect(t, found)
    if !found { return }
    testing.expect(t, !field.Blocked(me.x, me.y), "the player is not placed inside a wall")

    directions: [8][2]i8 = {{1, 0}, {0, 1}, {-1, 0}, {0, -1}, {1, 1}, {-1, 1}, {-1, -1}, {1, -1}}
    inside, samples: int
    for direction in directions {
        game_lib.GameInput(game, direction[0], direction[1])
        for deadline := wait_for.DeadlineStart(3); !wait_for.DeadlineExpired(&deadline); {
            HostUpdate(host)
            game_lib.GamePoll(game)
            if mine, has := game_lib.GameMe(game); has {
                samples += 1
                if field.Blocked(mine.x, mine.y) || mine.x < 0 || mine.x > field.WIDTH || mine.y < 0 || mine.y > field.HEIGHT { inside += 1 }
            }
            time.sleep(time.Millisecond)
        }
    }
    testing.expect(t, samples > 100, "the rows were read")
    testing.expect_value(t, inside, 0)
}

// A boost lies on the field every 10 s: whoever takes it gets a row in `effect`, and the database ends it by itself after 5 s (a scheduled one shot call, `boost_expiry`). The client sees
// both changes as rows, and its player is predicted at double speed while the row is there.
@(test)
test_a_boost_is_taken_and_ends_by_itself :: proc(t: ^testing.T) {
    if st.FixturePath("arena-odin") == "" || !os.exists(st.ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server or module: odin run spacetimedb/tool/setup")
        return
    }
    root: string = "arena_test_boost"
    defer st.ServerRemove(root)
    host := new(Host)
    defer free(host)
    if !HostStart(host, {root = root, port = st.PORT_FREE, loopback = true, name = "Ada"}) {
        testing.fail_now(t, host.error)
    }
    defer HostStop(host)
    game := new(game_lib.Game)
    defer free(game)
    testing.expect(t, game_lib.GameOpen(game, host.server.endpoint, "Ada"), game.error)
    defer game_lib.GameClose(game)

    // walk to the boost as soon as it lies there
    took: bool
    for deadline := wait_for.DeadlineStart(40); !wait_for.DeadlineExpired(&deadline); {
        HostUpdate(host)
        game_lib.GamePoll(game)
        time.sleep(time.Millisecond)
        me, found := game_lib.GameMe(game)
        if !found { continue }
        if game.boosted { took = true; break }
        if game.boost_count > 0 {
            dx, dy := game_lib.GameSteer(me.x, me.y, game.boosts[0].x, game.boosts[0].y)
            game_lib.GameInput(game, dx, dy)
        }
    }
    testing.expect(t, took, "the player took the boost")
    if !took { return }
    game_lib.GameInput(game, 0, 0)
    testing.expect_value(t, game.boost_count, 0)
    left: f32 = game_lib.GameBoostLeft(game)
    testing.expectf(t, left > 3 && left <= game_lib.BOOST_SECONDS, "the countdown starts near 5 s: %v", left)
    // the database ends it: 5 s, not at once and not much later
    began: time.Tick = time.tick_now()
    ended: bool
    for deadline := wait_for.DeadlineStart(15); !wait_for.DeadlineExpired(&deadline); {
        HostUpdate(host)
        game_lib.GamePoll(game)
        time.sleep(time.Millisecond)
        if !game.boosted { ended = true; break }
    }
    seconds: f64 = time.duration_seconds(time.tick_since(began))
    testing.expect(t, ended, "the boost ended")
    testing.expect_value(t, game_lib.GameBoostLeft(game), 0)
    testing.expectf(t, seconds > 3 && seconds < 8, "after about 5 s: %v", seconds)
    testing.expect_value(t, game.error, "")
}

// A guest that leaves cleanly is gone from the field at once: its tunnel connections are closed on the host (CLOSE frames) and the server sees its client leave. Before, the host only let
// go after the guest's peer had had no path for 5 s, and a ghost player stood on the field meanwhile.
@(test)
test_a_guest_that_leaves_is_not_a_ghost_on_the_field :: proc(t: ^testing.T) {
    if st.FixturePath("arena-odin") == "" || !os.exists(st.ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server or module: odin run spacetimedb/tool/setup")
        return
    }
    root: string = "arena_test_ghost"
    defer st.ServerRemove(root)
    host := new(Host)
    defer free(host)
    if !HostStart(host, {root = root, port = st.PORT_FREE, loopback = true, name = "Ada"}) {
        testing.fail_now(t, host.error)
    }
    defer HostStop(host)
    guest := new(Guest)
    defer free(guest)
    testing.expect(t, GuestJoin(guest, HostInvite(host), {loopback = true, name = "Bob"}), guest.error)
    testing.expect(t, HostAcceptReply(host, GuestReply(guest)))
    for deadline := wait_for.DeadlineStart(10); !wait_for.DeadlineExpired(&deadline); {
        HostUpdate(host)
        GuestUpdate(guest)
        time.sleep(time.Millisecond)
        if GuestConnected(guest) && HostConnectedGuests(host) == 1 { break }
    }
    testing.expect(t, GuestConnected(guest) && HostConnectedGuests(host) == 1)
    host_game := new(game_lib.Game)
    defer free(host_game)
    testing.expect(t, game_lib.GameOpen(host_game, host.server.endpoint, "Ada"), host_game.error)
    defer game_lib.GameClose(host_game)
    testing.expect(t, GuestStartTunnel(guest))
    SetIdle(guest, host)
    defer ClearIdle()
    guest_game := new(game_lib.Game)
    defer free(guest_game)
    testing.expect(t, game_lib.GameOpen(guest_game, GuestEndpoint(guest), "Bob"), guest_game.error)

    both: bool
    for deadline := wait_for.DeadlineStart(20); !wait_for.DeadlineExpired(&deadline); {
        HostUpdate(host)
        GuestUpdate(guest)
        game_lib.GamePoll(host_game)
        game_lib.GamePoll(guest_game)
        time.sleep(time.Millisecond)
        if host_game.player_count == 2 { both = true; break }
    }
    testing.expect(t, both, "both players are on the field")
    if !both { return }

    game_lib.GameClose(guest_game)
    testing.expect(t, tunnel.TunnelConnectionCount(host.tunnel) > 0, "the guest plays through the tunnel")
    GuestStop(guest)
    began: time.Tick = time.tick_now()
    // Timed is what is ours: the host ends the connections (under 1 ms). The server then removes the player in its own time: 0.1 to 0.5 s, but nearly 10 s was measured on a busy computer.
    let_go_s: f64 = -1
    gone: bool
    for deadline := wait_for.DeadlineStart(60); !wait_for.DeadlineExpired(&deadline); {
        HostUpdate(host)
        if let_go_s < 0 && tunnel.TunnelConnectionCount(host.tunnel) == 0 { let_go_s = time.duration_seconds(time.tick_since(began)) }
        game_lib.GamePoll(host_game)
        time.sleep(time.Millisecond)
        if host_game.player_count == 1 { gone = true; break }
    }
    testing.expect(t, gone, "the guest's player left the field")
    testing.expectf(t, let_go_s >= 0 && let_go_s < 3, "the host let go at once, not after the 5 s of a vanished peer: %v s", let_go_s)
}
