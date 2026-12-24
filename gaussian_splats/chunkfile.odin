package splats

// A cloud as a file that can be streamed: a header with the table of chunks (their sphere, count and measured coverage), then the splats
// exactly as `ChunksBuild` left them (chunk after chunk, each most important first), 64 bytes a splat as `Splat` is in memory. A chunk's
// prefix is therefore one byte range, and a coarse level of a chunk is read without reading the rest of it. The library does no file work:
// `ChunkFileEncodeHeader` makes the header bytes, `ChunkFileDecodeHeader` reads them, `stream.odin` asks the caller to read ranges.
//
// With harmonics (`sh_degree` > 0) a second section follows the splats: the coefficients of splat i (`ShPerSplat(degree)` half floats, channel
// after channel) in the same order, so a prefix of a chunk's harmonics is a byte range too. They are in the frame of the original file; the
// header keeps the `ShFrame` that turns directions of the scene (flipped, levelled) back into it.
//
// Version 4 is the packed file (packed.odin): 17 bytes a splat, the coefficients as bytes and nibbles (`ShPackedBytes`), `ChunkFileEncodePacked` writes it
// whole; the header holds the two scales of the coefficients (`sh_scale`, `sh_scale_high`). Version 2 stays readable (3 was the first packed layout, refused).
//
// Limits: little endian machines only (the records are copied as they are in memory); the format has a version and is read only when it is one
// of those written here.

import "core:mem"

CHUNK_FILE_VERSION :: 2
CHUNK_FILE_VERSION_PACKED :: 4
CHUNK_FILE_HEADER_BYTES :: 64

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

// What the header says about the file besides the chunk table.
ChunkFileInfo :: struct {
    chunk_count: int,
    splat_count: int,
    data_offset: int, // of the first splat
    sh_degree:   int, // 0 = no harmonics section
    sh_offset:   int, // of the harmonics of splat 0
    sh_frame:    ShFrame,
    packed:      bool, // version 4: records of PACKED_SPLAT_BYTES, coefficients packed (`ShPackedBytes`) with these two scales
    sh_scale:    f32,
    sh_scale_high: f32,
}

// The offset of the harmonics section: after the splats, on a cache line.
ChunkFileShOffset :: proc(data_offset, splat_count: int, record_bytes: int = size_of(Splat)) -> int {
    return (data_offset + splat_count * record_bytes + 63) / 64 * 64
}

// Writes the header for `chunks` (made by ChunksBuild, with their coverage if it was measured) into `out` (ChunkFileDataOffset(len(chunks)) bytes) and
// returns how many bytes it is: the splats follow at that offset, in the order of the array, then (when `sh_degree` > 0) the harmonics.
ChunkFileEncodeHeader :: proc(chunks: []Chunk, splat_count: int, sh_degree: int, sh_frame: ShFrame, out: []u8, packed: bool = false, sh_scale: f32 = 0, sh_scale_high: f32 = 0) -> int {
    size: int = ChunkFileDataOffset(len(chunks))
    assert(len(out) >= size)
    mem.zero(raw_data(out), size)
    out[0], out[1], out[2], out[3] = 'S', 'P', 'L', 'C'
    fields: [4]u32 = {CHUNK_FILE_VERSION_PACKED if packed else CHUNK_FILE_VERSION, u32(len(chunks)), u32(splat_count), u32(sh_degree)}
    mem.copy(&out[4], &fields, 16)
    frame: ShFrame = sh_frame
    mem.copy(&out[20], &frame, size_of(ShFrame))
    scales: [2]f32 = {sh_scale, sh_scale_high}
    mem.copy(&out[20 + size_of(ShFrame)], &scales, 8)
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

// Reads a header: fills `chunks` (CHUNKS_MAX entries) and the rows of `shares` they keep their coverage in, and says what else the file has.
// Not ok for a file of another version or one cut short.
ChunkFileDecodeHeader :: proc(bytes: []u8, chunks: []Chunk, shares: [][COVERAGE_STEPS]f32) -> (info: ChunkFileInfo, ok: bool) {
    if len(bytes) < CHUNK_FILE_HEADER_BYTES || bytes[0] != 'S' || bytes[1] != 'P' || bytes[2] != 'L' || bytes[3] != 'C' {
        return
    }
    fields: [4]u32
    mem.copy(&fields, &bytes[4], 16)
    if (fields[0] != CHUNK_FILE_VERSION && fields[0] != CHUNK_FILE_VERSION_PACKED) || int(fields[1]) > len(chunks) || int(fields[1]) > len(shares) || fields[3] > 3 {
        return
    }
    info.chunk_count, info.splat_count, info.sh_degree = int(fields[1]), int(fields[2]), int(fields[3])
    mem.copy(&info.sh_frame, &bytes[20], size_of(ShFrame))
    info.packed = fields[0] == CHUNK_FILE_VERSION_PACKED
    if info.packed {
        scales: [2]f32
        mem.copy(&scales, &bytes[20 + size_of(ShFrame)], 8)
        info.sh_scale, info.sh_scale_high = scales[0], scales[1]
    }
    info.data_offset = ChunkFileDataOffset(info.chunk_count)
    info.sh_offset = ChunkFileShOffset(info.data_offset, info.splat_count, PACKED_SPLAT_BYTES if info.packed else size_of(Splat))
    if len(bytes) < info.data_offset {
        return
    }
    total: int = 0
    for i in 0 ..< info.chunk_count {
        record: ChunkRecord
        mem.copy(&record, &bytes[CHUNK_FILE_HEADER_BYTES + i * size_of(ChunkRecord)], size_of(ChunkRecord))
        if int(record.start) + int(record.count) > info.splat_count || int(record.steps) > COVERAGE_STEPS {
            return
        }
        shares[i] = record.shares
        chunks[i] = Chunk{start = int(record.start), count = int(record.count), centre = record.centre, radius = record.radius}
        if record.steps > 0 {
            chunks[i].coverage = shares[i][:record.steps]
        }
        total += int(record.count)
    }
    return info, total == info.splat_count
}

// The size of a packed file (version 4) of this many chunks and splats.
ChunkFilePackedSize :: proc(chunk_count, splat_count, sh_degree: int) -> int {
    data_offset: int = ChunkFileDataOffset(chunk_count)
    if sh_degree <= 0 { return data_offset + splat_count * PACKED_SPLAT_BYTES }
    return ChunkFileShOffset(data_offset, splat_count, PACKED_SPLAT_BYTES) + splat_count * ShPackedBytes(sh_degree)
}

// Writes the whole packed file into `out` (`ChunkFilePackedSize` bytes) and returns how many: the header, the splats of `cloud` (in chunk order, as
// `ChunksBuild` left them) packed relative to their chunk, then the coefficients `sh` (`ShPerSplat(sh_degree)` a splat, in the same order, nil
// without harmonics) packed. The two scales are chosen here from the largest coefficients.
ChunkFileEncodePacked :: proc(chunks: []Chunk, cloud: []Splat, sh: []f16, sh_degree: int, sh_frame: ShFrame, out: []u8) -> int {
    size: int = ChunkFilePackedSize(len(chunks), len(cloud), sh_degree if len(sh) > 0 else 0)
    assert(len(out) >= size)
    degree: int = sh_degree if len(sh) > 0 else 0
    low, high: f32
    if degree > 0 { low, high = ShPackScales(sh, degree) }
    header_size: int = ChunkFileEncodeHeader(chunks, len(cloud), degree, sh_frame, out, true, low, high)
    mem.zero(&out[header_size], size - header_size)
    for chunk in chunks {
        for i in chunk.start ..< chunk.start + chunk.count {
            SplatPack(cloud[i], chunk, out[header_size + i * PACKED_SPLAT_BYTES:][:PACKED_SPLAT_BYTES])
        }
    }
    if degree > 0 {
        per: int = ShPerSplat(degree)
        sh_offset: int = ChunkFileShOffset(header_size, len(cloud), PACKED_SPLAT_BYTES)
        bytes: int = ShPackedBytes(degree)
        for i in 0 ..< len(cloud) {
            ShPackSplat(sh[i * per:][:per], degree, low, high, out[sh_offset + i * bytes:][:bytes])
        }
    }
    return size
}
