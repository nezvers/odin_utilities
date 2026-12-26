#+build !js
package sim_sync

import "core:testing"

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
TestStep :: proc(world: ^TestWorld, inputs: ^[3]TestInput) {
    for player in 0 ..< 3 {
        world.random = world.random * 6364136223846793005 + 1442695040888963407
        world.position[player].x += i32(inputs[player].move.x) + i32(world.random >> 60) % 3 - 1
        world.position[player].y += i32(inputs[player].move.y)
        world.score[player] += i32(inputs[player].flags & 1) * (world.position[0].x ~ world.position[player].y & 7)
    }
}

// What player p presses at tick t: a pattern that changes often, so guesses are wrong
TestPress :: proc(player, tick: int) -> TestInput {
    seed := u32(player * 7919 + tick * 104729)
    seed = (seed ~ (seed >> 13)) * 0x5bd1e995
    return {move = {i8(seed % 5) - 2, i8((seed >> 8) % 5) - 2}, flags = u8(seed >> 16) & 1}
}

// The same world played with every input known in time: what both peers must end up with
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
