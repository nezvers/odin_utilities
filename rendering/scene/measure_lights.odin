package render_scene

// How much of the tile work of the local lights is waste: for a frame whose visible surface is a horizontal plane, the lights the tiles hand each
// pixel (`LightTilesMake`) against the lights that really reach the pixel (its distance under their range), and against the lights that reach
// any pixel of the tile (what a tile with a perfect depth range would hold). The plane is a first order model: objects standing on it add depth
// jumps inside a tile, which lift the last number. `-define:LIGHTS_AUDIT=true` in the Scene demo prints it.

import "core:fmt"
import "core:math"
import "core:math/bits"

AUDIT_SLICES :: #config(AUDIT_SLICES, 32)   // depth bins of the z-bin test, spaced like a log scale between near and AUDIT_FAR
AUDIT_FAR :: 100

LightsAudit :: struct {
    lights:        int,
    pixels:        int,     // sampled pixels that see the plane
    in_tile:       f64,     // lights of the pixel's tile, average over the pixels
    reaching:      f64,     // lights that reach the pixel
    in_tile_union: f64,     // lights that reach some sampled pixel of the tile, average over the pixels
    in_tile_zbin:  f64,     // the tile's lights that also overlap the pixel's depth bin (the tile mask and a mask per bin: Unity's Forward+ z-bins)
    in_tile_exact: f64,     // lights whose sphere meets the tile's view pyramid (the exact screen test, no depth range)
}

// `texels` is scratch for `LightTilesMake` (SKY_WIDTH * TILES_ROWS_MAX). `step`: sample every step'th pixel in x and y.
LightsAuditRun :: proc(frame: Frame, width, height: int, plane_y: f32, step: int, texels: [][4]f32) -> (audit: LightsAudit, ok: bool) {
    tiles: LightTiles = LightTilesMake(frame, width, height, false, texels)
    if tiles.size == 0 { return }
    audit.lights = frame.light_count
    tan_y: f32 = frame.tan_half_fov
    tan_x: f32 = tan_y * f32(width) / f32(height)
    zlo, zhi: [LIGHTS_MAX]f32
    for li in 0 ..< frame.light_count {
        l: Light = frame.lights[li]
        cz: f32 = dot(l.position - frame.eye, frame.look)
        zlo[li] = cz - l.range
        zhi[li] = cz + l.range
    }
    log_ratio: f32 = math.ln(f32(AUDIT_FAR) / frame.near)
    sum_tile, sum_reach, sum_union, sum_exact, sum_zbin: f64
    for ty in 0 ..< tiles.grid_h {
        for tx in 0 ..< tiles.grid_w {
            words: [4]f32 = texels[ty * SKY_WIDTH + tx]
            tile_bits: [3]u32 = {u32(words.x + 0.5), u32(words.y + 0.5), u32(words.z + 0.5)}
            in_tile: int = int(bits.count_ones(tile_bits[0]) + bits.count_ones(tile_bits[1]) + bits.count_ones(tile_bits[2]))
            union_bits: [3]u32
            // the tile's four side planes through the eye, in the camera's axes (normals pointing inside)
            nx0: f32 = f32(tx * tiles.size) / f32(width) * 2 - 1
            nx1: f32 = f32(min((tx + 1) * tiles.size, width)) / f32(width) * 2 - 1
            ny1: f32 = 1 - f32(ty * tiles.size) / f32(height) * 2
            ny0: f32 = 1 - f32(min((ty + 1) * tiles.size, height)) / f32(height) * 2
            planes: [4]Vec3 = {{1, 0, -nx0 * tan_x}, {-1, 0, nx1 * tan_x}, {0, 1, -ny0 * tan_y}, {0, -1, ny1 * tan_y}}
            for &pl in planes { pl = pl / math.sqrt(dot(pl, pl)) }
            exact: int
            for li in 0 ..< frame.light_count {
                l: Light = frame.lights[li]
                rel: Vec3 = l.position - frame.eye
                c: Vec3 = {dot(rel, frame.right), dot(rel, frame.up), dot(rel, frame.look)}
                inside: bool = c.z + l.range > frame.near
                for pl in planes { if dot(pl, c) < -l.range { inside = false } }
                if inside { exact += 1 }
            }
            tile_pixels, tile_reach, tile_zbin: int
            for py := ty * tiles.size; py < min((ty + 1) * tiles.size, height); py += step {
                for px := tx * tiles.size; px < min((tx + 1) * tiles.size, width); px += step {
                    nx: f32 = (f32(px) + 0.5) / f32(width) * 2 - 1
                    ny: f32 = 1 - (f32(py) + 0.5) / f32(height) * 2
                    dir: Vec3 = frame.look + frame.right * (nx * tan_x) + frame.up * (ny * tan_y)
                    if abs(dir.y) < 1e-6 { continue }
                    t: f32 = (plane_y - frame.eye.y) / dir.y
                    if t <= 0 { continue }
                    world: Vec3 = frame.eye + dir * t
                    reach: int
                    for li in 0 ..< frame.light_count {
                        l: Light = frame.lights[li]
                        d: Vec3 = world - l.position
                        if l.range > 0 && dot(d, d) >= l.range * l.range { continue }
                        reach += 1
                        union_bits[li / TILE_WORD_BITS] |= u32(1) << uint(li % TILE_WORD_BITS)
                    }
                    bin: int = clamp(int(math.ln(max(t, frame.near) / frame.near) / log_ratio * f32(AUDIT_SLICES)), 0, AUDIT_SLICES - 1)
                    b0: f32 = frame.near * math.exp(log_ratio * f32(bin) / f32(AUDIT_SLICES))
                    b1: f32 = frame.near * math.exp(log_ratio * f32(bin + 1) / f32(AUDIT_SLICES))
                    for li in 0 ..< frame.light_count {
                        in_mask: bool = tile_bits[li / TILE_WORD_BITS] & (u32(1) << uint(li % TILE_WORD_BITS)) != 0
                        if in_mask && zlo[li] < b1 && zhi[li] > b0 { tile_zbin += 1 }
                    }
                    tile_pixels += 1
                    tile_reach += reach
                }
            }
            if tile_pixels == 0 { continue }
            in_union: int = int(bits.count_ones(union_bits[0]) + bits.count_ones(union_bits[1]) + bits.count_ones(union_bits[2]))
            audit.pixels += tile_pixels
            sum_tile += f64(in_tile * tile_pixels)
            sum_exact += f64(exact * tile_pixels)
            sum_zbin += f64(tile_zbin)
            sum_reach += f64(tile_reach)
            sum_union += f64(in_union * tile_pixels)
        }
    }
    if audit.pixels == 0 { return }
    audit.in_tile = sum_tile / f64(audit.pixels)
    audit.reaching = sum_reach / f64(audit.pixels)
    audit.in_tile_union = sum_union / f64(audit.pixels)
    audit.in_tile_exact = sum_exact / f64(audit.pixels)
    audit.in_tile_zbin = sum_zbin / f64(audit.pixels)
    return audit, true
}

LightsAuditReport :: proc(audit: LightsAudit, what: string, size: [2]int) {
    fmt.printfln("[MEASURE] %s, %d x %d, %d lights: per pixel the tile visits %.2f lights, %.2f reach the pixel; the exact sphere against the tile's pyramid would give %.2f, a tile with the exact depth range %.2f; the tile mask with %d depth bins %.2f",
        what, size.x, size.y, audit.lights, audit.in_tile, audit.reaching, audit.in_tile_exact, audit.in_tile_union, AUDIT_SLICES, audit.in_tile_zbin)
}
