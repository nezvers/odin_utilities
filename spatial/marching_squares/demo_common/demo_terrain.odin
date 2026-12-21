#+private file
package demo_common

// Terrain editing: the ground is a field, the brush builds and digs, and only the chunks the brush touched get a new fill and outline. A ball rolls on
// the ground through MarchingSquaresValue and MarchingSquaresNormal (no collision shapes are made).

import "core:fmt"
import "core:math"
import ms ".."
import kit "../../../demo_kit"

@(private = "package")
demo_terrain: kit.Demo = {
    name = "terrain editing",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script, rules = rules,
}

Tool :: enum {
    BUILD,                  // 1: the round brush
    LEVEL,                  // 2: flatten to the height where the stroke began
    SMOOTH,                 // 3: blur
    BOX,                    // 4: a box of ground (left) or of air (right)
}
TOOL_NAMES: [Tool]string = {.BUILD = "brush", .LEVEL = "level", .SMOOTH = "smooth", .BOX = "box"}

// The ground is 0 .. 1 and the surface at one half: a brush stroke that raises a sample a little already moves the outline
LEVEL_ISO :: f32(0.5)

CHUNK :: 8                                          // cells per side of a chunk
CHUNKS_X :: (FIELD_W - 1 + CHUNK - 1) / CHUNK
CHUNKS_Y :: (FIELD_H - 1 + CHUNK - 1) / CHUNK
CHUNK_COUNT :: CHUNKS_X * CHUNKS_Y
TRIANGLES_PER_CHUNK :: CHUNK * CHUNK * 4
POINTS_PER_CHUNK :: CHUNK * CHUNK * 4
CHAINS_PER_CHUNK :: CHUNK * CHUNK

// What each chunk keeps between edits: its triangles and its outline. All fixed arrays.
chunk_triangles: [CHUNK_COUNT][TRIANGLES_PER_CHUNK]ms.Triangle
chunk_triangle_count: [CHUNK_COUNT]int
chunk_points: [CHUNK_COUNT][POINTS_PER_CHUNK]ms.Vec2
chunk_chains: [CHUNK_COUNT][CHAINS_PER_CHUNK]ms.Chain
chunk_chain_count: [CHUNK_COUNT]int
chunk_collider: [CHUNK_COUNT][POINTS_PER_CHUNK]ms.Vec2         // the simplified outline: what a physics chain per chunk would be made from
chunk_collider_chains: [CHUNK_COUNT][CHAINS_PER_CHUNK]ms.Chain
chunk_collider_points: [CHUNK_COUNT]int
chunk_dirty: [CHUNK_COUNT]bool
chunk_rebuilt_at: [CHUNK_COUNT]int                  // the frame of the last rebuild (to show it)
rebuilt_now: int
rebuilt_total: int
rebuilt_peak: int                                   // the most chunks one frame rebuilt after the start
simplify_scratch: [3 * POINTS_PER_CHUNK]i32
scratch: [2 * ((FIELD_W - 1) * FIELD_H + FIELD_W * (FIELD_H - 1))]i32
last_sample: kit.Vec2
last_mouse: kit.Vec2
tool: Tool
level_height: f32                                    // the height a levelling stroke works to: where it started
smooth_scratch: [169]f32                            // (2 * 4 + 5) squared: MarchingSquaresSmoothScratch(4)
laser_hit: ms.Hit
stroking: bool
ball: kit.Vec2
ball_speed: kit.Vec2
has_ball: bool
hero: kit.Vec2                      // the centre of a box character
hero_speed: kit.Vec2
has_hero: bool
hero_grounded: bool
hero_walked: f32

init :: proc(ctx: ^kit.Context) {
    for y in 0 ..< FIELD_H {
        for x in 0 ..< FIELD_W {
            surface: f32 = 14 + 2.5 * math.sin(f32(x) * 0.3)
            field[x + y * FIELD_W] = clamp(f32(y) - surface + 0.5, 0, 1)             // soil below the surface, a soft edge of one sample
        }
    }
    for i in 0 ..< CHUNK_COUNT {
        chunk_dirty[i] = true
    }
    stroking = false
    has_ball = false
    has_hero = false
    rebuilt_total = 0
    rebuild(ctx)
    rebuilt_peak = 0
}

finit :: proc(ctx: ^kit.Context) {
}

rebuild :: proc(ctx: ^kit.Context) {
    rebuilt_now = 0
    for cy in 0 ..< CHUNKS_Y {
        for cx in 0 ..< CHUNKS_X {
            chunk: int = cx + cy * CHUNKS_X
            if !chunk_dirty[chunk] { continue }
            chunk_dirty[chunk] = false
            cells: ms.Cells = ms.MarchingSquaresChunkCells({FIELD_W, FIELD_H}, CHUNK, {cx, cy})
            chunk_triangle_count[chunk], _ = ms.MarchingSquaresFillIn(field[:], {FIELD_W, FIELD_H}, LEVEL_ISO, cells, chunk_triangles[chunk][:])
            _, chunk_chain_count[chunk], _ = ms.MarchingSquaresChainsIn(field[:], {FIELD_W, FIELD_H}, LEVEL_ISO, cells, chunk_points[chunk][:], chunk_chains[chunk][:], scratch[:])
            simplify(chunk)
            chunk_rebuilt_at[chunk] = ctx.frame
            rebuilt_now += 1
        }
    }
    rebuilt_total += rebuilt_now
}

// A collider needs far fewer points than the outline: Douglas-Peucker within a fifth of a sample. The ends of lines are kept, so chunks still meet.
COLLIDER_TOLERANCE :: f32(0.2)

simplify :: proc(chunk: int) {
    used: int
    for c, i in chunk_chains[chunk][:chunk_chain_count[chunk]] {
        count, _ := ms.MarchingSquaresSimplify(chunk_points[chunk][:], c, COLLIDER_TOLERANCE, chunk_collider[chunk][used:], simplify_scratch[:])
        chunk_collider_chains[chunk][i] = {first = used, count = count, closed = c.closed}
        used += count
    }
    chunk_collider_points[chunk] = used
}

collider_points_total :: proc() -> int {
    total: int
    for n in chunk_collider_points { total += n }
    return total
}

outline_points_total :: proc() -> int {
    total: int
    for chunk in 0 ..< CHUNK_COUNT {
        for c in chunk_chains[chunk][:chunk_chain_count[chunk]] { total += c.count }
    }
    return total
}

// Builds with the left button, digs with the right one; a stroke runs from where the mouse was to where it is.
edit :: proc(ctx: ^kit.Context, strength: f32) {
    sample, _ := sample_at(ctx.input.mouse_position)
    from: kit.Vec2 = last_sample if stroking else sample
    if !stroking { level_height = sample.y }
    size: ms.Vec2i = {FIELD_W, FIELD_H}
    region: ms.Region
    switch tool {
    case .BUILD:
        region = ms.MarchingSquaresBrush(field[:], size, {from = from, to = sample, radius = 3, strength = strength, hardness = 0.4, low = 0, high = 1})
    case .LEVEL:
        region = ms.MarchingSquaresLevel(field[:], size, sample, 4, level_height, 0.5)
    case .SMOOTH:
        region = ms.MarchingSquaresSmooth(field[:], size, sample, 4, 0.6, smooth_scratch[:])
    case .BOX:
        if !stroking {                                        // one box per click, not one per frame
            region = ms.MarchingSquaresSetBox(field[:], size, sample - {3, 1.5}, sample + {3, 1.5}, 1 if strength > 0 else 0, 1)
        }
    }
    _ = ms.MarchingSquaresMarkDirty(chunk_dirty[:], {FIELD_W, FIELD_H}, CHUNK, region)
    last_sample = sample
    stroking = true
}

update :: proc(ctx: ^kit.Context) {
    if !ctx.ui_hover {
        if kit.MouseDown(&ctx.input, .LEFT) {
            edit(ctx, 0.35)
        } else if kit.MouseDown(&ctx.input, .RIGHT) {
            edit(ctx, -0.35)
        } else {
            stroking = false
        }
        if kit.KeyPressed(&ctx.input, .N1) { tool = .BUILD }
        if kit.KeyPressed(&ctx.input, .N2) { tool = .LEVEL }
        if kit.KeyPressed(&ctx.input, .N3) { tool = .SMOOTH }
        if kit.KeyPressed(&ctx.input, .N4) { tool = .BOX }
        if kit.KeyPressed(&ctx.input, .B) {
            sample, over := sample_at(ctx.input.mouse_position)
            if over {
                ball = sample
                ball_speed = {}
                has_ball = true
            }
        }
    }
    if kit.KeyPressed(&ctx.input, .P) {
        sample, over := sample_at(ctx.input.mouse_position)
        if over {
            hero = sample
            hero_speed = {}
            has_hero = true
            hero_walked = 0
        }
    }
    last_mouse = ctx.input.mouse_position
    rebuild(ctx)
    laser()
    rebuilt_peak = max(rebuilt_peak, rebuilt_now)
    if has_ball {
        step_ball(1.0 / 60)
    }
    if has_hero {
        step_hero(ctx, 1.0 / 60)
    }
}

HERO_HALF :: kit.Vec2{0.6, 1.0}

// A box character: left / right walk, up or space jumps when it stands on something. Gravity, then MarchingSquaresSlideBox moves the box and slides it along the ground.
step_hero :: proc(ctx: ^kit.Context, dt: f32) {
    walk: f32
    if kit.KeyDown(&ctx.input, .LEFT) { walk -= 1 }
    if kit.KeyDown(&ctx.input, .RIGHT) { walk += 1 }
    hero_speed.x = walk * 9
    hero_speed.y += 40 * dt
    if hero_grounded && (kit.KeyPressed(&ctx.input, .UP) || kit.KeyPressed(&ctx.input, .SPACE)) { hero_speed.y = -16 }
    before: kit.Vec2 = hero
    position, hit, normal := ms.MarchingSquaresSlideBox(field[:], {FIELD_W, FIELD_H}, LEVEL_ISO, hero, hero_speed * dt, HERO_HALF)
    hero = position
    hero_grounded = hit && normal.y < -0.6
    if hit && normal.y < -0.6 && hero_speed.y > 0 { hero_speed.y = 0 }
    if hit && normal.y > 0.6 && hero_speed.y < 0 { hero_speed.y = 0 }                // a ceiling
    hero_walked += abs(hero.x - before.x)
    hero.x = clamp(hero.x, HERO_HALF.x, f32(FIELD_W - 1) - HERO_HALF.x)
    hero.y = clamp(hero.y, HERO_HALF.y, f32(FIELD_H - 1) - HERO_HALF.y)
}

BALL_RADIUS :: f32(0.8)

// A ball of 0.8 samples: gravity, then moved with a circle sweep that stops at the ground; the part of the move that is left slides along the surface and the
// speed into the ground is turned into a small bounce. No collision shapes: the sweep reads the field.
step_ball :: proc(dt: f32) {
    size: ms.Vec2i = {FIELD_W, FIELD_H}
    ball_speed.y += 40 * dt
    remaining: kit.Vec2 = ball_speed * dt
    for _ in 0 ..< 3 {
        target: kit.Vec2 = ball + remaining
        hit: ms.Hit = ms.MarchingSquaresSweepCircle(field[:], size, LEVEL_ISO, ball, target, BALL_RADIUS)
        if !hit.hit {
            ball = target
            break
        }
        ball = hit.position + hit.normal * 0.001
        left: kit.Vec2 = remaining * (1 - hit.distance)
        into: f32 = ball_speed.x * hit.normal.x + ball_speed.y * hit.normal.y
        if into < 0 { ball_speed -= hit.normal * into * 1.3 }
        inward: f32 = left.x * hit.normal.x + left.y * hit.normal.y
        remaining = left - hit.normal * inward                // slide
    }
    ball.x = clamp(ball.x, 0, f32(FIELD_W - 1))
    ball.y = clamp(ball.y, 0, f32(FIELD_H - 1))
}

LASER_ORIGIN :: kit.Vec2{2, 2}

// A ray from the corner towards the mouse, read from the field.
laser :: proc() {
    sample, over := sample_at(last_mouse)
    laser_hit = {}
    if !over { return }
    direction: kit.Vec2 = sample - LASER_ORIGIN
    if direction == {} { return }
    laser_hit = ms.MarchingSquaresRay(field[:], {FIELD_W, FIELD_H}, LEVEL_ISO, LASER_ORIGIN, direction, 100)
}

draw :: proc(ctx: ^kit.Context) {
    for chunk in 0 ..< CHUNK_COUNT {
        cx: int = chunk % CHUNKS_X
        cy: int = chunk / CHUNKS_X
        fresh: bool = ctx.frame - chunk_rebuilt_at[chunk] < 20 && chunk_rebuilt_at[chunk] > 0
        tint: kit.Color = {170, 190, 120, 255} if fresh else {120, 200, 150, 255}
        for i in 0 ..< chunk_triangle_count[chunk] {
            t: ms.Triangle = chunk_triangles[chunk][i]
            kit.DrawTriangle(ctx, to_screen(t[0]), to_screen(t[1]), to_screen(t[2]), tint)
        }
        for c in chunk_chains[chunk][:chunk_chain_count[chunk]] {
            for i in 0 ..< c.count {
                next: int = i + 1
                if next == c.count {
                    if !c.closed { break }
                    next = 0
                }
                kit.DrawLine(ctx, to_screen(chunk_points[chunk][c.first + i]), to_screen(chunk_points[chunk][c.first + next]), 2, kit.DARK_GREEN)
            }
        }
        for c in chunk_collider_chains[chunk][:chunk_chain_count[chunk]] {
            for i in 0 ..< c.count {
                kit.DrawCircle(ctx, to_screen(chunk_collider[chunk][c.first + i]), 3, kit.BLUE)
            }
        }
        corner: kit.Vec2 = to_screen({f32(cx * CHUNK), f32(cy * CHUNK)})
        cells: ms.Cells = ms.MarchingSquaresChunkCells({FIELD_W, FIELD_H}, CHUNK, {cx, cy})         // the last chunks are smaller
        kit.DrawRectOutline(ctx, {corner.x, corner.y, CELL * f32(cells.max.x - cells.min.x), CELL * f32(cells.max.y - cells.min.y)}, 1, {0, 0, 0, 30})
    }
    if has_ball {
        kit.DrawCircle(ctx, to_screen(ball), CELL * BALL_RADIUS, kit.RED)
    }
    if has_hero {
        top_left: kit.Vec2 = to_screen(hero - HERO_HALF)
        kit.DrawRect(ctx, {top_left.x, top_left.y, CELL * HERO_HALF.x * 2, CELL * HERO_HALF.y * 2}, kit.BLUE)
    }
    sample, over := sample_at(last_mouse)
    if over {
        end: kit.Vec2 = laser_hit.point if laser_hit.hit else LASER_ORIGIN + (sample - LASER_ORIGIN) * 100
        kit.DrawLine(ctx, to_screen(LASER_ORIGIN), to_screen(end), 1, {230, 41, 55, 120})
        if laser_hit.hit {
            kit.DrawCircle(ctx, to_screen(laser_hit.point), 4, kit.RED)
            kit.DrawLine(ctx, to_screen(laser_hit.point), to_screen(laser_hit.point + laser_hit.normal * 1.5), 2, kit.RED)
        }
    }
    kit.DrawText(ctx, fmt.tprintf("Terrain, tool: %s (1 brush, 2 level, 3 smooth, 4 box). Left builds, right digs, B drops a ball, P a box (arrows, space). Red: a ray from the corner.", TOOL_NAMES[tool]), {10, 10}, 18, kit.DARK_GRAY)
    kit.DrawText(ctx, fmt.tprintf("chunks rebuilt this frame: %d of %d   in total: %d   outline points: %d, collider points (blue): %d", rebuilt_now, CHUNK_COUNT, rebuilt_total, outline_points_total(), collider_points_total()), {10, 40}, 18, kit.DARK_GRAY)
}

pixel :: proc "contextless" (x, y: f32) -> kit.Vec2 {
    return {100 + 24 * x, 70 + 24 * y}
}

total_chain_segments :: proc() -> int {
    total: int
    for chunk in 0 ..< CHUNK_COUNT {
        for c in chunk_chains[chunk][:chunk_chain_count[chunk]] {
            total += c.count if c.closed else c.count - 1
        }
    }
    return total
}

script: []kit.Step = {
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return rebuilt_total == CHUNK_COUNT && total_chain_segments() == ms.MarchingSquaresCount(field[:], {FIELD_W, FIELD_H}, LEVEL_ISO) },
        "every chunk is made once at the start and the chunks hold the whole outline"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return rebuilt_now == 0 }, "nothing is rebuilt while nothing is edited"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return collider_points_total() > 0 && collider_points_total() * 2 < outline_points_total() }, "the collider has fewer than half of the outline's points"),
    // dig a tunnel with a drag
    kit.Drag(pixel(8, 14), pixel(24, 17), 40, .RIGHT),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return rebuilt_peak > 0 && rebuilt_peak <= CHUNK_COUNT / 3 }, "a stroke rebuilds a few chunks a frame, not all of them"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ms.MarchingSquaresSolid(field[:], {FIELD_W, FIELD_H}, LEVEL_ISO, {16, 15.5}) }, "the tunnel is empty"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return total_chain_segments() == ms.MarchingSquaresCount(field[:], {FIELD_W, FIELD_H}, LEVEL_ISO) }, "the kept chunks and the new ones hold the whole outline"),
    // build a pillar up from the soil
    kit.Drag(pixel(34, 14), pixel(34, 6), 30, .LEFT),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ms.MarchingSquaresSolid(field[:], {FIELD_W, FIELD_H}, LEVEL_ISO, {34, 9}) }, "the pillar is solid"),
    // a box of air at the top of the pillar's flank, then smoothing and levelling
    kit.Tap(.N4),
    kit.Click(pixel(14, 21), .LEFT),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ms.MarchingSquaresSolid(field[:], {FIELD_W, FIELD_H}, LEVEL_ISO, {14, 21}) }, "the box tool builds a block of ground"),
    kit.Tap(.N3),
    kit.Drag(pixel(10, 21), pixel(18, 21), 20, .LEFT),
    kit.Tap(.N2),
    kit.Drag(pixel(4, 8), pixel(10, 8), 20, .LEFT),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return total_chain_segments() == ms.MarchingSquaresCount(field[:], {FIELD_W, FIELD_H}, LEVEL_ISO) }, "after the other tools the chunks still hold the whole outline"),
    kit.Tap(.N1),
    kit.MoveTo(pixel(30, 20)),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return laser_hit.hit && ms.MarchingSquaresSolid(field[:], {FIELD_W, FIELD_H}, LEVEL_ISO, laser_hit.point + laser_hit.normal * -0.3) }, "the ray from the corner hits the ground"),
    kit.MoveTo(pixel(34, 3)),
    kit.Tap(.B),
    kit.Wait(120),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return has_ball && !ms.MarchingSquaresSolid(field[:], {FIELD_W, FIELD_H}, LEVEL_ISO, ball) && ball.y < 20 }, "the ball came to rest on the ground and not inside of it"),
    // a box character: P puts it down, it lands, walks and jumps
    kit.MoveTo(pixel(20, 3)),
    kit.Tap(.P),
    kit.Wait(90),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return has_hero && hero_grounded }, "the box character stands on the ground"),
    kit.Hold(.RIGHT, 40),
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return hero_walked > 2 }, "it walks"),
    kit.Tap(.SPACE),
    kit.Wait(6),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !hero_grounded }, "a jump leaves the ground"),
    kit.Wait(90),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return hero_grounded && !ms.MarchingSquaresSolid(field[:], {FIELD_W, FIELD_H}, LEVEL_ISO, hero) }, "and it lands again"),
    kit.Capture("marching_squares_terrain_edited"),
    kit.Wait(1),
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        // chunks that are not dirty hold exactly the outline of the field
        return rebuilt_now >= 0 && total_chain_segments() == ms.MarchingSquaresCount(field[:], {FIELD_W, FIELD_H}, LEVEL_ISO) || chunk_dirty != {}
    }, "the chunks hold the whole outline whenever none is waiting for a rebuild"),
}
