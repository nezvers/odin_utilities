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

CHAIN_EVERY :: 300             // ticks between two checkpoints of the hash chain (5 s at 60 ticks a second)
CHAIN_LOG   :: 1024            // confirmed ticks of inputs that are kept for a late joiner (more than CHAIN_EVERY + Ring)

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
    active:         u32,                            // bit i: player i takes part (0: all of them): a match with fewer players than the capacity
    max_ahead:      int,                            // `SyncCanAdvance` stops when this many ticks are unconfirmed (0: Ring - 2): the peer that runs ahead waits, which is the clock sync
    debug_double:   bool,                           // simulate every tick twice and compare (finds a `step` that is not deterministic)
    mismatches:     int,                            // ticks where the second run gave another hash (debug_double)
    depth_max:      int,                            // the deepest rollback since `SyncRollbackDepth` was asked
    chain_count:    int,                            // checkpoints closed so far; the next one is the tick (chain_count + 1) * CHAIN_EVERY - 1
    chain_head:     u64,                            // the hash chain: head = mix(previous head, world hash of the checkpoint tick)
    chain_prev:     u64,                            // the head before the newest checkpoint
    checkpoint_tick: int,                           // the newest checkpoint (NO_TICK: none yet), its world and the confirmed inputs after it are what a late joiner gets
    checkpoint:     World,
    log:            [CHAIN_LOG][Players]Input,      // confirmed inputs by tick % CHAIN_LOG
    logged_to:      int,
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
    sync.checkpoint_tick = NO_TICK
    sync.logged_to = -1
    #assert(CHAIN_EVERY + Ring < CHAIN_LOG)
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
    SyncChainUpdate(sync)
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
        if !SyncKnown(sync, tick, SyncActive(sync)) { break }
        known = tick
    }
    return known
}

// The players that take part (`Sync.active`, all when it is 0)
SyncActive :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring)) -> u32 {
    return sync.active if sync.active != 0 else u32((1 << uint(Players)) - 1)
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

// Late join without trust in the donor (Cheetah's checkpoints with a hash chain). Every CHAIN_EVERY ticks, once a tick is confirmed, the peer folds the world hash of that tick into a
// chain (`head = mix(previous head, hash)`), keeps the world of that tick and logs the confirmed inputs. A joiner asks any member for the checkpoint and the inputs since, and
// asks the OTHER members only for the chain head (one 8 byte number each): the donor's world is accepted when `mix(donor's previous head, hash of the world)` is the head the others
// report. Not a defence against members that agree to lie: the hash is 64 bits and not cryptographic; sign the head (or compare it with the group's key) where that matters.

@(private)
SyncChainMix :: proc(previous: u64, world_hash: u64) -> u64 {
    bytes: [16]byte
    for i in 0 ..< 8 {
        bytes[i] = u8(previous >> uint(8 * i))
        bytes[8 + i] = u8(world_hash >> uint(8 * i))
    }
    return hash.fnv64a(bytes[:])
}

@(private)
SyncChainUpdate :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring)) {
    confirmed := SyncConfirmedTick(sync)
    // the confirmed inputs go to the log before the window forgets them
    for sync.logged_to < confirmed {
        tick := sync.logged_to + 1
        slot := &sync.slots[tick % (2 * Ring)]
        if slot.tick != tick { break }
        sync.log[tick % CHAIN_LOG] = slot.value
        sync.logged_to = tick
    }
    for {
        next := (sync.chain_count + 1) * CHAIN_EVERY - 1
        if confirmed < next || sync.logged_to < next { return }
        world_hash, ok := SyncHash(sync, next)
        if !ok || !SyncCheckpoint(sync, next, &sync.checkpoint) { return }
        sync.chain_prev = sync.chain_head
        sync.chain_head = SyncChainMix(sync.chain_head, world_hash)
        sync.checkpoint_tick = next
        sync.chain_count += 1
    }
}

SyncJoinInfo :: struct {
    tick: int,          // the checkpoint's tick
    prev: u64,          // the chain head before it
    head: u64,          // the head with it, what the donor claims
}

// The donor's side: the newest checkpoint (world into `world`). false: no checkpoint yet.
SyncJoinOffer :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring), world: ^World) -> (info: SyncJoinInfo, ok: bool) {
    if sync.checkpoint_tick == NO_TICK { return }
    world^ = sync.checkpoint
    return {tick = sync.checkpoint_tick, prev = sync.chain_prev, head = sync.chain_head}, true
}

// The head the others report is what the joiner compares with: the newest chain head of this peer and the checkpoint it belongs to
SyncChainHead :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring)) -> (tick: int, head: u64, ok: bool) {
    return sync.checkpoint_tick, sync.chain_head, sync.checkpoint_tick != NO_TICK
}

// The donor's confirmed inputs of the ticks after `after` (at most `len(out)`), as many as it has logged; returns how many
SyncJoinInputs :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring), after: int, out: [][Players]Input) -> int {
    count := 0
    for tick := after + 1; tick <= sync.logged_to && count < len(out) && sync.logged_to - tick < CHAIN_LOG; tick += 1 {
        out[count] = sync.log[tick % CHAIN_LOG]
        count += 1
    }
    return count
}

// The joiner's side: takes the donor's world when the chain says it is the one the others agree on (`agreed_head` for the same checkpoint `info.tick`), and continues from it.
// false: refused, nothing changed.
SyncJoin :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring), info: SyncJoinInfo, world: ^World, agreed_head: u64) -> bool {
    if info.head != agreed_head || (info.tick + 1) % CHAIN_EVERY != 0 { return false }
    if SyncChainMix(info.prev, SyncHashOf(sync, world)) != agreed_head { return false }
    SyncRestore(sync, info.tick, world)
    sync.chain_count = (info.tick + 1) / CHAIN_EVERY
    sync.chain_head = agreed_head
    sync.chain_prev = info.prev
    sync.checkpoint_tick = info.tick
    sync.checkpoint = world^
    sync.logged_to = info.tick
    return true
}

// After `SyncJoin`: plays the ticks after the checkpoint from the donor's confirmed inputs (`inputs[i]` is the tick `after + 1 + i`), simulating as it goes so that the window
// follows. Then the joiner is as far as the donor's confirmed tick and takes the live packets like any peer.
SyncJoinCatchUp :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring), after: int, inputs: [][Players]Input) {
    for row, i in inputs {
        tick := after + 1 + i
        for tick >= sync.tick + Ring { SyncAdvance(sync) }
        for player in 0 ..< Players { SyncInput(sync, player, tick, row[player]) }
    }
    for sync.tick <= after + len(inputs) { SyncAdvance(sync) }
}

// The window of ticks up to `tick` has a slot each, all marked known: a computer that took its world from a checkpoint (a newcomer) has no slot for ticks it never saw, and a tick
// without a slot is "not known" for ever, so it would wait for inputs that nobody sends.
@(private)
SyncSettle :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring), tick: int) {
    for t in max(0, tick - Ring + 1) ..= tick {
        slot := SyncSlot(sync, t)
        for p in 0 ..< Players { slot.known[p] = true }
    }
}

// A player takes part from now on, on every end at the same tick: all ends continue from the same `world` (the world after `tick` with the player added, made by the one that
// decides) and `player` joins `Sync.active`; the inputs everybody has stay and play again from `tick + 1`, the new player's inputs for those ticks come from it. The offered
// checkpoint of the late join is dropped when it is older than `tick`: a joiner that replayed from it would miss the admission. The caller changes the `SyncNet` masks
// (`SyncNetAdmitted`).
SyncAdmit :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring), tick: int, world: ^World, player: int) {
    SyncRestore(sync, tick, world)
    SyncSettle(sync, tick)
    sync.active = SyncActive(sync) | u32(1 << uint(player))
    // the ticks up to `tick` are settled by the shared world: nobody waits for an input of them any more (the later ticks come from the players); the new player had none there
    for &slot in sync.slots {
        if slot.tick < 0 || slot.tick > tick { continue }
        slot.value[player], slot.used[player] = {}, {}
        for p in 0 ..< Players { slot.known[p] = true }
    }
    if sync.checkpoint_tick != NO_TICK && sync.checkpoint_tick < tick { sync.checkpoint_tick = NO_TICK }
}

// A player leaves at `tick`, on every end the same: all ends continue from the same `world` (the world after `tick` without the player, made by the one that decides), the player
// leaves `Sync.active` and nothing of its inputs counts any more (a later player in that slot starts clean). Like `SyncAdmit`: the offered checkpoint older than `tick` is dropped.
// The caller changes the `SyncNet` masks (`SyncNetAdmitted`).
SyncRelease :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring), tick: int, world: ^World, player: int) {
    SyncRestore(sync, tick, world)
    SyncSettle(sync, tick)
    sync.active = SyncActive(sync) &~ u32(1 << uint(player))
    for &slot in sync.slots {
        slot.value[player], slot.used[player], slot.known[player] = {}, {}, false
        if slot.tick < 0 || slot.tick > tick { continue }
        for p in 0 ..< Players { slot.known[p] = true }
    }
    if sync.checkpoint_tick != NO_TICK && sync.checkpoint_tick < tick { sync.checkpoint_tick = NO_TICK }
}
