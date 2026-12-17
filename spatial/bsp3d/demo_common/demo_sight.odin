#+private file
package demo_common

import "core:fmt"
import "core:math"
import "core:math/linalg"
import bsp ".."
import gm "../../geometry3d"
import kit "../../../demo_kit"

// A level of boxes of different heights seen from above (x across, z down). A fan of rays flies from the mouse at the height of the slider; a box is only met while the height is inside it.
// The marker (at height 1) turns red when BspLineOfSight from the mouse (at the slider's height) is blocked.

@(private="package")
demo_sight: kit.Demo = {
    name = "sight",
    init = init,
    update = update,
    draw = draw,
    script = script,
}

Tree :: bsp.Bsp3(2048, 2048)

tree: Tree
// x0, y0, z0, x1, y1, z1 in world units; UNIT pixels per unit, the top view drops y
boxes: [12][6]f32 = {
    {-30, 0, -18, -16, 3, -10}, {-8, 0, -20, -3, 9, 4}, {6, 2, -16, 26, 6, -10}, {34, 0, -18, 40, 9, 8},
    {-34, 0, 2, -24, 8, 16}, {-14, 4, 10, 8, 7, 14}, {14, 0, 0, 18, 5, 18}, {26, 0, 12, 36, 2, 16},
    {-30, 0, 22, -14, 3, 26}, {-4, 0, 20, 10, 9, 28}, {20, 0, 24, 40, 5, 28}, {-20, 5, -4, -12, 8, 0},
}
UNIT :: 14.0
CENTRE :: kit.Vec2{640, 400}
height: f32 = 1
mouse: gm.vec3
marker: gm.vec3 = {26, 1, 4}
rays_hit: int
marker_visible: bool
solid_under_mouse: bool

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
    height = 1
}

update :: proc(ctx: ^kit.Context) {
    mouse = toWorld(ctx.input.mouse_position)
    solid_under_mouse = bsp.BspPointSolid(&tree, mouse)
    marker_visible = !solid_under_mouse && bsp.BspLineOfSight(&tree, mouse, marker)
}

draw :: proc(ctx: ^kit.Context) {
    for b, i in boxes {
        at: kit.Vec2 = toScreen({b[0], 0, b[2]})
        // a box that the height is inside is drawn dark
        met: bool = height > b[1] && height < b[4]
        kit.DrawRect(ctx, {at.x, at.y, (b[3] - b[0]) * UNIT, (b[5] - b[2]) * UNIT}, kit.DARK_GRAY if met else kit.LIGHT_GRAY)
        _ = i
    }
    rays_hit = 0
    if !solid_under_mouse {
        for i in 0 ..< 120 {
            angle: f32 = f32(i) * math.TAU / 120
            d: gm.vec3 = {math.cos(angle), 0, math.sin(angle)}
            end: gm.vec3 = mouse + d * 30
            if h, ok := bsp.BspRaycast(&tree, mouse, d, 30); ok { end = h.point; rays_hit += 1 }
            kit.DrawLine(ctx, toScreen(mouse), toScreen(end), 1, kit.LIGHT_GRAY)
        }
    }
    kit.DrawCircle(ctx, toScreen(mouse), 5, kit.BLUE)
    kit.DrawCircle(ctx, toScreen(marker), 8, kit.GREEN if marker_visible else kit.RED)
    kit.Slider(ctx, {10, 60, 260, 28}, "height of the rays", &height, -1, 10)
    kit.DrawText(ctx, "bsp3d: rays at the slider's height stop at the first surface; low boxes are passed over when the height is above them", {10, 10}, 16, kit.DARK_GRAY)
    kit.DrawText(ctx, fmt.tprintf("%d triangle pieces, %d nodes, %d of 120 rays hit, inside a solid: %v", bsp.BspTriangleCount(&tree), bsp.BspNodeCount(&tree), rays_hit, solid_under_mouse), {10, 32}, 16, kit.DARK_GRAY)
}

script: []kit.Step = {
    kit.MoveTo({CENTRE.x + 21 * UNIT, CENTRE.y + 4 * UNIT}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return marker_visible && !solid_under_mouse }, "the marker is in sight in the open"),
    kit.MoveTo({CENTRE.x + 44 * UNIT, CENTRE.y + 4 * UNIT}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !marker_visible }, "a box between hides it"),
    kit.MoveTo({CENTRE.x - 5 * UNIT, CENTRE.y - 8 * UNIT}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return solid_under_mouse }, "the mouse inside a box is inside a solid"),
    kit.MoveTo({CENTRE.x - 5 * UNIT, CENTRE.y + 15 * UNIT}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return rays_hit > 20 }, "rays hit boxes at that height"),
    kit.Capture("bsp3d_sight_end"),
    kit.Wait(1),
}
