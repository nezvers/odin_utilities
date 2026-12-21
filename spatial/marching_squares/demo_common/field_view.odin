#+private file
package demo_common

// What both demos share: a field of FIELD_W x FIELD_H samples drawn at FIELD_ORIGIN, with its fill and its outline made by the library from
// storage that lives in these globals (nothing is allocated).

import ms ".."
import kit "../../../demo_kit"

@(private = "package")
FIELD_W :: 45
@(private = "package")
FIELD_H :: 26
@(private = "package")
CELL :: f32(24)
@(private = "package")
FIELD_ORIGIN :: kit.Vec2{100, 70}
@(private = "package")
ISO :: f32(1)

@(private = "package")
field: [FIELD_W * FIELD_H]f32
@(private = "package")
triangles: [(FIELD_W - 1) * (FIELD_H - 1) * 4]ms.Triangle
@(private = "package")
triangle_count: int
@(private = "package")
points: [(FIELD_W - 1) * (FIELD_H - 1) * 2 + 8]ms.Vec2
@(private = "package")
chains: [(FIELD_W - 1) * (FIELD_H - 1)]ms.Chain
@(private = "package")
chain_count: int
@(private = "package")
point_count: int
@(private = "package")
segment_count: int
scratch: [2 * ((FIELD_W - 1) * FIELD_H + FIELD_W * (FIELD_H - 1))]i32

// A fresh fill and outline of `field`: call it after the field changed.
@(private = "package")
field_rebuild :: proc() {
    triangle_count, _ = ms.MarchingSquaresFill(field[:], {FIELD_W, FIELD_H}, ISO, triangles[:])
    point_count, chain_count, _ = ms.MarchingSquaresChains(field[:], {FIELD_W, FIELD_H}, ISO, points[:], chains[:], scratch[:])
    segment_count = ms.MarchingSquaresCount(field[:], {FIELD_W, FIELD_H}, ISO)
}

@(private = "package")
to_screen :: proc(p: ms.Vec2) -> kit.Vec2 {
    return FIELD_ORIGIN + {p.x * CELL, p.y * CELL}
}

// The sample under a screen position, false outside of the field.
@(private = "package")
sample_at :: proc(pixel: kit.Vec2) -> (sample: kit.Vec2, ok: bool) {
    sample = {(pixel.x - FIELD_ORIGIN.x) / CELL, (pixel.y - FIELD_ORIGIN.y) / CELL}
    ok = sample.x >= 0 && sample.y >= 0 && sample.x <= f32(FIELD_W - 1) && sample.y <= f32(FIELD_H - 1)
    return
}

@(private = "package")
field_draw :: proc(ctx: ^kit.Context, show_samples: bool) {
    for i in 0 ..< triangle_count {
        t: ms.Triangle = triangles[i]
        kit.DrawTriangle(ctx, to_screen(t[0]), to_screen(t[1]), to_screen(t[2]), {120, 200, 150, 255})
    }
    for chain in chains[:chain_count] {
        for i in 0 ..< chain.count {
            next: int = i + 1
            if next == chain.count {
                if !chain.closed { break }
                next = 0
            }
            kit.DrawLine(ctx, to_screen(points[chain.first + i]), to_screen(points[chain.first + next]), 2, kit.DARK_GREEN)
        }
    }
    if show_samples {
        for y in 0 ..< FIELD_H {
            for x in 0 ..< FIELD_W {
                inside: bool = field[x + y * FIELD_W] >= ISO
                kit.DrawCircle(ctx, to_screen({f32(x), f32(y)}), 1.5, kit.DARK_BLUE if inside else kit.LIGHT_GRAY)
            }
        }
    }
}

// Every point of an outline lies inside of the field, and the chains hold every segment the library counts.
@(private = "package")
field_consistent :: proc() -> bool {
    joined: int
    for chain in chains[:chain_count] {
        joined += chain.count if chain.closed else chain.count - 1
    }
    if joined != segment_count { return false }
    for p in points[:point_count] {
        if p.x < 0 || p.y < 0 || p.x > f32(FIELD_W - 1) || p.y > f32(FIELD_H - 1) { return false }
    }
    return true
}
