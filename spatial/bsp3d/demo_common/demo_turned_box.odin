#+private file
package demo_common

import "core:fmt"
import "core:math/linalg"
import bsp ".."
import gm "../../geometry3d"
import kit "../../../demo_kit"

// A crate (3 x 3 x 1.5, turned about the vertical axis by a slider, its feet at the height of the other slider) walks toward the mouse through the level of the sight demo and slides along
// the surfaces with BspBoxSlide. A box of the level is only in the way while its height range meets the crate's. A turn or a new height changes the crate at once, which no sweep can follow:
// a setting that would put it into a box is refused (the slider springs back). A top view: the crate is drawn as its footprint.

@(private="package")
demo_turned_box: kit.Demo = {
    name = "box",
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
HALF :: gm.vec3{1.5, 1.5, 0.75}
SPEED :: f32(0.35)
position: gm.vec3      // the centre of the crate
touched: bool
touches: int
feet: f32 = 0
turn: f32 = 0           // degrees about the vertical axis
// What the crate really is: the sliders (drawn after the update) may already show the next setting, which the next update checks first
placed_feet: f32
placed_turn: f32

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

crate :: proc(centre: gm.vec3, degrees: f32, shrink: f32) -> gm.Obb {
    return gm.ObbFromQuaternion(centre, HALF * shrink, linalg.quaternion_angle_axis_f32(linalg.to_radians(degrees), {0, 1, 0}))
}

overlaps_a_box :: proc(o: gm.Obb) -> bool {
    for b in boxes {
        if gm.OverlapsObbObb(o, gm.ObbFromBox({{b[0], b[1], b[2]}, {b[3], b[4], b[5]}})) { return true }
    }
    return false
}

init :: proc(ctx: ^kit.Context) {
    triangles: [len(boxes) * 12]bsp.Triangle
    for b, i in boxes { boxTriangles(triangles[:], i * 12, {b[0], b[1], b[2]}, {b[3], b[4], b[5]}) }
    scratch := new([len(triangles) * bsp.SCRATCH_PER_TRIANGLE + 64]bsp.Triangle)
    defer free(scratch)
    ok := bsp.BspBuild(&tree, triangles[:], scratch[:])
    assert(ok)
    feet, placed_feet = 0, 0
    turn, placed_turn = 0, 0
    position = {-40, HALF.y, -4}
    touches = 0
}

update :: proc(ctx: ^kit.Context) {
    wanted: gm.vec3 = {position.x, feet + HALF.y, position.z}
    if overlaps_a_box(crate(wanted, turn, 0.99)) {
        feet, turn = placed_feet, placed_turn
    } else {
        position, placed_feet, placed_turn = wanted, feet, turn
    }
    target: gm.vec3 = toWorld(ctx.input.mouse_position)
    toward: gm.vec3 = target - position
    distance: f32 = linalg.length(toward)
    if distance < 0.05 { touched = false; return }
    moved: gm.vec3
    moved, touched = bsp.BspBoxSlide(&tree, crate(position, placed_turn, 1), toward / distance * min(SPEED, distance))
    position += moved
    if touched { touches += 1 }
}

draw :: proc(ctx: ^kit.Context) {
    for b in boxes {
        at: kit.Vec2 = toScreen({b[0], 0, b[2]})
        // a box is in the crate's way while the crate's height range meets its height range
        met: bool = position.y + HALF.y > b[1] && position.y - HALF.y < b[4]
        kit.DrawRect(ctx, {at.x, at.y, (b[3] - b[0]) * UNIT, (b[5] - b[2]) * UNIT}, kit.DARK_GRAY if met else kit.LIGHT_GRAY)
    }
    corners: [8]gm.vec3 = gm.ObbCorners(crate(position, placed_turn, 1))
    color: kit.Color = kit.ORANGE if touched else kit.BLUE
    ring: [4]int = {0, 1, 5, 4}          // the corners at the low end of y, in order around the footprint
    for k in 0 ..< 4 {
        kit.DrawLine(ctx, toScreen(corners[ring[k]]), toScreen(corners[ring[(k + 1) % 4]]), 3, color)
    }
    kit.Slider(ctx, {10, 60, 260, 28}, "height of the feet", &feet, -2, 12)
    kit.Slider(ctx, {10, 100, 260, 28}, "turn in degrees", &turn, 0, 90)
    kit.DrawText(ctx, "bsp3d: the crate follows the mouse and slides along the surfaces; boxes outside its height range are passed", {10, 10}, 16, kit.DARK_GRAY)
    kit.DrawText(ctx, fmt.tprintf("feet %.1f, turn %.0f, frames touching a surface: %d", placed_feet, placed_turn, touches), {10, 32}, 16, kit.DARK_GRAY)
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool { return !overlaps_a_box(crate(position, placed_turn, 0.98)) }, "the crate is never inside a box"),
}

script: []kit.Step = {
    // toward the tall box at x -8..-3: the crate stops at its side
    kit.MoveTo({CENTRE.x - 6 * UNIT, CENTRE.y - 8 * UNIT}),
    kit.Wait(150),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return touches > 0 && position.x < -9 && position.x > -20 }, "the crate stopped against the tall box"),
    // turn it by the slider: in the open the setting is accepted, and the rule still holds when it goes on
    kit.Drag({225, 114}, {230, 114}, 5),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return placed_turn > 20 }, "in the open the turn is accepted"),
    kit.MoveTo({CENTRE.x - 22 * UNIT, CENTRE.y - 6 * UNIT}),
    kit.Wait(150),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return position.x < -15 }, "and went on along its side toward the next target"),
    // at the height of the feet 0 the low box (y 0 to 3, x -30 to -16, z -18 to -10) stops the crate at its edge ...
    kit.MoveTo({CENTRE.x - 22 * UNIT, CENTRE.y - 14 * UNIT}),
    kit.Wait(200),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return position.z > -10.5 }, "the low box stops a crate that stands on the ground"),
    // ... lift the feet with the slider (to about 6) and the crate crosses it
    kit.Drag({225, 74}, {230, 74}, 5),
    kit.MoveTo({CENTRE.x - 22 * UNIT, CENTRE.y - 14 * UNIT}),
    kit.Wait(250),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return placed_feet > 3 && position.z < -12 }, "with the feet lifted the crate passes over the low box"),
    kit.Capture("bsp3d_turned_box_end"),
    kit.Wait(1),
}
