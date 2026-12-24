package demo_common

import "core:math"

// The one atlas every effect of the demo draws from (made here so the demo needs no file): one texture is what lets fire, smoke, water and
// fireworks share a draw call. 8 x 2 cells of 32 pixels, white shapes with alpha, tinted by each particle.
//   row 0: a flame puff in 8 frames, shrinking and fading (a flipbook)
//   row 1: dot, streak, smoke, ring, star, and three debris shards (picked at random per particle)
ATLAS_W :: 256
ATLAS_H :: 64
CELL :: 32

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
    for y in 0 ..< ATLAS_H {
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
}

// 1 inside `inner`, 0 from `outer` on (outer may be larger or smaller than inner), smooth in between
@(private = "file")
smooth :: proc(outer, inner, value: f32) -> f32 {
    t: f32 = clamp((value - outer) / (inner - outer), 0, 1)
    return t * t * (3 - 2 * t)
}
