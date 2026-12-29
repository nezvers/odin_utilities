package demo_common

import "core:math"
import gp ".."

// The one atlas every effect of the demo draws from (made here so the demo needs no file): one texture is what lets fire, smoke, water and
// fireworks share a draw call. 8 x 2 cells of 32 pixels, white shapes with alpha, tinted by each particle.
//   row 0: a flame puff in 8 frames, shrinking and fading (a flipbook)
//   row 1: dot, streak, smoke, ring, star, and three debris shards (picked at random per particle)
//   below: two clear pixel rows (a sprite's bottom edge is sampled half a texel into the row under it), then the curve rows over the life,
//   then the trim row (one texel a sprite frame: the box its quad is drawn over)
ATLAS_W :: 256
ATLAS_H :: 72
CELL :: 32
CURVES_Y :: 2 * CELL + 2

// The curves of the effects (gp.SpawnParams.color_curve / size_curve): rows of the atlas, read by the vertex shader
CURVE_FLAME :: 1        // the flame's colour: fades in at once, white hot, then yellow, orange and a dark red as it fades out
CURVE_SMOKE :: 2        // the smoke's colour: fades in over a fifth of its life, then out
CURVE_SMOKE_SIZE :: 3   // the smoke's growth: fast at first, then slower (a puff that spreads and settles)
CURVE_COUNT :: 3
curve_rows: [CURVE_COUNT][gp.CURVE_WIDTH][4]u8

// The trim ids of the sprites (Sprite.trim): the flame's 8 frames first, then one a sprite, the shards' 3 frames last
TRIMS_Y :: CURVES_Y + CURVE_COUNT
FLAME_TRIM :: 1
DOT_TRIM :: 9
STREAK_TRIM :: 10
SMOKE_TRIM :: 11
RING_TRIM :: 12
STAR_TRIM :: 13
SHARD_TRIM :: 14
TRIM_COUNT :: 16
trim_rows: [TRIM_COUNT][4]u8

atlas_pixels: [ATLAS_W * ATLAS_H * 4]u8

// pixel rects of the sprites, for `Sprite.rect`
FLAME_RECT :: [4]f32{0, 0, CELL, CELL}
DOT_RECT :: [4]f32{0 * CELL, CELL, CELL, CELL}
STREAK_RECT :: [4]f32{1 * CELL, CELL, CELL, CELL}
SMOKE_RECT :: [4]f32{2 * CELL, CELL, CELL, CELL}
RING_RECT :: [4]f32{3 * CELL, CELL, CELL, CELL}
STAR_RECT :: [4]f32{4 * CELL, CELL, CELL, CELL}
SHARD_RECT :: [4]f32{5 * CELL, CELL, CELL, CELL}

atlas_make :: proc() {
    for y in 0 ..< 2 * CELL {
        for x in 0 ..< ATLAS_W {
            cell: int = x / CELL
            row: int = y / CELL
            // -1..1 inside the cell, y up
            u: f32 = (f32(x % CELL) + 0.5) / CELL * 2 - 1
            v: f32 = 1 - (f32(y % CELL) + 0.5) / CELL * 2
            r: f32 = math.sqrt(u * u + v * v)
            alpha: f32
            light: f32 = 1
            if row == 0 {
                // the flame puff: a lumpy ball that shrinks and loses its core over the frames
                frame: f32 = f32(cell) / 7
                lumps: f32 = 0.12 * math.sin(math.atan2(v, u) * 5 + frame * 9) * (1 - frame * 0.5)
                radius: f32 = 0.95 - 0.55 * frame + lumps
                alpha = smooth(radius, radius - 0.45, r) * (1 - 0.6 * frame)
                light = 1 - 0.5 * frame * r
            } else {
                switch cell {
                case 0: alpha = math.exp(-5 * r * r) - math.exp(f32(-5))
                case 1: alpha = math.exp(-40 * u * u) * smooth(1, 0.5, abs(v))   // long along y: VELOCITY facing stretches it along the motion
                case 2:
                    lumps: f32 = 0.1 * math.sin(u * 7 + 1) * math.sin(v * 6 + 2)
                    alpha = smooth(0.95, 0.2, r + lumps) * 0.8
                case 3: alpha = smooth(0.12, 0, abs(r - 0.75))
                case 4: alpha = (math.exp(-60 * u * u) + math.exp(-60 * v * v)) * math.exp(-3 * r)                  // four points
                case:
                    // three shards: a triangle, a square and a diamond
                    shard: int = cell - 5
                    inside: bool
                    switch shard {
                    case 0: inside = v > -0.5 && v < 0.6 - 2 * abs(u)
                    case 1: inside = abs(u) < 0.45 && abs(v) < 0.45
                    case: inside = abs(u) + abs(v) < 0.6
                    }
                    alpha = 1 if inside else 0
                    light = 0.7 + 0.3 * v
                }
            }
            alpha = clamp(alpha, 0, 1)
            at: int = (y * ATLAS_W + x) * 4
            grey: u8 = u8(clamp(light, 0, 1) * 255)
            atlas_pixels[at], atlas_pixels[at + 1], atlas_pixels[at + 2], atlas_pixels[at + 3] = grey, grey, grey, u8(alpha * 255)
        }
    }
    for i in 2 * CELL * ATLAS_W * 4 ..< len(atlas_pixels) {
        atlas_pixels[i] = 0
    }
    gp.ParticleCurveBake(&curve_rows[CURVE_FLAME - 1], {
        {0, {1, 1, 1, 0}}, {0.08, {1, 0.95, 0.8, 1}}, {0.3, {1, 0.7, 0.35, 0.75}}, {0.6, {1, 0.4, 0.15, 0.45}}, {1, {0.5, 0.1, 0.05, 0}},
    })
    gp.ParticleCurveBake(&curve_rows[CURVE_SMOKE - 1], {{0, {1, 1, 1, 0}}, {0.2, {1, 1, 1, 1}}, {1, {1, 1, 1, 0}}})
    gp.ParticleCurveBake(&curve_rows[CURVE_SMOKE_SIZE - 1], {{0, {0, 0, 0, 1}}, {0.25, {0.65, 0, 0, 1}}, {1, {1, 0, 0, 1}}})
    for row, r in curve_rows {
        for pixel, x in row {
            at: int = ((CURVES_Y + r) * ATLAS_W + x) * 4
            atlas_pixels[at], atlas_pixels[at + 1], atlas_pixels[at + 2], atlas_pixels[at + 3] = pixel.r, pixel.g, pixel.b, pixel.a
        }
    }
    gp.ParticleTrimBake(atlas_pixels[:], ATLAS_W, {rect = FLAME_RECT, frame_count = 8, columns = 8}, trim_rows[FLAME_TRIM - 1:])
    gp.ParticleTrimBake(atlas_pixels[:], ATLAS_W, {rect = DOT_RECT}, trim_rows[DOT_TRIM - 1:])
    gp.ParticleTrimBake(atlas_pixels[:], ATLAS_W, {rect = STREAK_RECT}, trim_rows[STREAK_TRIM - 1:])
    gp.ParticleTrimBake(atlas_pixels[:], ATLAS_W, {rect = SMOKE_RECT}, trim_rows[SMOKE_TRIM - 1:])
    gp.ParticleTrimBake(atlas_pixels[:], ATLAS_W, {rect = RING_RECT}, trim_rows[RING_TRIM - 1:])
    gp.ParticleTrimBake(atlas_pixels[:], ATLAS_W, {rect = STAR_RECT}, trim_rows[STAR_TRIM - 1:])
    gp.ParticleTrimBake(atlas_pixels[:], ATLAS_W, {rect = SHARD_RECT, frame_count = 3, columns = 3}, trim_rows[SHARD_TRIM - 1:])
    for box, k in trim_rows {
        at: int = (TRIMS_Y * ATLAS_W + k) * 4
        atlas_pixels[at], atlas_pixels[at + 1], atlas_pixels[at + 2], atlas_pixels[at + 3] = box[0], box[1], box[2], box[3]
    }
}

// What the system needs to evaluate the curves on the CPU, and the glues to find them (the origin)
atlas_curves :: proc() -> gp.ParticleCurves {
    return {origin = {0, CURVES_Y}, rows = curve_rows[:], trim_origin = {0, TRIMS_Y}, trims = trim_rows[:]}
}

// 1 inside `inner`, 0 from `outer` on (outer may be larger or smaller than inner), smooth in between
@(private = "file")
smooth :: proc(outer, inner, value: f32) -> f32 {
    t: f32 = clamp((value - outer) / (inner - outer), 0, 1)
    return t * t * (3 - 2 * t)
}
