#+private file
package demo_common

import "core:fmt"
import "core:math"
import gm "../../geometry3d"
import oc ".."
import kit "../../../demo_kit"

// View culling on the retained tree: 500 boxes drift through a cube (every box is moved in the tree every frame with OctreeRetainedMove) and a camera at the bottom looks toward the mouse.
// The boxes in the view volume are orange. The slider lifts the camera, so tall views cut boxes above and below by height too (the top view only shows where they are in x and z).

@(private="package")
demo_frustum: kit.Demo = {
    name = "frustum",
    init = init,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

UNIT :: 15.0
SCREEN_CENTRE :: kit.Vec2{640, 395}
BOXES :: 500
WORLD :: gm.Box{{-20, -20, -20}, {20, 20, 20}}
FOV_Y :: f32(0.7)
ASPECT :: f32(1.4)
NEAR :: f32(1)
FAR :: f32(30)

Tree :: oc.OctreeRetained(BOXES + 1, 4096)

tree: Tree
boxes: [BOXES]gm.Box
velocity: [BOXES]gm.vec3
handles: [BOXES]oc.Handle
eye_height: f32
eye: gm.vec3
direction: gm.vec3
frustum: gm.Frustum
found: [BOXES]oc.Item
found_count: int
brute_count: int
in_view: [BOXES]bool

init :: proc(ctx: ^kit.Context) {
    seed: u32 = 777
    next :: proc(seed: ^u32) -> f32 {
        seed^ = seed^ * 1664525 + 1013904223
        return f32(seed^ >> 8) / 16777216.0
    }
    oc.OctreeRetainedInit(&tree, WORLD, 5)
    for i in 0 ..< BOXES {
        centre: gm.vec3 = {next(&seed) * 38 - 19, next(&seed) * 38 - 19, next(&seed) * 38 - 19}
        half: gm.vec3 = {next(&seed) * 0.7 + 0.2, next(&seed) * 0.7 + 0.2, next(&seed) * 0.7 + 0.2}
        boxes[i] = gm.BoxFromCentre(centre, half)
        velocity[i] = {next(&seed) - 0.5, next(&seed) - 0.5, next(&seed) - 0.5} * 0.12
        ok: bool
        handles[i], ok = oc.OctreeRetainedAdd(&tree, boxes[i], i)
        assert(ok)
    }
    eye_height = 0
}

toWorld :: proc(screen: kit.Vec2) -> gm.vec3 {
    return {(screen.x - SCREEN_CENTRE.x) / UNIT, 0, (screen.y - SCREEN_CENTRE.y) / UNIT}
}

toScreen :: proc(p: gm.vec3) -> kit.Vec2 {
    return {SCREEN_CENTRE.x + p.x * UNIT, SCREEN_CENTRE.y + p.z * UNIT}
}

topRect :: proc(b: gm.Box) -> kit.Rect {
    corner: kit.Vec2 = toScreen(b.min)
    return {corner.x, corner.y, (b.max.x - b.min.x) * UNIT, (b.max.z - b.min.z) * UNIT}
}

update :: proc(ctx: ^kit.Context) {
    for i in 0 ..< BOXES {
        centre: gm.vec3 = gm.BoxCentre(boxes[i])
        half: gm.vec3 = gm.BoxHalfSize(boxes[i])
        for axis in 0 ..< 3 {
            if abs(centre[axis] + velocity[i][axis]) > 19 { velocity[i][axis] = -velocity[i][axis] }
        }
        boxes[i] = gm.BoxFromCentre(centre + velocity[i], half)
        ok := oc.OctreeRetainedMove(&tree, handles[i], boxes[i])
        assert(ok)
    }
    eye = {0, eye_height, 17}
    toward: gm.vec3 = toWorld(ctx.input.mouse_position) - eye
    toward.y = 0
    direction = toward if math.abs(toward.x) + math.abs(toward.z) > 0.01 else gm.vec3{0, 0, -1}
    frustum = gm.FrustumFromCamera(eye, direction, {0, 1, 0}, FOV_Y, ASPECT, NEAR, FAR)
    found_count = oc.OctreeQueryFrustum(&tree, frustum, found[:])
    brute_count = 0
    in_view = {}
    for b in boxes { if gm.OverlapsFrustumBox(frustum, b) { brute_count += 1 } }
    for i in 0 ..< found_count { in_view[found[i]] = true }
}

draw :: proc(ctx: ^kit.Context) {
    for b, i in boxes {
        kit.DrawRectOutline(ctx, topRect(b), 1, kit.GRAY)
        if in_view[i] { kit.DrawRect(ctx, topRect(b), {255, 161, 0, 140}) }
    }
    // the view volume from above: the two sides and the near and far edges
    f: gm.vec3 = direction / math.sqrt(direction.x * direction.x + direction.z * direction.z)
    side: gm.vec3 = {-f.z, 0, f.x}
    spread: f32 = math.tan(FOV_Y * 0.5) * ASPECT
    corners: [4]gm.vec3 = {eye + f * NEAR - side * NEAR * spread, eye + f * FAR - side * FAR * spread, eye + f * FAR + side * FAR * spread, eye + f * NEAR + side * NEAR * spread}
    for k in 0 ..< 4 { kit.DrawLine(ctx, toScreen(corners[k]), toScreen(corners[(k + 1) % 4]), 2, kit.BLUE) }
    kit.DrawCircle(ctx, toScreen(eye), 5, kit.BLUE)
    kit.Slider(ctx, {10, 40, 260, 28}, "height of the camera", &eye_height, -15, 15)
    kit.DrawText(ctx, "500 boxes drift through a retained octree (moved every frame); the camera looks toward the mouse, orange boxes are in its view volume", {10, 10}, 16, kit.DARK_GRAY)
    kit.DrawText(ctx, fmt.tprintf("in view %d of %d, %d nodes", found_count, BOXES, oc.OctreeRetainedUsage(&tree)), {290, 48}, 16, kit.DARK_GRAY)
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool { return found_count == brute_count }, "the tree finds the same boxes as a loop over all of them, while they move"),
    kit.Always(proc(ctx: ^kit.Context) -> bool { return oc.OctreeRetainedLen(&tree) == BOXES }, "no box is lost by the moves"),
}

script: []kit.Step = {
    kit.MoveTo({SCREEN_CENTRE.x, SCREEN_CENTRE.y - 10 * UNIT}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return found_count > 10 && found_count < BOXES }, "the view holds some of the boxes, not all"),
    kit.MoveTo({SCREEN_CENTRE.x + 12 * UNIT, SCREEN_CENTRE.y - 5 * UNIT}),
    kit.Wait(60),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return found_count == brute_count }, "still the same after a turn and a second of moving"),
    kit.Capture("octree_frustum_end"),
    kit.Wait(1),
}
