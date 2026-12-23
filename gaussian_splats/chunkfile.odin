package splats

// A cloud as a file that can be streamed: a header with the table of chunks (their sphere, count and measured coverage), then the splats
// exactly as `ChunksBuild` left them (chunk after chunk, each most important first), 64 bytes a splat as `Splat` is in memory. A chunk's
// prefix is therefore one byte range, and a coarse level of a chunk is read without reading the rest of it. The library does no file work:
// `ChunkFileEncodeHeader` makes the header bytes, `ChunkFileDecodeHeader` reads them, `stream.odin` asks the caller to read ranges.
//
// Limits: little endian machines only (the records are copied as they are in memory); no harmonics in the file (a streamed cloud has the
// band 0 colour; `Splat.id` is the place in the file); the format has a version and is read only when it is the one written here.

import "core:mem"

CHUNK_FILE_VERSION :: 1
CHUNK_FILE_HEADER_BYTES :: 16

@(private = "file")
ChunkRecord :: struct {
    start:  u32,
    count:  u32,
    steps:  u32, // meaningful entries of `shares` (0 = not measured)
    radius: f32,
    centre: [3]f32,
    pad:    u32,
    shares: [COVERAGE_STEPS]f32,
}
#assert(size_of(ChunkRecord) == 224)

// where the splats start: after the table, on a cache line
ChunkFileDataOffset :: proc(chunk_count: int) -> int {
    return (CHUNK_FILE_HEADER_BYTES + chunk_count * size_of(ChunkRecord) + 63) / 64 * 64
}

// Writes the header for `chunks` (made by ChunksBuild, with their coverage if it was measured) of a cloud of `splat_count` splats into `out`
// (ChunkFileDataOffset(len(chunks)) bytes) and returns how many bytes it is: the splats follow at that offset, in the order of the array.
ChunkFileEncodeHeader :: proc(chunks: []Chunk, splat_count: int, out: []u8) -> int {
    size: int = ChunkFileDataOffset(len(chunks))
    assert(len(out) >= size)
    mem.zero(raw_data(out), size)
    out[0], out[1], out[2], out[3] = 'S', 'P', 'L', 'C'
    fields: [3]u32 = {CHUNK_FILE_VERSION, u32(len(chunks)), u32(splat_count)}
    mem.copy(&out[4], &fields, 12)
    for c, i in chunks {
        record: ChunkRecord = {start = u32(c.start), count = u32(c.count), radius = c.radius, centre = c.centre}
        record.steps = u32(len(c.coverage))
        for k in 0 ..< len(c.coverage) {
            record.shares[k] = c.coverage[k]
        }
        mem.copy(&out[CHUNK_FILE_HEADER_BYTES + i * size_of(ChunkRecord)], &record, size_of(ChunkRecord))
    }
    return size
}

// Reads a header: fills `chunks` (CHUNKS_MAX entries) and the rows of `shares` they keep their coverage in, and gives the number of chunks,
// of splats and the file offset of the first splat. Not ok for a file of another version or one cut short.
ChunkFileDecodeHeader :: proc(bytes: []u8, chunks: []Chunk, shares: [][COVERAGE_STEPS]f32) -> (chunk_count, splat_count, data_offset: int, ok: bool) {
    if len(bytes) < CHUNK_FILE_HEADER_BYTES || bytes[0] != 'S' || bytes[1] != 'P' || bytes[2] != 'L' || bytes[3] != 'C' {
        return
    }
    fields: [3]u32
    mem.copy(&fields, &bytes[4], 12)
    if fields[0] != CHUNK_FILE_VERSION || int(fields[1]) > len(chunks) || int(fields[1]) > len(shares) {
        return
    }
    chunk_count, splat_count = int(fields[1]), int(fields[2])
    data_offset = ChunkFileDataOffset(chunk_count)
    if len(bytes) < data_offset {
        return
    }
    total: int = 0
    for i in 0 ..< chunk_count {
        record: ChunkRecord
        mem.copy(&record, &bytes[CHUNK_FILE_HEADER_BYTES + i * size_of(ChunkRecord)], size_of(ChunkRecord))
        if int(record.start) + int(record.count) > splat_count || int(record.steps) > COVERAGE_STEPS {
            return
        }
        shares[i] = record.shares
        chunks[i] = Chunk{start = int(record.start), count = int(record.count), centre = record.centre, radius = record.radius}
        if record.steps > 0 {
            chunks[i].coverage = shares[i][:record.steps]
        }
        total += int(record.count)
    }
    return chunk_count, splat_count, data_offset, total == splat_count
}
