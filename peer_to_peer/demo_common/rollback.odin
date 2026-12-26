package demo_common

// Coin grab a second way: no referee. Both computers run the whole match from the same buttons (peer_to_peer/sim_sync), each guesses the other's buttons as the last it saw and
// goes back and plays on when a real button differs from the guess. Nobody waits for the network to see their own square move, a late button costs a re-simulation of a few ticks
// instead of a correction of a prediction, and both end with the same bits (checked by a world hash in every packet). The rules are the ones of match.odin: `move` is the same
// arithmetic (plain f32 + * and a clamp, the same bits on every machine, see SIMULATION_SYNC.md).
//
// Two players, fixed at the start (a late join needs a checkpoint, TODO "Late-join"): the host is player 0, the guest player 1, the seed is agreed in advance.

import p2p ".."
import sim "../sim_sync"
import sim_link "../sim_sync_link"

ROLLBACK_PLAYERS :: 2
ROLLBACK_RING :: 64             // ticks that can be rolled back to: about a second
ROLLBACK_SEED :: u32(7)         // both start from the same coins
ROLLBACK_DELAY :: 3             // ticks between a key press and its effect on both screens at the start, then the peer says how late the buttons come and it follows (1 to ROLLBACK_DELAY_MAX)
ROLLBACK_DELAY_MAX :: 12        // 200 ms
ROLLBACK_BUDGET :: 8            // ticks one rollback may play again before the delay grows
ROLLBACK_AHEAD :: 10            // ticks the match may run ahead of the confirmed ones: the faster computer waits, so the clocks stay together

RollbackSync :: sim.Sync(Match, Buttons, ROLLBACK_PLAYERS, ROLLBACK_RING)

Rollback :: struct {
    sync:     RollbackSync,
    nets:     [p2p.MAX_PEERS]sim.SyncNet,
    link:     ^p2p.Link,
    me:       int,                  // 0 the host, 1 the guest
    peer:     int,                  // the link's index of the other
    pending:  f32,                  // time not yet turned into ticks
    delay:    int,                  // ticks between a press and its effect, now
    stalled:  int,                  // ticks that waited for the other's buttons
    ignored:  int,                  // messages that were not for this
}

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

// One tick of the match from the buttons of both players: what `host_tick` does for everybody, in one place for both ends
@(private)
rollback_step :: proc(match: ^Match, buttons: ^[ROLLBACK_PLAYERS]Buttons) {
    for &player, i in match.players[:ROLLBACK_PLAYERS] {
        player.position = move(player.position, buttons[i])
    }
    match_collect(match)
}

// `link` is connected to exactly one other computer. `host`: this is player 0. Both pass the same `seed`.
// The Rollback is big: allocate it (heap or global), never on the stack.
rollback_start :: proc(game: ^Rollback, link: ^p2p.Link, host: bool, seed: u32) -> bool {
    game^ = {link = link, me = 0 if host else 1, peer = -1, delay = ROLLBACK_DELAY}
    for &peer, i in link.peers {
        if peer.state == .CONNECTED { game.peer = i }
    }
    if game.peer < 0 { return false }
    match: Match
    match_init(&match, seed)
    for i in 0 ..< ROLLBACK_PLAYERS { match_join(&match, i) }
    sim.SyncInit(&game.sync, match, rollback_step)
    game.sync.hash = rollback_hash
    game.sync.max_ahead = ROLLBACK_AHEAD
    for &net in game.nets { sim.SyncNetInit(&net, 0, 0) }
    sim.SyncNetInit(&game.nets[game.peer], 1 << uint(game.me), 1 << uint(1 - game.me))
    // the ticks before the first button can reach the other computer: nobody pressed anything
    for tick in 0 ..< ROLLBACK_DELAY {
        for player in 0 ..< ROLLBACK_PLAYERS { sim.SyncInput(&game.sync, player, tick, {}) }
    }
    return true
}

// Call once a frame after the link's own LinkUpdate: runs the ticks the time holds with these buttons, each followed by the packet exchange.
rollback_update :: proc(game: ^Rollback, buttons: Buttons, delta: f32, now_ms: i64) {
    game.pending += min(delta, 0.25)
    for game.pending >= 1.0 / TICK {
        game.pending -= 1.0 / TICK
        game.delay = sim.SyncNetAdvise(&game.nets[game.peer], game.delay, 1, ROLLBACK_DELAY_MAX, sim.SyncRollbackDepth(&game.sync), ROLLBACK_BUDGET)
        if sim.SyncCanAdvance(&game.sync) {
            sim.SyncInputLocal(&game.sync, game.me, buttons, game.delay)
            sim.SyncAdvance(&game.sync)
        } else {
            game.stalled += 1
        }
        pump := sim_link.SyncLinkPump(&game.sync, game.link, game.nets[:], now_ms)
        game.ignored += pump.ignored
    }
}

// The match as simulated now (a guess for the buttons of the other that are still on the way)
rollback_match :: proc(game: ^Rollback) -> ^Match {
    return &game.sync.world
}

// false once the other computer's world hash differed from ours for a confirmed tick: the two no longer play the same game
rollback_in_step :: proc(game: ^Rollback) -> bool {
    return game.nets[game.peer].desync_tick < 0
}
