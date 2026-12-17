#+private file
package demo_common

import "core:math"
import gm ".."
import kit "../../../demo_kit"

// A top view of a 3D scene (x across, z down): a fan of rays flies at one height through spheres, boxes, a capsule and a triangle and marks where each hit. The slider is the height of
// the rays, so a box or a sphere is only met while the height is inside it.

@(private="package")
demo_rays: kit.Demo = {
    name = "rays",
    init = init,
    update = update,
    draw = draw,
    script = script,
}

UNIT :: 40.0                          // pixels of a world unit
SCREEN_CENTRE :: kit.Vec2{640, 380}
FAN :: 41                             // rays in the fan
FAN_ANGLE :: f32(40.0)                     // degrees to each side of the aimed ray

Kind :: enum {NONE, SPHERE, BOX, CAPSULE, TRIANGLE}

spheres: [3]gm.Sphere = {{{3, 0, 0}, 1.5}, {{0, 2, -5}, 1}, {{6, 0, -3.5}, 1.2}}
box: gm.Box = {{-5, -1, -4}, {-2, 2, -1}}
capsule: gm.Capsule = {{-6, 0, 3}, {-3, 0, 5}, 0.8}
triangle: gm.Triangle = {{4, -1, 3}, {7, 2, 3}, {5.5, 0, 6}}

origin: gm.vec3
height: f32
hits: int                              // rays of the fan that hit something
centre_hit: gm.Hit                     // what the aimed ray (the middle of the fan) hit
centre_kind: Kind

init :: proc(ctx: ^kit.Context) {
    origin = {-7, 0, 0}
    height = 0
}

toWorld :: proc(screen: kit.Vec2) -> gm.vec3 {
    return {(screen.x - SCREEN_CENTRE.x) / UNIT, 0, (screen.y - SCREEN_CENTRE.y) / UNIT}
}

toScreen :: proc(p: gm.vec3) -> kit.Vec2 {
    return {SCREEN_CENTRE.x + p.x * UNIT, SCREEN_CENTRE.y + p.z * UNIT}
}

update :: proc(ctx: ^kit.Context) {
    if ctx.ui_hover { return }
    if kit.MousePressed(&ctx.input, .LEFT) {
        world: gm.vec3 = toWorld(ctx.input.mouse_position)
        origin = {world.x, 0, world.z}
    }
}

// The nearest hit of a ray among all the shapes of the scene
castRay :: proc(ray: gm.Ray) -> (best: gm.Hit, kind: Kind) {
    limit: f32 = math.F32_MAX
    for s in spheres {
        if h, ok := gm.RaycastSphere(ray, s, limit); ok { best, kind, limit = h, .SPHERE, h.t }
    }
    if h, ok := gm.RaycastBox(ray, box, limit); ok { best, kind, limit = h, .BOX, h.t }
    if h, ok := gm.RaycastCapsule(ray, capsule, limit); ok { best, kind, limit = h, .CAPSULE, h.t }
    if h, ok := gm.RaycastTriangle(ray, triangle, limit); ok { best, kind, limit = h, .TRIANGLE, h.t }
    return
}

kindColour :: proc(kind: Kind) -> kit.Color {
    switch kind {
    case .SPHERE: return kit.RED
    case .BOX: return kit.BLUE
    case .CAPSULE: return kit.ORANGE
    case .TRIANGLE: return kit.DARK_GREEN
    case .NONE:
    }
    return kit.GRAY
}

draw :: proc(ctx: ^kit.Context) {
    // the scene from above, in light gray
    for s in spheres { kit.DrawCircleOutline(ctx, toScreen(s.centre), s.radius * UNIT, 1, kit.LIGHT_GRAY) }
    kit.DrawRectOutline(ctx, {toScreen(box.min).x, toScreen(box.min).y, (box.max.x - box.min.x) * UNIT, (box.max.z - box.min.z) * UNIT}, 1, kit.LIGHT_GRAY)
    kit.DrawCircleOutline(ctx, toScreen(capsule.a), capsule.radius * UNIT, 1, kit.LIGHT_GRAY)
    kit.DrawCircleOutline(ctx, toScreen(capsule.b), capsule.radius * UNIT, 1, kit.LIGHT_GRAY)
    kit.DrawLine(ctx, toScreen(capsule.a), toScreen(capsule.b), 1, kit.LIGHT_GRAY)
    kit.DrawLine(ctx, toScreen(triangle.a), toScreen(triangle.b), 1, kit.LIGHT_GRAY)
    kit.DrawLine(ctx, toScreen(triangle.b), toScreen(triangle.c), 1, kit.LIGHT_GRAY)
    kit.DrawLine(ctx, toScreen(triangle.c), toScreen(triangle.a), 1, kit.LIGHT_GRAY)

    start: gm.vec3 = {origin.x, height, origin.z}
    aim: gm.vec3 = toWorld(ctx.input.mouse_position) - {origin.x, 0, origin.z}
    base: f32 = math.atan2(aim.z, aim.x)
    hits = 0
    for k in 0 ..< FAN {
        turn: f32 = base + math.to_radians(FAN_ANGLE) * (f32(k) / f32(FAN - 1) * 2 - 1)
        ray: gm.Ray = {start, {math.cos(turn), 0, math.sin(turn)}}
        hit, kind := castRay(ray)
        reach: f32 = hit.t if kind != .NONE else 30
        end: gm.vec3 = gm.RayAt(ray, reach)
        middle: bool = k == FAN / 2
        kit.DrawLine(ctx, toScreen(start), toScreen(end), 2 if middle else 1, kit.DARK_GRAY if middle else kit.GRAY)
        if kind != .NONE {
            hits += 1
            kit.DrawCircle(ctx, toScreen(hit.point), 4, kindColour(kind))
            kit.DrawLine(ctx, toScreen(hit.point), toScreen(hit.point + hit.normal * 0.6), 1, kindColour(kind))
        }
        if middle { centre_hit, centre_kind = hit, kind }
    }
    kit.DrawCircle(ctx, toScreen(start), 5, kit.BLACK)
    kit.Slider(ctx, {10, 40, 260, 28}, "height of the rays", &height, -3, 3)
    kit.DrawText(ctx, "rays from the black point fly at one height through the scene seen from above; the dot colour says what was hit, the tick is the normal", {10, 10}, 16, kit.DARK_GRAY)
    kit.DrawText(ctx, "left click: move the start, mouse: aim", {290, 48}, 16, kit.DARK_GRAY)
}

script: []kit.Step = {
    // along +x from (-7, 0, 0) the first thing met is the sphere at (3, 0, 0) of radius 1.5
    kit.MoveTo({SCREEN_CENTRE.x + 3 * UNIT, SCREEN_CENTRE.y}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return centre_kind == .SPHERE && abs(centre_hit.t - 8.5) < 0.01 && abs(centre_hit.normal.x + 1) < 0.01 }, "the aimed ray hits the sphere's near side"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return hits >= 3 }, "the fan hits several shapes"),
    // toward the box: it meets the face at x = -5
    kit.MoveTo({SCREEN_CENTRE.x - 3.5 * UNIT, SCREEN_CENTRE.y - 2.5 * UNIT}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return centre_kind == .BOX && abs(centre_hit.normal.x + 1) < 0.01 && abs(centre_hit.point.x + 5) < 0.01 }, "the aimed ray hits the box's face"),
    // toward the capsule's cylinder part
    kit.MoveTo({SCREEN_CENTRE.x - 4.5 * UNIT, SCREEN_CENTRE.y + 4 * UNIT}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return centre_kind == .CAPSULE }, "the aimed ray hits the capsule"),
    kit.Wait(1),
    kit.Capture("geometry3d_rays_end"),
    kit.Wait(1),
}
