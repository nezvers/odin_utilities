// Rollback netcode core for a deterministic simulation: every machine runs the same `step` over the same inputs, a late input that differs from the guess made for it
// rolls the world back to a snapshot and simulates forward again. No network in here (a transport hands inputs in and takes `SyncHash` out) and no ECS: the world is one
// plain struct of fixed pools (peer_to_peer/SIMULATION_SYNC.md). Rules for `step`: use only the world and the inputs (no clock, no global, no pointers into the world), own
// random state inside the world, `math.sincos/atan2/ln/sqrt` and `det_math` for math (never `math.sin/cos/pow/exp`), fixed iteration order.
// Memory: everything is inside `Sync` (fixed capacities, `RING` snapshots of the world): make it on the heap or as a global, never by value on the stack.
// Limits: a rollback deeper than RING - 1 ticks is refused (`SyncInput` says false); the world hash covers its raw bytes, so the world must have no padding that `step`
// can leave different (zero it, or order the fields so there is none); one tick per `SyncAdvance` call, the caller decides how many to run per frame.
package sim_sync

import "core:hash"
import "core:mem"
import "core:testing"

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
    snapshots:      [Ring]World,                    // snapshots[t % Ring] is the world at the start of tick t
    snapshot_tick:  [Ring]int,
    hashes:         [Ring]u64,                      // hashes[t % Ring] is the world hash after tick t was simulated
    hash_tick:      [Ring]int,
    slots:          [2 * Ring]Slot(Input, Players), // inputs of ticks in a window of Ring behind and ahead
    rollback_from:  int,                            // the oldest tick whose guess was wrong, NO_TICK when none
    debug_double:   bool,                           // simulate every tick twice and compare (finds a `step` that is not deterministic)
    mismatches:     int,                            // ticks where the second run gave another hash (debug_double)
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
    if tick < sync.tick && slot.used[player] != input {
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
    after: u64 = SyncWorldHash(&sync.world)
    if sync.debug_double {
        again: World = sync.snapshots[tick % Ring]
        inputs = slot.used
        sync.step(&again, &inputs)
        if SyncWorldHash(&again) != after { sync.mismatches += 1 }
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
    confirmed := -1
    for tick := max(0, sync.tick - Ring + 1); tick < sync.tick; tick += 1 {
        if sync.rollback_from != NO_TICK && tick >= sync.rollback_from { break }
        if !SyncKnown(sync, tick, (1 << uint(Players)) - 1) { break }
        confirmed = tick
    }
    return confirmed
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

// False when the simulation is too far ahead of the confirmed ticks: one more tick could not be rolled back to. The caller waits (the frame is not simulated) until
// inputs of the others arrive.
SyncCanAdvance :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring)) -> bool {
    return sync.tick - (SyncConfirmedTick(sync) + 1) <= Ring - 2
}

// The local input for the tick `delay` ticks ahead (input delay hides the latency: the other side has `delay` frames to receive it before it is needed)
SyncInputLocal :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring), player: int, input: Input, delay: int) -> bool {
    return SyncInput(sync, player, sync.tick + delay, input)
}

// Tests: a small world with players that move, an own random state, and a rule that mixes it in.

TestWorld :: struct {
    random:   u64,
    position: [3][2]i32,
    score:    [3]i32,
}

TestInput :: struct {
    move:  [2]i8,
    flags: u8,
}

TestSync :: Sync(TestWorld, TestInput, 3, 16)

// Fixed rules, integer only: the point is that the same inputs give the same bits, not the game
@(private)
TestStep :: proc(world: ^TestWorld, inputs: ^[3]TestInput) {
    for player in 0 ..< 3 {
        world.random = world.random * 6364136223846793005 + 1442695040888963407
        world.position[player].x += i32(inputs[player].move.x) + i32(world.random >> 60) % 3 - 1
        world.position[player].y += i32(inputs[player].move.y)
        world.score[player] += i32(inputs[player].flags & 1) * (world.position[0].x ~ world.position[player].y & 7)
    }
}

// What player p presses at tick t: a pattern that changes often, so guesses are wrong
@(private)
TestPress :: proc(player, tick: int) -> TestInput {
    seed := u32(player * 7919 + tick * 104729)
    seed = (seed ~ (seed >> 13)) * 0x5bd1e995
    return {move = {i8(seed % 5) - 2, i8((seed >> 8) % 5) - 2}, flags = u8(seed >> 16) & 1}
}

// The same world played with every input known in time: what both peers must end up with
@(private)
TestReference :: proc(ticks: int) -> u64 {
    world: TestWorld = {random = 12345}
    for tick in 0 ..< ticks {
        inputs: [3]TestInput = {TestPress(0, tick), TestPress(1, tick), TestPress(2, tick)}
        TestStep(&world, &inputs)
    }
    return SyncWorldHash(&world)
}

@(test)
SyncPeersConvergeTest :: proc(t: ^testing.T) {
    TICKS :: 200
    a := new(TestSync)
    b := new(TestSync)
    defer free(a)
    defer free(b)
    SyncInit(a, TestWorld{random = 12345}, TestStep)
    SyncInit(b, TestWorld{random = 12345}, TestStep)
    // a owns player 0, b owns player 1, player 2 is sent to both late; remote inputs arrive 1 to 5 ticks late, in no order
    for tick in 0 ..< TICKS {
        SyncInput(a, 0, tick, TestPress(0, tick))
        SyncInput(b, 1, tick, TestPress(1, tick))
        SyncAdvance(a)
        SyncAdvance(b)
        // the ticks whose delivery is due now: tick - delay for several delays
        for delay in 1 ..= 5 {
            due := tick - delay
            if due < 0 { continue }
            switch delay {
            case 1: SyncInput(b, 0, due, TestPress(0, due))
            case 2: SyncInput(a, 1, due, TestPress(1, due))
            case 3: SyncInput(a, 2, due, TestPress(2, due))
            case 4: SyncInput(b, 2, due, TestPress(2, due))
            }
        }
    }
    // the rest arrives, then both simulate on without new guesses mattering
    for tick in max(0, TICKS - 6) ..< TICKS {
        SyncInput(a, 1, tick, TestPress(1, tick)); SyncInput(a, 2, tick, TestPress(2, tick))
        SyncInput(b, 0, tick, TestPress(0, tick)); SyncInput(b, 2, tick, TestPress(2, tick))
    }
    SyncAdvance(a)
    SyncAdvance(b)
    testing.expect(t, a.rollbacks > 0 && b.rollbacks > 0, "the late inputs must have caused rollbacks")
    testing.expect_value(t, SyncConfirmedTick(a), TICKS - 1)
    testing.expect_value(t, SyncConfirmedTick(b), TICKS - 1)
    want := TestReference(TICKS)
    got_a, ok_a := SyncHash(a, TICKS - 1)
    got_b, ok_b := SyncHash(b, TICKS - 1)
    testing.expect(t, ok_a && ok_b, "hashes in the ring")
    testing.expect_value(t, got_a, want)
    testing.expect_value(t, got_b, want)
}

@(test)
SyncOutOfWindowTest :: proc(t: ^testing.T) {
    s := new(TestSync)
    defer free(s)
    SyncInit(s, TestWorld{}, TestStep)
    for _ in 0 ..< 40 { SyncAdvance(s) }
    testing.expect(t, !SyncInput(s, 0, 40 - 16, {}), "too old to roll back to")
    testing.expect(t, !SyncInput(s, 0, 40 + 16, {}), "too far ahead")
    testing.expect(t, SyncInput(s, 0, 40 - 15, {}), "the oldest tick with a snapshot")
    testing.expect(t, SyncInput(s, 0, 40 + 15, {}), "the newest accepted")
}

// A step that reads a counter outside of the world is not deterministic: the second run must differ
@(private) test_counter: int

@(private)
TestStepBad :: proc(world: ^TestWorld, inputs: ^[3]TestInput) {
    test_counter += 1
    world.score[0] += i32(test_counter)
}

@(test)
SyncDebugDoubleRunTest :: proc(t: ^testing.T) {
    good := new(TestSync)
    bad := new(TestSync)
    defer free(good)
    defer free(bad)
    SyncInit(good, TestWorld{random = 1}, TestStep)
    SyncInit(bad, TestWorld{random = 1}, TestStepBad)
    good.debug_double = true
    bad.debug_double = true
    for _ in 0 ..< 20 { SyncAdvance(good); SyncAdvance(bad) }
    testing.expect_value(t, good.mismatches, 0)
    testing.expect(t, bad.mismatches == 20, "every tick of the bad rule differs the second time")
}
