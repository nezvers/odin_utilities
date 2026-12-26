package demo_common

// Coin grab a second way: no referee for the rules. Every computer runs the whole match from the same buttons (peer_to_peer/sim_sync), guesses the buttons it has not heard yet as the
// last it saw and goes back and plays on when a real button differs from the guess. Nobody waits for the network to see their own square move, a late button costs a re-simulation
// of a few ticks instead of a correction of a prediction, and all end with the same bits (checked by a world hash in every packet). The rules are the ones of match.odin: `move` is
// the same arithmetic (plain f32 + * and a clamp, the same bits on every machine, see SIMULATION_SYNC.md).
//
// Up to ROLLBACK_PLAYERS players, fixed when the host presses Start (a late join needs a checkpoint, `SyncJoin`, whose messages are not written). The host is player 0 and the
// middle of a star: each guest talks to the host only, and the host forwards what it knows of the others as if it were its own buttons (the masks of its `SyncNet` for that
// guest hold every other player). That makes the host wait for the slowest guest before it sends a tick on, which is the price of a star.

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
    me:       int,                  // 0 the host, 1.. the guests in the order they connected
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
    game^ = {link = link, me = me, count = count, peer = -1, delay = ROLLBACK_DELAY}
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
rollback_start_spectator :: proc(game: ^Rollback, link: ^p2p.Link, seed: u32, count: int) -> bool {
    if count < 2 || count > ROLLBACK_PLAYERS { return false }
    rollback_begin(game, link, -1, count, seed)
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
        p2p.LinkSend(game.link, i, {MESSAGE_ROLLBACK, ROLLBACK_SPECTATOR, u8(game.count)}, true, now_ms)
    }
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
        if game.me == 0 { rollback_welcome(game, now_ms) }
        if watching && game.join.state == .FAILED {
            if game.rejoin_at == 0 { game.rejoin_at = now_ms + 1000 }
            if now_ms >= game.rejoin_at {
                sim_link.JoinStart(&game.join, game.peer, 0)
                game.rejoin_at = 0
            }
        }
        pump := sim_link.SyncLinkPump(&game.sync, game.link, game.nets[:], now_ms, &game.join)
        game.ignored += pump.ignored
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
