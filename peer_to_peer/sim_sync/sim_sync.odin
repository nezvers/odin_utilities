// Rollback netcode core for a deterministic simulation: every machine runs the same `step` over the same inputs, a late input that differs from the guess made for it
// rolls the world back to a snapshot and simulates forward again. No network in here (a transport hands inputs in and takes `SyncHash` out) and no ECS: the world is one
// plain struct of fixed pools (peer_to_peer/SIMULATION_SYNC.md). Rules for `step`: use only the world and the inputs (no clock, no global, no pointers into the world), own
// random state inside the world, `math.sincos/atan2/ln/sqrt` and `det_math` for math (never `math.sin/cos/pow/exp`), fixed iteration order.
// Memory: everything is inside `Sync` (fixed capacities, `RING` snapshots of the world): make it on the heap or as a global, never by value on the stack.
// Limits: a rollback deeper than RING - 1 ticks is refused (`SyncInput` says false); the world hash covers its raw bytes, so the world must have no padding that `step`
// can leave different (zero it, order the fields so there is none, or set `Sync.hash` to hash the fields); one tick per `SyncAdvance` call, the caller decides how many to run per frame.
package sim_sync

import "core:hash"
import "core:mem"

// generic procedures use them only when instantiated
_, _ :: hash, mem

@(private) NO_TICK :: -1

// One tick's inputs: what the players really did (value, known), and what the simulation used (used, a guess for a player whose input was not there yet)
@(private)
Slot :: struct($Input: typeid, $Players: int) {
    tick:  int,
    known: [Players]bool,
    value: [Players]Input,
    used:  [Players]Input,
}

Sync :: struct($World: typeid, $Input: typeid, $Players: int, $Ring: int) {
    world:          World,                          // the state at the start of `tick`
    tick:           int,                            // the next tick to simulate
    step:           proc(world: ^World, inputs: ^[Players]Input),
    hash:           proc(world: ^World) -> u64,     // optional: hashes the fields (a world with padding); nil hashes the bytes
    snapshots:      [Ring]World,                    // snapshots[t % Ring] is the world at the start of tick t
    snapshot_tick:  [Ring]int,
    hashes:         [Ring]u64,                      // hashes[t % Ring] is the world hash after tick t was simulated
    hash_tick:      [Ring]int,
    slots:          [2 * Ring]Slot(Input, Players), // inputs of ticks in a window of Ring behind and ahead
    floor:          int,                            // no rollback below this tick (after a restore there are no snapshots before it)
    rollback_from:  int,                            // the oldest tick whose guess was wrong, NO_TICK when none
    max_ahead:      int,                            // `SyncCanAdvance` stops when this many ticks are unconfirmed (0: Ring - 2): the peer that runs ahead waits, which is the clock sync
    debug_double:   bool,                           // simulate every tick twice and compare (finds a `step` that is not deterministic)
    mismatches:     int,                            // ticks where the second run gave another hash (debug_double)
    depth_max:      int,                            // the deepest rollback since `SyncRollbackDepth` was asked
    rollbacks:      int,                            // statistics: rollbacks done, and ticks simulated again because of them
    resimulated:    int,
}

// Starts at tick 0 with `world`. `sync` is big: allocate it once (heap or global).
SyncInit :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring), world: World, step: proc(world: ^World, inputs: ^[Players]Input)) {
    #assert(Ring >= 2)
    sync^ = {}
    sync.world = world
    sync.step = step
    sync.rollback_from = NO_TICK
    for i in 0 ..< Ring { sync.snapshot_tick[i] = NO_TICK; sync.hash_tick[i] = NO_TICK }
    for i in 0 ..< 2 * Ring { sync.slots[i].tick = NO_TICK }
}

// A hash of the bytes of a world
SyncWorldHash :: proc(world: ^$World) -> u64 {
    return hash.fnv64a(mem.ptr_to_bytes(world))
}

@(private)
SyncHashOf :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring), world: ^World) -> u64 {
    return sync.hash(world) if sync.hash != nil else SyncWorldHash(world)
}

@(private)
SyncSlot :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring), tick: int) -> ^Slot(Input, Players) {
    slot := &sync.slots[tick % (2 * Ring)]
    if slot.tick != tick { slot^ = {tick = tick} }
    return slot
}

// The real input of `player` for `tick`, from the local keyboard or the network. false: refused, the tick is out of the window (too old to roll back to, or too far ahead).
// A tick that the simulation passed with another guess marks a rollback for the next `SyncAdvance`.
SyncInput :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring), player: int, tick: int, input: Input) -> bool {
    assert(player >= 0 && player < Players)
    if tick < 0 || tick <= sync.tick - Ring || tick >= sync.tick + Ring { return false }
    slot := SyncSlot(sync, tick)
    if slot.known[player] { return true }
    slot.known[player] = true
    slot.value[player] = input
    if tick < sync.tick && tick >= sync.floor && slot.used[player] != input {
        if sync.rollback_from == NO_TICK || tick < sync.rollback_from { sync.rollback_from = tick }
    }
    return true
}

// Simulates tick `sync.tick` with the real inputs that are known and a guess for the others (the player's input of the tick before)
@(private)
SyncSimulate :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring)) {
    tick := sync.tick
    sync.snapshots[tick % Ring] = sync.world
    sync.snapshot_tick[tick % Ring] = tick
    slot := SyncSlot(sync, tick)
    previous: ^Slot(Input, Players) = nil
    if tick > 0 && sync.slots[(tick - 1) % (2 * Ring)].tick == tick - 1 { previous = &sync.slots[(tick - 1) % (2 * Ring)] }
    for player in 0 ..< Players {
        if slot.known[player] {
            slot.used[player] = slot.value[player]
        } else if previous != nil {
            slot.used[player] = previous.used[player]
        } else {
            slot.used[player] = {}
        }
    }
    inputs: [Players]Input = slot.used
    sync.step(&sync.world, &inputs)
    after: u64 = SyncHashOf(sync, &sync.world)
    if sync.debug_double {
        again: World = sync.snapshots[tick % Ring]
        inputs = slot.used
        sync.step(&again, &inputs)
        if SyncHashOf(sync, &again) != after { sync.mismatches += 1 }
    }
    sync.hashes[tick % Ring] = after
    sync.hash_tick[tick % Ring] = tick
    sync.tick = tick + 1
}

// Rolls back when a guess was wrong and simulates forward again, then simulates one new tick.
SyncAdvance :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring)) {
    if sync.rollback_from != NO_TICK {
        target := sync.tick
        from := sync.rollback_from
        sync.rollback_from = NO_TICK
        assert(sync.snapshot_tick[from % Ring] == from)
        sync.world = sync.snapshots[from % Ring]
        sync.tick = from
        sync.rollbacks += 1
        sync.depth_max = max(sync.depth_max, target - from)
        for sync.tick < target {
            SyncSimulate(sync)
            sync.resimulated += 1
        }
    }
    SyncSimulate(sync)
}

// The hash of the world after `tick`, and whether it is still known (inside the ring). Peers compare these for the ticks that all inputs are known for.
SyncHash :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring), tick: int) -> (hash: u64, ok: bool) {
    if tick < 0 || sync.hash_tick[tick % Ring] != tick { return 0, false }
    return sync.hashes[tick % Ring], true
}

// The newest tick (-1 when none) for which the inputs of every player are known and whose world was simulated with them, so its hash is final (the ticks from a pending
// rollback on are not). Peers compare the hashes of this tick. Counted from the oldest tick the window still holds.
SyncConfirmedTick :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring)) -> int {
    confirmed := SyncInputsKnownTick(sync)
    if sync.rollback_from != NO_TICK { confirmed = min(confirmed, sync.rollback_from - 1) }
    return confirmed
}

// The newest tick (-1 when none) from the oldest of the window on for which the inputs of every player are known, whatever the simulation did with them
SyncInputsKnownTick :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring)) -> int {
    known := -1
    for tick := max(0, sync.tick - Ring + 1); tick < sync.tick; tick += 1 {
        if !SyncKnown(sync, tick, (1 << uint(Players)) - 1) { break }
        known = tick
    }
    return known
}

// Whether the real inputs of all players of `mask` (bit i = player i) are known for `tick`
SyncKnown :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring), tick: int, mask: u32) -> bool {
    slot := &sync.slots[tick % (2 * Ring)]
    if tick < 0 || slot.tick != tick { return false }
    for player in 0 ..< Players {
        if mask & (1 << uint(player)) != 0 && !slot.known[player] { return false }
    }
    return true
}

// False when the simulation is too far ahead of the confirmed ticks: one more tick could not be rolled back to, or (with `max_ahead`) more rollback than wanted. The caller waits
// (the frame is not simulated) until inputs of the others arrive; this is also what keeps two clocks that drift apart together: the faster one waits for the slower.
SyncCanAdvance :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring)) -> bool {
    limit: int = sync.max_ahead if sync.max_ahead > 0 else Ring - 2
    // a pending rollback does not count: it is done inside `SyncAdvance`, and waiting for it would never end
    return sync.tick - (SyncInputsKnownTick(sync) + 1) <= min(limit, Ring - 2)
}

// The local input of `player` for the next `delay` ticks and the one after: a tick that has an input already keeps it, so a delay that grows fills the gap with this
// input and one that shrinks takes effect as the older inputs run out. Input delay hides the latency: the other side has `delay` ticks to receive the input before it needs it.
SyncInputLocal :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring), player: int, input: Input, delay: int) -> bool {
    ok := true
    for tick in sync.tick ..= sync.tick + delay {
        if !SyncInput(sync, player, tick, input) { ok = false }
    }
    return ok
}

// Repair of a world that differs from the other peer's (SyncNet.desync_tick): the two agree on a confirmed tick `tick` (the newest both have confirmed, sent in a small message
// of the caller), each copies its world after that tick with `SyncCheckpoint`, the peer that is right sends its copy through `block_sync` (only the blocks that differ travel,
// the receiver's own copy is the stale base), and the receiver continues from it with `SyncRestore`. The inputs both have stay: the ticks after `tick` are played again.

// Copies the world as it was after `tick` into `out`. false: that world is gone from the ring (tick too old, or not simulated yet).
SyncCheckpoint :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring), tick: int, out: ^World) -> bool {
    next := tick + 1
    if tick < 0 || next > sync.tick { return false }
    if next == sync.tick {
        out^ = sync.world
        return true
    }
    if sync.snapshot_tick[next % Ring] != next { return false }
    out^ = sync.snapshots[next % Ring]
    return true
}

// Continues from `world` as the world after `tick`: everything simulated after it is dropped (the inputs stay and play again), the hashes and snapshots from before it are
// no longer true for this peer and are forgotten, so `SyncHash` of those ticks says "not known".
SyncRestore :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring), tick: int, world: ^World) {
    sync.world = world^
    sync.tick = tick + 1
    sync.rollback_from = NO_TICK
    for i in 0 ..< Ring {
        sync.snapshot_tick[i] = NO_TICK
        sync.hash_tick[i] = NO_TICK
    }
    sync.hashes[tick % Ring] = SyncHashOf(sync, &sync.world)
    sync.hash_tick[tick % Ring] = tick
    // the ticks before it have no snapshot now: their inputs are still taken, but must not mark a rollback (the restored world already holds their effect)
    sync.floor = tick + 1
}

// The ticks played again by the deepest rollback since the last call (then forgotten): what a rollback cost lately, to give to `SyncNetAdvise`
SyncRollbackDepth :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring)) -> int {
    depth := sync.depth_max
    sync.depth_max = 0
    return depth
}
