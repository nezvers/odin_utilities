package demo_common

// The networking of the game on top of a p2p.Link. The host is the referee: guests send it their buttons, it moves everybody and sends back where
// everything is. A guest does not wait for that to see its own square move (prediction), and draws the others a moment in the past so they move
// smoothly between two things it was told (interpolation).
//
// Both kinds of message are unreliable on purpose: a lost one is made up by the next, which is quicker than any resend. A guest repeats its last
// INPUT_REPEAT buttons in every message, so the host misses none.

import p2p ".."
import serial "../../binary_serialization"

INPUT_REPEAT :: 12              // buttons of the last ticks in every message: 200 ms of loss costs nothing
INPUT_KEPT :: 128               // a guest remembers this many ticks to replay (2 s of round trip)
SNAPSHOT_EVERY :: 2             // ticks: 30 a second
HISTORY :: 32                   // snapshots kept for the others to be drawn from
DRAIN_TICKS :: 30               // host: inputs that waited this long without the queue ever emptying are lag, not a buffer
BURST :: 16                     // host: how many ticks of a guest may be made up at once; over time it moves one a tick, however fast it sends
BEHIND :: f32(6)                // ticks the others are drawn in the past: three snapshots, so a late one does not stop them

MESSAGE_INPUT :: u8('I')        // newest tick u32, count u8, buttons of the ticks ending there (oldest first)
MESSAGE_ROLLBACK :: u8('R')     // host to guest, reliable: this game is played in the rollback mode (rollback.odin), switch: your player u8, players u8
MESSAGE_SNAPSHOT :: u8('S')     // host tick u32, your index u8, last of your ticks applied u32, coins, players

Mode :: enum {
    OFF,
    SOLO,                       // no network: a host nobody joined
    HOST,
    GUEST,
}

Snapshot :: struct {
    tick: u32,
    players: [MAX_PLAYERS]Player,
}

// What the host keeps of one guest.
Remote :: struct {
    buttons: [INPUT_KEPT]Buttons,       // by tick % INPUT_KEPT
    applied: u32,                       // the last tick of its that moved it
    newest: u32,                        // the last it sent
    low: u32,                           // the shortest the queue of its inputs was lately
    watched: u32,                       // ticks `low` has been looked for
    ahead: u32,                         // inputs applied beyond one a tick lately, at most BURST
}

Session :: struct {
    mode: Mode,
    link: ^p2p.Link,                    // the caller owns it; nil when solo
    match: Match,
    me: int,                            // my index in match.players, -1 until the first snapshot
    tick: u32,                          // host: its ticks; guest: the ticks it has predicted
    pending: f32,                       // time not yet turned into ticks

    // host
    remotes: [p2p.MAX_PEERS]Remote,

    // guest
    predicted: [2]f32,
    buttons: [INPUT_KEPT]Buttons,
    history: [HISTORY]Snapshot,
    history_count: int,
    newest: u32,                        // host tick of the newest snapshot
    shown: f32,                         // host tick the others are drawn at
    snapshots: int,                     // received
    rollback_asked: bool,               // the host said it plays in the rollback mode
    rollback_me: int,                   // and which player this guest is, of how many
    rollback_count: int,
    rollback_active: u32,               // the players of the match as a mask (a watcher: not always the first ones), 0: the first `rollback_count`
    correction: f32,                    // how far the last snapshot moved my square from where I had drawn it: 0 when prediction was right
}

session_start :: proc(session: ^Session, mode: Mode, link: ^p2p.Link, seed: u32) {
    session^ = {mode = mode, link = link, me = -1}
    match_init(&session.match, seed)
    if mode == .HOST || mode == .SOLO {
        session.me = 0
        match_join(&session.match, 0)
    }
}

// Call once a frame, after the link's own LinkUpdate: reads what arrived, then runs the ticks that `delta` seconds hold with these buttons.
session_update :: proc(session: ^Session, buttons: Buttons, delta: f32, now_ms: i64) {
    if session.mode == .OFF { return }
    if session.link != nil {
        session_receive(session)
    }
    session.pending += min(delta, 0.25)         // a hidden tab or a dragged window does not come back as hundreds of ticks
    for session.pending >= 1.0 / TICK {
        session.pending -= 1.0 / TICK
        if session.mode == .GUEST {
            guest_tick(session, buttons, now_ms)
        } else {
            host_tick(session, buttons, now_ms)
        }
    }
    if session.mode == .GUEST {
        // follow the newest snapshot at a distance, gently, so an early or late one does not make the others jump
        wanted: f32 = f32(session.newest) - BEHIND
        session.shown += delta * TICK
        session.shown += (wanted - session.shown) * 0.05
        if abs(wanted - session.shown) > 30 { session.shown = wanted }
    }
}

// Where to draw player `index`.
session_position :: proc(session: ^Session, index: int) -> [2]f32 {
    if session.mode != .GUEST { return session.match.players[index].position }
    if index == session.me { return session.predicted }
    // between the two snapshots around `shown`
    before, after: ^Snapshot
    for i in 0 ..< min(session.history_count, HISTORY) {
        snapshot: ^Snapshot = &session.history[i]
        if !snapshot.players[index].present { continue }
        if f32(snapshot.tick) <= session.shown && (before == nil || snapshot.tick > before.tick) { before = snapshot }
        if f32(snapshot.tick) > session.shown && (after == nil || snapshot.tick < after.tick) { after = snapshot }
    }
    if before == nil { return after.players[index].position if after != nil else session.match.players[index].position }
    if after == nil { return before.players[index].position }
    share: f32 = (session.shown - f32(before.tick)) / f32(after.tick - before.tick)
    return before.players[index].position + (after.players[index].position - before.players[index].position) * share
}

@(private)
host_tick :: proc(session: ^Session, buttons: Buttons, now_ms: i64) {
    session.tick += 1
    me: ^Player = &session.match.players[0]
    me.position = move(me.position, buttons)
    if session.link != nil {
        for &peer, i in session.link.peers {
            index: int = i + 1
            player: ^Player = &session.match.players[index]
            if peer.state != .CONNECTED {
                player^ = {}
                session.remotes[i] = {}
                continue
            }
            if !player.present {
                match_join(&session.match, index)
            }
            remote_move(&session.remotes[i], player)
        }
    }
    match_collect(&session.match)
    if session.link != nil && session.tick % SNAPSHOT_EVERY == 0 {
        for &peer, i in session.link.peers {
            if peer.state != .CONNECTED { continue }
            buffer: [p2p.MAX_PAYLOAD]byte
            p2p.LinkSend(session.link, i, snapshot_write(session, i, buffer[:]), false, now_ms)
        }
    }
}

// One host tick of one guest.
@(private)
remote_move :: proc(remote: ^Remote, player: ^Player) {
    remote.ahead -= min(remote.ahead, 1)        // a tick of time has passed
    // one input a tick as the guest made them; two when they have piled up (a burst after a hiccup), and once in a while when a
    // short queue never emptied: each tick left waiting there is 17 ms more before a key of the guest does anything
    waiting: u32 = remote.newest - remote.applied
    remote.low = waiting if remote.watched == 0 else min(remote.low, waiting)
    remote.watched += 1
    drain: bool
    if remote.watched >= DRAIN_TICKS {
        drain = remote.low > 1
        remote.watched = 0
    }
    for _ in 0 ..< (2 if waiting > 4 || drain else 1) {
        if remote.applied >= remote.newest || remote.ahead >= BURST { break }
        remote.ahead += 1
        remote.applied += 1
        player.position = move(player.position, remote.buttons[remote.applied % INPUT_KEPT])
    }
}

@(private)
snapshot_write :: proc(session: ^Session, peer: int, buffer: []byte) -> []byte {
    writer: serial.Writer
    serial.WriterInit(&writer, buffer)
    serial.WriteU8(&writer, MESSAGE_SNAPSHOT)
    serial.WriteU32(&writer, session.tick)
    serial.WriteU8(&writer, u8(peer + 1))
    serial.WriteU32(&writer, session.remotes[peer].applied)
    for coin in session.match.coins {
        serial.WriteF32(&writer, coin.x)
        serial.WriteF32(&writer, coin.y)
    }
    present: u16
    for player, i in session.match.players {
        if player.present { present |= 1 << uint(i) }
    }
    serial.WriteU16(&writer, present)
    for player in session.match.players {
        if !player.present { continue }
        serial.WriteF32(&writer, player.position.x)
        serial.WriteF32(&writer, player.position.y)
        serial.WriteU16(&writer, player.score)
    }
    return serial.WriterBytes(&writer)
}

@(private)
guest_tick :: proc(session: ^Session, buttons: Buttons, now_ms: i64) {
    if session.me < 0 { return }                // not told who I am yet
    session.tick += 1
    session.buttons[session.tick % INPUT_KEPT] = buttons
    session.predicted = move(session.predicted, buttons)
    count: u32 = min(session.tick, INPUT_REPEAT)
    buffer: [8 + INPUT_REPEAT]byte
    writer: serial.Writer
    serial.WriterInit(&writer, buffer[:])
    serial.WriteU8(&writer, MESSAGE_INPUT)
    serial.WriteU32(&writer, session.tick)
    serial.WriteU8(&writer, u8(count))
    for tick := session.tick - count + 1; tick <= session.tick; tick += 1 {
        serial.WriteU8(&writer, u8(session.buttons[tick % INPUT_KEPT]))
    }
    p2p.LinkSend(session.link, 0, serial.WriterBytes(&writer), false, now_ms)
}

@(private)
session_receive :: proc(session: ^Session) {
    message: [p2p.MAX_PAYLOAD]byte
    for {
        peer, length, ok := p2p.LinkReceive(session.link, message[:])
        if !ok { break }
        reader: serial.Reader
        serial.ReaderInit(&reader, message[:length])
        kind: u8 = serial.ReadU8(&reader)
        if kind == MESSAGE_INPUT && session.mode == .HOST {
            input_read(&session.remotes[peer], &reader)
        } else if kind == MESSAGE_ROLLBACK && session.mode == .GUEST {
            session.rollback_me = int(serial.ReadU8(&reader))
            session.rollback_count = int(serial.ReadU8(&reader))
            session.rollback_asked = serial.ReaderOk(&reader)
            active: u32 = u32(serial.ReadU8(&reader))
            session.rollback_active = active if serial.ReaderOk(&reader) else 0
        } else if kind == MESSAGE_SNAPSHOT && session.mode == .GUEST {
            snapshot_read(session, &reader)
        }
    }
}

@(private)
input_read :: proc(remote: ^Remote, reader: ^serial.Reader) {
    newest: u32 = serial.ReadU32(reader)
    count: u32 = u32(serial.ReadU8(reader))
    if !serial.ReaderOk(reader) || count == 0 || count > INPUT_REPEAT || count > newest || newest <= remote.newest { return }
    first: u32 = newest - count + 1
    for offset in 0 ..< count {                 // not `tick <= newest`: that never ends for the largest tick
        tick: u32 = first + offset
        buttons: Buttons = Buttons(serial.ReadU8(reader))
        if tick > remote.newest && serial.ReaderOk(reader) {
            remote.buttons[tick % INPUT_KEPT] = buttons
        }
    }
    if !serial.ReaderOk(reader) { return }
    // more was lost than a message repeats (or the guest is far ahead): skip what is gone
    if first > remote.applied + 1 && (remote.newest == 0 || first > remote.newest + 1) {
        remote.applied = first - 1
    }
    remote.newest = newest
}

// A place a square or a coin can be: not outside the arena, and not "not a number" (which every comparison refuses).
@(private)
in_arena :: proc(position: [2]f32) -> bool {
    return position.x >= 0 && position.x <= ARENA.x && position.y >= 0 && position.y <= ARENA.y
}

@(private)
snapshot_read :: proc(session: ^Session, reader: ^serial.Reader) {
    snapshot: Snapshot
    snapshot.tick = serial.ReadU32(reader)
    me: int = int(serial.ReadU8(reader))
    applied: u32 = serial.ReadU32(reader)
    coins: [COINS][2]f32
    for &coin in coins {
        coin.x = serial.ReadF32(reader)
        coin.y = serial.ReadF32(reader)
    }
    present: u16 = serial.ReadU16(reader)
    for &player, i in snapshot.players {
        if present & (1 << uint(i)) == 0 { continue }
        player.present = true
        player.position.x = serial.ReadF32(reader)
        player.position.y = serial.ReadF32(reader)
        player.score = serial.ReadU16(reader)
    }
    // a host is another person's program: its numbers go into prediction and drawing
    for coin in coins {
        if !in_arena(coin) { return }
    }
    for player in snapshot.players {
        if player.present && !in_arena(player.position) { return }
    }
    // unreliable: it can be damaged in shape by an old version, or arrive after a newer one
    if !serial.ReaderOk(reader) || me < 1 || me >= MAX_PLAYERS || !snapshot.players[me].present || snapshot.tick <= session.newest { return }

    session.newest = snapshot.tick
    session.history[session.history_count % HISTORY] = snapshot
    session.history_count += 1
    session.snapshots += 1
    session.match.players = snapshot.players
    session.match.coins = coins

    // my square: where the host had it after my tick `applied`, then my later ticks again
    position: [2]f32 = snapshot.players[me].position
    if session.me < 0 {
        session.me = me
        session.shown = f32(snapshot.tick) - BEHIND
        session.predicted = position
        return
    }
    if session.tick - applied < INPUT_KEPT {
        for tick := applied + 1; tick <= session.tick; tick += 1 {
            position = move(position, session.buttons[tick % INPUT_KEPT])
        }
    }
    moved: [2]f32 = position - session.predicted
    session.correction = abs(moved.x) + abs(moved.y)
    session.predicted = position
}
