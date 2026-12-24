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
select_focus_moves_the_cuts_to_the_far_chunks :: proc(t: ^testing.T) {
    cloud: [dynamic]Splat = random_cloud(8000, 9)
    defer delete(cloud)
    chunks: [CHUNKS_MAX]Chunk
    n: int = ChunksBuild(cloud[:], chunks[:], 500)
    candidates: [CHUNKS_MAX]Candidate
    even, focused: [CHUNKS_MAX]Selected
    view: View = ViewMake({-25, 3, 0}, {0, 3, 0}, {0, 1, 0}, 640, 360, 60)
    even_count, even_total := ChunksSelect(chunks[:n], view, 2000, candidates[:], even[:], 0)
    focused_count, focused_total := ChunksSelect(chunks[:n], view, 2000, candidates[:], focused[:], 1)
    testing.expect(t, even_total <= 2000 && focused_total <= 2000)
    testing.expect(t, even_total > 1800 && focused_total > 1500, "the budget is used")
    testing.expect(t, even_count >= 3)
    // the nearest chunk keeps at least as much, the farthest at most as much
    testing.expect(t, focused[0].count >= even[0].count, "near chunk keeps more with focus")
    far_chunk: u32 = even[even_count - 1].chunk
    far_focused: u32
    for k in 0 ..< focused_count {
        if focused[k].chunk == far_chunk { far_focused = focused[k].count }
    }
    testing.expect(t, far_focused <= even[even_count - 1].count, "far chunk keeps less with focus")
    // without focus every chunk is thinned by the same share of what it wants: none is dropped
    testing.expect_value(t, even_count, focused_count if focused_count > even_count else even_count)
    // focus changes the picture continuously
    previous: int = -1
    for step in 0 ..= 100 {
        out: [CHUNKS_MAX]Selected
        c, _ := ChunksSelect(chunks[:n], view, 2000, candidates[:], out[:], f32(step) / 100)
        near: int = int(out[0].count) if c > 0 else 0
        if previous >= 0 { testing.expectf(t, abs(near - previous) * 3 < chunks[out[0].chunk].count, "the nearest chunk went from %d to %d with one percent of focus", previous, near) }
        previous = near
    }
}
