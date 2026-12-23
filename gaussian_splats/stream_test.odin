#+build !js
package splats

import "core:mem"
import "core:testing"

MemoryFile :: struct {
    bytes: []u8,
    reads: int,
}

memoryRead :: proc(user: rawptr, offset: u64, out: []u8) -> bool {
    file: ^MemoryFile = cast(^MemoryFile)user
    if int(offset) + len(out) > len(file.bytes) { return false }
    mem.copy(raw_data(out), &file.bytes[offset], len(out))
    file.reads += 1
    return true
}

// A cloud cut into chunks of about 4 000, written to memory the way a file would be (header, then the splats), and read back.
streamFixture :: proc(file: ^MemoryFile, cloud: []Splat, chunks: []Chunk, shares: [][COVERAGE_STEPS]f32) -> (count, offset: int) {
    count = ChunksBuild(cloud, chunks, 4000)
    offset = ChunkFileDataOffset(count)
    file.bytes = make([]u8, offset + len(cloud) * size_of(Splat), context.temp_allocator)
    ChunkFileEncodeHeader(chunks[:count], len(cloud), file.bytes)
    mem.copy(&file.bytes[offset], raw_data(cloud), len(cloud) * size_of(Splat))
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
    testing.expect_value(t, ChunkFileEncodeHeader(chunks[:count], len(cloud), header), len(header))
    back: [CHUNKS_MAX]Chunk
    back_rows: [][COVERAGE_STEPS]f32 = make([][COVERAGE_STEPS]f32, CHUNKS_MAX)
    n, splat_count, data_offset, ok := ChunkFileDecodeHeader(header, back[:], back_rows)
    testing.expect(t, ok)
    testing.expect_value(t, n, count)
    testing.expect_value(t, splat_count, 9000)
    testing.expect_value(t, data_offset, len(header))
    for i in 0 ..< count {
        testing.expect(t, back[i].start == chunks[i].start && back[i].count == chunks[i].count && back[i].centre == chunks[i].centre && back[i].radius == chunks[i].radius)
        testing.expect(t, len(back[i].coverage) == len(chunks[i].coverage) && len(back[i].coverage) > 1)
        for k in 0 ..< len(back[i].coverage) {
            testing.expect_value(t, back[i].coverage[k], chunks[i].coverage[k])
        }
    }
    header[0] = 'X'
    _, _, _, ok = ChunkFileDecodeHeader(header, back[:], back_rows)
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

    // a short prefix: only that much is read
    budget: int = 1 << 30
    got: int = StreamFetch(&stream, 0, 100, 1, memoryRead, &file, &budget)
    testing.expect_value(t, got, 100)
    testing.expect_value(t, budget, (1 << 30) - 100 * size_of(Splat))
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
    small: int = 50 * size_of(Splat)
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
