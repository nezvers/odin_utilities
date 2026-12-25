package splats

// Writes a cloud as an SPZ version 4 file (the container `SpzV4Unpack` reads): the inverse of `SpzDecode` + `SplatsFlipZ` (and of `SpzDecodeSh` when
// harmonics are given), so a cloud that was decoded and edited can go back out, and the files other tools (the spz library of Niantic) read.
//
// The caller gives all memory: `SpzV4WriteSizes` says how big `out` and `scratch` have to be. The zstd frames are STORED (raw blocks, with the content
// size and the xxHash64 checksum of a real frame): any zstd reader takes them, but nothing is compressed, so the file is about as big as the plain
// bytes (a version 3 file is gzip). A zstd encoder is not here; this keeps the writer exact and allocation free.
//
// What is lost is what the format has: positions are 24 bit fixed point with `fractional_bits` fractional bits (12 gives 1/4096 up to 2048), scales a
// byte of a log step (1/16), colours a byte, rotations the smallest three components in 10 bits. A splat whose position does not fit is an error,
// not a clamp.
//
// Limits: the splats are written in the order given (the harmonics of splat i are read at `Splat.id`, `ShPerSplat(degree)` half floats a splat, in the
// file's frame as `SpzDecodeSh` gives them); degree 4 harmonics are not written; no extension frames; no antialiasing flag.

import "core:math"

SPZ_V4_FRAME_HEADER :: 10 // magic, descriptor, window descriptor, 4 bytes of content size
SPZ_V4_FRAME_TAIL :: 4 // the checksum

@(private = "file")
spzV4FrameBytes :: proc(content: int) -> int {
    blocks: int = max(1, (content + ZSTD_BLOCK_MAX - 1) / ZSTD_BLOCK_MAX)
    return SPZ_V4_FRAME_HEADER + blocks * 3 + content + SPZ_V4_FRAME_TAIL
}

// The bytes of the file for `count` splats and the bytes of scratch (the largest stream) the writer needs.
SpzV4WriteSizes :: proc(count, sh_degree: int) -> (out_bytes, scratch_bytes: int, ok: bool) {
    dimension: int = spzDimension(sh_degree)
    if count < 0 || count > SPZ_V4_MAX_COUNT || dimension < 0 || sh_degree > 3 { return }
    sizes: [6]int = {count * 9, count, count * 3, count * 3, count * 4, count * dimension * 3}
    streams: int = 5 if dimension == 0 else 6
    out_bytes = SPZ_V4_HEADER_BYTES + streams * 16
    for k in 0 ..< streams {
        out_bytes += spzV4FrameBytes(sizes[k])
        scratch_bytes = max(scratch_bytes, sizes[k])
    }
    return out_bytes, scratch_bytes, true
}

// The splat as the file keeps it: z mirrored (the file's frame is right, up, back).
@(private = "file")
spzFileAxes :: proc(s: Splat) -> (axes: [3][3]f32) {
    axes = s.axes
    for &a in axes { a.z = -a.z }
    return
}

@(private = "file")
spzByte :: proc(value: f32) -> u8 {
    return u8(math.clamp(math.round(value), 0, 255))
}

// The rotation of the axes (columns of R times the scales) as a quaternion w, x, y, z; a mirror is turned into a rotation by negating the third
// column, which leaves Sigma as it was.
@(private = "file")
spzQuaternion :: proc(axes: [3][3]f32) -> [4]f32 {
    c: [3][3]f32 = axes
    for j in 0 ..< 3 {
        length: f32 = math.sqrt(c[j].x * c[j].x + c[j].y * c[j].y + c[j].z * c[j].z)
        if length < 1e-12 { return {1, 0, 0, 0} }
        c[j] /= length
    }
    determinant: f32 = c[0].x * (c[1].y * c[2].z - c[1].z * c[2].y) - c[0].y * (c[1].x * c[2].z - c[1].z * c[2].x) + c[0].z * (c[1].x * c[2].y - c[1].y * c[2].x)
    if determinant < 0 { c[2] = -c[2] }
    // r[row][column] of the matrix whose columns are c
    r00, r10, r20: f32 = c[0].x, c[0].y, c[0].z
    r01, r11, r21: f32 = c[1].x, c[1].y, c[1].z
    r02, r12, r22: f32 = c[2].x, c[2].y, c[2].z
    trace: f32 = r00 + r11 + r22
    w, x, y, z: f32
    if trace > 0 {
        s: f32 = 2 * math.sqrt(trace + 1)
        w, x, y, z = s / 4, (r21 - r12) / s, (r02 - r20) / s, (r10 - r01) / s
    } else if r00 > r11 && r00 > r22 {
        s: f32 = 2 * math.sqrt(1 + r00 - r11 - r22)
        w, x, y, z = (r21 - r12) / s, s / 4, (r01 + r10) / s, (r02 + r20) / s
    } else if r11 > r22 {
        s: f32 = 2 * math.sqrt(1 + r11 - r00 - r22)
        w, x, y, z = (r02 - r20) / s, (r01 + r10) / s, s / 4, (r12 + r21) / s
    } else {
        s: f32 = 2 * math.sqrt(1 + r22 - r00 - r11)
        w, x, y, z = (r10 - r01) / s, (r02 + r20) / s, (r12 + r21) / s, s / 4
    }
    return {w, x, y, z}
}

// The four bytes of a rotation in the smallest three form: the index of the largest component in the top 2 bits, then the others (w, z, y, x
// order, the largest left out) as a sign and 9 bits of magnitude, 10 bits each.
@(private = "file")
spzPackRotation :: proc(q: [4]f32) -> u32 {
    xyzw: [4]f32 = {q.y, q.z, q.w, q.x}
    largest: int = 0
    for k in 1 ..< 4 {
        if abs(xyzw[k]) > abs(xyzw[largest]) { largest = k }
    }
    sign: f32 = -1 if xyzw[largest] < 0 else 1 // q and -q are the same rotation: the largest is kept positive
    word: u32 = u32(largest) << 30
    shift: uint = 0
    for k := 3; k >= 0; k -= 1 {
        if k == largest { continue }
        value: f32 = xyzw[k] * sign
        magnitude: u32 = u32(min(511, math.round(abs(value) / (math.SQRT_TWO / 2) * 511)))
        negative: u32 = 1 if value < 0 else 0
        word |= (magnitude | negative << 9) << shift
        shift += 10
    }
    return word
}

// Writes one stored zstd frame of `data` at the start of `out`; returns its size.
@(private = "file")
spzWriteFrame :: proc(out: []u8, data: []u8) -> int {
    size: u32 = u32(len(data))
    header: [SPZ_V4_FRAME_HEADER]u8 = {0x28, 0xb5, 0x2f, 0xfd, 0x84, 0x38, u8(size), u8(size >> 8), u8(size >> 16), u8(size >> 24)}
    // descriptor 0x84: a 4 byte content size and a checksum; window descriptor 0x38: a window of 128 KiB, the block size of the raw blocks
    copy(out, header[:])
    at: int = SPZ_V4_FRAME_HEADER
    offset: int = 0
    for {
        piece: int = min(ZSTD_BLOCK_MAX, len(data) - offset)
        last: bool = offset + piece == len(data)
        block: u32 = u32(piece) << 3 | (1 if last else 0) // raw block (type 0)
        out[at], out[at + 1], out[at + 2] = u8(block), u8(block >> 8), u8(block >> 16)
        at += 3
        copy(out[at:][:piece], data[offset:][:piece])
        at += piece
        offset += piece
        if last { break }
    }
    checksum: u32 = u32(XxHash64(data))
    out[at], out[at + 1], out[at + 2], out[at + 3] = u8(checksum), u8(checksum >> 8), u8(checksum >> 16), u8(checksum >> 24)
    return at + 4
}

// Writes `splats` as an SPZ version 4 file into `out`; returns the bytes written. `sh` holds `ShPerSplat(sh_degree)` numbers a splat (indexed by
// `Splat.id`, nil for degree 0). False when a buffer is too small, a position does not fit `fractional_bits`, or the harmonics are too few.
SpzV4Write :: proc(splats: []Splat, sh: []f16, sh_degree, fractional_bits: int, scratch, out: []u8) -> (n: int, ok: bool) {
    count: int = len(splats)
    out_bytes, scratch_bytes := SpzV4WriteSizes(count, sh_degree) or_return
    if len(out) < out_bytes || len(scratch) < scratch_bytes || fractional_bits < 0 || fractional_bits > 23 { return }
    dimension: int = spzDimension(sh_degree)
    per: int = ShPerSplat(sh_degree) if sh_degree > 0 else 0
    if sh_degree > 0 {
        for s in splats {
            if (int(s.id) + 1) * per > len(sh) { return }
        }
    }
    streams: int = 5 if dimension == 0 else 6
    sizes: [6]int = {count * 9, count, count * 3, count * 3, count * 4, count * dimension * 3}
    header: [8]u32 = {SPZ_MAGIC, 4, u32(count), u32(sh_degree) | u32(fractional_bits) << 8 | u32(streams) << 24, SPZ_V4_HEADER_BYTES, 0, 0, 0}
    copy(out[:SPZ_V4_HEADER_BYTES], (^[SPZ_V4_HEADER_BYTES]u8)(&header)[:])
    scale: f32 = f32(int(1) << uint(fractional_bits))
    limit: f32 = 8388607
    at: int = SPZ_V4_HEADER_BYTES + streams * 16 // the frames follow the table
    for k in 0 ..< streams {
        data: []u8 = scratch[:sizes[k]]
        switch k {
        case 0:
            for s, i in splats {
                position: [3]f32 = {s.position.x, s.position.y, -s.position.z}
                for j in 0 ..< 3 {
                    fixed: f32 = math.round(position[j] * scale)
                    if !(abs(fixed) <= limit) { return 0, false } // also a NaN
                    value: u32 = u32(i32(fixed)) & 0xffffff
                    data[(i * 3 + j) * 3], data[(i * 3 + j) * 3 + 1], data[(i * 3 + j) * 3 + 2] = u8(value), u8(value >> 8), u8(value >> 16)
                }
            }
        case 1:
            for s, i in splats { data[i] = s.color.a }
        case 2:
            for s, i in splats {
                for j in 0 ..< 3 {
                    dc: f32 = (f32(s.color[j]) / 255 - 0.5) / SH_C0
                    data[i * 3 + j] = spzByte((dc * SPZ_COLOR_SCALE + 0.5) * 255)
                }
            }
        case 3:
            for s, i in splats {
                lengths: [3]f32 = SplatScales(s)
                for j in 0 ..< 3 { data[i * 3 + j] = spzByte((math.ln(max(lengths[j], 1e-12)) + 10) * 16) }
            }
        case 4:
            for s, i in splats {
                word: u32 = spzPackRotation(spzQuaternion(spzFileAxes(s)))
                data[i * 4], data[i * 4 + 1], data[i * 4 + 2], data[i * 4 + 3] = u8(word), u8(word >> 8), u8(word >> 16), u8(word >> 24)
            }
        case 5:
            // `SpzDecodeSh` puts the channels in blocks, the file keeps the three channels of one coefficient together
            for s, i in splats {
                for j in 0 ..< dimension {
                    for channel in 0 ..< 3 {
                        value: f32 = f32(sh[int(s.id) * per + channel * dimension + j])
                        data[(i * dimension + j) * 3 + channel] = spzByte(value * 128 + 128)
                    }
                }
            }
        }
        written: int = spzWriteFrame(out[at:], data)
        entry: [2]u64 = {u64(written), u64(len(data))}
        copy(out[SPZ_V4_HEADER_BYTES + k * 16:][:16], (^[16]u8)(&entry)[:])
        at += written
    }
    return at, true
}
