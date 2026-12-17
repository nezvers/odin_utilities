#+private file
package demo_common

import "core:fmt"
import "core:math/linalg"
import bsp ".."
import gm "../../geometry3d"
import kit "../../../demo_kit"

// A sphere walks toward the mouse (in x and z, at the height of the slider) through the level of the sight demo and slides along the surfaces with BspSphereSlide. Boxes lower than the
// sphere's bottom are passed over: lift the slider and the sphere crosses them. It rounds edges and corners as a sphere should.

@(private="package")
demo_slide: kit.Demo = {
    name = "slide",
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
position: gm.vec3
touched: bool
touches: int
height: f32 = 1

toWorld :: proc(screen: kit.Vec2) -> gm.vec3 {
    return {(screen.x - CENTRE.x) / UNIT, height, (screen.y - CENTRE.y) / UNIT}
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
    position = {-40, 1, -4}
    height = 1
    touches = 0
}

update :: proc(ctx: ^kit.Context) {
    target: gm.vec3 = toWorld(ctx.input.mouse_position)
    toward: gm.vec3 = target - position
    distance: f32 = linalg.length(toward)
    if distance < 0.05 { touched = false; return }
    position, touched = bsp.BspSphereSlide(&tree, position, RADIUS, toward / distance * min(SPEED, distance))
    if touched { touches += 1 }
}

draw :: proc(ctx: ^kit.Context) {
    for b in boxes {
        at: kit.Vec2 = toScreen({b[0], 0, b[2]})
        // a box is in the sphere's way while the sphere's height range meets its height range
        met: bool = position.y + RADIUS > b[1] && position.y - RADIUS < b[4]
        kit.DrawRect(ctx, {at.x, at.y, (b[3] - b[0]) * UNIT, (b[5] - b[2]) * UNIT}, kit.DARK_GRAY if met else kit.LIGHT_GRAY)
    }
    kit.DrawCircle(ctx, toScreen(position), RADIUS * UNIT, kit.ORANGE if touched else kit.BLUE)
    kit.Slider(ctx, {10, 60, 260, 28}, "height of the sphere", &height, -2, 12)
    kit.DrawText(ctx, "bsp3d: the sphere follows the mouse and slides along the surfaces; boxes below its height are passed over", {10, 10}, 16, kit.DARK_GRAY)
    kit.DrawText(ctx, fmt.tprintf("height %.1f, frames touching a surface: %d", position.y, touches), {10, 32}, 16, kit.DARK_GRAY)
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        for b in boxes {
            nearest: gm.vec3 = {clamp(position.x, b[0], b[3]), clamp(position.y, b[1], b[4]), clamp(position.z, b[2], b[5])}
            if linalg.length2(position - nearest) < RADIUS * RADIUS * 0.96 { return false }
        }
        return true
    }, "the sphere is never inside a box"),
}

script: []kit.Step = {
    // toward the tall box at x -8..-3: the sphere stops at its side
    kit.MoveTo({CENTRE.x - 6 * UNIT, CENTRE.y - 8 * UNIT}),
    kit.Wait(150),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return touches > 0 && position.x < -9 && position.x > -20 }, "the sphere stopped against the tall box"),
    kit.MoveTo({CENTRE.x - 22 * UNIT, CENTRE.y - 6 * UNIT}),
    kit.Wait(150),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return position.x < -15 }, "and went on along its side toward the next target"),
    kit.Capture("bsp3d_slide_end"),
    kit.Wait(1),
}
