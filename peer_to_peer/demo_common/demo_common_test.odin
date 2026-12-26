#+build !js
package demo_common

import "core:math"
import "core:net"
import "core:sync"
import "core:testing"
import kit "../../demo_kit"
import p2p ".."
import sim "../sim_sync"
import sim_link "../sim_sync_link"
import serial "../../binary_serialization"

// The scripts play the one game of the program, and tests run side by side
@(private="file")
one_game: sync.Mutex

// Every demo of the library with simulated input and its checks, without a window
@(test)
test_demos_run_their_scripts :: proc(t: ^testing.T) {
    sync.guard(&one_game)
    state: kit.HeadlessState
    backend: kit.Backend
    kit.HeadlessInit(&backend, &state)
    for demo in demos {
        report: kit.Report = kit.TestDemo(demo, &backend)
        for failure in report.failures[:min(report.failed, kit.MAX_FAILURES)] {
            testing.expectf(t, false, "%s, frame %d: %s", demo.name, failure.frame, failure.message)
        }
        testing.expectf(t, report.finished, "%s: the script did not reach its end", demo.name)
        testing.expectf(t, report.draw_calls > 0, "%s: nothing was drawn", demo.name)
    }
}

// A page opened by a link waits for the person: no socket before "Join", and "Not now" goes to the menu
@(test)
test_a_link_asks_before_it_joins :: proc(t: ^testing.T) {
    sync.guard(&one_game)
    state: kit.HeadlessState
    backend: kit.Backend
    kit.HeadlessInit(&backend, &state)
    demo: kit.Demo = demo_coins
    demo.init = proc(ctx: ^kit.Context) {
        init(ctx)
        invited("not a code")
    }
    demo.script = {
        kit.Wait(3),
        kit.Check(proc(ctx: ^kit.Context) -> bool { return game.screen == .INVITED && (game.link == nil || !game.link.open) }, "asks first"),
        kit.Click({640, 400}),          // not now
        kit.Wait(2),
        kit.Check(proc(ctx: ^kit.Context) -> bool { return game.screen == .MENU && game.notice_length == 0 }, "not now: the menu"),
    }
    join_it: kit.Demo = demo
    join_it.script = {
        kit.Wait(3),
        kit.Click({640, 324}),          // join
        kit.Wait(2),
        kit.Check(proc(ctx: ^kit.Context) -> bool { return game.screen == .MENU && game.notice_length > 0 }, "join tries the code"),
    }
    for run in ([?]kit.Demo{demo, join_it}) {
        report: kit.Report = kit.TestDemo(run, &backend)
        for failure in report.failures[:min(report.failed, kit.MAX_FAILURES)] {
            testing.expectf(t, false, "frame %d: %s", failure.frame, failure.message)
        }
        testing.expect(t, report.finished)
    }
}

@(private="file")
asked_address, asked_room: [64]u8
@(private="file")
asked_lengths: [2]int

// The relay's two fields in the menu: what is typed reaches the driver, and the driver's reason is the notice. (A fake driver: relay_link tests the real one.)
@(test)
test_the_menu_types_the_relay_address_and_room :: proc(t: ^testing.T) {
    sync.guard(&one_game)
    state: kit.HeadlessState
    backend: kit.Backend
    kit.HeadlessInit(&backend, &state)
    relay_driver = {open_host = proc(address: string, room: string) -> (^p2p.Link, string) {
        asked_lengths = {copy(asked_address[:], address), copy(asked_room[:], room)}
        return nil, "fake: no relay here"
    }}
    defer { relay_driver = {}; relay_fields_set("", "") }
    relay_fields_set("", "")
    demo: kit.Demo = demo_coins
    demo.script = {
        kit.Wait(3),
        kit.Click({RELAY_HOST_BUTTON.x + 10, RELAY_HOST_BUTTON.y + 10}),
        kit.Wait(2),
        kit.Check(proc(ctx: ^kit.Context) -> bool { return string(game.notice[:game.notice_length]) == "type a room name first" }, "no room name: asked for one"),
        kit.Click({RELAY_ADDRESS_FIELD.x + 20, RELAY_ADDRESS_FIELD.y + 10}),
        kit.Wait(2),
        kit.Type("10.1.2.3:7000"),
        kit.Wait(20),
        kit.Click({RELAY_ROOM_FIELD.x + 20, RELAY_ROOM_FIELD.y + 10}),
        kit.Wait(2),
        kit.Type("lobby"),
        kit.Wait(10),
        kit.Wait(2),
        kit.Click({RELAY_HOST_BUTTON.x + 10, RELAY_HOST_BUTTON.y + 10}),
        kit.Wait(2),
        kit.Check(proc(ctx: ^kit.Context) -> bool {
            return string(asked_address[:asked_lengths[0]]) == "10.1.2.3:7000" && string(asked_room[:asked_lengths[1]]) == "lobby"
        }, "the driver got what was typed"),
        kit.Check(proc(ctx: ^kit.Context) -> bool { return string(game.notice[:game.notice_length]) == "fake: no relay here" && game.screen == .MENU }, "the driver's reason is shown"),
    }
    report: kit.Report = kit.TestDemo(demo, &backend)
    for failure in report.failures[:min(report.failed, kit.MAX_FAILURES)] {
        testing.expectf(t, false, "frame %d: %s", failure.frame, failure.message)
    }
    testing.expect(t, report.finished)
}

// A line between two links with delay and loss, on simulated time.
Datagram :: struct {
    arrives_ms: i64,
    length: int,
    data: [1400]byte,
}

End :: struct {
    line: ^Line,
    other: ^End,
    endpoint: net.Endpoint,
    queue: [256]Datagram,
    count: int,
}

Line :: struct {
    now: i64,
    delay_ms, loss_percent: int,
    state: u32,
    ends: [2]End,
}

line_send :: proc(user: rawptr, to: net.Endpoint, data: []byte) {
    from: ^End = cast(^End)user
    line: ^Line = from.line
    line.state = line.state * 1664525 + 1013904223
    if to != from.other.endpoint || int(line.state >> 16) % 100 < line.loss_percent || from.other.count >= len(from.other.queue) { return }
    slot: ^Datagram = &from.other.queue[from.other.count]
    from.other.count += 1
    slot.arrives_ms = line.now + i64(line.delay_ms + int(line.state >> 8) % 20)
    slot.length = copy(slot.data[:], data)
}

line_receive :: proc(user: rawptr, buffer: []byte) -> (length: int, from: net.Endpoint, ok: bool) {
    end: ^End = cast(^End)user
    for i in 0 ..< end.count {
        if end.queue[i].arrives_ms > end.line.now { continue }
        length = copy(buffer, end.queue[i].data[:end.queue[i].length])
        end.count -= 1
        end.queue[i] = end.queue[end.count]
        return length, end.other.endpoint, true
    }
    return
}

@(test)
test_a_guest_agrees_with_the_host_over_a_bad_line :: proc(t: ^testing.T) {
    line: ^Line = new(Line)
    defer free(line)
    line.delay_ms = 80
    host_link, guest_link: ^p2p.Link = new(p2p.Link), new(p2p.Link)
    defer { free(host_link); free(guest_link) }
    links: [2]^p2p.Link = {host_link, guest_link}
    for &end, i in line.ends {
        end.line = line
        end.endpoint = {address = net.IP4_Address{10, 0, 0, u8(i + 1)}, port = 4000 + i}
        end.other = &line.ends[1 - i]
        p2p.LinkInitTransport(links[i], {user = &end, send = line_send, receive = line_receive}, 4000 + i)
        p2p.LinkAddCandidate(links[i], end.endpoint)
    }
    p2p.LinkHost(host_link, "host")
    testing.expect(t, p2p.LinkJoin(guest_link, p2p.LinkMakeInvite(host_link), "guest", line.now))
    _, accepted := p2p.LinkAcceptReply(host_link, p2p.LinkMakeInvite(guest_link), line.now)
    testing.expect(t, accepted)

    hosting, joined: ^Session = new(Session), new(Session)
    defer { free(hosting); free(joined) }
    session_start(hosting, .HOST, host_link, 7)
    session_start(joined, .GUEST, guest_link, 1)

    step :: proc(line: ^Line, host_link, guest_link: ^p2p.Link, hosting, joined: ^Session, buttons: Buttons, frames: int) {
        for _ in 0 ..< frames {
            line.now += 16
            p2p.LinkUpdate(host_link, line.now)
            p2p.LinkUpdate(guest_link, line.now)
            session_update(hosting, {}, 1.0 / TICK, line.now)
            session_update(joined, buttons, 1.0 / TICK, line.now)
        }
    }
    step(line, host_link, guest_link, hosting, joined, {}, 120)
    testing.expect_value(t, joined.me, 1)
    start: [2]f32 = joined.predicted

    line.loss_percent = 10
    // the guest's own square moves in the very tick the key goes down, long before the host can have heard of it
    step(line, host_link, guest_link, hosting, joined, RIGHT, 1)
    testing.expect(t, joined.predicted.x > start.x)
    worst: f32
    for buttons in ([]Buttons{RIGHT, DOWN, LEFT, UP, RIGHT}) {
        for _ in 0 ..< 30 {
            step(line, host_link, guest_link, hosting, joined, buttons, 1)
            worst = max(worst, joined.correction)
        }
    }
    step(line, host_link, guest_link, hosting, joined, {}, 120)

    // no lost button: the host has the square exactly where the guest shows it, and no snapshot ever had to move it
    testing.expect_value(t, joined.predicted, hosting.match.players[1].position)
    testing.expectf(t, worst < 0.01, "a snapshot moved the square by %.2f", worst)
    testing.expect_value(t, session_position(joined, 0), hosting.match.players[0].position)
    testing.expect_value(t, joined.match.players[1].score, hosting.match.players[1].score)
    testing.expect(t, joined.snapshots > 100)

    // a hiccup leaves inputs waiting at the host (here: the guest runs four ticks at once); they must not stay a lag for the rest of the match
    line.loss_percent = 0
    session_update(joined, RIGHT, 4.0 / TICK, line.now)
    step(line, host_link, guest_link, hosting, joined, RIGHT, 20)
    worst = 0
    for _ in 0 ..< 300 {
        step(line, host_link, guest_link, hosting, joined, {}, 1)
        worst = max(worst, joined.correction)
    }
    waiting: u32 = hosting.remotes[0].newest - hosting.remotes[0].applied
    testing.expectf(t, waiting <= 1, "%d inputs still wait at the host five seconds later", waiting)
    testing.expectf(t, worst < 0.01, "catching up moved the square by %.2f", worst)
}

// What a guest or a host sends is not trusted: no message may hang, hurry or poison the other end.
@(test)
test_messages_of_the_other_side_are_checked :: proc(t: ^testing.T) {
    remote: ^Remote = new(Remote)
    defer free(remote)
    last: []byte = {0xFF, 0xFF, 0xFF, 0xFF, 0}      // the newest tick of all, no buttons: counting up to it never ended
    reader: serial.Reader
    serial.ReaderInit(&reader, last)
    input_read(remote, &reader)
    testing.expect_value(t, remote.newest, u32(0))

    // a guest that sends its ticks twice as fast as time runs does not move twice as fast
    session: ^Session = new(Session)
    defer free(session)
    session_start(session, .HOST, nil, 1)
    match_join(&session.match, 1)
    start: [2]f32 = session.match.players[1].position
    TICKS :: 300
    for tick in 1 ..= TICKS {
        remote.newest = u32(tick * 2)
        for &buttons in remote.buttons { buttons = LEFT if (tick / 30) % 2 == 0 else RIGHT }
        remote_move(remote, &session.match.players[1])
    }
    testing.expect(t, remote.applied <= TICKS + BURST)
    _ = start

    // numbers that are not places in the arena
    guest: ^Session = new(Session)
    defer free(guest)
    session_start(guest, .GUEST, nil, 1)
    for bad in ([?]f32{math.nan_f32(), math.inf_f32(1), -1e30, ARENA.x * 2}) {
        buffer: [512]byte
        writer: serial.Writer
        serial.WriterInit(&writer, buffer[:])
        serial.WriteU32(&writer, 10)
        serial.WriteU8(&writer, 1)
        serial.WriteU32(&writer, 0)
        for _ in 0 ..< COINS { serial.WriteF32(&writer, 10); serial.WriteF32(&writer, 10) }
        serial.WriteU16(&writer, 2)
        serial.WriteF32(&writer, bad)
        serial.WriteF32(&writer, 10)
        serial.WriteU16(&writer, 0)
        serial.ReaderInit(&reader, serial.WriterBytes(&writer))
        snapshot_read(guest, &reader)
        testing.expect_value(t, guest.snapshots, 0)
    }
}

@(test)
test_rollback_peers_play_the_same_match_over_a_bad_line :: proc(t: ^testing.T) {
    line: ^Line = new(Line)
    defer free(line)
    line.delay_ms = 80
    links: [2]^p2p.Link = {new(p2p.Link), new(p2p.Link)}
    defer { free(links[0]); free(links[1]) }
    for &end, i in line.ends {
        end.line = line
        end.endpoint = {address = net.IP4_Address{10, 0, 0, u8(i + 1)}, port = 4000 + i}
        end.other = &line.ends[1 - i]
        p2p.LinkInitTransport(links[i], {user = &end, send = line_send, receive = line_receive}, 4000 + i)
        p2p.LinkAddCandidate(links[i], end.endpoint)
    }
    p2p.LinkHost(links[0], "host")
    testing.expect(t, p2p.LinkJoin(links[1], p2p.LinkMakeInvite(links[0]), "guest", line.now))
    _, accepted := p2p.LinkAcceptReply(links[0], p2p.LinkMakeInvite(links[1]), line.now)
    testing.expect(t, accepted)
    for _ in 0 ..< 60 {
        line.now += 16
        p2p.LinkUpdate(links[0], line.now)
        p2p.LinkUpdate(links[1], line.now)
    }
    games: [2]^Rollback = {new(Rollback), new(Rollback)}
    defer { free(games[0]); free(games[1]) }
    roster: [p2p.MAX_PEERS]int
    testing.expect_value(t, rollback_start_host(games[0], links[0], 99, &roster), 2)
    testing.expect(t, rollback_start_guest(games[1], links[1], 99, 1, 2))
    line.loss_percent = 10
    // each side presses something else, changing every half second, so the guesses are often wrong
    pattern := [?]Buttons{RIGHT, DOWN, LEFT, UP, RIGHT | DOWN, LEFT | UP}
    for frame in 0 ..< 900 {
        line.now += 16
        p2p.LinkUpdate(links[0], line.now)
        p2p.LinkUpdate(links[1], line.now)
        rollback_update(games[0], pattern[(frame / 30) % len(pattern)], 0.016, line.now)
        rollback_update(games[1], pattern[(frame / 37 + 2) % len(pattern)], 0.016, line.now)
    }
    a, b := &games[0].sync, &games[1].sync
    confirmed: int = min(sim.SyncConfirmedTick(a), sim.SyncConfirmedTick(b))
    testing.expect(t, confirmed > 500, "most of the match is confirmed on both")
    hash_a, ok_a := sim.SyncHash(a, confirmed)
    hash_b, ok_b := sim.SyncHash(b, confirmed)
    testing.expect(t, ok_a && ok_b, "hashes in the ring")
    testing.expect_value(t, hash_a, hash_b)
    testing.expect(t, rollback_in_step(games[0]) && rollback_in_step(games[1]), "no desync reported")
    testing.expect(t, a.rollbacks > 0, "wrong guesses were rolled back")
    testing.expect_value(t, games[0].ignored + games[1].ignored, 0)
    start: [2]f32 = rollback_match(games[0]).players[0].position
    testing.expect(t, start != {} && rollback_match(games[0]).players[1].position != rollback_match(games[0]).players[0].position, "the squares moved")
}

@(test)
test_a_guest_learns_that_the_host_plays_rollback :: proc(t: ^testing.T) {
    line: ^Line = new(Line)
    defer free(line)
    line.delay_ms = 20
    links: [2]^p2p.Link = {new(p2p.Link), new(p2p.Link)}
    defer { free(links[0]); free(links[1]) }
    for &end, i in line.ends {
        end.line = line
        end.endpoint = {address = net.IP4_Address{10, 0, 0, u8(i + 1)}, port = 4000 + i}
        end.other = &line.ends[1 - i]
        p2p.LinkInitTransport(links[i], {user = &end, send = line_send, receive = line_receive}, 4000 + i)
        p2p.LinkAddCandidate(links[i], end.endpoint)
    }
    p2p.LinkHost(links[0], "host")
    testing.expect(t, p2p.LinkJoin(links[1], p2p.LinkMakeInvite(links[0]), "guest", line.now))
    _, accepted := p2p.LinkAcceptReply(links[0], p2p.LinkMakeInvite(links[1]), line.now)
    testing.expect(t, accepted)
    guest: ^Session = new(Session)
    defer free(guest)
    session_start(guest, .GUEST, links[1], 1)
    for _ in 0 ..< 60 {
        line.now += 16
        p2p.LinkUpdate(links[0], line.now)
        p2p.LinkUpdate(links[1], line.now)
    }
    testing.expect(t, !guest.rollback_asked)
    testing.expect(t, p2p.LinkSend(links[0], 0, {MESSAGE_ROLLBACK, 1, 2}, true, line.now))
    for _ in 0 ..< 30 {
        line.now += 16
        p2p.LinkUpdate(links[0], line.now)
        p2p.LinkUpdate(links[1], line.now)
        session_update(guest, {}, 0.016, line.now)
    }
    testing.expect(t, guest.rollback_asked, "the hello of the host switches the guest")
    testing.expect_value(t, guest.rollback_me, 1)
    testing.expect_value(t, guest.rollback_count, 2)
}

// Three players in a star: a host and two guests that each talk to the host only, over their own bad lines
Net3 :: struct {
    now: i64,
    delay_ms, loss_percent: int,
    state: u32,
    ends: [4]Net3End,
}

Net3End :: struct {
    world: ^Net3,
    endpoint: net.Endpoint,
    queue: [256]Net3Datagram,
    count: int,
}

Net3Datagram :: struct {
    arrives_ms: i64,
    length: int,
    from: net.Endpoint,
    data: [1400]byte,
}

net3_send :: proc(user: rawptr, to: net.Endpoint, data: []byte) {
    from: ^Net3End = cast(^Net3End)user
    world: ^Net3 = from.world
    world.state = world.state * 1664525 + 1013904223
    for &end in world.ends {
        if end.endpoint != to { continue }
        if int(world.state >> 16) % 100 < world.loss_percent || end.count >= len(end.queue) { return }
        slot: ^Net3Datagram = &end.queue[end.count]
        end.count += 1
        slot.from = from.endpoint
        slot.arrives_ms = world.now + i64(world.delay_ms + int(world.state >> 8) % 20)
        slot.length = copy(slot.data[:], data)
        return
    }
}

net3_receive :: proc(user: rawptr, buffer: []byte) -> (length: int, from: net.Endpoint, ok: bool) {
    end: ^Net3End = cast(^Net3End)user
    for i in 0 ..< end.count {
        if end.queue[i].arrives_ms > end.world.now { continue }
        length = copy(buffer, end.queue[i].data[:end.queue[i].length])
        from = end.queue[i].from
        end.count -= 1
        end.queue[i] = end.queue[end.count]
        return length, from, true
    }
    return
}

@(test)
test_rollback_three_players_play_the_same_match :: proc(t: ^testing.T) {
    world: ^Net3 = new(Net3)
    defer free(world)
    world.delay_ms = 60
    links: [3]^p2p.Link = {new(p2p.Link), new(p2p.Link), new(p2p.Link)}
    defer { free(links[0]); free(links[1]); free(links[2]) }
    for &end, i in world.ends[:len(links)] {
        end.world = world
        end.endpoint = {address = net.IP4_Address{10, 0, 0, u8(i + 1)}, port = 4000 + i}
        p2p.LinkInitTransport(links[i], {user = &end, send = net3_send, receive = net3_receive}, 4000 + i)
        p2p.LinkAddCandidate(links[i], end.endpoint)
    }
    p2p.LinkHost(links[0], "host")
    for guest in 1 ..= 2 {
        testing.expect(t, p2p.LinkJoin(links[guest], p2p.LinkMakeInvite(links[0]), "guest", world.now))
        _, accepted := p2p.LinkAcceptReply(links[0], p2p.LinkMakeInvite(links[guest]), world.now)
        testing.expect(t, accepted)
    }
    for _ in 0 ..< 120 {
        world.now += 16
        for link in links { p2p.LinkUpdate(link, world.now) }
    }
    games: [3]^Rollback = {new(Rollback), new(Rollback), new(Rollback)}
    defer { for game in games { free(game) } }
    roster: [p2p.MAX_PEERS]int
    testing.expect_value(t, rollback_start_host(games[0], links[0], 5, &roster), 3)
    // the guests learn their number from the host, as on the screen
    for player in roster {
        if player == 0 { continue }
        testing.expect(t, rollback_start_guest(games[player], links[player], 5, player, 3))
    }
    world.loss_percent = 8
    pattern := [?]Buttons{RIGHT, DOWN, LEFT, UP, RIGHT | DOWN, LEFT | UP}
    for frame in 0 ..< 1200 {
        world.now += 16
        for link in links { p2p.LinkUpdate(link, world.now) }
        for game, i in games { rollback_update(game, pattern[(frame / (25 + 7 * i) + i) % len(pattern)], 0.016, world.now) }
    }
    confirmed: int = 1 << 30
    for game in games { confirmed = min(confirmed, sim.SyncConfirmedTick(&game.sync)) }
    testing.expect(t, confirmed > 300, "most of the match is confirmed on all three")
    first, ok_first := sim.SyncHash(&games[0].sync, confirmed)
    testing.expect(t, ok_first, "the host holds the hash")
    for game in games[1:] {
        hash, ok := sim.SyncHash(&game.sync, confirmed)
        testing.expect(t, ok, "a guest holds the hash")
        testing.expect_value(t, hash, first)
    }
    for game in games { testing.expect(t, rollback_in_step(game), "no desync reported") }
    // all three squares moved and the guests' buttons reached everybody
    positions := rollback_match(games[0]).players
    testing.expect(t, positions[0].position != positions[1].position && positions[1].position != positions[2].position, "the squares moved apart")
}

// A third computer comes after the match began: the host tells it to watch, sends its checkpoint and the buttons since, and it ends in step with the two players
@(test)
test_rollback_a_late_guest_watches_then_plays :: proc(t: ^testing.T) {
    world: ^Net3 = new(Net3)
    defer free(world)
    world.delay_ms = 40
    links: [3]^p2p.Link = {new(p2p.Link), new(p2p.Link), new(p2p.Link)}
    defer { free(links[0]); free(links[1]); free(links[2]) }
    for &end, i in world.ends[:len(links)] {
        end.world = world
        end.endpoint = {address = net.IP4_Address{10, 0, 0, u8(i + 1)}, port = 4000 + i}
        p2p.LinkInitTransport(links[i], {user = &end, send = net3_send, receive = net3_receive}, 4000 + i)
        p2p.LinkAddCandidate(links[i], end.endpoint)
    }
    pump :: proc(world: ^Net3, links: [3]^p2p.Link) {
        world.now += 16
        for link in links { p2p.LinkUpdate(link, world.now) }
    }
    p2p.LinkHost(links[0], "host")
    testing.expect(t, p2p.LinkJoin(links[1], p2p.LinkMakeInvite(links[0]), "guest", world.now))
    _, accepted := p2p.LinkAcceptReply(links[0], p2p.LinkMakeInvite(links[1]), world.now)
    testing.expect(t, accepted)
    for _ in 0 ..< 120 { pump(world, links) }
    games: [3]^Rollback = {new(Rollback), new(Rollback), new(Rollback)}
    defer { for game in games { free(game) } }
    roster: [p2p.MAX_PEERS]int
    testing.expect_value(t, rollback_start_host(games[0], links[0], 5, &roster), 2)
    testing.expect(t, rollback_start_guest(games[1], links[1], 5, 1, 2))
    world.loss_percent = 5
    pattern := [?]Buttons{RIGHT, DOWN, LEFT, UP, RIGHT | DOWN, LEFT | UP}
    play :: proc(world: ^Net3, links: [3]^p2p.Link, games: [3]^Rollback, frames: int, from: int, pattern: []Buttons) {
        for frame in from ..< from + frames {
            pump(world, links)
            for game, i in games {
                if game.link == nil { continue }
                rollback_update(game, pattern[(frame / (25 + 7 * i) + i) % len(pattern)] if game.me >= 0 else Buttons(0), 0.016, world.now)
            }
        }
    }
    play(world, links, games, 800, 0, pattern[:])
    testing.expect(t, games[0].sync.chain_count >= 2, "the host holds a checkpoint")

    // the newcomer connects and the host tells it to watch
    testing.expect(t, p2p.LinkJoin(links[2], p2p.LinkMakeInvite(links[0]), "late", world.now))
    _, accepted = p2p.LinkAcceptReply(links[0], p2p.LinkMakeInvite(links[2]), world.now)
    testing.expect(t, accepted)
    for _ in 0 ..< 120 { pump(world, links) }
    testing.expect(t, rollback_start_spectator(games[2], links[2], 5, 2))
    play(world, links, games, 300, 800, pattern[:])
    testing.expect_value(t, games[2].join.state, sim_link.JoinState.DONE)
    // it asked to play when it was in step: from now on it is player 2 on every computer
    play(world, links, games, 900, 1100, pattern[:])
    for game in games { testing.expect_value(t, game.count, 3) }
    testing.expect_value(t, games[2].me, 2)
    testing.expect(t, rollback_match(games[0]).players[2].present, "the new player is in the match")
    confirmed: int = min(sim.SyncConfirmedTick(&games[0].sync), sim.SyncConfirmedTick(&games[1].sync), sim.SyncConfirmedTick(&games[2].sync))
    testing.expect(t, confirmed > 900, "the newcomer is as far as the players")
    first, ok_first := sim.SyncHash(&games[0].sync, confirmed)
    testing.expect(t, ok_first)
    for game in games[1:] {
        hash, ok := sim.SyncHash(&game.sync, confirmed)
        testing.expect(t, ok)
        testing.expect_value(t, hash, first)
    }
    for game in games { testing.expect(t, rollback_in_step(game), "no desync reported") }
    start := rollback_match(games[0]).players[2].position
    testing.expect(t, start != rollback_match(games[0]).players[1].position, "the new square is somewhere of its own")
    // the newcomer may be a few ticks behind the others, and a square moves meanwhile: same place within the steps of those ticks
    seen := rollback_match(games[2]).players[2].position
    testing.expect(t, abs(seen.x - start.x) < 30 && abs(seen.y - start.y) < 30, "the newcomer sees it where the host does")
}

// A guest leaves a match of three: the others go on without waiting for it, and a computer that comes later takes the free slot, not the one after the last
@(test)
test_rollback_a_player_leaves_and_a_newcomer_takes_the_slot :: proc(t: ^testing.T) {
    world: ^Net3 = new(Net3)
    defer free(world)
    world.delay_ms = 40
    links: [3]^p2p.Link = {new(p2p.Link), new(p2p.Link), new(p2p.Link)}
    defer { free(links[0]); free(links[1]); free(links[2]) }
    for &end, i in world.ends[:len(links)] {
        end.world = world
        end.endpoint = {address = net.IP4_Address{10, 0, 0, u8(i + 1)}, port = 4000 + i}
        p2p.LinkInitTransport(links[i], {user = &end, send = net3_send, receive = net3_receive}, 4000 + i)
        p2p.LinkAddCandidate(links[i], end.endpoint)
    }
    pump :: proc(world: ^Net3, links: [3]^p2p.Link) {
        world.now += 16
        for link in links { if link.open { p2p.LinkUpdate(link, world.now) } }
    }
    p2p.LinkHost(links[0], "host")
    for i in 1 ..< 3 {
        testing.expect(t, p2p.LinkJoin(links[i], p2p.LinkMakeInvite(links[0]), "guest", world.now))
        _, accepted := p2p.LinkAcceptReply(links[0], p2p.LinkMakeInvite(links[i]), world.now)
        testing.expect(t, accepted)
        for _ in 0 ..< 120 { pump(world, links) }
    }
    games: [3]^Rollback = {new(Rollback), new(Rollback), new(Rollback)}
    defer { for game in games { free(game) } }
    roster: [p2p.MAX_PEERS]int
    testing.expect_value(t, rollback_start_host(games[0], links[0], 5, &roster), 3)
    testing.expect(t, rollback_start_guest(games[1], links[1], 5, 1, 3))
    testing.expect(t, rollback_start_guest(games[2], links[2], 5, 2, 3))
    world.loss_percent = 5
    pattern := [?]Buttons{RIGHT, DOWN, LEFT, UP, RIGHT | DOWN, LEFT | UP}
    play :: proc(world: ^Net3, links: [3]^p2p.Link, games: [3]^Rollback, frames: int, from: int, pattern: []Buttons) {
        for frame in from ..< from + frames {
            pump(world, links)
            for game, i in games {
                if game.link == nil { continue }
                rollback_update(game, pattern[(frame / (25 + 7 * i) + i) % len(pattern)] if game.me >= 0 else Buttons(0), 0.016, world.now)
            }
        }
    }
    play(world, links, games, 800, 0, pattern[:])
    testing.expect_value(t, games[0].count, 3)

    // the guest of player 1 goes away; the others must not wait for it for ever
    p2p.LinkClose(links[1])
    games[1].link = nil
    waited_before: int = games[0].stalled
    play(world, links, games, 600, 800, pattern[:])
    for game in ([2]^Rollback{games[0], games[2]}) {
        testing.expect_value(t, game.count, 2)
        testing.expect(t, !rollback_match(game).players[1].present, "the square of the player that left is gone")
        testing.expect_value(t, game.sync.active, u32(0b101))
    }
    testing.expect(t, games[0].stalled - waited_before < 120, "the host did not wait for the guest that left")
    confirmed: int = min(sim.SyncConfirmedTick(&games[0].sync), sim.SyncConfirmedTick(&games[2].sync))
    testing.expect(t, confirmed > 1100, "the match goes on")
    first, ok_first := sim.SyncHash(&games[0].sync, confirmed)
    second, ok_second := sim.SyncHash(&games[2].sync, confirmed)
    testing.expect(t, ok_first && ok_second)
    testing.expect_value(t, second, first)

    // the same computer comes back as a newcomer: it watches, asks to play, and gets slot 1 again
    p2p.LinkInitTransport(links[1], {user = &world.ends[1], send = net3_send, receive = net3_receive}, 4001)
    p2p.LinkAddCandidate(links[1], world.ends[1].endpoint)
    testing.expect(t, p2p.LinkJoin(links[1], p2p.LinkMakeInvite(links[0]), "back", world.now))
    _, accepted := p2p.LinkAcceptReply(links[0], p2p.LinkMakeInvite(links[1]), world.now)
    testing.expect(t, accepted)
    for _ in 0 ..< 120 { pump(world, links) }
    testing.expect(t, rollback_start_spectator(games[1], links[1], 5, games[0].count, games[0].sync.active))
    play(world, links, games, 1300, 1400, pattern[:])
    play(world, links, games, 400, 2700, pattern[:])       // so that the tick compared is after the admission
    for game in games { testing.expect_value(t, game.count, 3) }
    testing.expect_value(t, games[1].me, 1)
    testing.expect(t, rollback_match(games[0]).players[1].present, "the newcomer has its square in the slot that was free")
    confirmed = min(sim.SyncConfirmedTick(&games[0].sync), sim.SyncConfirmedTick(&games[1].sync), sim.SyncConfirmedTick(&games[2].sync))
    first, ok_first = sim.SyncHash(&games[0].sync, confirmed)
    testing.expect(t, ok_first)
    for game in games[1:] {
        hash, ok := sim.SyncHash(&game.sync, confirmed)
        testing.expect(t, ok)
        testing.expect_value(t, hash, first)
    }
    for game in games { testing.expect(t, rollback_in_step(game), "no desync reported") }
}

// Two computers want to watch and play while the match runs, one is served first: the second asks while the first is admitted, and ends as a player too
@(test)
test_rollback_two_newcomers_one_after_the_other :: proc(t: ^testing.T) {
    world: ^Net3 = new(Net3)
    defer free(world)
    world.delay_ms = 40
    links: [4]^p2p.Link = {new(p2p.Link), new(p2p.Link), new(p2p.Link), new(p2p.Link)}
    defer { for link in links { free(link) } }
    for &end, i in world.ends[:len(links)] {
        end.world = world
        end.endpoint = {address = net.IP4_Address{10, 0, 0, u8(i + 1)}, port = 4000 + i}
        p2p.LinkInitTransport(links[i], {user = &end, send = net3_send, receive = net3_receive}, 4000 + i)
        p2p.LinkAddCandidate(links[i], end.endpoint)
    }
    pump :: proc(world: ^Net3, links: [4]^p2p.Link) {
        world.now += 16
        for link in links { p2p.LinkUpdate(link, world.now) }
    }
    connect :: proc(t: ^testing.T, world: ^Net3, links: [4]^p2p.Link, i: int) {
        testing.expect(t, p2p.LinkJoin(links[i], p2p.LinkMakeInvite(links[0]), "guest", world.now))
        _, accepted := p2p.LinkAcceptReply(links[0], p2p.LinkMakeInvite(links[i]), world.now)
        testing.expect(t, accepted)
    }
    p2p.LinkHost(links[0], "host")
    connect(t, world, links, 1)
    for _ in 0 ..< 120 { pump(world, links) }
    games: [4]^Rollback = {new(Rollback), new(Rollback), new(Rollback), new(Rollback)}
    defer { for game in games { free(game) } }
    roster: [p2p.MAX_PEERS]int
    testing.expect_value(t, rollback_start_host(games[0], links[0], 5, &roster), 2)
    testing.expect(t, rollback_start_guest(games[1], links[1], 5, 1, 2))
    world.loss_percent = 5
    pattern := [?]Buttons{RIGHT, DOWN, LEFT, UP, RIGHT | DOWN, LEFT | UP}
    play :: proc(world: ^Net3, links: [4]^p2p.Link, games: [4]^Rollback, frames: int, from: int, pattern: []Buttons) {
        for frame in from ..< from + frames {
            pump(world, links)
            for game, i in games {
                if game.link == nil { continue }
                rollback_update(game, pattern[(frame / (25 + 7 * i) + i) % len(pattern)] if game.me >= 0 else Buttons(0), 0.016, world.now)
            }
        }
    }
    play(world, links, games, 60, 0, pattern[:])
    // both come while the host has no checkpoint yet, so both ask again and again
    connect(t, world, links, 2)
    connect(t, world, links, 3)
    for _ in 0 ..< 120 { pump(world, links) }
    testing.expect(t, rollback_start_spectator(games[2], links[2], 5, 2))
    testing.expect(t, rollback_start_spectator(games[3], links[3], 5, 2))
    play(world, links, games, 3000, 60, pattern[:])
    for game in games { testing.expect_value(t, game.count, 4) }
    testing.expect(t, games[2].me >= 2 && games[3].me >= 2 && games[2].me != games[3].me, "each got a slot of its own")
    confirmed: int = min(sim.SyncConfirmedTick(&games[0].sync), sim.SyncConfirmedTick(&games[1].sync), sim.SyncConfirmedTick(&games[2].sync), sim.SyncConfirmedTick(&games[3].sync))
    first, ok_first := sim.SyncHash(&games[0].sync, confirmed)
    testing.expect(t, ok_first)
    for game in games[1:] {
        hash, ok := sim.SyncHash(&game.sync, confirmed)
        testing.expect(t, ok)
        testing.expect_value(t, hash, first)
        testing.expect_value(t, game.sync.active, games[0].sync.active)
    }
    for game in games { testing.expect(t, rollback_in_step(game), "no desync reported") }
}
