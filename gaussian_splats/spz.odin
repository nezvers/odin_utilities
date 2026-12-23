package splats

// Niantic's SPZ (null3D `spz.ts`, the spz library): a gzip stream whose plain bytes are a 16 byte header and the arrays of every splat one after
// the other: positions, alphas, colours, scales, rotations, then the harmonics. This reads the PLAIN bytes (the caller gunzips: `core:compress/gzip`
// allocates, so it stays out of the library, see tool/inspect); the library allocates nothing. Versions 1 to 3 (version 4 is a zstd container, which
// Odin has no decoder for).
//
// Values: positions 24 bit fixed point (version 1: half floats), alpha and colour bytes (colour = 0.5 + SH_C0 * dc, dc from the byte with the
// 0.15 scale, kept as the encoded value like `PlyDecode`), scales exp(byte / 16 - 10), rotations three components with w from the unit length
// (versions 1, 2) or the smallest three form (version 3).
//
// The frame is right, up, BACK (like glTF), ours is right, up, forward: mirror z (`SplatsFlipZ`, `ShFrameFlipZ`) before drawing.
//
// Limits: plain bytes of version 1 to 3 only; harmonics up to degree 3 (a degree 4 file decodes without them); the count is checked against the
// bytes, not against a size limit.

import "core:math"
import "core:mem"

SPZ_MAGIC :: 0x5053474e // "NGSP"
SPZ_HEADER_BYTES :: 16
SPZ_COLOR_SCALE :: 0.15

SpzHeader :: struct {
    version:         int,
    count:           int,
    sh_degree:       int,
    fractional_bits: int,
    flags:           int,
}

// Coefficients per channel of a degree (the stored one: degree 4 has 24).
@(private = "file")
spzDimension :: proc(degree: int) -> int {
    switch degree {
    case 0: return 0
    case 1: return 3
    case 2: return 8
    case 3: return 15
    case 4: return 24
    }
    return -1
}

// Reads the header of plain SPZ bytes; not ok for another file, another version, or one cut short.
SpzReadHeader :: proc(plain: []u8) -> (header: SpzHeader, ok: bool) {
    if len(plain) < SPZ_HEADER_BYTES { return }
    fields: [3]u32
    mem.copy(&fields, raw_data(plain), 12)
    if fields[0] != SPZ_MAGIC || fields[1] < 1 || fields[1] > 3 { return }
    header = {version = int(fields[1]), count = int(fields[2]), sh_degree = int(plain[12]), fractional_bits = int(plain[13]), flags = int(plain[14])}
    dimension: int = spzDimension(header.sh_degree)
    if dimension < 0 { return }
    return header, len(plain) >= SPZ_HEADER_BYTES + header.count * spzBytesPerSplat(header)
}

@(private = "file")
spzBytesPerSplat :: proc(h: SpzHeader) -> int {
    position: int = 6 if h.version == 1 else 9
    rotation: int = 4 if h.version >= 3 else 3
    return position + 1 + 3 + 3 + rotation + spzDimension(h.sh_degree) * 3
}

// Number of splats (0 when the bytes are no SPZ this reader takes).
SpzCount :: proc(plain: []u8) -> int {
    header, ok := SpzReadHeader(plain)
    return header.count if ok else 0
}

// The degree of the harmonics the file holds that `SpzDecodeSh` can read (0..3; a degree 4 file gives 0).
SpzShDegree :: proc(plain: []u8) -> int {
    header, ok := SpzReadHeader(plain)
    if !ok || header.sh_degree > 3 { return 0 }
    return header.sh_degree
}

@(private = "file")
spzHalf :: proc(bits: u16) -> f32 {
    return f32(transmute(f16)bits)
}

@(private = "file")
spzSigned24 :: proc(b: []u8) -> i32 {
    value: i32 = i32(b[0]) | i32(b[1]) << 8 | i32(b[2]) << 16
    if value & 0x800000 != 0 { value |= i32(-16777216) } // sign extend from bit 23
    return value
}

// A quaternion (w, x, y, z) from a splat's rotation bytes.
@(private = "file")
spzRotation :: proc(b: []u8, version: int) -> [4]f32 {
    xyzw: [4]f32
    if version >= 3 {
        word: u32 = u32(b[0]) | u32(b[1]) << 8 | u32(b[2]) << 16 | u32(b[3]) << 24
        largest: u32 = word >> 30
        rest: u32 = word & 0x3fffffff
        sum: f32 = 0
        // the stored components come in the order w, z, y, x with the largest left out
        for k := 3; k >= 0; k -= 1 {
            if u32(k) == largest { continue }
            magnitude: u32 = rest & 0x1ff
            negative: u32 = (rest >> 9) & 1
            rest >>= 10
            value: f32 = (-1.0 if negative == 1 else 1.0) * math.SQRT_TWO / 2 * f32(magnitude) / 511
            xyzw[k] = value
            sum += value * value
        }
        xyzw[largest] = math.sqrt(max(0, 1 - sum))
    } else {
        sum: f32 = 0
        for k in 0 ..< 3 {
            value: f32 = f32(b[k]) / 127.5 - 1
            xyzw[k] = value
            sum += value * value
        }
        xyzw[3] = math.sqrt(max(0, 1 - sum))
    }
    return {xyzw[3], xyzw[0], xyzw[1], xyzw[2]}
}

// Reads the splats of plain SPZ bytes into `out` (stops at the end of `out`) and returns how many were read. `Splat.id` is the place in the file.
SpzDecode :: proc(plain: []u8, out: []Splat) -> (n: int, ok: bool) {
    header: SpzHeader
    header, ok = SpzReadHeader(plain)
    if !ok { return }
    count: int = header.count
    n = min(count, len(out))
    position_bytes: int = 6 if header.version == 1 else 9
    rotation_bytes: int = 4 if header.version >= 3 else 3
    positions: []u8 = plain[SPZ_HEADER_BYTES:]
    alphas: []u8 = positions[count * position_bytes:]
    colours: []u8 = alphas[count:]
    scales: []u8 = colours[count * 3:]
    rotations: []u8 = scales[count * 3:]
    fixed: f32 = 1.0 / f32(int(1) << uint(header.fractional_bits))
    for i in 0 ..< n {
        position: [3]f32
        for k in 0 ..< 3 {
            at: int = (i * 3 + k) * (position_bytes / 3)
            if header.version == 1 {
                position[k] = spzHalf(u16(positions[at]) | u16(positions[at + 1]) << 8)
            } else {
                position[k] = f32(spzSigned24(positions[at:][:3])) * fixed
            }
        }
        scale: [3]f32
        for k in 0 ..< 3 { scale[k] = math.exp(f32(scales[i * 3 + k]) / 16 - 10) }
        color: [4]u8
        for k in 0 ..< 3 {
            dc: f32 = (f32(colours[i * 3 + k]) / 255 - 0.5) / SPZ_COLOR_SCALE
            color[k] = u8(math.clamp(dc * SH_C0 + 0.5, 0, 1) * 255 + 0.5)
        }
        color[3] = alphas[i]
        out[i] = SplatMake(position[:], scale[:], color, spzRotation(rotations[i * rotation_bytes:][:rotation_bytes], header.version))
        out[i].id = u32(i)
    }
    return n, true
}

// The harmonics of the file (bands 1 to `degree`) into `sh`, `ShPerSplat(degree)` half floats a splat in file order, channel after channel as
// the `.ply` has them (the file stores them coefficient after coefficient, each with its three channels). Returns the degree, 0 when the file
// has none, has degree 4 or `sh` is too short.
SpzDecodeSh :: proc(plain: []u8, sh: []f16) -> int {
    header, ok := SpzReadHeader(plain)
    degree: int = SpzShDegree(plain)
    if !ok || degree == 0 || len(sh) < header.count * ShPerSplat(degree) { return 0 }
    position_bytes: int = 6 if header.version == 1 else 9
    rotation_bytes: int = 4 if header.version >= 3 else 3
    count: int = header.count
    stored: []u8 = plain[SPZ_HEADER_BYTES + count * (position_bytes + 1 + 3 + 3 + rotation_bytes):]
    dimension: int = spzDimension(degree)
    per: int = ShPerSplat(degree)
    for i in 0 ..< count {
        for j in 0 ..< dimension {
            for channel in 0 ..< 3 {
                value: f32 = (f32(stored[(i * dimension + j) * 3 + channel]) - 128) / 128
                sh[i * per + channel * dimension + j] = f16(value)
            }
        }
    }
    return degree
}
