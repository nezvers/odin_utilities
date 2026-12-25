package splats

import "core:mem"

// A Zstandard frame ENCODER. Every block is the smallest of: raw, RLE, Huffman coded literals with no sequences, and Huffman (or raw, or RLE)
// literals with the sequences of a match finder (`zstd_sequences.odin`: hash chains inside the block, repeat offsets, the predefined FSE tables).
// Any zstd reader takes the frames; `ZstdDecode` is the check, and libzstd (Python 3.14) decodes them too.
//
// Memory: the caller gives the output (`ZstdEncodeBound` is its size in the worst case: stored blocks) and a `ZstdEncoder` (about 2 MB of scratch:
// two blocks, the literals, the sequences and the match finder tables). Nothing allocates.
//
// What is in it: Huffman codes of at most 11 bits (a skewed histogram is flattened until the tree is that deep: slightly longer codes than the
// optimum, always a complete code), the weights of the table written as 4 bit nibbles (128 symbols or fewer) or FSE coded (two states, accuracy 6),
// one stream or four. What is not: tables of the sequences of its own (only the predefined ones), matches that reach into an earlier block, tables
// shared between blocks (every block sends its own), dictionaries.

ZSTD_ENCODER_BLOCK :: ZSTD_BLOCK_MAX + 1024

ZstdEncoder :: struct {
    block:     [ZSTD_ENCODER_BLOCK]u8, // a compressed block before it is known to be smaller than the raw one: literals only
    alt:       [ZSTD_ENCODER_BLOCK]u8, // the same with sequences, so the smaller of the two can be taken
    literals:  [ZSTD_BLOCK_MAX]u8, // what the matches leave
    sequences: [ZSTD_SEQUENCES_MAX]ZstdSequence,
    head:      [1 << ZSTD_HASH_BITS]u32, // match finder: last position + 1 of each hash of 3 bytes
    head_saved: [1 << ZSTD_HASH_BITS]u32,
    chain:     [ZSTD_WINDOW]u32, // the position + 1 before a position with the same hash, a ring of the window
    lengths:   ZstdFse, // the predefined tables of the sequences, built on first use
    offsets:   ZstdFse,
    matches:   ZstdFse,
    work:      [3]ZstdFse, // the tables a block describes itself: length, offset, match
    lookup:    [3]ZstdLookup,
    prev:      [3]ZstdFse, // the tables of the last block with sequences that was written, for mode 3 (the same as before)
    next:      [3]ZstdFse, // those of the block being tried
    prev_counts: [3][ZSTD_ML_MAX + 1]i16,
    next_counts: [3][ZSTD_ML_MAX + 1]i16,
    prev_ok:   bool,
    best:      bool, // set by the caller: an optimal parse (`zstd_optimal.odin`), slower again and smaller
    price:     [ZSTD_BLOCK_MAX + 1]f32, // the optimal parse: bits to reach each position,
    run:       [ZSTD_BLOCK_MAX + 1]u32, // the literals in a row that end there on that path,
    back:      [ZSTD_BLOCK_MAX + 1]ZstdStep, // and how it was reached
    rep_path:  [ZSTD_BLOCK_MAX + 1][3]u32, // the repeat offsets after the best path to each position
    lit_price: [256]f32,
    ll_price:  [ZSTD_BLOCK_MAX + 2]f32,
    ml_price:  [ZSTD_BLOCK_MAX + 2]f32,
    of_price:  [ZSTD_OF_MAX + 1]f32,
    fast:      bool, // set by the caller: a shallow chain search and no lazy matching, about twice as fast and a few percent bigger
    ll_base:   [ZSTD_LL_MAX + 1]u32,
    ml_base:   [ZSTD_ML_MAX + 1]u32,
    ready:     bool,
}

// The size of a frame of `content` bytes at most: stored blocks.
ZstdEncodeBound :: proc(content: int) -> int {
    blocks: int = max(1, (content + ZSTD_BLOCK_MAX - 1) / ZSTD_BLOCK_MAX)
    return 10 + blocks * 3 + content + 4
}

// Bits that are packed lowest first into bytes: the order a forward reader (the table description) and, read from the end, a backward stream have.
@(private)
ZstdBitWriter :: struct {
    data:     []u8,
    at:       int,
    pending:  u64,
    count:    int,
    overflow: bool,
}

@(private)
zstdPut :: proc(w: ^ZstdBitWriter, value: u64, n: int) {
    w.pending |= value << uint(w.count)
    w.count += n
    for w.count >= 8 {
        if w.at >= len(w.data) {
            w.overflow = true
            return
        }
        w.data[w.at] = u8(w.pending)
        w.at += 1
        w.pending >>= 8
        w.count -= 8
    }
}

// The last partial byte of a forward description.
@(private)
zstdFlush :: proc(w: ^ZstdBitWriter) -> int {
    if w.count > 0 {
        if w.at >= len(w.data) {
            w.overflow = true
            return 0
        }
        w.data[w.at] = u8(w.pending)
        w.at += 1
        w.pending, w.count = 0, 0
    }
    return w.at
}

// A backward stream ends with a marker bit above its data.
@(private)
zstdCloseBackward :: proc(w: ^ZstdBitWriter) -> int {
    zstdPut(w, 1, 1)
    return zstdFlush(w)
}

// Code lengths (1 to 11 bits) of a complete prefix code for the bytes that occur; false for fewer than 2 different bytes.
@(private = "file")
zstdHuffmanLengths :: proc(freq: ^[256]u32, length: ^[256]u8) -> (max_length: int, ok: bool) {
    symbols: [256]u8
    n: int = 0
    for s in 0 ..< 256 {
        length[s] = 0
        if freq[s] > 0 {
            symbols[n] = u8(s)
            n += 1
        }
    }
    if n < 2 { return }
    weight: [256]u64
    for i in 0 ..< n { weight[i] = u64(freq[symbols[i]]) }
    for {
        order: [256]u8 // the symbols by weight, lightest first
        for i in 0 ..< n {
            j: int = i
            for j > 0 && weight[order[j - 1]] > weight[i] {
                order[j] = order[j - 1]
                j -= 1
            }
            order[j] = u8(i)
        }
        node: [512]u64
        parent: [512]u16
        for k in 0 ..< n { node[k] = weight[order[k]] }
        leaf: int = 0 // next leaf, next unused inner node, next inner node to make
        inner: int = n
        made: int = n
        for made < 2 * n - 1 {
            pair: [2]int
            for p in 0 ..< 2 {
                if leaf < n && (inner >= made || node[leaf] <= node[inner]) {
                    pair[p] = leaf
                    leaf += 1
                } else {
                    pair[p] = inner
                    inner += 1
                }
            }
            node[made] = node[pair[0]] + node[pair[1]]
            parent[pair[0]], parent[pair[1]] = u16(made), u16(made)
            made += 1
        }
        depth: [512]u8
        for k := 2 * n - 3; k >= 0; k -= 1 { depth[k] = depth[parent[k]] + 1 }
        max_length = 0
        for k in 0 ..< n {
            length[symbols[order[k]]] = depth[k]
            max_length = max(max_length, int(depth[k]))
        }
        if max_length <= ZSTD_HUFFMAN_BITS { return max_length, true }
        for i in 0 ..< n { weight[i] = 1 + weight[i] / 2 } // flatten, so the tree gets shallower
    }
}

// The description of a table of normalized counts (the inverse of `zstdReadCounts`): `counts[0 ..< symbols]` are not negative and add up to 1 << log.
@(private)
zstdWriteCounts :: proc(out: []u8, counts: []i16, symbols, log: int) -> (n: int, ok: bool) {
    w: ZstdBitWriter = {data = out}
    zstdPut(&w, u64(log - 5), 4)
    remaining: int = (1 << uint(log)) + 1
    threshold: int = 1 << uint(log)
    bits_now: int = log + 1
    s: int = 0
    for s < symbols && remaining > 1 {
        count: int = int(counts[s])
        limit: int = 2 * threshold - 1 - remaining
        remaining -= count
        stored: int = count + 1
        if stored >= threshold { stored += limit }
        zstdPut(&w, u64(stored), bits_now - (1 if stored < limit else 0))
        s += 1
        if count == 0 {
            // the symbols with no share that follow are counted in 2 bit flags, a 3 means "three more and another flag"
            run: int = 0
            for s + run < symbols && counts[s + run] == 0 { run += 1 }
            for run >= 3 {
                zstdPut(&w, 3, 2)
                run -= 3
                s += 3
            }
            zstdPut(&w, u64(run), 2)
            s += run
        }
        for remaining < threshold {
            bits_now -= 1
            threshold >>= 1
        }
    }
    if remaining != 1 || s != symbols { return }
    n = zstdFlush(&w)
    return n, !w.overflow
}

// The weights of the Huffman table as an FSE stream (RFC 8878 4.2.1.1): accuracy 6, two states that take the symbols turn by turn. Writes the
// description and the backward stream; false when they do not fit in 127 bytes or there is only one different weight.
@(private = "file")
zstdEncodeWeights :: proc(out: []u8, weights: []u8) -> (n: int, ok: bool) {
    N :: 6
    count: int = len(weights)
    if count < 2 { return }
    histogram: [16]int
    top: int = 0
    for w in weights {
        histogram[w] += 1
        top = max(top, int(w))
    }
    kinds: int = 0
    for h in histogram { if h > 0 { kinds += 1 } }
    if kinds < 2 { return }
    // normalize to 64: every weight that occurs keeps at least 1
    counts: [16]i16
    sum: int = 0
    for s in 0 ..< 16 {
        if histogram[s] > 0 {
            counts[s] = i16(max(1, (histogram[s] * 64 + count / 2) / count))
            sum += int(counts[s])
        }
    }
    for sum != 64 {
        best: int = 0
        for s in 1 ..< 16 { if counts[s] > counts[best] { best = s } }
        if sum > 64 {
            if counts[best] <= 1 { return }
            counts[best] -= 1
            sum -= 1
        } else {
            counts[best] += 1
            sum += 1
        }
    }
    table: ZstdFse
    zstdBuildFse(&table, counts[:], top + 1, N) or_return
    described := zstdWriteCounts(out, counts[:], top + 1, N) or_return
    // the stream is made from the end: the last two symbols are the first states, and the state that the second to last starts in must read at least
    // one bit, or the reader would not see that the stream is over
    size: int = 1 << N
    state: [2]int
    w: ZstdBitWriter = {data = out[described:]}
    for k := count - 1; k >= 0; k -= 1 {
        symbol: u8 = weights[k]
        lane: int = k & 1
        found: int = -1
        for x in 0 ..< size {
            entry: ZstdEntry = table.entries[x]
            if entry.symbol != symbol { continue }
            if k >= count - 2 {
                if k == count - 1 || entry.nbits > 0 {
                    found = x
                    break
                }
            } else if int(entry.baseline) <= state[lane] && state[lane] < int(entry.baseline) + (1 << entry.nbits) {
                zstdPut(&w, u64(state[lane] - int(entry.baseline)), int(entry.nbits))
                found = x
                break
            }
        }
        if found < 0 { return }
        state[lane] = found
    }
    zstdPut(&w, u64(state[1]), N)
    zstdPut(&w, u64(state[0]), N)
    stream: int = zstdCloseBackward(&w)
    if w.overflow || described + stream > 127 { return }
    return described + stream, true
}

// The Huffman tree description of a literals section: a header byte and the weights of the symbols below `last` (the weight of the last one is left
// out, the reader finds it). Returns its size.
@(private = "file")
zstdWriteHuffmanTable :: proc(out: []u8, length: ^[256]u8, max_length, last: int) -> (n: int, ok: bool) {
    weights: [256]u8
    total: int = 0
    for s in 0 ..< last {
        if length[s] > 0 {
            weights[s] = u8(max_length + 1 - int(length[s]))
            total += 1 << uint(weights[s] - 1)
        }
    }
    if total == 0 || zstdHighBit(u32(total)) + 1 != max_length { return } // the reader takes the longest code from the sum
    left: int = (1 << uint(max_length)) - total
    if left != 1 << uint(max_length - int(length[last])) { return }
    direct: int = 1 + (last + 1) / 2
    fse: [128]u8
    fse_size, fse_ok := zstdEncodeWeights(fse[:], weights[:last])
    if fse_ok && (last > 128 || fse_size + 1 < direct) {
        out[0] = u8(fse_size)
        copy(out[1:][:fse_size], fse[:fse_size])
        return 1 + fse_size, true
    }
    if last > 128 { return }
    out[0] = u8(127 + last)
    for i in 0 ..< (last + 1) / 2 {
        high: u8 = weights[2 * i]
        low: u8 = weights[2 * i + 1] if 2 * i + 1 < last else 0
        out[1 + i] = high << 4 | low
    }
    return direct, true
}

@(private = "file")
zstdHuffmanStreamEncode :: proc(out: []u8, symbols: []u8, code: ^[256]u16, length: ^[256]u8) -> (n: int, ok: bool) {
    w: ZstdBitWriter = {data = out}
    // the reader takes the first symbol first from the top of the stream, so the last symbol goes in first
    for i := len(symbols) - 1; i >= 0; i -= 1 { zstdPut(&w, u64(code[symbols[i]]), int(length[symbols[i]])) }
    n = zstdCloseBackward(&w)
    return n, !w.overflow
}

// A Huffman coded literals section for `literals` (at least 2 different bytes) into `out`; returns its size, not ok when it does not fit or no table can
// be written.
@(private)
zstdEncodeLiterals :: proc(out: []u8, literals: []u8) -> (n: int, ok: bool) {
    freq: [256]u32
    for b in literals { freq[b] += 1 }
    length: [256]u8
    max_length := zstdHuffmanLengths(&freq, &length) or_return
    last: int = 255
    for length[last] == 0 { last -= 1 }
    code: [256]u16
    position: int = 0
    for l := max_length; l >= 1; l -= 1 {
        for s in 0 ..< 256 {
            if int(length[s]) == l {
                code[s] = u16(position >> uint(max_length - l))
                position += 1 << uint(max_length - l)
            }
        }
    }
    if position != 1 << uint(max_length) { return }
    HEADER :: 5 // room for the longest header, moved back when it is shorter
    if len(out) < HEADER + 200 { return }
    table := zstdWriteHuffmanTable(out[HEADER:], &length, max_length, last) or_return
    at: int = HEADER + table
    regenerated: int = len(literals)
    streams: int = 1 if regenerated < 256 else 4
    if streams == 1 {
        size := zstdHuffmanStreamEncode(out[at:], literals, &code, &length) or_return
        at += size
    } else {
        part: int = (regenerated + 3) / 4
        jump: int = at // the sizes of the first three streams
        at += 6
        for k in 0 ..< 4 {
            piece: []u8 = literals[k * part:][:part] if k < 3 else literals[3 * part:]
            size := zstdHuffmanStreamEncode(out[at:], piece, &code, &length) or_return
            if k < 3 {
                if size > 65535 { return }
                out[jump + 2 * k], out[jump + 2 * k + 1] = u8(size), u8(size >> 8)
            }
            at += size
        }
    }
    compressed: int = at - HEADER
    // the size format: 0 is one stream with 10 bit sizes, 1 to 3 are four streams with 10, 14 and 18 bit sizes
    format, field_bits, header_bytes: int
    switch {
    case streams == 1:
        format, field_bits, header_bytes = 0, 10, 3
    case max(regenerated, compressed) < 1 << 10:
        format, field_bits, header_bytes = 1, 10, 3
    case max(regenerated, compressed) < 1 << 14:
        format, field_bits, header_bytes = 2, 14, 4
    case:
        format, field_bits, header_bytes = 3, 18, 5
    }
    if compressed >= 1 << uint(field_bits) || regenerated >= 1 << uint(field_bits) { return }
    word: u64 = 2 | u64(format) << 2 | u64(regenerated) << 4 | u64(compressed) << uint(4 + field_bits)
    copy(out[header_bytes:][:compressed], out[HEADER:][:compressed])
    for k in 0 ..< header_bytes { out[k] = u8(word >> uint(8 * k)) }
    return header_bytes + compressed, true
}

// Writes the frame of `src` into `out` (`ZstdEncodeBound(len(src))` bytes at least) and returns its size. With no `encoder` every block is stored.
ZstdEncodeFrame :: proc(out: []u8, src: []u8, encoder: ^ZstdEncoder) -> (n: int, ok: bool) {
    if len(out) < ZstdEncodeBound(len(src)) { return }
    size: u32 = u32(len(src))
    // descriptor 0x84: a 4 byte content size and a checksum; window descriptor 0x50: a window of 1 MiB (`ZSTD_WINDOW`: a match may reach back that far, into earlier blocks too)
    header: [10]u8 = {0x28, 0xb5, 0x2f, 0xfd, 0x84, 0x40, u8(size), u8(size >> 8), u8(size >> 16), u8(size >> 24)}
    copy(out, header[:])
    at: int = 10
    offset: int = 0
    if encoder != nil {
        encoder.prev_ok = false // a new frame has no tables to repeat
        mem.zero(raw_data(encoder.head[:]), size_of(encoder.head)) // nor positions to match
    }
    reps: [3]int = {1, 4, 8} // the repeat offsets a frame starts with; blocks without sequences leave them
    for {
        block_start: int = offset
        piece: []u8 = src[offset:][:min(ZSTD_BLOCK_MAX, len(src) - offset)]
        block_end: int = offset + len(piece)
        last: u32 = 1 if offset + len(piece) == len(src) else 0
        offset += len(piece)
        kind: u32 = 0
        body: []u8 = piece
        all_same: bool = encoder != nil && len(piece) > 1 // with no encoder every block is stored as it is
        for b in piece { if b != piece[0] { all_same = false; break } }
        if all_same {
            kind, body = 1, piece[:1] // one byte, repeated: the block size is the length of the run
        } else if encoder != nil && len(piece) >= 32 {
            best: int = len(piece)
            literals_size, literals_ok := zstdEncodeLiterals(encoder.block[:], piece)
            // after the literals: no sequences
            if literals_ok && literals_size + 1 < best {
                encoder.block[literals_size] = 0
                best = literals_size + 1
                kind, body = 2, encoder.block[:best]
            }
            next_reps: [3]int = reps
            sequences_size, sequences_ok := zstdSequenceBlock(encoder, src[:block_end], block_start, &next_reps, encoder.alt[:])
            if sequences_ok && sequences_size < best {
                kind, body = 2, encoder.alt[:sequences_size]
                reps = next_reps
                zstdCommitTables(encoder)
            }
        }
        block_size: int = len(piece) if kind == 1 else len(body)
        word: u32 = u32(block_size) << 3 | kind << 1 | last
        out[at], out[at + 1], out[at + 2] = u8(word), u8(word >> 8), u8(word >> 16)
        at += 3
        copy(out[at:][:len(body)], body)
        at += len(body)
        if last == 1 { break }
    }
    checksum: u32 = u32(XxHash64(src))
    out[at], out[at + 1], out[at + 2], out[at + 3] = u8(checksum), u8(checksum >> 8), u8(checksum >> 16), u8(checksum >> 24)
    return at + 4, true
}
