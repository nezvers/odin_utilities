package splats

// View dependent colour: the spherical harmonics of the trainer files (bands 1 to 3; band 0 is the colour a splat already has). The
// coefficients live outside `Splat`, in one flat array of half floats in file order (`ShPerSplat(degree)` numbers a splat, the three
// channels one after the other, as the `.ply` has them); `Splat.id` is a splat's place in it, so importing, ordering and chunking can
// move the splats without touching the coefficients. `ShShade` then recolours the projected splats of a frame for the eye.
//
// The direction goes into the harmonics in the frame of the file. The scene is turned after loading (flip, level), so the caller keeps an
// `ShFrame` (current directions -> file directions) up to date with `ShFrameFlipY` / `ShFrameRotate`, next to the calls that change the splats.
//
// Limits: degree 3 at most; the base colour is the 8 bit clamped band 0 colour (a band 0 outside 0 .. 1 loses its excess before the
// higher bands are added); no culling of splats by the colour.

import "core:math"
import "core:math/linalg"

SH_C1 :: 0.4886025119029199

// numbers of one splat's coefficients (bands 1 to `degree`, three channels): 9, 24 or 45
ShPerSplat :: proc(degree: int) -> int {
    return ((degree + 1) * (degree + 1) - 1) * 3
}

ShFrame :: matrix[3, 3]f32

// The frame of a scene that was not touched.
ShFrameMake :: proc() -> ShFrame {
    return ShFrame(1)
}

// After `SplatsFlipY`: the file frame is that of the flipped scene mirrored in y.
ShFrameFlipY :: proc(frame: ^ShFrame) {
    frame^ = frame^ * ShFrame{1, 0, 0, 0, -1, 0, 0, 0, 1}
}

// After `SplatsFlipZ`.
ShFrameFlipZ :: proc(frame: ^ShFrame) {
    frame^ = frame^ * ShFrame{1, 0, 0, 0, 1, 0, 0, 0, -1}
}

// After `SplatsRotate(r)`: the scene was turned by r, so directions are turned back by r transposed.
ShFrameRotate :: proc(frame: ^ShFrame, r: matrix[3, 3]f32) {
    frame^ = frame^ * linalg.transpose(r)
}

// The colour offset of one channel for a unit direction, `c` the coefficients of that channel (bands 1 to `degree`).
@(private = "package")
shChannel :: proc(c: []f16, degree: int, d: [3]f32) -> f32 {
    x, y, z: f32 = d.x, d.y, d.z
    v: f32 = -SH_C1 * y * f32(c[0]) + SH_C1 * z * f32(c[1]) - SH_C1 * x * f32(c[2])
    if degree >= 2 {
        xx, yy, zz: f32 = x * x, y * y, z * z
        xy, yz, xz: f32 = x * y, y * z, x * z
        v += 1.0925484305920792 * xy * f32(c[3]) - 1.0925484305920792 * yz * f32(c[4]) + 0.31539156525252005 * (2 * zz - xx - yy) * f32(c[5])
        v += -1.0925484305920792 * xz * f32(c[6]) + 0.5462742152960396 * (xx - yy) * f32(c[7])
        if degree >= 3 {
            v += -0.5900435899266435 * y * (3 * xx - yy) * f32(c[8]) + 2.890611442640554 * xy * z * f32(c[9])
            v += -0.4570457994644658 * y * (4 * zz - xx - yy) * f32(c[10]) + 0.3731763325901154 * z * (2 * zz - 3 * xx - 3 * yy) * f32(c[11])
            v += -0.4570457994644658 * x * (4 * zz - xx - yy) * f32(c[12]) + 1.445305721320277 * z * (xx - yy) * f32(c[13])
            v += -0.5900435899266435 * x * (xx - 3 * yy) * f32(c[14])
        }
    }
    return v
}

// What turns the coefficients of one channel (15 numbers, bands 1 to 3 in file order) when the directions are turned: block diagonal, 3, 5
// and 7 wide.
ShMatrix :: [15][15]f32

// The matrix `m` with `SH(m * c, d) = SH(c, transpose(r) * d)` for every direction d: the coefficients of a splat that sits in a scene turned
// by `r`, so that they read in the scene's own directions (a glTF whose nodes turn the splats differently bakes each primitive this way
// instead of keeping one `ShFrame`). Found by sampling instead of a table of rotation formulas: a band is closed under rotation, so its basis
// functions at turned sample directions are a linear map of the basis at the sample directions, solved by least squares (a band is at most 7
// wide, 24 samples; the test compares the result with the harmonics read at turned directions).
ShRotationMake :: proc(r: matrix[3, 3]f32, degree: int) -> (m: ShMatrix) {
    SAMPLES :: 24
    for l in 1 ..= min(degree, 3) {
        n: int = 2 * l + 1
        start: int = l * l - 1
        a, b: [SAMPLES][7]f64
        for i in 0 ..< SAMPLES {
            // a Fibonacci sphere: evenly spread, the same every call
            z: f32 = 1 - 2 * (f32(i) + 0.5) / SAMPLES
            ring: f32 = math.sqrt(1 - z * z)
            angle: f32 = f32(i) * 2.399963229728653
            d: [3]f32 = {ring * math.cos(angle), ring * math.sin(angle), z}
            turned: [3]f32 = linalg.transpose(r) * d
            for k in 0 ..< n {
                a[i][k] = f64(shBasis(start + k, d))
                b[i][k] = f64(shBasis(start + k, turned))
            }
        }
        // the normal equations (A^T A) D = A^T B, by Gauss-Jordan
        g: [7][14]f64
        for p in 0 ..< n {
            for q in 0 ..< n {
                for i in 0 ..< SAMPLES {
                    g[p][q] += a[i][p] * a[i][q]
                    g[p][n + q] += a[i][p] * b[i][q]
                }
            }
        }
        for col in 0 ..< n {
            pivot: int = col
            for row in col + 1 ..< n {
                if abs(g[row][col]) > abs(g[pivot][col]) { pivot = row }
            }
            g[col], g[pivot] = g[pivot], g[col]
            scale: f64 = g[col][col]
            for j in 0 ..< 2 * n { g[col][j] /= scale }
            for row in 0 ..< n {
                if row == col { continue }
                factor: f64 = g[row][col]
                for j in 0 ..< 2 * n { g[row][j] -= factor * g[col][j] }
            }
        }
        // c'_p = sum_q D[p][q] c_q: the solved block as it is
        for p in 0 ..< n {
            for q in 0 ..< n {
                m[start + p][start + q] = f32(g[p][n + q])
            }
        }
    }
    return
}

// One basis function of the bands 1 to 3 (index 0 to 14 in file order) in a unit direction.
@(private = "file")
shBasis :: proc(index: int, d: [3]f32) -> f32 {
    c: [15]f16
    c[index] = 1
    return shChannel(c[:], 3, d)
}

// Turns the numbers `c` of one channel (`degree` bands) by a matrix of `ShRotationMake`.
ShRotateChannel :: proc(m: ^ShMatrix, c: []f32, degree: int) {
    count: int = ShPerSplat(degree) / 3
    out: [15]f32
    for p in 0 ..< count {
        for q in 0 ..< count {
            out[p] += m[p][q] * c[q]
        }
    }
    copy(c[:count], out[:count])
}

// The colour of a splat seen along `direction` (from the eye to the splat, in the file's frame, any length): the band 0 colour of `base` plus
// the harmonics `sh` of this splat (`ShPerSplat(degree)` numbers). The opacity is kept.
ShColor :: proc(base: [4]u8, sh: []f16, degree: int, direction: [3]f32) -> [4]u8 {
    length: f32 = math.sqrt(direction.x * direction.x + direction.y * direction.y + direction.z * direction.z)
    if degree <= 0 || length < 1e-12 { return base }
    d: [3]f32 = direction / length
    per_channel: int = ShPerSplat(degree) / 3
    out: [4]u8 = base
    for k in 0 ..< 3 {
        v: f32 = f32(base[k]) / 255 + shChannel(sh[k * per_channel:][:per_channel], degree, d)
        out[k] = u8(math.clamp(v, 0, 1) * 255 + 0.5)
    }
    return out
}

// Recolours the projected splats of a frame for an eye position (the camera in the current frame of the scene): the direction of each
// splat from the eye is turned by `frame` into the file's and read through the harmonics of the splat's `id`.
ShShade :: proc(projected: []Projected, all: []Splat, sh: []f16, degree: int, frame: ShFrame, eye: [3]f32, by_source: bool = false) {
    if degree <= 0 { return }
    per: int = ShPerSplat(degree)
    for &p in projected {
        s: Splat = all[p.source]
        at: int = int(p.source) if by_source else int(s.id)
        p.color = ShColor(s.color, sh[at * per:][:per], degree, frame * (s.position - eye))
    }
}

// The harmonics for a GPU draw: a texture of SH_TEXELS texels (RGBA, so 48 numbers) a splat, the splat `id` at x = (id % SH_ROW_SPLATS) * SH_TEXELS,
// y = id / SH_ROW_SPLATS. Always the degree 3 layout (15 numbers a channel, red then green then blue, the rest of the 48 zero), so one shader
// serves every degree and a lower degree just has zeros. `ShPackRow` writes the texels of the splats `first` .. `first + count` (count at most
// SH_ROW_SPLATS, inside one texture row) into `out` (`count * SH_TEXELS * 4` half floats).
SH_TEXELS :: 12
// 256 splats a row = 3 072 texels: a WebGL texture may be only 4 096 wide (1 024 splats made 12 288, which a browser refused)
SH_ROW_SPLATS :: 256
SH_TEXTURE_WIDTH :: SH_ROW_SPLATS * SH_TEXELS

ShTextureHeight :: proc(splat_count: int) -> int {
    return (splat_count + SH_ROW_SPLATS - 1) / SH_ROW_SPLATS
}

ShPackRow :: proc(sh: []f16, degree: int, first, count: int, out: []f16) {
    assert(len(out) >= count * SH_TEXELS * 4)
    per: int = ShPerSplat(degree)
    per_channel: int = per / 3
    for i in 0 ..< count {
        record: []f16 = out[i * SH_TEXELS * 4:][:SH_TEXELS * 4]
        for k in 0 ..< len(record) { record[k] = 0 }
        if degree <= 0 { continue }
        source: []f16 = sh[(first + i) * per:][:per]
        for channel in 0 ..< 3 {
            for k in 0 ..< per_channel {
                record[channel * 15 + k] = source[channel * per_channel + k]
            }
        }
    }
}

// What a GPU draw needs to shade the splats itself: the eye in the current frame of the scene and the frame that turns directions back
// into the file's (`ShFrame`). A draw given nil keeps the colour of the splats as they are.
ShView :: struct {
    frame:     ShFrame,
    eye:       [3]f32,
    by_source: bool, // the coefficients are indexed by the splat's place in the array that was projected (a streamed pool), not by `Splat.id`
}
