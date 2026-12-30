#+build !js
package marching_squares

import "core:math"
import "core:math/rand"
import "core:testing"
import cs "../chunk_store"

@(private = "file")
cross :: proc(a, b: Vec2) -> f32 {
    return a.x * b.y - a.y * b.x
}

@(private = "file")
triangleArea :: proc(t: Triangle) -> f32 {
    return cross(t[1] - t[0], t[2] - t[0]) * 0.5
}

@(test)
MarchingSquaresCaseTest :: proc(t: ^testing.T) {
    testing.expect_value(t, MarchingSquaresCase(0, 0, 0, 0, 0.5), u8(0))
    testing.expect_value(t, MarchingSquaresCase(1, 0, 0, 0, 0.5), u8(1))
    testing.expect_value(t, MarchingSquaresCase(0, 1, 0, 0, 0.5), u8(2))
    testing.expect_value(t, MarchingSquaresCase(0, 0, 1, 0, 0.5), u8(4))
    testing.expect_value(t, MarchingSquaresCase(0, 0, 0, 1, 0.5), u8(8))
    testing.expect_value(t, MarchingSquaresCase(1, 1, 1, 1, 0.5), u8(15))
    testing.expect_value(t, MarchingSquaresCase(0.5, 0, 0, 0, 0.5), u8(1))     // on the level counts as inside
}

// Every one of the 14 cases without a saddle: the segment keeps the inside corners on the positive cross side and the outside ones on the other.
@(test)
MarchingSquaresOrientationTest :: proc(t: ^testing.T) {
    corners: [4]Vec2 = {{0, 0}, {1, 0}, {1, 1}, {0, 1}}
    for index in 0 ..< 16 {
        if index == 5 || index == 10 { continue }
        field: [4]f32
        for i in 0 ..< 4 {
            field[i] = 1 if index & (1 << u32(i)) != 0 else 0
        }
        // the sample order of a 2 x 2 field is top left, top right, bottom left, bottom right
        values: [4]f32 = {field[0], field[1], field[3], field[2]}
        out: [2]Segment
        count, ok := MarchingSquaresSegments(values[:], {2, 2}, 0.5, out[:])
        testing.expect(t, ok)
        testing.expect_value(t, count, 0 if index == 0 || index == 15 else 1)
        for s in 0 ..< count {
            for corner, i in corners {
                side: f32 = cross(out[s].to - out[s].from, corner - out[s].from)
                if field[i] == 1 {
                    testing.expectf(t, side > 0, "case %d: inside corner %d on the wrong side", index, i)
                } else {
                    testing.expectf(t, side < 0, "case %d: outside corner %d on the wrong side", index, i)
                }
            }
        }
    }
}

@(test)
MarchingSquaresSaddleTest :: proc(t: ^testing.T) {
    out: [2]Segment
    triangles: [8]Triangle
    // top left and bottom right inside: with a high center they are one blob, with a low center two
    joined: [4]f32 = {2, 0, 0, 2}                    // the average 1 is at the level
    count, _ := MarchingSquaresSegments(joined[:], {2, 2}, 1, out[:])
    testing.expect_value(t, count, 2)
    split: [4]f32 = {2, 0, 0, 2}
    count, _ = MarchingSquaresSegments(split[:], {2, 2}, 1.5, out[:])           // average 1 < 1.5
    testing.expect_value(t, count, 2)
    // the two readings differ in what is filled: a joined saddle fills more than two corner triangles
    blob, _ := MarchingSquaresFill(joined[:], {2, 2}, 1, triangles[:], false)
    area: f32
    for i in 0 ..< blob {
        area += triangleArea(triangles[i])
    }
    testing.expect(t, area > 0.5, "joined: more than half of the cell")
    corners_only, _ := MarchingSquaresFill(split[:], {2, 2}, 1.5, triangles[:], false)
    area = 0
    for i in 0 ..< corners_only {
        area += triangleArea(triangles[i])
    }
    testing.expect(t, area < 0.5, "split: two small corners")
    // the same saddle the other way round (top right and bottom left) is a mirror image
    mirrored: [4]f32 = {0, 2, 2, 0}
    count, _ = MarchingSquaresSegments(mirrored[:], {2, 2}, 1, out[:])
    testing.expect_value(t, count, 2)
}

@(test)
MarchingSquaresHalfPlaneTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{6, 5}
    field: [SIZE.x * SIZE.y]f32
    for y in 0 ..< SIZE.y {
        for x in 0 ..< SIZE.x {
            field[x + y * SIZE.x] = f32(x)
        }
    }
    segments: [(SIZE.x - 1) * (SIZE.y - 1) * 2]Segment
    count, ok := MarchingSquaresSegments(field[:], SIZE, 2.5, segments[:])
    testing.expect(t, ok)
    testing.expect_value(t, count, 4)
    for s in segments[:count] {
        testing.expect_value(t, s.from.x, f32(2.5))
        testing.expect_value(t, s.to.x, f32(2.5))
    }
    testing.expect_value(t, MarchingSquaresCount(field[:], SIZE, 2.5), 4)

    // one line from the border to the border
    points: [64]Vec2
    chains: [8]Chain
    scratch: [2 * ((SIZE.x - 1) * SIZE.y + SIZE.x * (SIZE.y - 1))]i32
    point_count, chain_count, chains_ok := MarchingSquaresChains(field[:], SIZE, 2.5, points[:], chains[:], scratch[:])
    testing.expect(t, chains_ok)
    testing.expect_value(t, chain_count, 1)
    testing.expect_value(t, point_count, 5)
    testing.expect(t, !chains[0].closed)
    testing.expect_value(t, chains[0].count, 5)

    // the inside is x >= 2.5 over 5 sample rows = 4 cells high: area 3.5 * 4 (x from 2.5 to 5)
    triangles: [(SIZE.x - 1) * (SIZE.y - 1) * 4]Triangle
    fill_count, fill_ok := MarchingSquaresFill(field[:], SIZE, 2.5, triangles[:])
    testing.expect(t, fill_ok)
    area: f32
    for tri in triangles[:fill_count] {
        testing.expect(t, triangleArea(tri) >= 0, "all triangles wind the same way")
        area += triangleArea(tri)
    }
    testing.expect(t, abs(area - 2.5 * 4) < 0.001)
}

@(test)
MarchingSquaresCircleTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{33, 33}
    RADIUS :: f32(10)
    field: [SIZE.x * SIZE.y]f32
    for y in 0 ..< SIZE.y {
        for x in 0 ..< SIZE.x {
            field[x + y * SIZE.x] = RADIUS - math.hypot(f32(x) - 16.3, f32(y) - 15.9)
        }
    }
    points: [512]Vec2
    chains: [8]Chain
    scratch: [2 * ((SIZE.x - 1) * SIZE.y + SIZE.x * (SIZE.y - 1))]i32
    point_count, chain_count, ok := MarchingSquaresChains(field[:], SIZE, 0, points[:], chains[:], scratch[:])
    testing.expect(t, ok)
    testing.expect_value(t, chain_count, 1)
    testing.expect(t, chains[0].closed)
    testing.expect_value(t, chains[0].count, point_count)
    for p in points[:point_count] {
        distance: f32 = math.hypot(p.x - 16.3, p.y - 15.9)
        testing.expect(t, abs(distance - RADIUS) < 0.1, "the outline lies on the circle")
    }
    // inside is on the positive cross side: the loop turns clockwise on a screen, so its signed area is positive
    twice: f32
    for i in 0 ..< point_count {
        twice += cross(points[i], points[(i + 1) % point_count])
    }
    testing.expect(t, twice > 0)
    testing.expect(t, abs(twice * 0.5 - math.PI * RADIUS * RADIUS) / (math.PI * RADIUS * RADIUS) < 0.01)

    triangles: [(SIZE.x - 1) * (SIZE.y - 1) * 4]Triangle
    fill_count, fill_ok := MarchingSquaresFill(field[:], SIZE, 0, triangles[:])
    testing.expect(t, fill_ok)
    area: f32
    for tri in triangles[:fill_count] {
        area += triangleArea(tri)
    }
    testing.expect(t, abs(area - twice * 0.5) < 0.01, "the fill covers what the outline encloses")
}

// Random fields: the chains hold exactly the segments, and nothing writes outside of a buffer that is too small.
@(test)
MarchingSquaresChainsHoldAllSegmentsTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{9, 8}
    state: rand.Default_Random_State
    generator: rand.Generator = rand.default_random_generator(&state)
    rand.reset(11, generator)
    context.random_generator = generator
    for round in 0 ..< 300 {
        field: [SIZE.x * SIZE.y]f32
        for i in 0 ..< len(field) {
            field[i] = rand.float32()
        }
        segments_count: int = MarchingSquaresCount(field[:], SIZE, 0.5)
        points: [256]Vec2
        chains: [64]Chain
        scratch: [2 * ((SIZE.x - 1) * SIZE.y + SIZE.x * (SIZE.y - 1))]i32
        point_count, chain_count, ok := MarchingSquaresChains(field[:], SIZE, 0.5, points[:], chains[:], scratch[:])
        testing.expect(t, ok)
        joined: int
        for chain in chains[:chain_count] {
            joined += chain.count if chain.closed else chain.count - 1
            testing.expect(t, chain.count >= 2)
        }
        testing.expectf(t, joined == segments_count, "round %d: %d segments, chains hold %d", round, segments_count, joined)
        testing.expect(t, point_count >= 0)
        // lines before loops
        seen_loop: bool
        for chain in chains[:chain_count] {
            if chain.closed { seen_loop = true }
            testing.expect(t, !(seen_loop && !chain.closed), "open lines come first")
        }
    }
}

@(test)
MarchingSquaresTooSmallBufferTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{5, 5}
    field: [SIZE.x * SIZE.y]f32
    for i in 0 ..< len(field) {
        field[i] = 1 if i % 2 == 0 else 0
    }
    needed: int = MarchingSquaresCount(field[:], SIZE, 0.5)
    testing.expect(t, needed > 3)
    short: [3]Segment
    count, ok := MarchingSquaresSegments(field[:], SIZE, 0.5, short[:])
    testing.expect(t, !ok)
    testing.expect_value(t, count, needed)

    points: [2]Vec2
    chains: [1]Chain
    scratch: [2 * ((SIZE.x - 1) * SIZE.y + SIZE.x * (SIZE.y - 1))]i32
    _, _, chains_ok := MarchingSquaresChains(field[:], SIZE, 0.5, points[:], chains[:], scratch[:])
    testing.expect(t, !chains_ok)

    triangles: [2]Triangle
    _, fill_ok := MarchingSquaresFill(field[:], SIZE, 0.5, triangles[:])
    testing.expect(t, !fill_ok)
}

@(test)
MarchingSquaresMidpointTest :: proc(t: ^testing.T) {
    field: [4]f32 = {0.9, 0, 0, 0}               // the sample at 0, 0 is inside, the level is 0.5
    out: [1]Segment
    _, _ = MarchingSquaresSegments(field[:], {2, 2}, 0.5, out[:], smooth = false)
    testing.expect_value(t, out[0].from, Vec2{0.5, 0})
    testing.expect_value(t, out[0].to, Vec2{0, 0.5})
    _, _ = MarchingSquaresSegments(field[:], {2, 2}, 0.5, out[:], smooth = true)
    testing.expect(t, abs(out[0].from.x - 0.4 / 0.9) < 0.0001)
}

// The chunks together give what the whole field gives, for segments, triangles and chain segments.
@(test)
MarchingSquaresChunksAddUpTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{23, 17}
    CHUNK :: 5
    state: rand.Default_Random_State
    generator: rand.Generator = rand.default_random_generator(&state)
    rand.reset(5, generator)
    context.random_generator = generator
    field: [SIZE.x * SIZE.y]f32
    for i in 0 ..< len(field) {
        field[i] = rand.float32()
    }
    chunks: Vec2i = MarchingSquaresChunks(SIZE, CHUNK)
    testing.expect_value(t, chunks, Vec2i{5, 4})
    segments: int
    triangles: int
    chain_segments: int
    for cy in 0 ..< chunks.y {
        for cx in 0 ..< chunks.x {
            cells: Cells = MarchingSquaresChunkCells(SIZE, CHUNK, {cx, cy})
            segments += MarchingSquaresCount(field[:], SIZE, 0.5, cells)
            tris: [CHUNK * CHUNK * 4]Triangle
            n, ok := MarchingSquaresFillIn(field[:], SIZE, 0.5, cells, tris[:])
            testing.expect(t, ok)
            triangles += n
            points: [CHUNK * CHUNK * 4]Vec2
            chain_list: [CHUNK * CHUNK]Chain
            scratch: [2 * ((SIZE.x - 1) * SIZE.y + SIZE.x * (SIZE.y - 1))]i32
            _, chain_count, chains_ok := MarchingSquaresChainsIn(field[:], SIZE, 0.5, cells, points[:], chain_list[:], scratch[:])
            testing.expect(t, chains_ok)
            for chain in chain_list[:chain_count] {
                chain_segments += chain.count if chain.closed else chain.count - 1
            }
        }
    }
    testing.expect_value(t, segments, MarchingSquaresCount(field[:], SIZE, 0.5))
    testing.expect_value(t, chain_segments, segments)
    all: [(SIZE.x - 1) * (SIZE.y - 1) * 4]Triangle
    whole, _ := MarchingSquaresFill(field[:], SIZE, 0.5, all[:])
    testing.expect_value(t, triangles, whole)
}

@(test)
MarchingSquaresBrushTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{20, 12}
    field: [SIZE.x * SIZE.y]f32
    for i in 0 ..< len(field) {
        field[i] = 1
    }
    // dig a round hole: a full push inside the hard core, nothing outside of the radius
    region: Region = MarchingSquaresBrush(field[:], SIZE, {from = {10, 6}, to = {10, 6}, radius = 3, strength = -5, hardness = 0.5, low = 0, high = 1})
    testing.expect_value(t, region.min, Vec2i{7, 3})
    testing.expect_value(t, region.max, Vec2i{13, 9})
    testing.expect_value(t, field[10 + 6 * SIZE.x], f32(0))
    testing.expect_value(t, field[3 + 6 * SIZE.x], f32(1))
    testing.expect_value(t, field[7 + 6 * SIZE.x], f32(1))                      // exactly at the radius: untouched
    // a soft push moves the rim a little each time
    soft: Brush = {from = {10, 6}, to = {10, 6}, radius = 3, strength = 0.1, hardness = 0, low = 0, high = 1}
    _ = MarchingSquaresBrush(field[:], SIZE, soft)
    testing.expect_value(t, field[10 + 6 * SIZE.x], f32(0.1))
    testing.expect(t, field[9 + 6 * SIZE.x] > 0 && field[9 + 6 * SIZE.x] < 0.1)  // weaker towards the rim
    // a stroke leaves no gaps: every sample on the line between the ends is reached
    for i in 0 ..< len(field) { field[i] = 1 }
    stroke: Brush = {from = {2, 2}, to = {17, 9}, radius = 1.2, strength = -2, hardness = 1, low = 0, high = 1}
    _ = MarchingSquaresBrush(field[:], SIZE, stroke)
    count: int
    for x in 2 ..= 17 {
        y: int = 2 + int(f32(x - 2) * 7 / 15 + 0.5)
        if field[x + y * SIZE.x] == 0 { count += 1 }
    }
    testing.expect_value(t, count, 16)
    // outside of the field: nothing and an empty region
    outside: Region = MarchingSquaresBrush(field[:], SIZE, {from = {-10, -10}, to = {-9, -9}, radius = 2, strength = 1, low = 0, high = 1})
    testing.expect(t, outside.min.x > outside.max.x)
}

@(test)
MarchingSquaresMarkDirtyTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{21, 21}                         // 20 x 20 cells: 4 x 4 chunks of 5
    dirty: [16]bool
    // a sample in the middle of a chunk
    testing.expect_value(t, MarchingSquaresMarkDirty(dirty[:], SIZE, 5, {{7, 7}, {7, 7}}), 1)
    testing.expect(t, dirty[1 + 1 * 4])
    // a sample on the border between chunks belongs to the cells of all of them
    for i in 0 ..< 16 { dirty[i] = false }
    testing.expect_value(t, MarchingSquaresMarkDirty(dirty[:], SIZE, 5, {{5, 5}, {5, 5}}), 4)
    // already marked ones are not counted again
    testing.expect_value(t, MarchingSquaresMarkDirty(dirty[:], SIZE, 5, {{5, 5}, {5, 5}}), 0)
    // the corner of the field and an empty region
    for i in 0 ..< 16 { dirty[i] = false }
    testing.expect_value(t, MarchingSquaresMarkDirty(dirty[:], SIZE, 5, {{20, 20}, {20, 20}}), 1)
    testing.expect_value(t, MarchingSquaresMarkDirty(dirty[:], SIZE, 5, {{0, 0}, {-1, -1}}), 0)
}

// The point of editing: after an edit only the dirty chunks are made again, and what is kept plus what is new equals a rebuild of everything.
@(test)
MarchingSquaresIncrementalEditTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{41, 31}
    CHUNK :: 8
    field: [SIZE.x * SIZE.y]f32
    for y in 0 ..< SIZE.y {
        for x in 0 ..< SIZE.x {
            field[x + y * SIZE.x] = 1 if y > 15 + int(3 * math.sin(f32(x) * 0.4)) else 0       // ground below a wavy surface
        }
    }
    chunks: Vec2i = MarchingSquaresChunks(SIZE, CHUNK)
    kept: [20]int
    dirty: [20]bool
    for i in 0 ..< 20 { dirty[i] = true }
    rebuilt: int
    // fixed brush positions, so a run repeats
    state: rand.Default_Random_State
    generator: rand.Generator = rand.default_random_generator(&state)
    rand.reset(5, generator)
    for round in 0 ..< 30 {
        for cy in 0 ..< chunks.y {
            for cx in 0 ..< chunks.x {
                if dirty[cx + cy * chunks.x] {
                    kept[cx + cy * chunks.x] = MarchingSquaresCount(field[:], SIZE, 0.5, MarchingSquaresChunkCells(SIZE, CHUNK, {cx, cy}))
                    dirty[cx + cy * chunks.x] = false
                    rebuilt += 1
                }
            }
        }
        total: int
        for n in kept { total += n }
        testing.expectf(t, total == MarchingSquaresCount(field[:], SIZE, 0.5), "round %d: kept chunks plus new ones are the whole", round)
        center: Vec2 = {f32(rand.int_max(SIZE.x, generator)), f32(rand.int_max(SIZE.y, generator))}
        region: Region = MarchingSquaresBrush(field[:], SIZE, {from = center, to = center + {3, 1}, radius = 2.5, strength = -1 if round % 2 == 0 else 1, hardness = 0.3, low = 0, high = 1})
        // a stroke of about 9 x 7 samples (with the sample's neighbour cell) reaches at most 3 x 2 chunks of 8: the average is near 4, so a bound on the sum of
        // 4 per edit failed for some seeds
        marked: int = MarchingSquaresMarkDirty(dirty[:], SIZE, CHUNK, region)
        testing.expectf(t, marked <= 6, "round %d: an edit marks a few chunks, not all of them (%d of 20)", round, marked)
    }
    testing.expect(t, rebuilt <= 20 + 30 * 6, "an edit rebuilds a few chunks, not all of them")
}

@(test)
MarchingSquaresQueriesTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{6, 5}
    field: [SIZE.x * SIZE.y]f32
    for y in 0 ..< SIZE.y {
        for x in 0 ..< SIZE.x {
            field[x + y * SIZE.x] = f32(x)
        }
    }
    testing.expect_value(t, MarchingSquaresValue(field[:], SIZE, {2.5, 1.2}), f32(2.5))
    testing.expect_value(t, MarchingSquaresValue(field[:], SIZE, {-3, 1}), f32(0))               // clamped at the border
    testing.expect_value(t, MarchingSquaresValue(field[:], SIZE, {5, 4}), f32(5))                // the last sample
    testing.expect(t, MarchingSquaresSolid(field[:], SIZE, 2.5, {3, 2}))
    testing.expect(t, !MarchingSquaresSolid(field[:], SIZE, 2.5, {2, 2}))
    normal: Vec2 = MarchingSquaresNormal(field[:], SIZE, {2.5, 2})
    testing.expect(t, abs(normal.x + 1) < 0.001 && abs(normal.y) < 0.001)                         // out of the solid side: towards smaller x
    flat: [4]f32 = {1, 1, 1, 1}
    testing.expect_value(t, MarchingSquaresNormal(flat[:], {2, 2}, {0.5, 0.5}), Vec2{})
}

@(test)
MarchingSquaresSimplifyTest :: proc(t: ^testing.T) {
    out: [64]Vec2
    scratch: [3 * 64]i32
    // collinear points collapse to the two ends of the line
    line: [5]Vec2 = {{0, 0}, {1, 0}, {2, 0}, {3, 0}, {4, 0}}
    count, ok := MarchingSquaresSimplify(line[:], {first = 0, count = 5, closed = false}, 0.01, out[:], scratch[:])
    testing.expect(t, ok)
    testing.expect_value(t, count, 2)
    testing.expect_value(t, out[0], Vec2{0, 0})
    testing.expect_value(t, out[1], Vec2{4, 0})
    // a corner stays
    corner: [5]Vec2 = {{0, 0}, {1, 0}, {2, 0}, {2, 1}, {2, 2}}
    count, _ = MarchingSquaresSimplify(corner[:], {first = 0, count = 5, closed = false}, 0.01, out[:], scratch[:])
    testing.expect_value(t, count, 3)
    // a tolerance of 0 keeps what is not collinear
    zigzag: [4]Vec2 = {{0, 0}, {1, 0.3}, {2, 0}, {3, 0.3}}
    count, _ = MarchingSquaresSimplify(zigzag[:], {first = 0, count = 4, closed = false}, 0, out[:], scratch[:])
    testing.expect_value(t, count, 4)
    // too small an output says how many it needs
    small: [2]Vec2
    count, ok = MarchingSquaresSimplify(corner[:], {first = 0, count = 5, closed = false}, 0.01, small[:], scratch[:])
    testing.expect(t, !ok)
    testing.expect_value(t, count, 3)
}

// The simplified outline of a circle stays within the tolerance of every original point, keeps the direction and fewer points, in a loop and when a line is cut at a border.
@(test)
MarchingSquaresSimplifyCircleTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{33, 33}
    field: [SIZE.x * SIZE.y]f32
    for y in 0 ..< SIZE.y {
        for x in 0 ..< SIZE.x {
            field[x + y * SIZE.x] = 10 - math.hypot(f32(x) - 16.3, f32(y) - 15.9)
        }
    }
    points: [512]Vec2
    chains: [8]Chain
    scratch: [2 * ((SIZE.x - 1) * SIZE.y + SIZE.x * (SIZE.y - 1))]i32
    _, chain_count, _ := MarchingSquaresChains(field[:], SIZE, 0, points[:], chains[:], scratch[:])
    testing.expect_value(t, chain_count, 1)
    simple_scratch: [3 * 512]i32
    out: [512]Vec2
    TOLERANCE :: f32(0.05)
    count, ok := MarchingSquaresSimplify(points[:], chains[0], TOLERANCE, out[:], simple_scratch[:])
    testing.expect(t, ok)
    testing.expect(t, count < chains[0].count, "fewer points")
    testing.expect(t, count >= 8, "still round")
    for i in 0 ..< chains[0].count {
        nearest: f32 = max(f32)
        for j in 0 ..< count {
            nearest = min(nearest, distanceToSegment(points[i], out[j], out[(j + 1) % count]))
        }
        testing.expectf(t, nearest <= TOLERANCE + 0.0001, "point %d is %v from the simplified loop", i, nearest)
    }
    twice: f32
    for i in 0 ..< count {
        twice += cross(out[i], out[(i + 1) % count])
    }
    testing.expect(t, twice > 0, "same direction")

    // a line that is cut at a chunk border keeps its end points
    cells: Cells = MarchingSquaresChunkCells(SIZE, 8, {1, 1})
    chunk_points: [256]Vec2
    chunk_chains: [64]Chain
    _, chunk_count, _ := MarchingSquaresChainsIn(field[:], SIZE, 0, cells, chunk_points[:], chunk_chains[:], scratch[:])
    testing.expect(t, chunk_count >= 1)
    for chain in chunk_chains[:chunk_count] {
        if chain.closed { continue }
        kept, _ := MarchingSquaresSimplify(chunk_points[:], chain, TOLERANCE, out[:], simple_scratch[:])
        testing.expect_value(t, out[0], chunk_points[chain.first])
        testing.expect_value(t, out[kept - 1], chunk_points[chain.first + chain.count - 1])
    }
}

// ---------------------------------------------------------------------------------------------------------------------- ray casts and sweeps

@(private = "file")
groundField :: proc(field: []f32, size: Vec2i) {
    for y in 0 ..< size.y {
        for x in 0 ..< size.x {
            field[x + y * size.x] = f32(y)                  // solid from y = 4.5 down at the level 4.5
        }
    }
}

@(test)
MarchingSquaresRayTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{10, 10}
    field: [SIZE.x * SIZE.y]f32
    groundField(field[:], SIZE)
    hit: Hit = MarchingSquaresRay(field[:], SIZE, 4.5, {3, 1}, {0, 1}, 100)
    testing.expect(t, hit.hit)
    testing.expect(t, abs(hit.distance - 3.5) < 0.001)
    testing.expect(t, abs(hit.normal.y + 1) < 0.001 && abs(hit.normal.x) < 0.001)
    diagonal: Hit = MarchingSquaresRay(field[:], SIZE, 4.5, {0, 0}, {3, 3}, 100)             // any length of direction
    testing.expect(t, diagonal.hit && abs(diagonal.distance - 4.5 * math.SQRT_TWO) < 0.001)
    testing.expect(t, !MarchingSquaresRay(field[:], SIZE, 4.5, {3, 1}, {0, -1}, 100).hit)     // away from it
    testing.expect(t, !MarchingSquaresRay(field[:], SIZE, 4.5, {3, 1}, {0, 1}, 3).hit)        // too short
    testing.expect(t, !MarchingSquaresRay(field[:], SIZE, 4.5, {-5, 2}, {1, 0}, 100).hit)     // along the open air
    inside: Hit = MarchingSquaresRay(field[:], SIZE, 4.5, {3, 7}, {1, 0}, 100)
    testing.expect(t, inside.hit && inside.distance == 0)
    from_outside: Hit = MarchingSquaresRay(field[:], SIZE, 4.5, {-4, -4}, {1, 1}, 100)        // starts outside of the field and crosses it
    testing.expect(t, from_outside.hit && abs(from_outside.point.y - 4.5) < 0.001)
}

// Against the plain way: the nearest of all segments of the field.
@(test)
MarchingSquaresRayMatchesAllSegmentsTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{12, 10}
    state: rand.Default_Random_State
    generator: rand.Generator = rand.default_random_generator(&state)
    rand.reset(21, generator)
    context.random_generator = generator
    mismatches: int
    for _ in 0 ..< 400 {
        field: [SIZE.x * SIZE.y]f32
        for i in 0 ..< len(field) {
            field[i] = rand.float32()
        }
        segments: [(SIZE.x - 1) * (SIZE.y - 1) * 2]Segment
        count, _ := MarchingSquaresSegments(field[:], SIZE, 0.5, segments[:])
        origin: Vec2 = {rand.float32() * 11, rand.float32() * 9}
        angle: f32 = rand.float32() * math.TAU
        dir: Vec2 = {math.cos(angle), math.sin(angle)}
        if MarchingSquaresInside(field[:], SIZE, 0.5, origin) { continue }
        best: f32 = max(f32)
        for s in segments[:count] {
            distance, ok := rayVsSegment(origin, dir, s)
            if ok && distance < best { best = distance }
        }
        hit: Hit = MarchingSquaresRay(field[:], SIZE, 0.5, origin, dir, 1000)
        if hit.hit != (best < max(f32)) || (hit.hit && abs(hit.distance - best) > 0.002) {
            mismatches += 1
        }
    }
    testing.expectf(t, mismatches == 0, "%d of 400 rays differ from the nearest segment", mismatches)
}

@(test)
MarchingSquaresSweepTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{10, 10}
    field: [SIZE.x * SIZE.y]f32
    groundField(field[:], SIZE)
    hit: Hit = MarchingSquaresSweepCircle(field[:], SIZE, 4.5, {3, 1}, {3, 8}, 1)
    testing.expect(t, hit.hit)
    testing.expect(t, abs(hit.position.y - 3.5) < 0.001)                           // the circle's center when it touches
    testing.expect(t, abs(hit.distance - 2.5 / 7) < 0.001)
    testing.expect(t, abs(hit.normal.y + 1) < 0.001)
    testing.expect(t, abs(hit.point.y - 4.5) < 0.001)
    testing.expect(t, !MarchingSquaresSweepCircle(field[:], SIZE, 4.5, {3, 1}, {3, 3}, 1).hit)   // stops short
    already: Hit = MarchingSquaresSweepCircle(field[:], SIZE, 4.5, {3, 4}, {3, 5}, 1)             // overlapping at the start
    testing.expect(t, already.hit && already.distance == 0)

    // against a bump: the circle meets its end point first
    bump: [SIZE.x * SIZE.y]f32
    for y in 0 ..< SIZE.y {
        for x in 0 ..< SIZE.x {
            bump[x + y * SIZE.x] = 1 if y >= 6 || (x == 5 && y >= 4) else 0
        }
    }
    side: Hit = MarchingSquaresSweepCircle(bump[:], SIZE, 0.5, {1, 3.5}, {8, 3.5}, 0.5)
    testing.expect(t, side.hit)
    testing.expect(t, side.position.x < 5 && side.position.x > 3)
    testing.expect(t, side.normal.x < 0)
}

// Against stepping the circle along the move and measuring the distance to every segment: the sweep stops where the stepping first overlaps (within one step).
@(test)
MarchingSquaresSweepMatchesSteppingTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{12, 10}
    state: rand.Default_Random_State
    generator: rand.Generator = rand.default_random_generator(&state)
    rand.reset(33, generator)
    context.random_generator = generator
    bad: int
    for _ in 0 ..< 300 {
        field: [SIZE.x * SIZE.y]f32
        for i in 0 ..< len(field) {
            field[i] = rand.float32() if rand.float32() < 0.5 else 0
        }
        segments: [(SIZE.x - 1) * (SIZE.y - 1) * 2]Segment
        count, _ := MarchingSquaresSegments(field[:], SIZE, 0.5, segments[:])
        from: Vec2 = {1 + rand.float32() * 9, 1 + rand.float32() * 7}
        to: Vec2 = from + {rand.float32() * 6 - 3, rand.float32() * 6 - 3}
        radius: f32 = 0.3 + rand.float32() * 0.4
        if MarchingSquaresInside(field[:], SIZE, 0.5, from) { continue }
        overlapping: bool
        for s in segments[:count] {
            if distanceToSegment(from, s.from, s.to) <= radius { overlapping = true }
        }
        if overlapping { continue }
        STEPS :: 400
        first: int = -1
        for i in 0 ..= STEPS {
            point: Vec2 = from + (to - from) * (f32(i) / STEPS)
            for s in segments[:count] {
                if distanceToSegment(point, s.from, s.to) < radius { first = i }
                if first >= 0 { break }
            }
            if first >= 0 { break }
        }
        hit: Hit = MarchingSquaresSweepCircle(field[:], SIZE, 0.5, from, to, radius)
        if first < 0 {
            if hit.hit && hit.distance < 0.99 { bad += 1 }
        } else {
            expected: f32 = f32(first) / STEPS
            if !hit.hit || hit.distance > expected + 0.0001 || hit.distance < expected - 0.02 { bad += 1 }
        }
    }
    testing.expectf(t, bad == 0, "%d of 300 sweeps differ from stepping", bad)
}

// ---------------------------------------------------------------------------------------------------------------------- more edits

@(test)
MarchingSquaresBoxAndPolygonTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{12, 10}
    field: [SIZE.x * SIZE.y]f32
    region: Region = MarchingSquaresSetBox(field[:], SIZE, {2, 3}, {5, 6}, 1)
    for y in 0 ..< SIZE.y {
        for x in 0 ..< SIZE.x {
            inside: bool = x >= 2 && x <= 5 && y >= 3 && y <= 6
            testing.expect_value(t, field[x + y * SIZE.x], f32(1) if inside else f32(0))
        }
    }
    testing.expect(t, region.min.x <= 2 && region.max.x >= 5)
    // a soft edge: weight 0.5 half a soft width away
    for i in 0 ..< len(field) { field[i] = 0 }
    _ = MarchingSquaresSetBox(field[:], SIZE, {4, 4}, {6, 6}, 1, 2)
    testing.expect_value(t, field[5 + 5 * SIZE.x], f32(1))
    testing.expect_value(t, field[7 + 5 * SIZE.x], f32(0.5))
    testing.expect_value(t, field[9 + 5 * SIZE.x], f32(0))
    // a triangle
    for i in 0 ..< len(field) { field[i] = 0 }
    triangle: [3]Vec2 = {{1, 1}, {9, 1}, {1, 7}}
    poly_region: Region = MarchingSquaresSetPolygon(field[:], SIZE, triangle[:], 1)
    testing.expect_value(t, field[2 + 2 * SIZE.x], f32(1))
    testing.expect_value(t, field[8 + 6 * SIZE.x], f32(0))
    testing.expect(t, poly_region.min.x == 1 && poly_region.max.y == 7)
    outside: Region = MarchingSquaresSetBox(field[:], SIZE, {50, 50}, {60, 60}, 1)
    testing.expect(t, outside.min.x > outside.max.x)
}

@(test)
MarchingSquaresLevelAndSmoothTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{20, 14}
    field: [SIZE.x * SIZE.y]f32
    for i in 0 ..< len(field) { field[i] = 0.5 }
    _ = MarchingSquaresLevel(field[:], SIZE, {10, 9}, 4, 6, 1)                  // the center is below the height 6: solid
    testing.expect_value(t, field[10 + 9 * SIZE.x], f32(1))
    _ = MarchingSquaresLevel(field[:], SIZE, {10, 3}, 4, 6, 1)                  // above it: empty
    testing.expect_value(t, field[10 + 3 * SIZE.x], f32(0))
    // smoothing a spike
    for i in 0 ..< len(field) { field[i] = 0 }
    field[10 + 7 * SIZE.x] = 1
    scratch: [128]f32
    testing.expect(t, MarchingSquaresSmoothScratch(3) <= len(scratch))
    _ = MarchingSquaresSmooth(field[:], SIZE, {10, 7}, 3, 1, scratch[:])
    testing.expect(t, abs(field[10 + 7 * SIZE.x] - 1.0 / 9) < 0.0001)
    testing.expect(t, field[11 + 7 * SIZE.x] > 0 && field[11 + 7 * SIZE.x] < 1.0 / 9 + 0.0001)
    testing.expect_value(t, field[16 + 7 * SIZE.x], f32(0))
}

@(test)
MarchingSquaresMaskTest :: proc(t: ^testing.T) {
    MASK :: Vec2i{3, 2}
    mask: [MASK.x * MASK.y]u8 = {0, 1, 0, 0, 0, 0}
    field: [(MASK.x + 1) * (MASK.y + 1)]f32
    _ = MarchingSquaresFromMask(mask[:], MASK, field[:])
    testing.expect_value(t, field[1 + 0 * 4], f32(0.5))
    testing.expect_value(t, field[2 + 1 * 4], f32(0.25))
    testing.expect_value(t, field[0 + 2 * 4], f32(0))
    segments: [8]Segment
    count, _ := MarchingSquaresSegments(field[:], {4, 3}, 0.5, segments[:])
    testing.expect(t, count > 0)
    // a tile changes: only the corners around it are written, and the result equals a full conversion
    mask[2 + 1 * 3] = 1
    updated: [(MASK.x + 1) * (MASK.y + 1)]f32 = field
    written: Region = MarchingSquaresFromMaskIn(mask[:], MASK, updated[:], {{2, 1}, {2, 1}})
    testing.expect(t, written.max.x - written.min.x <= 1)
    again: [(MASK.x + 1) * (MASK.y + 1)]f32
    _ = MarchingSquaresFromMask(mask[:], MASK, again[:])
    testing.expect_value(t, updated, again)
}

@(test)
MarchingSquaresMaterialsTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{14, 8}
    field: [SIZE.x * SIZE.y]f32
    materials: [SIZE.x * SIZE.y]u8
    _ = MarchingSquaresBrush(field[:], SIZE, {from = {3, 4}, to = {3, 4}, radius = 3, strength = 1, hardness = 1, low = 0, high = 1}, materials[:], 1)
    _ = MarchingSquaresBrush(field[:], SIZE, {from = {10, 4}, to = {10, 4}, radius = 3, strength = 1, hardness = 1, low = 0, high = 1}, materials[:], 2)
    testing.expect_value(t, materials[3 + 4 * SIZE.x], u8(1))
    testing.expect_value(t, materials[10 + 4 * SIZE.x], u8(2))
    // digging leaves the material
    _ = MarchingSquaresBrush(field[:], SIZE, {from = {10, 4}, to = {10, 4}, radius = 1.5, strength = -1, hardness = 1, low = 0, high = 1}, materials[:], 9)
    testing.expect_value(t, materials[10 + 4 * SIZE.x], u8(2))
    triangles: [(SIZE.x - 1) * (SIZE.y - 1) * 4]Triangle
    tri_materials: [(SIZE.x - 1) * (SIZE.y - 1) * 4]u8
    count, ok := MarchingSquaresFill(field[:], SIZE, 0.5, triangles[:], true, materials[:], tri_materials[:])
    testing.expect(t, ok)
    ones: int
    twos: int
    for i in 0 ..< count {
        center: Vec2 = (triangles[i][0] + triangles[i][1] + triangles[i][2]) / 3
        if tri_materials[i] == 1 {
            ones += 1
            testing.expect(t, center.x < 7, "material 1 is on the left")
        } else if tri_materials[i] == 2 {
            twos += 1
            testing.expect(t, center.x > 7, "material 2 is on the right")
        }
    }
    testing.expect(t, ones > 0 && twos > 0)
}

@(private = "file")
Window :: struct {
    origin: Vec2i,
    unloaded: int,
    unloaded_sum: f32,
}

@(private = "file")
worldValue :: proc(x, y: int) -> f32 {
    return f32(x * 100 + y)
}

@(test)
MarchingSquaresScrollTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{6, 5}
    window: Window
    field: [SIZE.x * SIZE.y]f32
    for y in 0 ..< SIZE.y {
        for x in 0 ..< SIZE.x {
            field[x + y * SIZE.x] = worldValue(x, y)
        }
    }
    unload :: proc(user: rawptr, x, y: int, value: f32) {
        window: ^Window = cast(^Window)user
        window.unloaded += 1
        window.unloaded_sum += value
        _ = x
        _ = y
    }
    load :: proc(user: rawptr, x, y: int) -> f32 {
        window: ^Window = cast(^Window)user
        return worldValue(window.origin.x + x, window.origin.y + y)
    }
    shifts: [6]Vec2i = {{2, 0}, {-1, 0}, {0, 1}, {0, -2}, {-3, 2}, {10, -10}}
    for shift in shifts {
        before: int = window.unloaded
        window.origin += shift                              // the window's corner in the world
        MarchingSquaresScroll(field[:], SIZE, shift, &window, unload, load)
        for y in 0 ..< SIZE.y {
            for x in 0 ..< SIZE.x {
                testing.expectf(t, field[x + y * SIZE.x] == worldValue(window.origin.x + x, window.origin.y + y), "shift %v: sample %d, %d", shift, x, y)
            }
        }
        left: int = SIZE.x * SIZE.y - max(SIZE.x - abs(shift.x), 0) * max(SIZE.y - abs(shift.y), 0)
        testing.expectf(t, window.unloaded - before == left, "shift %v: %d samples left", shift, left)
    }
}

@(private = "file")
worldHeight :: proc(x, y: int) -> f32 {
    return math.sin(f32(x) * 0.37) + math.cos(f32(y) * 0.29)
}

@(private = "file")
worldGenerate :: proc(user: rawptr, key: cs.Key, values: []f32, materials: []u8) {
    saved := cast(^map[cs.Key][]f32)user
    if kept, found := saved[key]; found {
        copy(values, kept)
        return
    }
    for i in 0 ..< len(values) {
        values[i] = worldHeight(key.x * 4 + i % 4, key.y * 4 + i / 4)
    }
}

@(private = "file")
worldEvict :: proc(user: rawptr, key: cs.Key, values: []f32, materials: []u8, edited: bool) {
    if !edited { return }
    saved := cast(^map[cs.Key][]f32)user
    if key not_in saved { saved[key] = make([]f32, len(values)) }
    copy(saved[key], values)
}

// The window over a chunk store shows the same world however it is scrolled and however few slots the store has, and an edit comes back.
@(test)
MarchingSquaresWorldTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{9, 7}
    for slot_count in ([2]int{50, 4}) {
        saved: map[cs.Key][]f32 = make(map[cs.Key][]f32)
        defer {
            for _, v in saved { delete(v) }
            delete(saved)
        }
        slots: []cs.Slot = make([]cs.Slot, slot_count)
        values: []f32 = make([]f32, slot_count * 16)
        defer delete(slots)
        defer delete(values)
        store: cs.Store
        cs.ChunkStoreInit(&store, 16, slots, values, nil, &saved, worldGenerate, worldEvict)
        field: [SIZE.x * SIZE.y]f32
        window: World = {store = &store, chunk = {4, 4}}
        MarchingSquaresWorldFill(field[:], SIZE, &window)
        field[4 + 3 * SIZE.x] = 99
        shifts: [7]Vec2i = {{3, 0}, {0, -2}, {-4, 1}, {20, 0}, {-20, 0}, {-3, 4}, {4, -3}}
        for shift in shifts {
            MarchingSquaresWorldScroll(field[:], SIZE, shift, &window)
            for y in 0 ..< SIZE.y {
                for x in 0 ..< SIZE.x {
                    world: Vec2i = window.origin + {x, y}
                    if world == {4, 3} { continue }
                    if abs(field[x + y * SIZE.x] - worldHeight(world.x, world.y)) > 0.0001 {
                        testing.expectf(t, false, "%d slots, shift %v: sample %v is wrong", slot_count, shift, world)
                        return
                    }
                }
            }
        }
        MarchingSquaresWorldScroll(field[:], SIZE, {0, 0} - window.origin, &window)
        testing.expect_value(t, window.origin, Vec2i{0, 0})
        testing.expect_value(t, field[4 + 3 * SIZE.x], f32(99))
    }
}

// A box lands on a floor and stops with its bottom on it, slides along it, and is stopped by a wall; it hits where a fine stepping of the same box first overlaps the terrain.
@(test)
MarchingSquaresBoxTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{16, 12}
    field: [SIZE.x * SIZE.y]f32
    for y in 0 ..< SIZE.y {
        for x in 0 ..< SIZE.x {
            value: f32 = f32(y) - 5                                          // the floor: solid from y = 5.5 down (y grows downwards)
            if x >= 11 { value = 100 }                                         // a wall from x = 10.02
            field[x + y * SIZE.x] = value
        }
    }
    half: Vec2 = {1, 2}
    hit: Hit = MarchingSquaresSweepBox(field[:], SIZE, 0.5, {5, 1}, {5, 11}, half)
    testing.expect(t, hit.hit)
    testing.expect(t, abs(hit.position.y - 3.5) < 0.01, "the bottom of the box stops on the floor")
    testing.expect(t, abs(hit.normal.y + 1) < 0.01 && abs(hit.normal.x) < 0.01)
    position, slid, normal := MarchingSquaresSlideBox(field[:], SIZE, 0.5, {3, 3.5}, {4, 1}, half)
    testing.expect(t, slid && abs(normal.y + 1) < 0.01)
    testing.expect(t, abs(position.y - 3.5) < 0.01 && abs(position.x - 7) < 0.01, "slides along the floor with the sideways part of the move")
    wall: Hit = MarchingSquaresSweepBox(field[:], SIZE, 0.5, {3, 3}, {13, 3}, half)
    testing.expect(t, wall.hit && abs(wall.position.x - 9.02) < 0.02 && abs(wall.normal.x + 1) < 0.01, "the wall stops the box with its side")
    free: Hit = MarchingSquaresSweepBox(field[:], SIZE, 0.5, {3, 3.5}, {3, 0}, half)
    testing.expect(t, !free.hit, "moving up and away from the floor is free")
    along: Hit = MarchingSquaresSweepBox(field[:], SIZE, 0.5, {3, 3.5}, {8, 3.5}, half)
    testing.expect(t, !along.hit, "moving along the floor while touching it is free")
    inside: Hit = MarchingSquaresSweepBox(field[:], SIZE, 0.5, {3, 8}, {5, 8}, half)
    testing.expect(t, inside.hit && inside.distance == 0)
    // a box that is already in the corner between the floor and the wall does not move into either
    corner, _, _ := MarchingSquaresSlideBox(field[:], SIZE, 0.5, {9.02, 3.5}, {4, 4}, half)
    testing.expect(t, abs(corner.x - 9.02) < 0.05 && abs(corner.y - 3.5) < 0.05)

    // against a fine stepping on a field of blobs
    BIG :: Vec2i{40, 30}
    blobs: [BIG.x * BIG.y]f32
    state: rand.Default_Random_State
    generator: rand.Generator = rand.default_random_generator(&state)
    rand.reset(7, generator)
    context.random_generator = generator
    agree: int
    rounds: int
    for _ in 0 ..< 400 {
        for i in 0 ..< len(blobs) { blobs[i] = 0 }
        for _ in 0 ..< 6 {
            centre: Vec2 = {5 + rand.float32() * 30, 5 + rand.float32() * 20}
            radius: f32 = 2 + rand.float32() * 3
            _ = MarchingSquaresBrush(blobs[:], BIG, {from = centre, to = centre, radius = radius, strength = 1, hardness = 0.5, low = 0, high = 1})
        }
        box: Vec2 = {0.5 + rand.float32() * 1.5, 0.5 + rand.float32() * 1.5}
        start: Vec2 = {3 + rand.float32() * 34, 3 + rand.float32() * 24}
        overlaps :: proc(field: []f32, size: Vec2i, at, half: Vec2) -> bool {
            for i in 0 ..= 20 {
                u: f32 = f32(i) / 20 * 2 - 1
                for p in ([4]Vec2{{u * half.x, -half.y}, {u * half.x, half.y}, {-half.x, u * half.y}, {half.x, u * half.y}}) {
                    if MarchingSquaresSolid(field, size, 0.5, at + p) { return true }
                }
            }
            return false
        }
        if overlaps(blobs[:], BIG, start, box) || MarchingSquaresInside(blobs[:], BIG, 0.5, start) { continue }
        angle: f32 = rand.float32() * 6.2831853
        move: Vec2 = {math.cos(angle), math.sin(angle)} * (2 + rand.float32() * 6)
        length: f32 = math.hypot(move.x, move.y)
        end: Vec2 = start + move
        if end.x < 3 || end.y < 3 || end.x > 37 || end.y > 27 { continue }
        rounds += 1
        swept: Hit = MarchingSquaresSweepBox(blobs[:], BIG, 0.5, start, end, box)
        stepped: f32 = -1
        for s in 1 ..= 400 {
            if overlaps(blobs[:], BIG, start + move * (f32(s) / 400), box) {
                stepped = f32(s) / 400 * length
                break
            }
        }
        if !swept.hit && stepped < 0 { agree += 1; continue }
        if swept.hit && stepped >= 0 && abs(swept.distance * length - stepped) < 0.3 { agree += 1; continue }
    }
    testing.expect(t, rounds > 100)
    testing.expectf(t, agree * 100 >= rounds * 97, "the sweep agrees with the fine stepping in %d of %d random moves", agree, rounds)
}

@(test)
MarchingSquaresChunkOfTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{33, 20}
    testing.expect_value(t, MarchingSquaresChunkOf(SIZE, 8, {0, 0}), Vec2i{0, 0})
    testing.expect_value(t, MarchingSquaresChunkOf(SIZE, 8, {7.9, 8}), Vec2i{0, 1})
    testing.expect_value(t, MarchingSquaresChunkOf(SIZE, 8, {16, 19}), Vec2i{2, 2})
    testing.expect_value(t, MarchingSquaresChunkOf(SIZE, 8, {-3, 99}), Vec2i{0, 2})          // outside: the nearest chunk
    testing.expect_value(t, MarchingSquaresChunkOf(SIZE, 8, {32.5, 5}), Vec2i{3, 0})
    // a ray hit lies in the chunk that holds its terrain
    field: [SIZE.x * SIZE.y]f32
    for y in 0 ..< SIZE.y { for x in 0 ..< SIZE.x { field[x + y * SIZE.x] = f32(y) - 12 } }
    hit: Hit = MarchingSquaresRay(field[:], SIZE, 0.5, {20, 2}, {0, 1}, 100)
    testing.expect(t, hit.hit)
    testing.expect_value(t, MarchingSquaresChunkOf(SIZE, 8, hit.point), Vec2i{2, 1})
}

// `MarchingSquaresInside` is the filled region exactly: on random fields (saddles included) it agrees with "the point lies in a triangle of MarchingSquaresFill" for random points
// away from the outline, and a point just to either side of an outline segment is inside on the inside (positive cross) side only. Where `Solid` (bilinear) differs it is the
// bilinear curve that is off, never this.
@(test)
MarchingSquaresInsideTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{14, 12}
    field: [SIZE.x * SIZE.y]f32
    state: rand.Default_Random_State
    generator: rand.Generator = rand.default_random_generator(&state)
    rand.reset(5, generator)
    context.random_generator = generator
    triangles: [(SIZE.x - 1) * (SIZE.y - 1) * 4]Triangle
    segments: [(SIZE.x - 1) * (SIZE.y - 1) * 2]Segment
    disagree_with_solid: int
    tested: int
    for round in 0 ..< 20 {
        for &v in field { v = rand.float32() }
        n, ok := MarchingSquaresFill(field[:], SIZE, 0.5, triangles[:])
        testing.expect(t, ok)
        in_fill :: proc(tris: []Triangle, p: Vec2) -> bool {
            for tri in tris {
                a, b, c := tri[0], tri[1], tri[2]
                d1: f32 = (p.x - b.x) * (a.y - b.y) - (a.x - b.x) * (p.y - b.y)
                d2: f32 = (p.x - c.x) * (b.y - c.y) - (b.x - c.x) * (p.y - c.y)
                d3: f32 = (p.x - a.x) * (c.y - a.y) - (c.x - a.x) * (p.y - a.y)
                negative: bool = d1 < 0 || d2 < 0 || d3 < 0
                positive: bool = d1 > 0 || d2 > 0 || d3 > 0
                if !(negative && positive) { return true }
            }
            return false
        }
        for _ in 0 ..< 400 {
            p: Vec2 = {rand.float32() * f32(SIZE.x - 1), rand.float32() * f32(SIZE.y - 1)}
            inside: bool = MarchingSquaresInside(field[:], SIZE, 0.5, p)
            if inside != in_fill(triangles[:n], p) {
                // only a point within a hair of the outline may differ (the edge of a triangle)
                testing.expectf(t, false, "round %d: %v inside %v but the fill says %v", round, p, inside, !inside)
                return
            }
            tested += 1
            if inside != MarchingSquaresSolid(field[:], SIZE, 0.5, p) { disagree_with_solid += 1 }
        }
        // each outline segment: a hair to its inside is inside, a hair to the other side is not (the inside is on the positive cross side)
        count, _ := MarchingSquaresSegments(field[:], SIZE, 0.5, segments[:])
        for seg in segments[:count] {
            mid: Vec2 = (seg.from + seg.to) * 0.5
            dir: Vec2 = seg.to - seg.from
            length: f32 = math.sqrt(dir.x * dir.x + dir.y * dir.y)
            if length < 0.05 { continue }
            normal: Vec2 = {-dir.y, dir.x} / length            // the positive cross side is the inside
            testing.expect(t, MarchingSquaresInside(field[:], SIZE, 0.5, mid + normal * 0.002), "a hair to the inside is inside")
            testing.expect(t, !MarchingSquaresInside(field[:], SIZE, 0.5, mid - normal * 0.002), "a hair to the outside is outside")
        }
    }
    testing.expect(t, tested == 20 * 400)
    testing.expectf(t, disagree_with_solid > 0, "the bilinear Solid differs from the outline somewhere (%d of %d), which is the reason for this proc", disagree_with_solid, tested)
}

// The lines of neighbouring chunks join into the chains of the whole field: same chains (same points, a loop may start elsewhere), loops that cross chunks become closed chains.
@(test)
MarchingSquaresJoinTest :: proc(t: ^testing.T) {
    SIZE :: Vec2i{31, 27}
    CHUNK :: 6
    field: [SIZE.x * SIZE.y]f32
    state: rand.Default_Random_State
    generator: rand.Generator = rand.default_random_generator(&state)
    rand.reset(9, generator)
    context.random_generator = generator
    LIMIT :: SIZE.x * SIZE.y * 2
    whole_points: [LIMIT]Vec2
    whole_chains: [LIMIT]Chain
    scratch: [2 * (SIZE.x * SIZE.y * 2)]i32
    piece_points: [LIMIT * 2]Vec2
    piece_chains: [LIMIT]Chain
    joined_points: [LIMIT * 2]Vec2
    joined_chains: [LIMIT]Chain
    join_scratch: [8192 + 4 * LIMIT]i32       // MarchingSquaresJoinScratch(LIMIT): the table is the next power of two of 2 * LIMIT
    crossing_loops: int
    for round in 0 ..< 12 {
        // blobs, so there are loops, lines to the field border, and some loops that cross several chunks
        for &v in field { v = 0 }
        for _ in 0 ..< 6 {
            centre: Vec2 = {rand.float32() * f32(SIZE.x), rand.float32() * f32(SIZE.y)}
            radius: f32 = 3 + rand.float32() * 7
            for y in 0 ..< SIZE.y {
                for x in 0 ..< SIZE.x {
                    d: Vec2 = {f32(x), f32(y)} - centre
                    field[x + y * SIZE.x] += max(0, 1 - (d.x * d.x + d.y * d.y) / (radius * radius))
                }
            }
        }
        wp, wc, wok := MarchingSquaresChains(field[:], SIZE, 0.5, whole_points[:], whole_chains[:], scratch[:])
        testing.expect(t, wok)
        pp, pc: int
        chunks: Vec2i = MarchingSquaresChunks(SIZE, CHUNK)
        for cy in 0 ..< chunks.y {
            for cx in 0 ..< chunks.x {
                n_points, n_chains, ok := MarchingSquaresChainsIn(field[:], SIZE, 0.5, MarchingSquaresChunkCells(SIZE, CHUNK, {cx, cy}), piece_points[pp:], piece_chains[pc:], scratch[:])
                testing.expect(t, ok)
                for i in 0 ..< n_chains { piece_chains[pc + i].first += pp }
                pp += n_points
                pc += n_chains
            }
        }
        jp, jc, jok := MarchingSquaresJoin(piece_points[:pp], piece_chains[:pc], joined_points[:], joined_chains[:], join_scratch[:])
        testing.expect(t, jok)
        testing.expect_value(t, jc, wc)
        testing.expect_value(t, jp, wp)
        // every joined chain is a chain of the whole field
        for joined in joined_chains[:jc] {
            found: bool
            for whole in whole_chains[:wc] {
                if whole.count != joined.count || whole.closed != joined.closed { continue }
                if !joined.closed {
                    same: bool = true
                    for i in 0 ..< joined.count { if whole_points[whole.first + i] != joined_points[joined.first + i] { same = false; break } }
                    if same { found = true; break }
                } else {
                    for shift in 0 ..< whole.count {
                        same: bool = true
                        for i in 0 ..< joined.count {
                            if whole_points[whole.first + (i + shift) % whole.count] != joined_points[joined.first + i] { same = false; break }
                        }
                        if same { found = true; break }
                    }
                    if found { break }
                }
            }
            testing.expectf(t, found, "round %d: a joined chain of %d points (closed %v) is not in the whole field", round, joined.count, joined.closed)
            if joined.closed {
                // was it in one chunk's output as a closed chain? if not, it crossed chunks
                crosses: bool = true
                for piece in piece_chains[:pc] { if piece.closed && piece.count == joined.count { crosses = false } }
                if crosses { crossing_loops += 1 }
            }
        }
    }
    testing.expect(t, crossing_loops > 0, "the test fields have loops that cross chunks")
}
