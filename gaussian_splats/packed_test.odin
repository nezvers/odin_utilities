#+build !js
package splats

import "core:math"
import "core:math/rand"
import "core:testing"

// Splats with every rotation and uneven scales (the plain random cloud is round and unturned, which hides a wrong rotation).
@(private = "file")
turned_cloud :: proc(n: int, seed: u64) -> [dynamic]Splat {
    state: rand.Default_Random_State = rand.create(seed)
    gen: rand.Generator = rand.default_random_generator(&state)
    out: [dynamic]Splat
    for _ in 0 ..< n {
        p: [3]f32 = {rand.float32_range(-8, 8, gen), rand.float32_range(0, 4, gen), rand.float32_range(-8, 8, gen)}
        scale: [3]f32 = {rand.float32_range(0.01, 0.3, gen), rand.float32_range(0.01, 0.3, gen), rand.float32_range(0.005, 0.05, gen)}
        q: [4]f32 = {rand.float32_range(-1, 1, gen), rand.float32_range(-1, 1, gen), rand.float32_range(-1, 1, gen), rand.float32_range(-1, 1, gen)}
        append(&out, SplatMake(p[:], scale[:], {u8(rand.int_max(256, gen)), u8(rand.int_max(256, gen)), u8(rand.int_max(256, gen)), u8(rand.int_max(256, gen))}, q))
    }
    return out
}

// Sigma = M Mt of a splat, and its largest entry (the yardstick of the error: a scale step of 6 percent changes Sigma by up to 13 percent of the entry it touches).
@(private = "file")
sigma_of :: proc(s: Splat) -> (sigma: [3][3]f32, largest: f32) {
    for i in 0 ..< 3 {
        for j in 0 ..< 3 {
            for k in 0 ..< 3 {
                sigma[i][j] += s.axes[k][i] * s.axes[k][j]
            }
        }
        largest = max(largest, sigma[i][i])
    }
    return
}

@(private = "file")
same_splat :: proc(a, b: Splat, chunk: Chunk) -> (position_error, sigma_error: f32) {
    for k in 0 ..< 3 {
        position_error = max(position_error, abs(a.position[k] - b.position[k]) / max(chunk.radius, 1e-9))
    }
    sa, largest := sigma_of(a)
    sb, _ := sigma_of(b)
    for i in 0 ..< 3 {
        for j in 0 ..< 3 {
            sigma_error = max(sigma_error, abs(sa[i][j] - sb[i][j]) / largest)
        }
    }
    return
}

@(test)
packed_splats_keep_position_shape_and_colour :: proc(t: ^testing.T) {
    cloud: [dynamic]Splat = turned_cloud(8000, 31)
    defer delete(cloud)
    reflected: [dynamic]Splat
    defer delete(reflected)
    append(&reflected, ..cloud[:])
    SplatsFlipY(reflected[:]) // a mirror: the rotation of the packed record is made proper by an axis sign, which Sigma does not see
    for kind in 0 ..< 2 {
        source: []Splat = cloud[:] if kind == 0 else reflected[:]
        chunks: [CHUNKS_MAX]Chunk
        count: int = ChunksBuild(source, chunks[:], 1000)
        worst_position, worst_sigma: f32
        record: [PACKED_SPLAT_BYTES]u8
        for c in chunks[:count] {
            for i in c.start ..< c.start + c.count {
                SplatPack(source[i], c, record[:])
                back: Splat = SplatUnpack(record[:], c, u32(i))
                position_error, sigma_error := same_splat(source[i], back, c)
                worst_position, worst_sigma = max(worst_position, position_error), max(worst_sigma, sigma_error)
                testing.expect_value(t, back.color, source[i].color)
                testing.expect_value(t, back.id, u32(i))
            }
        }
        // a step of radius / 32767, half of it is the rounding
        testing.expect(t, worst_position < 1.0 / 32767, "the position is within a step of the chunk")
        // scales are 6 percent steps (3.2 percent at most off each): Sigma entries move by about twice that
        testing.expect(t, worst_sigma < 0.08, "the covariance is the original within the scale steps")
    }
}

@(test)
packed_harmonics_are_within_a_byte_and_a_nibble_step :: proc(t: ^testing.T) {
    for degree in 1 ..= 3 {
        per: int = ShPerSplat(degree)
        splats_n :: 20
        sh: [splats_n * 45]f16
        for i in 0 ..< splats_n * per {
            // band 1 up to 1.7, the higher bands much smaller, as in a real file
            k: int = (i % per) % (per / 3)
            amplitude: f32 = 1.7 if k < 3 else 0.2
            sh[i] = f16(amplitude * math.sin(f32(i) * 0.7))
        }
        low, high := ShPackScales(sh[:splats_n * per], degree)
        testing.expect(t, abs(low - 1.7) < 0.05, "the first scale is the largest band 1 magnitude")
        testing.expect(t, degree == 1 || abs(high - 0.2) < 0.01, "the second is the largest of the higher bands")
        expected_bytes: [4]int = {0, 9, 17, 27}
        testing.expect_value(t, ShPackedBytes(degree), expected_bytes[degree])
        bytes: [27]u8
        back: [45]f16
        for splat in 0 ..< splats_n {
            ShPackSplat(sh[splat * per:][:per], degree, low, high, bytes[:])
            ShUnpackSplat(bytes[:ShPackedBytes(degree)], degree, low, high, back[:])
            for i in 0 ..< per {
                k: int = i % (per / 3)
                step: f32 = low / 127 / 2 if k < 3 else high / 7 / 2
                testing.expect(t, abs(f32(sh[splat * per + i]) - f32(back[i])) <= step + 2e-3, "a coefficient is rounded to the step of its band")
            }
        }
    }
}

@(test)
packed_file_is_less_than_half_the_size_and_its_header_says_so :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    cloud: [dynamic]Splat = turned_cloud(9000, 5)
    chunks: [CHUNKS_MAX]Chunk
    count: int = ChunksBuild(cloud[:], chunks[:], 2000)
    per: int = ShPerSplat(2)
    sh: []f16 = make([]f16, len(cloud) * per)
    for i in 0 ..< len(sh) { sh[i] = f16(0.3 * math.sin(f32(i))) }
    size: int = ChunkFilePackedSize(count, len(cloud), 2)
    file: []u8 = make([]u8, size)
    testing.expect_value(t, ChunkFileEncodePacked(chunks[:count], cloud[:], sh, 2, ShFrameMake(), file), size)
    plain: int = ChunkFileShOffset(ChunkFileDataOffset(count), len(cloud)) + len(sh) * size_of(f16)
    // 17 + 24 bytes a splat against 64 + 48 (the harmonics are most of what is left); without harmonics 17 against 64
    testing.expect(t, size * 5 < plain * 2, "under 40 percent of the plain file")
    testing.expect_value(t, size, ChunkFileShOffset(ChunkFileDataOffset(count), len(cloud), PACKED_SPLAT_BYTES) + len(cloud) * ShPackedBytes(2))
    testing.expect(t, ChunkFilePackedSize(count, len(cloud), 0) * 3 < ChunkFileDataOffset(count) + len(cloud) * size_of(Splat), "a quarter without harmonics")

    back: [CHUNKS_MAX]Chunk
    rows: [][COVERAGE_STEPS]f32 = make([][COVERAGE_STEPS]f32, CHUNKS_MAX)
    info, ok := ChunkFileDecodeHeader(file, back[:], rows)
    testing.expect(t, ok && info.packed && info.sh_degree == 2 && info.splat_count == len(cloud) && info.chunk_count == count)
    testing.expect(t, abs(info.sh_scale - 0.3) < 0.01 && abs(info.sh_scale_high - 0.3) < 0.01, "the scales of the coefficients are in the header")
    testing.expect_value(t, info.sh_offset, ChunkFileShOffset(info.data_offset, len(cloud), PACKED_SPLAT_BYTES))
    // a plain file's header says it is not packed
    plain_header: []u8 = make([]u8, ChunkFileDataOffset(count))
    ChunkFileEncodeHeader(chunks[:count], len(cloud), 0, ShFrameMake(), plain_header)
    info, ok = ChunkFileDecodeHeader(plain_header, back[:], rows)
    testing.expect(t, ok && !info.packed)
}

@(test)
stream_unpacks_what_it_reads :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    cloud: [dynamic]Splat = turned_cloud(12000, 9)
    chunks: [CHUNKS_MAX]Chunk
    count: int = ChunksBuild(cloud[:], chunks[:], 3000)
    per: int = ShPerSplat(3)
    sh: []f16 = make([]f16, len(cloud) * per)
    for i in 0 ..< len(cloud) {
        for k in 0 ..< per { sh[i * per + k] = f16(0.01 * f32(i % 100) + 0.02 * f32(k % 15)) }
    }
    file: MemoryFile
    file.bytes = make([]u8, ChunkFilePackedSize(count, len(cloud), 3))
    ChunkFileEncodePacked(chunks[:count], cloud[:], sh, 3, ShFrameMake(), file.bytes)

    rows: [][COVERAGE_STEPS]f32 = make([][COVERAGE_STEPS]f32, CHUNKS_MAX)
    read_chunks: [CHUNKS_MAX]Chunk
    info, ok := ChunkFileDecodeHeader(file.bytes, read_chunks[:], rows)
    testing.expect(t, ok && info.packed)

    pool: []Splat = make([]Splat, 2 * STREAM_BLOCK)
    next: []i32 = make([]i32, 2)
    first, last: []i32 = make([]i32, count), make([]i32, count)
    loaded, stamp: []u32 = make([]u32, count), make([]u32, count)
    stream: Stream
    StreamInit(&stream, read_chunks[:count], info.data_offset, pool, next, first, last, loaded, stamp)
    sh_pool: []f16 = make([]f16, len(pool) * per)
    dirty: []bool = make([]bool, 2)
    StreamEnableSh(&stream, 3, info.sh_offset, sh_pool, dirty)
    StreamEnablePacked(&stream, make([]u8, STREAM_BLOCK * (PACKED_SPLAT_BYTES + ShPackedBytes(3))), info.sh_scale, info.sh_scale_high)

    budget: int = 1 << 30
    // 700 splats cross no block edge, 5000 do (the chunks are 3 000 and more, a block is 4 096)
    testing.expect_value(t, StreamFetch(&stream, 1, 700, 1, memoryRead, &file, &budget), 700)
    testing.expect_value(t, budget, (1 << 30) - 700 * (PACKED_SPLAT_BYTES + ShPackedBytes(3)))
    c: Chunk = read_chunks[1]
    for i in 0 ..< 700 {
        position_error, sigma_error := same_splat(cloud[c.start + i], pool[i], c)
        testing.expect(t, position_error < 1.0 / 32767 && sigma_error < 0.08, "the pool holds the splat of the file")
        testing.expect_value(t, pool[i].id, u32(c.start + i))
        for k in 0 ..< per {
            want: f32 = f32(sh[(c.start + i) * per + k])
            step: f32 = info.sh_scale / 254 if k % (per / 3) < 3 else info.sh_scale_high / 14
            testing.expect(t, abs(f32(sh_pool[i * per + k]) - want) <= step + 2e-3, "the coefficients come back within the step of their band")
        }
    }
    testing.expect(t, StreamTakeDirty(&stream, 0))
    // a read that is not there yet gives the block back, as for the plain file
    file.fail = 1
    testing.expect_value(t, StreamFetch(&stream, 0, 100, 2, memoryRead, &file, &budget), 0)
    file.fail = 0
    testing.expect_value(t, StreamFetch(&stream, 0, 100, 2, memoryRead, &file, &budget), 100)
}
