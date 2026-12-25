package splats

// The sequences of the zstd encoder (`zstd_encode.odin`): a hash chain match finder over one block, the repeat offset coding of RFC 8878 3.1.1.5 and
// the sequences section: each of the three FSE tables is the predefined one, a single symbol or described by the block, whichever is cheapest. A match reaches back inside its own block only.

import "core:math"

ZSTD_HASH_BITS :: 16
ZSTD_WINDOW :: 1 << 18 // how far back a match may reach (the window the frame declares) and the size of the chain ring
ZSTD_SEQUENCES_MAX :: ZSTD_BLOCK_MAX / 3 + 1 // a match is 3 bytes at least

// What the match finder looks at: candidates per position, and the bits it counts a literal and a sequence at. A match is taken when it saves bits.
ZSTD_CHAIN_DEPTH :: 64
ZSTD_CHAIN_DEPTH_FAST :: 12
ZSTD_LITERAL_BITS :: 6
ZSTD_SEQUENCE_BITS :: 12
ZSTD_LAZY_LIMIT :: 48 // a match this long is taken at once
ZSTD_LAZY_BITS :: 4 // what the next position has to save more to win

// One match: `literals` bytes in front of it, then `length` bytes copied from `offset` back. `value` is the offset code word of the format (1 to 3
// repeat offsets, else offset + 3); the codes and states are filled in when the section is written.
ZstdSequence :: struct {
    literals:  u32,
    length:    u32,
    offset:    u32,
    value:     u32,
    ll_code:   u8,
    ml_code:   u8,
    of_code:   u8,
    ll_state:  u16,
    ml_state:  u16,
    of_state:  u16,
}

// The offset word of a match and the repeat offsets after it, the inverse of what `zstdSequences` does when it decodes.
@(private)
zstdOffsetValue :: proc(offset, literals: int, reps: [3]int) -> (value: int, next: [3]int) {
    next = reps
    if literals > 0 {
        switch offset {
        case reps[0]:
            return 1, next
        case reps[1]:
            return 2, {offset, reps[0], reps[2]}
        case reps[2]:
            return 3, {offset, reps[0], reps[1]}
        }
    } else {
        switch {
        case offset == reps[1]:
            return 1, {offset, reps[0], reps[2]}
        case offset == reps[2]:
            return 2, {offset, reps[0], reps[1]}
        case offset == reps[0] - 1 && offset >= 1:
            return 3, {offset, reps[0], reps[1]}
        }
    }
    return offset + 3, {offset, reps[0], reps[1]}
}

@(private = "file")
zstdPrepare :: proc(e: ^ZstdEncoder) -> bool {
    if e.ready { return true }
    zstdBuildFse(&e.lengths, LL_DEFAULT[:], len(LL_DEFAULT), 6) or_return
    zstdBuildFse(&e.offsets, OF_DEFAULT[:], len(OF_DEFAULT), 5) or_return
    zstdBuildFse(&e.matches, ML_DEFAULT[:], len(ML_DEFAULT), 6) or_return
    for c in 0 ..< 16 { e.ll_base[c] = u32(c) }
    base: u32 = 16
    for c in 16 ..< ZSTD_LL_MAX + 1 {
        e.ll_base[c] = base
        base += 1 << LL_BITS[c]
    }
    base = 3
    for c in 0 ..< ZSTD_ML_MAX + 1 {
        e.ml_base[c] = base
        base += 1 << ML_BITS[c]
    }
    e.ready = true
    return true
}

@(private)
zstdMatchLength :: #force_inline proc(p: []u8, at, offset: int) -> int {
    length: int = 0
    limit: int = len(p) - at
    for length < limit && p[at + length] == p[at + length - offset] { length += 1 }
    return length
}

// The position + 1 before `position` with the same hash, 0 at the end of the chain. The chain is a ring of `ZSTD_WINDOW` places: a place that was
// written again by a later position holds a number that is not smaller than `position`, which ends the walk.
@(private)
zstdChainNext :: #force_inline proc(e: ^ZstdEncoder, position: int) -> u32 {
    next: u32 = e.chain[position & (ZSTD_WINDOW - 1)]
    return next if int(next) <= position else 0
}

@(private = "file")
zstdConsider :: proc(p: []u8, at, offset, run: int, reps: [3]int, best_length, best_offset, best_gain: ^int) {
    length: int = zstdMatchLength(p, at, offset)
    if length < 3 { return }
    value, _ := zstdOffsetValue(offset, run, reps)
    gain: int = length * ZSTD_LITERAL_BITS - ZSTD_SEQUENCE_BITS - zstdHighBit(u32(value))
    if gain > best_gain^ {
        best_length^, best_offset^, best_gain^ = length, offset, gain
    }
}

// The best match at `at` (the literals since `start` are in front of it) and the saving it makes; the position goes into the hash chain too.
@(private = "file")
zstdBestMatch :: proc(e: ^ZstdEncoder, p: []u8, at, start: int, reps: [3]int) -> (length, offset, gain: int) {
    run: int = at - start
    for k in 0 ..< 3 {
        if reps[k] <= at { zstdConsider(p, at, reps[k], run, reps, &length, &offset, &gain) }
    }
    hash: u32 = ((u32(p[at]) | u32(p[at + 1]) << 8 | u32(p[at + 2]) << 16) * 2654435761) >> (32 - ZSTD_HASH_BITS)
    candidate: u32 = e.head[hash]
    for _ in 0 ..< (ZSTD_CHAIN_DEPTH_FAST if e.fast else ZSTD_CHAIN_DEPTH) {
        if candidate == 0 { break }
        position: int = int(candidate) - 1
        if at - position > ZSTD_WINDOW { break }
        if length == 0 || (at + length < len(p) && p[at + length] == p[position + length]) {
            zstdConsider(p, at, at - position, run, reps, &length, &offset, &gain)
        }
        candidate = zstdChainNext(e, position)
    }
    e.chain[at & (ZSTD_WINDOW - 1)] = e.head[hash]
    e.head[hash] = u32(at + 1)
    return
}

// Finds the matches of the block `p[first:]` (they may reach back into `p[:first]`); the literals they leave go to `e.literals`. `reps` goes in as the repeat offsets of the frame and comes out as they
// are after the last match. Returns the number of sequences and of literal bytes in all (the tail after the last match included). A match is
// taken when it saves bits, unless the one at the next position saves clearly more (lazy matching: the byte in between stays a literal).
@(private)
zstdFindSequences :: proc(e: ^ZstdEncoder, p: []u8, first: int, reps: ^[3]int) -> (count, literals: int) {
    n: int = len(p)
    at: int = first
    start: int = first
    known: bool = false // the match at `at` was found while looking ahead from the position before
    best_length, best_offset, best_gain: int
    for at + 3 <= n {
        if !known { best_length, best_offset, best_gain = zstdBestMatch(e, p, at, start, reps^) }
        known = false
        if best_gain <= 0 {
            at += 1
            continue
        }
        inserted: int = at // the last position that is in the chain
        if !e.fast && best_length < ZSTD_LAZY_LIMIT && at + 4 <= n {
            length, offset, gain := zstdBestMatch(e, p, at + 1, start, reps^)
            inserted = at + 1
            if gain > best_gain + ZSTD_LAZY_BITS {
                at += 1
                best_length, best_offset, best_gain = length, offset, gain
                known = true
                continue
            }
        }
        run: int = at - start
        value, next := zstdOffsetValue(best_offset, run, reps^)
        e.sequences[count] = {literals = u32(run), length = u32(best_length), offset = u32(best_offset), value = u32(value)}
        count += 1
        reps^ = next
        copy(e.literals[literals:][:run], p[start:][:run])
        literals += run
        // the positions inside the match are found by later matches too
        end: int = at + best_length
        for j in inserted + 1 ..< min(end, n - 2) {
            h: u32 = ((u32(p[j]) | u32(p[j + 1]) << 8 | u32(p[j + 2]) << 16) * 2654435761) >> (32 - ZSTD_HASH_BITS)
            e.chain[j & (ZSTD_WINDOW - 1)] = e.head[h]
            e.head[h] = u32(j + 1)
        }
        at = end
        start = end
    }
    copy(e.literals[literals:][:n - start], p[start:])
    literals += n - start
    return
}

// The literals section of `literals` into `out`: Huffman coded when that is smaller, else RLE for one repeated byte, else raw.
@(private = "file")
zstdLiteralsSection :: proc(out: []u8, literals: []u8) -> (n: int, ok: bool) {
    size: int = len(literals)
    same: bool = size > 1
    for b in literals { if b != literals[0] { same = false; break } }
    header: int = 1 if size < 32 else 2 if size < 4096 else 3
    if !same && size >= 32 {
        packed, packed_ok := zstdEncodeLiterals(out, literals)
        if packed_ok && packed < header + size { return packed, true }
    }
    // raw (type 0) or RLE (type 1): the size in 5, 12 or 20 bits after the 2 type bits and 2 format bits
    kind: u32 = 1 if same else 0
    word: u32
    switch header {
    case 1:
        word = u32(size) << 3 | kind
    case 2:
        word = u32(size) << 4 | 1 << 2 | kind
    case:
        word = u32(size) << 4 | 3 << 2 | kind
    }
    body: int = 1 if same else size
    if len(out) < header + body { return }
    for k in 0 ..< header { out[k] = u8(word >> uint(8 * k)) }
    if same {
        out[header] = literals[0]
    } else {
        copy(out[header:], literals)
    }
    return header + body, true
}

@(private)
zstdCodeOf :: #force_inline proc(base: []u32, value: u32) -> int {
    code: int = len(base) - 1
    for base[code] > value { code -= 1 }
    return code
}

// For each symbol of a table the states that have it, in the order of their baselines: the places a sequence can come from.
ZstdLookup :: struct {
    start:  [ZSTD_ML_MAX + 2]u16,
    states: [512]u16,
}

@(private = "file")
zstdLookupBuild :: proc(l: ^ZstdLookup, table: ^ZstdFse) {
    size: int = 1 << uint(table.log)
    l.start = {}
    for x in 0 ..< size { l.start[int(table.entries[x].symbol) + 1] += 1 }
    for s in 1 ..< len(l.start) { l.start[s] += l.start[s - 1] }
    fill: [ZSTD_ML_MAX + 2]u16 = l.start
    for x in 0 ..< size {
        symbol: int = int(table.entries[x].symbol)
        l.states[fill[symbol]] = u16(x)
        fill[symbol] += 1
    }
    for symbol in 0 ..< len(l.start) - 1 {
        // insertion sort by baseline: the entries of a symbol come in the order of the table, whose baselines wrap
        for i in int(l.start[symbol]) + 1 ..< int(l.start[symbol + 1]) {
            moving: u16 = l.states[i]
            j: int = i
            for j > int(l.start[symbol]) && table.entries[l.states[j - 1]].baseline > table.entries[moving].baseline {
                l.states[j] = l.states[j - 1]
                j -= 1
            }
            l.states[j] = moving
        }
    }
}

// The state of the table that has `symbol` and, unless it is the first one picked, reaches `next` through its bits.
@(private = "file")
zstdPickState :: proc(l: ^ZstdLookup, table: ^ZstdFse, symbol: u8, next: int, first: bool) -> (state: u16, ok: bool) {
    low: int = int(l.start[symbol])
    high: int = int(l.start[int(symbol) + 1])
    if low == high { return }
    if first { return l.states[low], true }
    // the last state of the symbol whose baseline is not above `next`
    for high - low > 1 {
        middle: int = (low + high) / 2
        if int(table.entries[l.states[middle]].baseline) <= next { low = middle } else { high = middle }
    }
    entry: ZstdEntry = table.entries[l.states[low]]
    if int(entry.baseline) <= next && next < int(entry.baseline) + 1 << entry.nbits { return l.states[low], true }
    return
}

// Normalized counts of `hist` for a table of 1 << log states: every symbol that occurs keeps at least one, the rest follows the shares.
@(private = "file")
zstdNormalize :: proc(hist: []u32, total, log: int, counts: ^[ZSTD_ML_MAX + 1]i16) {
    size: int = 1 << uint(log)
    sum: int = 0
    for s in 0 ..< len(hist) {
        counts[s] = 0
        if hist[s] > 0 {
            counts[s] = i16(max(1, int(hist[s]) * size / total))
            sum += int(counts[s])
        }
    }
    // the rounding left a few states over or short: the symbol that gains most (or loses least) takes them
    for sum < size {
        best: int = -1
        for s in 0 ..< len(hist) {
            if hist[s] == 0 { continue }
            if best < 0 || u64(hist[s]) * u64(counts[best]) > u64(hist[best]) * u64(counts[s]) { best = s }
        }
        counts[best] += 1
        sum += 1
    }
    for sum > size {
        best: int = -1
        for s in 0 ..< len(hist) {
            if hist[s] == 0 || counts[s] < 2 { continue }
            if best < 0 || u64(hist[s]) * u64(counts[best]) < u64(hist[best]) * u64(counts[s]) { best = s }
        }
        counts[best] -= 1
        sum -= 1
    }
}

// What `which` table of a block is: remembered as the next block's "same as before", but only once the block is the one written (`zstdCommitTables`).
@(private = "file")
zstdKeepTable :: proc(e: ^ZstdEncoder, which: int, table: ^ZstdFse, counts: []i16) {
    e.next[which] = table^
    e.next_counts[which] = {}
    copy(e.next_counts[which][:], counts)
}

// The tables of the block that was written are the ones the next block can repeat (mode 3).
@(private)
zstdCommitTables :: proc(e: ^ZstdEncoder) {
    e.prev = e.next
    e.prev_counts = e.next_counts
    e.prev_ok = true
}

// Decides how a block sends one of its three tables, by the bits each way takes: predefined (mode 0), one symbol (1), described here (2), or the
// table of the block before (3). Writes the description into `out`.
@(private = "file")
zstdChooseTable :: proc(e: ^ZstdEncoder, which: int, hist: []u32, total: int, out: []u8) -> (mode, used: int, table: ^ZstdFse, ok: bool) {
    predefined: ^ZstdFse = &e.lengths if which == 0 else &e.offsets if which == 1 else &e.matches
    defaults: []i16 = LL_DEFAULT[:] if which == 0 else OF_DEFAULT[:] if which == 1 else ML_DEFAULT[:]
    max_log: int = 8 if which == 1 else 9
    work: ^ZstdFse = &e.work[which]
    present, top: int
    for s in 0 ..< len(hist) {
        if hist[s] > 0 {
            present += 1
            top = s
        }
    }
    best_bits: f64 = math.INF_F64
    // the table of the block before: free when every symbol of this block has a share in it
    if e.prev_ok {
        reuse_bits: f64 = 0
        size_before: f64 = f64(int(1) << uint(e.prev[which].log))
        for s in 0 ..< len(hist) {
            if hist[s] == 0 { continue }
            share: i16 = e.prev_counts[which][s]
            if share == 0 {
                reuse_bits = math.INF_F64
                break
            }
            reuse_bits += f64(hist[s]) * math.log2(size_before / f64(max(share, 1)))
        }
        if reuse_bits < best_bits {
            best_bits, mode, table = reuse_bits, 3, &e.prev[which]
            used = 0
        }
    }
    if present == 1 {
        // a table of one symbol costs a byte and no bits a sequence
        if 8 < best_bits {
            best_bits, mode, used = 8, 1, 1
            work.entries[0] = {baseline = 0, symbol = u8(top), nbits = 0}
            work.log = 0
            work.valid = true
            out[0] = u8(top)
            table = work
        }
    } else {
        predefined_bits: f64 = 0
        size_predefined: f64 = f64(int(1) << uint(predefined.log))
        for s in 0 ..< len(hist) {
            if hist[s] == 0 { continue }
            if s >= len(defaults) { predefined_bits = math.INF_F64; break }
            predefined_bits += f64(hist[s]) * math.log2(size_predefined / f64(max(defaults[s], 1)))
        }
        if predefined_bits < best_bits {
            best_bits, mode, used, table = predefined_bits, 0, 0, predefined
        }
        log: int = min(max_log, max(5, zstdHighBit(u32(present)) + 2, zstdHighBit(u32(total - 1)) - 1))
        counts: [ZSTD_ML_MAX + 1]i16
        zstdNormalize(hist, total, log, &counts)
        custom_bits: f64 = 0
        for s in 0 ..< len(hist) {
            if hist[s] > 0 { custom_bits += f64(hist[s]) * math.log2(f64(int(1) << uint(log)) / f64(counts[s])) }
        }
        described, described_ok := zstdWriteCounts(out, counts[:], top + 1, log)
        if described_ok && custom_bits + 8 * f64(described) < best_bits && zstdBuildFse(work, counts[:], top + 1, log) {
            best_bits, mode, used, table = custom_bits, 2, described, work
        }
    }
    if table == nil { return }
    switch mode {
    case 0:
        zstdKeepTable(e, which, table, defaults)
    case 1:
        one: [ZSTD_ML_MAX + 1]i16
        one[top] = 1
        zstdKeepTable(e, which, table, one[:])
    case 2:
        counts: [ZSTD_ML_MAX + 1]i16
        zstdNormalize(hist, total, work.log, &counts)
        zstdKeepTable(e, which, table, counts[:])
    case 3:
        e.next[which] = e.prev[which]
        e.next_counts[which] = e.prev_counts[which]
    }
    return mode, used, table, true
}

// The sequences section for the first `count` of `e.sequences`, each of the three tables predefined, one symbol or described by the block. The bit
// stream is written backwards: the last sequence first, so each state can be picked to lead to the one after it.
@(private = "file")
zstdSequencesSection :: proc(e: ^ZstdEncoder, out: []u8, count: int) -> (n: int, ok: bool) {
    header: int
    switch {
    case count < 128:
        out[0], header = u8(count), 1
    case count < 0x7f00:
        out[0], out[1], header = u8((count >> 8) + 128), u8(count), 2
    case:
        out[0], out[1], out[2], header = 255, u8(count - 0x7f00), u8((count - 0x7f00) >> 8), 3
    }
    hist_length: [ZSTD_LL_MAX + 1]u32
    hist_offset: [ZSTD_OF_MAX + 1]u32
    hist_match: [ZSTD_ML_MAX + 1]u32
    for i in 0 ..< count {
        s: ^ZstdSequence = &e.sequences[i]
        s.ll_code = u8(zstdCodeOf(e.ll_base[:], s.literals))
        s.ml_code = u8(zstdCodeOf(e.ml_base[:], s.length))
        s.of_code = u8(zstdHighBit(s.value))
        hist_length[s.ll_code] += 1
        hist_offset[s.of_code] += 1
        hist_match[s.ml_code] += 1
    }
    // modes and the descriptions of the tables that have one, in the order length, offset, match
    if len(out) < header + 1 + 3 * 160 { return }
    at: int = header + 1
    tables: [3]^ZstdFse
    modes: [3]int
    hists: [3][]u32 = {hist_length[:], hist_offset[:], hist_match[:]}
    for t in 0 ..< 3 {
        used: int
        modes[t], used, tables[t] = zstdChooseTable(e, t, hists[t], count, out[at:]) or_return
        at += used
        zstdLookupBuild(&e.lookup[t], tables[t])
    }
    out[header] = u8(modes[0] << 6 | modes[1] << 4 | modes[2] << 2)
    for i := count - 1; i >= 0; i -= 1 {
        s: ^ZstdSequence = &e.sequences[i]
        last: bool = i == count - 1
        next_ll, next_ml, next_of: int
        if !last {
            next_ll, next_ml, next_of = int(e.sequences[i + 1].ll_state), int(e.sequences[i + 1].ml_state), int(e.sequences[i + 1].of_state)
        }
        s.ll_state = zstdPickState(&e.lookup[0], tables[0], s.ll_code, next_ll, last) or_return
        s.of_state = zstdPickState(&e.lookup[1], tables[1], s.of_code, next_of, last) or_return
        s.ml_state = zstdPickState(&e.lookup[2], tables[2], s.ml_code, next_ml, last) or_return
    }
    w: ZstdBitWriter = {data = out[at:]}
    for i := count - 1; i >= 0; i -= 1 {
        s: ^ZstdSequence = &e.sequences[i]
        if i < count - 1 {
            // what the decoder reads after this sequence: the next states of length, match, offset; written in the opposite order
            after: ^ZstdSequence = &e.sequences[i + 1]
            entry_of: ZstdEntry = tables[1].entries[s.of_state]
            zstdPut(&w, u64(after.of_state - entry_of.baseline), int(entry_of.nbits))
            entry_ml: ZstdEntry = tables[2].entries[s.ml_state]
            zstdPut(&w, u64(after.ml_state - entry_ml.baseline), int(entry_ml.nbits))
            entry_ll: ZstdEntry = tables[0].entries[s.ll_state]
            zstdPut(&w, u64(after.ll_state - entry_ll.baseline), int(entry_ll.nbits))
        }
        zstdPut(&w, u64(s.literals - e.ll_base[s.ll_code]), int(LL_BITS[s.ll_code]))
        zstdPut(&w, u64(s.length - e.ml_base[s.ml_code]), int(ML_BITS[s.ml_code]))
        zstdPut(&w, u64(s.value - 1 << s.of_code), int(s.of_code))
    }
    first: ^ZstdSequence = &e.sequences[0]
    zstdPut(&w, u64(first.ml_state), tables[2].log)
    zstdPut(&w, u64(first.of_state), tables[1].log)
    zstdPut(&w, u64(first.ll_state), tables[0].log)
    size: int = zstdCloseBackward(&w)
    if w.overflow { return }
    return at + size, true
}

// A compressed block of `piece` with matches: the literals section, then the sequences. Not ok when there is no match or it does not fit; `reps` is
// changed only when it is ok (and the caller takes the block).
@(private)
zstdSequenceBlock :: proc(e: ^ZstdEncoder, content: []u8, first: int, reps: ^[3]int, out: []u8) -> (n: int, ok: bool) {
    zstdPrepare(e) or_return
    if e.best { e.head_saved = e.head } // every pass of the best mode starts from the hash table as the block found it
    after: [3]int = reps^
    first_fast: bool = e.fast
    if e.best { e.fast = true } // the first parse of the best mode only has to give the prices
    count, literals := zstdFindSequences(e, content, first, &after)
    e.fast = first_fast
    if count == 0 { return }
    if e.best {
        for _ in 0 ..< 2 {
            e.head = e.head_saved
            after = reps^
            count, literals = zstdOptimalSequences(e, content, first, &after, count, literals)
        }
        if count == 0 { return }
    }
    at := zstdLiteralsSection(out, e.literals[:literals]) or_return
    size := zstdSequencesSection(e, out[at:], count) or_return
    reps^ = after
    return at + size, true
}
