#+private file
package demo_common

import "core:fmt"
import "core:math/linalg"
import csg ".."
import gm "../../geometry3d"
import kit "../../../demo_kit"

// A block with a bore through it and a ball on its side, seen from above as the slice at the slider's height (x across, z down). The mouse is a drill: a sphere subtracted from the whole
// solid, rebuilt every frame (a tree is cheap to change). A ray from the marker toward the mouse stops at the first surface and shows its normal; the rule checks that no point before
// the hit is inside the solid.

@(private="package")
demo_carve: kit.Demo = {
    name = "carve",
    init = init,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

UNIT :: f32(14)
CENTRE :: kit.Vec2{640, 400}
CELL :: f32(8)

nodes: [16]csg.Node
tree: csg.Csg
root: i32
height: f32 = 1
drill: f32 = 3
mouse: gm.vec3
marker: gm.vec3 = {-36, 1, -20}
ray_hit: gm.Hit
ray_got: bool
solid_cells: int

toWorld :: proc(screen: kit.Vec2) -> gm.vec3 {
    return {(screen.x - CENTRE.x) / UNIT, height, (screen.y - CENTRE.y) / UNIT}
}

toScreen :: proc(p: gm.vec3) -> kit.Vec2 {
    return {CENTRE.x + p.x * UNIT, CENTRE.y + p.z * UNIT}
}

// The solid: block + ball - bore - drill
build :: proc() {
    csg.CsgClear(&tree)
    block: i32 = csg.CsgBox(&tree, {{-22, -4, -14}, {22, 6, 14}})
    ball: i32 = csg.CsgSphere(&tree, {{24, 1, 0}, 8})
    body: i32 = csg.CsgUnion(&tree, block, ball)
    bore: i32 = csg.CsgCapsule(&tree, {{-30, 1, -4}, {30, 1, 4}, 2.5})
    carved: i32 = csg.CsgSubtract(&tree, body, bore)
    hole: i32 = csg.CsgSphere(&tree, {{mouse.x, mouse.y, mouse.z}, drill})
    root = csg.CsgSubtract(&tree, carved, hole)
    assert(root != csg.NONE)
}

init :: proc(ctx: ^kit.Context) {
    csg.CsgInit(&tree, nodes[:])
    height, drill = 1, 3
    mouse = {0, 1, 8}
    build()
    shoot()
}

shoot :: proc() {
    toward: gm.vec3 = linalg.normalize0(mouse - marker)
    hit, ok, _ := csg.CsgRaycast(&tree, root, marker, toward, 80)
    ray_hit, ray_got = hit, ok
}

update :: proc(ctx: ^kit.Context) {
    mouse = toWorld(ctx.input.mouse_position)
    build()
    shoot()
}

draw :: proc(ctx: ^kit.Context) {
    solid_cells = 0
    for y: f32 = 0; y < 720; y += CELL {
        for x: f32 = 0; x < 1280; x += CELL {
            p: gm.vec3 = toWorld({x + CELL * 0.5, y + CELL * 0.5})
            if csg.CsgContains(&tree, root, p) {
                solid_cells += 1
                kit.DrawRect(ctx, {x, y, CELL, CELL}, kit.DARK_GRAY)
            }
        }
    }
    end: gm.vec3 = ray_hit.point if ray_got else marker + linalg.normalize0(mouse - marker) * 80
    kit.DrawLine(ctx, toScreen(marker), toScreen(end), 2, kit.ORANGE)
    if ray_got { kit.DrawLine(ctx, toScreen(end), toScreen(end + ray_hit.normal * 2), 3, kit.RED) }
    kit.DrawCircle(ctx, toScreen(marker), 7, kit.BLUE)
    kit.DrawCircle(ctx, toScreen(mouse), 5, kit.GREEN)
    kit.Slider(ctx, {10, 60, 260, 28}, "height of the slice", &height, -3, 5)
    kit.Slider(ctx, {10, 100, 260, 28}, "drill radius", &drill, 0.5, 6)
    kit.DrawText(ctx, "csg3d: block + ball - bore - drill (the mouse); the ray from the blue marker stops at the first surface, the red line is its normal", {10, 10}, 16, kit.DARK_GRAY)
    kit.DrawText(ctx, fmt.tprintf("%d nodes, %d solid cells in the slice, ray hit: %v", csg.CsgCount(&tree), solid_cells, ray_got), {10, 32}, 16, kit.DARK_GRAY)
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        // nothing before the first hit (or along the whole ray without one) is inside the solid
        toward: gm.vec3 = linalg.normalize0(mouse - marker)
        limit: f32 = ray_hit.t if ray_got else 80
        for k in 0 ..< 40 {
            if csg.CsgContains(&tree, root, marker + toward * (limit * f32(k) / 40.0 * 0.995)) { return false }
        }
        return true
    }, "the ray never passes through the solid before its hit"),
}

script: []kit.Step = {
    // the drill in the middle of the block, off the bore: a hole in the slice
    kit.MoveTo({CENTRE.x - 10 * UNIT, CENTRE.y + 9 * UNIT}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !csg.CsgContains(&tree, root, mouse) }, "the drill leaves a hole where it is"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ray_got && ray_hit.t > 5 }, "the ray from the marker meets the block"),
    kit.MoveTo({CENTRE.x - 36 * UNIT, CENTRE.y + 14 * UNIT}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return csg.CsgContains(&tree, root, {-10, height, 9}) }, "away from the drill the block is solid again"),
    kit.MoveTo({CENTRE.x + 10 * UNIT, CENTRE.y - 2 * UNIT}),
    kit.Wait(2),
    kit.Capture("csg3d_carve_end"),
    kit.Wait(1),
}
