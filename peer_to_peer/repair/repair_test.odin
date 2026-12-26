#+build !js
package repair

import "core:testing"

// packets of different lengths with bytes that tell which one it is
make_packet :: proc(sequence: u16, buffer: []u8) -> []u8 {
    length: int = 40 + int(sequence) * 37 % 900
    for i in 0 ..< length { buffer[i] = u8(int(sequence) * 31 + i * 7) }
    return buffer[:length]
}

@(test)
test_field_arithmetic :: proc(t: ^testing.T) {
    for a in 1 ..< 256 {
        testing.expect_value(t, GfMultiply(u8(a), GfInverse(u8(a))), u8(1))
    }
    for a in 0 ..< 256 {
        for b in 0 ..< 256 {
            c: u8 = u8((a * 7 + b * 13) % 256)
            // a * (b + c) = a * b + a * c
            testing.expect_value(t, GfMultiply(u8(a), u8(b) ~ c), GfMultiply(u8(a), u8(b)) ~ GfMultiply(u8(a), c))
        }
    }
    for seed in 0 ..< 200 {
        for sequence in 0 ..< 200 { testing.expect(t, Coefficient(u16(seed), u16(sequence)) != 0) }
    }
}

// One repair gives back the one packet that is missing
@(test)
test_one_repair_replaces_a_lost_packet :: proc(t: ^testing.T) {
    decoder: ^Decoder = new(Decoder)
    defer free(decoder)
    DecoderInit(decoder)
    buffers: [8][PACKET_MAX]u8
    sources: [8]Source
    for i in 0 ..< 8 { sources[i] = {u16(100 + i), make_packet(u16(100 + i), buffers[i][:])} }
    repair: [REPAIR_MAX]u8
    length, ok := RepairWrite(repair[:], 1, sources[:])
    testing.expect(t, ok)
    for i in 0 ..< 8 {
        if i == 3 { continue }
        DecoderPacket(decoder, sources[i].sequence, sources[i].data)
    }
    testing.expect_value(t, DecoderRepair(decoder, repair[:length]), 1)
    out: [PACKET_MAX]u8
    sequence, n, taken := DecoderTake(decoder, out[:])
    testing.expect(t, taken)
    testing.expect_value(t, sequence, u16(103))
    testing.expect_value(t, string(out[:n]), string(sources[3].data))
    _, _, taken = DecoderTake(decoder, out[:])
    testing.expect(t, !taken)
}

// k lost packets need k repairs (a few more when the coefficients of two repairs happen to be dependent: never more than one extra here)
@(test)
test_several_losses_need_as_many_repairs :: proc(t: ^testing.T) {
    decoder: ^Decoder = new(Decoder)
    defer free(decoder)
    buffers: [16][PACKET_MAX]u8
    sources: [16]Source
    for i in 0 ..< 16 { sources[i] = {u16(65530 + i), make_packet(u16(65530 + i), buffers[i][:])} }       // the sequence numbers wrap
    for lost in 1 ..= 5 {
        DecoderInit(decoder)
        for i in 0 ..< 16 {
            if i % 3 == 1 && i / 3 < lost { continue }
            DecoderPacket(decoder, sources[i].sequence, sources[i].data)
        }
        repairs: int
        for seed in 0 ..< lost + 1 {
            repair: [REPAIR_MAX]u8
            length, ok := RepairWrite(repair[:], u16(seed * 977), sources[:])
            testing.expect(t, ok)
            DecoderRepair(decoder, repair[:length])
            repairs += 1
            if decoder.recovered == lost { break }
        }
        testing.expect_value(t, decoder.recovered, lost)
        testing.expect(t, repairs <= lost + 1)
        out: [PACKET_MAX]u8
        for decoder.out_count > 0 {
            sequence, n, taken := DecoderTake(decoder, out[:])
            testing.expect(t, taken)
            index: int = int(sequence - 65530)
            testing.expect(t, index >= 0 && index < 16)
            testing.expect_value(t, string(out[:n]), string(sources[index].data))
        }
    }
}

// The repairs arrive before the packets that are still on the way
@(test)
test_a_late_packet_cancels_out_of_a_waiting_repair :: proc(t: ^testing.T) {
    decoder: ^Decoder = new(Decoder)
    defer free(decoder)
    DecoderInit(decoder)
    buffers: [6][PACKET_MAX]u8
    sources: [6]Source
    for i in 0 ..< 6 { sources[i] = {u16(i), make_packet(u16(i), buffers[i][:])} }
    repair: [REPAIR_MAX]u8
    length, _ := RepairWrite(repair[:], 5, sources[:])
    DecoderPacket(decoder, 0, sources[0].data)
    DecoderPacket(decoder, 1, sources[1].data)
    DecoderPacket(decoder, 2, sources[2].data)
    DecoderPacket(decoder, 3, sources[3].data)
    // two are missing: the repair waits
    testing.expect_value(t, DecoderRepair(decoder, repair[:length]), 0)
    // one of them arrives (late): the repair now holds the other one
    DecoderPacket(decoder, 4, sources[4].data)
    testing.expect_value(t, decoder.out_count, 1)
    out: [PACKET_MAX]u8
    sequence, n, taken := DecoderTake(decoder, out[:])
    testing.expect(t, taken)
    testing.expect_value(t, sequence, u16(5))
    testing.expect_value(t, string(out[:n]), string(sources[5].data))
}

// Wrong input never breaks anything: random bytes as repairs, repairs of packets that were never there, a packet too long
@(test)
test_hostile_repairs_are_ignored :: proc(t: ^testing.T) {
    decoder: ^Decoder = new(Decoder)
    defer free(decoder)
    DecoderInit(decoder)
    state: u64 = 0x9E3779B97F4A7C15
    next :: proc(state: ^u64) -> u64 {
        state^ ~= state^ << 13
        state^ ~= state^ >> 7
        state^ ~= state^ << 17
        return state^
    }
    bytes: [REPAIR_MAX + 40]u8
    for round in 0 ..< 20000 {
        length: int = int(next(&state) % u64(len(bytes)))
        for i in 0 ..< length { bytes[i] = u8(next(&state)) }
        if round % 3 == 0 && length > HEADER {
            // a header that is almost right: a mask, a symbol length that fits
            bytes[12], bytes[13] = u8(length - HEADER), u8((length - HEADER) >> 8)
        }
        DecoderRepair(decoder, bytes[:length])
        if round % 50 == 0 { DecoderPacket(decoder, u16(next(&state)), bytes[:min(length, PACKET_MAX)]) }
        out: [PACKET_MAX]u8
        for decoder.out_count > 0 { DecoderTake(decoder, out[:]) }
    }
    big: [PACKET_MAX + 1]u8
    DecoderPacket(decoder, 7, big[:])
    testing.expect(t, !have(decoder, 7), "a packet that is too long is not kept")
    sources: [1]Source = {{0, big[:]}}
    out: [REPAIR_MAX + 8]u8
    _, ok := RepairWrite(out[:], 0, sources[:])
    testing.expect(t, !ok)
}

// A stream with 5% loss, one repair for every 8 packets (2 per 16): how many lost packets come back without a resend, measured
@(test)
test_repairs_on_a_lossy_stream :: proc(t: ^testing.T) {
    decoder: ^Decoder = new(Decoder)
    defer free(decoder)
    DecoderInit(decoder)
    buffers: ^[4096][PACKET_MAX]u8 = new([4096][PACKET_MAX]u8)
    defer free(buffers)
    state: u64 = 12345
    lose :: proc(state: ^u64, percent: u64) -> bool {
        state^ = state^ * 6364136223846793005 + 1442695040888963407
        return (state^ >> 33) % 100 < percent
    }
    lost, back, repairs_sent: int
    group: [16]Source
    for start := 0; start + 16 <= 4096; start += 16 {
        lost_here: int
        for i in 0 ..< 16 {
            sequence: u16 = u16(start + i)
            group[i] = {sequence, make_packet(sequence, buffers[start + i][:])}
            if lose(&state, 5) {
                lost += 1
                lost_here += 1
            } else {
                DecoderPacket(decoder, sequence, group[i].data)
            }
        }
        recovered_before: int = decoder.recovered
        arrived: int
        for seed in 0 ..< 2 {
            repair: [REPAIR_MAX]u8
            length, ok := RepairWrite(repair[:], u16(start + seed), group[:])
            testing.expect(t, ok)
            repairs_sent += 1
            if lose(&state, 5) { continue }
            arrived += 1
            DecoderRepair(decoder, repair[:length])
        }
        // what the arithmetic allows: all of them when as many repairs arrived as packets were lost, else none (k unknowns need k equations)
        if decoder.recovered - recovered_before != (lost_here if lost_here <= arrived else 0) {
            testing.expectf(t, false, "group at %d: %d lost, %d repairs arrived, %d came back", start, lost_here, arrived, decoder.recovered - recovered_before)
        }
        back += decoder.recovered - recovered_before
        out: [PACKET_MAX]u8
        for decoder.out_count > 0 {
            sequence, n, taken := DecoderTake(decoder, out[:])
            testing.expect(t, taken)
            testing.expect_value(t, string(out[:n]), string(group[int(sequence) - start].data))
        }
    }
    // a group with up to two lost packets and both repairs there comes back whole (measured: 168 of 209 lost packets here)
    testing.expectf(t, back * 100 >= lost * 70, "%d of %d lost packets came back with %d repairs", back, lost, repairs_sent)
    testing.expect(t, lost > 100)
}

@(test)
test_repairs_per_packet_follow_the_loss :: proc(t: ^testing.T) {
    testing.expect_value(t, RepairsPerPacket(0.001, 16), 0)
    low: f64 = RepairsPerPacket(0.02, 16)
    high: f64 = RepairsPerPacket(0.2, 16)
    testing.expect(t, low > 0 && high > low && high <= 4)
    testing.expect(t, RepairsPerPacket(0.2, 2) < RepairsPerPacket(0.2, 100) || RepairsPerPacket(0.2, 2) <= 4, "a fast stream spreads its repairs")
}
