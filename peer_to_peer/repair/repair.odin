package repair

// Forward error correction for a datagram stream with sequence numbers: a repair packet is a random linear combination, over GF(256), of up to COVER_MAX packets that were sent
// lately. A receiver that misses k of the packets a repair covers rebuilds them from any k repairs, so one repair takes the place of whichever packet went missing and a stream of
// many packets needs less than one repair per packet (copying a packet costs one per packet). The idea and its parameters come from the reliable channel of PurrRelay's LiteNetLib
// (references/PurrRelay, `ReliableChannel.cs`, "Repairs"); the wire format here is our own and not compatible with it.
//
// This package knows nothing of a transport: the sender hands the packets it wants covered to `RepairWrite`, the receiver tells the `Decoder` about every packet that arrived
// (`DecoderPacket`) and every repair (`DecoderRepair`) and takes the packets that came back (`DecoderTake`). How many repairs to send, and when, is the caller's rate: see
// `RepairsPerPacket`.
//
// No allocation: a Decoder is a big fixed struct (about 0.45 MB), allocate it once. Everything that arrives from the network is checked, a wrong repair is ignored.
//
// Limits: packets up to PACKET_MAX bytes; a repair covers packets that lie within 64 sequence numbers of each other; the decoder keeps WINDOW sequence numbers and ROWS_MAX
// repairs that are waiting for more; a packet that arrived before the decoder saw it (older than WINDOW, or overwritten) cannot be cancelled out of a repair, so that repair is
// dropped. Not secret: a repair carries the same bytes as the packets it covers, seal after the repair if the packets are sealed.

import "core:math"

COVER_MAX :: 32                      // packets one repair covers
PACKET_MAX :: 1200                   // bytes of a covered packet
SYMBOL_MAX :: PACKET_MAX + 2         // the covered packet and its length
WINDOW :: 256                        // sequence numbers the decoder tracks (a power of two)
ROWS_MAX :: 32                       // repairs that wait for packets that are still missing
HEADER :: 14                         // base sequence u16, mask u64, seed u16, symbol length u16 (all little endian)
REPAIR_MAX :: HEADER + SYMBOL_MAX    // the largest repair

#assert(WINDOW & (WINDOW - 1) == 0 && WINDOW >= 64)

// ---- GF(256), polynomial 0x11D

@(private)
gf_exp: [512]u8
@(private)
gf_log: [256]u8
@(private)
gf_product: [256 * 256]u8            // product of a and b at [a << 8 | b]: one lookup per byte

@(init, private)
gf_init :: proc "contextless" () {
    x: int = 1
    for i in 0 ..< 255 {
        gf_exp[i] = u8(x)
        gf_log[x] = u8(i)
        x <<= 1
        if x & 0x100 != 0 { x ~= 0x11D }
    }
    for i in 255 ..< 512 { gf_exp[i] = gf_exp[i - 255] }
    for a in 1 ..< 256 {
        for b in 1 ..< 256 { gf_product[a << 8 | b] = gf_exp[int(gf_log[a]) + int(gf_log[b])] }
    }
}

GfInverse :: proc "contextless" (value: u8) -> u8 {
    assert_contextless(value != 0, "no inverse of zero")
    return gf_exp[255 - int(gf_log[value])]
}

GfMultiply :: proc "contextless" (a: u8, b: u8) -> u8 {
    return gf_product[int(a) << 8 | int(b)]
}

// destination += coefficient * source, over the length of `source`
@(private)
gf_muladd :: proc "contextless" (destination: []u8, source: []u8, coefficient: u8) {
    if coefficient == 0 { return }
    row: int = int(coefficient) << 8
    for i in 0 ..< len(source) { destination[i] ~= gf_product[row | int(source[i])] }
}

@(private)
gf_scale :: proc "contextless" (buffer: []u8, coefficient: u8) {
    row: int = int(coefficient) << 8
    for i in 0 ..< len(buffer) { buffer[i] = gf_product[row | int(buffer[i])] }
}

// A nonzero coefficient that both ends derive from the seed of a repair and the sequence number of one packet it covers
Coefficient :: proc "contextless" (seed: u16, sequence: u16) -> u8 {
    x: u32 = u32(seed) * 0x9E3779B1 ~ u32(sequence) * 0x85EBCA77
    x ~= x >> 15
    x *= 0x2C1B3C6D
    x ~= x >> 12
    return u8(1 + x % 255)
}

// ---- the sender

Source :: struct {
    sequence: u16,
    data:     []u8,                  // the packet as it was sent, at most PACKET_MAX bytes
}

// Writes the repair for `sources` (1 to COVER_MAX packets whose sequence numbers lie within 64 of each other, any order) with the coefficients of `seed`. Use another seed for
// every repair over the same packets: the repairs are then independent. false: no sources, too many, too far apart, a packet too long, or `out` too small (REPAIR_MAX is enough).
RepairWrite :: proc(out: []u8, seed: u16, sources: []Source) -> (length: int, ok: bool) {
    if len(sources) == 0 || len(sources) > COVER_MAX { return 0, false }
    // the base is the oldest packet: the one every other is less than 64 after
    base: u16
    found: bool
    for candidate in sources {
        fits: bool = true
        for other in sources {
            if other.sequence - candidate.sequence >= 64 { fits = false; break }
        }
        if fits { base, found = candidate.sequence, true; break }
    }
    if !found { return 0, false }
    symbol: int
    mask: u64
    for source in sources {
        if len(source.data) > PACKET_MAX { return 0, false }
        symbol = max(symbol, 2 + len(source.data))
        mask |= u64(1) << (source.sequence - base)
    }
    if len(out) < HEADER + symbol { return 0, false }
    put_u16(out[0:], base)
    put_u64(out[2:], mask)
    put_u16(out[10:], seed)
    put_u16(out[12:], u16(symbol))
    body: []u8 = out[HEADER:HEADER + symbol]
    for &b in body { b = 0 }
    entry: [SYMBOL_MAX]u8
    for source in sources {
        n: int = entry_write(entry[:], source.data)
        gf_muladd(body, entry[:n], Coefficient(seed, source.sequence))
    }
    return HEADER + symbol, true
}

// How many repairs per packet a stream wants, from the loss measured on it (0..1) and the time between its packets: the burst of losses that the repairs must be able to
// cover is the one that happens less than `stalls_per_second` times a second, and the repairs of a burst are spread over `recovery_ms` of good datagrams. At most 4. Below
// 0.5% loss nothing is sent (the ordinary resend is cheaper). The same rule as PurrRelay's, with its constants as defaults.
RepairsPerPacket :: proc(loss: f64, interval_ms: f64, stalls_per_second: f64 = 0.003, recovery_ms: f64 = 33) -> f64 {
    p: f64 = min(0.9, loss)
    if p < 0.005 || interval_ms <= 0 { return 0 }
    burst: int = int(math.ceil(math.ln(stalls_per_second * interval_ms / 1000) / math.ln(p))) - 1
    spread: f64 = max(1, recovery_ms / interval_ms)
    return min(4, f64(max(1, burst)) / spread)
}

// ---- the receiver

Row :: struct {
    coefficients: [WINDOW]u8,        // by sequence % WINDOW: the packets that are still missing
    symbol:       [SYMBOL_MAX]u8,
    length:       int,
    pivot:        int,               // the slot whose coefficient is 1 and the only one that no other row has
    used:         bool,
}

Decoder :: struct {
    entry_sequence: [WINDOW]i32,     // the sequence number the entry of that slot is of, -1: none
    entries:        [WINDOW][SYMBOL_MAX]u8,
    missing_sequence: [WINDOW]u16,   // the sequence a slot stands for in the rows
    rows:           [ROWS_MAX]Row,
    row_count:      int,
    // what came back, taken by `DecoderTake` (oldest first)
    out_sequence:   [ROWS_MAX]u16,
    out_slot:       [ROWS_MAX]int,
    out_count:      int,
    floor:          u16,             // packets older than this were taken care of already and are not asked for
    have_floor:     bool,
    recovered:      int,             // statistics
    repairs_used:   int,
    repairs_wasted: int,
}

DecoderInit :: proc(decoder: ^Decoder) {
    decoder^ = {}
    for i in 0 ..< WINDOW { decoder.entry_sequence[i] = -1 }
}

// The caller delivered everything before `sequence` (or gave it up): a repair only has to restore the packets from here on
DecoderFloor :: proc(decoder: ^Decoder, sequence: u16) {
    decoder.floor, decoder.have_floor = sequence, true
}

// Every packet that arrives, in any order: it is kept to be cancelled out of repairs, and a repair that waits for it is reduced
DecoderPacket :: proc(decoder: ^Decoder, sequence: u16, data: []u8) {
    if len(data) > PACKET_MAX { return }
    slot: int = int(sequence) % WINDOW
    n: int = entry_write(decoder.entries[slot][:], data)
    decoder.entry_sequence[slot] = i32(sequence)
    cancel_from_rows(decoder, slot, sequence, decoder.entries[slot][:n])
}

// A repair that arrived. Returns how many packets came back with it (`DecoderTake` gives them).
DecoderRepair :: proc(decoder: ^Decoder, repair: []u8) -> int {
    before: int = decoder.out_count
    repair_add(decoder, repair)
    return decoder.out_count - before
}

// The next packet that a repair gave back: its sequence number and its bytes copied into `out`. false: none.
DecoderTake :: proc(decoder: ^Decoder, out: []u8) -> (sequence: u16, length: int, ok: bool) {
    if decoder.out_count == 0 { return }
    sequence = decoder.out_sequence[0]
    slot: int = decoder.out_slot[0]
    for i in 1 ..< decoder.out_count {
        decoder.out_sequence[i - 1], decoder.out_slot[i - 1] = decoder.out_sequence[i], decoder.out_slot[i]
    }
    decoder.out_count -= 1
    entry: []u8 = decoder.entries[slot][:]
    length = int(entry[0]) | int(entry[1]) << 8
    if length > PACKET_MAX || length > len(out) { return sequence, 0, false }
    copy(out, entry[2:2 + length])
    return sequence, length, true
}

// Is this packet in the cache (it arrived, or a repair gave it back)?
@(private)
have :: proc(decoder: ^Decoder, sequence: u16) -> bool {
    return decoder.entry_sequence[int(sequence) % WINDOW] == i32(sequence)
}

@(private)
repair_add :: proc(decoder: ^Decoder, repair: []u8) {
    if len(repair) < HEADER { return }
    base: u16 = get_u16(repair[0:])
    mask: u64 = get_u64(repair[2:])
    seed: u16 = get_u16(repair[10:])
    length: int = int(get_u16(repair[12:]))
    if mask == 0 || length < 2 || length > SYMBOL_MAX || HEADER + length > len(repair) { return }
    // a repair that covers nothing that is missing is no use
    any_missing: bool
    for offset in 0 ..< 64 {
        if mask & (u64(1) << uint(offset)) == 0 { continue }
        sequence: u16 = base + u16(offset)
        if !have(decoder, sequence) && !older(decoder, sequence) { any_missing = true }
    }
    if !any_missing { decoder.repairs_wasted += 1; return }
    row: ^Row = free_row(decoder)
    if row == nil { return }
    row^ = {}
    row.used = true
    row.length = length
    copy(row.symbol[:length], repair[HEADER:HEADER + length])
    for offset in 0 ..< 64 {
        if mask & (u64(1) << uint(offset)) == 0 { continue }
        sequence: u16 = base + u16(offset)
        coefficient: u8 = Coefficient(seed, sequence)
        slot: int = int(sequence) % WINDOW
        if have(decoder, sequence) {
            entry: []u8 = decoder.entries[slot][:]
            entry_length: int = 2 + (int(entry[0]) | int(entry[1]) << 8)
            if entry_length > length { row.used = false; return }
            gf_muladd(row.symbol[:entry_length], entry[:entry_length], coefficient)
        } else if older(decoder, sequence) {
            // delivered long ago and no longer in the cache: it cannot be cancelled out
            row.used = false
            return
        } else {
            if row.coefficients[slot] != 0 { row.used = false; return }       // two sequences of the window on one slot
            // another repair that waits for this slot waits for the same packet, else the window has wrapped and nothing here is true
            for &other in decoder.rows {
                if other.used && &other != row && other.coefficients[slot] != 0 && decoder.missing_sequence[slot] != sequence {
                    row.used = false
                    return
                }
            }
            row.coefficients[slot] = coefficient
            decoder.missing_sequence[slot] = sequence
        }
    }
    reduce_and_keep(decoder, row)
}

// Older than the floor, or further behind the newest packet than the window holds
@(private)
older :: proc(decoder: ^Decoder, sequence: u16) -> bool {
    return decoder.have_floor && decoder.floor - sequence < 0x8000 && sequence != decoder.floor
}

@(private)
free_row :: proc(decoder: ^Decoder) -> ^Row {
    for &row in decoder.rows {
        if !row.used { return &row }
    }
    return nil
}

// Row echelon form over the missing packets: reduce by the rows that exist, keep what is left (when it says something new), and give back every packet that is known now
@(private)
reduce_and_keep :: proc(decoder: ^Decoder, row: ^Row) {
    for &other in decoder.rows {
        if !other.used || &other == row { continue }
        factor: u8 = row.coefficients[other.pivot]
        if factor != 0 { subtract(row, &other, factor) }
    }
    pivot: int = -1
    for slot in 0 ..< WINDOW {
        if row.coefficients[slot] != 0 { pivot = slot; break }
    }
    if pivot < 0 {
        row.used = false                 // it said nothing that the others did not
        decoder.repairs_wasted += 1
        return
    }
    scale: u8 = GfInverse(row.coefficients[pivot])
    gf_scale(row.coefficients[:], scale)
    gf_scale(row.symbol[:row.length], scale)
    row.pivot = pivot
    decoder.repairs_used += 1
    // the other rows must not hold this pivot any more
    for &other in decoder.rows {
        if !other.used || &other == row { continue }
        factor: u8 = other.coefficients[pivot]
        if factor != 0 { subtract(&other, row, factor) }
    }
    harvest(decoder)
}

// target -= factor * source (in GF(2^8) a subtraction is the same as an addition)
@(private)
subtract :: proc(target: ^Row, source: ^Row, factor: u8) {
    gf_muladd(target.coefficients[:], source.coefficients[:], factor)
    if source.length > target.length { target.length = source.length }
    gf_muladd(target.symbol[:source.length], source.symbol[:source.length], factor)
}

// Rows with one missing packet left hold that packet
@(private)
harvest :: proc(decoder: ^Decoder) {
    for again: bool = true; again; {
        again = false
        for &row in decoder.rows {
            if !row.used { continue }
            count: int
            slot: int
            for candidate in 0 ..< WINDOW {
                if row.coefficients[candidate] != 0 { count += 1; slot = candidate }
                if count > 1 { break }
            }
            if count != 1 { continue }
            // the one packet that is left, whatever the row's pivot says: a row that other rows were subtracted from may have lost its pivot (its coefficient there is 0) and holds
            // the packet in another slot, and not with the coefficient 1
            if row.coefficients[slot] != 1 {
                gf_scale(row.symbol[:row.length], GfInverse(row.coefficients[slot]))
                row.coefficients[slot] = 1
            }
            length: int = int(row.symbol[0]) | int(row.symbol[1]) << 8
            row.used = false
            if length + 2 > row.length || length > PACKET_MAX { continue }
            sequence: u16 = decoder.missing_sequence[slot]
            copy(decoder.entries[slot][:row.length], row.symbol[:row.length])
            decoder.entry_sequence[slot] = i32(sequence)
            if decoder.out_count < ROWS_MAX {
                decoder.out_sequence[decoder.out_count], decoder.out_slot[decoder.out_count] = sequence, slot
                decoder.out_count += 1
                decoder.recovered += 1
            }
            cancel_from_rows(decoder, slot, sequence, decoder.entries[slot][:row.length])
            again = true
        }
    }
}

// A packet of `slot` is known now: take it out of every repair that waits for it
@(private)
cancel_from_rows :: proc(decoder: ^Decoder, slot: int, sequence: u16, entry: []u8) {
    for &row in decoder.rows {
        if !row.used { continue }
        coefficient: u8 = row.coefficients[slot]
        if coefficient == 0 { continue }
        if decoder.missing_sequence[slot] != sequence || len(entry) > row.length {
            row.used = false             // the entry is longer than the repair: it cannot belong to it
            continue
        }
        gf_muladd(row.symbol[:len(entry)], entry, coefficient)
        row.coefficients[slot] = 0
    }
    // a row that has lost its pivot to this cancel has no pivot any more: find the next, or drop it when nothing is left
    for &row in decoder.rows {
        if !row.used || row.coefficients[row.pivot] != 0 { continue }
        next: int = -1
        for s in 0 ..< WINDOW {
            if row.coefficients[s] != 0 { next = s; break }
        }
        if next < 0 {
            row.used = false
            continue
        }
        scale: u8 = GfInverse(row.coefficients[next])
        gf_scale(row.coefficients[:], scale)
        gf_scale(row.symbol[:row.length], scale)
        row.pivot = next
    }
    harvest(decoder)
}

// ---- bytes

// [length u16][data]: the symbol of one packet (a repair is as long as the longest, the others are padded with zeros)
@(private)
entry_write :: proc(out: []u8, data: []u8) -> int {
    out[0], out[1] = u8(len(data)), u8(len(data) >> 8)
    copy(out[2:], data)
    return 2 + len(data)
}

@(private)
put_u16 :: proc(out: []u8, value: u16) {
    out[0], out[1] = u8(value), u8(value >> 8)
}

@(private)
put_u64 :: proc(out: []u8, value: u64) {
    for i in 0 ..< 8 { out[i] = u8(value >> uint(8 * i)) }
}

@(private)
get_u16 :: proc(data: []u8) -> u16 {
    return u16(data[0]) | u16(data[1]) << 8
}

@(private)
get_u64 :: proc(data: []u8) -> u64 {
    value: u64
    for i in 0 ..< 8 { value |= u64(data[i]) << uint(8 * i) }
    return value
}
