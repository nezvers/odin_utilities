#+build !js
package splats

import "core:mem"
import "core:testing"

MemoryFile :: struct {
    bytes: []u8,
    reads: int,
    fail: int, // the next reads that answer "not yet" (a page reads asynchronously)
}

memoryRead :: proc(user: rawptr, offset: u64, out: []u8) -> bool {
    file: ^MemoryFile = cast(^MemoryFile)user
    if file.fail > 0 {
        file.fail -= 1
        return false
    }
    if int(offset) + len(out) > len(file.bytes) { return false }
    mem.copy(raw_data(out), &file.bytes[offset], len(out))
    file.reads += 1
    return true
}

// A cloud cut into chunks of about 4 000, written to memory the way a file would be (header, then the splats), and read back.
streamFixture :: proc(file: ^MemoryFile, cloud: []Splat, chunks: []Chunk, shares: [][COVERAGE_STEPS]f32) -> (count, offset: int) {
    count = ChunksBuild(cloud, chunks, 4000)
    offset = ChunkFileDataOffset(count)
    // degree 1 harmonics: splat i has the numbers i, i + 1, ... (as half floats these stay exact below 2048, so the values are i % 1000 + k)
    per: int = ShPerSplat(1)
    sh_offset: int = ChunkFileShOffset(offset, len(cloud))
    file.bytes = make([]u8, sh_offset + len(cloud) * per * size_of(f16), context.temp_allocator)
    ChunkFileEncodeHeader(chunks[:count], len(cloud), 1, ShFrameMake(), file.bytes)
    mem.copy(&file.bytes[offset], raw_data(cloud), len(cloud) * size_of(Splat))
    coefficients: []f16 = (cast([^]f16)&file.bytes[sh_offset])[:len(cloud) * per]
    for i in 0 ..< len(cloud) {
        for k in 0 ..< per {
            coefficients[i * per + k] = f16(i % 1000 + k)
        }
    }
    return
}

@(test)
chunk_file_header_round_trips :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    cloud: [dynamic]Splat = random_cloud(9000, 11)
    chunks: [CHUNKS_MAX]Chunk
    count: int = ChunksBuild(cloud[:], chunks[:], 3000)
    biggest: int = ChunksBiggest(chunks[:count])
    scratch: CoverageScratch = {make([]u64, CoverageTableSize(biggest)), make([]f32, CoverageTableSize(biggest)), make([]f32, biggest)}
    rows: [][COVERAGE_STEPS]f32 = make([][COVERAGE_STEPS]f32, count)
    ChunksCoverage(cloud[:], chunks[:count], scratch, rows)
    header: []u8 = make([]u8, ChunkFileDataOffset(count))
    back: [CHUNKS_MAX]Chunk
    back_rows: [][COVERAGE_STEPS]f32 = make([][COVERAGE_STEPS]f32, CHUNKS_MAX)
    frame: ShFrame = ShFrameMake()
    ShFrameFlipY(&frame)
    testing.expect_value(t, ChunkFileEncodeHeader(chunks[:count], len(cloud), 3, frame, header), len(header))
    info, ok := ChunkFileDecodeHeader(header, back[:], back_rows)
    testing.expect(t, ok)
    n: int = info.chunk_count
    testing.expect_value(t, n, count)
    testing.expect_value(t, info.splat_count, 9000)
    testing.expect_value(t, info.data_offset, len(header))
    testing.expect_value(t, info.sh_degree, 3)
    testing.expect_value(t, info.sh_frame, frame)
    testing.expect(t, info.sh_offset >= info.data_offset + 9000 * size_of(Splat) && info.sh_offset % 64 == 0)
    for i in 0 ..< count {
        testing.expect(t, back[i].start == chunks[i].start && back[i].count == chunks[i].count && back[i].centre == chunks[i].centre && back[i].radius == chunks[i].radius)
        testing.expect(t, len(back[i].coverage) == len(chunks[i].coverage) && len(back[i].coverage) > 1)
        for k in 0 ..< len(back[i].coverage) {
            testing.expect_value(t, back[i].coverage[k], chunks[i].coverage[k])
        }
    }
    header[0] = 'X'
    _, ok = ChunkFileDecodeHeader(header, back[:], back_rows)
    testing.expect(t, !ok, "another file is refused")
}

@(test)
stream_reads_prefixes_and_evicts_the_oldest :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    cloud: [dynamic]Splat = random_cloud(20000, 13)
    original: [dynamic]Splat
    chunks: [CHUNKS_MAX]Chunk
    rows: [][COVERAGE_STEPS]f32 = make([][COVERAGE_STEPS]f32, CHUNKS_MAX)
    file: MemoryFile
    count, offset := streamFixture(&file, cloud[:], chunks[:], rows)
    testing.expect(t, count >= 5)
    append(&original, ..cloud[:])

    pool: []Splat = make([]Splat, 2 * STREAM_BLOCK)
    next: []i32 = make([]i32, 2)
    first, last: []i32 = make([]i32, count), make([]i32, count)
    loaded, stamp: []u32 = make([]u32, count), make([]u32, count)
    stream: Stream
    StreamInit(&stream, chunks[:count], offset, pool, next, first, last, loaded, stamp)
    sh_pool: []f16 = make([]f16, len(pool) * ShPerSplat(1))
    dirty: []bool = make([]bool, 2)
    StreamEnableSh(&stream, 1, ChunkFileShOffset(offset, len(cloud)), sh_pool, dirty)

    // a short prefix: only that much is read
    budget: int = 1 << 30
    got: int = StreamFetch(&stream, 0, 100, 1, memoryRead, &file, &budget)
    testing.expect_value(t, got, 100)
    testing.expect_value(t, budget, (1 << 30) - 100 * (size_of(Splat) + ShPerSplat(1) * size_of(f16)))
    // its harmonics came along, in the pool's layout, and the block is marked changed once
    per: int = ShPerSplat(1)
    for i in 0 ..< 100 {
        for k in 0 ..< per {
            testing.expect_value(t, sh_pool[i * per + k], f16((chunks[0].start + i) % 1000 + k))
        }
    }
    testing.expect(t, StreamTakeDirty(&stream, 0))
    testing.expect(t, !StreamTakeDirty(&stream, 0))
    // asking again for the same costs nothing, a longer one reads the rest of the range only
    reads: int = file.reads
    testing.expect_value(t, StreamFetch(&stream, 0, 100, 1, memoryRead, &file, &budget), 100)
    testing.expect_value(t, file.reads, reads)
    testing.expect_value(t, StreamFetch(&stream, 0, 700, 1, memoryRead, &file, &budget), 700)
    // the splats are the file's
    view: View = ViewMake({0, 3, 60}, {0, 2, 0}, {0, 1, 0}, 640, 360, 80)
    projected: [4096]Projected
    visible: int = StreamProject(stream, 0, 700, view, projected[:], 1)
    testing.expect(t, visible > 0)
    for p in projected[:visible] {
        testing.expect_value(t, pool[p.source].position, original[chunks[0].start + int(p.source) % STREAM_BLOCK].position)
    }

    // a longer prefix from an earlier frame does not make the answer longer than the ask
    testing.expect_value(t, StreamFetch(&stream, 0, 300, 1, memoryRead, &file, &budget), 300)
    testing.expect_value(t, StreamResident(stream, 0), 700)

    // a budget stops the read in the middle of a request
    small: int = 50 * (size_of(Splat) + ShPerSplat(1) * size_of(f16))
    testing.expect(t, chunks[1].count > 1000 && chunks[0].count > 700)
    testing.expect_value(t, StreamFetch(&stream, 1, 1000, 1, memoryRead, &file, &small), 50)
    testing.expect_value(t, StreamResident(stream, 1), 50)

    // two blocks are all there is: chunk 0 (one block) and chunk 1 (one block) fill them; chunk 2 in a later frame takes the oldest
    budget = 1 << 30
    StreamFetch(&stream, 1, 1000, 2, memoryRead, &file, &budget)
    testing.expect_value(t, StreamResident(stream, 0), 700)
    two: int = min(500, chunks[2].count)
    one: int = min(1000, chunks[1].count)
    testing.expect_value(t, StreamFetch(&stream, 2, 500, 3, memoryRead, &file, &budget), two)
    testing.expect_value(t, StreamResident(stream, 0), 0)
    testing.expect_value(t, StreamResident(stream, 1), one)

    // asked in the same frame, nothing may be evicted for it: chunk 1 and 2 are asked in frame 4, chunk 3 cannot get a block
    StreamFetch(&stream, 1, 10, 4, memoryRead, &file, &budget)
    StreamFetch(&stream, 2, 10, 4, memoryRead, &file, &budget)
    testing.expect_value(t, StreamFetch(&stream, 3, 10, 4, memoryRead, &file, &budget), 0)
}

@(test)
stream_keeps_its_blocks_straight_when_a_read_comes_later :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    cloud: [dynamic]Splat = random_cloud(20000, 13)
    original: [dynamic]Splat
    chunks: [CHUNKS_MAX]Chunk
    rows: [][COVERAGE_STEPS]f32 = make([][COVERAGE_STEPS]f32, CHUNKS_MAX)
    file: MemoryFile
    count, offset := streamFixture(&file, cloud[:], chunks[:], rows)
    append(&original, ..cloud[:])
    pool: []Splat = make([]Splat, 3 * STREAM_BLOCK)
    next: []i32 = make([]i32, 3)
    first, last: []i32 = make([]i32, count), make([]i32, count)
    loaded, stamp: []u32 = make([]u32, count), make([]u32, count)
    stream: Stream
    StreamInit(&stream, chunks[:count], offset, pool, next, first, last, loaded, stamp)
    budget: int = 1 << 30
    // the first reads are not there yet: nothing becomes resident and no block stays linked
    file.fail = 3
    for _ in 0 ..< 3 {
        testing.expect_value(t, StreamFetch(&stream, 0, 2 * STREAM_BLOCK + 10, 1, memoryRead, &file, &budget), 0)
        testing.expect_value(t, first[0], -1)
        testing.expect_value(t, last[0], -1)
    }
    // then they are: all three blocks are still free for this chunk, in an order that reads back the file
    testing.expect_value(t, StreamFetch(&stream, 0, 2 * STREAM_BLOCK + 10, 1, memoryRead, &file, &budget), min(2 * STREAM_BLOCK + 10, chunks[0].count))
    got: int = StreamResident(stream, 0)
    view: View = ViewMake({0, 3, 60}, {0, 2, 0}, {0, 1, 0}, 640, 360, 80)
    projected: []Projected = make([]Projected, got)
    visible: int = StreamProject(stream, 0, got, view, projected, 1)
    testing.expect(t, visible > 0)
    b: i32 = first[0]
    index: int = 0
    for b >= 0 && index < got {
        for k in 0 ..< min(STREAM_BLOCK, got - index) {
            testing.expect_value(t, pool[int(b) * STREAM_BLOCK + k].position, original[chunks[0].start + index + k].position)
        }
        index += STREAM_BLOCK
        b = next[b]
    }
    // a read that fails in the middle of a chunk keeps what is resident
    file.fail = 1
    resident: int = StreamResident(stream, 0)
    testing.expect_value(t, StreamFetch(&stream, 0, got + 3 * STREAM_BLOCK, 2, memoryRead, &file, &budget), resident)
    testing.expect_value(t, StreamResident(stream, 0), resident)
}

@(test)
prefetch_reads_chunks_beside_the_view_into_free_blocks_only :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    cloud: [dynamic]Splat = random_cloud(40000, 21)
    chunks: [CHUNKS_MAX]Chunk
    rows: [][COVERAGE_STEPS]f32 = make([][COVERAGE_STEPS]f32, CHUNKS_MAX)
    file: MemoryFile
    count, offset := streamFixture(&file, cloud[:], chunks[:], rows)
    candidates: []Candidate = make([]Candidate, count)
    // a narrow view of the middle: most chunks are outside it
    view: View = ViewMake({0, 3, 60}, {0, 2, 0}, {0, 1, 0}, 640, 360, 20)
    outside: int = 0
    for c in chunks[:count] {
        if !ChunkVisible(c, view) { outside += 1 }
    }
    testing.expect(t, outside > 0 && outside < count)
    run :: proc(blocks: int, count: int, chunks: []Chunk, offset: int, file: ^MemoryFile, view: View, candidates: []Candidate, visible_first: bool) -> (stream: Stream, touched: int) {
        pool: []Splat = make([]Splat, blocks * STREAM_BLOCK)
        next: []i32 = make([]i32, blocks)
        first, last: []i32 = make([]i32, count), make([]i32, count)
        loaded, stamp: []u32 = make([]u32, count), make([]u32, count)
        StreamInit(&stream, chunks[:count], offset, pool, next, first, last, loaded, stamp)
        budget: int = 1 << 30
        if visible_first {
            for c, i in chunks[:count] {
                if ChunkVisible(c, view) { StreamFetch(&stream, i, c.count, 1, memoryRead, file, &budget) }
            }
        }
        touched = StreamPrefetch(&stream, view, 100, candidates, 1, memoryRead, file, &budget)
        return
    }
    // a pool with room: chunks outside the view get their coarsest prefix, visible ones are left alone
    stream, touched := run(3 * count, count, chunks[:], offset, &file, view, candidates, false)
    testing.expect_value(t, touched, outside)
    for c, i in chunks[:count] {
        if ChunkVisible(c, view) {
            testing.expect_value(t, StreamResident(stream, i), 0)
        } else {
            testing.expect(t, StreamResident(stream, i) > 0)
            testing.expect(t, StreamResident(stream, i) <= (c.count + (1 << uint(LEVELS - 1)) - 1) >> uint(LEVELS - 1))
        }
    }
    // a pool that the visible chunks fill: nothing is thrown out for a prefetch
    visible_blocks: int = 0
    for c in chunks[:count] {
        if ChunkVisible(c, view) { visible_blocks += (c.count + STREAM_BLOCK - 1) / STREAM_BLOCK }
    }
    full, _ := run(visible_blocks, count, chunks[:], offset, &file, view, candidates, true)
    for c, i in chunks[:count] {
        if ChunkVisible(c, view) {
            testing.expect_value(t, StreamResident(full, i), c.count)
        } else {
            testing.expect_value(t, StreamResident(full, i), 0)
        }
    }
}

@(test)
first_view_waits_for_the_nearest_chunks_that_fit_the_limit :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    cloud: [dynamic]Splat = random_cloud(20000, 31)
    chunks: [CHUNKS_MAX]Chunk
    rows: [][COVERAGE_STEPS]f32 = make([][COVERAGE_STEPS]f32, CHUNKS_MAX)
    file: MemoryFile
    count, offset := streamFixture(&file, cloud[:], chunks[:], rows)
    pool: []Splat = make([]Splat, 3 * count * STREAM_BLOCK)
    next: []i32 = make([]i32, 3 * count)
    first, last: []i32 = make([]i32, count), make([]i32, count)
    loaded, stamp: []u32 = make([]u32, count), make([]u32, count)
    stream: Stream
    StreamInit(&stream, chunks[:count], offset, pool, next, first, last, loaded, stamp)
    picks: [CHUNKS_MAX]Selected
    for i in 0 ..< count { picks[i] = {chunk = u32(i), count = u32(chunks[i].count)} }
    per: int = size_of(Splat)
    // the limit takes the first chunks whole, at least one, and a limit of zero still takes the nearest
    testing.expect_value(t, StreamFirstViewCount(stream, picks[:count], 0), 1)
    testing.expect_value(t, StreamFirstViewCount(stream, picks[:count], chunks[0].count * per + chunks[1].count * per), 2)
    testing.expect_value(t, StreamFirstViewCount(stream, picks[:count], 1 << 30), count)
    testing.expect_value(t, StreamFirstViewCount(stream, picks[:0], 1 << 30), 0)
    // nothing resident: not ready; the first view in full: ready, whatever the rest holds
    limit: int = chunks[0].count * per + chunks[1].count * per
    testing.expect(t, !StreamFirstViewReady(stream, picks[:count], limit))
    budget: int = 1 << 30
    StreamFetch(&stream, 0, chunks[0].count, 1, memoryRead, &file, &budget)
    testing.expect(t, !StreamFirstViewReady(stream, picks[:count], limit))
    StreamFetch(&stream, 1, chunks[1].count - 1, 1, memoryRead, &file, &budget)
    testing.expect(t, !StreamFirstViewReady(stream, picks[:count], limit))
    StreamFetch(&stream, 1, chunks[1].count, 1, memoryRead, &file, &budget)
    testing.expect(t, StreamFirstViewReady(stream, picks[:count], limit))
    testing.expect(t, StreamFirstViewReady(stream, picks[:0], limit))
}

@(test)
first_view_takes_a_part_of_a_chunk_that_does_not_fit :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    cloud: [dynamic]Splat = random_cloud(20000, 31)
    chunks: [CHUNKS_MAX]Chunk
    rows: [][COVERAGE_STEPS]f32 = make([][COVERAGE_STEPS]f32, CHUNKS_MAX)
    file: MemoryFile
    count, offset := streamFixture(&file, cloud[:], chunks[:], rows)
    pool: []Splat = make([]Splat, 3 * count * STREAM_BLOCK)
    next: []i32 = make([]i32, 3 * count)
    first, last: []i32 = make([]i32, count), make([]i32, count)
    loaded, stamp: []u32 = make([]u32, count), make([]u32, count)
    stream: Stream
    StreamInit(&stream, chunks[:count], offset, pool, next, first, last, loaded, stamp)
    picks: [CHUNKS_MAX]Selected
    for i in 0 ..< count { picks[i] = {chunk = u32(i), count = u32(chunks[i].count)} }
    per: int = size_of(Splat)
    // a limit under the nearest chunk: the view is that chunk's first part and ends there (a bigger chunk would make a slow link wait for all of it)
    part: int = max(chunks[0].count / 2, min(chunks[0].count, STREAM_BLOCK))
    limit: int = part * per
    need: [CHUNKS_MAX]int
    testing.expect_value(t, StreamFirstViewCount(stream, picks[:count], limit, need[:]), 1)
    testing.expect_value(t, need[0], part)
    testing.expect(t, !StreamFirstViewReady(stream, picks[:count], limit))
    budget: int = 1 << 30
    StreamFetch(&stream, 0, part - 1, 1, memoryRead, &file, &budget)
    testing.expect(t, !StreamFirstViewReady(stream, picks[:count], limit))
    StreamFetch(&stream, 0, part, 1, memoryRead, &file, &budget)
    testing.expect(t, StreamFirstViewReady(stream, picks[:count], limit))
}
