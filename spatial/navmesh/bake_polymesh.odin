package navmesh

import "core:mem"

// Contours to convex polygons of at most `vertices_per_polygon` corners (Recast's RecastMesh.cpp): ear clipping, merging triangles into larger convex
// polygons along their longest shared edge, and the removal of the extra vertices on tile borders. The polygons of one contour share vertices through a hash.

MESH_NULL_IDX :: u16(0xffff)
MULTIPLE_REGS :: u16(0)
VERTEX_BUCKET_COUNT :: 1 << 12

// Corners are voxel coordinates; `polys` has `nvp` slots per polygon, unused slots hold MESH_NULL_IDX
PolyMesh :: struct {
    verts:      []u16, // x, y, z of every vertex
    vert_count: int,
    polys:      []u16,
    regs:       []u16,
    areas:      []u8,
    poly_count: int,
    max_polys:  int,
    nvp:        int,
    bmin, bmax: vec3,
    cs, ch:     f32,
    border_size: int,
    max_edge_error: f32,
}

addMeshVertex :: proc(verts: []u16, first_vert, next_vert: []int, count: ^int, x, y, z: u16) -> u16 {
    h1: u32 = 0x8da6b343
    h3: u32 = 0xcb1ab31f
    bucket: int = int((h1 * u32(x) + h3 * u32(z)) & (VERTEX_BUCKET_COUNT - 1))
    i: int = first_vert[bucket]
    for i != -1 {
        if verts[i * 3] == x && abs(int(verts[i * 3 + 1]) - int(y)) <= 2 && verts[i * 3 + 2] == z {
            return u16(i)
        }
        i = next_vert[i]
    }
    i = count^
    count^ += 1
    verts[i * 3], verts[i * 3 + 1], verts[i * 3 + 2] = x, y, z
    next_vert[i] = first_vert[bucket]
    first_vert[bucket] = i
    return u16(i)
}

INDEX_MASK :: 0x0fffffff
INDEX_FLAG :: 0x40000000 // Recast uses bit 31; int is 32 bit on the web, so a bit below

diagonalie :: proc(i, j, n: int, verts: []int, indices: []int) -> bool {
    d0: []int = verts[(indices[i] & INDEX_MASK) * 4:]
    d1: []int = verts[(indices[j] & INDEX_MASK) * 4:]
    for k in 0 ..< n {
        k1: int = nextIndex(k, n)
        if !(k == i || k1 == i || k == j || k1 == j) {
            p0: []int = verts[(indices[k] & INDEX_MASK) * 4:]
            p1: []int = verts[(indices[k1] & INDEX_MASK) * 4:]
            if sameXZ4(d0, p0) || sameXZ4(d1, p0) || sameXZ4(d0, p1) || sameXZ4(d1, p1) {
                continue
            }
            if intersectSegments(d0, d1, p0, p1) {
                return false
            }
        }
    }
    return true
}

inConeIndices :: proc(i, j, n: int, verts: []int, indices: []int) -> bool {
    pi: []int = verts[(indices[i] & INDEX_MASK) * 4:]
    pj: []int = verts[(indices[j] & INDEX_MASK) * 4:]
    pi1: []int = verts[(indices[nextIndex(i, n)] & INDEX_MASK) * 4:]
    pin1: []int = verts[(indices[prevIndex(i, n)] & INDEX_MASK) * 4:]
    if leftOrOn(pin1, pi, pi1) {
        return leftOf(pi, pj, pin1) && leftOf(pj, pi, pi1)
    }
    return !(leftOrOn(pi, pj, pi1) && leftOrOn(pj, pi, pin1))
}

isDiagonal :: proc(i, j, n: int, verts: []int, indices: []int) -> bool {
    return inConeIndices(i, j, n, verts, indices) && diagonalie(i, j, n, verts, indices)
}

// The same with touching allowed: used when no strict diagonal is left (a contour that touches itself)
diagonalieLoose :: proc(i, j, n: int, verts: []int, indices: []int) -> bool {
    d0: []int = verts[(indices[i] & INDEX_MASK) * 4:]
    d1: []int = verts[(indices[j] & INDEX_MASK) * 4:]
    for k in 0 ..< n {
        k1: int = nextIndex(k, n)
        if !(k == i || k1 == i || k == j || k1 == j) {
            p0: []int = verts[(indices[k] & INDEX_MASK) * 4:]
            p1: []int = verts[(indices[k1] & INDEX_MASK) * 4:]
            if sameXZ4(d0, p0) || sameXZ4(d1, p0) || sameXZ4(d0, p1) || sameXZ4(d1, p1) {
                continue
            }
            if intersectProper(d0, d1, p0, p1) {
                return false
            }
        }
    }
    return true
}

inConeLoose :: proc(i, j, n: int, verts: []int, indices: []int) -> bool {
    pi: []int = verts[(indices[i] & INDEX_MASK) * 4:]
    pj: []int = verts[(indices[j] & INDEX_MASK) * 4:]
    pi1: []int = verts[(indices[nextIndex(i, n)] & INDEX_MASK) * 4:]
    pin1: []int = verts[(indices[prevIndex(i, n)] & INDEX_MASK) * 4:]
    if leftOrOn(pin1, pi, pi1) {
        return leftOrOn(pi, pj, pin1) && leftOrOn(pj, pi, pi1)
    }
    return !(leftOrOn(pi, pj, pi1) && leftOrOn(pj, pi, pin1))
}

isDiagonalLoose :: proc(i, j, n: int, verts: []int, indices: []int) -> bool {
    return inConeLoose(i, j, n, verts, indices) && diagonalieLoose(i, j, n, verts, indices)
}

// Ear clipping of a simple polygon: `verts` has four ints per corner, `indices` the corners in order (it is used up), the triangles go to `tris` (3 ints
// each). Gives the triangle count, negative when it had to give up on a degenerate polygon.
triangulate :: proc(n_in: int, verts: []int, indices: []int, tris: []int) -> int {
    n: int = n_in
    count: int = 0
    out: int = 0
    for i in 0 ..< n {
        i1: int = nextIndex(i, n)
        i2: int = nextIndex(i1, n)
        if isDiagonal(i, i2, n, verts, indices) {
            indices[i1] |= INDEX_FLAG
        }
    }
    for n > 3 {
        min_len: int = -1
        mini: int = -1
        for i in 0 ..< n {
            i1: int = nextIndex(i, n)
            if indices[i1] & INDEX_FLAG != 0 {
                p0: []int = verts[(indices[i] & INDEX_MASK) * 4:]
                p2: []int = verts[(indices[nextIndex(i1, n)] & INDEX_MASK) * 4:]
                dx: int = p2[0] - p0[0]
                dz: int = p2[2] - p0[2]
                length: int = dx * dx + dz * dz
                if min_len < 0 || length < min_len {
                    min_len = length
                    mini = i
                }
            }
        }
        if mini == -1 {
            // no ear with a strict diagonal: allow touching ones
            min_len = -1
            for i in 0 ..< n {
                i1: int = nextIndex(i, n)
                i2: int = nextIndex(i1, n)
                if isDiagonalLoose(i, i2, n, verts, indices) {
                    p0: []int = verts[(indices[i] & INDEX_MASK) * 4:]
                    p2: []int = verts[(indices[nextIndex(i2, n)] & INDEX_MASK) * 4:]
                    dx: int = p2[0] - p0[0]
                    dz: int = p2[2] - p0[2]
                    length: int = dx * dx + dz * dz
                    if min_len < 0 || length < min_len {
                        min_len = length
                        mini = i
                    }
                }
            }
            if mini == -1 {
                return -count
            }
        }
        i: int = mini
        i1: int = nextIndex(i, n)
        i2: int = nextIndex(i1, n)
        tris[out], tris[out + 1], tris[out + 2] = indices[i] & INDEX_MASK, indices[i1] & INDEX_MASK, indices[i2] & INDEX_MASK
        out += 3
        count += 1
        n -= 1
        for k in i1 ..< n {
            indices[k] = indices[k + 1]
        }
        if i1 >= n {
            i1 = 0
        }
        i = prevIndex(i1, n)
        if isDiagonal(prevIndex(i, n), i1, n, verts, indices) {
            indices[i] |= INDEX_FLAG
        } else {
            indices[i] &= INDEX_MASK
        }
        if isDiagonal(i, nextIndex(i1, n), n, verts, indices) {
            indices[i1] |= INDEX_FLAG
        } else {
            indices[i1] &= INDEX_MASK
        }
    }
    tris[out], tris[out + 1], tris[out + 2] = indices[0] & INDEX_MASK, indices[1] & INDEX_MASK, indices[2] & INDEX_MASK
    count += 1
    return count
}

countPolyVerts :: proc(p: []u16, nvp: int) -> int {
    for i in 0 ..< nvp {
        if p[i] == MESH_NULL_IDX {
            return i
        }
    }
    return nvp
}

uleft :: proc(a, b, c: []u16) -> bool {
    return (int(b[0]) - int(a[0])) * (int(c[2]) - int(a[2])) - (int(c[0]) - int(a[0])) * (int(b[2]) - int(a[2])) < 0
}

// How good it is to merge two polygons across their shared edge: the squared length of the edge, -1 when the result would be concave or too big
polyMergeValue :: proc(pa, pb: []u16, verts: []u16, nvp: int) -> (value, ea, eb: int) {
    na: int = countPolyVerts(pa, nvp)
    nb: int = countPolyVerts(pb, nvp)
    if na + nb - 2 > nvp {
        return -1, -1, -1
    }
    ea, eb = -1, -1
    for i in 0 ..< na {
        va0: u16 = pa[i]
        va1: u16 = pa[(i + 1) % na]
        if va0 > va1 {
            va0, va1 = va1, va0
        }
        for j in 0 ..< nb {
            vb0: u16 = pb[j]
            vb1: u16 = pb[(j + 1) % nb]
            if vb0 > vb1 {
                vb0, vb1 = vb1, vb0
            }
            if va0 == vb0 && va1 == vb1 {
                ea, eb = i, j
                break
            }
        }
    }
    if ea == -1 || eb == -1 {
        return -1, -1, -1
    }
    va: u16 = pa[(ea + na - 1) % na]
    vb: u16 = pa[ea]
    vc: u16 = pb[(eb + 2) % nb]
    if !uleft(verts[int(va) * 3:], verts[int(vb) * 3:], verts[int(vc) * 3:]) {
        return -1, ea, eb
    }
    va = pb[(eb + nb - 1) % nb]
    vb = pb[eb]
    vc = pa[(ea + 2) % na]
    if !uleft(verts[int(va) * 3:], verts[int(vb) * 3:], verts[int(vc) * 3:]) {
        return -1, ea, eb
    }
    va = pa[ea]
    vb = pa[(ea + 1) % na]
    dx: int = int(verts[int(va) * 3]) - int(verts[int(vb) * 3])
    dz: int = int(verts[int(va) * 3 + 2]) - int(verts[int(vb) * 3 + 2])
    return dx * dx + dz * dz, ea, eb
}

mergePolyVerts :: proc(pa, pb: []u16, ea, eb: int, tmp: []u16, nvp: int) {
    na: int = countPolyVerts(pa, nvp)
    nb: int = countPolyVerts(pb, nvp)
    for i in 0 ..< nvp {
        tmp[i] = MESH_NULL_IDX
    }
    n: int = 0
    for i in 0 ..< na - 1 {
        tmp[n] = pa[(ea + 1 + i) % na]
        n += 1
    }
    for i in 0 ..< nb - 1 {
        tmp[n] = pb[(eb + 1 + i) % nb]
        n += 1
    }
    copy(pa[:nvp], tmp[:nvp])
}

// Merge the polygons of `polys` (count `poly_count`) greedily by the longest shared edge until none can be merged; `regs` and `areas` follow the swaps
mergeTriangles :: proc(polys: []u16, poly_count: ^int, verts: []u16, nvp: int, tmp: []u16, regs: []u16, areas: []u8) {
    for {
        best_value: int = 0
        best_a, best_b, best_ea, best_eb: int
        for j in 0 ..< poly_count^ - 1 {
            for k in j + 1 ..< poly_count^ {
                v, ea, eb := polyMergeValue(polys[j * nvp:], polys[k * nvp:], verts, nvp)
                if v > best_value {
                    best_value = v
                    best_a, best_b, best_ea, best_eb = j, k, ea, eb
                }
            }
        }
        if best_value <= 0 {
            return
        }
        mergePolyVerts(polys[best_a * nvp:], polys[best_b * nvp:], best_ea, best_eb, tmp, nvp)
        if regs != nil && regs[best_a] != regs[best_b] {
            regs[best_a] = MULTIPLE_REGS
        }
        last: int = poly_count^ - 1
        if best_b != last {
            copy(polys[best_b * nvp:best_b * nvp + nvp], polys[last * nvp:last * nvp + nvp])
        }
        if regs != nil {
            regs[best_b] = regs[last]
            areas[best_b] = areas[last]
        }
        poly_count^ -= 1
    }
}

// Is the vertex one that can go (the hole it leaves has at most two open edges)
canRemoveVertex :: proc(mesh: ^PolyMesh, rem: u16, allocator: mem.Allocator, failed: ^bool) -> bool {
    nvp: int = mesh.nvp
    touched: int = 0
    remaining_edges: int = 0
    for i in 0 ..< mesh.poly_count {
        p: []u16 = mesh.polys[i * nvp:]
        nv: int = countPolyVerts(p, nvp)
        removed: int = 0
        for j in 0 ..< nv {
            if p[j] == rem {
                touched += 1
                removed += 1
            }
        }
        if removed > 0 {
            remaining_edges += nv - (removed + 1)
        }
    }
    if remaining_edges <= 2 {
        return false
    }
    edges: []int = scratchMake(int, touched * 2 * 3, allocator, failed)
    if failed^ {
        return false
    }
    edge_count: int = 0
    for i in 0 ..< mesh.poly_count {
        p: []u16 = mesh.polys[i * nvp:]
        nv: int = countPolyVerts(p, nvp)
        k: int = nv - 1
        for j in 0 ..< nv {
            if p[j] == rem || p[k] == rem {
                a, b: int = int(p[j]), int(p[k])
                if b == int(rem) {
                    a, b = b, a
                }
                exists: bool = false
                for m in 0 ..< edge_count {
                    if edges[m * 3 + 1] == b {
                        edges[m * 3 + 2] += 1
                        exists = true
                    }
                }
                if !exists {
                    edges[edge_count * 3], edges[edge_count * 3 + 1], edges[edge_count * 3 + 2] = a, b, 1
                    edge_count += 1
                }
            }
            k = j
        }
    }
    open: int = 0
    for i in 0 ..< edge_count {
        if edges[i * 3 + 2] < 2 {
            open += 1
        }
    }
    return open <= 2
}

pushFrontInt :: proc(v: int, array: []int, count: ^int) {
    count^ += 1
    for i := count^ - 1; i > 0; i -= 1 {
        array[i] = array[i - 1]
    }
    array[0] = v
}

pushBackInt :: proc(v: int, array: []int, count: ^int) {
    array[count^] = v
    count^ += 1
}

// Take the vertex out: delete the polygons that use it, triangulate the hole they leave and merge the triangles again
removeMeshVertex :: proc(mesh: ^PolyMesh, rem: u16, max_tris: int, allocator: mem.Allocator, failed: ^bool) -> bool {
    nvp: int = mesh.nvp
    removed_verts: int = 0
    for i in 0 ..< mesh.poly_count {
        p: []u16 = mesh.polys[i * nvp:]
        nv: int = countPolyVerts(p, nvp)
        for j in 0 ..< nv {
            if p[j] == rem {
                removed_verts += 1
            }
        }
    }
    edges: []int = scratchMake(int, removed_verts * nvp * 4, allocator, failed)
    hole: []int = scratchMake(int, removed_verts * nvp, allocator, failed)
    hole_regs: []int = scratchMake(int, removed_verts * nvp, allocator, failed)
    hole_areas: []int = scratchMake(int, removed_verts * nvp, allocator, failed)
    if failed^ {
        return false
    }
    edge_count, hole_count, region_count, area_count: int
    for i := 0; i < mesh.poly_count; i += 1 {
        p: []u16 = mesh.polys[i * nvp:]
        nv: int = countPolyVerts(p, nvp)
        has_rem: bool = false
        for j in 0 ..< nv {
            if p[j] == rem {
                has_rem = true
            }
        }
        if !has_rem {
            continue
        }
        k: int = nv - 1
        for j in 0 ..< nv {
            if p[j] != rem && p[k] != rem {
                edges[edge_count * 4], edges[edge_count * 4 + 1] = int(p[k]), int(p[j])
                edges[edge_count * 4 + 2], edges[edge_count * 4 + 3] = int(mesh.regs[i]), int(mesh.areas[i])
                edge_count += 1
            }
            k = j
        }
        last: int = mesh.poly_count - 1
        if i != last {
            copy(p[:nvp], mesh.polys[last * nvp:last * nvp + nvp])
        }
        for j in 0 ..< nvp {
            mesh.polys[last * nvp + j] = MESH_NULL_IDX
        }
        mesh.regs[i] = mesh.regs[last]
        mesh.areas[i] = mesh.areas[last]
        mesh.poly_count -= 1
        i -= 1
    }
    for i := int(rem); i < mesh.vert_count - 1; i += 1 {
        mesh.verts[i * 3], mesh.verts[i * 3 + 1], mesh.verts[i * 3 + 2] = mesh.verts[(i + 1) * 3], mesh.verts[(i + 1) * 3 + 1], mesh.verts[(i + 1) * 3 + 2]
    }
    mesh.vert_count -= 1
    for i in 0 ..< mesh.poly_count {
        p: []u16 = mesh.polys[i * nvp:]
        nv: int = countPolyVerts(p, nvp)
        for j in 0 ..< nv {
            if p[j] > rem {
                p[j] -= 1
            }
        }
    }
    for i in 0 ..< edge_count {
        if edges[i * 4] > int(rem) {
            edges[i * 4] -= 1
        }
        if edges[i * 4 + 1] > int(rem) {
            edges[i * 4 + 1] -= 1
        }
    }
    if edge_count == 0 {
        return true
    }
    pushBackInt(edges[0], hole, &hole_count)
    pushBackInt(edges[2], hole_regs, &region_count)
    pushBackInt(edges[3], hole_areas, &area_count)
    for edge_count > 0 {
        matched: bool = false
        for i := 0; i < edge_count; i += 1 {
            ea, eb, r, a: int = edges[i * 4], edges[i * 4 + 1], edges[i * 4 + 2], edges[i * 4 + 3]
            added: bool = false
            if hole[0] == eb {
                pushFrontInt(ea, hole, &hole_count)
                pushFrontInt(r, hole_regs, &region_count)
                pushFrontInt(a, hole_areas, &area_count)
                added = true
            } else if hole[hole_count - 1] == ea {
                pushBackInt(eb, hole, &hole_count)
                pushBackInt(r, hole_regs, &region_count)
                pushBackInt(a, hole_areas, &area_count)
                added = true
            }
            if added {
                for k in 0 ..< 4 {
                    edges[i * 4 + k] = edges[(edge_count - 1) * 4 + k]
                }
                edge_count -= 1
                matched = true
                i -= 1
            }
        }
        if !matched {
            break
        }
    }
    tris: []int = scratchMake(int, hole_count * 3, allocator, failed)
    tverts: []int = scratchMake(int, hole_count * 4, allocator, failed)
    thole: []int = scratchMake(int, hole_count, allocator, failed)
    if failed^ {
        return false
    }
    for i in 0 ..< hole_count {
        pi: int = hole[i]
        tverts[i * 4], tverts[i * 4 + 1], tverts[i * 4 + 2], tverts[i * 4 + 3] = int(mesh.verts[pi * 3]), int(mesh.verts[pi * 3 + 1]), int(mesh.verts[pi * 3 + 2]), 0
        thole[i] = i
    }
    tri_count: int = triangulate(hole_count, tverts, thole, tris)
    if tri_count < 0 {
        tri_count = -tri_count
    }
    polys: []u16 = scratchMake(u16, (tri_count + 1) * nvp, allocator, failed)
    pregs: []u16 = scratchMake(u16, tri_count, allocator, failed)
    pareas: []u8 = scratchMake(u8, tri_count, allocator, failed)
    if failed^ {
        return false
    }
    tmp_poly: []u16 = polys[tri_count * nvp:]
    for i in 0 ..< tri_count * nvp {
        polys[i] = MESH_NULL_IDX
    }
    poly_count: int = 0
    for j in 0 ..< tri_count {
        t: []int = tris[j * 3:]
        if t[0] != t[1] && t[0] != t[2] && t[1] != t[2] {
            polys[poly_count * nvp], polys[poly_count * nvp + 1], polys[poly_count * nvp + 2] = u16(hole[t[0]]), u16(hole[t[1]]), u16(hole[t[2]])
            if hole_regs[t[0]] != hole_regs[t[1]] || hole_regs[t[1]] != hole_regs[t[2]] {
                pregs[poly_count] = MULTIPLE_REGS
            } else {
                pregs[poly_count] = u16(hole_regs[t[0]])
            }
            pareas[poly_count] = u8(hole_areas[t[0]])
            poly_count += 1
        }
    }
    if poly_count == 0 {
        return true
    }
    if nvp > 3 {
        mergeTriangles(polys, &poly_count, mesh.verts, nvp, tmp_poly, pregs, pareas)
    }
    for i in 0 ..< poly_count {
        if mesh.poly_count >= max_tris {
            break
        }
        p: []u16 = mesh.polys[mesh.poly_count * nvp:]
        for j in 0 ..< nvp {
            p[j] = polys[i * nvp + j]
        }
        mesh.regs[mesh.poly_count] = pregs[i]
        mesh.areas[mesh.poly_count] = pareas[i]
        mesh.poly_count += 1
    }
    return true
}

// The polygon mesh of a contour set (rcBuildPolyMesh)
buildPolyMesh :: proc(mesh: ^PolyMesh, set: ^ContourSet, nvp: int, allocator: mem.Allocator) -> BakeError {
    failed: bool = false
    mesh^ = PolyMesh{bmin = set.bmin, bmax = set.bmax, cs = set.cs, ch = set.ch, border_size = set.border_size, max_edge_error = set.max_error, nvp = nvp}
    max_vertices: int = 0
    max_tris: int = 0
    max_verts_per_contour: int = 0
    for &c in set.contours {
        n: int = len(c.verts) / 4
        if n < 3 {
            continue
        }
        max_vertices += n
        max_tris += n - 2
        max_verts_per_contour = max(max_verts_per_contour, n)
    }
    if max_vertices >= 0xfffe {
        return .MESH_FULL
    }
    vflags: []u8 = scratchMake(u8, max_vertices, allocator, &failed)
    mesh.verts = scratchMake(u16, max_vertices * 3, allocator, &failed)
    mesh.polys = scratchMake(u16, max_tris * nvp, allocator, &failed)
    mesh.regs = scratchMake(u16, max_tris, allocator, &failed)
    mesh.areas = scratchMake(u8, max_tris, allocator, &failed)
    mesh.max_polys = max_tris
    next_vert: []int = scratchMake(int, max_vertices, allocator, &failed)
    first_vert: []int = scratchMake(int, VERTEX_BUCKET_COUNT, allocator, &failed)
    indices: []int = scratchMake(int, max_verts_per_contour, allocator, &failed)
    tris: []int = scratchMake(int, max_verts_per_contour * 3, allocator, &failed)
    polys: []u16 = scratchMake(u16, (max_verts_per_contour + 1) * nvp, allocator, &failed)
    if failed {
        return .OUT_OF_MEMORY
    }
    for i in 0 ..< len(mesh.polys) {
        mesh.polys[i] = MESH_NULL_IDX
    }
    for i in 0 ..< VERTEX_BUCKET_COUNT {
        first_vert[i] = -1
    }
    tmp_poly: []u16 = polys[max_verts_per_contour * nvp:]
    for &contour in set.contours {
        n: int = len(contour.verts) / 4
        if n < 3 {
            continue
        }
        for j in 0 ..< n {
            indices[j] = j
        }
        tri_count: int = triangulate(n, contour.verts[:], indices, tris)
        if tri_count <= 0 {
            tri_count = -tri_count
        }
        for j in 0 ..< n {
            v: []int = contour.verts[j * 4:]
            indices[j] = int(addMeshVertex(mesh.verts, first_vert, next_vert, &mesh.vert_count, u16(v[0]), u16(v[1]), u16(v[2])))
            if v[3] & BORDER_VERTEX != 0 {
                vflags[indices[j]] = 1
            }
        }
        poly_count: int = 0
        for i in 0 ..< max_verts_per_contour * nvp {
            polys[i] = MESH_NULL_IDX
        }
        for j in 0 ..< tri_count {
            t: []int = tris[j * 3:]
            if t[0] != t[1] && t[0] != t[2] && t[1] != t[2] {
                polys[poly_count * nvp], polys[poly_count * nvp + 1], polys[poly_count * nvp + 2] = u16(indices[t[0]]), u16(indices[t[1]]), u16(indices[t[2]])
                poly_count += 1
            }
        }
        if poly_count == 0 {
            continue
        }
        if nvp > 3 {
            mergeTriangles(polys, &poly_count, mesh.verts, nvp, tmp_poly, nil, nil)
        }
        for j in 0 ..< poly_count {
            if mesh.poly_count >= max_tris {
                return .MESH_FULL
            }
            for k in 0 ..< nvp {
                mesh.polys[mesh.poly_count * nvp + k] = polys[j * nvp + k]
            }
            mesh.regs[mesh.poly_count] = contour.reg
            mesh.areas[mesh.poly_count] = contour.area
            mesh.poly_count += 1
        }
    }
    // the vertices on the border of a tile that the contours kept are removed again where they are not needed
    for i := 0; i < mesh.vert_count; i += 1 {
        if vflags[i] == 0 {
            continue
        }
        if !canRemoveVertex(mesh, u16(i), allocator, &failed) {
            continue
        }
        if !removeMeshVertex(mesh, u16(i), max_tris, allocator, &failed) {
            return failed ? .OUT_OF_MEMORY : .MESH_FULL
        }
        for j in i ..< mesh.vert_count {
            vflags[j] = vflags[j + 1]
        }
        i -= 1
    }
    if failed {
        return .OUT_OF_MEMORY
    }
    return .NONE
}
