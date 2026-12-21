package isosurface3d

// Editable 3D terrain, the 3D counterpart of `marching_squares`: the surface of a scalar field on a 3D grid as triangles, a brush that builds and digs, chunks that are
// made again when an edit touched them, and point queries. The field is a slice of the caller with one sample per grid point (index x + y * W + z * W * H); a sample is
// inside (solid) when it is >= iso. Every output goes into a slice of the caller and nothing is allocated; a buffer that is too small makes the call return ok = false with
// the count it needed.
//
// The mesher is surface nets, not marching cubes: one vertex in every cell the surface passes through (the average of where it crosses the cell's edges), and one quad
// for every grid edge that has an inside and an outside end, joining the vertices of the four cells around the edge. It gives the surface of marching cubes (smooth,
// caves, overhangs, tunnels) without the 256 case table and its ambiguous cases: the mesh is closed wherever the field is, a vertex depends only on the eight samples of
// its cell, so neighbouring chunks that share samples meet exactly. About half the triangles of marching cubes; sharp corners are rounded.
//
//   field: [W * H * D]f32
//   triangles: [IsoSurfaceTrianglesMax(...)]Triangle           // geometry3d triangles: front faces point out of the solid (counter clockwise seen from outside)
//   count, ok := IsoSurface(field[:], {W, H, D}, 0.5, triangles[:])
//
// Positions are in sample units (the sample at x, y, z is at x, y, z): scale and offset them into your world. The surface is open where it reaches the border of the
// field (give the field an empty border, or accept the cut). The output plugs into `mesh3d`, `bsp3d` (collision against the triangles) and `octree`.
//
// A second mesher, marching tetrahedra (vertices on the grid edges, sharper corners, more triangles), is in isosurface3d_tetra.odin.
// Moving a sphere through the terrain (sweep and slide) is in isosurface3d_sweep.odin.
//
// Limits: one level per call; `IsoSurface` triangles are loose (`IsoSurfaceMesh` in isosurface3d_mesh.odin gives an indexed mesh with smooth normals); no level of detail;
// the surface is cut at the field's border; sharp features (a box's edge) are rounded to about one cell.

import "core:math"
import geo "../geometry3d"

Vec3 :: [3]f32
Vec3i :: [3]int
Triangle :: geo.Triangle

// A range of grid edges, by the coordinates of the lower sample of the edge (`min` is in, `max` is out): a chunk owns the edges whose lower sample is in its range, so a
// surface piece is made by exactly one chunk.
Edges :: struct {
    min: Vec3i,
    max: Vec3i,
}

// A range of samples, `max` is in. Empty when min > max (an edit that touched nothing).
Region :: struct {
    min: Vec3i,
    max: Vec3i,
}

@(private)
sampleIndex :: proc(size: Vec3i, x, y, z: int) -> int {
    return x + y * size.x + z * size.x * size.y
}

@(private)
wholeField :: proc(size: Vec3i) -> Edges {
    return {{0, 0, 0}, size}
}

// The corner offsets of a cell: bit 0 is x, bit 1 y, bit 2 z.
@(private)
CORNERS: [8]Vec3i = {{0, 0, 0}, {1, 0, 0}, {0, 1, 0}, {1, 1, 0}, {0, 0, 1}, {1, 0, 1}, {0, 1, 1}, {1, 1, 1}}
@(private)
CELL_EDGES: [12][2]int = {{0, 1}, {2, 3}, {4, 5}, {6, 7}, {0, 2}, {1, 3}, {4, 6}, {5, 7}, {0, 4}, {1, 5}, {2, 6}, {3, 7}}

// The vertex of the cell whose lowest corner is (x, y, z): the average of the places where the surface crosses the cell's 12 edges. Only called for cells that have both
// inside and outside corners.
@(private)
cellVertex :: proc(field: []f32, size: Vec3i, iso: f32, x, y, z: int) -> Vec3 {
    values: [8]f32
    for i in 0 ..< 8 {
        values[i] = field[sampleIndex(size, x + CORNERS[i].x, y + CORNERS[i].y, z + CORNERS[i].z)]
    }
    sum: Vec3
    count: f32
    for pair in CELL_EDGES {
        a: f32 = values[pair[0]]
        b: f32 = values[pair[1]]
        if (a >= iso) == (b >= iso) { continue }
        t: f32 = (iso - a) / (b - a)
        from: Vec3 = {f32(CORNERS[pair[0]].x), f32(CORNERS[pair[0]].y), f32(CORNERS[pair[0]].z)}
        to: Vec3 = {f32(CORNERS[pair[1]].x), f32(CORNERS[pair[1]].y), f32(CORNERS[pair[1]].z)}
        sum += from + (to - from) * t
        count += 1
    }
    base: Vec3 = {f32(x), f32(y), f32(z)}
    if count == 0 { return base + 0.5 }
    return base + sum / count
}

// The most triangles an edge range can give: three edges per sample, a quad (two triangles) each.
IsoSurfaceTrianglesMax :: proc(edges: Edges) -> int {
    return 6 * max(edges.max.x - edges.min.x, 0) * max(edges.max.y - edges.min.y, 0) * max(edges.max.z - edges.min.z, 0)
}

// The surface of the whole field. ok is false when `out` was too small: count then says how many triangles the field has, and `out` holds the first len(out) of them.
IsoSurface :: proc(field: []f32, size: Vec3i, iso: f32, out: []Triangle) -> (count: int, ok: bool) {
    return IsoSurfaceIn(field, size, iso, wholeField(size), out)
}

// The surface pieces of the edges in a range (a chunk). The pieces of all the chunks of a field are exactly the surface of the field.
IsoSurfaceIn :: proc(field: []f32, size: Vec3i, iso: f32, edges: Edges, out: []Triangle) -> (count: int, ok: bool) {
    assert(size.x >= 3 && size.y >= 3 && size.z >= 3, "a field needs at least 3 samples a side")
    assert(len(field) >= size.x * size.y * size.z)
    range: Edges = {
        {clamp(edges.min.x, 0, size.x), clamp(edges.min.y, 0, size.y), clamp(edges.min.z, 0, size.z)},
        {clamp(edges.max.x, 0, size.x), clamp(edges.max.y, 0, size.y), clamp(edges.max.z, 0, size.z)},
    }
    for z in range.min.z ..< range.max.z {
        for y in range.min.y ..< range.max.y {
            for x in range.min.x ..< range.max.x {
                here: Vec3i = {x, y, z}
                inside_here: bool = field[sampleIndex(size, x, y, z)] >= iso
                for axis in 0 ..< 3 {
                    // the four cells around the edge must exist: along the axis the edge needs its upper sample, across it one cell on each side
                    b: int = (axis + 1) % 3
                    c: int = (axis + 2) % 3
                    if here[axis] > size[axis] - 2 { continue }
                    if here[b] < 1 || here[b] > size[b] - 2 || here[c] < 1 || here[c] > size[c] - 2 { continue }
                    other: Vec3i = here
                    other[axis] += 1
                    inside_other: bool = field[sampleIndex(size, other.x, other.y, other.z)] >= iso
                    if inside_here == inside_other { continue }
                    // the cells in order around the axis (b towards c is counter clockwise seen from +axis), turned round when the solid is on the upper side
                    offsets: [4][2]int = {{-1, -1}, {0, -1}, {0, 0}, {-1, 0}}
                    quad: [4]Vec3
                    for i in 0 ..< 4 {
                        j: int = i if inside_here else 3 - i
                        cell: Vec3i = here
                        cell[b] += offsets[j][0]
                        cell[c] += offsets[j][1]
                        quad[i] = cellVertex(field, size, iso, cell.x, cell.y, cell.z)
                    }
                    // the shorter diagonal makes the better triangles
                    first: Triangle
                    second: Triangle
                    if distanceSquared(quad[0], quad[2]) <= distanceSquared(quad[1], quad[3]) {
                        first = {quad[0], quad[1], quad[2]}
                        second = {quad[0], quad[2], quad[3]}
                    } else {
                        first = {quad[1], quad[2], quad[3]}
                        second = {quad[1], quad[3], quad[0]}
                    }
                    if count < len(out) { out[count] = first }
                    if count + 1 < len(out) { out[count + 1] = second }
                    count += 2
                }
            }
        }
    }
    return count, count <= len(out)
}

@(private)
distanceSquared :: proc(a, b: Vec3) -> f32 {
    d: Vec3 = a - b
    return d.x * d.x + d.y * d.y + d.z * d.z
}

// ---------------------------------------------------------------------------------------------------------------------- chunks

// How many chunks of `chunk_cells` cells a side cover the field (the last ones may be smaller).
IsoSurfaceChunks :: proc(size: Vec3i, chunk_cells: int) -> Vec3i {
    return {(size.x - 1 + chunk_cells - 1) / chunk_cells, (size.y - 1 + chunk_cells - 1) / chunk_cells, (size.z - 1 + chunk_cells - 1) / chunk_cells}
}

// The chunk that holds a point (a ray's hit point, a character's position), kept inside the chunk grid. A point on the border of two chunks belongs to the upper one.
IsoSurfaceChunkOf :: proc(size: Vec3i, chunk_cells: int, point: Vec3) -> Vec3i {
    chunks: Vec3i = IsoSurfaceChunks(size, chunk_cells)
    result: Vec3i
    for axis in 0 ..< 3 {
        result[axis] = clamp(int(math.floor(point[axis])) / chunk_cells if point[axis] >= 0 else 0, 0, chunks[axis] - 1)
    }
    return result
}

// The edges one chunk owns (the last chunk of an axis reaches to the border of the field).
IsoSurfaceChunkEdges :: proc(size: Vec3i, chunk_cells: int, chunk: Vec3i) -> Edges {
    chunks: Vec3i = IsoSurfaceChunks(size, chunk_cells)
    edges: Edges
    for axis in 0 ..< 3 {
        edges.min[axis] = chunk[axis] * chunk_cells
        edges.max[axis] = size[axis] if chunk[axis] == chunks[axis] - 1 else (chunk[axis] + 1) * chunk_cells
    }
    return edges
}

// Marks the chunks that an edit of `region` changed (`dirty`: one flag per chunk, x + y * chunks.x + z * chunks.x * chunks.y). A changed sample moves the vertices of the
// eight cells around it, and so the quads of every edge within one cell of it: the chunks of those edges are marked, so an edit near a chunk border marks the neighbours.
// Returns how many chunks were newly marked.
IsoSurfaceMarkDirty :: proc(dirty: []bool, size: Vec3i, chunk_cells: int, region: Region) -> (marked: int) {
    for axis in 0 ..< 3 {
        if region.min[axis] > region.max[axis] { return }
    }
    chunks: Vec3i = IsoSurfaceChunks(size, chunk_cells)
    assert(len(dirty) >= chunks.x * chunks.y * chunks.z)
    first, last: Vec3i
    for axis in 0 ..< 3 {
        first[axis] = clamp((region.min[axis] - 1) / chunk_cells, 0, chunks[axis] - 1) if region.min[axis] > 0 else 0
        last[axis] = clamp((region.max[axis] + 1) / chunk_cells, 0, chunks[axis] - 1)
    }
    for z in first.z ..= last.z {
        for y in first.y ..= last.y {
            for x in first.x ..= last.x {
                index: int = x + y * chunks.x + z * chunks.x * chunks.y
                if !dirty[index] {
                    dirty[index] = true
                    marked += 1
                }
            }
        }
    }
    return
}

// ---------------------------------------------------------------------------------------------------------------------- editing

// A soft ball, or a stroke (a capsule from `from` to `to`, sample units): every sample within `radius` of the stroke moves by `strength` times the falloff, kept between
// `low` and `high`. A positive strength builds, a negative one digs. Inside `hardness` * radius (0 .. 1) the push is full, beyond it fades to nothing (smoothstep), so the
// edge of a dug hole follows the brush smoothly. For a mouse give the hit point of the last frame as `from` and of this frame as `to`.
Brush :: struct {
    from: Vec3,
    to: Vec3,
    radius: f32,
    strength: f32,
    hardness: f32,
    low: f32,
    high: f32,
}

// Applies the brush (and with `materials`, one id per sample like the field, building sets the material of the samples it raised: digging leaves what is below) and returns the samples it touched (to give to IsoSurfaceMarkDirty). Empty when the stroke is outside of the field.
IsoSurfaceBrush :: proc(field: []f32, size: Vec3i, brush: Brush, materials: []u8 = nil, material: u8 = 0) -> Region {
    assert(len(field) >= size.x * size.y * size.z)
    assert(brush.radius > 0)
    region: Region
    for axis in 0 ..< 3 {
        region.min[axis] = max(int(math.floor(min(brush.from[axis], brush.to[axis]) - brush.radius)), 0)
        region.max[axis] = min(int(math.ceil(max(brush.from[axis], brush.to[axis]) + brush.radius)), size[axis] - 1)
        if region.min[axis] > region.max[axis] { return {{0, 0, 0}, {-1, -1, -1}} }
    }
    hardness: f32 = clamp(brush.hardness, 0, 0.999)
    axis_vector: Vec3 = brush.to - brush.from
    length_squared: f32 = axis_vector.x * axis_vector.x + axis_vector.y * axis_vector.y + axis_vector.z * axis_vector.z
    for z in region.min.z ..= region.max.z {
        for y in region.min.y ..= region.max.y {
            for x in region.min.x ..= region.max.x {
                point: Vec3 = {f32(x), f32(y), f32(z)}
                along: f32
                if length_squared > 0 {
                    d: Vec3 = point - brush.from
                    along = clamp((d.x * axis_vector.x + d.y * axis_vector.y + d.z * axis_vector.z) / length_squared, 0, 1)
                }
                nearest: Vec3 = brush.from + axis_vector * along
                distance: f32 = math.sqrt(distanceSquared(point, nearest))
                if distance >= brush.radius { continue }
                t: f32 = distance / brush.radius
                falloff: f32 = 1
                if t > hardness {
                    falloff = (1 - t) / (1 - hardness)
                    falloff = falloff * falloff * (3 - 2 * falloff)
                }
                index: int = sampleIndex(size, x, y, z)
                field[index] = clamp(field[index] + brush.strength * falloff, brush.low, brush.high)
                if materials != nil && brush.strength > 0 && falloff > 0 { materials[index] = material }
            }
        }
    }
    return region
}

// ---------------------------------------------------------------------------------------------------------------------- queries

// The field at any position (trilinear between the eight samples around it, clamped at the border): `>= iso` tells inside from outside to the accuracy of the
// interpolation.
IsoSurfaceValue :: proc(field: []f32, size: Vec3i, point: Vec3) -> f32 {
    p: Vec3
    cell: Vec3i
    fraction: Vec3
    for axis in 0 ..< 3 {
        p[axis] = clamp(point[axis], 0, f32(size[axis] - 1))
        cell[axis] = min(int(p[axis]), size[axis] - 2)
        fraction[axis] = p[axis] - f32(cell[axis])
    }
    sample :: proc(field: []f32, size: Vec3i, cell: Vec3i, dx, dy, dz: int) -> f32 {
        return field[sampleIndex(size, cell.x + dx, cell.y + dy, cell.z + dz)]
    }
    x00: f32 = sample(field, size, cell, 0, 0, 0) * (1 - fraction.x) + sample(field, size, cell, 1, 0, 0) * fraction.x
    x10: f32 = sample(field, size, cell, 0, 1, 0) * (1 - fraction.x) + sample(field, size, cell, 1, 1, 0) * fraction.x
    x01: f32 = sample(field, size, cell, 0, 0, 1) * (1 - fraction.x) + sample(field, size, cell, 1, 0, 1) * fraction.x
    x11: f32 = sample(field, size, cell, 0, 1, 1) * (1 - fraction.x) + sample(field, size, cell, 1, 1, 1) * fraction.x
    y0: f32 = x00 * (1 - fraction.y) + x10 * fraction.y
    y1: f32 = x01 * (1 - fraction.y) + x11 * fraction.y
    return y0 * (1 - fraction.z) + y1 * fraction.z
}

IsoSurfaceSolid :: proc(field: []f32, size: Vec3i, iso: f32, point: Vec3) -> bool {
    return IsoSurfaceValue(field, size, point) >= iso
}

// The direction out of the solid at a point (the way the field falls, unit length; zero where it is flat): the smooth normal of a vertex of the mesh, where a thing that
// sank in is pushed, which way a decal faces.
IsoSurfaceNormal :: proc(field: []f32, size: Vec3i, point: Vec3) -> Vec3 {
    gradient: Vec3
    for axis in 0 ..< 3 {
        step: Vec3
        step[axis] = 0.5
        gradient[axis] = IsoSurfaceValue(field, size, point + step) - IsoSurfaceValue(field, size, point - step)
    }
    length: f32 = math.sqrt(gradient.x * gradient.x + gradient.y * gradient.y + gradient.z * gradient.z)
    if length < 1e-6 { return {} }
    return -gradient / length
}

Hit :: struct {
    hit: bool,
    distance: f32,          // along the ray (the direction is made unit length): sample units
    point: Vec3,
    normal: Vec3,           // out of the solid
}

// The first place where the ray enters the solid: it steps a quarter of a cell at a time and then halves the last step eight times, so a feature thinner than a quarter
// of a cell can be stepped over. A ray that starts inside hits at 0.
IsoSurfaceRay :: proc(field: []f32, size: Vec3i, iso: f32, origin, direction: Vec3, max_distance: f32) -> Hit {
    length: f32 = math.sqrt(direction.x * direction.x + direction.y * direction.y + direction.z * direction.z)
    assert(length > 0, "a ray needs a direction")
    dir: Vec3 = direction / length
    if IsoSurfaceSolid(field, size, iso, origin) {
        return {hit = true, distance = 0, point = origin, normal = IsoSurfaceNormal(field, size, origin)}
    }
    STEP :: f32(0.25)
    previous: f32 = 0
    for travelled: f32 = STEP; previous < max_distance; travelled += STEP {
        distance: f32 = min(travelled, max_distance)
        if IsoSurfaceSolid(field, size, iso, origin + dir * distance) {
            low: f32 = previous
            high: f32 = distance
            for _ in 0 ..< 8 {
                middle: f32 = (low + high) * 0.5
                if IsoSurfaceSolid(field, size, iso, origin + dir * middle) { high = middle } else { low = middle }
            }
            point: Vec3 = origin + dir * high
            return {hit = true, distance = high, point = point, normal = IsoSurfaceNormal(field, size, point)}
        }
        previous = distance
        if distance >= max_distance { break }
    }
    return {}
}
