#+private file
package demo_common

import "core:fmt"
import "core:math"
import "core:math/linalg"
import csg ".."
import gm "../../geometry3d"
import kit "../../../demo_kit"

// The carved block of the first demo (block + ball - bore), and a probe that follows the mouse by sliding: a sphere, a capsule standing up or a turned box, chosen with a slider. It moves
// through the tree with CsgProbeSlide / CsgSphereSlide, so it stops at the block, runs along the bore and never enters. Seen from above as the slice at the probe's height. The rule samples
// points of the probe (a little smaller) and asks the tree whether any is inside.

@(private="package")
demo_slide: kit.Demo = {
    name = "slide",
    init = init,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

UNIT :: f32(14)
CENTRE :: kit.Vec2{640, 400}
CELL :: f32(8)
STEP_MAX :: f32(1.2)           // the most the probe moves in one frame (the mouse may jump)

nodes: [16]csg.Node
tree: csg.Csg
root: i32
position: gm.vec3
shape: f32 = 0                 // 0 sphere, 1 capsule, 2 box (slider)
size: f32 = 0.8                // radius or half size (slider)
placed_shape: int
placed_size: f32 = 0.8
blocked: bool
solid_cells: int

toWorld :: proc(screen: kit.Vec2) -> gm.vec3 {
    return {(screen.x - CENTRE.x) / UNIT, position.y, (screen.y - CENTRE.y) / UNIT}
}

toScreen :: proc(p: gm.vec3) -> kit.Vec2 {
    return {CENTRE.x + p.x * UNIT, CENTRE.y + p.z * UNIT}
}

obbOf :: proc(at: gm.vec3, half: f32) -> gm.Obb {
    c, s: f32 = math.cos(f32(0.5)), math.sin(f32(0.5))
    return {at, {half, half * 1.2, half * 0.8}, {{c, 0, -s}, {0, 1, 0}, {s, 0, c}}}
}

capsuleOf :: proc(at: gm.vec3, radius: f32) -> gm.Capsule {
    return {at - {0, 1, 0}, at + {0, 1, 0}, radius}
}

// A point of the unit sphere (a Fibonacci spiral), for sampling a shape's points
shell :: proc(k, of: int) -> gm.vec3 {
    y: f32 = 1 - 2 * (f32(k) + 0.5) / f32(of)
    ring: f32 = math.sqrt(1 - y * y)
    angle: f32 = f32(k) * 2.399963
    return {math.cos(angle) * ring, y, math.sin(angle) * ring}
}

// The probe of a shape and size at `at` (a sphere is a capsule with both ends equal)
probeOf :: proc(kind: int, at: gm.vec3, amount: f32) -> csg.Probe {
    switch kind {
    case 0: return {kind = .CAPSULE, capsule = {at, at, amount}}
    case 1: return {kind = .CAPSULE, capsule = capsuleOf(at, amount)}
    }
    return {kind = .BOX, obb = obbOf(at, amount)}
}

// Does a probe reach into the solid? The library says (exact); `shrink` is for the rule, which samples points of the probe instead, as an independent check
overlaps :: proc(kind: int, at: gm.vec3, amount: f32) -> bool {
    probe: csg.Probe = probeOf(kind, at, amount)
    return csg.CsgProbeOverlaps(&tree, root, &probe)
}

// Does a point of the probe (made a little smaller) lie in the solid? Samples only: thin walls can pass between them
touches :: proc(kind: int, at: gm.vec3, amount: f32, shrink: f32) -> bool {
    switch kind {
    case 0:
        if csg.CsgContains(&tree, root, at) { return true }
        for k in 0 ..< 200 { if csg.CsgContains(&tree, root, at + shell(k, 200) * amount * shrink) { return true } }
    case 1:
        c: gm.Capsule = capsuleOf(at, amount)
        for q in 0 ..= 8 {
            centre: gm.vec3 = c.a + (c.b - c.a) * (f32(q) / 8)
            if csg.CsgContains(&tree, root, centre) { return true }
            for k in 0 ..< 60 { if csg.CsgContains(&tree, root, centre + shell(k, 60) * amount * shrink) { return true } }
        }
    case:
        o: gm.Obb = obbOf(at, amount)
        for i in -3 ..= 3 {
            for j in -3 ..= 3 {
                for k in -3 ..= 3 {
                    p: gm.vec3 = o.centre + o.axes[0] * (o.half.x * shrink * f32(i) / 3) + o.axes[1] * (o.half.y * shrink * f32(j) / 3) + o.axes[2] * (o.half.z * shrink * f32(k) / 3)
                    if csg.CsgContains(&tree, root, p) { return true }
                }
            }
        }
    }
    return false
}

init :: proc(ctx: ^kit.Context) {
    csg.CsgInit(&tree, nodes[:])
    block: i32 = csg.CsgBox(&tree, {{-22, -4, -14}, {22, 6, 14}})
    ball: i32 = csg.CsgSphere(&tree, {{24, 1, 0}, 8})
    body: i32 = csg.CsgUnion(&tree, block, ball)
    bore: i32 = csg.CsgCapsule(&tree, {{-30, 1, -4}, {30, 1, 4}, 2.5})
    root = csg.CsgSubtract(&tree, body, bore)
    assert(root != csg.NONE)
    position = {-30, 1, -10}
    shape, size = 0, 0.8
    placed_shape, placed_size = 0, 0.8
    blocked = false
}

update :: proc(ctx: ^kit.Context) {
    // a new shape or size is taken only where it does not overlap the solid (the sliders are drawn after this, so what the rule and the labels use is the placed pair)
    want_shape: int = int(math.round(shape))
    if (want_shape != placed_shape || size != placed_size) && !overlaps(want_shape, position, size) {
        placed_shape, placed_size = want_shape, size
    }
    target: gm.vec3 = toWorld(ctx.input.mouse_position)
    delta: gm.vec3 = target - position
    if linalg.length(delta) > STEP_MAX { delta = linalg.normalize(delta) * STEP_MAX }
    moved: gm.vec3
    switch placed_shape {
    case 0:
        next, hit := csg.CsgSphereSlide(&tree, root, position, placed_size, delta)
        moved, blocked = next - position, hit
    case 1:
        probe: csg.Probe = {kind = .CAPSULE, capsule = capsuleOf(position, placed_size)}
        moved, blocked = csg.CsgProbeSlide(&tree, root, &probe, delta)
    case:
        probe: csg.Probe = {kind = .BOX, obb = obbOf(position, placed_size)}
        moved, blocked = csg.CsgProbeSlide(&tree, root, &probe, delta)
    }
    position += moved
}

// The outline of the probe in the slice, as points around it
outline :: proc(points: ^[8]kit.Vec2) -> int {
    switch placed_shape {
    case 0, 1:
        for k in 0 ..< 8 {
            a: f32 = f32(k) * math.TAU / 8
            points[k] = toScreen(position + {math.cos(a), 0, math.sin(a)} * placed_size)
        }
        return 8
    case:
        o: gm.Obb = obbOf(position, placed_size)
        for k in 0 ..< 4 {
            sx: f32 = -1 if k == 0 || k == 3 else 1
            sz: f32 = -1 if k < 2 else 1
            points[k] = toScreen(position + o.axes[0] * (sx * o.half.x) + o.axes[2] * (sz * o.half.z))
        }
        return 4
    }
}

draw :: proc(ctx: ^kit.Context) {
    solid_cells = 0
    for y: f32 = 0; y < 720; y += CELL {
        for x: f32 = 0; x < 1280; x += CELL {
            if csg.CsgContains(&tree, root, toWorld({x + CELL * 0.5, y + CELL * 0.5})) {
                solid_cells += 1
                kit.DrawRect(ctx, {x, y, CELL, CELL}, kit.DARK_GRAY)
            }
        }
    }
    points: [8]kit.Vec2
    n: int = outline(&points)
    for k in 0 ..< n { kit.DrawLine(ctx, points[k], points[(k + 1) % n], 3, kit.RED if blocked else kit.GREEN) }
    kit.DrawCircle(ctx, toScreen(position), 3, kit.BLUE)
    kit.Slider(ctx, {10, 60, 260, 28}, "shape", &shape, 0, 2)
    kit.Slider(ctx, {10, 100, 260, 28}, "size", &size, 0.3, 1.4)
    kit.DrawText(ctx, "csg3d: a sphere, a capsule or a turned box follows the mouse and slides along the carved block (red outline: it is being stopped)", {10, 10}, 16, kit.DARK_GRAY)
    names: [3]string = {"sphere", "capsule", "box"}
    kit.DrawText(ctx, fmt.tprintf("%s of %.2f, %d solid cells in the slice", names[placed_shape], placed_size, solid_cells), {10, 32}, 16, kit.DARK_GRAY)
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        return !touches(placed_shape, position, placed_size, 0.97)
    }, "the probe never reaches into the solid"),
}

script: []kit.Step = {
    // across the open ground toward the block and into it: the probe stops at the face
    kit.MoveTo({CENTRE.x - 30 * UNIT, CENTRE.y - 10 * UNIT}),
    kit.Wait(5),
    kit.MoveTo({CENTRE.x - 10 * UNIT, CENTRE.y - 10 * UNIT}),
    kit.Wait(60),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return blocked || position.x > -26 }, "the probe was stopped by the block or is still on its way"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !csg.CsgContains(&tree, root, position) }, "the probe's centre is outside the solid"),
    // the capsule, then the box: each is refused while it would overlap and slides the same
    kit.Drag({170, 74}, {330, 74}, 6),
    kit.Wait(10),
    kit.MoveTo({CENTRE.x - 30 * UNIT, CENTRE.y + 12 * UNIT}),
    kit.Wait(40),
    kit.MoveTo({CENTRE.x + 5 * UNIT, CENTRE.y + 2 * UNIT}),
    kit.Wait(80),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return placed_shape == 2 }, "the slider chose the box"),
    kit.Capture("csg3d_slide_end"),
    kit.Wait(1),
}
