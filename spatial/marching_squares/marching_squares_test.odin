#+build !js
package marching_squares

import "core:math"
import "core:math/rand"
import "core:testing"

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
        center: Vec2 = {f32(rand.int_max(SIZE.x)), f32(rand.int_max(SIZE.y))}
        region: Region = MarchingSquaresBrush(field[:], SIZE, {from = center, to = center + {3, 1}, radius = 2.5, strength = -1 if round % 2 == 0 else 1, hardness = 0.3, low = 0, high = 1})
        _ = MarchingSquaresMarkDirty(dirty[:], SIZE, CHUNK, region)
    }
    testing.expect(t, rebuilt < 20 + 30 * 4, "an edit rebuilds a few chunks, not all of them")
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
