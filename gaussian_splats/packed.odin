package splats

// The packed chunk file (version 3 of chunkfile.odin): 17 bytes a splat instead of 64, so a page downloads about a quarter of what the plain file
// holds. Quantised like SPZ, relative to the chunk the splat is in (a chunk's file range is still one byte range, a prefix too):
//   position  3 x u16: the offset from the chunk centre in steps of radius / 32767 (a chunk's radius covers every centre in it)
//   scale     3 x u8:  exp(b / 16 - 10), a step of 6 percent (error at most 3.2 percent of a scale)
//   rotation  u32:     the smallest three components of the quaternion in 10 bits each (range +-1/sqrt 2) and the index of the largest in 2 bits
//   colour    4 x u8:  rgb and opacity as they are
// The harmonics are one byte each (`c * 127 / sh_scale`, `sh_scale` = the largest magnitude of the file, kept in the header), a quarter of
// the half floats of the plain file. A splat comes back with `id` = its place in the file and `normal` recomputed; its covariance is the one of
// the original within the steps above (a reflection, which a flip makes, comes back as the rotation with one axis negated: the same ellipsoid).
//
// Limits: the scale range is exp(-10) .. exp(5.9), a splat outside is clamped; a rotation has 10 bits a component (about 0.1 percent).

import "core:math"

PACKED_SPLAT_BYTES :: 17
@(private = "file")
SCALE_MIN_LOG :: -10.0
@(private = "file")
INV_SQRT2 :: 0.7071067811865476

// A splat in the packed record of `chunk` (centre and radius), into `out` (PACKED_SPLAT_BYTES).
SplatPack :: proc(s: Splat, chunk: Chunk, out: []u8) {
    assert(len(out) >= PACKED_SPLAT_BYTES)
    radius: f32 = max(chunk.radius, 1e-9)
    for k in 0 ..< 3 {
        q: i32 = i32(math.round(math.clamp((s.position[k] - chunk.centre[k]) / radius, -1, 1) * 32767))
        v: u16 = u16(q + 32768)
        out[k * 2], out[k * 2 + 1] = u8(v & 255), u8(v >> 8)
    }
    lengths: [3]f32 = SplatScales(s)
    columns: [3][3]f32
    for j in 0 ..< 3 {
        out[6 + j] = u8(math.clamp(math.round((math.ln(max(lengths[j], 1e-12)) - SCALE_MIN_LOG) * 16), 0, 255))
        columns[j] = s.axes[j] / max(lengths[j], 1e-12)
    }
    // a proper rotation: a reflection has the third column on the wrong side, and an axis sign does not change Sigma = M Mt
    cross: [3]f32 = {columns[0].y * columns[1].z - columns[0].z * columns[1].y, columns[0].z * columns[1].x - columns[0].x * columns[1].z, columns[0].x * columns[1].y - columns[0].y * columns[1].x}
    if dot3(cross, columns[2]) < 0 { columns[0] = -columns[0] }
    // rotation matrix (columns) to quaternion x y z w, by the largest of the four combinations of the diagonal
    m00, m11, m22 := columns[0].x, columns[1].y, columns[2].z
    q: [4]f32 // x y z w
    switch {
    case m00 + m11 + m22 > 0:
        r: f32 = 2 * math.sqrt(1 + m00 + m11 + m22)
        q = {(columns[1].z - columns[2].y) / r, (columns[2].x - columns[0].z) / r, (columns[0].y - columns[1].x) / r, r / 4}
    case m00 >= m11 && m00 >= m22:
        r: f32 = 2 * math.sqrt(1 + m00 - m11 - m22)
        q = {r / 4, (columns[1].x + columns[0].y) / r, (columns[2].x + columns[0].z) / r, (columns[1].z - columns[2].y) / r}
    case m11 >= m22:
        r: f32 = 2 * math.sqrt(1 + m11 - m00 - m22)
        q = {(columns[1].x + columns[0].y) / r, r / 4, (columns[2].y + columns[1].z) / r, (columns[2].x - columns[0].z) / r}
    case:
        r: f32 = 2 * math.sqrt(1 + m22 - m00 - m11)
        q = {(columns[2].x + columns[0].z) / r, (columns[2].y + columns[1].z) / r, r / 4, (columns[0].y - columns[1].x) / r}
    }
    largest: int = 0
    for i in 1 ..< 4 {
        if abs(q[i]) > abs(q[largest]) { largest = i }
    }
    sign: f32 = q[largest] < 0 ? -1 : 1
    packed: u32 = u32(largest) << 30
    shift: u32 = 20
    for i in 0 ..< 4 {
        if i == largest { continue }
        v: i32 = i32(math.round(math.clamp(sign * q[i] / INV_SQRT2, -1, 1) * 511)) + 512
        packed |= u32(v) << shift
        shift -= 10
    }
    out[9], out[10], out[11], out[12] = u8(packed & 255), u8((packed >> 8) & 255), u8((packed >> 16) & 255), u8(packed >> 24)
    out[13], out[14], out[15], out[16] = s.color[0], s.color[1], s.color[2], s.color[3]
}

// The splat of a packed record of `chunk`; `id` is the caller's (the place in the file).
SplatUnpack :: proc(bytes: []u8, chunk: Chunk, id: u32) -> (s: Splat) {
    radius: f32 = max(chunk.radius, 1e-9)
    for k in 0 ..< 3 {
        v: i32 = i32(u16(bytes[k * 2]) | u16(bytes[k * 2 + 1]) << 8) - 32768
        s.position[k] = chunk.centre[k] + f32(v) / 32767 * radius
    }
    packed: u32 = u32(bytes[9]) | u32(bytes[10]) << 8 | u32(bytes[11]) << 16 | u32(bytes[12]) << 24
    largest: int = int(packed >> 30)
    q: [4]f32
    shift: u32 = 20
    sum: f32
    for i in 0 ..< 4 {
        if i == largest { continue }
        q[i] = (f32(i32((packed >> shift) & 1023) - 512) / 511) * INV_SQRT2
        sum += q[i] * q[i]
        shift -= 10
    }
    q[largest] = math.sqrt(max(1 - sum, 0))
    x, y, z, w: f32 = q[0], q[1], q[2], q[3]
    rotation: [3][3]f32 = {
        {1 - 2 * (y * y + z * z), 2 * (x * y + w * z), 2 * (x * z - w * y)},
        {2 * (x * y - w * z), 1 - 2 * (x * x + z * z), 2 * (y * z + w * x)},
        {2 * (x * z + w * y), 2 * (y * z - w * x), 1 - 2 * (x * x + y * y)},
    }
    for j in 0 ..< 3 {
        s.axes[j] = rotation[j] * math.exp(f32(bytes[6 + j]) / 16 + SCALE_MIN_LOG)
    }
    s.color = {bytes[13], bytes[14], bytes[15], bytes[16]}
    s.id = id
    SplatSetNormal(&s)
    return
}

// The largest magnitude of the coefficients: the `sh_scale` of a file (at least a small number, so a flat cloud does not divide by zero).
ShPackScale :: proc(sh: []f16) -> f32 {
    biggest: f32 = 1e-3
    for c in sh {
        biggest = max(biggest, abs(f32(c)))
    }
    return biggest
}

// Coefficients to bytes (and back): `scale` is what 127 stands for.
ShPackBytes :: proc(sh: []f16, scale: f32, out: []u8) {
    assert(len(out) >= len(sh))
    for c, i in sh {
        out[i] = u8(i8(math.clamp(math.round(f32(c) / scale * 127), -127, 127)))
    }
}

ShUnpackBytes :: proc(bytes: []u8, scale: f32, out: []f16) {
    assert(len(out) >= len(bytes))
    for b, i in bytes {
        out[i] = f16(f32(i8(b)) / 127 * scale)
    }
}
