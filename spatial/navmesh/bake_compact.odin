package navmesh

import "core:mem"

// The compact heightfield (Recast's rcCompactHeightfield): only the walkable spans, each with the connections to its four neighbours, which is what the
// erosion, the region building and the contour tracing walk.

CompactCell :: struct {
    index: u32, // the first span of the column in CompactHeightfield.spans
    count: u32,
}

CompactSpan :: struct {
    y:   u16, // the floor, in voxels
    reg: u16, // the region it belongs to, set by the region step
    con: u32, // six bits for each of the four directions: the layer of the neighbour, NOT_CONNECTED when there is none
    h:   u8,  // the free height above, in voxels
}

CompactHeightfield :: struct {
    width, height:  int,
    span_count:     int,
    walkable_height, walkable_climb: int,
    border_size:    int,
    max_distance:   int,
    max_regions:    int,
    bmin, bmax:     vec3,
    cs, ch:         f32,
    cells:          []CompactCell,
    spans:          []CompactSpan,
    dist:           []u16,
    areas:          []u8,
}

getCon :: proc(span: CompactSpan, dir: int) -> u32 {
    return (span.con >> u32(dir * 6)) & 0x3f
}

setCon :: proc(span: ^CompactSpan, dir: int, layer: u32) {
    shift: u32 = u32(dir * 6)
    span.con = (span.con & ~(u32(0x3f) << shift)) | ((layer & 0x3f) << shift)
}

// The span a connection leads to
neighbourSpan :: proc(chf: ^CompactHeightfield, x, z, dir: int, span: CompactSpan) -> int {
    return int(chf.cells[x + dirX(dir) + (z + dirZ(dir)) * chf.width].index) + int(getCon(span, dir))
}

// Walkable spans only; connected where the opening between two neighbours is as high as the agent and the step is within the climb (rcBuildCompactHeightfield)
compactHeightfieldBuild :: proc(chf: ^CompactHeightfield, hf: ^Heightfield, walkable_height, walkable_climb: int, allocator: mem.Allocator) -> BakeError {
    failed: bool = false
    count: int = 0
    for column in 0 ..< hf.width * hf.height {
        for index: i32 = hf.columns[column]; index >= 0; index = hf.spans[index].next {
            if hf.spans[index].area != AREA_NULL {
                count += 1
            }
        }
    }
    chf^ = CompactHeightfield{
        width = hf.width, height = hf.height, span_count = count, walkable_height = walkable_height, walkable_climb = walkable_climb,
        bmin = hf.bmin, bmax = hf.bmax, cs = hf.cs, ch = hf.ch,
    }
    chf.bmax.y += f32(walkable_height) * hf.ch
    chf.cells = scratchMake(CompactCell, hf.width * hf.height, allocator, &failed)
    chf.spans = scratchMake(CompactSpan, count, allocator, &failed)
    chf.areas = scratchMake(u8, count, allocator, &failed)
    if failed {
        return .OUT_OF_MEMORY
    }
    current: u32 = 0
    for column in 0 ..< hf.width * hf.height {
        cell: ^CompactCell = &chf.cells[column]
        cell.index = current
        for index: i32 = hf.columns[column]; index >= 0; index = hf.spans[index].next {
            span: Span = hf.spans[index]
            if span.area == AREA_NULL {
                continue
            }
            bottom: int = int(span.smax)
            top: int = span.next >= 0 ? int(hf.spans[span.next].smin) : MAX_HEIGHT
            chf.spans[current].y = u16(clamp(bottom, 0, 0xffff))
            chf.spans[current].h = u8(clamp(top - bottom, 0, 0xff))
            chf.areas[current] = span.area
            current += 1
            cell.count += 1
        }
    }
    for z in 0 ..< chf.height {
        for x in 0 ..< chf.width {
            cell: CompactCell = chf.cells[x + z * chf.width]
            for i in int(cell.index) ..< int(cell.index + cell.count) {
                span: ^CompactSpan = &chf.spans[i]
                for dir in 0 ..< 4 {
                    setCon(span, dir, NOT_CONNECTED)
                    nx: int = x + dirX(dir)
                    nz: int = z + dirZ(dir)
                    if nx < 0 || nz < 0 || nx >= chf.width || nz >= chf.height {
                        continue
                    }
                    neighbour_cell: CompactCell = chf.cells[nx + nz * chf.width]
                    for k in int(neighbour_cell.index) ..< int(neighbour_cell.index + neighbour_cell.count) {
                        other: CompactSpan = chf.spans[k]
                        bottom: int = max(int(span.y), int(other.y))
                        top: int = min(int(span.y) + int(span.h), int(other.y) + int(other.h))
                        if top - bottom >= walkable_height && abs(int(other.y) - int(span.y)) <= walkable_climb {
                            layer: int = k - int(neighbour_cell.index)
                            if layer > int(NOT_CONNECTED) - 1 {
                                continue
                            }
                            setCon(span, dir, u32(layer))
                            break
                        }
                    }
                }
            }
        }
    }
    return .NONE
}

// One sweep of the two pass chamfer distance (2 for a side, 3 for a diagonal): the neighbour in direction `a`, and the neighbour of that one in direction `b`
chamferSweep :: proc(chf: ^CompactHeightfield, dist: []u8, forward: bool) {
    pairs: [2][2]int = forward ? [2][2]int{{0, 3}, {3, 2}} : [2][2]int{{2, 1}, {1, 0}}
    for step in 0 ..< chf.width * chf.height {
        cell_index: int = forward ? step : chf.width * chf.height - 1 - step
        x: int = cell_index % chf.width
        z: int = cell_index / chf.width
        cell: CompactCell = chf.cells[cell_index]
        for i in int(cell.index) ..< int(cell.index + cell.count) {
            span: CompactSpan = chf.spans[i]
            for pair in pairs {
                if getCon(span, pair[0]) == NOT_CONNECTED {
                    continue
                }
                ax: int = x + dirX(pair[0])
                az: int = z + dirZ(pair[0])
                a: int = neighbourSpan(chf, x, z, pair[0], span)
                dist[i] = min(dist[i], u8(min(int(dist[a]) + 2, 255)))
                a_span: CompactSpan = chf.spans[a]
                if getCon(a_span, pair[1]) != NOT_CONNECTED {
                    b: int = neighbourSpan(chf, ax, az, pair[1], a_span)
                    dist[i] = min(dist[i], u8(min(int(dist[b]) + 3, 255)))
                }
            }
        }
    }
}

// Spans closer than `radius` voxels to a border or to an unwalkable span stop being walkable: the agent's radius (rcErodeWalkableArea)
compactErode :: proc(chf: ^CompactHeightfield, radius: int, allocator: mem.Allocator) -> BakeError {
    failed: bool = false
    dist: []u8 = scratchMake(u8, chf.span_count, allocator, &failed)
    if failed {
        return .OUT_OF_MEMORY
    }
    for i in 0 ..< len(dist) {
        dist[i] = 255
    }
    for z in 0 ..< chf.height {
        for x in 0 ..< chf.width {
            cell: CompactCell = chf.cells[x + z * chf.width]
            for i in int(cell.index) ..< int(cell.index + cell.count) {
                if chf.areas[i] == AREA_NULL {
                    dist[i] = 0
                    continue
                }
                span: CompactSpan = chf.spans[i]
                neighbours: int = 0
                for dir in 0 ..< 4 {
                    if getCon(span, dir) == NOT_CONNECTED {
                        break
                    }
                    if chf.areas[neighbourSpan(chf, x, z, dir, span)] == AREA_NULL {
                        break
                    }
                    neighbours += 1
                }
                if neighbours != 4 {
                    dist[i] = 0
                }
            }
        }
    }
    chamferSweep(chf, dist, true)
    chamferSweep(chf, dist, false)
    for i in 0 ..< chf.span_count {
        if int(dist[i]) < radius * 2 {
            chf.areas[i] = AREA_NULL
        }
    }
    return .NONE
}

pointInPolygonXZ :: proc(polygon: []vec3, x, z: f32) -> bool {
    inside: bool = false
    j: int = len(polygon) - 1
    for i in 0 ..< len(polygon) {
        vi: vec3 = polygon[i]
        vj: vec3 = polygon[j]
        if (vi.z > z) != (vj.z > z) && x < (vj.x - vi.x) * (z - vi.z) / (vj.z - vi.z) + vi.x {
            inside = !inside
        }
        j = i
    }
    return inside
}

// Give every walkable span whose cell centre lies inside the outline (outside it with `invert`) (seen from above) and between the two heights the area id: how Godot's baker
// carves projected obstructions (AREA_NULL) and what a game uses for water or road areas (rcMarkConvexPolyArea)
compactMarkPolygon :: proc(chf: ^CompactHeightfield, outline: []vec3, min_y, max_y: f32, area: u8, invert: bool = false) {
    lo: vec3 = outline[0]
    hi: vec3 = outline[0]
    for p in outline {
        lo = {min(lo.x, p.x), 0, min(lo.z, p.z)}
        hi = {max(hi.x, p.x), 0, max(hi.z, p.z)}
    }
    if invert {
        // everything round the outline counts: the box is the whole grid
        lo = {chf.bmin.x - 1, 0, chf.bmin.z - 1}
        hi = {chf.bmin.x + f32(chf.width + 1) * chf.cs, 0, chf.bmin.z + f32(chf.height + 1) * chf.cs}
    }
    min_x: int = int((lo.x - chf.bmin.x) / chf.cs)
    max_x: int = int((hi.x - chf.bmin.x) / chf.cs)
    min_z: int = int((lo.z - chf.bmin.z) / chf.cs)
    max_z: int = int((hi.z - chf.bmin.z) / chf.cs)
    min_v: int = int((min_y - chf.bmin.y) / chf.ch)
    max_v: int = int((max_y - chf.bmin.y) / chf.ch)
    if max_x < 0 || min_x >= chf.width || max_z < 0 || min_z >= chf.height {
        return
    }
    min_x = max(min_x, 0)
    max_x = min(max_x, chf.width - 1)
    min_z = max(min_z, 0)
    max_z = min(max_z, chf.height - 1)
    for z in min_z ..= max_z {
        for x in min_x ..= max_x {
            cell: CompactCell = chf.cells[x + z * chf.width]
            for i in int(cell.index) ..< int(cell.index + cell.count) {
                if chf.areas[i] == AREA_NULL || int(chf.spans[i].y) < min_v || int(chf.spans[i].y) > max_v {
                    continue
                }
                px: f32 = chf.bmin.x + (f32(x) + 0.5) * chf.cs
                pz: f32 = chf.bmin.z + (f32(z) + 0.5) * chf.cs
                if pointInPolygonXZ(outline, px, pz) != invert {
                    chf.areas[i] = area
                }
            }
        }
    }
}
