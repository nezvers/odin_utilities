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
