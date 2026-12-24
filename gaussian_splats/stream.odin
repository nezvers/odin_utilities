package splats

import "core:math"
import "core:slice"

// Streams a chunked cloud (chunkfile.odin) through a fixed pool of splat blocks. Only the prefixes that `ChunksSelect` asks for are in memory:
// a chunk's resident splats are a prefix of its importance order, held in blocks of STREAM_BLOCK splats taken from the pool; asking for a
// longer prefix reads the next range of the file into new blocks, and when the pool is full the least recently asked chunk that this frame
// does not need gives its blocks back. The library does no file work: `read` is the caller's (a file, a socket, a test's memory).
// Per frame the caller limits the bytes read (`budget`), so a big view change takes a few frames to fill instead of one long one: a chunk
// that is not fully there draws what it has.
//
// A packed file (StreamEnablePacked) is read through a scratch buffer and unpacked: the byte budget counts bytes of the file, so the same budget brings
// about four times as many splats.
//
// Limits: one reader, called synchronously (a thread or an async read belongs in the caller's `read`); eviction takes whole chunks; reading
// ahead (StreamPrefetch) uses free blocks only; the pool must hold at least the chunks one frame draws, else the farthest are drawn thinner.

STREAM_BLOCK :: 4096 // splats a block holds (256 KB)

// Reads `len(out)` bytes of the file at `offset`; false when it cannot.
StreamRead :: #type proc(user: rawptr, offset: u64, out: []u8) -> bool

Stream :: struct {
    chunks:      []Chunk,
    data_offset: u64,
    pool:        []Splat, // STREAM_BLOCK splats a block
    next:        []i32,   // per block: the next block of the same chunk, or of the free list; -1 ends
    free_head:   i32,
    first, last: []i32,   // per chunk: its first and last block, -1 for none
    loaded:      []u32,   // per chunk: how many splats of its prefix are resident
    stamp:       []u32,   // per chunk: the frame it was asked for last
    // harmonics (StreamEnableSh): the coefficients of the pool's splats, `sh_per` half floats each, laid out like the pool
    sh_pool:     []f16,
    sh_per:      int,
    sh_offset:   u64,
    dirty:       []bool,  // per block: its splats or harmonics changed since StreamTakeDirty looked (a GPU copy of them needs the update)
    // packed file (StreamEnablePacked): the bytes of a read land in `scratch` and are unpacked into the pool
    packed:      bool,
    scratch:     []u8,
    sh_scale:    f32,
    sh_scale_high: f32,
    sh_degree:   int,
    sh_bytes:    int, // bytes of a splat's coefficients in a packed file
}

// Storage sizes the caller must give: a pool of whole blocks, `next` one entry a block, the others one entry a chunk.
StreamInit :: proc(s: ^Stream, chunks: []Chunk, data_offset: int, pool: []Splat, next: []i32, first, last: []i32, loaded, stamp: []u32) {
    blocks: int = len(pool) / STREAM_BLOCK
    assert(blocks >= 1 && len(next) >= blocks && len(first) >= len(chunks) && len(last) >= len(chunks) && len(loaded) >= len(chunks) && len(stamp) >= len(chunks))
    s^ = {chunks = chunks, data_offset = u64(data_offset), pool = pool, next = next, first = first, last = last, loaded = loaded, stamp = stamp}
    for b in 0 ..< blocks {
        next[b] = i32(b + 1) if b + 1 < blocks else -1
    }
    s.free_head = 0
    for i in 0 ..< len(chunks) {
        first[i], last[i], loaded[i], stamp[i] = -1, -1, 0, 0
    }
}

// Streams the harmonics along: the file has them from `sh_offset` on, `degree` bands, and `sh_pool` (STREAM_BLOCK * ShPerSplat(degree) half
// floats a block) and `dirty` (one entry a block) are the caller's storage. Call right after StreamInit.
StreamEnableSh :: proc(s: ^Stream, degree: int, sh_offset: int, sh_pool: []f16, dirty: []bool) {
    s.sh_per = ShPerSplat(degree)
    assert(len(sh_pool) >= len(s.pool) / STREAM_BLOCK * STREAM_BLOCK * s.sh_per && len(dirty) >= len(s.pool) / STREAM_BLOCK)
    s.sh_pool, s.sh_offset, s.dirty = sh_pool, u64(sh_offset), dirty
}

// The file is packed (version 4, packed.odin): the splats are read as PACKED_SPLAT_BYTES records and the coefficients as `ShPackedBytes`, into
// `scratch` (STREAM_BLOCK * (PACKED_SPLAT_BYTES + ShPackedBytes(degree)) bytes) and unpacked into the pool. `data_offset` and `sh_offset` are the
// ones of the header. Call right after StreamInit (and StreamEnableSh).
StreamEnablePacked :: proc(s: ^Stream, scratch: []u8, sh_scale, sh_scale_high: f32) {
    s.sh_degree = 0
    for degree in 1 ..= 3 {
        if ShPerSplat(degree) == s.sh_per { s.sh_degree = degree }
    }
    s.sh_bytes = ShPackedBytes(s.sh_degree)
    assert(len(scratch) >= STREAM_BLOCK * (PACKED_SPLAT_BYTES + s.sh_bytes))
    s.packed, s.scratch, s.sh_scale, s.sh_scale_high = true, scratch, sh_scale, sh_scale_high
}

// The bytes of file one splat costs (with its coefficients).
@(private = "file")
streamBytesPerSplat :: proc(s: Stream) -> int {
    if s.packed { return PACKED_SPLAT_BYTES + s.sh_bytes }
    return size_of(Splat) + s.sh_per * size_of(f16)
}

// True once for a block whose resident splats or harmonics changed since the last call.
StreamTakeDirty :: proc(s: ^Stream, block: int) -> bool {
    if s.dirty == nil || !s.dirty[block] {
        return false
    }
    s.dirty[block] = false
    return true
}

StreamResident :: proc(s: Stream, chunk: int) -> int {
    return int(s.loaded[chunk])
}

// Gives back every block of a chunk.
StreamEvict :: proc(s: ^Stream, chunk: int) {
    b: i32 = s.first[chunk]
    for b >= 0 {
        after: i32 = s.next[b]
        s.next[b] = s.free_head
        s.free_head = b
        b = after
    }
    s.first[chunk], s.last[chunk], s.loaded[chunk] = -1, -1, 0
}

// Undoes the linking of a block that was taken for a read that did not happen.
@(private = "file")
streamGiveBack :: proc(s: ^Stream, chunk: int, block: i32, before: i32) {
    if before >= 0 {
        s.next[before] = -1
    } else {
        s.first[chunk] = -1
    }
    s.last[chunk] = before
    s.next[block] = s.free_head
    s.free_head = block
}

@(private = "file")
streamTakeBlock :: proc(s: ^Stream, frame: u32, keep: int) -> i32 {
    if s.free_head < 0 {
        // the least recently asked chunk that this frame did not ask for
        victim: int = -1
        for i in 0 ..< len(s.chunks) {
            if i != keep && s.loaded[i] > 0 && s.stamp[i] < frame && (victim < 0 || s.stamp[i] < s.stamp[victim]) {
                victim = i
            }
        }
        if victim < 0 {
            return -1
        }
        StreamEvict(s, victim)
    }
    b: i32 = s.free_head
    s.free_head = s.next[b]
    s.next[b] = -1
    return b
}

// Makes the first `want` splats of a chunk resident as far as `budget` bytes of reading and the pool allow, and returns how many of the wanted ones are (never more than `wanted`, even when a longer prefix is resident from an earlier frame).
// `frame` is a number that grows each frame (a chunk asked for in this frame is never evicted for another's sake). Splats already there
// cost nothing.
StreamFetch :: proc(s: ^Stream, chunk: int, wanted: int, frame: u32, read: StreamRead, user: rawptr, budget: ^int) -> int {
    c: Chunk = s.chunks[chunk]
    want: int = min(wanted, c.count)
    s.stamp[chunk] = frame
    have: int = int(s.loaded[chunk])
    per_splat: int = streamBytesPerSplat(s^)
    for have < want && budget^ >= per_splat {
        fill: int = have % STREAM_BLOCK
        block: i32
        fresh: bool = have == 0 || fill == 0
        before: i32 = s.last[chunk] // what to restore when the read fails (a page reads asynchronously: the data may not be there yet)
        if fresh {
            block = streamTakeBlock(s, frame, chunk)
            if block < 0 {
                break
            }
            if s.last[chunk] >= 0 {
                s.next[s.last[chunk]] = block
            } else {
                s.first[chunk] = block
            }
            s.last[chunk] = block
        } else {
            block = s.last[chunk]
        }
        n: int = min(STREAM_BLOCK - fill, want - have, budget^ / per_splat)
        if n <= 0 {
            break
        }
        destination: []Splat = s.pool[int(block) * STREAM_BLOCK + fill:][:n]
        if s.packed {
            records: []u8 = s.scratch[:n * PACKED_SPLAT_BYTES]
            coefficients: []u8
            // both ranges are asked for before either is waited for: a read that is not there yet starts its transfer, so the two arrive together
            // (one after the other it was two round trips and two frames for every block)
            records_ok: bool = read(user, s.data_offset + u64(c.start + have) * PACKED_SPLAT_BYTES, records)
            coefficients_ok: bool = true
            if s.sh_per > 0 {
                coefficients = s.scratch[STREAM_BLOCK * PACKED_SPLAT_BYTES:][:n * s.sh_bytes]
                coefficients_ok = read(user, s.sh_offset + u64(c.start + have) * u64(s.sh_bytes), coefficients)
            }
            if !records_ok || !coefficients_ok {
                if fresh { streamGiveBack(s, chunk, block, before) }
                break
            }
            for i in 0 ..< n {
                destination[i] = SplatUnpack(records[i * PACKED_SPLAT_BYTES:][:PACKED_SPLAT_BYTES], c, u32(c.start + have + i))
            }
            if s.sh_per > 0 {
                for i in 0 ..< n {
                    ShUnpackSplat(coefficients[i * s.sh_bytes:][:s.sh_bytes], s.sh_degree, s.sh_scale, s.sh_scale_high, s.sh_pool[(int(block) * STREAM_BLOCK + fill + i) * s.sh_per:][:s.sh_per])
                }
            }
        } else {
            bytes: []u8 = (cast([^]u8)raw_data(destination))[:n * size_of(Splat)]
            bytes_ok: bool = read(user, s.data_offset + u64(c.start + have) * size_of(Splat), bytes)
            raw_ok: bool = true
            if s.sh_per > 0 {
                coefficients: []f16 = s.sh_pool[(int(block) * STREAM_BLOCK + fill) * s.sh_per:][:n * s.sh_per]
                raw: []u8 = (cast([^]u8)raw_data(coefficients))[:len(coefficients) * size_of(f16)]
                raw_ok = read(user, s.sh_offset + u64(c.start + have) * u64(s.sh_per * size_of(f16)), raw)
            }
            if !bytes_ok || !raw_ok {
                if fresh { streamGiveBack(s, chunk, block, before) }
                break
            }
        }
        if s.dirty != nil {
            s.dirty[block] = true
        }
        have += n
        budget^ -= n * per_splat
        s.loaded[chunk] = u32(have)
    }
    return min(have, want)
}

// Spends what is left of this frame's byte budget on chunks just outside the view (inside it widened by `margin`, 1.3 = a third wider on every
// side), nearest first, each with its coarsest prefix: a turn of the camera then finds something to draw instead of waiting for the reads.
// It takes free blocks only, so it never throws out a chunk that was drawn lately; call it after the fetches of the visible chunks (those
// stamp their chunks with `frame`). `candidates` needs one entry a chunk. Returns how many chunks it read from.
StreamPrefetch :: proc(s: ^Stream, view: View, margin: f32, candidates: []Candidate, frame: u32, read: StreamRead, user: rawptr, budget: ^int) -> int {
    assert(len(candidates) >= len(s.chunks) && margin >= 1)
    wide: View = view
    wide.focal /= margin
    m: int = 0
    for c, i in s.chunks {
        if ChunkVisible(c, view) || !ChunkVisible(c, wide) {
            continue
        }
        d: [3]f32 = c.centre - view.eye
        candidates[m] = Candidate{chunk = u32(i), distance = max(math.sqrt(dot3(d, d)) - c.radius, 0)}
        m += 1
    }
    slice.sort_by(candidates[:m], proc(a, b: Candidate) -> bool {
        return a.distance < b.distance
    })
    touched: int = 0
    for k in 0 ..< m {
        chunk: int = int(candidates[k].chunk)
        have: int = int(s.loaded[chunk])
        want: int = prefix_of(s.chunks[chunk].count, LEVELS - 1)
        room: int = (STREAM_BLOCK - have % STREAM_BLOCK) % STREAM_BLOCK // what the last block of the chunk still holds
        blocks: int = (max(want - have - room, 0) + STREAM_BLOCK - 1) / STREAM_BLOCK
        free: int = 0 // counted again for each chunk: the list is short and a read took blocks off it
        for b := s.free_head; b >= 0; b = s.next[b] {
            free += 1
        }
        if blocks > free {
            continue
        }
        before: int = budget^
        StreamFetch(s, chunk, want, frame, read, user, budget)
        if budget^ < before {
            touched += 1
        }
    }
    return touched
}

// The growth of the first `count` splats of a chunk (measured coverage when the chunk has it, else the area estimate).
StreamGrow :: proc(c: Chunk, count: int) -> f32 {
    return ChunkGrow(c, count)
}

// Projects the first `count` resident splats of a chunk into `out` (`source` is an index into `s.pool`, which is what the draw takes as `all`)
// and returns how many are in view.
StreamProject :: proc(s: Stream, chunk: int, count: int, view: View, out: []Projected, grow: f32, thin: Thin = {}) -> int {
    visible: int = 0
    remaining: int = min(count, int(s.loaded[chunk]))
    count_total: int = remaining
    b: i32 = s.first[chunk]
    for remaining > 0 && b >= 0 {
        n: int = min(STREAM_BLOCK, remaining)
        block: Thin = thin
        block.first = thin.first + (count_total - remaining)
        visible += SplatsProject(s.pool[int(b) * STREAM_BLOCK:][:n], view, out[visible:], int(b) * STREAM_BLOCK, grow, block)
        remaining -= n
        b = s.next[b]
    }
    return visible
}

// What a first view waits for: walking the picks nearest first (`picks` is as `ChunksSelect` gives it), each one needs its first `count` splats
// resident as long as their bytes in the file fit in what is left of `limit_bytes`; the pick that does not fit whole needs the part that does
// (a chunk is an importance prefix, so a part is a coarser version of it and the picture refines when the rest arrives) and ends the view. The
// nearest pick needs at least a block even with nothing left. null3D `firstViewCount` took the nearest chunks whole, but a chunk can hold a
// quarter of the cloud (the biggest of the bonsai file: 270 000 splats, 12 MB), which made the first picture wait for all of it.
// Returns how many picks are in the first view; `need`, when given, gets the splats each one needs.
StreamFirstViewCount :: proc(s: Stream, picks: []Selected, limit_bytes: int, need: []int = nil) -> int {
    per_splat: int = streamBytesPerSplat(s)
    left: int = limit_bytes
    count: int
    for count < len(picks) {
        want: int = int(picks[count].count)
        take: int = min(want, left / per_splat)
        if count == 0 { take = max(take, min(want, STREAM_BLOCK)) }
        if take <= 0 { break }
        if need != nil { need[count] = take }
        left -= take * per_splat
        count += 1
        if take < want { break }
    }
    return count
}

// True when every pick of the first view has what it needs resident. Until then a page that draws shows a few chunks that popped in first, which looks
// like a broken cloud; the caller keeps fetching and draws nothing, and gives up waiting by its own clock (a chunk that cannot be read never arrives).
StreamFirstViewReady :: proc(s: Stream, picks: []Selected, limit_bytes: int) -> bool {
    per_splat: int = streamBytesPerSplat(s)
    left: int = limit_bytes
    for pick, k in picks {
        want: int = int(pick.count)
        take: int = min(want, left / per_splat)
        if k == 0 { take = max(take, min(want, STREAM_BLOCK)) }
        if take <= 0 { break }
        if StreamResident(s, int(pick.chunk)) < min(take, s.chunks[pick.chunk].count) { return false }
        left -= take * per_splat
        if take < want { break }
    }
    return true
}
