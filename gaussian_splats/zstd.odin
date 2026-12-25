package splats

// A Zstandard frame decoder (RFC 8878) for SPZ version 4, whose attribute streams are zstd frames. Odin's core has none. It decodes ONE frame
// straight into a buffer that is the size of the frame's content, so the bytes already written are the window (no history buffer) and the library
// allocates nothing: the caller gives the output and a `ZstdScratch` (the tables of one frame, 140 KB, made once and reused).
//
// The content size and the checksum (xxHash64, `XxHash64`) of the frame are checked when it has them: a damaged frame that still decodes is refused.
//
// Done: raw, RLE and compressed blocks, Huffman literals (one stream and four, the weights as FSE or as nibbles, treeless blocks), sequences with
// predefined, RLE, FSE and repeated tables, repeat offsets, skippable frames in front of the data frame. Limits: no dictionaries (a frame with a
// dictionary id is refused), one frame only (the bytes after it are ignored: SPZ appends its
// extension frames there), and the content has to fit `dst` exactly as a stream of known size does.

import "base:intrinsics"
import "core:math/bits"
import "core:mem"

ZSTD_MAGIC :: 0xFD2FB528
ZSTD_BLOCK_MAX :: 128 * 1024
ZSTD_HUFFMAN_BITS :: 11

@(private = "file")
ZSTD_LL_MAX :: 35
@(private = "file")
ZSTD_ML_MAX :: 52
@(private = "file")
ZSTD_OF_MAX :: 31

ZstdEntry :: struct {
    baseline: u16,
    symbol:   u8,
    nbits:    u8,
}

// A finite state entropy decoding table (accuracy log at most 9).
ZstdFse :: struct {
    entries: [512]ZstdEntry,
    log:     int,
    valid:   bool,
}

// A Huffman decoding table indexed by the next `max_bits` bits of the stream.
ZstdHuffman :: struct {
    symbol:   [1 << ZSTD_HUFFMAN_BITS]u8,
    nbits:    [1 << ZSTD_HUFFMAN_BITS]u8,
    max_bits: int, // 0: no table yet
}

// What the blocks of one frame carry over to the next (the literals buffer, the last Huffman and sequence tables). Make it once, it is about 140 KB.
ZstdScratch :: struct {
    literals: [ZSTD_BLOCK_MAX]u8,
    huffman:  ZstdHuffman,
    lengths:  ZstdFse,
    offsets:  ZstdFse,
    matches:  ZstdFse,
}

@(private = "file")
LL_BITS := [ZSTD_LL_MAX + 1]u8{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 3, 3, 4, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16}
@(private = "file")
ML_BITS := [ZSTD_ML_MAX + 1]u8{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16}

@(private = "file")
LL_DEFAULT := [ZSTD_LL_MAX + 1]i16{4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1, -1, -1, -1, -1}
@(private = "file")
ML_DEFAULT := [ZSTD_ML_MAX + 1]i16{1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1, -1, -1}
@(private = "file")
OF_DEFAULT := [29]i16{1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1}

@(private = "file")
zstdHighBit :: #force_inline proc(x: u32) -> int {
    return 31 - int(intrinsics.count_leading_zeros(x))
}

// n (at most 32) bits at the bit position `bit` of little endian bytes, lowest first; bits past the end read as 0.
@(private = "file")
zstdForward :: proc(data: []u8, bit: int, n: int) -> int {
    if n == 0 { return 0 }
    first: int = bit >> 3
    word: u64
    if first + 8 <= len(data) {
        word = (^u64)(raw_data(data)[first:])^ // little endian host (x86 and ARM)
    } else {
        for k in 0 ..< 8 {
            if first + k < len(data) { word |= u64(data[first + k]) << uint(8 * k) }
        }
    }
    return int((word >> uint(bit & 7)) & (u64(1) << uint(n) - 1))
}

// A stream that is read from its end: the last byte holds a marker bit above the data, the data bits are read from the top down. `pos` is the
// number of data bits left; it goes below 0 when the stream is read past its start (the caller tells a valid end from that).
@(private = "file")
ZstdBackward :: struct {
    data: []u8,
    pos:  int,
}

@(private = "file")
zstdBackwardInit :: proc(data: []u8) -> (r: ZstdBackward, ok: bool) {
    if len(data) == 0 || data[len(data) - 1] == 0 { return }
    r.data = data
    r.pos = 8 * (len(data) - 1) + zstdHighBit(u32(data[len(data) - 1]))
    return r, true
}

// The next n (at most 32) bits without taking them; the first bit of the stream is the high bit of the answer.
@(private = "file")
zstdPeek :: #force_inline proc(r: ^ZstdBackward, n: int) -> u64 {
    if n == 0 { return 0 }
    low: int = r.pos - n
    if low >= 0 { return u64(zstdForward(r.data, low, n)) }
    available: int = n + low // the bits that are left above the start
    value: u64 = 0
    if available > 0 { value = u64(zstdForward(r.data, 0, available)) }
    return value << uint(-low)
}

@(private = "file")
zstdTake :: #force_inline proc(r: ^ZstdBackward, n: int) -> u64 {
    value: u64 = zstdPeek(r, n)
    r.pos -= n
    return value
}

// Reads a table description (the normalized counts, RFC 8878 4.1.1) from the start of `src`; `counts` gets one value a symbol (-1 is a symbol of
// less than one share). Returns the accuracy log, the number of symbols and the bytes used.
@(private = "file")
zstdReadCounts :: proc(src: []u8, counts: ^[256]i16, max_symbol, max_log: int) -> (log, symbols, used: int, ok: bool) {
    bit: int = 0
    log = zstdForward(src, 0, 4) + 5
    bit = 4
    if log > max_log { return }
    remaining: int = (1 << uint(log)) + 1
    threshold: int = 1 << uint(log)
    bits: int = log + 1
    symbol: int = 0
    for remaining > 1 && symbol <= max_symbol {
        if bit > 8 * len(src) { return }
        limit: int = 2 * threshold - 1 - remaining
        count: int = zstdForward(src, bit, bits - 1)
        if count < limit {
            bit += bits - 1
        } else {
            count = zstdForward(src, bit, bits) & (2 * threshold - 1)
            if count >= threshold { count -= limit }
            bit += bits
        }
        count -= 1 // the stored value is one more than the share, so that -1 fits
        remaining -= count if count >= 0 else -count
        counts[symbol] = i16(count)
        symbol += 1
        if count == 0 {
            // repeat flags: runs of symbols with no share, 2 bits each, a 3 asks for another flag
            for {
                run: int = zstdForward(src, bit, 2)
                bit += 2
                if symbol + run > max_symbol + 1 { return }
                for _ in 0 ..< run {
                    counts[symbol] = 0
                    symbol += 1
                }
                if run != 3 { break }
            }
        }
        for remaining < threshold {
            bits -= 1
            threshold >>= 1
        }
    }
    if remaining != 1 { return }
    used = (bit + 7) / 8
    return log, symbol, used, used <= len(src)
}

// The decoding table of normalized counts (RFC 8878 4.1.1, the same state spreading as the encoder).
@(private = "file")
zstdBuildFse :: proc(table: ^ZstdFse, counts: []i16, symbols, log: int) -> bool {
    size: int = 1 << uint(log)
    next: [256]u16
    high: int = size - 1
    for s in 0 ..< symbols {
        if counts[s] == -1 {
            table.entries[high].symbol = u8(s)
            high -= 1
            next[s] = 1
        } else {
            next[s] = u16(counts[s])
        }
    }
    step: int = (size >> 1) + (size >> 3) + 3
    mask: int = size - 1
    position: int = 0
    for s in 0 ..< symbols {
        for _ in 0 ..< max(int(counts[s]), 0) {
            table.entries[position].symbol = u8(s)
            position = (position + step) & mask
            for position > high { position = (position + step) & mask }
        }
    }
    if position != 0 { return false }
    for i in 0 ..< size {
        symbol: int = int(table.entries[i].symbol)
        state: int = int(next[symbol])
        next[symbol] += 1
        nbits: int = log - zstdHighBit(u32(state))
        table.entries[i].nbits = u8(nbits)
        table.entries[i].baseline = u16((state << uint(nbits)) - size)
    }
    table.log = log
    table.valid = true
    return true
}

// Sets up one of the three sequence tables from its mode (0 predefined, 1 one symbol, 2 described here, 3 as the block before); returns the bytes used.
@(private = "file")
zstdSequenceTable :: proc(table: ^ZstdFse, mode: int, src: []u8, defaults: []i16, default_log, max_symbol, max_log: int) -> (used: int, ok: bool) {
    counts: [256]i16
    switch mode {
    case 0:
        return 0, zstdBuildFse(table, defaults, len(defaults), default_log)
    case 1:
        if len(src) < 1 || int(src[0]) > max_symbol { return }
        table.entries[0] = {baseline = 0, symbol = src[0], nbits = 0}
        table.log = 0
        table.valid = true
        return 1, true
    case 2:
        log, symbols, bytes := zstdReadCounts(src, &counts, max_symbol, max_log) or_return
        return bytes, zstdBuildFse(table, counts[:], symbols, log)
    }
    return 0, table.valid
}

// The Huffman table of a literals section (RFC 8878 4.2.1): the weights, then the codes. Returns the bytes of the description.
@(private = "file")
zstdReadHuffman :: proc(h: ^ZstdHuffman, src: []u8) -> (used: int, ok: bool) {
    if len(src) == 0 { return }
    weights: [256]u8
    count: int
    header: int = int(src[0])
    if header >= 128 {
        count = header - 127
        bytes: int = (count + 1) / 2
        if 1 + bytes > len(src) { return }
        for i in 0 ..< count {
            packed: u8 = src[1 + i / 2]
            weights[i] = packed >> 4 if i % 2 == 0 else packed & 15
        }
        used = 1 + bytes
    } else {
        if header == 0 || 1 + header > len(src) { return }
        description: []u8 = src[1:][:header]
        counts: [256]i16
        log, symbols, bytes := zstdReadCounts(description, &counts, 255, 6) or_return
        table: ZstdFse
        zstdBuildFse(&table, counts[:], symbols, log) or_return
        r := zstdBackwardInit(description[bytes:]) or_return
        state1: int = int(zstdTake(&r, log))
        state2: int = int(zstdTake(&r, log))
        // two states take the symbols turn by turn; the stream is over when an update read past its start
        for {
            if count + 2 > 255 { return }
            e1: ZstdEntry = table.entries[state1]
            weights[count] = e1.symbol
            count += 1
            state1 = int(e1.baseline) + int(zstdTake(&r, int(e1.nbits)))
            if r.pos < 0 {
                weights[count] = table.entries[state2].symbol
                count += 1
                break
            }
            e2: ZstdEntry = table.entries[state2]
            weights[count] = e2.symbol
            count += 1
            state2 = int(e2.baseline) + int(zstdTake(&r, int(e2.nbits)))
            if r.pos < 0 {
                weights[count] = table.entries[state1].symbol
                count += 1
                break
            }
        }
        used = 1 + header
    }
    if count < 1 || count > 255 { return }
    // the last weight is the one that brings the sum of the shares up to a power of two
    total: int = 0
    for i in 0 ..< count {
        if weights[i] > ZSTD_HUFFMAN_BITS { return 0, false }
        if weights[i] > 0 { total += 1 << (weights[i] - 1) }
    }
    if total == 0 { return }
    max_bits: int = zstdHighBit(u32(total)) + 1
    if max_bits > ZSTD_HUFFMAN_BITS { return 0, false }
    left: int = (1 << uint(max_bits)) - total
    if left == 0 || left & (left - 1) != 0 { return }
    weights[count] = u8(zstdHighBit(u32(left)) + 1)
    count += 1
    // codes: the lowest weights (longest codes) first, symbols in order inside a weight
    position: int = 0
    for weight in 1 ..= max_bits {
        for s in 0 ..< count {
            if int(weights[s]) != weight { continue }
            span: int = 1 << uint(weight - 1)
            for k in 0 ..< span {
                h.symbol[position + k] = u8(s)
                h.nbits[position + k] = u8(max_bits + 1 - weight)
            }
            position += span
        }
    }
    if position != 1 << uint(max_bits) { return 0, false }
    h.max_bits = max_bits
    return used, true
}

@(private = "file")
zstdHuffmanStream :: proc(h: ^ZstdHuffman, data: []u8, out: []u8) -> bool {
    r, ok := zstdBackwardInit(data)
    if !ok { return false }
    for i in 0 ..< len(out) {
        index: int = int(zstdPeek(&r, h.max_bits))
        out[i] = h.symbol[index]
        r.pos -= int(h.nbits[index])
    }
    return r.pos == 0
}

// The literals section of a compressed block (RFC 8878 3.1.1.3.1). Returns the literals (a piece of the block or of the scratch) and the bytes used.
@(private = "file")
zstdLiterals :: proc(s: ^ZstdScratch, block: []u8) -> (literals: []u8, used: int, ok: bool) {
    if len(block) < 1 { return }
    kind: int = int(block[0]) & 3
    format: int = (int(block[0]) >> 2) & 3
    if kind < 2 {
        size, header: int
        switch format {
        case 0, 2:
            size, header = int(block[0]) >> 3, 1
        case 1:
            if len(block) < 2 { return }
            size, header = (int(block[0]) >> 4) | int(block[1]) << 4, 2
        case 3:
            if len(block) < 3 { return }
            size, header = (int(block[0]) >> 4) | int(block[1]) << 4 | int(block[2]) << 12, 3
        }
        if size > ZSTD_BLOCK_MAX { return }
        if kind == 0 {
            if header + size > len(block) { return }
            return block[header:][:size], header + size, true
        }
        if header + 1 > len(block) { return }
        mem.set(raw_data(s.literals[:]), block[header], size)
        return s.literals[:size], header + 1, true
    }
    header, bits: int
    streams: int = 4
    switch format {
    case 0:
        header, bits, streams = 3, 10, 1
    case 1:
        header, bits = 3, 10
    case 2:
        header, bits = 4, 14
    case 3:
        header, bits = 5, 18
    }
    if len(block) < header { return }
    word: u64
    for k in 0 ..< header { word |= u64(block[k]) << uint(8 * k) }
    regenerated: int = int(word >> 4) & (1 << uint(bits) - 1)
    compressed: int = int(word >> uint(4 + bits)) & (1 << uint(bits) - 1)
    if regenerated > ZSTD_BLOCK_MAX || header + compressed > len(block) { return }
    region: []u8 = block[header:][:compressed]
    if kind == 2 {
        tree := zstdReadHuffman(&s.huffman, region) or_return
        region = region[tree:]
    } else if s.huffman.max_bits == 0 {
        return // a block that reuses a table nobody sent
    }
    out: []u8 = s.literals[:regenerated]
    if streams == 1 {
        zstdHuffmanStream(&s.huffman, region, out) or_return
    } else {
        if len(region) < 6 { return }
        size1: int = int(region[0]) | int(region[1]) << 8
        size2: int = int(region[2]) | int(region[3]) << 8
        size3: int = int(region[4]) | int(region[5]) << 8
        size4: int = len(region) - 6 - size1 - size2 - size3
        if size4 < 1 { return }
        part: int = (regenerated + 3) / 4
        if part * 3 > regenerated { return }
        data: []u8 = region[6:]
        zstdHuffmanStream(&s.huffman, data[:size1], out[:part]) or_return
        data = data[size1:]
        zstdHuffmanStream(&s.huffman, data[:size2], out[part:][:part]) or_return
        data = data[size2:]
        zstdHuffmanStream(&s.huffman, data[:size3], out[2 * part:][:part]) or_return
        data = data[size3:]
        zstdHuffmanStream(&s.huffman, data[:size4], out[3 * part:]) or_return
    }
    return out, header + compressed, true
}

// The sequences of a compressed block and the copying they ask for (RFC 8878 3.1.1.3.2). `position` is how much of `dst` is written; returns the new one.
@(private = "file")
zstdSequences :: proc(s: ^ZstdScratch, block: []u8, literals: []u8, dst: []u8, start: int, repeats: ^[3]int) -> (position: int, ok: bool) {
    position = start
    if len(block) < 1 { return }
    count: int = int(block[0])
    header: int = 1
    if count >= 255 {
        if len(block) < 3 { return }
        count, header = int(block[1]) + int(block[2]) << 8 + 0x7f00, 3
    } else if count >= 128 {
        if len(block) < 2 { return }
        count, header = (count - 128) << 8 + int(block[1]), 2
    }
    rest: []u8 = block[header:]
    used: int = 0
    if count > 0 {
        if len(rest) < 1 { return }
        modes: int = int(rest[0])
        if modes & 3 != 0 { return }
        rest = rest[1:]
        bytes: int
        bytes = zstdSequenceTable(&s.lengths, modes >> 6, rest, LL_DEFAULT[:], 6, ZSTD_LL_MAX, 9) or_return
        rest = rest[bytes:]
        bytes = zstdSequenceTable(&s.offsets, (modes >> 4) & 3, rest, OF_DEFAULT[:], 5, ZSTD_OF_MAX, 8) or_return
        rest = rest[bytes:]
        bytes = zstdSequenceTable(&s.matches, (modes >> 2) & 3, rest, ML_DEFAULT[:], 6, ZSTD_ML_MAX, 9) or_return
        rest = rest[bytes:]
        r := zstdBackwardInit(rest) or_return
        state_length: int = int(zstdTake(&r, s.lengths.log))
        state_offset: int = int(zstdTake(&r, s.offsets.log))
        state_match: int = int(zstdTake(&r, s.matches.log))
        for i in 0 ..< count {
            entry_length: ZstdEntry = s.lengths.entries[state_length]
            entry_offset: ZstdEntry = s.offsets.entries[state_offset]
            entry_match: ZstdEntry = s.matches.entries[state_match]
            code_offset: int = int(entry_offset.symbol)
            if code_offset > ZSTD_OF_MAX || int(entry_length.symbol) > ZSTD_LL_MAX || int(entry_match.symbol) > ZSTD_ML_MAX { return }
            value: int = (1 << uint(code_offset)) + int(zstdTake(&r, code_offset))
            match: int = zstdMatchBase(int(entry_match.symbol)) + int(zstdTake(&r, int(ML_BITS[entry_match.symbol])))
            lit: int = zstdLiteralBase(int(entry_length.symbol)) + int(zstdTake(&r, int(LL_BITS[entry_length.symbol])))
            if i != count - 1 {
                state_length = int(entry_length.baseline) + int(zstdTake(&r, int(entry_length.nbits)))
                state_match = int(entry_match.baseline) + int(zstdTake(&r, int(entry_match.nbits)))
                state_offset = int(entry_offset.baseline) + int(zstdTake(&r, int(entry_offset.nbits)))
            }
            offset: int
            if value > 3 {
                offset = value - 3
                repeats^ = {offset, repeats[0], repeats[1]}
            } else {
                // 1 to 3 name a recent offset; with no literals in front they are shifted by one
                index: int = value - 1 + (1 if lit == 0 else 0)
                offset = repeats[index] if index < 3 else repeats[0] - 1
                if offset < 1 { return }
                switch index {
                case 1:
                    repeats^ = {offset, repeats[0], repeats[2]}
                case 2, 3:
                    repeats^ = {offset, repeats[0], repeats[1]}
                }
            }
            if lit > len(literals) - used || lit > len(dst) - position { return }
            copy(dst[position:][:lit], literals[used:][:lit])
            position += lit
            used += lit
            if offset > position || match > len(dst) - position { return }
            if offset >= match {
                copy(dst[position:][:match], dst[position - offset:][:match])
            } else {
                for k in 0 ..< match { dst[position + k] = dst[position + k - offset] } // the copy overlaps itself: a run
            }
            position += match
        }
        if r.pos != 0 { return }
    }
    left: int = len(literals) - used
    if left > len(dst) - position { return }
    copy(dst[position:][:left], literals[used:][:left])
    return position + left, true
}

@(private = "file")
zstdLiteralBase :: proc(code: int) -> int {
    if code < 16 { return code }
    base: int = 16
    for c in 16 ..< code { base += 1 << LL_BITS[c] }
    return base
}

@(private = "file")
zstdMatchBase :: proc(code: int) -> int {
    base: int = 3
    for c in 0 ..< code { base += 1 << ML_BITS[c] }
    return base
}

// Decodes the first data frame of `src` (skippable frames in front are passed) into `dst`; answers the bytes written. A frame whose content is
// longer than `dst` is not ok. Bytes after the frame are not looked at.
ZstdDecode :: proc(src: []u8, dst: []u8, scratch: ^ZstdScratch) -> (written: int, ok: bool) {
    at: int = 0
    for at + 8 <= len(src) {
        magic: u32 = u32(src[at]) | u32(src[at + 1]) << 8 | u32(src[at + 2]) << 16 | u32(src[at + 3]) << 24
        if magic & 0xfffffff0 != 0x184d2a50 { break }
        size: int = int(src[at + 4]) | int(src[at + 5]) << 8 | int(src[at + 6]) << 16 | int(src[at + 7]) << 24
        at += 8 + size
    }
    if at + 6 > len(src) { return }
    magic: u32 = u32(src[at]) | u32(src[at + 1]) << 8 | u32(src[at + 2]) << 16 | u32(src[at + 3]) << 24
    if magic != ZSTD_MAGIC { return }
    descriptor: int = int(src[at + 4])
    at += 5
    single: bool = descriptor & 0x20 != 0
    if descriptor & 0x08 != 0 || descriptor & 3 != 0 { return } // a reserved bit, or a dictionary
    content_bytes: int = [4]int{1 if single else 0, 2, 4, 8}[descriptor >> 6]
    at += 0 if single else 1 // the window descriptor
    if at + content_bytes > len(src) { return }
    content_size: u64
    for k in 0 ..< content_bytes { content_size |= u64(src[at + k]) << uint(8 * k) }
    if content_bytes == 2 { content_size += 256 }
    at += content_bytes
    scratch.huffman.max_bits = 0
    scratch.lengths.valid, scratch.offsets.valid, scratch.matches.valid = false, false, false
    repeats: [3]int = {1, 4, 8}
    for {
        if at + 3 > len(src) { return }
        header: int = int(src[at]) | int(src[at + 1]) << 8 | int(src[at + 2]) << 16
        at += 3
        last: bool = header & 1 != 0
        kind: int = (header >> 1) & 3
        size: int = header >> 3
        if size > ZSTD_BLOCK_MAX { return }
        switch kind {
        case 0:
            if at + size > len(src) || size > len(dst) - written { return }
            copy(dst[written:][:size], src[at:][:size])
            written += size
            at += size
        case 1:
            if at + 1 > len(src) || size > len(dst) - written { return }
            mem.set(raw_data(dst[written:]), src[at], size)
            written += size
            at += 1
        case 2:
            if at + size > len(src) { return }
            block: []u8 = src[at:][:size]
            literals, used := zstdLiterals(scratch, block) or_return
            before: int = written
            written = zstdSequences(scratch, block[used:], literals, dst, written, &repeats) or_return
            if written - before > ZSTD_BLOCK_MAX { return 0, false }
            at += size
        case:
            return
        }
        if last { break }
    }
    if content_bytes > 0 && content_size != u64(written) { return 0, false } // the size the frame announces
    if descriptor & 4 != 0 {
        if at + 4 > len(src) { return 0, false }
        stored: u32 = u32(src[at]) | u32(src[at + 1]) << 8 | u32(src[at + 2]) << 16 | u32(src[at + 3]) << 24
        if stored != u32(XxHash64(dst[:written])) { return 0, false }
    }
    return written, true
}

@(private = "file")
XXH_PRIME_1 :: 0x9E3779B185EBCA87
@(private = "file")
XXH_PRIME_2 :: 0xC2B2AE3D27D4EB4F
@(private = "file")
XXH_PRIME_3 :: 0x165667B19E3779F9
@(private = "file")
XXH_PRIME_4 :: 0x85EBCA77C2B2AE63
@(private = "file")
XXH_PRIME_5 :: 0x27D4EB2F165667C5

@(private = "file")
xxhRound :: #force_inline proc(accumulator, input: u64) -> u64 {
    return bits.rotate_left64(accumulator + input * XXH_PRIME_2, 31) * XXH_PRIME_1
}

@(private = "file")
xxhMerge :: #force_inline proc(hash, value: u64) -> u64 {
    return (hash ~ xxhRound(0, value)) * XXH_PRIME_1 + XXH_PRIME_4
}

@(private = "file")
xxhRead64 :: #force_inline proc(data: []u8, at: int) -> u64 {
    return (^u64)(raw_data(data[at:]))^ // little endian host (x86 and ARM)
}

// xxHash64 with seed 0: the checksum of a zstd frame is the low 32 bits of it over the whole content.
XxHash64 :: proc(data: []u8) -> u64 {
    at: int = 0
    hash: u64
    if len(data) >= 32 {
        // sums that wrap are made from variables: a constant of more than 64 bits is an error
        prime_1: u64 = XXH_PRIME_1
        prime_2: u64 = XXH_PRIME_2
        v1: u64 = prime_1 + prime_2
        v2: u64 = prime_2
        v3: u64 = 0
        v4: u64 = 0 - prime_1
        for at + 32 <= len(data) {
            v1 = xxhRound(v1, xxhRead64(data, at))
            v2 = xxhRound(v2, xxhRead64(data, at + 8))
            v3 = xxhRound(v3, xxhRead64(data, at + 16))
            v4 = xxhRound(v4, xxhRead64(data, at + 24))
            at += 32
        }
        hash = bits.rotate_left64(v1, 1) + bits.rotate_left64(v2, 7) + bits.rotate_left64(v3, 12) + bits.rotate_left64(v4, 18)
        hash = xxhMerge(hash, v1)
        hash = xxhMerge(hash, v2)
        hash = xxhMerge(hash, v3)
        hash = xxhMerge(hash, v4)
    } else {
        hash = XXH_PRIME_5
    }
    hash += u64(len(data))
    for at + 8 <= len(data) {
        hash = bits.rotate_left64(hash ~ xxhRound(0, xxhRead64(data, at)), 27) * XXH_PRIME_1 + XXH_PRIME_4
        at += 8
    }
    if at + 4 <= len(data) {
        word: u64 = u64(data[at]) | u64(data[at + 1]) << 8 | u64(data[at + 2]) << 16 | u64(data[at + 3]) << 24
        hash = bits.rotate_left64(hash ~ word * XXH_PRIME_1, 23) * XXH_PRIME_2 + XXH_PRIME_3
        at += 4
    }
    for at < len(data) {
        hash = bits.rotate_left64(hash ~ u64(data[at]) * XXH_PRIME_5, 11) * XXH_PRIME_1
        at += 1
    }
    hash = (hash ~ (hash >> 33)) * XXH_PRIME_2
    hash = (hash ~ (hash >> 29)) * XXH_PRIME_3
    return hash ~ (hash >> 32)
}
