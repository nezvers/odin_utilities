package marching_squares

// Marching squares: the outline (isoline) and the filled area of a scalar field on a grid. The field is a slice of the caller, one sample per
// grid point (index x + y * width, the cells lie between four samples, so a field of W x H samples has (W - 1) x (H - 1) cells). A sample is
// inside when it is >= iso. Every output goes into a slice of the caller and nothing is allocated: when it does not fit, the call says so and
// returns how many entries it would have needed (size the buffer with the `...Max` procs, or call twice).
//
//   field: [W * H]f32
//   segments: [MarchingSquaresSegmentsMax({W, H})]Segment
//   count, ok := MarchingSquaresSegments(field[:], {W, H}, 0.5, segments[:])      // segments[:count]
//
// Positions are in sample units (the sample at x, y is at x, y): scale and offset them into your world. Crossings are placed by linear
// interpolation between the two samples (`smooth`), or at the middle of the edge (blocky, and exactly repeatable in integer-like fields).
// All outputs follow one orientation: walking along a segment or a chain, the inside is on the side where cross(direction, toInside) is positive
// (see MarchingSquaresSegments). A saddle cell (two opposite
// corners inside) is joined or split by the value at the center of the cell, so the picture does not depend on the order of the corners.
//
// Limits: 2D only; one iso level per call; a field sample that is NaN counts as outside; no multi resolution or merging of neighbouring chunks
// (call it per chunk with one sample of overlap: the crossings on the shared edge are identical); chains are not simplified.

Vec2 :: [2]f32
Vec2i :: [2]int

Segment :: struct {
    from: Vec2,
    to: Vec2,
}

Triangle :: [3]Vec2

// A run of `count` points in a points slice: a line (open) or a loop (closed: the last point joins the first, it is not repeated).
Chain :: struct {
    first: int,
    count: int,
    closed: bool,
}

// --------------------------------------------------------------------------------------------------------------------- the cell cases

// A corner of a cell is inside when its sample is >= iso. Bit 0 top left, 1 top right, 2 bottom right, 3 bottom left.
MarchingSquaresCase :: proc(top_left, top_right, bottom_right, bottom_left: f32, iso: f32) -> u8 {
    result: u8
    if top_left >= iso { result |= 1 }
    if top_right >= iso { result |= 2 }
    if bottom_right >= iso { result |= 4 }
    if bottom_left >= iso { result |= 8 }
    return result
}

@(private)
Side :: enum u8 {
    TOP,
    RIGHT,
    BOTTOM,
    LEFT,
}

@(private)
Crossing :: struct {
    from: Side,
    to: Side,
}

// The segments of a cell by case, walking so that the inside is on the positive cross side. The saddles (5, 10) have two readings, picked
// by `saddleJoined`.
@(private)
CASE_SEGMENTS: [16][2]Crossing
@(private)
CASE_COUNT: [16]u8
@(private)
SADDLE_SPLIT: [2][2]Crossing           // [0] case 5 with the center outside, [1] case 10

@(private, init)
caseTables :: proc "contextless" () {
    single :: proc "contextless" (index: u8, from, to: Side) {
        CASE_SEGMENTS[index][0] = {from, to}
        CASE_COUNT[index] = 1
    }
    // one corner inside (1, 2, 4, 8) and its complement (14, 13, 11, 7: the same crossing walked the other way)
    single(1, .TOP, .LEFT)
    single(2, .RIGHT, .TOP)
    single(4, .BOTTOM, .RIGHT)
    single(8, .LEFT, .BOTTOM)
    single(14, .LEFT, .TOP)
    single(13, .TOP, .RIGHT)
    single(11, .RIGHT, .BOTTOM)
    single(7, .BOTTOM, .LEFT)
    // two neighbouring corners inside: a line across
    single(3, .RIGHT, .LEFT)
    single(6, .BOTTOM, .TOP)
    single(12, .LEFT, .RIGHT)
    single(9, .TOP, .BOTTOM)
    // saddles, center inside: the two outside corners are cut off
    CASE_SEGMENTS[5] = {{.TOP, .RIGHT}, {.BOTTOM, .LEFT}}
    CASE_COUNT[5] = 2
    CASE_SEGMENTS[10] = {{.LEFT, .TOP}, {.RIGHT, .BOTTOM}}
    CASE_COUNT[10] = 2
    // saddles, center outside: the two inside corners are cut off
    SADDLE_SPLIT[0] = {{.TOP, .LEFT}, {.BOTTOM, .RIGHT}}
    SADDLE_SPLIT[1] = {{.RIGHT, .TOP}, {.LEFT, .BOTTOM}}
}

@(private)
cellCorners :: proc(field: []f32, size: Vec2i, x, y: int) -> (a, b, c, d: f32) {
    index: int = x + y * size.x
    return field[index], field[index + 1], field[index + 1 + size.x], field[index + size.x]
}

@(private)
cellCrossings :: proc(field: []f32, size: Vec2i, x, y: int, iso: f32) -> (crossings: [2]Crossing, count: int) {
    a, b, c, d := cellCorners(field, size, x, y)
    index: u8 = MarchingSquaresCase(a, b, c, d, iso)
    if index == 5 || index == 10 {
        // the center decides whether the two inside corners are one blob or two
        if (a + b + c + d) * 0.25 < iso {
            return SADDLE_SPLIT[index / 10], 2
        }
    }
    return CASE_SEGMENTS[index], int(CASE_COUNT[index])
}

// ---------------------------------------------------------------------------------------------------------------------- edges

// An edge between two neighbouring samples has one number: the horizontal ones (x, y)-(x + 1, y) first, then the vertical ones (x, y)-(x, y + 1).
@(private)
edgeCount :: proc(size: Vec2i) -> int {
    return (size.x - 1) * size.y + size.x * (size.y - 1)
}

@(private)
edgeOfCell :: proc(size: Vec2i, x, y: int, side: Side) -> int {
    horizontal: int = (size.x - 1) * size.y
    switch side {
    case .TOP: return x + y * (size.x - 1)
    case .BOTTOM: return x + (y + 1) * (size.x - 1)
    case .LEFT: return horizontal + x + y * size.x
    case .RIGHT: return horizontal + (x + 1) + y * size.x
    }
    return 0
}

// Where the field crosses the iso level on an edge. The two samples are on different sides of it, so the division cannot be by zero.
@(private)
edgePoint :: proc(field: []f32, size: Vec2i, edge: int, iso: f32, smooth: bool) -> Vec2 {
    horizontal: int = (size.x - 1) * size.y
    x, y, step_x, step_y: int
    first, second: int
    if edge < horizontal {
        x = edge % (size.x - 1)
        y = edge / (size.x - 1)
        step_x = 1
    } else {
        x = (edge - horizontal) % size.x
        y = (edge - horizontal) / size.x
        step_y = 1
    }
    first = x + y * size.x
    second = first + step_x + step_y * size.x
    t: f32 = 0.5
    if smooth {
        t = (iso - field[first]) / (field[second] - field[first])
        t = clamp(t, 0, 1)
    }
    return {f32(x) + f32(step_x) * t, f32(y) + f32(step_y) * t}
}

@(private)
sideOfEdge :: proc(field: []f32, size: Vec2i, x, y: int, side: Side, iso: f32, smooth: bool) -> Vec2 {
    return edgePoint(field, size, edgeOfCell(size, x, y, side), iso, smooth)
}

// ---------------------------------------------------------------------------------------------------------------------- segments

// The most segments any field of this size can give (two in every saddle cell).
MarchingSquaresSegmentsMax :: proc(size: Vec2i) -> int {
    return max(size.x - 1, 0) * max(size.y - 1, 0) * 2
}

// The outline as loose line segments, cell by cell (rows from the top). Walking along a segment the inside is on the positive cross side:
// cross(to - from, inside - from) > 0 (with y pointing down that is clockwise: the inside is on the right hand as drawn on a screen).
// `ok` is false when `out` was too small: count then says how many segments the field has, and `out` holds the first len(out) of them.
MarchingSquaresSegments :: proc(field: []f32, size: Vec2i, iso: f32, out: []Segment, smooth: bool = true) -> (count: int, ok: bool) {
    assert(size.x >= 2 && size.y >= 2, "a field needs at least 2 x 2 samples")
    assert(len(field) >= size.x * size.y)
    for y in 0 ..< size.y - 1 {
        for x in 0 ..< size.x - 1 {
            crossings, n := cellCrossings(field, size, x, y, iso)
            for i in 0 ..< n {
                if count < len(out) {
                    out[count] = {
                        sideOfEdge(field, size, x, y, crossings[i].from, iso, smooth),
                        sideOfEdge(field, size, x, y, crossings[i].to, iso, smooth),
                    }
                }
                count += 1
            }
        }
    }
    return count, count <= len(out)
}

// How many segments the field has (for sizing a buffer exactly).
MarchingSquaresCount :: proc(field: []f32, size: Vec2i, iso: f32) -> int {
    assert(size.x >= 2 && size.y >= 2)
    count: int
    for y in 0 ..< size.y - 1 {
        for x in 0 ..< size.x - 1 {
            _, n := cellCrossings(field, size, x, y, iso)
            count += n
        }
    }
    return count
}

// ---------------------------------------------------------------------------------------------------------------------- chains

// Scratch entries MarchingSquaresChains needs: two per edge.
MarchingSquaresScratch :: proc(size: Vec2i) -> int {
    return 2 * edgeCount(size)
}

// The outline as lines and loops: the segments joined end to end, each line or loop one `Chain` of consecutive `points`, walking in the orientation of
// MarchingSquaresSegments. Open lines (they end at the border of the field) come first, then the loops. `scratch` holds MarchingSquaresScratch(size) entries
// and is overwritten. ok is false when `points` or `chains` was too small; point_count and chain_count then say what was needed (the buffers hold what fit).
MarchingSquaresChains :: proc(
    field: []f32, size: Vec2i, iso: f32, points: []Vec2, chains: []Chain, scratch: []i32, smooth: bool = true,
) -> (point_count: int, chain_count: int, ok: bool) {
    assert(size.x >= 2 && size.y >= 2)
    assert(len(field) >= size.x * size.y)
    edges: int = edgeCount(size)
    assert(len(scratch) >= 2 * edges, "scratch is too small: MarchingSquaresScratch")
    next: []i32 = scratch[:edges]               // the edge a segment that starts on this edge ends on, -1 none, -2 already walked
    previous: []i32 = scratch[edges:2 * edges]  // the edge a segment that ends on this edge starts on, -1 none
    for i in 0 ..< edges {
        next[i] = -1
        previous[i] = -1
    }
    // every crossed edge is the end of one segment and the start of the one in the cell on the other side (or the line ends at the border)
    for y in 0 ..< size.y - 1 {
        for x in 0 ..< size.x - 1 {
            crossings, n := cellCrossings(field, size, x, y, iso)
            for i in 0 ..< n {
                from: int = edgeOfCell(size, x, y, crossings[i].from)
                to: int = edgeOfCell(size, x, y, crossings[i].to)
                next[from] = i32(to)
                previous[to] = i32(from)
            }
        }
    }
    // lines first (they start where nothing leads in), then what is left is loops
    for pass in 0 ..< 2 {
        for start in 0 ..< edges {
            if next[start] < 0 { continue }
            if pass == 0 && previous[start] >= 0 { continue }
            chain: Chain = {first = point_count, closed = pass == 1}
            edge: int = start
            for {
                if point_count < len(points) {
                    points[point_count] = edgePoint(field, size, edge, iso, smooth)
                }
                point_count += 1
                chain.count += 1
                following: i32 = next[edge]
                next[edge] = -2
                if following == -1 {                     // the end of a line: the last edge has a point but no segment leaves it
                    break
                }
                if next[following] == -2 {              // back at the first edge: the loop is closed, its point is in already
                    break
                }
                edge = int(following)
            }
            if chain_count < len(chains) {
                chains[chain_count] = chain
            }
            chain_count += 1
        }
    }
    ok = point_count <= len(points) && chain_count <= len(chains)
    return
}

// ---------------------------------------------------------------------------------------------------------------------- fill

// The most triangles any field of this size can give (four in a cell: a six corner polygon).
MarchingSquaresTrianglesMax :: proc(size: Vec2i) -> int {
    return max(size.x - 1, 0) * max(size.y - 1, 0) * 4
}

// The inside as triangles, cell by cell. Every triangle is wound the same way as the walk of the outline (clockwise on a screen with y down).
// ok is false when `out` was too small: count says how many triangles the field has.
MarchingSquaresFill :: proc(field: []f32, size: Vec2i, iso: f32, out: []Triangle, smooth: bool = true) -> (count: int, ok: bool) {
    assert(size.x >= 2 && size.y >= 2)
    assert(len(field) >= size.x * size.y)
    for y in 0 ..< size.y - 1 {
        for x in 0 ..< size.x - 1 {
            a, b, c, d := cellCorners(field, size, x, y)
            index: u8 = MarchingSquaresCase(a, b, c, d, iso)
            if index == 0 { continue }
            if (index == 5 || index == 10) && (a + b + c + d) * 0.25 < iso {
                // two separate blobs: one triangle in each inside corner
                first: u8 = 1 if index == 5 else 2          // top left or top right
                second: u8 = 4 if index == 5 else 8         // bottom right or bottom left
                count = cellPolygon(field, size, x, y, iso, first, smooth, out, count)
                count = cellPolygon(field, size, x, y, iso, second, smooth, out, count)
            } else {
                count = cellPolygon(field, size, x, y, iso, index, smooth, out, count)
            }
        }
    }
    return count, count <= len(out)
}

// The polygon of the inside corners in `mask` (and the crossings between them and the outside), walked around the cell and fanned into triangles.
@(private)
cellPolygon :: proc(field: []f32, size: Vec2i, x, y: int, iso: f32, mask: u8, smooth: bool, out: []Triangle, count: int) -> int {
    corners: [4]Vec2 = {{f32(x), f32(y)}, {f32(x + 1), f32(y)}, {f32(x + 1), f32(y + 1)}, {f32(x), f32(y + 1)}}
    sides: [4]Side = {.TOP, .RIGHT, .BOTTOM, .LEFT}      // the edge after corner i, walking top left, top right, bottom right, bottom left
    polygon: [6]Vec2
    n: int
    for i in 0 ..< 4 {
        inside: bool = mask & (1 << u8(i)) != 0
        next_inside: bool = mask & (1 << u8((i + 1) % 4)) != 0
        if inside {
            polygon[n] = corners[i]
            n += 1
        }
        if inside != next_inside {
            polygon[n] = sideOfEdge(field, size, x, y, sides[i], iso, smooth)
            n += 1
        }
    }
    result: int = count
    for i in 1 ..< n - 1 {
        if result < len(out) {
            out[result] = {polygon[0], polygon[i], polygon[i + 1]}
        }
        result += 1
    }
    return result
}
