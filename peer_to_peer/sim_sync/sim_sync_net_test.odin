#+build !js
package sim_sync

import "core:mem"
import "core:testing"
import "../block_sync"

// Tests over a simulated line with loss, duplicates and delay.

@(private)
TestLine :: struct {
    due:    [256]int,       // the frame a packet arrives at
    data:   [256][256]u8,
    length: [256]int,
    used:   [256]bool,
    random: u64,
    base:   int,            // frames every packet is late besides the 1 to 4 of the jitter
}

@(private)
LineRandom :: proc(line: ^TestLine) -> u64 {
    line.random = line.random * 6364136223846793005 + 1442695040888963407
    return line.random >> 33
}

@(private)
LineSend :: proc(line: ^TestLine, packet: []byte, frame: int) {
    // 25% lost, 10% twice, 1 to 4 frames late
    if LineRandom(line) % 100 < 25 { return }
    copies: int = 2 if LineRandom(line) % 100 < 10 else 1
    for _ in 0 ..< copies {
        for slot in 0 ..< len(line.used) {
            if !line.used[slot] {
                line.used[slot] = true
                line.due[slot] = frame + 1 + line.base + int(LineRandom(line) % 4)
                line.length[slot] = len(packet)
                copy(line.data[slot][:], packet)
                break
            }
        }
    }
}

TestSync32 :: Sync(TestWorld, TestInput, 3, 32)

// Plays two peers (a: players 0 and 2, b: player 1) until both have confirmed `until` ticks; returns the frames used
@(private)
TestPlay :: proc(t: ^testing.T, a, b: ^TestSync32, net_a, net_b: ^SyncNet, until: int) -> int {
    DELAY :: 2
    line_ab := new(TestLine)
    line_ba := new(TestLine)
    defer free(line_ab)
    defer free(line_ba)
    line_ab.random = 1
    line_ba.random = 2
    // the first ticks have no input of their own: delay
    if a.tick == 0 {
        for tick in 0 ..< DELAY {
            SyncInput(a, 0, tick, TestPress(0, tick)); SyncInput(a, 2, tick, TestPress(2, tick))
            SyncInput(b, 1, tick, TestPress(1, tick))
        }
    }
    local_tick_a, local_tick_b := a.tick + DELAY, b.tick + DELAY
    buffer: [256]u8
    for frame in 0 ..< 5000 {
        if SyncConfirmedTick(a) >= until && SyncConfirmedTick(b) >= until { return frame }
        // the local inputs of the tick that will be needed DELAY ticks from now
        if SyncCanAdvance(a) {
            SyncInput(a, 0, local_tick_a, TestPress(0, local_tick_a)); SyncInput(a, 2, local_tick_a, TestPress(2, local_tick_a))
            local_tick_a += 1
            SyncAdvance(a)
        }
        if SyncCanAdvance(b) {
            SyncInput(b, 1, local_tick_b, TestPress(1, local_tick_b))
            local_tick_b += 1
            SyncAdvance(b)
        }
        length := SyncNetWrite(a, net_a, buffer[:])
        LineSend(line_ab, buffer[:length], frame)
        length = SyncNetWrite(b, net_b, buffer[:])
        LineSend(line_ba, buffer[:length], frame)
        for slot in 0 ..< len(line_ab.used) {
            if line_ab.used[slot] && line_ab.due[slot] <= frame {
                line_ab.used[slot] = false
                SyncNetRead(b, net_b, line_ab.data[slot][:line_ab.length[slot]])
            }
            if line_ba.used[slot] && line_ba.due[slot] <= frame {
                line_ba.used[slot] = false
                SyncNetRead(a, net_a, line_ba.data[slot][:line_ba.length[slot]])
            }
        }
        SyncNetCheck(a, net_a)
        SyncNetCheck(b, net_b)
    }
    testing.expectf(t, false, "the peers did not confirm the ticks: tick %d %d confirmed %d %d bad %d %d in %d %d have %d %d we %d %d rb %d %d", a.tick, b.tick, SyncConfirmedTick(a), SyncConfirmedTick(b), net_a.packets_bad, net_b.packets_bad, net_a.packets_in, net_b.packets_in, net_a.they_have, net_b.they_have, net_a.we_have, net_b.we_have, a.rollback_from, b.rollback_from)
    return -1
}

@(test)
SyncNetLossyLineTest :: proc(t: ^testing.T) {
    a := new(TestSync32)
    b := new(TestSync32)
    defer free(a)
    defer free(b)
    SyncInit(a, TestWorld{random = 12345}, TestStep)
    SyncInit(b, TestWorld{random = 12345}, TestStep)
    net_a, net_b: SyncNet
    SyncNetInit(&net_a, 0b101, 0b010)
    SyncNetInit(&net_b, 0b010, 0b101)
    UNTIL :: 300
    frames := TestPlay(t, a, b, &net_a, &net_b, UNTIL)
    testing.expect(t, frames >= 0, "played")
    testing.expect(t, a.rollbacks > 0, "late inputs caused rollbacks")
    testing.expect_value(t, net_a.desync_tick, -1)
    testing.expect_value(t, net_b.desync_tick, -1)
    testing.expect_value(t, net_a.packets_bad + net_b.packets_bad, 0)
    // both hold the same world at the tick they both confirmed, and it is the world of a run with every input on time
    want := TestReference(UNTIL + 1)
    hash_a, ok_a := SyncHash(a, UNTIL)
    hash_b, ok_b := SyncHash(b, UNTIL)
    testing.expect(t, ok_a && ok_b, "hashes in the ring")
    testing.expect_value(t, hash_a, want)
    testing.expect_value(t, hash_b, want)
}

// b plays by another rule: the hash exchange must say so
@(private)
TestStepOther :: proc(world: ^TestWorld, inputs: ^[3]TestInput) {
    TestStep(world, inputs)
    world.score[2] += 1
}

@(test)
SyncNetDesyncDetectedTest :: proc(t: ^testing.T) {
    a := new(TestSync32)
    b := new(TestSync32)
    defer free(a)
    defer free(b)
    SyncInit(a, TestWorld{random = 12345}, TestStep)
    SyncInit(b, TestWorld{random = 12345}, TestStepOther)
    net_a, net_b: SyncNet
    SyncNetInit(&net_a, 0b101, 0b010)
    SyncNetInit(&net_b, 0b010, 0b101)
    TestPlay(t, a, b, &net_a, &net_b, 100)
    testing.expect(t, net_a.desync_tick >= 0 || net_b.desync_tick >= 0, "a different rule must be noticed through the hash")
}

@(test)
SyncNetBadPacketTest :: proc(t: ^testing.T) {
    a := new(TestSync32)
    defer free(a)
    SyncInit(a, TestWorld{}, TestStep)
    net: SyncNet
    SyncNetInit(&net, 0b101, 0b010)
    testing.expect(t, !SyncNetRead(a, &net, {}), "empty")
    short: [10]u8 = {PACKET_MAGIC, 0, 0, 0, 0, 0, 0, 0, 0, 0}
    testing.expect(t, !SyncNetRead(a, &net, short[:]), "short")
    wrong: [23]u8
    testing.expect(t, !SyncNetRead(a, &net, wrong[:]), "no magic")
    cut: [23 + 3]u8
    cut[0] = PACKET_MAGIC
    cut[22] = 3
    testing.expect(t, !SyncNetRead(a, &net, cut[:]), "length does not fit the count")
    testing.expect_value(t, net.packets_bad, 4)
}

// One way takes 6 to 10 ticks: a delay of 1 rolls back all the time, so the peers raise it until their inputs arrive in time, and the rollbacks stop
@(test)
SyncNetAdaptiveDelayTest :: proc(t: ^testing.T) {
    a := new(TestSync32)
    b := new(TestSync32)
    line_ab := new(TestLine)
    line_ba := new(TestLine)
    defer { free(a); free(b); free(line_ab); free(line_ba) }
    SyncInit(a, TestWorld{random = 12345}, TestStep)
    SyncInit(b, TestWorld{random = 12345}, TestStep)
    a.max_ahead = 8
    b.max_ahead = 8
    net_a, net_b: SyncNet
    SyncNetInit(&net_a, 0b101, 0b010)
    SyncNetInit(&net_b, 0b010, 0b101)
    line_ab.random, line_ba.random = 1, 2
    line_ab.base, line_ba.base = 6, 6
    delay_a, delay_b := 1, 1
    buffer: [256]u8
    rollbacks_early, rollbacks_late: int
    for frame in 0 ..< 1500 {
        if frame == 500 { rollbacks_early = a.rollbacks + b.rollbacks }
        delay_a = SyncNetAdvise(&net_a, delay_a, 1, 12)
        delay_b = SyncNetAdvise(&net_b, delay_b, 1, 12)
        if SyncCanAdvance(a) {
            SyncInputLocal(a, 0, TestPress(0, a.tick), delay_a); SyncInputLocal(a, 2, TestPress(2, a.tick), delay_a)
            SyncAdvance(a)
        }
        if SyncCanAdvance(b) {
            SyncInputLocal(b, 1, TestPress(1, b.tick), delay_b)
            SyncAdvance(b)
        }
        length := SyncNetWrite(a, &net_a, buffer[:])
        LineSend(line_ab, buffer[:length], frame)
        length = SyncNetWrite(b, &net_b, buffer[:])
        LineSend(line_ba, buffer[:length], frame)
        for slot in 0 ..< len(line_ab.used) {
            if line_ab.used[slot] && line_ab.due[slot] <= frame {
                line_ab.used[slot] = false
                SyncNetRead(b, &net_b, line_ab.data[slot][:line_ab.length[slot]])
            }
            if line_ba.used[slot] && line_ba.due[slot] <= frame {
                line_ba.used[slot] = false
                SyncNetRead(a, &net_a, line_ba.data[slot][:line_ba.length[slot]])
            }
        }
    }
    rollbacks_late = a.rollbacks + b.rollbacks - rollbacks_early
    testing.expectf(t, delay_a >= 5 && delay_b >= 5, "the delays grew to the latency: %d %d", delay_a, delay_b)
    testing.expectf(t, rollbacks_late * 3 < rollbacks_early, "the rollbacks of the last 1000 frames (%d) are far fewer than of the first 500 (%d)", rollbacks_late, rollbacks_early)
    confirmed := min(SyncConfirmedTick(a), SyncConfirmedTick(b))
    hash_a, ok_a := SyncHash(a, confirmed)
    hash_b, ok_b := SyncHash(b, confirmed)
    testing.expectf(t, confirmed > 500 && ok_a && ok_b, "confirmed far into the game: %d, ticks %d %d, delay %d %d, late %d %d", confirmed, a.tick, b.tick, delay_a, delay_b, net_a.their_late, net_b.their_late)
    testing.expect_value(t, hash_a, hash_b)
    testing.expect_value(t, net_a.desync_tick, -1)
    testing.expect_value(t, net_b.desync_tick, -1)
}

// A world that went wrong on one peer (a bug, a flipped bit) is found by the hash and repaired from the other peer's by sending only the blocks that differ
@(test)
SyncNetRepairTest :: proc(t: ^testing.T) {
    a := new(TestSync32)
    b := new(TestSync32)
    defer { free(a); free(b) }
    SyncInit(a, TestWorld{random = 12345}, TestStep)
    SyncInit(b, TestWorld{random = 12345}, TestStep)
    net_a, net_b: SyncNet
    SyncNetInit(&net_a, 0b101, 0b010)
    SyncNetInit(&net_b, 0b010, 0b101)
    TestPlay(t, a, b, &net_a, &net_b, 100)
    b.world.score[0] += 7
    TestPlay(t, a, b, &net_a, &net_b, 160)
    testing.expect(t, net_a.desync_tick >= 0 && net_b.desync_tick >= 0, "the hash exchange finds the difference")

    // both name the same tick, the one in the right sends its world after it
    tick := min(SyncConfirmedTick(a), SyncConfirmedTick(b))
    from_a, stale_b: TestWorld
    testing.expect(t, SyncCheckpoint(a, tick, &from_a) && SyncCheckpoint(b, tick, &stale_b), "both still hold that world")
    source := mem.ptr_to_bytes(&from_a)
    target := mem.ptr_to_bytes(&stale_b)
    scratch_a, scratch_b: [16]byte
    sender: block_sync.ResyncSender
    receiver: block_sync.ResyncReceiver
    block_sync.ResyncSendInit(&sender, source, 8, scratch_a[:])
    block_sync.ResyncRecvInit(&receiver, target, 8, scratch_b[:])
    out: [1000]byte
    reply: [64]byte
    for {
        length := block_sync.ResyncSendNext(&sender, out[:])
        if length == 0 { break }
        answer, ok := block_sync.ResyncRecvRead(&receiver, out[:length], reply[:])
        testing.expect(t, ok)
        if answer > 0 { block_sync.ResyncSendRead(&sender, reply[:answer]) }
    }
    done, good := block_sync.ResyncRecvDone(&receiver)
    testing.expect(t, done && good, "the repaired world is the sender's")
    testing.expectf(t, sender.sent_blocks <= 2, "only the blocks that differ travelled: %d", sender.sent_blocks)
    SyncRestore(b, tick, &stale_b)
    SyncNetResetDesync(&net_a)
    SyncNetResetDesync(&net_b)

    TestPlay(t, a, b, &net_a, &net_b, 300)
    confirmed := min(SyncConfirmedTick(a), SyncConfirmedTick(b))
    hash_a, ok_a := SyncHash(a, confirmed)
    hash_b, ok_b := SyncHash(b, confirmed)
    testing.expect(t, confirmed > 200 && ok_a && ok_b, "played on after the repair")
    testing.expect_value(t, hash_a, hash_b)
    testing.expect_value(t, net_a.desync_tick, -1)
    testing.expect_value(t, net_b.desync_tick, -1)
}

@(test)
SyncNetAdviseCostTest :: proc(t: ^testing.T) {
    net: SyncNet
    SyncNetInit(&net, 1, 2)
    delay := 4
    // no lateness, but one rollback played 12 ticks again: over a budget of 8, so the delay grows by one, once per window
    for tick in 0 ..< ADVISE_EVERY * 2 {
        delay = SyncNetAdvise(&net, delay, 1, 12, 12 if tick == 5 else 0, 8)
    }
    testing.expect_value(t, delay, 5)
    // cheap rollbacks change nothing
    for _ in 0 ..< ADVISE_EVERY * 2 { delay = SyncNetAdvise(&net, delay, 1, 12, 3, 8) }
    testing.expect_value(t, delay, 5)
}

// A third computer joins late: the world of a checkpoint from one member, its trust from the chain head another member reports, then the inputs since
@(test)
SyncLateJoinTest :: proc(t: ^testing.T) {
    a := new(TestSync32)
    b := new(TestSync32)
    c := new(TestSync32)
    defer { free(a); free(b); free(c) }
    SyncInit(a, TestWorld{random = 12345}, TestStep)
    SyncInit(b, TestWorld{random = 12345}, TestStep)
    SyncInit(c, TestWorld{}, TestStep)
    net_a, net_b: SyncNet
    SyncNetInit(&net_a, 0b101, 0b010)
    SyncNetInit(&net_b, 0b010, 0b101)
    TestPlay(t, a, b, &net_a, &net_b, 700)
    testing.expect(t, a.chain_count >= 2 && b.chain_count >= 2, "two checkpoints were closed")

    world: TestWorld
    info, ok := SyncJoinOffer(a, &world)
    testing.expect(t, ok)
    tick_b, head_b, ok_b := SyncChainHead(b)
    testing.expect(t, ok_b && tick_b == info.tick, "the other member names the same checkpoint")

    // a donor that lies about the world, or a head nobody agrees on, is refused and nothing changes
    liar := world
    liar.score[1] += 1
    testing.expect(t, !SyncJoin(c, info, &liar, head_b), "a changed world")
    forged := info
    forged.head ~= 1
    testing.expect(t, !SyncJoin(c, forged, &world, head_b), "a head that the others do not report")
    testing.expect(t, !SyncJoin(c, info, &world, head_b ~ 1), "the others report another head")
    testing.expect_value(t, c.tick, 0)

    testing.expect(t, SyncJoin(c, info, &world, head_b), "the honest donor")
    inputs: [400][3]TestInput
    count := SyncJoinInputs(a, info.tick, inputs[:])
    testing.expect(t, count > 20, "the donor has inputs after the checkpoint")
    SyncJoinCatchUp(c, info.tick, inputs[:count])
    last := info.tick + count
    hash_a, ok_a := SyncHash(a, last)
    hash_c, ok_c := SyncHash(c, last)
    testing.expect(t, ok_a && ok_c, "hashes in the rings")
    testing.expect_value(t, hash_c, hash_a)
}
