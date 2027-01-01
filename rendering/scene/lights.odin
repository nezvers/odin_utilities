package render_scene

// A few local lights (point and spot) for the forward shaders: up to LIGHTS_MAX in the frame, no shadows from them. Each is shaded by the same
// brdf as the sun with glTF's KHR_lights_punctual falloff (inverse square, windowed to `range`, a spot's cone smoothed between its two angles).
// More lights would go tiled or clustered forward (decided 2026-12-29). The drawers write the frame's lights into a row of the sky atlas
// (LIGHTS_ROW, `LightTexels`), the shaders read them with texel fetches (rendering/shaders `r_local_lights`).

import "core:math"
import rlight "../lighting"

LIGHTS_MAX :: 64   // 1 + 3 * 64 texels fit the 256 texel wide row
LIGHTS_ROW :: rlight.ENVIRONMENT_HEIGHT + 1
LIGHTS_TEXELS :: 1 + 3 * LIGHTS_MAX
#assert(LIGHTS_TEXELS <= SKY_WIDTH)

Light :: struct {
    position:  Vec3,
    range:     f32,        // world units, the light reaches nothing beyond (0: unlimited, plain inverse square)
    color:     Vec3,       // linear radiance scale: colour times intensity
    direction: Vec3,       // a spot's axis, from the light toward where it shines (normalized by `LightTexels`)
    inner:     f32,        // spot cone half angles in radians: full inside `inner`, none beyond `outer`; outer 0: a point light
    outer:     f32,
    shadow:    bool,       // asks for shadows (light_shadow.odin): the few nearest of these get a depth view or six
}

// With more than TILES_MIN_LIGHTS the drawers also write a mask of the lights that reach each square tile of the screen (`LightTilesMake`,
// rows from TILES_ROW, one texel a tile: three floats of TILE_WORD_BITS lights each, exact integers), and the shaders visit only the lights
// of their pixel's tile. A light whose range ends in front of a tile costs that tile nothing. Spots count as spheres of their range.
TILES_ROW :: LIGHTS_ROW + 1
TILES_ROWS_MAX :: 64   // the last row holds the depth bins, so the tiles use at most one less
BINS :: 32             // depth bins, logarithmic from the near plane: the lights of each, ANDed with the tile's in the shader
BINS_ROW :: TILES_ROW + TILES_ROWS_MAX - 1
TILES_MIN_LIGHTS :: 4
TILE_SIZE_MIN :: 16
TILE_WORD_BITS :: 22
#assert(LIGHTS_MAX <= 3 * TILE_WORD_BITS)

LightTiles :: struct {
    size:   int,     // pixels a side; 0: no tiles, the shaders loop over every light
    grid_w: int,
    grid_h: int,
    height: int,     // the target's height, for a drawer whose row 0 is at the bottom (`flip`)
    flip:   bool,    // fragment y counts from the bottom of the picture (OpenGL's own targets)
}

// Adds a light to the frame; false when LIGHTS_MAX are there
FrameLightAdd :: proc(frame: ^Frame, light: Light) -> bool {
    if frame.light_count >= LIGHTS_MAX { return false }
    frame.lights[frame.light_count] = light
    frame.light_count += 1
    return true
}

// The texels of LIGHTS_ROW: texel 0 holds the count, then three texels a light:
//   (position, range)  (color, spot angle scale)  (direction, spot angle offset, 0 for a point light: scale 0 and offset 1)
LightTexels :: proc "contextless" (frame: Frame, tiles: LightTiles = {}, shadowed: bool = false) -> (texels: [LIGHTS_TEXELS][4]f32) {
    // the target's height only when its rows count from the bottom, else 0
    // texel 0: the count, plus 128 when views of light shadows follow the lights (light_shadow.odin)
    texels[0] = {f32(frame.light_count) + (128 if shadowed else 0), f32(tiles.size), f32(tiles.grid_w), f32(tiles.height) if tiles.flip else 0}
    for i in 0 ..< frame.light_count {
        l: Light = frame.lights[i]
        scale: f32 = 0
        offset: f32 = 1
        dir: Vec3 = {0, -1, 0}
        if l.outer > 0 {
            cos_outer: f32 = math.cos(l.outer)
            scale = 1 / max(math.cos(l.inner) - cos_outer, 0.001)
            offset = -cos_outer * scale
            length: f32 = math.sqrt(l.direction.x * l.direction.x + l.direction.y * l.direction.y + l.direction.z * l.direction.z)
            if length > 1e-6 { dir = l.direction / length }
        }
        texels[1 + 3 * i] = {l.position.x, l.position.y, l.position.z, l.range}
        texels[2 + 3 * i] = {l.color.x, l.color.y, l.color.z, scale}
        texels[3 + 3 * i] = {dir.x, dir.y, dir.z, offset}
    }
    return
}

// Whether the ray from the origin along (ex, ey, 1) passes farther than r from the point c
rayFar :: proc "contextless" (c: Vec3, ex, ey, r: f32) -> bool {
    e: Vec3 = {ex, ey, 1}
    e = e / math.sqrt(dot(e, e))
    along: f32 = dot(c, e)
    off: Vec3 = c - e * max(along, 0)
    return dot(off, off) > r * r
}

// Whether the sphere (centre c in the camera's axes, radius r) misses a tile's pyramid, given its distances to the four side planes (normals
// pointing inside): outside one plane by more than r, or outside two at once and farther than r from the edge ray between them
tileMisses :: proc "contextless" (c: Vec3, r, d_left, d_right, d_low, d_up, col_l, col_r, row_l, row_u: f32) -> bool {
    if d_left < -r || d_right < -r || d_low < -r || d_up < -r { return true }
    if d_left < 0 && d_low < 0 && rayFar(c, col_l, row_l, r) { return true }
    if d_left < 0 && d_up < 0 && rayFar(c, col_l, row_u, r) { return true }
    if d_right < 0 && d_low < 0 && rayFar(c, col_r, row_l, r) { return true }
    if d_right < 0 && d_up < 0 && rayFar(c, col_r, row_u, r) { return true }
    return false
}

// The depth bins: texels 0 .. BINS-1 hold the mask of the lights whose sphere meets the bin (the words as in a tile), texel BINS the eye and the
// scale, texel BINS + 1 the viewing direction and the offset of bin = log2(depth) * scale + offset. The far end is where the farthest light ends.
LightBinsMake :: proc(frame: Frame, row: [][4]f32) {
    for i in 0 ..< SKY_WIDTH { row[i] = {} }
    near: f32 = max(frame.near, 1e-3)
    far: f32 = near * 2
    for li in 0 ..< frame.light_count {
        l: Light = frame.lights[li]
        if l.range <= 0 { far = frame.far; break }
        centre, r := lightBound(l)
        far = max(far, dot(centre - frame.eye, frame.look) + r)
    }
    far = min(far, max(frame.far, near * 2))
    scale: f32 = f32(BINS) / math.log2(far / near)
    offset: f32 = -math.log2(near) * scale
    bin :: proc "contextless" (z, scale, offset, near: f32) -> int {
        return clamp(int(math.floor(math.log2(max(z, near)) * scale + offset)), 0, BINS - 1)
    }
    for li in 0 ..< frame.light_count {
        l: Light = frame.lights[li]
        b0, b1: int = 0, BINS - 1
        if l.range > 0 {
            centre, r := lightBound(l)
            cz: f32 = dot(centre - frame.eye, frame.look)
            if cz + r <= near { continue }
            b0 = bin(cz - r, scale, offset, near)
            b1 = bin(cz + r, scale, offset, near)
        }
        word: int = li / TILE_WORD_BITS
        bit: f32 = f32(int(1) << uint(li % TILE_WORD_BITS))
        for b in b0 ..= b1 { row[b][word] += bit }
    }
    row[BINS] = {frame.eye.x, frame.eye.y, frame.eye.z, scale}
    row[BINS + 1] = {frame.look.x, frame.look.y, frame.look.z, offset}
}

// The sphere a light's reach fits in: a point light's range, or for a spot the smallest sphere through its apex and the rim of its cone
lightBound :: proc "contextless" (l: Light) -> (centre: Vec3, r: f32) {
    centre = l.position
    r = l.range
    if l.outer > 0 && l.outer < math.PI / 3 {
        length: f32 = math.sqrt(l.direction.x * l.direction.x + l.direction.y * l.direction.y + l.direction.z * l.direction.z)
        axis: Vec3 = l.direction / length if length > 1e-6 else Vec3{0, -1, 0}
        r = l.range / (2 * math.cos(l.outer))
        centre = l.position + axis * r
    }
    return
}

// The tile masks of the frame's lights for a target of `width` x `height`, written into `texels` (SKY_WIDTH wide rows from the first tile row, at
// least SKY_WIDTH * grid_h texels; the drawer uploads those rows to TILES_ROW). Answers no tiles (size 0) when the lights are few.
LightTilesMake :: proc(frame: Frame, width, height: int, flip: bool, texels: [][4]f32) -> (tiles: LightTiles) {
    if frame.light_tiles_off || frame.light_count < TILES_MIN_LIGHTS || width <= 0 || height <= 0 { return }
    size: int = max(TILE_SIZE_MIN, (width + SKY_WIDTH - 1) / SKY_WIDTH, (height + TILES_ROWS_MAX - 2) / (TILES_ROWS_MAX - 1))
    gw: int = (width + size - 1) / size
    gh: int = (height + size - 1) / size
    assert(len(texels) >= SKY_WIDTH * TILES_ROWS_MAX, "the tile rows need SKY_WIDTH * TILES_ROWS_MAX texels")
    for i in 0 ..< SKY_WIDTH * gh { texels[i] = {} }
    LightBinsMake(frame, texels[SKY_WIDTH * (TILES_ROWS_MAX - 1):][:SKY_WIDTH])
    tan_y: f32 = frame.tan_half_fov
    tan_x: f32 = tan_y * f32(width) / f32(height)
    w: f32 = f32(width)
    h: f32 = f32(height)
    // the side planes of the tiles' pyramids through the eye: the left and right edge of column tx, the lower and upper edge of row ty, as the
    // normalized 2D normals (x or y, z) of the planes (normals point inside); a light reaches a tile only when its sphere meets all four
    left, right: [SKY_WIDTH][2]f32
    lower, upper: [TILES_ROWS_MAX][2]f32
    col_l, col_r: [SKY_WIDTH]f32      // the same edges as x over z, for the edge rays of the corners
    row_l, row_u: [TILES_ROWS_MAX]f32
    for tx in 0 ..< gw {
        a: f32 = (f32(tx * size) / w * 2 - 1) * tan_x
        b: f32 = (f32(min((tx + 1) * size, width)) / w * 2 - 1) * tan_x
        la: f32 = 1 / math.sqrt(1 + a * a)
        lb: f32 = 1 / math.sqrt(1 + b * b)
        left[tx] = {la, -a * la}
        col_l[tx] = a
        col_r[tx] = b
        right[tx] = {-lb, b * lb}
    }
    for ty in 0 ..< gh {
        a: f32 = (1 - f32(min((ty + 1) * size, height)) / h * 2) * tan_y   // the lower edge
        b: f32 = (1 - f32(ty * size) / h * 2) * tan_y                      // the upper edge
        la: f32 = 1 / math.sqrt(1 + a * a)
        lb: f32 = 1 / math.sqrt(1 + b * b)
        lower[ty] = {la, -a * la}
        row_l[ty] = a
        row_u[ty] = b
        upper[ty] = {-lb, b * lb}
    }
    d_left, d_right: [SKY_WIDTH]f32   // a light's distances to the column planes, once for all its rows
    for li in 0 ..< frame.light_count {
        l: Light = frame.lights[li]
        word: int = li / TILE_WORD_BITS
        bit: f32 = f32(int(1) << uint(li % TILE_WORD_BITS))
        x0, x1, y0, y1: int = 0, gw - 1, 0, gh - 1
        sphere: bool
        cx, cy, cz, r: f32
        if l.range > 0 {
            centre: Vec3
            centre, r = lightBound(l)
            rel: Vec3 = centre - frame.eye
            cx = dot(rel, frame.right)
            cy = dot(rel, frame.up)
            cz = dot(rel, frame.look)
            sphere = true
            if cz + r <= frame.near { continue }
            zn: f32 = cz - r
            zf: f32 = cz + r
            if zn > frame.near {
                // the sphere sits inside the box [c - r, c + r] in x and y over the depths zn .. zf; the box's corners bound its picture
                nx0: f32 = ((cx - r) / zf if cx - r >= 0 else (cx - r) / zn) / tan_x
                nx1: f32 = ((cx + r) / zn if cx + r >= 0 else (cx + r) / zf) / tan_x
                ny0: f32 = ((cy - r) / zf if cy - r >= 0 else (cy - r) / zn) / tan_y
                ny1: f32 = ((cy + r) / zn if cy + r >= 0 else (cy + r) / zf) / tan_y
                px0: f32 = (nx0 * 0.5 + 0.5) * w
                px1: f32 = (nx1 * 0.5 + 0.5) * w
                py0: f32 = (0.5 - ny1 * 0.5) * h   // from the top
                py1: f32 = (0.5 - ny0 * 0.5) * h
                if px1 < 0 || px0 >= w || py1 < 0 || py0 >= h { continue }
                x0 = clamp(int(math.floor(px0 / f32(size))), 0, gw - 1)
                x1 = clamp(int(math.floor(px1 / f32(size))), 0, gw - 1)
                y0 = clamp(int(math.floor(py0 / f32(size))), 0, gh - 1)
                y1 = clamp(int(math.floor(py1 / f32(size))), 0, gh - 1)
            }
        }
        if sphere {
            for tx in x0 ..= x1 {
                d_left[tx] = left[tx].x * cx + left[tx].y * cz
                d_right[tx] = right[tx].x * cx + right[tx].y * cz
            }
        }
        for ty in y0 ..= y1 {
            d_low: f32 = lower[ty].x * cy + lower[ty].y * cz
            d_up: f32 = upper[ty].x * cy + upper[ty].y * cz
            if sphere && (d_low < -r || d_up < -r) { continue }
            lo, hi: int = x0, x1
            if sphere {
                // the box above is only a range to visit: the tiles a sphere's picture leaves out sit at the two ends of a row (the picture is convex), so the
                // row is trimmed from both ends until a tile is met that the sphere reaches, and the middle is taken as it is
                for lo <= x1 && tileMisses({cx, cy, cz}, r, d_left[lo], d_right[lo], d_low, d_up, col_l[lo], col_r[lo], row_l[ty], row_u[ty]) { lo += 1 }
                if lo > x1 { continue }
                for hi > lo && tileMisses({cx, cy, cz}, r, d_left[hi], d_right[hi], d_low, d_up, col_l[hi], col_r[hi], row_l[ty], row_u[ty]) { hi -= 1 }
            }
            for tx in lo ..= hi { texels[ty * SKY_WIDTH + tx][word] += bit }
        }
    }
    return {size = size, grid_w = gw, grid_h = gh, height = height, flip = flip}
}
