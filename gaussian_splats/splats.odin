package splats

// Gaussian splats on the CPU: the `.splat` stream (32 bytes a splat), the factored covariance of
// rendering/docs/SPLATS_DCSPLAT.md and the import cleanups (drop, fit, crop, flip, level, order by importance).
// Nothing allocates: the caller gives every buffer. Imports nothing but `core`.
//
// Limits: the `.splat` stream is read here and the trainer `.ply` in ply.odin (no SPZ or glTF), colour is the band 0 colour (the harmonics are in sh.odin, outside `Splat`).

import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:mem"
import "core:slice"

SPLAT_RECORD_BYTES :: 32
OPACITY_FLOOR :: 1.0 / 64.0
LEVEL_MIN_INLIERS :: 0.01

// One splat as the renderers want it: Sigma = M * Mt, `axes[j]` is column j of M (the splat's axes scaled by their
// standard deviations), so projecting a splat is three matrix times vector products and no 3x3 products.
Splat :: struct {
    position: [3]f32,
    color:    [4]u8,       // rgb and opacity, not premultiplied
    axes:     [3][3]f32,
    id:       u32,         // the splat's number in the file: its spherical harmonics (sh.odin) stay in file order whatever order the splats are in now
    normal:   [3]f16,      // shortest axis, scaled by flatness (0 round .. 1 flat disc): relighting; half floats make room for `id`
}
#assert(size_of(Splat) == 64)

Import_Options :: struct {
    min_opacity: f32,      // drop splats at or under this opacity
    max_scale:   f32,      // drop splats whose largest axis is over this fraction of fit_size (a giant costs the most fill)
    keep_radius: f32,      // drop splats farther than this many fit_size units from the centre
    fit_size:    f32,      // the 85th percentile of the distance to the centre becomes this
}

IMPORT_DEFAULTS :: Import_Options{min_opacity = OPACITY_FLOOR, max_scale = 0.25, keep_radius = 2.5, fit_size = 3}

// How many whole records a byte stream holds.
SplatCount :: proc(bytes: []u8) -> int {
    return len(bytes) / SPLAT_RECORD_BYTES
}

// Reads the records of a `.splat` stream (position f32 x3, scale f32 x3, rgba u8 x4, rotation u8 x4 as (w, x, y, z) biased by 128)
// into `out` and returns how many were read: it stops at the end of `out` instead of growing.
SplatDecode :: proc(bytes: []u8, out: []Splat) -> int {
    n: int = min(SplatCount(bytes), len(out))
    for i in 0 ..< n {
        record: []u8 = bytes[i * SPLAT_RECORD_BYTES:][:SPLAT_RECORD_BYTES]
        floats: [6]f32
        mem.copy(&floats, raw_data(record), 24)
        rotation: [4]f32
        for k in 0 ..< 4 {
            rotation[k] = (f32(record[28 + k]) - 128) / 128
        }
        out[i] = SplatMake(floats[0:3], floats[3:6], {record[24], record[25], record[26], record[27]}, rotation)
        out[i].id = u32(i)
    }
    return n
}

// Builds a splat from its position, the standard deviations along its axes and a rotation quaternion (w, x, y, z; normalised here,
// a zero quaternion means no rotation).
SplatMake :: proc(position: []f32, scale: []f32, color: [4]u8, rotation: [4]f32) -> Splat {
    q: [4]f32 = rotation
    length: f32 = math.sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w)
    if length < 1e-12 {
        q = {1, 0, 0, 0}
    } else {
        q /= length
    }
    w, x, y, z: f32 = q.x, q.y, q.z, q.w
    s: Splat
    s.position = {position[0], position[1], position[2]}
    s.color = color
    s.axes[0] = {1 - 2 * (y * y + z * z), 2 * (x * y + w * z), 2 * (x * z - w * y)} * scale[0]
    s.axes[1] = {2 * (x * y - w * z), 1 - 2 * (x * x + z * z), 2 * (y * z + w * x)} * scale[1]
    s.axes[2] = {2 * (x * z + w * y), 2 * (y * z - w * x), 1 - 2 * (x * x + y * y)} * scale[2]
    SplatSetNormal(&s)
    return s
}

// The normal from the axes: the shortest axis (unit length) times 1 - shortest / middle. Recomputed after anything that changes the
// shape; a rotation or flip can turn `normal` along instead.
SplatSetNormal :: proc(s: ^Splat) {
    lengths: [3]f32 = SplatScales(s^)
    shortest: int = 0
    for j in 1 ..< 3 {
        if lengths[j] < lengths[shortest] {
            shortest = j
        }
    }
    sorted: [3]f32 = lengths
    slice.sort(sorted[:])
    if lengths[shortest] <= 0 {
        s.normal = {}
        return
    }
    flat: f32 = math.clamp(1 - sorted[0] / max(sorted[1], 1e-12), 0, 1)
    n: [3]f32 = s.axes[shortest] / lengths[shortest] * flat
    s.normal = {f16(n.x), f16(n.y), f16(n.z)}
}

// The normal as floats (half float precision).
SplatNormal :: proc(s: Splat) -> [3]f32 {
    return {f32(s.normal.x), f32(s.normal.y), f32(s.normal.z)}
}

// Standard deviation along each of the three axes.
SplatScales :: proc(s: Splat) -> [3]f32 {
    return {math.sqrt(dot3(s.axes[0], s.axes[0])), math.sqrt(dot3(s.axes[1], s.axes[1])), math.sqrt(dot3(s.axes[2], s.axes[2]))}
}

// How much a splat matters on screen: opacity times the area of its two largest axes. Drawing the splats in this order makes a prefix
// of them the cheapest level of detail there is.
SplatImportance :: proc(s: Splat) -> f32 {
    scales: [3]f32 = SplatScales(s)
    slice.sort(scales[:])
    return f32(s.color.a) / 255 * scales[1] * scales[2]
}

// Sorts most important first (see SplatImportance).
SplatsOrder :: proc(splats: []Splat) {
    slice.sort_by(splats, proc(a, b: Splat) -> bool {
        return SplatImportance(a) > SplatImportance(b)
    })
}

// Drops what is not worth its fill, moves the median to the origin and scales the scene so the 85th percentile of the distance to the
// centre is `fit_size` (robust against floaters), then drops the far background and the giants. Keeps the order of the survivors and
// returns how many there are (the front of `splats`). `scratch` needs one f32 per splat. A scene with no spread is left alone.
SplatsImport :: proc(splats: []Splat, scratch: []f32, options: Import_Options = IMPORT_DEFAULTS) -> int {
    assert(len(scratch) >= len(splats))
    n: int = splats_keep(splats, proc(s: Splat, o: Import_Options) -> bool {
            return f32(s.color.a) / 255 > o.min_opacity
        }, options)
    if n == 0 {
        return 0
    }
    centre: [3]f32
    for axis in 0 ..< 3 {
        for i in 0 ..< n {
            scratch[i] = splats[i].position[axis]
        }
        slice.sort(scratch[:n])
        centre[axis] = scratch[n / 2]
    }
    for i in 0 ..< n {
        splats[i].position -= centre
        scratch[i] = math.sqrt(dot3(splats[i].position, splats[i].position))
    }
    slice.sort(scratch[:n])
    spread: f32 = scratch[int(0.85 * f32(n - 1))]
    if spread <= 0 {
        return n
    }
    k: f32 = options.fit_size / spread
    for i in 0 ..< n {
        splats[i].position *= k
        for j in 0 ..< 3 {
            splats[i].axes[j] *= k
        }
    }
    return splats_keep(splats[:n], proc(s: Splat, o: Import_Options) -> bool {
            scales: [3]f32 = SplatScales(s)
            return math.sqrt(dot3(s.position, s.position)) < o.fit_size * o.keep_radius && max(scales[0], scales[1], scales[2]) < o.fit_size * o.max_scale
        }, options)
}

@(private)
splats_keep :: proc(splats: []Splat, keep: proc(s: Splat, o: Import_Options) -> bool, options: Import_Options) -> int {
    n: int = 0
    for i in 0 ..< len(splats) {
        if keep(splats[i], options) {
            splats[n] = splats[i]
            n += 1
        }
    }
    return n
}

// Mirrors y (most captures are y down). Sigma becomes F Sigma F, so the axes and the normal flip with the position.
SplatsFlipY :: proc(splats: []Splat) {
    for &s in splats {
        s.position.y = -s.position.y
        s.normal.y = -s.normal.y
        for j in 0 ..< 3 {
            s.axes[j].y = -s.axes[j].y
        }
    }
}

// Mirrors z (SPZ and glTF are right, up, back; the renderers here look along +z). Same rule as the y flip.
SplatsFlipZ :: proc(splats: []Splat) {
    for &s in splats {
        s.position.z = -s.position.z
        s.normal.z = -s.normal.z
        for j in 0 ..< 3 {
            s.axes[j].z = -s.axes[j].z
        }
    }
}

// Turns the scene about the origin: positions, axes and normals (Sigma becomes R Sigma Rt).
SplatsRotate :: proc(splats: []Splat, r: matrix[3, 3]f32) {
    for &s in splats {
        s.position = r * s.position
        n: [3]f32 = r * SplatNormal(s)
        s.normal = {f16(n.x), f16(n.y), f16(n.z)}
        for j in 0 ..< 3 {
            s.axes[j] = r * s.axes[j]
        }
    }
}

SplatsTranslate :: proc(splats: []Splat, offset: [3]f32) {
    for &s in splats {
        s.position += offset
    }
}

// Lowest and highest centre of every splat.
SplatsBounds :: proc(splats: []Splat) -> (lo, hi: [3]f32) {
    if len(splats) == 0 {
        return
    }
    lo = splats[0].position
    hi = lo
    for s in splats[1:] {
        lo = {min(lo.x, s.position.x), min(lo.y, s.position.y), min(lo.z, s.position.z)}
        hi = {max(hi.x, s.position.x), max(hi.y, s.position.y), max(hi.z, s.position.z)}
    }
    return
}

// Finds the floor or table a capture stands on by RANSAC and returns the rotation that makes its normal point up (+y). A plane counts
// only when nearly the whole scene lies on one side of it (a supporting surface, never a wall or ceiling) and its normal is within
// `max_tilt_degrees` of up: captures are roughly upright already. `sample` is the working set (6 000 points is plenty), `distances`
// needs as many f32; both are filled here. `found` is false when no plane qualifies (the rotation is then the identity).
SplatsLevel :: proc(splats: []Splat, sample: [][3]f32, distances: []f32, seed: u64, iterations: int = 3000, max_tilt_degrees: f32 = 50) -> (rotation: matrix[3, 3]f32, found: bool) {
    assert(len(distances) >= len(sample))
    identity: matrix[3, 3]f32 = {1, 0, 0, 0, 1, 0, 0, 0, 1}
    m: int = len(sample)
    if len(splats) < 3 || m < 3 {
        return identity, false
    }
    state: rand.Default_Random_State = rand.create(seed)
    generator: rand.Generator = rand.default_random_generator(&state)
    for i in 0 ..< m {
        sample[i] = splats[rand.int_max(len(splats), generator)].position
    }
    // The inlier threshold is 2 percent of the 90th percentile of the distance to the median.
    centre: [3]f32
    for axis in 0 ..< 3 {
        for i in 0 ..< m {
            distances[i] = sample[i][axis]
        }
        slice.sort(distances[:m])
        centre[axis] = distances[m / 2]
    }
    for i in 0 ..< m {
        d: [3]f32 = sample[i] - centre
        distances[i] = math.sqrt(dot3(d, d))
    }
    slice.sort(distances[:m])
    threshold: f32 = distances[int(0.9 * f32(m - 1))] * 0.02
    min_up: f32 = math.cos(math.to_radians(max_tilt_degrees))

    best: int = 0
    best_normal: [3]f32
    for _ in 0 ..< iterations {
        a: [3]f32 = sample[rand.int_max(m, generator)]
        b: [3]f32 = sample[rand.int_max(m, generator)]
        c: [3]f32 = sample[rand.int_max(m, generator)]
        normal: [3]f32 = linalg.cross(b - a, c - a)
        length: f32 = math.sqrt(dot3(normal, normal))
        if length < 1e-9 {
            continue
        }
        normal /= length
        above, below, inliers: int
        for p in sample {
            d: f32 = dot3(p - a, normal)
            if abs(d) < threshold {
                inliers += 1
            } else if d > 0 {
                above += 1
            } else {
                below += 1
            }
        }
        if below > above {
            normal = -normal
            above, below = below, above
        }
        if normal.y < min_up {
            continue
        }
        // A supporting surface has (almost) the whole scene on one side of it.
        if above + below > 0 && f32(above) / f32(above + below) < 0.95 {
            continue
        }
        if inliers > best {
            best = inliers
            best_normal = normal
        }
    }
    // A plane that holds a handful of points is chance (three points of a ball always have a side with nearly everything): a floor holds a percent of the sample at least (the captures of a plush toy or a bonsai hold 1 to 5 percent: the floor is thin next to the subject).
    if f32(best) < LEVEL_MIN_INLIERS * f32(m) {
        return identity, false
    }
    return RotationOnto(best_normal, {0, 1, 0}), true
}

// The rotation that turns the unit vector `from` onto the unit vector `to` (Rodrigues).
RotationOnto :: proc(from, to: [3]f32) -> matrix[3, 3]f32 {
    identity: matrix[3, 3]f32 = {1, 0, 0, 0, 1, 0, 0, 0, 1}
    v: [3]f32 = linalg.cross(from, to)
    c: f32 = dot3(from, to)
    if dot3(v, v) < 1e-18 {
        if c > 0 {
            return identity
        }
        // Opposite vectors: a half turn about any axis perpendicular to `from`.
        axis: [3]f32 = {1, 0, 0}
        if abs(from.x) > 0.9 {
            axis = {0, 1, 0}
        }
        axis -= from * dot3(axis, from)
        axis /= math.sqrt(dot3(axis, axis))
        return matrix[3, 3]f32{
            2 * axis.x * axis.x - 1, 2 * axis.x * axis.y,     2 * axis.x * axis.z,
            2 * axis.y * axis.x,     2 * axis.y * axis.y - 1, 2 * axis.y * axis.z,
            2 * axis.z * axis.x,     2 * axis.z * axis.y,     2 * axis.z * axis.z - 1,
        }
    }
    k: matrix[3, 3]f32 = {
        0, -v.z, v.y,
        v.z, 0, -v.x,
        -v.y, v.x, 0,
    }
    kk: matrix[3, 3]f32 = k * k
    scale: f32 = 1 / (1 + c)
    for i in 0 ..< 3 {
        for j in 0 ..< 3 {
            kk[i, j] *= scale
        }
    }
    return identity + k + kk
}

@(private)
dot3 :: proc "contextless" (a, b: [3]f32) -> f32 {
    return a.x * b.x + a.y * b.y + a.z * b.z
}
