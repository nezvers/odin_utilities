#+build !js
package splats

import "core:math/rand"
import "core:testing"

coverageOf :: proc(cloud: []Splat, centre: [3]f32, radius: f32) -> (shares: [COVERAGE_STEPS]f32, steps: int) {
    keys: []u64 = make([]u64, CoverageTableSize(len(cloud)), context.temp_allocator)
    clear: []f32 = make([]f32, len(keys), context.temp_allocator)
    sizes: []f32 = make([]f32, len(cloud), context.temp_allocator)
    steps = ChunkCoverage(cloud, centre, radius, {keys, clear, sizes}, shares[:])
    return
}

@(test)
overlapping_splats_need_no_growth :: proc(t: ^testing.T) {
    // 3000 big overlapping splats on a disc: a quarter of them still covers it
    state: rand.Default_Random_State = rand.create(3)
    gen: rand.Generator = rand.default_random_generator(&state)
    cloud: [dynamic]Splat
    defer delete(cloud)
    for _ in 0 ..< 3000 {
        p: [3]f32 = {rand.float32_range(-1, 1, gen), rand.float32_range(-1, 1, gen), 0}
        append(&cloud, SplatMake(p[:], {0.25, 0.25, 0.02}, {200, 200, 200, 255}, {1, 0, 0, 0}))
    }
    shares, steps := coverageOf(cloud[:], {0, 0, 0}, 1.5)
    quarter: f32 = CoverageGrowth(shares[:], steps, len(cloud), len(cloud) / 4)
    testing.expect(t, quarter < 1.15, "a dense cloud keeps its surface with a quarter of its splats")
}

@(test)
sparse_splats_grow_with_the_coarser_level :: proc(t: ^testing.T) {
    // a 40 x 40 ground of small flat splats in row order: the first quarter is only the first rows
    cloud: [dynamic]Splat
    defer delete(cloud)
    for row in 0 ..< 40 {
        for column in 0 ..< 40 {
            p: [3]f32 = {f32(column) * 0.1, f32(row) * 0.1, 0}
            append(&cloud, SplatMake(p[:], {0.03, 0.03, 0.005}, {100, 140, 60, 255}, {1, 0, 0, 0}))
        }
    }
    shares, steps := coverageOf(cloud[:], {1.95, 1.95, 0}, 2.8)
    testing.expect(t, steps > 10)
    testing.expect_value(t, CoverageGrowth(shares[:], steps, len(cloud), len(cloud)), f32(1))
    whole: f32 = CoverageAt(shares[:], steps, len(cloud), len(cloud) / 4)
    testing.expect(t, whole < 0.6 && whole > 0.1, "a quarter of the ground covers a smaller part of it")
    grown: f32 = CoverageGrowth(shares[:], steps, len(cloud), len(cloud) / 4)
    testing.expect(t, grown > 1.3 && grown <= COVERAGE_MAX_GROWTH, "so its splats grow")
    testing.expect(t, CoverageGrowth(shares[:], steps, len(cloud), 1) == COVERAGE_MAX_GROWTH || CoverageGrowth(shares[:], steps, len(cloud), 1) > 2.5)
}

@(test)
select_uses_the_measured_growth :: proc(t: ^testing.T) {
    cloud: [dynamic]Splat = random_cloud(6000, 5)
    defer delete(cloud)
    chunks: [CHUNKS_MAX]Chunk
    n: int = ChunksBuild(cloud[:], chunks[:], 1000)
    biggest: int = ChunksBiggest(chunks[:n])
    keys: []u64 = make([]u64, CoverageTableSize(biggest), context.temp_allocator)
    clear: []f32 = make([]f32, len(keys), context.temp_allocator)
    sizes: []f32 = make([]f32, biggest, context.temp_allocator)
    rows: [][COVERAGE_STEPS]f32 = make([][COVERAGE_STEPS]f32, n, context.temp_allocator)
    ChunksCoverage(cloud[:], chunks[:n], {keys, clear, sizes}, rows)
    view: View = ViewMake({0, 3, 35}, {0, 2, 0}, {0, 1, 0}, 640, 360, 50)
    candidates: [CHUNKS_MAX]Candidate
    chosen: [CHUNKS_MAX]Selected
    picked, _ := ChunksSelect(chunks[:n], view, 600, candidates[:], chosen[:])
    testing.expect(t, picked > 0)
    for pick in chosen[:picked] {
        c: Chunk = chunks[pick.chunk]
        testing.expect(t, len(c.coverage) > 1)
        if int(pick.count) < c.count {
            expected: f32 = CoverageGrowth(c.coverage, len(c.coverage), c.count, int(pick.count))
            testing.expect_value(t, pick.grow, expected)
        }
        testing.expect(t, pick.grow >= 1 && pick.grow <= COVERAGE_MAX_GROWTH + 1e-4)
    }
}
