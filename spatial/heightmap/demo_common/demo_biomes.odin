#+private file
package demo_common

// A map made with the noise library and asked through the heightmap: elevation, temperature and moisture are three noise fields, the biome of every sample comes from
// them (water below the sea level, beach, then by temperature and moisture, rock on steep slopes and high ground, snow at the top), and the picture is lit with the normals
// of `HeightmapNormal`. Drag over the map to lay a line: the profile on the right is `HeightmapHeight` along it, and every point of it is tested for line of sight from an eye
// at the start with `HeightmapLineOfSight` (green seen, red hidden). Erode runs `HeightmapErode` on the heights and Rain `HeightmapErodeHydraulic` (valleys and silt). Rivers are drawn where `HeightmapFlow` gathers the water of 60 samples or more (the readout gives the catchment as "water"). Drop ball lets a ball fall on the map; WASD or the arrows roll it, and
// `HeightmapSphereSlide` keeps it on the ground, up the slopes and along the cliffs.

import "core:fmt"
import "core:math"
import kit "../../../demo_kit"
import hm ".."

@(private="package")
demo_biomes: kit.Demo = {
    name = "biomes",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

MAP :: kit.Rect{20, 40, 640, 640}
PIXELS :: f32(MAP.z) / (N - 1)
PROFILE :: kit.Rect{680, 40, 580, 190}
PROFILE_SAMPLES :: 200

texture: kit.Texture
eye_height: f32

// the line laid over the map and what is seen along it
has_line: bool
dragging: bool
line_a, line_b: [2]f32
visible: [PROFILE_SAMPLES]bool
visible_count: int

// what is under the mouse, and the difference between the height asked and a ray from above (a rule reads it)
hover_valid: bool
hover_point: [2]f32
hover_height, hover_slope, hover_error: f32

// the ball: a sphere that falls and rolls over the map
BALL_RADIUS :: f32(0.7) * CELL
ball: [3]f32
ball_speed_y: f32
ball_on_ground: bool
has_ball: bool

init :: proc(ctx: ^kit.Context) {
    WorldReset()
    eye_height = 2 * CELL
    has_line, dragging, hover_valid, has_ball = false, false, false, false
    texture = {}
    refresh(ctx)
}

finit :: proc(ctx: ^kit.Context) {
    if texture != {} { kit.TextureUnload(ctx, texture) }
    texture = {}
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// the line

worldOf :: proc(screen: kit.Vec2) -> [2]f32 {
    return {(screen.x - MAP.x) / PIXELS * CELL, (screen.y - MAP.y) / PIXELS * CELL}
}

screenOf :: proc(world: [2]f32) -> kit.Vec2 {
    return {MAP.x + world.x / CELL * PIXELS, MAP.y + world.y / CELL * PIXELS}
}

linePoint :: proc(i: int) -> [2]f32 {
    t: f32 = f32(i) / f32(PROFILE_SAMPLES - 1)
    return line_a + (line_b - line_a) * t
}

// Sight from an eye above the first point to every point of the line
lookAlong :: proc() {
    ground, _ := hm.HeightmapHeight(&terrain, line_a.x, line_a.y)
    eye: [3]f32 = {line_a.x, ground + eye_height, line_a.y}
    visible_count = 0
    for i in 0 ..< PROFILE_SAMPLES {
        p: [2]f32 = linePoint(i)
        h, _ := hm.HeightmapHeight(&terrain, p.x, p.y)
        // a hair above the ground: the point itself is not its own blocker
        visible[i] = hm.HeightmapLineOfSight(&terrain, eye, {p.x, h + 0.05, p.y})
        if visible[i] { visible_count += 1 }
    }
}

// Makes what changed again: the noise fields, the heightmap, the biomes, the picture, the sight along the line
refresh :: proc(ctx: ^kit.Context) {
    WorldRefresh()
    if texture != {} { kit.TextureUnload(ctx, texture) }
    texture = kit.TextureFromPixels(ctx, N, N, pixels[:])
    if has_line { lookAlong() }
}

update :: proc(ctx: ^kit.Context) {
    if classify || regenerate { refresh(ctx) }
    mouse: kit.Vec2 = ctx.input.mouse_position
    over: bool = kit.PointInRect(mouse, MAP) && !ctx.ui_hover
    hover_valid = over
    if over {
        hover_point = worldOf(mouse)
        in_map: bool
        hover_height, in_map = hm.HeightmapHeight(&terrain, hover_point.x, hover_point.y)
        hover_slope = hm.HeightmapSlope(&terrain, hover_point.x, hover_point.y)
        // the independent check: a ray from above has to land where the height says
        down, ok := hm.HeightmapRaycast(&terrain, {{hover_point.x, vscale * 3, hover_point.y}, {0, -1, 0}})
        // (the last sliver of the picture lies past the last sample: the ray misses there, the height is the border's)
        hover_error = abs(down.point.y - hover_height) if ok else 0 if !in_map else 1000
        if kit.MousePressed(&ctx.input) {
            dragging, has_line = true, true
            line_a, line_b = hover_point, hover_point
        }
    }
    if dragging && kit.MouseDown(&ctx.input) {
        // the end follows the mouse, kept on the map
        end: [2]f32 = worldOf(mouse)
        line_b = {clamp(end.x, 0, f32(N - 1) * CELL), clamp(end.y, 0, f32(N - 1) * CELL)}
        lookAlong()
    }
    if kit.MouseReleased(&ctx.input) { dragging = false }
    if has_ball { rollBall(ctx) }
}

dropBall :: proc() {
    spot: [2]f32 = hover_point if hover_valid else {f32(N - 1) * CELL * 0.5, f32(N - 1) * CELL * 0.5}
    ground, _ := hm.HeightmapHeight(&terrain, spot.x, spot.y)
    ball = {spot.x, ground + 12 * CELL, spot.y}
    ball_speed_y, ball_on_ground, has_ball = 0, false, true
}

// One step of the ball: gravity and the keys make a move, the slide over the ground carries it out
rollBall :: proc(ctx: ^kit.Context) {
    STEP :: f32(1) / 60
    move: [2]f32
    if !ctx.ui_focus {
        if kit.KeyDown(&ctx.input, .A) || kit.KeyDown(&ctx.input, .LEFT) { move.x -= 1 }
        if kit.KeyDown(&ctx.input, .D) || kit.KeyDown(&ctx.input, .RIGHT) { move.x += 1 }
        if kit.KeyDown(&ctx.input, .W) || kit.KeyDown(&ctx.input, .UP) { move.y -= 1 }
        if kit.KeyDown(&ctx.input, .S) || kit.KeyDown(&ctx.input, .DOWN) { move.y += 1 }
    }
    // the ground may have changed under it (sea level, height, erosion, a new seed): out of it first
    hm.HeightmapResolveSphere(&terrain, &ball, BALL_RADIUS)
    ball_speed_y -= 25 * CELL * STEP
    delta: [3]f32 = {move.x * 9 * CELL * STEP, ball_speed_y * STEP, move.y * 9 * CELL * STEP}
    before: [3]f32 = ball
    moved, _ := hm.HeightmapSphereSlide(&terrain, ball, BALL_RADIUS, delta)
    // on the ground when the fall was stopped: it ended higher than the fall alone would have taken it
    ball_on_ground = ball_speed_y < 0 && moved.y > before.y + delta.y + 1e-4
    if ball_on_ground { ball_speed_y = 0 }
    // the map is a wall at its border
    limit: f32 = f32(N - 1) * CELL
    moved.x, moved.z = clamp(moved.x, 0, limit), clamp(moved.z, 0, limit)
    ball = moved
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// drawing

draw :: proc(ctx: ^kit.Context) {
    kit.DrawRect(ctx, {0, 0, 1280, 720}, kit.RAY_WHITE)
    if texture != {} { kit.DrawTexture(ctx, texture, MAP) }
    kit.DrawRectOutline(ctx, MAP, 1, kit.DARK_GRAY)
    if has_line {
        kit.ClipBegin(ctx, MAP)
        for i in 0 ..< PROFILE_SAMPLES - 1 {
            kit.DrawLine(ctx, screenOf(linePoint(i)), screenOf(linePoint(i + 1)), 3, kit.GREEN if visible[i] else kit.RED)
        }
        kit.DrawCircle(ctx, screenOf(line_a), 6, kit.WHITE)
        kit.DrawCircle(ctx, screenOf(line_a), 4, kit.BLACK)
        kit.ClipEnd(ctx)
    }
    if has_ball {
        at: kit.Vec2 = screenOf({ball.x, ball.z})
        kit.DrawCircle(ctx, at, 7, kit.BLACK)
        kit.DrawCircle(ctx, at, 5, kit.ORANGE)
    }
    drawProfile(ctx)
    drawReadout(ctx)
    drawControls(ctx)
    drawLegend(ctx)
}

drawProfile :: proc(ctx: ^kit.Context) {
    kit.DrawRect(ctx, PROFILE, {232, 238, 245, 255})
    kit.DrawText(ctx, "profile along the line, seen from the white dot", {PROFILE.x + 6, PROFILE.y + 4}, 14, kit.DARK_GRAY)
    if !has_line {
        kit.DrawText(ctx, "drag over the map to lay a line", {PROFILE.x + 160, PROFILE.y + 90}, 16, kit.GRAY)
        kit.DrawRectOutline(ctx, PROFILE, 1, kit.DARK_GRAY)
        return
    }
    top: f32 = vscale * 1.1
    bottom_y: f32 = PROFILE.y + PROFILE.w - 14
    scale_y: f32 = (PROFILE.w - 40) / top
    column: f32 = PROFILE.z / PROFILE_SAMPLES
    for i in 0 ..< PROFILE_SAMPLES {
        p: [2]f32 = linePoint(i)
        h, _ := hm.HeightmapHeight(&terrain, p.x, p.y)
        b: Biome = biome[sample(int(p.x / CELL + 0.5), int(p.y / CELL + 0.5))]
        x: f32 = PROFILE.x + f32(i) * column
        kit.DrawRect(ctx, {x, bottom_y - h * scale_y, column + 1, h * scale_y}, BIOME_COLORS[b])
        kit.DrawRect(ctx, {x, bottom_y, column + 1, 8}, kit.GREEN if visible[i] else kit.RED)
    }
    ground, _ := hm.HeightmapHeight(&terrain, line_a.x, line_a.y)
    kit.DrawCircle(ctx, {PROFILE.x + 2, bottom_y - (ground + eye_height) * scale_y}, 4, kit.BLACK)
    kit.DrawText(ctx, fmt.tprintf("%d of %d points in sight", visible_count, PROFILE_SAMPLES), {PROFILE.x + 6, PROFILE.y + 20}, 14, kit.BLACK)
    kit.DrawRectOutline(ctx, PROFILE, 1, kit.DARK_GRAY)
}

drawReadout :: proc(ctx: ^kit.Context) {
    y: f32 = 240
    if !hover_valid {
        kit.DrawText(ctx, "move the mouse over the map", {PROFILE.x, y}, 16, kit.GRAY)
        return
    }
    ix: int = clamp(int(hover_point.x / CELL + 0.5), 0, N - 1)
    iz: int = clamp(int(hover_point.y / CELL + 0.5), 0, N - 1)
    i: int = iz * N + ix
    kit.DrawText(ctx, fmt.tprintf("%s   height %.1f   slope %.0f deg", BIOME_NAMES[biome[i]], hover_height, hover_slope * 180 / math.PI), {PROFILE.x, y}, 16, kit.BLACK)
    if has_ball {
        kit.DrawText(ctx, fmt.tprintf("ball %.0f m up, %s", ball.y - BALL_RADIUS - groundUnder(ball), "rolling" if ball_on_ground else "falling"), {PROFILE.x + 330, y}, 16, kit.BLACK)
    }
    kit.DrawText(ctx, fmt.tprintf("temperature %.2f   moisture %.2f   water %.0f", clamp(temperature[i] + warmth, 0, 1), clamp(moisture[i] + wetness, 0, 1), flow[i] / (CELL * CELL)), {PROFILE.x, y + 20}, 16, kit.BLACK)
}

drawControls :: proc(ctx: ^kit.Context) {
    x: f32 = PROFILE.x
    if kit.Slider(ctx, {x, 300, 300, 22}, "seed", &seed, 0, 40) { seed = math.round(seed); regenerate = true }
    if kit.Slider(ctx, {x, 328, 300, 22}, "sea level", &sea, 0.2, 0.6) { classify = true }
    if kit.Slider(ctx, {x, 356, 300, 22}, "height", &vscale, 100, 1000) { classify = true }
    if kit.Slider(ctx, {x, 384, 300, 22}, "warmth", &warmth, -0.4, 0.4) { classify = true }
    if kit.Slider(ctx, {x, 412, 300, 22}, "wetness", &wetness, -0.4, 0.4) { classify = true }
    if kit.Slider(ctx, {x, 440, 300, 22}, "eye height", &eye_height, 4, 64) && has_line { lookAlong() }
    if kit.Button(ctx, {x, 474, 140, 28}, "Erode") { erode() }
    if kit.Button(ctx, {x + 150, 474, 150, 28}, "Regenerate") { regenerate = true }
    if kit.Button(ctx, {x + 310, 474, 120, 28}, "Drop ball") { dropBall() }
    if kit.Button(ctx, {x + 440, 474, 120, 28}, "Rain") { rain() }
}

// Thermal erosion of the raw heights (the map over `unit` has the cell that makes a slope per cell mean the same as in the world)
erode :: proc() {
    raw: hm.Heightmap
    hm.HeightmapView(&raw, unit[:], N, N, CELL / vscale)
    hm.HeightmapErode(&raw, scratch[:], 10, 0.9)
    classify = true
}

// Hydraulic erosion of the raw heights: 300 000 droplets cut valleys and lay the silt below (each press rains with a new seed, so it goes on carving)
rain :: proc() {
    raw: hm.Heightmap
    hm.HeightmapView(&raw, unit[:], N, N, CELL / vscale)
    rain_count += 1
    hm.HeightmapErodeHydraulic(&raw, 300000, u64(seed) * 1000 + u64(rain_count))
    classify = true
}

drawLegend :: proc(ctx: ^kit.Context) {
    for b, k in Biome {
        column: int = int(k) / 6
        row: int = int(k) % 6
        x: f32 = PROFILE.x + f32(column) * 290
        y: f32 = 524 + f32(row) * 26
        kit.DrawRect(ctx, {x, y, 18, 18}, BIOME_COLORS[b])
        kit.DrawRectOutline(ctx, {x, y, 18, 18}, 1, kit.DARK_GRAY)
        kit.DrawText(ctx, fmt.tprintf("%s  %.1f %%", BIOME_NAMES[b], f32(shares[b]) * 100 / (N * N)), {x + 26, y + 1}, 16, kit.BLACK)
    }
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        total: int
        for b in Biome { total += shares[b] }
        return total == N * N
    }, "every sample has a biome"),
    kit.Always(proc(ctx: ^kit.Context) -> bool { return !hover_valid || hover_error < 0.02 }, "a ray from above lands at the height the map gives"),
    // the ball is never inside the ground: its centre is at least the radius above the surface under it, less what a slope takes (the sphere touches the slope sideways)
    kit.Always(proc(ctx: ^kit.Context) -> bool { return !has_ball || ball.y >= groundUnder(ball) - 0.02 }, "the ball stays above the ground"),
    kit.Always(proc(ctx: ^kit.Context) -> bool { return visible_count >= 0 && visible_count <= PROFILE_SAMPLES }, "the points in sight are counted"),
}

ocean_before: int
ball_before: f32
steep_before: f32
rain_count: int
unit_sum_before: f64
unit_copy: [N * N]f32

unitSum :: proc() -> f64 {
    sum: f64
    for h in unit { sum += f64(h) }
    return sum
}

// How many samples differ from the copy taken before
changedCount :: proc() -> int {
    count: int
    for i in 0 ..< N * N { if abs(unit[i] - unit_copy[i]) > 1e-4 { count += 1 } }
    return count
}

oceanShare :: proc() -> int {
    return shares[.DEEP_OCEAN] + shares[.OCEAN]
}

script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return shares[.OCEAN] > 0 && shares[.FOREST] + shares[.GRASSLAND] > 0 }, "the map has water and land"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // several biomes at once: temperature and moisture make the land different from place to place
        kinds: int
        for b in Biome { if shares[b] > 0 { kinds += 1 } }
        return kinds >= 6
    }, "at least six biomes appear"),
    // a line over the map: the profile and the sight along it
    kit.Drag({100, 600}, {600, 150}, 8),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return has_line && visible_count > 0 && visible_count <= PROFILE_SAMPLES }, "a line gives a profile with points in sight"),
    // a higher sea covers more
    kit.Check(proc(ctx: ^kit.Context) -> bool { ocean_before = oceanShare(); return true }, "the ocean before"),
    kit.Drag({860, 339}, {910, 339}, 6),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return oceanShare() > ocean_before }, "a higher sea level covers more land"),
    // erosion makes the slopes gentler
    kit.Check(proc(ctx: ^kit.Context) -> bool { steep_before = steepest; return true }, "the steepest slope before"),
    kit.Click({750, 488}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return steepest <= steep_before }, "erosion does not make the slopes steeper"),
    // rain cuts valleys: the heights change and the earth is the same
    kit.Check(proc(ctx: ^kit.Context) -> bool { unit_sum_before = unitSum(); unit_copy = unit; return true }, "the heights before the rain"),
    kit.Click({1240, 488}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return abs(unitSum() - unit_sum_before) < unit_sum_before * 1e-3 && changedCount() > 2000 }, "rain moves earth and keeps the total"),
    // a ball dropped on the map lands and rolls where the key sends it
    kit.MoveTo({300, 400}),
    kit.Click({1050, 488}),
    kit.Wait(90),
    kit.Check(proc(ctx: ^kit.Context) -> bool { ball_before = ball.x; return has_ball && ball_on_ground }, "the ball lands on the ground"),
    kit.Hold(.D, 40),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ball.x > ball_before + 1 }, "the ball rolls with the key"),
    kit.MoveTo({400, 300}),
    kit.Wait(2),
    kit.Capture("biomes"),
}
