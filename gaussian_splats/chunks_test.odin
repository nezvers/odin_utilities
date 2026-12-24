#+build !js
package splats

import "core:math"
import "core:math/rand"
import "core:testing"

random_cloud :: proc(n: int, seed: u64) -> [dynamic]Splat {
    state: rand.Default_Random_State = rand.create(seed)
    gen: rand.Generator = rand.default_random_generator(&state)
    out: [dynamic]Splat
    for _ in 0 ..< n {
        p: [3]f32 = {rand.float32_range(-20, 20, gen), rand.float32_range(0, 6, gen), rand.float32_range(-20, 20, gen)}
        size: f32 = rand.float32_range(0.02, 0.2, gen)
        append(&out, SplatMake(p[:], {size, size, size}, {200, 100, 50, u8(rand.float32_range(30, 255, gen))}, {1, 0, 0, 0}))
    }
    return out
}

@(test)
chunks_hold_every_splat_once_inside_their_sphere_most_important_first :: proc(t: ^testing.T) {
    cloud: [dynamic]Splat = random_cloud(6000, 4)
    defer delete(cloud)
    sum_before: [3]f64
    for s in cloud {
        sum_before += {f64(s.position.x), f64(s.position.y), f64(s.position.z)}
    }
    chunks: [CHUNKS_MAX]Chunk
    n: int = ChunksBuild(cloud[:], chunks[:], 500)
    testing.expect(t, n >= 8 && n <= 40, "about n / per_chunk chunks")
    covered: int = 0
    sum_after: [3]f64
    for c in chunks[:n] {
        covered += c.count
        part: []Splat = cloud[c.start:][:c.count]
        for s, i in part {
            sum_after += {f64(s.position.x), f64(s.position.y), f64(s.position.z)}
            d: [3]f32 = s.position - c.centre
            testing.expect(t, math.sqrt(d.x * d.x + d.y * d.y + d.z * d.z) <= c.radius + 1e-3)
            if i > 0 {
                testing.expect(t, SplatImportance(part[i - 1]) >= SplatImportance(s))
            }
        }
    }
    testing.expect_value(t, covered, len(cloud))
    testing.expect(t, abs(sum_before.x - sum_after.x) < 1e-1 && abs(sum_before.y - sum_after.y) < 1e-1 && abs(sum_before.z - sum_after.z) < 1e-1, "no splat lost or doubled")
}

@(test)
select_respects_the_budget_culls_and_thins_with_distance :: proc(t: ^testing.T) {
    cloud: [dynamic]Splat = random_cloud(8000, 9)
    defer delete(cloud)
    chunks: [CHUNKS_MAX]Chunk
    n: int = ChunksBuild(cloud[:], chunks[:], 500)
    candidates: [CHUNKS_MAX]Candidate
    out: [CHUNKS_MAX]Selected

    // Standing in the cloud looking along +x: the chunks behind are culled.
    view: View = ViewMake({-25, 3, 0}, {0, 3, 0}, {0, 1, 0}, 640, 360, 60)
    count, total := ChunksSelect(chunks[:n], view, 1 << 30, candidates[:], out[:])
    testing.expect(t, count > 0 && total > 0)
    for k in 0 ..< count {
        testing.expect(t, ChunkVisible(chunks[out[k].chunk], view))
        testing.expect(t, out[k].count > 0 && int(out[k].count) <= chunks[out[k].chunk].count)
        if k > 0 {
            a: Chunk = chunks[out[k - 1].chunk]
            b: Chunk = chunks[out[k].chunk]
            da: [3]f32 = a.centre - view.eye
            db: [3]f32 = b.centre - view.eye
            testing.expect(t, math.sqrt(dot3(da, da)) - a.radius <= math.sqrt(dot3(db, db)) - b.radius + 1e-3, "nearest first")
        }
    }
    // A budget caps the total; a small one still gives every visible chunk a share (the coarsest prefix) before refining.
    small: int = 600
    count_small, total_small := ChunksSelect(chunks[:n], view, small, candidates[:], out[:])
    testing.expect(t, total_small <= small)
    testing.expect(t, count_small >= 4, "a small budget thins the view instead of dropping its far side")
    far_view: View = ViewMake({-25, 3, 0}, {0, 3, 0}, {0, 1, 0}, 640, 360, 60)
    _, full_total := ChunksSelect(chunks[:n], far_view, 1 << 30, candidates[:], out[:])
    // Far away the chunks keep only a prefix: fewer splats than the visible chunks hold, and their axes grow.
    far: View = ViewMake({-400, 3, 0}, {0, 3, 0}, {0, 1, 0}, 640, 360, 60)
    far_count, far_total := ChunksSelect(chunks[:n], far, 1 << 30, candidates[:], out[:])
    testing.expect(t, far_count > 0 && far_total < full_total, "far chunks are drawn at a coarser level")
    grown: bool = false
    for k in 0 ..< far_count {
        grown ||= out[k].grow > 1.5
    }
    testing.expect(t, grown, "a prefix grows its splats")
}

@(test)
projecting_a_range_keeps_the_index_of_the_whole_array_and_grow_widens :: proc(t: ^testing.T) {
    view: View = ViewMake({0, 0, 10}, {0, 0, 0}, {0, 1, 0}, 64, 36, 60)
    s: [3]Splat = {
        SplatMake({0, 0, 0}, {0.5, 0.5, 0.5}, {255, 255, 255, 255}, {1, 0, 0, 0}),
        SplatMake({0.1, 0, 0}, {0.5, 0.5, 0.5}, {255, 255, 255, 255}, {1, 0, 0, 0}),
        SplatMake({0.2, 0, 0}, {0.5, 0.5, 0.5}, {255, 255, 255, 255}, {1, 0, 0, 0}),
    }
    out: [3]Projected
    n: int = SplatsProject(s[1:], view, out[:], 1)
    testing.expect_value(t, n, 2)
    testing.expect_value(t, out[0].source, 1)
    testing.expect_value(t, out[1].source, 2)
    plain: Projected
    wide: Projected
    testing.expect(t, SplatProject(s[0], view, &plain))
    testing.expect(t, SplatProject(s[0], view, &wide, 2))
    // Axes twice as long: the screen covariance (minus the low pass) is four times as big.
    testing.expect(t, abs((wide.covariance[0] - LOW_PASS) / (plain.covariance[0] - LOW_PASS) - 4) < 1e-3)
}

// A camera that orbits the cloud must not make a chunk jump to another density: with levels and nearest-first spending a chunk went from an eighth to all of
// its splats when another chunk became the nearest, and sections of the picture popped in and out.
@(test)
select_changes_a_chunk_by_a_few_splats_when_the_camera_turns_a_degree :: proc(t: ^testing.T) {
    cloud: [dynamic]Splat = random_cloud(8000, 9)
    defer delete(cloud)
    chunks: [CHUNKS_MAX]Chunk
    n: int = ChunksBuild(cloud[:], chunks[:], 500)
    candidates: [CHUNKS_MAX]Candidate
    out: [CHUNKS_MAX]Selected
    before: [CHUNKS_MAX]int
    for degrees in 0 ..< 360 {
        angle: f32 = math.to_radians(f32(degrees))
        view: View = ViewMake({40 * math.cos(angle), 12, 40 * math.sin(angle)}, {0, 3, 0}, {0, 1, 0}, 640, 360, 60)
        count, total := ChunksSelect(chunks[:n], view, 3000, candidates[:], out[:])
        testing.expect(t, total <= 3000)
        now: [CHUNKS_MAX]int
        for k in 0 ..< count { now[out[k].chunk] = int(out[k].count) }
        if degrees > 0 {
            for i in 0 ..< n {
                if before[i] > 0 && now[i] > 0 {
                    testing.expectf(t, abs(now[i] - before[i]) * 4 <= chunks[i].count, "chunk %d went from %d to %d of %d splats in one degree", i, before[i], now[i], chunks[i].count)
                }
            }
        }
        before = now
    }
}

@(test)
select_focus_moves_the_cuts_to_the_far_splats :: proc(t: ^testing.T) {
    cloud: [dynamic]Splat = random_cloud(8000, 9)
    defer delete(cloud)
    chunks: [CHUNKS_MAX]Chunk
    n: int = ChunksBuild(cloud[:], chunks[:], 500)
    candidates: [CHUNKS_MAX]Candidate
    view: View = ViewMake({-25, 3, 0}, {0, 3, 0}, {0, 1, 0}, 640, 360, 60)
    projected: []Projected = make([]Projected, len(cloud))
    defer delete(projected)
    // what is drawn at a focus: how many splats, and how far from the eye they are on average and at most
    drawn :: proc(focus: f32, chunks: []Chunk, cloud: []Splat, view: View, candidates: []Candidate, projected: []Projected) -> (count: int, mean, farthest: f32) {
        out: [CHUNKS_MAX]Selected
        thinning: Thinning
        picked, _ := ChunksSelect(chunks, view, 2000, candidates, out[:], focus, &thinning)
        for pick in out[:picked] {
            c: Chunk = chunks[pick.chunk]
            first: int = count
            count += SplatsProject(cloud[c.start:][:pick.count], view, projected[count:], c.start, pick.grow, ThinOf(thinning, pick))
            for p in projected[first:count] {
                d: [3]f32 = cloud[p.source].position - view.eye
                distance: f32 = math.sqrt(dot3(d, d))
                mean += distance
                farthest = max(farthest, distance)
            }
        }
        mean /= f32(max(count, 1))
        return
    }
    count_even, mean_even, far_even := drawn(0, chunks[:n], cloud[:], view, candidates[:], projected)
    count_half, mean_half, _ := drawn(0.5, chunks[:n], cloud[:], view, candidates[:], projected)
    count_hard, mean_hard, far_hard := drawn(1, chunks[:n], cloud[:], view, candidates[:], projected)
    // the budget is about met whatever the focus (the threshold comes from the chunks' spheres and the picture cuts off what is outside the view, so a caller that
    // wants the number right adjusts the budget it gives)
    for count in ([3]int{count_even, count_half, count_hard}) {
        testing.expectf(t, count > 1000 && count < 2600, "drew %d splats for a budget of 2000", count)
    }
    // the more focus the nearer the splats that stay
    testing.expectf(t, mean_half < mean_even && mean_hard < mean_half, "mean distance %v, %v, %v", mean_even, mean_half, mean_hard)
    testing.expectf(t, far_hard < far_even, "the farthest splat at focus 1 (%v) is nearer than at focus 0 (%v)", far_hard, far_even)
    // and the drawn number changes by little between neighbouring settings
    previous: int = -1
    for step in 0 ..= 50 {
        c, _, _ := drawn(f32(step) / 50, chunks[:n], cloud[:], view, candidates[:], projected)
        if previous >= 0 { testing.expectf(t, abs(c - previous) < 300, "the count went from %d to %d with two percent of focus", previous, c) }
        previous = c
    }
}
