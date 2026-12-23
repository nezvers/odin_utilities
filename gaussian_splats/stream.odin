package splats

// Streams a chunked cloud (chunkfile.odin) through a fixed pool of splat blocks. Only the prefixes that `ChunksSelect` asks for are in memory:
// a chunk's resident splats are a prefix of its importance order, held in blocks of STREAM_BLOCK splats taken from the pool; asking for a
// longer prefix reads the next range of the file into new blocks, and when the pool is full the least recently asked chunk that this frame
// does not need gives its blocks back. The library does no file work: `read` is the caller's (a file, a socket, a test's memory).
// Per frame the caller limits the bytes read (`budget`), so a big view change takes a few frames to fill instead of one long one: a chunk
// that is not fully there draws what it has.
//
// Limits: one reader, called synchronously (a thread or an async read belongs in the caller's `read`); eviction takes whole chunks; no
// prefetching of chunks outside the view; the pool must hold at least the chunks one frame draws, else the farthest are drawn thinner.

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
    for have < want && budget^ >= size_of(Splat) {
        fill: int = have % STREAM_BLOCK
        block: i32
        if have == 0 || fill == 0 {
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
        n: int = min(STREAM_BLOCK - fill, want - have, budget^ / size_of(Splat))
        destination: []Splat = s.pool[int(block) * STREAM_BLOCK + fill:][:n]
        bytes: []u8 = (cast([^]u8)raw_data(destination))[:n * size_of(Splat)]
        if !read(user, s.data_offset + u64(c.start + have) * size_of(Splat), bytes) {
            break
        }
        have += n
        budget^ -= n * size_of(Splat)
        s.loaded[chunk] = u32(have)
    }
    return min(have, want)
}

// The growth of the first `count` splats of a chunk (measured coverage when the chunk has it, else the area estimate).
StreamGrow :: proc(c: Chunk, count: int) -> f32 {
    return ChunkGrow(c, count)
}

// Projects the first `count` resident splats of a chunk into `out` (`source` is an index into `s.pool`, which is what the draw takes as `all`)
// and returns how many are in view.
StreamProject :: proc(s: Stream, chunk: int, count: int, view: View, out: []Projected, grow: f32) -> int {
    visible: int = 0
    remaining: int = min(count, int(s.loaded[chunk]))
    b: i32 = s.first[chunk]
    for remaining > 0 && b >= 0 {
        n: int = min(STREAM_BLOCK, remaining)
        visible += SplatsProject(s.pool[int(b) * STREAM_BLOCK:][:n], view, out[visible:], int(b) * STREAM_BLOCK, grow)
        remaining -= n
        b = s.next[b]
    }
    return visible
}
