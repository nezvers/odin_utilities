// The packet of a deterministic simulation between two peers, independent of the transport (a `Link` message sent unreliably, a UDP datagram, a test queue). One packet per
// tick and direction, nothing reliable: it carries every input of the sender's players that the receiver has not confirmed yet (so a lost packet is repaired by the next
// one), the number of the newest tick the sender has all inputs of the receiver's players for (the confirmation), and the world hash of its newest confirmed tick (desync
// detection). The sender owns some players (`SyncNet.our_mask`), the receiver the others it knows from `their_mask`; the inputs are the raw bytes of `Input` (fixed size, no
// pointers, little endian machines like every target here), the header is little endian.
//   byte 0: PACKET_MAGIC | i8 late (how late the receiver's inputs came to the sender, in ticks; negative: early) | i32 ack (-1: nothing) | i32 hash_tick (-1: none) | u64 hash | i32 first | u8 count | u8 epoch (admissions seen: a packet of another is dropped) | count * owned players * size_of(Input)
// On a `Link`: `LinkSend(link, peer, packet[:n], false, now)` each tick, `SyncNetRead` for each message `LinkReceive` gives. Several peers: one `SyncNet` per remote peer, every
// peer sends the inputs of its own players to all others (a star host forwards, or a mesh). Limits: at most INPUTS_MAX ticks of inputs per packet (a peer further behind waits for the
// ring to move on: `SyncCanAdvance` stops the simulation first), at most 32 players.
package sim_sync

import "core:encoding/endian"
import "core:mem"

_, _ :: endian, mem

PACKET_MAGIC :: 0xAA        // 0xA7 had no lateness byte, 0xA8 no epoch; 0xA9 is the join messages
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
    late_max:         int,      // the latest an input of the peer came here in this window: our tick minus its tick (negative: early)
    late_writes:      int,
    late_report:      int,      // what the last window said: sent to the peer
    their_late:       int,      // what the peer says of our inputs
    advise_wait:      int,
    deepest:          int,      // the deepest rollback seen by `SyncNetAdvise` in this window
    epoch:            u8,       // admissions applied on this end: packets carry it, and only those of the same epoch are read
    hash_floor:       int,      // hashes of ticks up to this one are not taken (a player was admitted there: older hashes come from a world without it)
}

LATE_WINDOW :: 30               // packets between two reports
ADVISE_EVERY :: 60              // ticks between two changes of the input delay: a change needs a window to show in the next report
LATE_UNSET :: -1000

SyncNetInit :: proc(net: ^SyncNet, our_mask: u32, their_mask: u32) {
    assert(our_mask & their_mask == 0)
    net^ = {our_mask = our_mask, their_mask = their_mask, they_have = -1, we_have = -1, remote_hash_tick = -1, desync_tick = -1, late_max = LATE_UNSET, advise_wait = ADVISE_EVERY, hash_floor = -1}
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
    HEADER :: 1 + 1 + 4 + 4 + 8 + 4 + 1 + 1
    owned: int = 0
    for player in 0 ..< Players { if net.our_mask & (1 << uint(player)) != 0 { owned += 1 } }
    per_tick: int = owned * size_of(Input)
    if len(out) < HEADER { return 0 }
    out[0] = PACKET_MAGIC
    net.late_writes += 1
    if net.late_writes >= LATE_WINDOW {
        if net.late_max != LATE_UNSET { net.late_report = net.late_max }
        net.late_max = LATE_UNSET
        net.late_writes = 0
    }
    out[1] = u8(i8(clamp(net.late_report, -127, 127)))
    put_i32(out, 2, net.we_have)
    confirmed := SyncConfirmedTick(sync)
    hash, ok := SyncHash(sync, confirmed)
    if ok && confirmed >= 0 {
        put_i32(out, 6, confirmed)
        endian.unchecked_put_u64le(out[10:], hash)
    } else {
        put_i32(out, 6, -1)
        endian.unchecked_put_u64le(out[10:], 0)
    }
    first: int = net.they_have + 1
    // the window: ticks older than the ring are gone and need no sending (the peer cannot take them either)
    first = max(first, sync.tick - Ring + 1, 0)
    put_i32(out, 18, first)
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
    out[22] = u8(count)
    out[23] = net.epoch
    return at
}

// Takes a packet of the peer: its inputs go into the simulation, its confirmation and hash are remembered, and the hash is compared with ours when that tick is confirmed here.
// false: the packet was refused (damaged, or not for this setup).
SyncNetRead :: proc(sync: ^$S/Sync($World, $Input, $Players, $Ring), net: ^SyncNet, data: []byte) -> bool {
    HEADER :: 1 + 1 + 4 + 4 + 8 + 4 + 1 + 1
    owned: int = 0
    for player in 0 ..< Players { if net.their_mask & (1 << uint(player)) != 0 { owned += 1 } }
    per_tick: int = owned * size_of(Input)
    if len(data) < HEADER || data[0] != PACKET_MAGIC {
        net.packets_bad += 1
        return false
    }
    count: int = int(data[22])
    if data[23] != net.epoch {
        // from before (or after) an admission that this end has not seen (or already passed): its acknowledgements and inputs mean another split of the players
        net.packets_bad += 1
        return false
    }
    if count > INPUTS_MAX || len(data) != HEADER + count * per_tick {
        net.packets_bad += 1
        return false
    }
    net.packets_in += 1
    net.their_late = int(i8(data[1]))
    ack: int = get_i32(data, 2)
    net.they_have = max(net.they_have, ack)
    hash_tick: int = get_i32(data, 6)
    if hash_tick > net.remote_hash_tick && hash_tick > net.hash_floor {
        net.remote_hash_tick = hash_tick
        net.remote_hash = endian.unchecked_get_u64le(data[10:])
    }
    first: int = get_i32(data, 18)
    at: int = HEADER
    for index in 0 ..< count {
        for player in 0 ..< Players {
            if net.their_mask & (1 << uint(player)) != 0 {
                value: Input
                mem.copy(&value, &data[at], size_of(Input))
                at += size_of(Input)
                // a tick out of the window is dropped silently: the peer sends it again until it is confirmed, or the ring has passed it
                if !SyncKnown(sync, first + index, 1 << uint(player)) && first + index >= 0 {
                    net.late_max = max(net.late_max, sync.tick - (first + index))
                }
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

// The input delay to use next, from what the peer says about how late our inputs reach it: a delay that is too short makes it roll back (they came more than a tick late),
// one that is too long only makes the game answer later (they came more than three ticks early). `depth` is `SyncRollbackDepth` and `budget` the ticks a rollback may cost
// (0: ignore the cost). Call once a tick; it changes the delay at most once in ADVISE_EVERY ticks.
SyncNetAdvise :: proc(net: ^SyncNet, delay: int, lowest: int, highest: int, depth: int = 0, budget: int = 0) -> int {
    net.advise_wait -= 1
    net.deepest = max(net.deepest, depth)
    if net.advise_wait > 0 { return delay }
    // a rollback that played more ticks again than the budget costs more than a longer delay: one more tick of delay (Cheetah does this by time, we count ticks so that the
    // answer is the same on every machine and in every test)
    expensive := budget > 0 && net.deepest > budget
    net.deepest = 0
    if expensive && net.their_late <= 1 { return min(highest, delay + 1) }
    net.advise_wait = ADVISE_EVERY
    if net.their_late > 1 { return min(highest, delay + net.their_late - 1) }
    if net.their_late < -3 { return max(lowest, delay - 1) }
    return delay
}

// After a repair (`SyncRestore`): forget the difference and the hash it was found by, the next confirmed tick tells whether the two are in step now
SyncNetResetDesync :: proc(net: ^SyncNet) {
    net.desync_tick = -1
    net.remote_hash_tick = -1
}

// After a late join (`SyncJoin` + `SyncJoinCatchUp` up to `tick`): everything of this peer's players up to `tick` is held, the ticks before the checkpoint are not in the window
// and never will be, so the acknowledgement starts there
SyncNetJoined :: proc(net: ^SyncNet, tick: int) {
    net.we_have = max(net.we_have, tick)
}

// A player was admitted at `tick` (`SyncAdmit`) on this end: the masks change to the new split of the players, a hash of the world before it is no use, and the difference found
// so far is forgotten
SyncNetAdmitted :: proc(net: ^SyncNet, tick: int, our_mask: u32, their_mask: u32) {
    assert(our_mask & their_mask == 0)
    net.our_mask, net.their_mask = our_mask, their_mask
    net.hash_floor = tick
    net.epoch += 1
    // everything of the ticks up to `tick` is moot now (the world after it is shared), so nothing of them is waited for or sent
    net.they_have, net.we_have = tick, tick
    SyncNetResetDesync(net)
}
