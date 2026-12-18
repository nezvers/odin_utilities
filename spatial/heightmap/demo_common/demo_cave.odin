#+private file
package demo_common

// A cave under the ground, side on. The ground is a heightmap (a strip 256 m long) with a hole cut in it and a thin ground (`HeightmapSetThickness`): solid only 4 m under the
// surface, so the room below it is not "inside the ground". The room is three boxes (floor and two walls), the game's own geometry. The walker is one capsule moved the way a physics
// layer combines colliders: the sweeps of the heightmap and of the boxes, the smallest `t`, one slide. Walk (A D) to the hole and fall into the cave; Space jumps; the toggle closes and
// opens the hole (`HeightmapCutHole`); the rim button gives the hole walls (`HeightmapSetRim`). The line from the walker to the mouse is `HeightmapRaycast` and `RaycastBox`: green when it reaches the mouse, red where something stops it.

import "core:fmt"
import "core:math"
import "core:math/linalg"
import kit "../../../demo_kit"
import hm ".."
import geo "../../geometry3d"

@(private="package")
demo_cave: kit.Demo = {
    name = "cave",
    init = init,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

STRIP_W :: 129
STRIP_D :: 9
STRIP_CELL :: f32(2)
LANE :: f32(8)                // z of the walker: the middle of the strip
THICKNESS :: f32(4)
HOLE_LOW :: [2]f32{100, -1}
HOLE_HIGH :: [2]f32{116, 17}
SCALE :: f32(12)              // pixels per metre
RADIUS :: f32(0.4)
STEP :: f32(1) / 60

strip_store: [STRIP_W * STRIP_D]f32
strip_holes: [(STRIP_W - 1) * (STRIP_D - 1)]u8
strip_parts: [(STRIP_W - 1) * (STRIP_D - 1)]u16   // the fine holes: parts of a cell
SLOT_LOW :: [2]f32{124, -1}                     // a slot 2 m wide, a quarter of a cell at either end: only fine holes can do that
SLOT_HIGH :: [2]f32{126, 17}
slot_on: bool
strip: hm.Heightmap
// the room: floor (top at 10) and two walls, all under the ground (its lowest surface is at 19 and the ground's slab reaches 4 down)
boxes: [3]geo.Box = {{{88, 0, -2}, {132, 10, 18}}, {{88, 0, -2}, {92, 14, 18}}, {{128, 0, -2}, {132, 14, 18}}}
FLOOR_TOP :: f32(10)

foot: [3]f32
speed_y: f32
on_ground: bool
hole_open: bool
rim_on: bool
floor_on: bool
RIM_DEPTH :: f32(8)
FLOOR_DEPTH :: f32(8)
camera: f32
mouse_world: [2]f32
ray_end: [2]f32
ray_clear: bool

surfaceAt :: proc(x: f32) -> f32 {
    return 30 + 8 * math.sin(x * 0.05) + 3 * math.sin(x * 0.19)
}

init :: proc(ctx: ^kit.Context) {
    hm.HeightmapInit(&strip, strip_store[:], STRIP_W, STRIP_D, STRIP_CELL)
    for iz in 0 ..< STRIP_D { for ix in 0 ..< STRIP_W { strip.heights[iz * STRIP_W + ix] = surfaceAt(f32(ix) * STRIP_CELL) } }
    hm.HeightmapRefresh(&strip)
    for &h in strip_holes { h = 0 }
    hm.HeightmapSetHoles(&strip, strip_holes[:])
    for &m in strip_parts { m = 0 }
    hm.HeightmapSetFineHoles(&strip, strip_parts[:])
    slot_on = false
    hm.HeightmapSetThickness(&strip, THICKNESS)
    hm.HeightmapCutHole(&strip, HOLE_LOW, HOLE_HIGH)
    hole_open = true
    rim_on, floor_on = false, false
    hm.HeightmapSetFloor(&strip, 0)
    hm.HeightmapSetRim(&strip, 0)
    restart()
}

// The rim and the floor of the hole from the two buttons (a floor needs walls as deep as itself: `HeightmapSetFloor` raises the rim, switching the floor off puts it back)
applyGround :: proc() {
    hm.HeightmapSetFloor(&strip, FLOOR_DEPTH if floor_on else 0)
    strip.rim_depth = max(RIM_DEPTH if rim_on else 0, FLOOR_DEPTH if floor_on else 0)
}

restart :: proc() {
    foot = {84, surfaceAt(84) + 0.5, LANE}
    speed_y, on_ground = 0, false
}

ends :: proc() -> (a, b: [3]f32) {
    return foot + {0, RADIUS, 0}, foot + {0, 1.4, 0}
}

// One move of the capsule among the ground and the boxes: every collider is swept, the nearest hit wins, the rest of the move slides along it
slide :: proc(a, b: [3]f32, delta: [3]f32) -> [3]f32 {
    moved: [3]f32
    remaining: [3]f32 = delta
    for _ in 0 ..< 4 {
        best, ok := hm.HeightmapCapsuleSweep(&strip, a + moved, b + moved, RADIUS, remaining)
        for box in boxes {
            if h, got := geo.SweepCapsuleBox({a + moved, b + moved, RADIUS}, remaining, box); got && (!ok || h.t < best.t) { best, ok = h, true }
        }
        if !ok { return moved + remaining }
        if best.normal == {} { return moved }
        moved += remaining * best.t + best.normal * hm.HEIGHTMAP_SLIDE_SKIN
        remaining *= 1 - best.t
        remaining -= best.normal * linalg.dot(remaining, best.normal)
    }
    return moved
}

update :: proc(ctx: ^kit.Context) {
    input: ^kit.Input = &ctx.input
    wish: f32
    if !ctx.ui_focus {
        if kit.KeyDown(input, .A) || kit.KeyDown(input, .LEFT) { wish -= 1 }
        if kit.KeyDown(input, .D) || kit.KeyDown(input, .RIGHT) { wish += 1 }
        if on_ground && (kit.KeyPressed(input, .SPACE) || kit.KeyPressed(input, .W)) { speed_y = 9 }
    }
    speed_y -= 25 * STEP
    delta: [3]f32 = {wish * 8 * STEP, speed_y * STEP, 0}
    a, b := ends()
    moved: [3]f32 = slide(a, b, delta)
    on_ground = speed_y < 0 && moved.y > delta.y + 1e-4
    if on_ground { speed_y = 0 }
    if speed_y > 0 && moved.y < delta.y - 1e-4 { speed_y = 0 }
    foot += moved
    foot.z = LANE
    foot.x = clamp(foot.x, 1, 255)
    // the ground may have been closed over the walker, or it may stand in a corner: out of the ground (never moves it in a cave: the ground is thin)
    ra, rb: [3]f32 = ends()
    if hm.HeightmapCapsuleResolve(&strip, &ra, &rb, RADIUS) { foot += ra - (foot + {0, RADIUS, 0}) }

    camera = clamp(foot.x, 53, 203)
    mouse: kit.Vec2 = input.mouse_position
    mouse_world = {camera + (mouse.x - 640) / SCALE, (620 - mouse.y) / SCALE}
    castToMouse()
}

// The line from the chest to the mouse, as far as the ground and the boxes let it go
castToMouse :: proc() {
    from: [3]f32 = foot + {0, 1.2, 0}
    to: [3]f32 = {mouse_world.x, mouse_world.y, LANE}
    d: [3]f32 = to - from
    length: f32 = linalg.length(d)
    ray_end, ray_clear = mouse_world, true
    if length < 1e-3 { return }
    ray: geo.Ray = {from, d / length}
    nearest: f32 = length
    if h, ok := hm.HeightmapRaycast(&strip, ray, length); ok { nearest = min(nearest, h.t) }
    for box in boxes {
        if h, ok := geo.RaycastBox(ray, box, length); ok { nearest = min(nearest, h.t) }
    }
    if nearest < length {
        ray_clear = false
        p: [3]f32 = from + ray.direction * nearest
        ray_end = {p.x, p.y}
    }
}

sx :: proc(world_x: f32) -> f32 { return 640 + (world_x - camera) * SCALE }
sy :: proc(world_y: f32) -> f32 { return 620 - world_y * SCALE }

draw :: proc(ctx: ^kit.Context) {
    SKY :: kit.Color{190, 215, 240, 255}
    ROCK :: kit.Color{112, 96, 82, 255}
    AIR :: kit.Color{38, 38, 48, 255}
    kit.DrawRect(ctx, {0, 0, 1280, 720}, SKY)
    for px: f32 = 0; px < 1280; px += 2 {
        world_x: f32 = camera + (px - 640) / SCALE
        if world_x < 0 || world_x > STRIP_CELL * (STRIP_W - 1) { continue }
        surface, _ := hm.HeightmapHeight(&strip, world_x, LANE)
        in_hole: bool = hm.HeightmapHole(&strip, world_x, LANE)
        in_room: bool = world_x > 92 && world_x < 128
        if in_hole {
            kit.DrawRect(ctx, {px, sy(FLOOR_TOP), 2, FLOOR_TOP * SCALE + 100}, ROCK)
            continue
        }
        // rock down to the slab, the slab itself on top, and the air of the room where the room is
        kit.DrawRect(ctx, {px, sy(surface - THICKNESS), 2, (surface - THICKNESS) * SCALE + 100}, ROCK)
        kit.DrawRect(ctx, {px, sy(surface), 2, THICKNESS * SCALE}, {86, 140, 72, 255})
        if in_room { kit.DrawRect(ctx, {px, sy(surface - THICKNESS), 2, (surface - THICKNESS - FLOOR_TOP) * SCALE}, AIR) }
    }
    if floor_on && hole_open {
        for px: f32 = 0; px < 1280; px += 2 {
            world_x: f32 = camera + (px - 640) / SCALE
            if hm.HeightmapHole(&strip, world_x, LANE) {
                top, _ := hm.HeightmapHeight(&strip, world_x, LANE)
                kit.DrawRect(ctx, {px, sy(top - FLOOR_DEPTH), 2, 4}, {60, 40, 30, 255})
            }
        }
    }
    if (rim_on || floor_on) && hole_open {
        // the walls of the hole: they hang from the surface at its two edges
        for edge in ([2]f32{HOLE_LOW.x, HOLE_HIGH.x}) {
            top, _ := hm.HeightmapHeight(&strip, edge, LANE)
            kit.DrawRect(ctx, {sx(edge) - 2, sy(top), 4, (RIM_DEPTH if rim_on else FLOOR_DEPTH) * SCALE}, {60, 40, 30, 255})
        }
    }
    for box in boxes {
        kit.DrawRect(ctx, {sx(box.min.x), sy(box.max.y), (box.max.x - box.min.x) * SCALE, (box.max.y - box.min.y) * SCALE}, {138, 138, 150, 255})
    }
    a, b := ends()
    kit.DrawCircle(ctx, {sx(a.x), sy(a.y)}, RADIUS * SCALE, kit.ORANGE)
    kit.DrawCircle(ctx, {sx(b.x), sy(b.y)}, RADIUS * SCALE, kit.ORANGE)
    kit.DrawRect(ctx, {sx(a.x) - RADIUS * SCALE, sy(b.y), 2 * RADIUS * SCALE, (b.y - a.y) * SCALE}, kit.ORANGE)
    chest: kit.Vec2 = {sx(foot.x), sy(foot.y + 1.2)}
    kit.DrawLine(ctx, chest, {sx(ray_end.x), sy(ray_end.y)}, 2, kit.GREEN if ray_clear else kit.RED)

    kit.DrawText(ctx, "A D walk, Space jump. The line is a ray cast from the walker to the mouse.", {20, 60}, 16, kit.BLACK)
    place: string = "in the cave" if foot.y < FLOOR_TOP + 3 && foot.x > 92 && foot.x < 128 else "outside"
    kit.DrawText(ctx, fmt.tprintf("x %.1f  height %.1f  %s  %s", foot.x, foot.y, place, "on the ground" if on_ground else "in the air"), {20, 84}, 16, kit.BLACK)
    if kit.Button(ctx, {20, 20, 150, 28}, "Toggle hole") {
        hole_open = !hole_open
        hm.HeightmapCutHole(&strip, HOLE_LOW, HOLE_HIGH, hole_open)
    }
    if kit.Button(ctx, {180, 20, 120, 28}, "Restart") { restart() }
    if kit.Button(ctx, {310, 20, 150, 28}, "Rim wall: on" if rim_on else "Rim wall: off") {
        rim_on = !rim_on
        applyGround()
    }
    if kit.Button(ctx, {630, 20, 150, 28}, "Slot: on" if slot_on else "Slot: off") {
        slot_on = !slot_on
        hm.HeightmapCutHoleFine(&strip, SLOT_LOW, SLOT_HIGH, slot_on)
    }
    if kit.Button(ctx, {470, 20, 150, 28}, "Floor: on" if floor_on else "Floor: off") {
        floor_on = !floor_on
        applyGround()
    }
}

rules: []kit.Step = {
    // the capsule is never inside the ground or a box
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        a, b := ends()
        for box in boxes { if geo.OverlapsCapsuleBox({a, b, RADIUS - 0.03}, box) { return false } }
        return !hm.HeightmapCapsuleBlocked(&strip, a, b, RADIUS * 0.85 - 0.02)
    }, "the walker is never inside the ground or the room"),
}

script: []kit.Step = {
    kit.Wait(30),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return on_ground && foot.y > 15 }, "the walker stands on the ground"),
    // walk to the hole and fall into the room
    kit.Hold(.D, 230),
    kit.Wait(80),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return on_ground && abs(foot.y - FLOOR_TOP) < 0.05 && foot.x > 92 && foot.x < 128 }, "the walker fell through the hole and stands on the floor of the cave"),
    // the wall stops it
    kit.Hold(.A, 300),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return foot.x > 92.3 && foot.x < 93.5 && foot.y < FLOOR_TOP + 1 }, "the wall of the room stops the walker"),
    // a jump in the cave does not come out of the ground
    kit.Tap(.SPACE),
    kit.Wait(70),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return foot.y < FLOOR_TOP + 3 && on_ground }, "a jump in the cave lands in the cave"),
    // the line to the mouse is stopped by the roof of the cave
    kit.MoveTo({640, 80}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ray_clear && ray_end.y < 20 }, "the line up through the ground is stopped by it"),
    // closing the hole: nothing falls through it any more
    kit.Click({95, 34}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !hm.HeightmapHole(&strip, 108, LANE) }, "the toggle closes the hole"),
    kit.Click({95, 34}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return hm.HeightmapHole(&strip, 108, LANE) }, "and opens it again"),
    // a rim gives the hole walls: a sphere inside it is stopped sideways, without the rim it is not
    kit.Check(proc(ctx: ^kit.Context) -> bool { _, hit := hm.HeightmapSphereSweep(&strip, {108, 20, LANE}, 0.5, {-10, 0, 0}); return !hit }, "without a rim the hole has no sides"),
    kit.Click({385, 34}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { _, hit := hm.HeightmapSphereSweep(&strip, {108, 20, LANE}, 0.5, {-10, 0, 0}); return hit }, "with a rim the sphere meets the wall of the hole"),
    kit.Click({385, 34}),
    kit.Wait(2),
    // a floor makes the hole a pit: a sphere dropped into it stops on the floor instead of falling to the room
    kit.Check(proc(ctx: ^kit.Context) -> bool { _, hit := hm.HeightmapSphereSweep(&strip, {108, 40, LANE}, 0.5, {0, -40, 0}); return !hit }, "without a floor a sphere falls through the hole"),
    kit.Click({545, 34}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        h, hit := hm.HeightmapSphereSweep(&strip, {108, 40, LANE}, 0.5, {0, -40, 0})
        floor, ok := hm.HeightmapFloorHeight(&strip, 108, LANE)
        // the floor slopes with the ground: the centre rests a radius over it, a little more on a slope
        rest: f32 = 40 - 40 * h.t - floor
        return hit && ok && rest > 0.45 && rest < 1.2
    }, "with a floor it lands on it"),
    kit.Click({545, 34}),
    kit.Wait(2),
    // a slot cut in parts of cells: 2 m wide, so a capsule fits and a sphere of 1.5 does not
    kit.Check(proc(ctx: ^kit.Context) -> bool { _, hit := hm.HeightmapSphereSweep(&strip, {125, 40, LANE}, 0.5, {0, -40, 0}); return hit }, "the ground is closed where the slot will be"),
    kit.Click({705, 34}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        _, small := hm.HeightmapSphereSweep(&strip, {125, 40, LANE}, 0.5, {0, -40, 0})
        _, wide := hm.HeightmapSphereSweep(&strip, {125, 40, LANE}, 1.5, {0, -40, 0})
        return !small && wide && hm.HeightmapHole(&strip, 125, LANE) && !hm.HeightmapHole(&strip, 123.5, LANE) && !hm.HeightmapHole(&strip, 126.5, LANE)
    }, "a slot of parts of cells lets a sphere of 0.5 through and stops one of 1.5"),
    // the line up through the open hole goes out
    kit.Click({385, 34}),
    kit.Hold(.D, 20),
    kit.MoveTo({640, 80}),
    kit.Wait(2),
    kit.Capture("cave"),
}
