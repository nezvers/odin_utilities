#+build !js
package sim_sync

import "core:testing"

// Tests over a simulated line with loss, duplicates and delay.

@(private)
TestLine :: struct {
    due:    [256]int,       // the frame a packet arrives at
    data:   [256][64]u8,
    length: [256]int,
    used:   [256]bool,
    random: u64,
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
                line.due[slot] = frame + 1 + int(LineRandom(line) % 4)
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
    buffer: [64]u8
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
    testing.expect(t, false, "the peers did not confirm the ticks")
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
    wrong: [22]u8
    testing.expect(t, !SyncNetRead(a, &net, wrong[:]), "no magic")
    cut: [22 + 3]u8
    cut[0] = PACKET_MAGIC
    cut[21] = 3
    testing.expect(t, !SyncNetRead(a, &net, cut[:]), "length does not fit the count")
    testing.expect_value(t, net.packets_bad, 4)
}
