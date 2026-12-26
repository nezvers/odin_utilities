package demo_common

// Coin grab a second way: no referee for the rules. Every computer runs the whole match from the same buttons (peer_to_peer/sim_sync), guesses the buttons it has not heard yet as the
// last it saw and goes back and plays on when a real button differs from the guess. Nobody waits for the network to see their own square move, a late button costs a re-simulation
// of a few ticks instead of a correction of a prediction, and all end with the same bits (checked by a world hash in every packet). The rules are the ones of match.odin: `move` is
// the same arithmetic (plain f32 + * and a clamp, the same bits on every machine, see SIMULATION_SYNC.md).
//
// Up to ROLLBACK_PLAYERS players, fixed when the host presses Start (a late join needs a checkpoint, `SyncJoin`, whose messages are not written). The host is player 0 and the
// middle of a star: each guest talks to the host only, and the host forwards what it knows of the others as if it were its own buttons (the masks of its `SyncNet` for that
// guest hold every other player). That makes the host wait for the slowest guest before it sends a tick on, which is the price of a star.

import "core:encoding/endian"
import "core:mem"
import p2p ".."
import sim "../sim_sync"
import sim_link "../sim_sync_link"

ROLLBACK_PLAYERS :: 4           // the most a match holds
ROLLBACK_RING :: 64             // ticks that can be rolled back to: about a second
ROLLBACK_SEED :: u32(7)         // everybody starts from the same coins
ROLLBACK_DELAY :: 3             // ticks between a key press and its effect on all screens at the start, then the peers say how late the buttons come and it follows (1 to ROLLBACK_DELAY_MAX)
ROLLBACK_DELAY_MAX :: 12        // 200 ms
ROLLBACK_BUDGET :: 8            // ticks one rollback may play again before the delay grows
ROLLBACK_AHEAD :: 10            // ticks the match may run ahead of the confirmed ones: the faster computer waits, so the clocks stay together

RollbackSync :: sim.Sync(Match, Buttons, ROLLBACK_PLAYERS, ROLLBACK_RING)

Rollback :: struct {
    sync:     RollbackSync,
    nets:     [p2p.MAX_PEERS]sim.SyncNet,   // by the link's peer index; a guest has one (the host), the host one per guest
    link:     ^p2p.Link,
    me:       int,                  // the player: 0 the first host, 1.. the guests in the order they connected
    is_host:  bool,                 // this computer is the middle of the star (player 0 at the start; after a handoff a guest)
    host_player: int,               // the player that hosts now
    following: bool,                // guest: the host is gone, waiting for the new one (rollback_follow)
    successor: int,                 // guest: the player the host named to take over when it leaves, plus one (0: none named)
    successor_token: [32]u8,        // the one time token for that (relay_link/match.odin claims with it)
    hello_sent: bool,               // guest: told the new host which player it is
    hello:    [p2p.MAX_PEERS]int,   // new host: the player a connected peer said it is, plus one (0: nothing said)
    handoff:  bool,                 // new host: guests are still reporting (rollback_become_host)
    handoff_tick: int,
    handoff_leaver: int,
    handoff_world: Match,
    count:    int,                  // players in the match
    peer:     int,                  // the link's index of the host (guest) or of the first guest (host): what the panel shows
    pending:  f32,                  // time not yet turned into ticks
    delay:    int,                  // ticks between a press and its effect, now
    stalled:  int,                  // ticks that waited for the others' buttons
    ignored:  int,                  // messages that were not for this
    // late join (sim_sync_link/join.odin): the host is every newcomer's donor, a newcomer watches (me = -1) until it is in step
    join:         sim_link.Join,
    join_world:   Match,
    join_scratch: [64]byte,
    known:        [p2p.MAX_PEERS]bool,  // host: the peers that were told what they are (player or spectator)
    rejoin_at:    i64,              // spectator: when to ask again after a refusal (the host has no checkpoint in the first 300 ticks)
    asked:        bool,             // spectator: the request to play was sent
    want_peer:    int,              // host: the spectator that asked to play (a link peer index), -1: none
    admit:        rollback_admit,   // guest: the host's ADMIT that is waiting to be applied after the pump
    admit_world:  Match,
}

// The reliable messages of a spectator that wants to play: WANT_PLAY (to the host); ADMIT (host to everybody): player u8, link id of the admitted u32, tick i32 (the world after
// it is the common start), the world with the new player in it
MESSAGE_WANT_PLAY :: u8('Q')
MESSAGE_ADMIT :: u8('A')
MESSAGE_HELLO :: u8('H')         // guest to its new host after a handoff, reliable: the player it is
MESSAGE_MIGRATE :: u8('M')       // the new host to a guest, reliable: the player that left (the old host) u8, the player that hosts now u8, tick i32, the world after it without the leaver
MESSAGE_HANDOVER :: u8('O')      // host to everybody, reliable, before it leaves on purpose: the player that hosts next u8, the relay's one time token for it (32 bytes)
MESSAGE_LEAVE :: u8('D')         // host to everybody, reliable: player u8, tick i32, the world after that tick without the player

@(private)
rollback_admit :: struct {
    pending: bool,
    leaving: bool,          // MESSAGE_LEAVE: the player goes, the world is the one without it
    migrating: bool,        // MESSAGE_MIGRATE: a leave that also changes who hosts
    player:  int,
    id:      u32,
    tick:    int,
}

ROLLBACK_SPECTATOR :: 255       // the "player" of MESSAGE_ROLLBACK for a guest that came after the start

// A world hash of the fields: the structs have padding, whose bytes nothing keeps equal on two computers
@(private)
rollback_hash :: proc(match: ^Match) -> u64 {
    hash: u64 = 0xcbf29ce484222325
    mix :: proc(hash: ^u64, value: u64) { hash^ = (hash^ ~ value) * 0x100000001b3 }
    mix(&hash, u64(match.random))
    for coin in match.coins {
        mix(&hash, u64(transmute(u32)coin.x))
        mix(&hash, u64(transmute(u32)coin.y))
    }
    for player in match.players {
        mix(&hash, u64(player.present))
        mix(&hash, u64(transmute(u32)player.position.x))
        mix(&hash, u64(transmute(u32)player.position.y))
        mix(&hash, u64(player.score))
    }
    return hash
}

// One tick of the match from the buttons of all players: what `host_tick` does for everybody, in one place for every end
@(private)
rollback_step :: proc(match: ^Match, buttons: ^[ROLLBACK_PLAYERS]Buttons) {
    for &player, i in match.players[:ROLLBACK_PLAYERS] {
        if player.present { player.position = move(player.position, buttons[i]) }
    }
    match_collect(match)
}

@(private)
rollback_begin :: proc(game: ^Rollback, link: ^p2p.Link, me: int, count: int, seed: u32) {
    game^ = {link = link, me = me, count = count, peer = -1, delay = ROLLBACK_DELAY, want_peer = -1}
    match: Match
    match_init(&match, seed)
    for i in 0 ..< count { match_join(&match, i) }
    sim.SyncInit(&game.sync, match, rollback_step)
    game.sync.hash = rollback_hash
    game.sync.max_ahead = ROLLBACK_AHEAD
    game.sync.active = u32(1 << uint(count)) - 1
    for &net in game.nets { sim.SyncNetInit(&net, 0, 0) }
    sim_link.JoinInit(&game.join, &game.join_world, game.join_scratch[:])
    // the ticks before the first button can reach the others: nobody pressed anything (a spectator takes everything from its donor)
    if me < 0 { return }
    for tick in 0 ..< ROLLBACK_DELAY {
        for player in 0 ..< count { sim.SyncInput(&game.sync, player, tick, {}) }
    }
}

// A guest that came after the start: no player, takes the host's checkpoint and the inputs since, then watches. `count` players are in the match.
rollback_start_spectator :: proc(game: ^Rollback, link: ^p2p.Link, seed: u32, count: int, active: u32 = 0) -> bool {
    if count < 1 || count > ROLLBACK_PLAYERS { return false }
    rollback_begin(game, link, -1, count, seed)
    if active != 0 { game.sync.active = active }       // players that left leave gaps
    for &peer, i in link.peers {
        if peer.state == .CONNECTED { game.peer = i }
    }
    if game.peer < 0 { return false }
    sim.SyncNetInit(&game.nets[game.peer], 0, game.sync.active)
    sim_link.JoinStart(&game.join, game.peer, 0)
    return true
}

// The host: every guest connected to `link` plays, in the order of the link's peer list (the guest of the first peer is player 1). Returns the number of players, 0: no guest
// (a match needs two). `roster` gets, per link peer, the player that guest is (0: not playing). The Rollback is big: allocate it, never put it on the stack.
rollback_start_host :: proc(game: ^Rollback, link: ^p2p.Link, seed: u32, roster: ^[p2p.MAX_PEERS]int) -> int {
    count: int = 1
    roster^ = {}
    for &peer, i in link.peers {
        if peer.state == .CONNECTED && count < ROLLBACK_PLAYERS {
            roster[i] = count
            count += 1
        }
    }
    if count < 2 { return 0 }
    rollback_begin(game, link, 0, count, seed)
    game.is_host = true
    active: u32 = game.sync.active
    for player, peer in roster {
        if player == 0 { continue }
        if game.peer < 0 { game.peer = peer }
        // this guest sends its own buttons; the host sends its own and forwards the other guests'
        sim.SyncNetInit(&game.nets[peer], active & ~u32(1 << uint(player)), u32(1 << uint(player)))
        game.known[peer] = true
    }
    return count
}

// A guest, told by the host which player it is and how many play. `link` is connected to the host.
rollback_start_guest :: proc(game: ^Rollback, link: ^p2p.Link, seed: u32, me: int, count: int) -> bool {
    if me < 1 || me >= count || count > ROLLBACK_PLAYERS { return false }
    rollback_begin(game, link, me, count, seed)
    for &peer, i in link.peers {
        if peer.state == .CONNECTED { game.peer = i }
    }
    if game.peer < 0 { return false }
    sim.SyncNetInit(&game.nets[game.peer], u32(1 << uint(me)), game.sync.active & ~u32(1 << uint(me)))
    return true
}

// The host: a guest that connected after Start is told to watch, and the packets for it carry every player's buttons
@(private)
rollback_welcome :: proc(game: ^Rollback, now_ms: i64) {
    for i in 0 ..< p2p.MAX_PEERS {
        if game.link.peers[i].state != .CONNECTED || game.known[i] { continue }
        game.known[i] = true
        sim.SyncNetInit(&game.nets[i], game.sync.active, 0)
        p2p.LinkSend(game.link, i, {MESSAGE_ROLLBACK, ROLLBACK_SPECTATOR, u8(game.count), u8(game.sync.active)}, true, now_ms)
    }
}

@(private)
rollback_other :: proc(user: rawptr, peer: int, message: []byte) {
    game := cast(^Rollback)user
    if len(message) == 0 { return }
    if message[0] == MESSAGE_WANT_PLAY && game.is_host {
        game.want_peer = peer
    } else if message[0] == MESSAGE_ROLLBACK && game.following && game.me < 0 && len(message) == 4 && message[1] == ROLLBACK_SPECTATOR {
        // a watcher whose host changed: the new host welcomes it like any newcomer, it takes the world again
        game.following, game.peer = false, peer
        game.count = int(message[2])
        game.sync.active = u32(message[3])
        sim.SyncNetInit(&game.nets[peer], 0, game.sync.active)
        sim_link.JoinStart(&game.join, peer, 0)
    } else if message[0] == MESSAGE_HELLO && game.is_host && game.handoff && len(message) == 2 {
        game.hello[peer] = int(message[1]) + 1
    } else if message[0] == MESSAGE_HANDOVER && !game.is_host && peer == game.peer && len(message) == 2 + 32 && int(message[1]) < ROLLBACK_PLAYERS {
        game.successor = int(message[1]) + 1
        mem.copy(&game.successor_token, &message[2], 32)
    } else if message[0] == MESSAGE_MIGRATE && !game.is_host && game.following && len(message) == 10 + size_of(Match) && !game.admit.pending {
        game.admit = {pending = true, leaving = true, migrating = true, player = int(message[1]), id = u32(message[2]), tick = int(i32(endian.unchecked_get_u32le(message[6:])))}
        mem.copy(&game.admit_world, &message[10], size_of(Match))
    } else if message[0] == MESSAGE_ADMIT && !game.is_host && peer == game.peer && len(message) == 10 + size_of(Match) && !game.admit.pending {
        game.admit = {pending = true, leaving = false, player = int(message[1]), id = endian.unchecked_get_u32le(message[2:]), tick = int(i32(endian.unchecked_get_u32le(message[6:])))}
        mem.copy(&game.admit_world, &message[10], size_of(Match))
    } else if message[0] == MESSAGE_LEAVE && !game.is_host && peer == game.peer && len(message) == 10 + size_of(Match) && !game.admit.pending {
        game.admit = {pending = true, leaving = true, player = int(message[1]), tick = int(i32(endian.unchecked_get_u32le(message[6:])))}
        mem.copy(&game.admit_world, &message[10], size_of(Match))
    }
}

// Every end, at the same moment of the match: the world after `tick` with `player` in it is the new start, the players are one more, and the masks of the packets follow. `id` is
// the link id of the computer that plays it now (it was watching).
@(private)
rollback_apply :: proc(game: ^Rollback, player: int, id: u32, tick: int, world: ^Match) {
    bit := u32(1 << uint(player))
    sim.SyncAdmit(&game.sync, tick, world, player)
    game.count += 1
    active := game.sync.active
    if game.is_host {
        for i in 0 ..< p2p.MAX_PEERS {
            net := &game.nets[i]
            if game.link.peers[i].state == .CONNECTED && game.link.peers[i].id == id {
                sim.SyncNetAdmitted(net, tick, active & ~bit, bit)
            } else if net.their_mask != 0 {
                sim.SyncNetAdmitted(net, tick, net.our_mask | bit, net.their_mask)
            } else if net.our_mask != 0 {
                sim.SyncNetAdmitted(net, tick, active, 0)
            }
        }
        return
    }
    net := &game.nets[game.peer]
    if game.me < 0 && id == game.link.id {
        game.me = player
        sim.SyncNetAdmitted(net, tick, bit, active & ~bit)
        // the inputs of the ticks before the first it presses are nothing: the others wait for them
        for t in tick + 1 ..= tick + game.delay { sim.SyncInput(&game.sync, player, t, {}) }
    } else {
        sim.SyncNetAdmitted(net, tick, net.our_mask, net.their_mask | bit)
    }
}

// Every end, at the same moment of the match: `player` is gone, the world after `tick` without it is the new start, and the masks of the packets follow.
@(private)
rollback_apply_leave :: proc(game: ^Rollback, player: int, tick: int, world: ^Match) {
    bit := u32(1 << uint(player))
    sim.SyncRelease(&game.sync, tick, world, player)
    game.count -= 1
    active := game.sync.active
    if game.is_host {
        for i in 0 ..< p2p.MAX_PEERS {
            net := &game.nets[i]
            if net.their_mask & bit != 0 {
                sim.SyncNetInit(net, 0, 0)       // the leaver: nothing is sent to it any more
            } else if net.their_mask != 0 {
                sim.SyncNetAdmitted(net, tick, net.our_mask & ~bit, net.their_mask)
            } else if net.our_mask != 0 {
                sim.SyncNetAdmitted(net, tick, active, 0)
            }
        }
        if game.nets[game.peer].their_mask == 0 {        // what the panel shows: the first guest that still plays
            for i in 0 ..< p2p.MAX_PEERS {
                if game.nets[i].their_mask != 0 { game.peer = i; break }
            }
        }
        return
    }
    net := &game.nets[game.peer]
    sim.SyncNetAdmitted(net, tick, net.our_mask, net.their_mask & ~bit)
}

// A watcher that has not taken the host's checkpoint yet: the host offers it only from a tick after the event (it drops the older one), so the world it gets holds the event already.
// What it has to follow itself is who takes part: the players and the masks of its packets.
@(private)
rollback_note_event :: proc(game: ^Rollback) {
    bit := u32(1 << uint(game.admit.player))
    if game.admit.leaving {
        game.sync.active &= ~bit
        game.count -= 1
    } else {
        game.sync.active |= bit
        game.count += 1
    }
    net := &game.nets[game.peer]
    net.their_mask = game.sync.active
}

// The host: a guest that is no longer connected leaves the match. The world after the confirmed tick loses its player and goes to everybody, then the host applies it too.
@(private)
rollback_release_host :: proc(game: ^Rollback, now_ms: i64) {
    for i in 0 ..< p2p.MAX_PEERS {
        if !game.known[i] || game.link.peers[i].state == .CONNECTED { continue }
        if game.nets[i].their_mask == 0 {
            // a watcher, or one that never played: forget it, the index may be a newcomer's later
            game.known[i] = false
            sim.SyncNetInit(&game.nets[i], 0, 0)
            if game.want_peer == i { game.want_peer = -1 }
            continue
        }
        if game.join.serving { return }                  // the same rule as for an admission: a newcomer's replay would miss it
        tick := sim.SyncConfirmedTick(&game.sync)
        world: Match
        if tick < 0 || !sim.SyncCheckpoint(&game.sync, tick, &world) { return }
        player := 0
        for game.nets[i].their_mask & u32(1 << uint(player)) == 0 { player += 1 }
        match_leave(&world, player)
        message: [10 + size_of(Match)]byte
        message[0], message[1] = MESSAGE_LEAVE, u8(player)
        endian.unchecked_put_u32le(message[6:], u32(i32(tick)))
        mem.copy(&message[10], &world, size_of(Match))
        for j in 0 ..< p2p.MAX_PEERS {
            if game.link.peers[j].state == .CONNECTED { p2p.LinkSend(game.link, j, message[:], true, now_ms) }
        }
        rollback_apply_leave(game, player, tick, &world)
        game.known[i] = false
        return                                           // one at a time: the next call takes the next
    }
}

// The host: a spectator asked to play. The world after the confirmed tick gets the new player and goes to everybody, then the host applies it too.
@(private)
rollback_admit_host :: proc(game: ^Rollback, now_ms: i64) {
    peer := game.want_peer
    if peer < 0 { return }
    if game.join.serving { return }                  // a newcomer is still taking the checkpoint: its replay would miss the admission, ask again later
    game.want_peer = -1
    if game.count >= ROLLBACK_PLAYERS || game.nets[peer].their_mask != 0 || game.link.peers[peer].state != .CONNECTED { return }
    tick := sim.SyncConfirmedTick(&game.sync)
    world: Match
    if tick < 0 || !sim.SyncCheckpoint(&game.sync, tick, &world) { game.want_peer = peer; return }
    player := 0
    for game.sync.active & u32(1 << uint(player)) != 0 { player += 1 }      // the lowest free slot: players that left made gaps
    match_join(&world, player)
    message: [10 + size_of(Match)]byte
    message[0], message[1] = MESSAGE_ADMIT, u8(player)
    id := game.link.peers[peer].id
    endian.unchecked_put_u32le(message[2:], id)
    endian.unchecked_put_u32le(message[6:], u32(i32(tick)))
    mem.copy(&message[10], &world, size_of(Match))
    for i in 0 ..< p2p.MAX_PEERS {
        if game.link.peers[i].state == .CONNECTED { p2p.LinkSend(game.link, i, message[:], true, now_ms) }
    }
    rollback_apply(game, player, id, tick, &world)
}

// ---- handoff: the host is gone for good (the relay room hands over, see relay_link: a guest claims it). The elected guest becomes the middle of a new star on a NEW Link, the others
// follow it onto theirs; everybody continues from one world, the one after the new host's confirmed tick without the player that left. Each guest says which player it is
// (MESSAGE_HELLO), the new host answers with MESSAGE_MIGRATE and from then on the packets flow as in a match that started with this host.

// Guest: the host's peer is not connected any more (silence, a goodbye, a lost relay)
rollback_host_lost :: proc(game: ^Rollback) -> bool {
    if game.is_host || game.peer < 0 || game.following { return false }
    return game.link.peers[game.peer].state != .CONNECTED
}

// The player that hosts next: the lowest one that plays and is not the host that went (every guest works it out alone, the same answer)
rollback_next_host :: proc(game: ^Rollback) -> int {
    for player in 0 ..< ROLLBACK_PLAYERS {
        if player != game.host_player && game.sync.active & u32(1 << uint(player)) != 0 { return player }
    }
    return -1
}

// The `turn`-th player in line to host (0 is `rollback_next_host`): a successor that does not answer is passed over by the next one. The last in line stays last.
rollback_nth_host :: proc(game: ^Rollback, turn: int) -> int {
    found: int = -1
    seen: int
    for player in 0 ..< ROLLBACK_PLAYERS {
        if player == game.host_player || game.sync.active & u32(1 << uint(player)) == 0 { continue }
        found = player
        if seen == turn { return found }
        seen += 1
    }
    return found
}

// The elected guest: the old host leaves the match at its confirmed tick and `link` (a new Link, hosting) is the middle of the star from now on. Guests that connect to it report
// with MESSAGE_HELLO and get the world. false: no checkpoint of the confirmed tick yet (try again).
rollback_become_host :: proc(game: ^Rollback, link: ^p2p.Link) -> bool {
    if game.is_host || game.me < 0 { return false }
    tick := sim.SyncConfirmedTick(&game.sync)
    world: Match
    if tick < 0 || !sim.SyncCheckpoint(&game.sync, tick, &world) { return false }
    leaver := game.host_player
    match_leave(&world, leaver)
    sim.SyncRelease(&game.sync, tick, &world, leaver)
    game.count -= 1
    game.link, game.is_host, game.host_player = link, true, game.me
    game.following, game.handoff = false, true
    game.handoff_tick, game.handoff_world, game.handoff_leaver = tick, world, leaver
    game.peer, game.want_peer, game.hello, game.known = -1, -1, {}, {}
    game.admit = {}
    for &net in game.nets { sim.SyncNetInit(&net, 0, 0) }
    sim_link.JoinInit(&game.join, &game.join_world, game.join_scratch[:])
    return true
}

// The host names who hosts after it (a graceful leave): `token` is the relay's one time authorization for that player. Everybody learns it before the host goes, so the guests
// do not elect anybody else and the named one does not wait for a silence. false: not the host, or a player that does not play.
rollback_handover :: proc(game: ^Rollback, player: int, token: []u8, now_ms: i64) -> bool {
    if !game.is_host || len(token) != 32 || player < 1 || player >= ROLLBACK_PLAYERS || game.sync.active & u32(1 << uint(player)) == 0 { return false }
    message: [34]u8
    message[0], message[1] = MESSAGE_HANDOVER, u8(player)
    copy(message[2:], token)
    for i in 0 ..< p2p.MAX_PEERS {
        if game.link.peers[i].state == .CONNECTED { p2p.LinkSend(game.link, i, message[:], true, now_ms) }
    }
    return true
}

// A guest that is not the new host: `link` is a new Link (joining the new host). Nothing is sent or waited for until the new host's MESSAGE_MIGRATE has been applied.
rollback_follow :: proc(game: ^Rollback, link: ^p2p.Link) -> bool {
    if game.is_host { return false }
    game.link, game.following, game.hello_sent = link, true, false
    game.peer, game.admit, game.asked = -1, {}, false
    for &net in game.nets { sim.SyncNetInit(&net, 0, 0) }
    sim_link.JoinInit(&game.join, &game.join_world, game.join_scratch[:])
    return true
}

// Guest, each tick while following: tell the new host who we are as soon as it is connected
@(private)
rollback_follow_step :: proc(game: ^Rollback, now_ms: i64) {
    if game.hello_sent || game.me < 0 { return }       // a spectator waits to be welcomed instead (rollback_other)
    for i in 0 ..< p2p.MAX_PEERS {
        if game.link.peers[i].state != .CONNECTED { continue }
        game.peer = i
        game.hello_sent = true
        p2p.LinkSend(game.link, i, {MESSAGE_HELLO, u8(game.me)}, true, now_ms)
        return
    }
}

// New host, each tick while guests are still reporting: the world goes to each that said who it is, and its packets start
@(private)
rollback_handoff_host :: proc(game: ^Rollback, now_ms: i64) {
    active := game.sync.active
    reported: int
    for i in 0 ..< p2p.MAX_PEERS {
        player := game.hello[i] - 1
        if player < 0 { continue }
        reported += 1
        if game.known[i] || game.link.peers[i].state != .CONNECTED { continue }
        if player >= ROLLBACK_PLAYERS || active & u32(1 << uint(player)) == 0 || player == game.me { continue }
        bit := u32(1 << uint(player))
        sim.SyncNetInit(&game.nets[i], active & ~bit, bit)
        sim.SyncNetAdmitted(&game.nets[i], game.handoff_tick, active & ~bit, bit)
        game.known[i] = true
        if game.peer < 0 { game.peer = i }
        message: [10 + size_of(Match)]byte
        message[0], message[1], message[2] = MESSAGE_MIGRATE, u8(game.handoff_leaver), u8(game.me)
        endian.unchecked_put_u32le(message[6:], u32(i32(game.handoff_tick)))
        mem.copy(&message[10], &game.handoff_world, size_of(Match))
        p2p.LinkSend(game.link, i, message[:], true, now_ms)
    }
    // every other player has reported: the star is whole, later arrivals are spectators again
    others: int
    for player in 0 ..< ROLLBACK_PLAYERS {
        if active & u32(1 << uint(player)) != 0 && player != game.me { others += 1 }
    }
    if reported >= others { game.handoff = false }
}

// Guest, at the same moment as the new host: the old host leaves with the world of MESSAGE_MIGRATE, the masks of the packets to the new host follow
@(private)
rollback_apply_migrate :: proc(game: ^Rollback, leaver: int, new_host: int, tick: int, world: ^Match) {
    sim.SyncRelease(&game.sync, tick, world, leaver)
    game.count -= 1
    game.host_player = new_host
    game.following = false
    active := game.sync.active
    bit := u32(1 << uint(game.me))
    if game.peer < 0 { return }
    net := &game.nets[game.peer]
    sim.SyncNetInit(net, bit, active & ~bit)
    sim.SyncNetAdmitted(net, tick, bit, active & ~bit)
}

// Call once a frame after the link's own LinkUpdate: runs the ticks the time holds with these buttons, each followed by the packet exchange.
rollback_update :: proc(game: ^Rollback, buttons: Buttons, delta: f32, now_ms: i64) {
    game.pending += min(delta, 0.25)
    for game.pending >= 1.0 / TICK {
        game.pending -= 1.0 / TICK
        // the delay follows the slowest of the others; the host looks at every guest
        depth: int = sim.SyncRollbackDepth(&game.sync)
        wanted: int = game.delay
        for &net in game.nets {
            if net.their_mask == 0 { continue }
            wanted = max(wanted, sim.SyncNetAdvise(&net, game.delay, 1, ROLLBACK_DELAY_MAX, depth, ROLLBACK_BUDGET))
        }
        game.delay = wanted
        watching := game.me < 0
        if sim.SyncCanAdvance(&game.sync) && (!watching || game.join.state == .DONE) {
            if !watching { sim.SyncInputLocal(&game.sync, game.me, buttons, game.delay) }
            sim.SyncAdvance(&game.sync)
        } else if !watching {
            game.stalled += 1
        }
        if game.is_host && game.handoff { rollback_handoff_host(game, now_ms) }
        if game.following { rollback_follow_step(game, now_ms) }
        if game.is_host && !game.handoff { rollback_welcome(game, now_ms) }
        if watching && game.join.state == .FAILED {
            if game.rejoin_at == 0 { game.rejoin_at = now_ms + 1000 }
            if now_ms >= game.rejoin_at {
                sim_link.JoinStart(&game.join, game.peer, 0)
                game.rejoin_at = 0
            }
        }
        pump := sim_link.SyncLinkPump(&game.sync, game.link, game.nets[:], now_ms, &game.join, rollback_other, game)
        game.ignored += pump.ignored
        if game.admit.pending {
            game.admit.pending = false
            if game.me >= 0 || game.join.state == .DONE {
                if game.admit.migrating {
                    rollback_apply_migrate(game, game.admit.player, int(game.admit.id), game.admit.tick, &game.admit_world)
                } else if game.admit.leaving {
                    rollback_apply_leave(game, game.admit.player, game.admit.tick, &game.admit_world)
                } else {
                    rollback_apply(game, game.admit.player, game.admit.id, game.admit.tick, &game.admit_world)
                }
            } else {
                rollback_note_event(game)
            }
        }
        if game.is_host && !game.handoff {
            rollback_release_host(game, now_ms)
            rollback_admit_host(game, now_ms)
        }
        if watching && !game.asked && game.join.state == .DONE {
            game.asked = true
            p2p.LinkSend(game.link, game.peer, {MESSAGE_WANT_PLAY}, true, now_ms)
        }
    }
}

// The match as simulated now (a guess for the buttons of the others that are still on the way)
rollback_match :: proc(game: ^Rollback) -> ^Match {
    return &game.sync.world
}

// false once another computer's world hash differed from ours for a confirmed tick: they no longer play the same game
rollback_in_step :: proc(game: ^Rollback) -> bool {
    for &net in game.nets { if net.their_mask != 0 && net.desync_tick >= 0 { return false } }
    return true
}
