#+private file
package demo_common

import "core:fmt"
import "core:math/linalg"
import bsp ".."
import gm "../../geometry3d"
import kit "../../../demo_kit"

// A character capsule (radius 1, a body length from a slider, its feet at the height of the other slider) walks toward the mouse through the level of the sight demo and slides along the
// surfaces with BspCapsuleSlide. A box is only in the way while its height range meets the capsule's: lift the feet and the capsule crosses low boxes, lengthen the body and it
// cannot pass under high ones. A top view, so the capsule is the circle of its radius.

@(private="package")
demo_capsule: kit.Demo = {
    name = "capsule",
    init = init,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

Tree :: bsp.Bsp3(2048, 2048)

tree: Tree
boxes: [12][6]f32 = {
    {-30, 0, -18, -16, 3, -10}, {-8, 0, -20, -3, 9, 4}, {6, 2, -16, 26, 6, -10}, {34, 0, -18, 40, 9, 8},
    {-34, 0, 2, -24, 8, 16}, {-14, 4, 10, 8, 7, 14}, {14, 0, 0, 18, 5, 18}, {26, 0, 12, 36, 2, 16},
    {-30, 0, 22, -14, 3, 26}, {-4, 0, 20, 10, 9, 28}, {20, 0, 24, 40, 5, 28}, {-20, 5, -4, -12, 8, 0},
}
UNIT :: 14.0
CENTRE :: kit.Vec2{640, 400}
RADIUS :: f32(1)
SPEED :: f32(0.35)
position: gm.vec3      // the centre of the lower end sphere
touched: bool
touches: int
feet: f32 = 0
body: f32 = 1.5   // from the lower sphere's centre to the upper one's

toWorld :: proc(screen: kit.Vec2) -> gm.vec3 {
    return {(screen.x - CENTRE.x) / UNIT, position.y, (screen.y - CENTRE.y) / UNIT}
}

toScreen :: proc(p: gm.vec3) -> kit.Vec2 {
    return {CENTRE.x + p.x * UNIT, CENTRE.y + p.z * UNIT}
}

// 12 triangles of a box with outward fronts
boxTriangles :: proc(out: []bsp.Triangle, at: int, lo, hi: gm.vec3) {
    n: int = at
    for axis in 0 ..< 3 {
        u: int = (axis + 1) % 3
        w: int = (axis + 2) % 3
        for sign in 0 ..< 2 {
            corners: [4]gm.vec3
            for k in 0 ..< 4 {
                c: gm.vec3
                c[axis] = hi[axis] if sign == 1 else lo[axis]
                c[u] = hi[u] if (k == 1 || k == 2) else lo[u]
                c[w] = hi[w] if (k == 2 || k == 3) else lo[w]
                corners[k] = c
            }
            outward: gm.vec3
            outward[axis] = 1 if sign == 1 else -1
            for tri in ([2][3]int{{0, 1, 2}, {0, 2, 3}}) {
                t: bsp.Triangle = {corners[tri[0]], corners[tri[1]], corners[tri[2]]}
                if linalg.dot(linalg.cross(t.b - t.a, t.c - t.a), outward) < 0 { t.b, t.c = t.c, t.b }
                out[n] = t
                n += 1
            }
        }
    }
}

init :: proc(ctx: ^kit.Context) {
    triangles: [len(boxes) * 12]bsp.Triangle
    for b, i in boxes { boxTriangles(triangles[:], i * 12, {b[0], b[1], b[2]}, {b[3], b[4], b[5]}) }
    scratch := new([len(triangles) * bsp.SCRATCH_PER_TRIANGLE + 64]bsp.Triangle)
    defer free(scratch)
    ok := bsp.BspBuild(&tree, triangles[:], scratch[:])
    assert(ok)
    feet, placed_feet = 0, 0
    body, placed_body = 1.5, 1.5
    position = {-40, RADIUS, -4}
    touches = 0
}

// What the capsule really is: the sliders (drawn after the update) may already show the next setting, which the next update checks first
placed_feet: f32
placed_body: f32 = 1.5

inside_a_box :: proc(at: gm.vec3, length: f32) -> bool {
    for b in boxes {
        if gm.OverlapsCapsuleBox({at, at + {0, length, 0}, RADIUS * 0.99}, {{b[0], b[1], b[2]}, {b[3], b[4], b[5]}}) { return true }
    }
    return false
}

update :: proc(ctx: ^kit.Context) {
    // the sliders change the capsule's height and length at once, which no sweep can follow: a setting that would put the capsule into a box is refused (the slider springs back)
    wanted: gm.vec3 = {position.x, feet + RADIUS, position.z}
    if inside_a_box(wanted, body) {
        feet, body = placed_feet, placed_body
    } else {
        position, placed_feet, placed_body = wanted, feet, body
    }
    target: gm.vec3 = toWorld(ctx.input.mouse_position)
    toward: gm.vec3 = target - position
    distance: f32 = linalg.length(toward)
    if distance < 0.05 { touched = false; return }
    moved: gm.vec3
    moved, touched = bsp.BspCapsuleSlide(&tree, position, position + {0, body, 0}, RADIUS, toward / distance * min(SPEED, distance))
    position += moved
    if touched { touches += 1 }
}

draw :: proc(ctx: ^kit.Context) {
    for b in boxes {
        at: kit.Vec2 = toScreen({b[0], 0, b[2]})
        // a box is in the capsule's way while the capsule's height range meets its height range
        met: bool = position.y + placed_body + RADIUS > b[1] && position.y - RADIUS < b[4]
        kit.DrawRect(ctx, {at.x, at.y, (b[3] - b[0]) * UNIT, (b[5] - b[2]) * UNIT}, kit.DARK_GRAY if met else kit.LIGHT_GRAY)
    }
    kit.DrawCircle(ctx, toScreen(position), RADIUS * UNIT, kit.ORANGE if touched else kit.BLUE)
    kit.Slider(ctx, {10, 60, 260, 28}, "height of the feet", &feet, -2, 12)
    kit.Slider(ctx, {10, 100, 260, 28}, "length of the body", &body, 0, 12)
    kit.DrawText(ctx, "bsp3d: the capsule follows the mouse and slides along the surfaces; boxes outside its height range are passed", {10, 10}, 16, kit.DARK_GRAY)
    kit.DrawText(ctx, fmt.tprintf("feet %.1f, body %.1f, frames touching a surface: %d", feet, body, touches), {10, 32}, 16, kit.DARK_GRAY)
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        for b in boxes {
            if gm.OverlapsCapsuleBox({position, position + {0, placed_body, 0}, RADIUS * 0.98}, {{b[0], b[1], b[2]}, {b[3], b[4], b[5]}}) { return false }
        }
        return true
    }, "the capsule is never inside a box"),
}

script: []kit.Step = {
    // toward the tall box at x -8..-3: the capsule stops at its side
    kit.MoveTo({CENTRE.x - 6 * UNIT, CENTRE.y - 8 * UNIT}),
    kit.Wait(150),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return touches > 0 && position.x < -9 && position.x > -20 }, "the capsule stopped against the tall box"),
    kit.MoveTo({CENTRE.x - 22 * UNIT, CENTRE.y - 6 * UNIT}),
    kit.Wait(150),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return position.x < -15 }, "and went on along its side toward the next target"),
        // at the height of the feet 0 the low box (y 0 to 3, x -30 to -16, z -18 to -10) stops the capsule at its edge ...
    kit.MoveTo({CENTRE.x - 22 * UNIT, CENTRE.y - 14 * UNIT}),
    kit.Wait(200),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return position.z > -10.5 }, "the low box stops a capsule that stands on the ground"),
    // ... lift the feet with the slider (to about 6) and the capsule crosses it
    kit.Drag({225, 74}, {230, 74}, 5),
    kit.MoveTo({CENTRE.x - 22 * UNIT, CENTRE.y - 14 * UNIT}),
    kit.Wait(250),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return feet > 3 && position.z < -12 }, "with the feet lifted the capsule passes over the low box"),
    kit.Capture("bsp3d_capsule_end"),
    kit.Wait(1),
}
