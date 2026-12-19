package navmesh

import "core:math"
import "core:mem"
import geo "../geometry3d"

// The first half of the bake: triangles to a voxel heightfield (Recast's rcHeightfield, rcRasterizeTriangles, the span filters, rcBuildCompactHeightfield and
// the erosion), the same steps Godot's `NavMeshGenerator3D` calls. Spans are a pool with indices instead of pointers; the pool and every other work array come
// from the scratch allocator of the bake, which the caller gives (an arena over a buffer they own) and which says when it is full.

AREA_NULL :: u8(0)
AREA_WALKABLE :: u8(63)
// The underside of a solid (a triangle facing down). It only lives in the heightfield while rasterizing: where it meets a walkable span from below (the ground a
// box stands on) it vetoes it, because the box fills the space above that ground; `heightfieldClearCeilings` turns what is left into AREA_NULL.
AREA_CEILING :: u8(1)

NOT_CONNECTED :: u32(0x3f)
SPAN_MAX_HEIGHT :: 0x1fff
MAX_HEIGHT :: 0xffff

Span :: struct {
    smin, smax: u16, // the voxel range the solid fills in the column
    area:       u8,
    next:       i32, // the next higher span of the column, -1 at the end
}

Heightfield :: struct {
    width, height: int,
    bmin, bmax:    vec3,
    cs, ch:        f32,
    columns:       []i32, // the lowest span of each column, -1 when empty
    spans:         []Span,
    span_count:    int,
    free_head:     i32,
}

// What a bake step can fail with
BakeError :: enum {
    NONE,
    NO_GEOMETRY,   // no triangle, or nothing inside the baking box
    GRID_TOO_BIG,  // the box divided by the cell size is more cells than `max_cells`: bake tiles or use a larger cell
    OUT_OF_MEMORY, // the scratch allocator is full: give it more bytes
    OUT_OF_SPANS,  // the span pool is full: raise `max_spans`
    MESH_FULL,     // the NavMesh arrays are too small for the result
    BAD_CONFIG,
    SOURCE_FULL,   // the source had more triangles than the caller's buffer: bake a smaller box
    CANCELLED,     // a tile bake was stopped by its `cancel` flag (`AsyncBakeAbort`): the map is half done
}

DIR_X: [4]int = {-1, 0, 1, 0}
DIR_Z: [4]int = {0, 1, 0, -1}

dirX :: proc(dir: int) -> int {
    return DIR_X[dir & 3]
}

dirZ :: proc(dir: int) -> int {
    return DIR_Z[dir & 3]
}

// A scratch allocation that remembers it failed, so a step checks once at the end
scratchMake :: proc($T: typeid, count: int, allocator: mem.Allocator, failed: ^bool) -> []T {
    if failed^ {
        return nil
    }
    result, err := make([]T, count, allocator)
    if err != nil {
        failed^ = true
        return nil
    }
    return result
}

heightfieldInit :: proc(hf: ^Heightfield, width, height: int, bmin, bmax: vec3, cs, ch: f32, max_spans: int, allocator: mem.Allocator) -> bool {
    failed: bool = false
    hf^ = Heightfield{width = width, height = height, bmin = bmin, bmax = bmax, cs = cs, ch = ch, free_head = -1}
    hf.columns = scratchMake(i32, width * height, allocator, &failed)
    hf.spans = scratchMake(Span, max_spans, allocator, &failed)
    for i in 0 ..< len(hf.columns) {
        hf.columns[i] = -1
    }
    return !failed
}

allocSpan :: proc(hf: ^Heightfield) -> i32 {
    if hf.free_head >= 0 {
        index: i32 = hf.free_head
        hf.free_head = hf.spans[index].next
        return index
    }
    if hf.span_count >= len(hf.spans) {
        return -1
    }
    hf.span_count += 1
    return i32(hf.span_count - 1)
}

freeSpan :: proc(hf: ^Heightfield, index: i32) {
    hf.spans[index].next = hf.free_head
    hf.free_head = index
}

// The area of two merged spans: the larger id (walkable beats the walls round it), except that a ceiling at or above a walkable span's top shuts it. A walkable top
// above the ceiling is the upper face of a thin slab (a bridge) and stays.
mergeAreas :: proc(a: u8, a_top: u16, b: u8, b_top: u16) -> (area: u8, top: u16) {
    if a == AREA_CEILING && b == AREA_WALKABLE {
        if a_top >= b_top {
            return AREA_CEILING, a_top
        }
        return AREA_WALKABLE, b_top
    }
    if b == AREA_CEILING && a == AREA_WALKABLE {
        if b_top >= a_top {
            return AREA_CEILING, b_top
        }
        return AREA_WALKABLE, a_top
    }
    if a >= b {
        return a, a_top
    }
    return b, b_top
}

// Spans still marked as the underside of a solid are not walkable
heightfieldClearCeilings :: proc(hf: ^Heightfield) {
    for i in 0 ..< len(hf.columns) {
        for s: i32 = hf.columns[i]; s >= 0; s = hf.spans[s].next {
            if hf.spans[s].area == AREA_CEILING {
                hf.spans[s].area = AREA_NULL
            }
        }
    }
}

// Recast's addSpan: the new span swallows every span of the column it touches; where their tops are within `merge_threshold` the larger area id wins
heightfieldAddSpan :: proc(hf: ^Heightfield, x, z: int, smin, smax: u16, area: u8, merge_threshold: int) -> bool {
    new_index: i32 = allocSpan(hf)
    if new_index < 0 {
        return false
    }
    fresh: ^Span = &hf.spans[new_index]
    fresh^ = Span{smin = smin, smax = smax, area = area, next = -1}
    column: int = x + z * hf.width
    previous: i32 = -1
    current: i32 = hf.columns[column]
    area_top: u16 = smax // the top of the span whose area `fresh` has now
    for current >= 0 {
        span: ^Span = &hf.spans[current]
        if span.smin > fresh.smax {
            break
        }
        if span.smax < fresh.smin {
            previous = current
            current = span.next
            continue
        }
        if span.smin < fresh.smin {
            fresh.smin = span.smin
        }
        if span.smax > fresh.smax {
            fresh.smax = span.smax
        }
        if abs(int(fresh.smax) - int(span.smax)) <= merge_threshold {
            fresh.area, area_top = mergeAreas(fresh.area, area_top, span.area, span.smax)
        }
        next: i32 = span.next
        freeSpan(hf, current)
        if previous >= 0 {
            hf.spans[previous].next = next
        } else {
            hf.columns[column] = next
        }
        current = next
    }
    if previous >= 0 {
        fresh.next = hf.spans[previous].next
        hf.spans[previous].next = new_index
    } else {
        fresh.next = hf.columns[column]
        hf.columns[column] = new_index
    }
    return true
}

// Cut a convex polygon (at most 12 corners) by the plane axis = offset into the part on the small side and the part beyond
dividePoly :: proc(input: []vec3, count: int, out1, out2: []vec3, offset: f32, axis: int) -> (n1, n2: int) {
    delta: [12]f32
    for i in 0 ..< count {
        delta[i] = offset - input[i][axis]
    }
    b: int = count - 1
    for a in 0 ..< count {
        same: bool = (delta[a] >= 0) == (delta[b] >= 0)
        if !same {
            s: f32 = delta[b] / (delta[b] - delta[a])
            out1[n1] = input[b] + (input[a] - input[b]) * s
            out2[n2] = out1[n1]
            n1 += 1
            n2 += 1
            // the corner itself goes to its own side; a corner on the line was already added by the cut
            if delta[a] > 0 {
                out1[n1] = input[a]
                n1 += 1
            } else if delta[a] < 0 {
                out2[n2] = input[a]
                n2 += 1
            }
        } else {
            if delta[a] >= 0 {
                out1[n1] = input[a]
                n1 += 1
                if delta[a] != 0 {
                    b = a
                    continue
                }
            }
            out2[n2] = input[a]
            n2 += 1
        }
        b = a
    }
    return
}

// Clip one triangle into the grid cells it touches and add a span for each (Recast's rasterizeTri)
rasterizeTriangle :: proc(hf: ^Heightfield, t: geo.Triangle, area: u8, merge_threshold: int) -> bool {
    tri_min: vec3 = {min(t.a.x, t.b.x, t.c.x), min(t.a.y, t.b.y, t.c.y), min(t.a.z, t.b.z, t.c.z)}
    tri_max: vec3 = {max(t.a.x, t.b.x, t.c.x), max(t.a.y, t.b.y, t.c.y), max(t.a.z, t.b.z, t.c.z)}
    if tri_min.x > hf.bmax.x || tri_max.x < hf.bmin.x || tri_min.y > hf.bmax.y || tri_max.y < hf.bmin.y || tri_min.z > hf.bmax.z || tri_max.z < hf.bmin.z {
        return true
    }
    inv_cs: f32 = 1 / hf.cs
    inv_ch: f32 = 1 / hf.ch
    w: int = hf.width
    h: int = hf.height
    by: f32 = hf.bmax.y - hf.bmin.y
    z0: int = clamp(int((tri_min.z - hf.bmin.z) * inv_cs), -1, h - 1)
    z1: int = clamp(int((tri_max.z - hf.bmin.z) * inv_cs), 0, h - 1)

    buffer: [4][7]vec3
    input: ^[7]vec3 = &buffer[0]
    in_row: ^[7]vec3 = &buffer[1]
    p1: ^[7]vec3 = &buffer[2]
    p2: ^[7]vec3 = &buffer[3]
    input[0], input[1], input[2] = t.a, t.b, t.c
    n_in: int = 3
    for z in z0 ..= z1 {
        cell_z: f32 = hf.bmin.z + f32(z) * hf.cs
        n_row: int
        n_row, n_in = dividePoly(input[:], n_in, in_row[:], p1[:], cell_z + hf.cs, 2)
        input, p1 = p1, input
        if n_row < 3 || z < 0 {
            continue
        }
        min_x: f32 = in_row[0].x
        max_x: f32 = in_row[0].x
        for v in 1 ..< n_row {
            min_x = min(min_x, in_row[v].x)
            max_x = max(max_x, in_row[v].x)
        }
        x0: int = int((min_x - hf.bmin.x) * inv_cs)
        x1: int = int((max_x - hf.bmin.x) * inv_cs)
        if x1 < 0 || x0 >= w {
            continue
        }
        x0 = clamp(x0, -1, w - 1)
        x1 = clamp(x1, 0, w - 1)
        n2: int = n_row
        for x in x0 ..= x1 {
            cx: f32 = hf.bmin.x + f32(x) * hf.cs
            n: int
            n, n2 = dividePoly(in_row[:], n2, p1[:], p2[:], cx + hf.cs, 0)
            in_row, p2 = p2, in_row
            if n < 3 || x < 0 {
                continue
            }
            span_min: f32 = p1[0].y
            span_max: f32 = p1[0].y
            for v in 1 ..< n {
                span_min = min(span_min, p1[v].y)
                span_max = max(span_max, p1[v].y)
            }
            span_min -= hf.bmin.y
            span_max -= hf.bmin.y
            if span_max < 0 || span_min > by {
                continue
            }
            span_min = max(span_min, 0)
            span_max = min(span_max, by)
            low: int = clamp(int(math.floor(span_min * inv_ch)), 0, SPAN_MAX_HEIGHT)
            high: int = clamp(int(math.ceil(span_max * inv_ch)), low + 1, SPAN_MAX_HEIGHT)
            if !heightfieldAddSpan(hf, x, z, u16(low), u16(high), area, merge_threshold) {
                return false
            }
        }
    }
    return true
}

// The walkable triangles are those whose normal is within `slope_degrees` of up (Recast's rcMarkWalkableTriangles)
slopeArea :: proc(t: geo.Triangle, slope_degrees: f32) -> u8 {
    n: vec3 = cross3(t.b - t.a, t.c - t.a)
    length: f32 = math.sqrt(n.x * n.x + n.y * n.y + n.z * n.z)
    if length < 1e-12 {
        return AREA_NULL
    }
    if n.y / length > math.cos(slope_degrees * math.PI / 180) {
        return AREA_WALKABLE
    }
    if n.y / length < -0.7 {
        return AREA_CEILING
    }
    return AREA_NULL
}

cross3 :: proc(a, b: vec3) -> vec3 {
    return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}
}

// A span that is not walkable but only a step above a walkable one is walkable too (a curb): rcFilterLowHangingWalkableObstacles
filterLowHangingObstacles :: proc(hf: ^Heightfield, walkable_climb: int) {
    for column in 0 ..< hf.width * hf.height {
        previous: i32 = -1
        previous_walkable: bool = false
        previous_area: u8 = AREA_NULL
        for index: i32 = hf.columns[column]; index >= 0; index = hf.spans[index].next {
            span: ^Span = &hf.spans[index]
            walkable: bool = span.area != AREA_NULL
            if !walkable && previous_walkable && int(span.smax) - int(hf.spans[previous].smax) <= walkable_climb {
                span.area = previous_area
            }
            previous_walkable = walkable
            previous_area = span.area
            previous = index
        }
    }
}

// Spans next to a drop that is too deep, or on a slope of ledges that is too steep, stop being walkable: rcFilterLedgeSpans
filterLedgeSpans :: proc(hf: ^Heightfield, walkable_height, walkable_climb: int) {
    for z in 0 ..< hf.height {
        for x in 0 ..< hf.width {
            for index: i32 = hf.columns[x + z * hf.width]; index >= 0; index = hf.spans[index].next {
                span: ^Span = &hf.spans[index]
                if span.area == AREA_NULL {
                    continue
                }
                floor_h: int = int(span.smax)
                ceiling: int = span.next >= 0 ? int(hf.spans[span.next].smin) : MAX_HEIGHT
                lowest_difference: int = MAX_HEIGHT
                lowest_floor: int = int(span.smax)
                highest_floor: int = int(span.smax)
                for dir in 0 ..< 4 {
                    nx: int = x + dirX(dir)
                    nz: int = z + dirZ(dir)
                    if nx < 0 || nz < 0 || nx >= hf.width || nz >= hf.height {
                        lowest_difference = -walkable_climb - 1
                        break
                    }
                    neighbour: i32 = hf.columns[nx + nz * hf.width]
                    n_ceiling: int = neighbour >= 0 ? int(hf.spans[neighbour].smin) : MAX_HEIGHT
                    if min(ceiling, n_ceiling) - floor_h >= walkable_height {
                        lowest_difference = -walkable_climb - 1
                        break
                    }
                    for ; neighbour >= 0; neighbour = hf.spans[neighbour].next {
                        n_floor: int = int(hf.spans[neighbour].smax)
                        n_next: i32 = hf.spans[neighbour].next
                        n_ceiling = n_next >= 0 ? int(hf.spans[n_next].smin) : MAX_HEIGHT
                        if min(ceiling, n_ceiling) - max(floor_h, n_floor) < walkable_height {
                            continue
                        }
                        difference: int = n_floor - floor_h
                        lowest_difference = min(lowest_difference, difference)
                        if abs(difference) <= walkable_climb {
                            lowest_floor = min(lowest_floor, n_floor)
                            highest_floor = max(highest_floor, n_floor)
                        } else if difference < -walkable_climb {
                            break
                        }
                    }
                }
                if lowest_difference < -walkable_climb || highest_floor - lowest_floor > walkable_climb {
                    span.area = AREA_NULL
                }
            }
        }
    }
}

// A span with less room above it than the agent is tall is not walkable: rcFilterWalkableLowHeightSpans
filterLowHeightSpans :: proc(hf: ^Heightfield, walkable_height: int) {
    for column in 0 ..< hf.width * hf.height {
        for index: i32 = hf.columns[column]; index >= 0; index = hf.spans[index].next {
            span: ^Span = &hf.spans[index]
            ceiling: int = span.next >= 0 ? int(hf.spans[span.next].smin) : MAX_HEIGHT
            if ceiling - int(span.smax) < walkable_height {
                span.area = AREA_NULL
            }
        }
    }
}
