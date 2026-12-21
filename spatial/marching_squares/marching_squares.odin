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

import "core:math"

Vec2 :: [2]f32
Vec2i :: [2]int

Segment :: struct {
    from: Vec2,
    to: Vec2,
}

Triangle :: [3]Vec2

// A rectangle of cells (the cell at x, y lies between the samples x, y and x + 1, y + 1): `min` is in, `max` is out.
Cells :: struct {
    min: Vec2i,
    max: Vec2i,
}

// A rectangle of samples, `max` is in. Empty when min > max (an edit that touched nothing).
Region :: struct {
    min: Vec2i,
    max: Vec2i,
}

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

@(private)
wholeField :: proc(size: Vec2i) -> Cells {
    return {{0, 0}, {size.x - 1, size.y - 1}}
}

@(private)
clampCells :: proc(size: Vec2i, cells: Cells) -> Cells {
    return {
        {clamp(cells.min.x, 0, size.x - 1), clamp(cells.min.y, 0, size.y - 1)},
        {clamp(cells.max.x, 0, size.x - 1), clamp(cells.max.y, 0, size.y - 1)},
    }
}

// The most segments any field of this size can give (two in every saddle cell).
MarchingSquaresSegmentsMax :: proc(size: Vec2i) -> int {
    return max(size.x - 1, 0) * max(size.y - 1, 0) * 2
}

// The outline as loose line segments, cell by cell (rows from the top). Walking along a segment the inside is on the positive cross side:
// cross(to - from, inside - from) > 0 (with y pointing down that is clockwise: the inside is on the right hand as drawn on a screen).
// `ok` is false when `out` was too small: count then says how many segments the field has, and `out` holds the first len(out) of them.
MarchingSquaresSegments :: proc(field: []f32, size: Vec2i, iso: f32, out: []Segment, smooth: bool = true) -> (count: int, ok: bool) {
    return MarchingSquaresSegmentsIn(field, size, iso, wholeField(size), out, smooth)
}

// The same for the cells of a rectangle only (a chunk of the terrain): the segments are the ones the whole field would give there.
MarchingSquaresSegmentsIn :: proc(field: []f32, size: Vec2i, iso: f32, cells: Cells, out: []Segment, smooth: bool = true) -> (count: int, ok: bool) {
    assert(size.x >= 2 && size.y >= 2, "a field needs at least 2 x 2 samples")
    assert(len(field) >= size.x * size.y)
    area: Cells = clampCells(size, cells)
    for y in area.min.y ..< area.max.y {
        for x in area.min.x ..< area.max.x {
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
MarchingSquaresCount :: proc(field: []f32, size: Vec2i, iso: f32, cells: Cells = {{0, 0}, {max(int), max(int)}}) -> int {
    assert(size.x >= 2 && size.y >= 2)
    count: int
    area: Cells = clampCells(size, cells)
    for y in area.min.y ..< area.max.y {
        for x in area.min.x ..< area.max.x {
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
    return MarchingSquaresChainsIn(field, size, iso, wholeField(size), points, chains, scratch, smooth)
}

// The same for the cells of a rectangle (a chunk): lines and loops that reach the rectangle's border end there, they are not followed into the next chunk.
// Only the edges of the rectangle are touched in `scratch`, so a small rectangle costs in proportion to its size, not to the field's.
MarchingSquaresChainsIn :: proc(
    field: []f32, size: Vec2i, iso: f32, cells: Cells, points: []Vec2, chains: []Chain, scratch: []i32, smooth: bool = true,
) -> (point_count: int, chain_count: int, ok: bool) {
    assert(size.x >= 2 && size.y >= 2)
    assert(len(field) >= size.x * size.y)
    edges: int = edgeCount(size)
    assert(len(scratch) >= 2 * edges, "scratch is too small: MarchingSquaresScratch")
    next: []i32 = scratch[:edges]               // the edge a segment that starts on this edge ends on, -1 none, -2 already walked
    previous: []i32 = scratch[edges:2 * edges]  // the edge a segment that ends on this edge starts on, -1 none
    area: Cells = clampCells(size, cells)
    for y in area.min.y ..< area.max.y {
        for x in area.min.x ..< area.max.x {
            for side in Side {
                edge: int = edgeOfCell(size, x, y, side)
                next[edge] = -1
                previous[edge] = -1
            }
        }
    }
    // every crossed edge is the end of one segment and the start of the one in the cell on the other side (or the line ends at the border)
    for y in area.min.y ..< area.max.y {
        for x in area.min.x ..< area.max.x {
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
        for cell in 0 ..< (area.max.x - area.min.x) * (area.max.y - area.min.y) * 4 {
            // the edges of the rectangle's cells in turn (an edge two cells share is met twice: the second time it is walked already)
            width: int = area.max.x - area.min.x
            start: int = edgeOfCell(size, area.min.x + cell / 4 % width, area.min.y + cell / 4 / width, Side(cell % 4))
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
MarchingSquaresFill :: proc(
    field: []f32, size: Vec2i, iso: f32, out: []Triangle, smooth: bool = true, materials: []u8 = nil, out_materials: []u8 = nil,
) -> (count: int, ok: bool) {
    return MarchingSquaresFillIn(field, size, iso, wholeField(size), out, smooth, materials, out_materials)
}

// The same for the cells of a rectangle. With `materials` (one id per sample, like the field) and `out_materials` (one per triangle) every triangle gets the material of
// the strongest inside corner of its cell, so layers of soil and rock can be drawn or told apart.
MarchingSquaresFillIn :: proc(
    field: []f32, size: Vec2i, iso: f32, cells: Cells, out: []Triangle, smooth: bool = true, materials: []u8 = nil, out_materials: []u8 = nil,
) -> (count: int, ok: bool) {
    assert(size.x >= 2 && size.y >= 2)
    assert(len(field) >= size.x * size.y)
    area: Cells = clampCells(size, cells)
    for y in area.min.y ..< area.max.y {
        for x in area.min.x ..< area.max.x {
            a, b, c, d := cellCorners(field, size, x, y)
            index: u8 = MarchingSquaresCase(a, b, c, d, iso)
            if index == 0 { continue }
            if (index == 5 || index == 10) && (a + b + c + d) * 0.25 < iso {
                // two separate blobs: one triangle in each inside corner
                first: u8 = 1 if index == 5 else 2          // top left or top right
                second: u8 = 4 if index == 5 else 8         // bottom right or bottom left
                count = cellPolygon(field, size, x, y, iso, first, smooth, out, count, materials, out_materials)
                count = cellPolygon(field, size, x, y, iso, second, smooth, out, count, materials, out_materials)
            } else {
                count = cellPolygon(field, size, x, y, iso, index, smooth, out, count, materials, out_materials)
            }
        }
    }
    return count, count <= len(out)
}

// The inside region of a cell for a corner mask: the inside corners and the crossings of the edges between an inside and an outside corner, walking the perimeter (at most 6
// points, convex).
@(private)
cellOutline :: proc(field: []f32, size: Vec2i, x, y: int, iso: f32, mask: u8, smooth: bool) -> (polygon: [6]Vec2, n: int) {
    corners: [4]Vec2 = {{f32(x), f32(y)}, {f32(x + 1), f32(y)}, {f32(x + 1), f32(y + 1)}, {f32(x), f32(y + 1)}}
    sides: [4]Side = {.TOP, .RIGHT, .BOTTOM, .LEFT}      // the edge after corner i, walking top left, top right, bottom right, bottom left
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
    return
}

// Is a point inside the terrain exactly as the outline and the fill draw it? `MarchingSquaresSolid` reads the bilinear value, whose level line curves inside a cell while the
// outline is straight between the crossings of the edges; the two differ by up to a fraction of a cell. This one tests the point against the very polygons of
// `MarchingSquaresFill` (same `smooth`), so a character that stands on the drawn surface is on the line it sees, and the answer is the same from both cells at a shared edge.
// Points outside the field are clamped to it.
MarchingSquaresInside :: proc(field: []f32, size: Vec2i, iso: f32, point: Vec2, smooth: bool = true) -> bool {
    assert(size.x >= 2 && size.y >= 2)
    x: f32 = clamp(point.x, 0, f32(size.x - 1))
    y: f32 = clamp(point.y, 0, f32(size.y - 1))
    ix: int = min(int(x), size.x - 2)
    iy: int = min(int(y), size.y - 2)
    a, b, c, d := cellCorners(field, size, ix, iy)
    index: u8 = MarchingSquaresCase(a, b, c, d, iso)
    if index == 0 { return false }
    p: Vec2 = {x, y}
    if (index == 5 || index == 10) && (a + b + c + d) * 0.25 < iso {
        first: u8 = 1 if index == 5 else 2
        second: u8 = 4 if index == 5 else 8
        return insideConvex(cellOutline(field, size, ix, iy, iso, first, smooth), p) || insideConvex(cellOutline(field, size, ix, iy, iso, second, smooth), p)
    }
    return insideConvex(cellOutline(field, size, ix, iy, iso, index, smooth), p)
}

@(private)
insideConvex :: proc(polygon: [6]Vec2, n: int, p: Vec2) -> bool {
    // the perimeter is walked top left, top right, bottom right, bottom left: the same turn at every corner for a point inside (on an edge counts as inside)
    for i in 0 ..< n {
        a: Vec2 = polygon[i]
        b: Vec2 = polygon[(i + 1) % n]
        if (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) < 0 { return false }
    }
    return true
}

// The polygon of the inside corners in `mask` (and the crossings between them and the outside), walked around the cell and fanned into triangles.
@(private)
cellPolygon :: proc(
    field: []f32, size: Vec2i, x, y: int, iso: f32, mask: u8, smooth: bool, out: []Triangle, count: int, materials: []u8, out_materials: []u8,
) -> int {
    material: u8
    if materials != nil {
        best: f32 = -max(f32)
        offsets: [4]int = {0, 1, 1 + size.x, size.x}
        for i in 0 ..< 4 {
            index: int = x + y * size.x + offsets[i]
            if mask & (1 << u8(i)) != 0 && field[index] > best {
                best = field[index]
                material = materials[index]
            }
        }
    }
    polygon, n := cellOutline(field, size, x, y, iso, mask, smooth)
    result: int = count
    for i in 1 ..< n - 1 {
        if result < len(out) {
            out[result] = {polygon[0], polygon[i], polygon[i + 1]}
            if result < len(out_materials) {
                out_materials[result] = material
            }
        }
        result += 1
    }
    return result
}

// ---------------------------------------------------------------------------------------------------------------------- editing

// A soft round brush, or a stroke (a capsule from `from` to `to`, in sample units): every sample within `radius` of the stroke moves by `strength` times the falloff, kept
// between `low` and `high`. A positive strength builds ground, a negative one digs. Inside `hardness` * radius (0 .. 1) the push is full, beyond it it fades to nothing, so the
// edge of the dug hole moves smoothly with the brush (the interpolated crossings follow it) instead of snapping to samples. For a mouse, give the position of the last frame as
// `from` and the position of this frame as `to`: a fast move leaves no gaps.
Brush :: struct {
    from: Vec2,
    to: Vec2,
    radius: f32,
    strength: f32,
    hardness: f32,
    low: f32,
    high: f32,
}

// Applies the brush (and with `materials`, building sets the material of the samples it raised) and returns the samples it touched (to give to MarchingSquaresMarkDirty). Empty when the stroke is outside of the field.
MarchingSquaresBrush :: proc(field: []f32, size: Vec2i, brush: Brush, materials: []u8 = nil, material: u8 = 0) -> Region {
    assert(len(field) >= size.x * size.y)
    assert(brush.radius > 0)
    low: Vec2i = {int(math.floor(min(brush.from.x, brush.to.x) - brush.radius)), int(math.floor(min(brush.from.y, brush.to.y) - brush.radius))}
    high: Vec2i = {int(math.ceil(max(brush.from.x, brush.to.x) + brush.radius)), int(math.ceil(max(brush.from.y, brush.to.y) + brush.radius))}
    region: Region = {
        {max(low.x, 0), max(low.y, 0)},
        {min(high.x, size.x - 1), min(high.y, size.y - 1)},
    }
    if region.min.x > region.max.x || region.min.y > region.max.y {
        return {{0, 0}, {-1, -1}}
    }
    hardness: f32 = clamp(brush.hardness, 0, 0.999)
    axis: Vec2 = brush.to - brush.from
    length_squared: f32 = axis.x * axis.x + axis.y * axis.y
    for y in region.min.y ..= region.max.y {
        for x in region.min.x ..= region.max.x {
            point: Vec2 = {f32(x), f32(y)}
            along: f32 = 0
            if length_squared > 0 {
                along = clamp(((point.x - brush.from.x) * axis.x + (point.y - brush.from.y) * axis.y) / length_squared, 0, 1)
            }
            nearest: Vec2 = brush.from + axis * along
            distance: f32 = math.hypot(point.x - nearest.x, point.y - nearest.y)
            if distance >= brush.radius { continue }
            t: f32 = distance / brush.radius
            falloff: f32 = 1
            if t > hardness {
                falloff = (1 - t) / (1 - hardness)
                falloff = falloff * falloff * (3 - 2 * falloff)         // smoothstep: no crease at the rim of the brush
            }
            index: int = x + y * size.x
            field[index] = clamp(field[index] + brush.strength * falloff, brush.low, brush.high)
            if materials != nil && brush.strength > 0 && falloff > 0 {
                materials[index] = material                    // building lays the material, digging leaves what is below
            }
        }
    }
    return region
}

// How many chunks of `chunk_cells` x `chunk_cells` cells cover the field (the last ones may be smaller).
MarchingSquaresChunks :: proc(size: Vec2i, chunk_cells: int) -> Vec2i {
    return {(size.x - 1 + chunk_cells - 1) / chunk_cells, (size.y - 1 + chunk_cells - 1) / chunk_cells}
}

// The chunk that holds a point (a ray's hit point, a character's position): its cell divided by the chunk size, kept inside the chunk grid of the field. A point on the border
// of two chunks belongs to the upper one (nudge the point along the ray when the lower one is wanted).
MarchingSquaresChunkOf :: proc(size: Vec2i, chunk_cells: int, point: Vec2) -> Vec2i {
    chunks: Vec2i = MarchingSquaresChunks(size, chunk_cells)
    return {
        clamp(int(math.floor(point.x)) / chunk_cells if point.x >= 0 else 0, 0, chunks.x - 1),
        clamp(int(math.floor(point.y)) / chunk_cells if point.y >= 0 else 0, 0, chunks.y - 1),
    }
}

// The scratch of MarchingSquaresJoin for `chain_count` chains.
MarchingSquaresJoinScratch :: proc(chain_count: int) -> int {
    return joinTableSize(chain_count) + 4 * chain_count
}

@(private)
joinTableSize :: proc(chain_count: int) -> int {
    size: int = 8
    for size < chain_count * 2 { size *= 2 }
    return size
}

@(private)
pointKey :: proc(p: Vec2) -> u64 {
    x: f32 = p.x + 0      // -0 and 0 are the same place
    y: f32 = p.y + 0
    h: u64 = (u64(transmute(u32)x) << 32 | u64(transmute(u32)y)) * 0x9E3779B97F4A7C15
    return h ~ (h >> 29)
}

// Joins the lines of neighbouring chunks into one chain per line or loop. Chunk lines end on the crossings of the border edges, which both chunks compute from the same two samples,
// so the last point of a line is bit for bit the first point of the one that continues it in the next chunk. `points` and `chains` are the outputs of the chunks put one after the
// other (a chain's `first` indexes `points`: add the chunk's offset). The joined chains go to `out_points` / `out_chains` (never more than the input has, joint points are written once);
// a set of lines that closes up (a loop that crosses chunks) becomes a closed chain; chains that were closed are copied. `scratch` is MarchingSquaresJoinScratch(len(chains)).
// Then simplify per joined chain if wanted: a loop that crosses chunks is one body for a collider.
MarchingSquaresJoin :: proc(points: []Vec2, chains: []Chain, out_points: []Vec2, out_chains: []Chain, scratch: []i32) -> (point_count: int, chain_count: int, ok: bool) {
    n: int = len(chains)
    table_size: int = joinTableSize(n)
    assert(len(scratch) >= table_size + 4 * n, "scratch is too small: MarchingSquaresJoinScratch")
    table: []i32 = scratch[:table_size]                      // start point -> chain + 1
    next: []i32 = scratch[table_size:table_size + n]          // the chain that continues this one, -1 none
    has_previous: []i32 = scratch[table_size + n:table_size + 2 * n]
    done: []i32 = scratch[table_size + 2 * n:table_size + 3 * n]
    for i in 0 ..< table_size { table[i] = 0 }
    mask: int = table_size - 1
    for c in 0 ..< n {
        next[c] = -1
        has_previous[c] = 0
        done[c] = 0
        if chains[c].closed || chains[c].count == 0 { continue }
        position: int = int(pointKey(points[chains[c].first])) & mask
        for table[position] != 0 { position = (position + 1) & mask }
        table[position] = i32(c + 1)
    }
    for c in 0 ..< n {
        if chains[c].closed || chains[c].count == 0 { continue }
        end: Vec2 = points[chains[c].first + chains[c].count - 1]
        position: int = int(pointKey(end)) & mask
        for table[position] != 0 {
            d: int = int(table[position]) - 1
            if points[chains[d].first] == end && has_previous[d] == 0 {
                next[c] = i32(d)
                has_previous[d] = 1
                break
            }
            position = (position + 1) & mask
        }
    }
    put :: proc(out_points: []Vec2, count: ^int, p: Vec2) {
        if count^ < len(out_points) { out_points[count^] = p }
        count^ += 1
    }
    emit :: proc(out_chains: []Chain, count: ^int, chain: Chain) {
        if count^ < len(out_chains) { out_chains[count^] = chain }
        count^ += 1
    }
    // lines: from every chain nothing leads into, along the continuations
    for c in 0 ..< n {
        if chains[c].closed || chains[c].count == 0 || has_previous[c] != 0 { continue }
        joined: Chain = {first = point_count}
        at: int = c
        for first := true; at >= 0; first = false {
            done[at] = 1
            from: int = 1 if !first else 0                 // the joint point is already written by the chain before
            for i in from ..< chains[at].count { put(out_points, &point_count, points[chains[at].first + i]) }
            joined.count = point_count - joined.first
            at = int(next[at])
        }
        emit(out_chains, &chain_count, joined)
    }
    // what is left of the open chains continues in a circle: a loop that crosses chunks (the last point equals the first one: left out)
    for c in 0 ..< n {
        if chains[c].closed || chains[c].count == 0 || done[c] != 0 { continue }
        joined: Chain = {first = point_count, closed = true}
        at: int = c
        for first := true; done[at] == 0; first = false {
            done[at] = 1
            from: int = 1 if !first else 0
            for i in from ..< chains[at].count { put(out_points, &point_count, points[chains[at].first + i]) }
            at = int(next[at])
            if at < 0 { break }
        }
        point_count -= 1
        joined.count = point_count - joined.first
        emit(out_chains, &chain_count, joined)
    }
    // loops that were closed already
    for c in 0 ..< n {
        if !chains[c].closed { continue }
        joined: Chain = {first = point_count, count = chains[c].count, closed = true}
        for i in 0 ..< chains[c].count { put(out_points, &point_count, points[chains[c].first + i]) }
        emit(out_chains, &chain_count, joined)
    }
    ok = point_count <= len(out_points) && chain_count <= len(out_chains)
    return
}

// The cells of one chunk. Neighbouring chunks share the samples on their border: the crossings there are identical, so the pieces join without a seam.
MarchingSquaresChunkCells :: proc(size: Vec2i, chunk_cells: int, chunk: Vec2i) -> Cells {
    return clampCells(size, {{chunk.x * chunk_cells, chunk.y * chunk_cells}, {(chunk.x + 1) * chunk_cells, (chunk.y + 1) * chunk_cells}})
}

// Marks the chunks that an edit of `region` changed (`dirty` holds one flag per chunk, x + y * chunks.x): a sample belongs to the four cells around it, so an edit at the
// border of a chunk marks the neighbour too. Returns how many chunks were newly marked.
MarchingSquaresMarkDirty :: proc(dirty: []bool, size: Vec2i, chunk_cells: int, region: Region) -> (marked: int) {
    if region.min.x > region.max.x || region.min.y > region.max.y { return }
    chunks: Vec2i = MarchingSquaresChunks(size, chunk_cells)
    assert(len(dirty) >= chunks.x * chunks.y)
    first: Vec2i = {max(region.min.x - 1, 0) / chunk_cells, max(region.min.y - 1, 0) / chunk_cells}
    last: Vec2i = {min(region.max.x, size.x - 2) / chunk_cells, min(region.max.y, size.y - 2) / chunk_cells}
    for y in first.y ..= last.y {
        for x in first.x ..= last.x {
            if !dirty[x + y * chunks.x] {
                dirty[x + y * chunks.x] = true
                marked += 1
            }
        }
    }
    return
}

// ---------------------------------------------------------------------------------------------------------------------- queries

// The field at any position (bilinear between the four samples around it, clamped at the border): `>= iso` is the same answer as the outline gives, to the accuracy of the
// interpolation. For a point that stands on terrain, a bullet, a mouse.
MarchingSquaresValue :: proc(field: []f32, size: Vec2i, point: Vec2) -> f32 {
    x: f32 = clamp(point.x, 0, f32(size.x - 1))
    y: f32 = clamp(point.y, 0, f32(size.y - 1))
    ix: int = min(int(x), size.x - 2)
    iy: int = min(int(y), size.y - 2)
    fx: f32 = x - f32(ix)
    fy: f32 = y - f32(iy)
    a, b, c, d := cellCorners(field, size, ix, iy)
    return (a * (1 - fx) + b * fx) * (1 - fy) + (d * (1 - fx) + c * fx) * fy
}

MarchingSquaresSolid :: proc(field: []f32, size: Vec2i, iso: f32, point: Vec2) -> bool {
    return MarchingSquaresValue(field, size, point) >= iso
}

// The direction out of the terrain at a point (the way the field falls, unit length; zero where it is flat): where a thing that sank into the ground is pushed, and
// which way a decal or a particle sprays.
MarchingSquaresNormal :: proc(field: []f32, size: Vec2i, point: Vec2) -> Vec2 {
    gradient: Vec2 = {
        MarchingSquaresValue(field, size, point + {0.5, 0}) - MarchingSquaresValue(field, size, point - {0.5, 0}),
        MarchingSquaresValue(field, size, point + {0, 0.5}) - MarchingSquaresValue(field, size, point - {0, 0.5}),
    }
    length: f32 = math.hypot(gradient.x, gradient.y)
    if length < 1e-6 { return {} }
    return -gradient / length
}

// ---------------------------------------------------------------------------------------------------------------------- colliders

// Scratch entries MarchingSquaresSimplify needs for a chain of `count` points.
MarchingSquaresSimplifyScratch :: proc(count: int) -> int {
    return 3 * count
}

// Douglas-Peucker: the points of a chain that are enough to stay within `tolerance` (sample units) of the full outline, written to `out` in the same order and the
// same direction. The ends of a line are always kept, and they are the crossings on the border of the chunk, so the lines of two neighbouring chunks still meet at
// the same point: a physics chain per chunk has no gap. A loop keeps its first point and the point farthest from it. A pixel sized tolerance (0.05 of a sample)
// removes most of the points of a smooth blob. `scratch` holds MarchingSquaresSimplifyScratch(chain.count) entries. ok is false when `out` is too small (count says
// how many points were needed).
MarchingSquaresSimplify :: proc(points: []Vec2, chain: Chain, tolerance: f32, out: []Vec2, scratch: []i32) -> (count: int, ok: bool) {
    n: int = chain.count
    assert(len(scratch) >= 3 * n, "scratch is too small: MarchingSquaresSimplifyScratch")
    keep: []i32 = scratch[:n]
    stack: []i32 = scratch[n:3 * n]
    for i in 0 ..< n {
        keep[i] = 0
    }
    at :: proc(points: []Vec2, chain: Chain, i: int) -> Vec2 {
        return points[chain.first + i % chain.count]
    }
    if n <= 2 || (chain.closed && n <= 3) {
        for i in 0 ..< n { keep[i] = 1 }
    } else if chain.closed {
        farthest: int = 1
        most: f32 = -1
        for i in 1 ..< n {
            d: Vec2 = at(points, chain, i) - at(points, chain, 0)
            if d.x * d.x + d.y * d.y > most {
                most = d.x * d.x + d.y * d.y
                farthest = i
            }
        }
        keep[0] = 1
        keep[farthest] = 1
        simplifyRun(points, chain, 0, farthest, tolerance, keep, stack)
        simplifyRun(points, chain, farthest, n, tolerance, keep, stack)
    } else {
        keep[0] = 1
        keep[n - 1] = 1
        simplifyRun(points, chain, 0, n - 1, tolerance, keep, stack)
    }
    for i in 0 ..< n {
        if keep[i] == 0 { continue }
        if count < len(out) {
            out[count] = points[chain.first + i]
        }
        count += 1
    }
    return count, count <= len(out)
}

// The points between `low` and `high` (indices of the chain, `high` may be n for the wrap of a loop) that are farther than the tolerance from the line between the
// two, found by splitting at the farthest one; the pending ranges are kept in `stack` (never more than n of them).
@(private)
simplifyRun :: proc(points: []Vec2, chain: Chain, low, high: int, tolerance: f32, keep: []i32, stack: []i32) {
    n: int = chain.count
    depth: int
    stack[0] = i32(low)
    stack[1] = i32(high)
    depth = 1
    for depth > 0 {
        depth -= 1
        first: int = int(stack[depth * 2])
        last: int = int(stack[depth * 2 + 1])
        if last - first < 2 { continue }
        a: Vec2 = points[chain.first + first % n]
        b: Vec2 = points[chain.first + last % n]
        split: int = -1
        worst: f32 = tolerance
        for i in first + 1 ..< last {
            distance: f32 = distanceToSegment(points[chain.first + i % n], a, b)
            if distance > worst {
                worst = distance
                split = i
            }
        }
        if split < 0 { continue }
        keep[split % n] = 1
        stack[depth * 2] = i32(first)
        stack[depth * 2 + 1] = i32(split)
        stack[depth * 2 + 2] = i32(split)
        stack[depth * 2 + 3] = i32(last)
        depth += 2
    }
}

@(private)
distanceToSegment :: proc(p, a, b: Vec2) -> f32 {
    axis: Vec2 = b - a
    length_squared: f32 = axis.x * axis.x + axis.y * axis.y
    t: f32 = 0
    if length_squared > 0 {
        t = clamp(((p.x - a.x) * axis.x + (p.y - a.y) * axis.y) / length_squared, 0, 1)
    }
    nearest: Vec2 = a + axis * t
    return math.hypot(p.x - nearest.x, p.y - nearest.y)
}
