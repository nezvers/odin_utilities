package mesh3d

import "core:math"

// Extruded outlines and the indexed form of a mesh.

// A prism: the outline (x, z) of a simple polygon, in either winding, lifted to `bottom` and `top` with a cap on each. The caps are cut into triangles by ear
// clipping, so the outline may be concave (not self crossing). `scratch` holds the corner order the clipping works on (as many ints as the outline has points).
// Gives false and adds nothing when the outline has fewer than three points, does not fit, or cannot be cut (a self crossing one).
BufferAddPrism :: proc(buffer: ^Buffer, outline: [][2]f32, bottom, top: f32, scratch: []i32) -> bool {
    n: int = len(outline)
    if n < 3 || len(scratch) < n || bottom >= top || !BufferReserve(buffer, n * 2 + (n - 2) * 2) {
        return false
    }
    // the clipping wants a positive area in the (x, z) plane (the interior on the left of every edge there): walk the outline that way
    area: f32 = 0
    for i in 0 ..< n {
        a, b: [2]f32 = outline[i], outline[(i + 1) % n]
        area += a.x * b.y - b.x * a.y
    }
    if abs(area) < 1e-9 {
        return false
    }
    order: []i32 = scratch[:n]
    first: int = buffer.count
    for i in 0 ..< n {
        order[i] = i32(i) if area > 0 else i32(n - 1 - i)
    }
    // the sides, outward whatever the winding (the centroid of the outline is inside for a convex one; for a concave one the side is judged by its own edge)
    for i in 0 ..< n {
        a, b: [2]f32 = outline[order[i]], outline[order[(i + 1) % n]]
        // the interior is on the left of the walk in the (x, z) plane
        a0: vec3 = {a.x, bottom, a.y}
        b0: vec3 = {b.x, bottom, b.y}
        a1: vec3 = {a.x, top, a.y}
        b1: vec3 = {b.x, top, b.y}
        inner: vec3 = {-(b.y - a.y), 0, b.x - a.x}
        mark: vec3 = (a0 + b1) * 0.5 + inner
        addOutward(buffer, {a0, b0, b1}, mark)
        addOutward(buffer, {a0, b1, a1}, mark)
    }
    // the caps: ear clipping of the polygon in `order`
    remaining: int = n
    guard: int = 0
    start: int = 0
    for remaining > 3 && guard < n * n {
        guard += 1
        clipped: bool = false
        for k in 0 ..< remaining {
            i0: int = (start + k) % remaining
            ia: int = int(order[(i0 + remaining - 1) % remaining])
            ib: int = int(order[i0])
            ic: int = int(order[(i0 + 1) % remaining])
            if !isEar(outline, order[:remaining], (i0 + remaining - 1) % remaining, i0, (i0 + 1) % remaining) {
                continue
            }
            addCap(buffer, outline, ia, ib, ic, bottom, top)
            copy(order[i0:remaining - 1], order[i0 + 1:remaining])
            remaining -= 1
            start = i0 % remaining
            clipped = true
            break
        }
        if !clipped {
            buffer.count = first // a self crossing outline: nothing of it stays
            return false
        }
    }
    addCap(buffer, outline, int(order[0]), int(order[1]), int(order[2]), bottom, top)
    return true
}

addCap :: proc(buffer: ^Buffer, outline: [][2]f32, a, b, c: int, bottom, top: f32) {
    // counter clockwise from above for the top (normal up), reversed for the bottom
    pa, pb, pc: [2]f32 = outline[a], outline[b], outline[c]
    BufferAdd(buffer, Triangle{{pa.x, top, pa.y}, {pc.x, top, pc.y}, {pb.x, top, pb.y}})
    BufferAdd(buffer, Triangle{{pa.x, bottom, pa.y}, {pb.x, bottom, pb.y}, {pc.x, bottom, pc.y}})
}

// A corner whose triangle turns the same way as the polygon (it is convex there) and contains no other remaining corner
isEar :: proc(outline: [][2]f32, order: []i32, ia, ib, ic: int) -> bool {
    a, b, c: [2]f32 = outline[order[ia]], outline[order[ib]], outline[order[ic]]
    if cross2(b - a, c - b) <= 0 {
        return false
    }
    for k in 0 ..< len(order) {
        if k == ia || k == ib || k == ic {
            continue
        }
        p: [2]f32 = outline[order[k]]
        if p == a || p == b || p == c {
            continue
        }
        if cross2(b - a, p - a) >= 0 && cross2(c - b, p - b) >= 0 && cross2(a - c, p - c) >= 0 {
            return false
        }
    }
    return true
}

cross2 :: proc(a, b: [2]f32) -> f32 {
    return a.x * b.y - a.y * b.x
}

// ------------------------------------------------------------------------------------------------------------------------
// The indexed form: shared vertices and three indices per triangle

IndexedMesh :: struct {
    vertices:     []vec3,
    indices:      []i32,
    vertex_count: int,
    index_count:  int,
}

// Join the vertices of `triangles` that lie within `tolerance` of each other (on a rounding grid, like the navmesh weld: two points that straddle a cell border stay
// apart, so the tolerance is a size of grid cell more than a distance) into `out`. `lookup` is the caller's hash table: a power of two and at least twice the
// vertex capacity. False when a buffer is too small (`out` is then partly filled). Triangles that collapse to a line or a point by the welding are dropped.
Weld :: proc(triangles: []Triangle, tolerance: f32, out: ^IndexedMesh, lookup: []i32) -> bool {
    out.vertex_count, out.index_count = 0, 0
    if len(lookup) < 2 || len(lookup) & (len(lookup) - 1) != 0 || tolerance <= 0 {
        return false
    }
    for i in 0 ..< len(lookup) {
        lookup[i] = 0
    }
    mask: u32 = u32(len(lookup) - 1)
    inv: f32 = 1 / tolerance
    for t in triangles {
        ids: [3]i32
        for p, k in ([3]vec3{t.a, t.b, t.c}) {
            key: [3]i32 = {i32(math.floor(p.x * inv + 0.5)), i32(math.floor(p.y * inv + 0.5)), i32(math.floor(p.z * inv + 0.5))}
            h: u32 = u32(key.x) * 73856093 ~ u32(key.y) * 19349663 ~ u32(key.z) * 83492791
            slot: u32 = h & mask
            found: i32 = -1
            for lookup[slot] != 0 {
                v: i32 = lookup[slot] - 1
                q: vec3 = out.vertices[v]
                other: [3]i32 = {i32(math.floor(q.x * inv + 0.5)), i32(math.floor(q.y * inv + 0.5)), i32(math.floor(q.z * inv + 0.5))}
                if other == key {
                    found = v
                    break
                }
                slot = (slot + 1) & mask
            }
            if found < 0 {
                if out.vertex_count >= len(out.vertices) || out.vertex_count * 2 >= len(lookup) {
                    return false
                }
                out.vertices[out.vertex_count] = p
                lookup[slot] = i32(out.vertex_count + 1)
                found = i32(out.vertex_count)
                out.vertex_count += 1
            }
            ids[k] = found
        }
        if ids[0] == ids[1] || ids[1] == ids[2] || ids[0] == ids[2] {
            continue
        }
        if out.index_count + 3 > len(out.indices) {
            return false
        }
        out.indices[out.index_count], out.indices[out.index_count + 1], out.indices[out.index_count + 2] = ids[0], ids[1], ids[2]
        out.index_count += 3
    }
    return true
}

// The triangle list of an indexed mesh back into `buffer`
BufferAddIndexed :: proc(buffer: ^Buffer, mesh: IndexedMesh) {
    count: int = mesh.index_count / 3
    if !BufferReserve(buffer, count) {
        return
    }
    for i in 0 ..< count {
        BufferAdd(buffer, Triangle{mesh.vertices[mesh.indices[i * 3]], mesh.vertices[mesh.indices[i * 3 + 1]], mesh.vertices[mesh.indices[i * 3 + 2]]})
    }
}
