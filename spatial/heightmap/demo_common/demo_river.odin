#+private file
package demo_common

// A river drawn by hand over the world map. It starts from the way the generated water runs (`HeightmapFlowTrace` from the highest sample that gathers enough water), then the artist
// owns it: drag a point to move it, click beside the river to add a point where the path is nearest, change the width, depth and bank of the selected point with the sliders. After every
// edit the map is made again, the levels are fitted to the ground (`HeightmapRiverFitLevels`, so the water never runs uphill), the bed is carved (`HeightmapCarveRiver`) and the samples
// under the water are marked (`HeightmapRiverMask`, painted blue). The readout under the mouse is `HeightmapRiverWater`: in the water or not, how deep, which way the current runs.

import "core:fmt"
import "core:math"
import kit "../../../demo_kit"
import hm ".."

@(private="package")
demo_river: kit.Demo = {
    name = "river",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

MAP :: kit.Rect{20, 40, 640, 640}
PIXELS :: f32(MAP.z) / (N - 1)
PANEL_X :: f32(680)
MAX_POINTS :: 24
GRAB_RADIUS :: f32(10)        // pixels
SINK :: f32(1)                // the water stands this far under the ground of a point

texture: kit.Texture
point_store: [MAX_POINTS]hm.HeightmapRiverPoint
point_count: int
river: hm.HeightmapRiver
mask: [N * N]u8
selected: int                 // the index of the selected point inside its kind, -1 none
selected_kind: int            // 0 the main river, 1 the branch that joins it, 2 the lake
BRANCH_POINTS :: 4
LAKE_POINTS :: 8
branch_store: [BRANCH_POINTS]hm.HeightmapRiverPoint
branch: hm.HeightmapRiver
lake_store: [LAKE_POINTS][2]f32
lake: hm.HeightmapLake
lake_on: bool
OUTLET_POINTS :: 8
outlet_store: [OUTLET_POINTS]hm.HeightmapRiverPoint   // the river that leaves the lake at its lowest rim, made again at every rebuild
outlet: hm.HeightmapRiver
grabbing: bool
dirty: bool

hover_valid: bool
hover_point: [2]f32
hover_water: hm.HeightmapRiverWaterInfo

init :: proc(ctx: ^kit.Context) {
    WorldReset()
    texture = {}
    selected, selected_kind, grabbing = -1, 0, false
    startRiver()
    dirty = true
}

finit :: proc(ctx: ^kit.Context) {
    if texture != {} { kit.TextureUnload(ctx, texture) }
    texture = {}
}

worldOf :: proc(screen: kit.Vec2) -> [2]f32 {
    p: [2]f32 = {(screen.x - MAP.x) / PIXELS * CELL, (screen.y - MAP.y) / PIXELS * CELL}
    return {clamp(p.x, 0, WORLD_SIZE), clamp(p.y, 0, WORLD_SIZE)}
}

screenOf :: proc(world: [2]f32) -> kit.Vec2 {
    return {MAP.x + world.x / CELL * PIXELS, MAP.y + world.y / CELL * PIXELS}
}

setPoints :: proc(count: int) {
    point_count = count
    hm.HeightmapRiverInit(&river, point_store[:count], 0.5)
}

// The generated water as a first draft: of the samples on land that gather 100 samples of water, the one whose water runs longest over land before it reaches the sea, then downstream every
// 10 samples. (The highest such sample is often a short stub at the map's border.)
startRiver :: proc() {
    best: int = -1
    best_steps: int
    sea_height: f32 = sea * vscale
    for i in 0 ..< N * N {
        if flow[i] / (CELL * CELL) < 100 || store[i] <= sea_height + 0.1 * vscale { continue }
        steps: int
        for at := i; drain[at] >= 0 && store[at] > sea_height + 0.5 && steps < 400; at = int(drain[at]) { steps += 1 }
        if steps > best_steps { best, best_steps = i, steps }
    }
    trace: [MAX_POINTS][2]f32
    count: int
    if best >= 0 {
        count = hm.HeightmapFlowTrace(&terrain, drain[:], f32(best % N) * CELL, f32(best / N) * CELL, trace[:], 10)
        // the sea is not a river: points on it are left out
        for count > 2 {
            h, _ := hm.HeightmapHeight(&terrain, trace[count - 1].x, trace[count - 1].y)
            if h > sea_height + 0.5 { break }
            count -= 1
        }
    }
    if count < 3 {
        // no land with a river on this map: a line across it
        trace[0], trace[1], trace[2] = {600, 800}, {2000, 1400}, {3300, 2600}
        count = 3
    }
    for i in 0 ..< count { point_store[i] = {trace[i], 40, 5, 0, 32} }
    setPoints(count)
    startExtras()
}

// A branch that comes in from one side and joins the main river (its last point is put on the river at every rebuild), and a lake on the other side
startExtras :: proc() {
    from: hm.HeightmapRiverSample = hm.HeightmapRiverAt(&river, f32(point_count - 1) * 0.55)
    side: [2]f32 = {-from.tangent.y, from.tangent.x}
    for k in 0 ..< BRANCH_POINTS {
        offset: f32 = 360 - 120 * f32(k)
        at: [2]f32 = from.position + side * offset - from.tangent * (200 - 60 * f32(k))
        branch_store[k] = {inside(at), 28, 3, 0, 24}
    }
    hm.HeightmapRiverInit(&branch, branch_store[:], 0.5)
    centre: [2]f32 = inside(from.position - side * 380 + from.tangent * 80)
    for k in 0 ..< LAKE_POINTS {
        angle: f32 = f32(k) * math.TAU / LAKE_POINTS
        radius: f32 = 150 + 40 * math.sin(f32(k) * 2.3)
        lake_store[k] = inside(centre + {math.cos(angle), math.sin(angle)} * radius)
    }
    lake = {points = lake_store[:], depth = 8, shore = 80, bank = 60}
    lake_on = true
}

inside :: proc(p: [2]f32) -> [2]f32 {
    return {clamp(p.x, 40, WORLD_SIZE - 40), clamp(p.y, 40, WORLD_SIZE - 40)}
}

// Makes the map again, then the river on it: levels from the ground, the bed carved, the water marked and painted, the picture
rebuildRiver :: proc(ctx: ^kit.Context) {
    classify = true
    WorldRefresh()
    hm.HeightmapRiverFitLevels(&terrain, &river, SINK)
    hm.HeightmapRiverFitLevels(&terrain, &branch, SINK)
    hm.HeightmapRiverJoin(&branch, &river)
    outlet_count: int
    if lake_on {
        outflow: [2]f32 = hm.HeightmapLakeFitLevel(&terrain, &lake, 0.5)
        outlet_count = hm.HeightmapRiverFromLake(&terrain, &lake, outflow, drain[:], outlet_store[:], 28, 3, 24, 8, SINK)
    }
    hm.HeightmapRiverInit(&outlet, outlet_store[:outlet_count])
    hm.HeightmapCarveRiver(&terrain, &river)
    hm.HeightmapCarveRiver(&terrain, &outlet)
    hm.HeightmapCarveRiver(&terrain, &branch)
    if lake_on { hm.HeightmapCarveLake(&terrain, &lake) }
    for &m in mask { m = 0 }
    hm.HeightmapRiverMask(&terrain, &river, mask[:], 1)
    hm.HeightmapRiverMask(&terrain, &branch, mask[:], 1)
    hm.HeightmapRiverMask(&terrain, &outlet, mask[:], 1)
    if lake_on { hm.HeightmapLakeMask(&terrain, &lake, mask[:], 1) }
    paint()
    for i in 0 ..< N * N {
        if mask[i] == 1 { pixels[i * 4 + 0], pixels[i * 4 + 1], pixels[i * 4 + 2] = 45, 110, 215 }
    }
    if texture != {} { kit.TextureUnload(ctx, texture) }
    texture = kit.TextureFromPixels(ctx, N, N, pixels[:])
    dirty = false
}

// The point under a screen position: which kind and which one (the joined end of the branch cannot be moved, the rebuild puts it back on the river)
nearestPoint :: proc(screen: kit.Vec2) -> (kind, index: int) {
    kind, index = -1, -1
    best_distance: f32 = GRAB_RADIUS
    check :: proc(screen: kit.Vec2, at: [2]f32, best: ^f32) -> bool {
        p: kit.Vec2 = screenOf(at)
        d: f32 = math.sqrt((p.x - screen.x) * (p.x - screen.x) + (p.y - screen.y) * (p.y - screen.y))
        if d < best^ { best^ = d; return true }
        return false
    }
    for i in 0 ..< point_count { if check(screen, point_store[i].position, &best_distance) { kind, index = 0, i } }
    for i in 0 ..< BRANCH_POINTS - 1 { if check(screen, branch_store[i].position, &best_distance) { kind, index = 1, i } }
    if lake_on { for i in 0 ..< LAKE_POINTS { if check(screen, lake_store[i], &best_distance) { kind, index = 2, i } } }
    return
}

// A new point on the path where the mouse is nearest to it, with the numbers the river has there
insertPoint :: proc(at: [2]f32) -> int {
    if point_count >= MAX_POINTS { return -1 }
    t, _, sample, _ := hm.HeightmapRiverNearest(&river, at.x, at.y)
    index: int = min(int(t), point_count - 2) + 1
    for i := point_count; i > index; i -= 1 { point_store[i] = point_store[i - 1] }
    point_store[index] = {at, sample.width, sample.depth, sample.level, sample.bank}
    setPoints(point_count + 1)
    return index
}

removePoint :: proc(index: int) {
    if point_count <= 2 || index < 0 { return }
    for i in index ..< point_count - 1 { point_store[i] = point_store[i + 1] }
    setPoints(point_count - 1)
    selected = -1
    dirty = true
}

movePoint :: proc(kind, index: int, to: [2]f32) {
    switch kind {
    case 0: point_store[index].position = to
    case 1: branch_store[index].position = to
    case 2: lake_store[index] = to
    }
}

update :: proc(ctx: ^kit.Context) {
    mouse: kit.Vec2 = ctx.input.mouse_position
    over: bool = kit.PointInRect(mouse, MAP) && !ctx.ui_hover
    hover_valid = over
    if over {
        hover_point = worldOf(mouse)
        ok: bool
        hover_water, ok = hm.HeightmapRiverWater(&terrain, &river, hover_point.x, hover_point.y)
        hover_valid = ok
        if kit.MousePressed(&ctx.input) {
            if kind, hit := nearestPoint(mouse); hit >= 0 {
                selected, selected_kind = hit, kind
            } else {
                selected, selected_kind = insertPoint(hover_point), 0
                dirty = true
            }
            grabbing = selected >= 0
        }
    }
    if grabbing && (kit.MouseDown(&ctx.input) || kit.MouseReleased(&ctx.input)) && selected >= 0 {
        movePoint(selected_kind, selected, worldOf(mouse))
        dirty = true
    }
    if kit.MouseReleased(&ctx.input) { grabbing = false }
    if dirty { rebuildRiver(ctx) }
}

draw :: proc(ctx: ^kit.Context) {
    kit.DrawRect(ctx, {0, 0, 1280, 720}, kit.RAY_WHITE)
    if texture != {} { kit.DrawTexture(ctx, texture, MAP) }
    kit.DrawRectOutline(ctx, MAP, 1, kit.DARK_GRAY)
    kit.ClipBegin(ctx, MAP)
    STEPS :: 24
    last: kit.Vec2 = screenOf(hm.HeightmapRiverAt(&river, 0).position)
    for k in 1 ..= (point_count - 1) * STEPS {
        at: kit.Vec2 = screenOf(hm.HeightmapRiverAt(&river, f32(k) / STEPS).position)
        kit.DrawLine(ctx, last, at, 1, kit.YELLOW)
        last = at
    }
    last = screenOf(hm.HeightmapRiverAt(&branch, 0).position)
    for k in 1 ..= (BRANCH_POINTS - 1) * STEPS {
        at: kit.Vec2 = screenOf(hm.HeightmapRiverAt(&branch, f32(k) / STEPS).position)
        kit.DrawLine(ctx, last, at, 1, kit.YELLOW)
        last = at
    }
    if len(outlet.points) >= 2 {
        last = screenOf(hm.HeightmapRiverAt(&outlet, 0).position)
        for k in 1 ..= (len(outlet.points) - 1) * STEPS {
            at: kit.Vec2 = screenOf(hm.HeightmapRiverAt(&outlet, f32(k) / STEPS).position)
            kit.DrawLine(ctx, last, at, 1, kit.YELLOW)
            last = at
        }
    }
    if lake_on {
        for k in 0 ..< LAKE_POINTS { kit.DrawLine(ctx, screenOf(lake_store[k]), screenOf(lake_store[(k + 1) % LAKE_POINTS]), 1, kit.YELLOW) }
    }
    for i in 0 ..< point_count {
        at: kit.Vec2 = screenOf(point_store[i].position)
        pick: bool = selected_kind == 0 && i == selected
        kit.DrawCircle(ctx, at, 7 if pick else 5, kit.BLACK)
        kit.DrawCircle(ctx, at, 5 if pick else 3, kit.WHITE if i != 0 else kit.GREEN)
    }
    for i in 0 ..< BRANCH_POINTS - 1 {
        at: kit.Vec2 = screenOf(branch_store[i].position)
        pick: bool = selected_kind == 1 && i == selected
        kit.DrawCircle(ctx, at, 7 if pick else 5, kit.BLACK)
        kit.DrawCircle(ctx, at, 5 if pick else 3, kit.WHITE)
    }
    if lake_on {
        for i in 0 ..< LAKE_POINTS {
            at: kit.Vec2 = screenOf(lake_store[i])
            pick: bool = selected_kind == 2 && i == selected
            kit.DrawCircle(ctx, at, 7 if pick else 5, kit.BLACK)
            kit.DrawCircle(ctx, at, 5 if pick else 3, kit.Color{120, 200, 255, 255})
        }
    }
    kit.ClipEnd(ctx)
    drawReadout(ctx)
    drawControls(ctx)
}

drawReadout :: proc(ctx: ^kit.Context) {
    x: f32 = PANEL_X
    kit.DrawText(ctx, "drag a point to move it, click beside the river to add one", {x, 44}, 16, kit.BLACK)
    kit.DrawText(ctx, fmt.tprintf("%d points, %.0f m of river", point_count, hm.HeightmapRiverLength(&river)), {x, 68}, 16, kit.BLACK)
    if !hover_valid {
        kit.DrawText(ctx, "move the mouse over the map", {x, 100}, 16, kit.GRAY)
        return
    }
    w: hm.HeightmapRiverWaterInfo = hover_water
    if lake_on {
        if l := hm.HeightmapLakeWater(&terrain, &lake, hover_point.x, hover_point.y); l.in_water {
            kit.DrawText(ctx, fmt.tprintf("in the lake: %.1f m deep, surface %.1f m", l.depth, l.level), {x, 100}, 16, kit.BLACK)
            return
        }
    }
    if w.in_water {
        kit.DrawText(ctx, fmt.tprintf("in the water: %.1f m deep, surface %.1f m", w.depth, w.level), {x, 100}, 16, kit.BLACK)
        kit.DrawText(ctx, fmt.tprintf("current %.2f %.2f", w.current.x, w.current.y), {x, 120}, 16, kit.BLACK)
    } else {
        kit.DrawText(ctx, fmt.tprintf("on land, %.0f m from the river", w.distance), {x, 100}, 16, kit.BLACK)
    }
}

drawControls :: proc(ctx: ^kit.Context) {
    x: f32 = PANEL_X
    switch {
    case selected >= 0 && selected_kind < 2:
        p: ^hm.HeightmapRiverPoint = &point_store[selected] if selected_kind == 0 else &branch_store[selected]
        kit.DrawText(ctx, fmt.tprintf("%s point %d", "river" if selected_kind == 0 else "branch", selected), {x, 180}, 16, kit.BLACK)
        if kit.Slider(ctx, {x, 210, 300, 22}, "width", &p.width, 16, 120) { dirty = true }
        if kit.Slider(ctx, {x, 238, 300, 22}, "depth", &p.depth, 0.5, 20) { dirty = true }
        if kit.Slider(ctx, {x, 266, 300, 22}, "bank", &p.bank, 0, 120) { dirty = true }
    case selected >= 0:
        kit.DrawText(ctx, fmt.tprintf("lake point %d", selected), {x, 180}, 16, kit.BLACK)
        if kit.Slider(ctx, {x, 210, 300, 22}, "depth", &lake.depth, 1, 30) { dirty = true }
        if kit.Slider(ctx, {x, 238, 300, 22}, "shore", &lake.shore, 0, 200) { dirty = true }
        if kit.Slider(ctx, {x, 266, 300, 22}, "bank", &lake.bank, 0, 200) { dirty = true }
    case:
        kit.DrawText(ctx, "click a point to change its width, depth and bank", {x, 180}, 16, kit.GRAY)
    }
    if kit.Button(ctx, {x, 320, 140, 28}, "Remove point") { if selected_kind == 0 { removePoint(selected) } }
    if kit.Button(ctx, {x + 150, 320, 150, 28}, "Draft again") {
        startRiver()
        selected, dirty = -1, true
    }
    if kit.Button(ctx, {x + 310, 320, 140, 28}, "Lake: on" if lake_on else "Lake: off") {
        lake_on = !lake_on
        selected, dirty = -1, true
    }
}

rules: []kit.Step = {
    // the water never runs uphill and every point stays on the map
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        for i in 0 ..< point_count {
            p: hm.HeightmapRiverPoint = point_store[i]
            if p.position.x < 0 || p.position.y < 0 || p.position.x > WORLD_SIZE || p.position.y > WORLD_SIZE { return false }
            if i > 0 && p.level > point_store[i - 1].level + 1e-4 { return false }
        }
        return true
    }, "the levels never rise downstream and the points are on the map"),
    // the bed is carved where the artist put the points: the ground at a point is no higher than its bed (the points lie between samples, so some slack)
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        if dirty { return true }
        for i in 0 ..< point_count {
            p: hm.HeightmapRiverPoint = point_store[i]
            // narrower than three cells the bed falls between the samples and may not show
            if p.width < 24 { continue }
            ground, _ := hm.HeightmapHeight(&terrain, p.position.x, p.position.y)
            if ground > p.level - p.depth * 0.4 + 0.2 { return false }
        }
        return true
    }, "the ground at every point is cut down to its bed"),
    // the branch ends on the river, with its level and depth
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        if dirty { return true }
        end: hm.HeightmapRiverPoint = branch_store[BRANCH_POINTS - 1]
        _, distance, sample, _ := hm.HeightmapRiverNearest(&river, end.position.x, end.position.y)
        joined: bool = distance < 0.5 && end.level == sample.level && end.depth == sample.depth
        // and the river out of the lake starts at the lake's level
        return joined && (!lake_on || len(outlet.points) == 0 || outlet.points[0].level == lake.level)
    }, "the branch ends on the river and the river out of the lake starts at its level"),
    // the middle of the lake is under its water
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        if dirty || !lake_on { return true }
        centre: [2]f32
        for p in lake_store { centre += p / LAKE_POINTS }
        if !hm.HeightmapLakeContains(&lake, centre.x, centre.y) { return true }
        return hm.HeightmapLakeWater(&terrain, &lake, centre.x, centre.y).in_water
    }, "the middle of the lake is under its water"),
}

count_before: int
moved_to: [2]f32

script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return point_count >= 3 && hm.HeightmapRiverLength(&river) > 100 }, "the river starts from the generated water"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // the middle of the water is in the water, at the depth of the bed under the surface
        p: [2]f32 = hm.HeightmapRiverAt(&river, 1).position
        info, ok := hm.HeightmapRiverWater(&terrain, &river, p.x, p.y)
        return ok && info.in_water && info.depth > 1
    }, "a point of the river is in the water"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // the branch is a second river that ends in the first, carved to the same bed there
        end: hm.HeightmapRiverPoint = branch_store[BRANCH_POINTS - 1]
        info, ok := hm.HeightmapRiverWater(&terrain, &river, end.position.x, end.position.y)
        return ok && info.in_water && info.distance < 0.5
    }, "the branch joins the river"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        centre: [2]f32
        for p in lake_store { centre += p / LAKE_POINTS }
        info := hm.HeightmapLakeWater(&terrain, &lake, centre.x, centre.y)
        return lake_on && info.in_water && info.depth > 2
    }, "the lake holds water in its middle"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return len(outlet.points) >= 2 }, "a river leaves the lake"),
    // the lake switches off and on
    kit.Click({1060, 334}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        centre: [2]f32
        for p in lake_store { centre += p / LAKE_POINTS }
        return !lake_on && !hm.HeightmapLakeWater(&terrain, &lake, centre.x, centre.y).in_water && len(outlet.points) == 0
    }, "no lake and no river out of it with the lake off"),
    kit.Click({1060, 334}),
    kit.Wait(2),
    // drag a point: it follows the mouse and the river is cut there
    kit.Drag({320, 101}, {365, 140}, 8),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        want: [2]f32 = worldOf({365, 140})
        p: [2]f32 = point_store[5].position
        return selected == 5 && abs(p.x - want.x) < CELL && abs(p.y - want.y) < CELL
    }, "a dragged point follows the mouse"),
    // the width slider changes the selected point and the water gets wider there
    kit.Check(proc(ctx: ^kit.Context) -> bool { moved_to = {point_store[5].width, 0}; return true }, "the width before"),
    kit.Drag({820, 221}, {950, 221}, 6),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return point_store[5].width > moved_to.x + 10 }, "the width slider widens the selected point"),
    // a click beside the river adds a point, removing takes it away again
    kit.Check(proc(ctx: ^kit.Context) -> bool { count_before = point_count; return true }, "the points before"),
    kit.Click({150, 300}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return point_count == count_before + 1 }, "a click beside the river adds a point"),
    kit.Click({750, 334}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return point_count == count_before }, "Remove point takes it away"),
    // the generated draft comes back
    kit.Click({905, 334}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return point_count >= 3 && point_store[5].width == 40 }, "Draft again starts over from the generated water"),
    kit.MoveTo({330, 125}),
    kit.Wait(2),
    kit.Capture("river"),
}
