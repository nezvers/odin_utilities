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
stroking: bool
ball: kit.Vec2
ball_speed: kit.Vec2
has_ball: bool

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
            chunk_triangle_count[chunk], _ = ms.MarchingSquaresFillIn(field[:], {FIELD_W, FIELD_H}, ISO, cells, chunk_triangles[chunk][:])
            _, chunk_chain_count[chunk], _ = ms.MarchingSquaresChainsIn(field[:], {FIELD_W, FIELD_H}, ISO, cells, chunk_points[chunk][:], chunk_chains[chunk][:], scratch[:])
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
    region: ms.Region = ms.MarchingSquaresBrush(field[:], {FIELD_W, FIELD_H}, {
        from = from, to = sample, radius = 3, strength = strength, hardness = 0.4, low = 0, high = 1,
    })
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
        if kit.KeyPressed(&ctx.input, .B) {
            sample, over := sample_at(ctx.input.mouse_position)
            if over {
                ball = sample
                ball_speed = {}
                has_ball = true
            }
        }
    }
    rebuild(ctx)
    rebuilt_peak = max(rebuilt_peak, rebuilt_now)
    if has_ball {
        step_ball(1.0 / 60)
    }
}

// A ball of one sample radius: gravity, then pushed out of the ground along its normal; the normal speed is kept a little (a bounce).
step_ball :: proc(dt: f32) {
    ball_speed.y += 40 * dt
    ball += ball_speed * dt
    size: ms.Vec2i = {FIELD_W, FIELD_H}
    for _ in 0 ..< 24 {
        if !ms.MarchingSquaresSolid(field[:], size, ISO, ball + {0, 0.8}) { break }
        normal: ms.Vec2 = ms.MarchingSquaresNormal(field[:], size, ball + {0, 0.8})
        if normal == {} { normal = {0, -1} }
        ball += normal * 0.1
        along: f32 = ball_speed.x * normal.x + ball_speed.y * normal.y
        if along < 0 {
            ball_speed -= normal * along * 1.4
        }
    }
    ball.x = clamp(ball.x, 0, f32(FIELD_W - 1))
    ball.y = clamp(ball.y, 0, f32(FIELD_H - 1))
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
        kit.DrawCircle(ctx, to_screen(ball), CELL * 0.8, kit.RED)
    }
    kit.DrawText(ctx, "Terrain: left button builds, right button digs, B drops a ball at the mouse. Only the chunks the brush touched are made again (tinted).", {10, 10}, 18, kit.DARK_GRAY)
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
    kit.Check(proc(ctx: ^kit.Context) -> bool { return rebuilt_total == CHUNK_COUNT && total_chain_segments() == ms.MarchingSquaresCount(field[:], {FIELD_W, FIELD_H}, ISO) },
        "every chunk is made once at the start and the chunks hold the whole outline"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return rebuilt_now == 0 }, "nothing is rebuilt while nothing is edited"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return collider_points_total() > 0 && collider_points_total() * 2 < outline_points_total() }, "the collider has fewer than half of the outline's points"),
    // dig a tunnel with a drag
    kit.Drag(pixel(8, 14), pixel(24, 17), 40, .RIGHT),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return rebuilt_peak > 0 && rebuilt_peak <= CHUNK_COUNT / 3 }, "a stroke rebuilds a few chunks a frame, not all of them"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !ms.MarchingSquaresSolid(field[:], {FIELD_W, FIELD_H}, ISO, {16, 15.5}) }, "the tunnel is empty"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return total_chain_segments() == ms.MarchingSquaresCount(field[:], {FIELD_W, FIELD_H}, ISO) }, "the kept chunks and the new ones hold the whole outline"),
    // build a pillar up from the soil
    kit.Drag(pixel(34, 14), pixel(34, 6), 30, .LEFT),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ms.MarchingSquaresSolid(field[:], {FIELD_W, FIELD_H}, ISO, {34, 9}) }, "the pillar is solid"),
    kit.MoveTo(pixel(34, 3)),
    kit.Tap(.B),
    kit.Wait(120),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return has_ball && !ms.MarchingSquaresSolid(field[:], {FIELD_W, FIELD_H}, ISO, ball) && ball.y < 20 }, "the ball came to rest on the ground and not inside of it"),
    kit.Capture("marching_squares_terrain_edited"),
    kit.Wait(1),
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        // chunks that are not dirty hold exactly the outline of the field
        return rebuilt_now >= 0 && total_chain_segments() == ms.MarchingSquaresCount(field[:], {FIELD_W, FIELD_H}, ISO) || chunk_dirty != {}
    }, "the chunks hold the whole outline whenever none is waiting for a rebuild"),
}
