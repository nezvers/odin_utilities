// The packet of a deterministic simulation between two peers, independent of the transport (a `Link` message sent unreliably, a UDP datagram, a test queue). One packet per
// tick and direction, nothing reliable: it carries every input of the sender's players that the receiver has not confirmed yet (so a lost packet is repaired by the next
// one), the number of the newest tick the sender has all inputs of the receiver's players for (the confirmation), and the world hash of its newest confirmed tick (desync
// detection). The sender owns some players (`SyncNet.our_mask`), the receiver the others it knows from `their_mask`; the inputs are the raw bytes of `Input` (fixed size, no
// pointers, little endian machines like every target here), the header is little endian.
//   byte 0: PACKET_MAGIC | i32 ack (-1: nothing) | i32 hash_tick (-1: none) | u64 hash | i32 first | u8 count | count * owned players * size_of(Input)
// On a `Link`: `LinkSend(link, peer, packet[:n], false, now)` each tick, `SyncNetRead` for each message `LinkReceive` gives. Several peers: one `SyncNet` per remote peer, every
// peer sends the inputs of its own players to all others (a star host forwards, or a mesh). Limits: at most INPUTS_MAX ticks of inputs per packet (a peer further behind waits for the
// ring to move on: `SyncCanAdvance` stops the simulation first), at most 32 players.
package sim_sync

import "core:encoding/endian"
import "core:mem"
import "core:testing"

PACKET_MAGIC :: 0xA7
INPUTS_MAX   :: 32

// What this side knows about one remote peer
SyncNet :: struct {
    our_mask:         u32,      // bit i: player i is played here (its inputs go in the packets)
    their_mask:       u32,      // bit i: player i is played by that peer
    they_have:        int,      // that peer has confirmed all our inputs up to this tick (-1: none)
    we_have:          int,      // we hold all inputs of its players up to this tick (-1: none), sent as `ack`
    remote_hash_tick: int,      // the newest hash it told, -1: none
    remote_hash:      u64,
    desync_tick:      int,      // the first tick whose hash differs from ours, -1: in step
    packets_in:       int,
    packets_bad:      int,      // refused: too short, wrong magic, out of the window
}

SyncNetInit :: proc(net: ^SyncNet, our_mask: u32, their_mask: u32) {
    assert(our_mask & their_mask == 0)
    net^ = {our_mask = our_mask, their_mask = their_mask, they_have = -1, we_have = -1, remote_hash_tick = -1, desync_tick = -1}
}

@(private)
put_i32 :: proc(out: []byte, at: int, value: int) {
    endian.unchecked_put_u32le(out[at:], u32(i32(value)))
}

@(private)
get_i32 :: proc(data: []byte, at: int) -> int {
    return int(i32(endian.unchecked_get_u32le(data[at:])))
}

// Writes the packet for the peer into `out`, returns its length (0: `out` too small). Sends the inputs of our players from the tick after the peer's confirmation on, as many
// consecutive ticks as are known (the local input delay makes the newest ones come from the future) and fit.
SyncNetWrite :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring), net: ^SyncNet, out: []byte) -> int {
    HEADER :: 1 + 4 + 4 + 8 + 4 + 1
    owned: int = 0
    for player in 0 ..< Players { if net.our_mask & (1 << uint(player)) != 0 { owned += 1 } }
    per_tick: int = owned * size_of(Input)
    if len(out) < HEADER { return 0 }
    out[0] = PACKET_MAGIC
    put_i32(out, 1, net.we_have)
    confirmed := SyncConfirmedTick(sync)
    hash, ok := SyncHash(sync, confirmed)
    if ok && confirmed >= 0 {
        put_i32(out, 5, confirmed)
        endian.unchecked_put_u64le(out[9:], hash)
    } else {
        put_i32(out, 5, -1)
        endian.unchecked_put_u64le(out[9:], 0)
    }
    first: int = net.they_have + 1
    // the window: ticks older than the ring are gone and need no sending (the peer cannot take them either)
    first = max(first, sync.tick - Ring + 1, 0)
    put_i32(out, 17, first)
    count: int = 0
    at: int = HEADER
    for count < INPUTS_MAX && at + per_tick <= len(out) && SyncKnown(sync, first + count, net.our_mask) {
        slot := &sync.slots[(first + count) % (2 * Ring)]
        for player in 0 ..< Players {
            if net.our_mask & (1 << uint(player)) != 0 {
                value: Input = slot.value[player]
                mem.copy(&out[at], &value, size_of(Input))
                at += size_of(Input)
            }
        }
        count += 1
    }
    out[21] = u8(count)
    return at
}

// Takes a packet of the peer: its inputs go into the simulation, its confirmation and hash are remembered, and the hash is compared with ours when that tick is confirmed here.
// false: the packet was refused (damaged, or not for this setup).
SyncNetRead :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring), net: ^SyncNet, data: []byte) -> bool {
    HEADER :: 1 + 4 + 4 + 8 + 4 + 1
    owned: int = 0
    for player in 0 ..< Players { if net.their_mask & (1 << uint(player)) != 0 { owned += 1 } }
    per_tick: int = owned * size_of(Input)
    if len(data) < HEADER || data[0] != PACKET_MAGIC {
        net.packets_bad += 1
        return false
    }
    count: int = int(data[21])
    if count > INPUTS_MAX || len(data) != HEADER + count * per_tick {
        net.packets_bad += 1
        return false
    }
    net.packets_in += 1
    ack: int = get_i32(data, 1)
    net.they_have = max(net.they_have, ack)
    hash_tick: int = get_i32(data, 5)
    if hash_tick > net.remote_hash_tick {
        net.remote_hash_tick = hash_tick
        net.remote_hash = endian.unchecked_get_u64le(data[9:])
    }
    first: int = get_i32(data, 17)
    at: int = HEADER
    for index in 0 ..< count {
        for player in 0 ..< Players {
            if net.their_mask & (1 << uint(player)) != 0 {
                value: Input
                mem.copy(&value, &data[at], size_of(Input))
                at += size_of(Input)
                // a tick out of the window is dropped silently: the peer sends it again until it is confirmed, or the ring has passed it
                SyncInput(sync, player, first + index, value)
            }
        }
    }
    for SyncKnown(sync, net.we_have + 1, net.their_mask) { net.we_have += 1 }
    SyncNetCheck(sync, net)
    return true
}

// Compares the peer's newest hash with ours once the tick is confirmed here; sets `desync_tick` on a difference. Called by `SyncNetRead`, and again by the caller after a
// `SyncAdvance` (the confirmed tick moves with the simulation).
SyncNetCheck :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring), net: ^SyncNet) {
    if net.remote_hash_tick < 0 || net.desync_tick >= 0 { return }
    if net.remote_hash_tick > SyncConfirmedTick(sync) { return }
    ours, ok := SyncHash(sync, net.remote_hash_tick)
    if !ok { return }
    if ours != net.remote_hash { net.desync_tick = net.remote_hash_tick }
}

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
