package navmesh

import "core:math"
import "core:mem"

// The detail mesh (Recast's RecastMeshDetail.cpp): every polygon of the polygon mesh is sampled against the compact heightfield and triangulated again with
// extra vertices where the surface leaves the flat polygon by more than `sample_max_error`. Godot turns these triangles, not the big polygons, into its
// navigation polygons, which is why slopes and terrain follow the ground.

UNSET_HEIGHT :: 0xffff
DETAIL_MAX_VERTS :: 127
DETAIL_MAX_TRIS :: 255
DETAIL_MAX_VERTS_PER_EDGE :: 32
EV_UNDEF :: -1
EV_HULL :: -2

DetailMesh :: struct {
    meshes: [dynamic][4]u32, // per polygon: first vertex, vertex count, first triangle, triangle count
    verts:  [dynamic]vec3,
    tris:   [dynamic][4]u8,  // three vertex indices (of the polygon's own range) and the edge flags
}

HeightPatch :: struct {
    data:             []u16,
    xmin, ymin:       int,
    width, height:    int,
}

// Scratch of one polygon, sized once for the largest
DetailWork :: struct {
    verts:        [256]vec3,
    tris:         []int, // four ints per triangle
    tri_count:    int,
    edges:        []int, // four ints per edge: start, end, left face, right face
    edge_count:   int,
    samples:      []int, // four ints per sample: x, height, z, added
    sample_count: int,
    queue:        [dynamic]int,
}

vdot2 :: proc(a, b: vec3) -> f32 {
    return a.x * b.x + a.z * b.z
}

vdistSq2 :: proc(p, q: vec3) -> f32 {
    dx: f32 = q.x - p.x
    dz: f32 = q.z - p.z
    return dx * dx + dz * dz
}

vdist2 :: proc(p, q: vec3) -> f32 {
    return math.sqrt(vdistSq2(p, q))
}

vcross2 :: proc(p1, p2, p3: vec3) -> f32 {
    u1: f32 = p2.x - p1.x
    v1: f32 = p2.z - p1.z
    u2: f32 = p3.x - p1.x
    v2: f32 = p3.z - p1.z
    return u1 * v2 - v1 * u2
}

circumCircle :: proc(p1, p2, p3: vec3) -> (c: vec3, r: f32, ok: bool) {
    EPS: f32 : 1e-6
    v1: vec3 = {}
    v2: vec3 = p2 - p1
    v3: vec3 = p3 - p1
    cp: f32 = vcross2(v1, v2, v3)
    if abs(cp) > EPS {
        v1_sq: f32 = vdot2(v1, v1)
        v2_sq: f32 = vdot2(v2, v2)
        v3_sq: f32 = vdot2(v3, v3)
        c.x = (v1_sq * (v2.z - v3.z) + v2_sq * (v3.z - v1.z) + v3_sq * (v1.z - v2.z)) / (2 * cp)
        c.y = 0
        c.z = (v1_sq * (v3.x - v2.x) + v2_sq * (v1.x - v3.x) + v3_sq * (v2.x - v1.x)) / (2 * cp)
        r = vdist2(c, v1)
        c += p1
        return c, r, true
    }
    return p1, 0, false
}

// Height difference between a point and the triangle above or below it, FLT_MAX when the point is not over the triangle
distPtTri :: proc(p, a, b, c: vec3) -> f32 {
    v0: vec3 = c - a
    v1: vec3 = b - a
    v2: vec3 = p - a
    dot00: f32 = vdot2(v0, v0)
    dot01: f32 = vdot2(v0, v1)
    dot02: f32 = vdot2(v0, v2)
    dot11: f32 = vdot2(v1, v1)
    dot12: f32 = vdot2(v1, v2)
    inv_denom: f32 = 1.0 / (dot00 * dot11 - dot01 * dot01)
    u: f32 = (dot11 * dot02 - dot01 * dot12) * inv_denom
    v: f32 = (dot00 * dot12 - dot01 * dot02) * inv_denom
    EPS: f32 : 1e-4
    if u >= -EPS && v >= -EPS && (u + v) <= 1 + EPS {
        y: f32 = a.y + v0.y * u + v1.y * v
        return abs(y - p.y)
    }
    return max(f32)
}

distancePtSeg :: proc(pt, p, q: vec3) -> f32 {
    pq: vec3 = q - p
    d: vec3 = pt - p
    dd: f32 = pq.x * pq.x + pq.y * pq.y + pq.z * pq.z
    t: f32 = pq.x * d.x + pq.y * d.y + pq.z * d.z
    if dd > 0 {
        t /= dd
    }
    t = clamp(t, 0, 1)
    e: vec3 = p + pq * t - pt
    return e.x * e.x + e.y * e.y + e.z * e.z
}

distancePtSeg2d :: proc(pt, p, q: vec3) -> f32 {
    pqx: f32 = q.x - p.x
    pqz: f32 = q.z - p.z
    dx: f32 = pt.x - p.x
    dz: f32 = pt.z - p.z
    d: f32 = pqx * pqx + pqz * pqz
    t: f32 = pqx * dx + pqz * dz
    if d > 0 {
        t /= d
    }
    t = clamp(t, 0, 1)
    dx = p.x + t * pqx - pt.x
    dz = p.z + t * pqz - pt.z
    return dx * dx + dz * dz
}

distToTriMesh :: proc(p: vec3, verts: []vec3, tris: []int, tri_count: int) -> f32 {
    dmin: f32 = max(f32)
    for i in 0 ..< tri_count {
        d: f32 = distPtTri(p, verts[tris[i * 4]], verts[tris[i * 4 + 1]], verts[tris[i * 4 + 2]])
        if d < dmin {
            dmin = d
        }
    }
    if dmin == max(f32) {
        return -1
    }
    return dmin
}

// Signed distance to the polygon outline in xz: negative inside
distToPoly :: proc(verts: []vec3, p: vec3) -> f32 {
    dmin: f32 = max(f32)
    inside: bool = false
    n: int = len(verts)
    j: int = n - 1
    for i in 0 ..< n {
        vi: vec3 = verts[i]
        vj: vec3 = verts[j]
        if ((vi.z > p.z) != (vj.z > p.z)) && (p.x < (vj.x - vi.x) * (p.z - vi.z) / (vj.z - vi.z) + vi.x) {
            inside = !inside
        }
        dmin = min(dmin, distancePtSeg2d(p, vj, vi))
        j = i
    }
    return inside ? -dmin : dmin
}

// The height of the compact heightfield at a point, searching rings of cells outward when the cell has none
detailHeight :: proc(f: vec3, ics, ch: f32, radius: int, hp: ^HeightPatch) -> u16 {
    ix: int = int(math.floor(f.x * ics + 0.01))
    iz: int = int(math.floor(f.z * ics + 0.01))
    ix = clamp(ix - hp.xmin, 0, hp.width - 1)
    iz = clamp(iz - hp.ymin, 0, hp.height - 1)
    h: u16 = hp.data[ix + iz * hp.width]
    if h == UNSET_HEIGHT {
        x, z, dx, dz: int = 1, 0, 1, 0
        max_size: int = radius * 2 + 1
        max_iter: int = max_size * max_size - 1
        next_ring_start: int = 8
        next_ring_iters: int = 16
        dmin: f32 = max(f32)
        for i in 0 ..< max_iter {
            nx: int = ix + x
            nz: int = iz + z
            if nx >= 0 && nz >= 0 && nx < hp.width && nz < hp.height {
                nh: u16 = hp.data[nx + nz * hp.width]
                if nh != UNSET_HEIGHT {
                    d: f32 = abs(f32(nh) * ch - f.y)
                    if d < dmin {
                        h = nh
                        dmin = d
                    }
                }
            }
            if i + 1 == next_ring_start {
                if h != UNSET_HEIGHT {
                    break
                }
                next_ring_start += next_ring_iters
                next_ring_iters += 8
            }
            if x == z || (x < 0 && x == -z) || (x > 0 && x == 1 - z) {
                dx, dz = -dz, dx
            }
            x += dx
            z += dz
        }
    }
    return h
}

findEdge :: proc(edges: []int, count, s, t: int) -> int {
    for i in 0 ..< count {
        e: []int = edges[i * 4:]
        if (e[0] == s && e[1] == t) || (e[0] == t && e[1] == s) {
            return i
        }
    }
    return EV_UNDEF
}

addDetailEdge :: proc(w: ^DetailWork, max_edges, s, t, l, r: int) -> int {
    if w.edge_count >= max_edges {
        return EV_UNDEF
    }
    if findEdge(w.edges, w.edge_count, s, t) == EV_UNDEF {
        e: []int = w.edges[w.edge_count * 4:]
        e[0], e[1], e[2], e[3] = s, t, l, r
        w.edge_count += 1
        return w.edge_count - 1
    }
    return EV_UNDEF
}

updateLeftFace :: proc(e: []int, s, t, f: int) {
    if e[0] == s && e[1] == t && e[2] == EV_UNDEF {
        e[2] = f
    } else if e[1] == s && e[0] == t && e[3] == EV_UNDEF {
        e[3] = f
    }
}

overlapSegSeg2d :: proc(a, b, c, d: vec3) -> bool {
    a1: f32 = vcross2(a, b, d)
    a2: f32 = vcross2(a, b, c)
    if a1 * a2 < 0 {
        a3: f32 = vcross2(c, d, a)
        a4: f32 = a3 + a2 - a1
        if a3 * a4 < 0 {
            return true
        }
    }
    return false
}

overlapEdges :: proc(pts: []vec3, edges: []int, count, s1, t1: int) -> bool {
    for i in 0 ..< count {
        s0: int = edges[i * 4]
        t0: int = edges[i * 4 + 1]
        if s0 == s1 || s0 == t1 || t0 == s1 || t0 == t1 {
            continue
        }
        if overlapSegSeg2d(pts[s0], pts[t0], pts[s1], pts[t1]) {
            return true
        }
    }
    return false
}

completeFacet :: proc(w: ^DetailWork, pts: []vec3, max_edges: int, faces: ^int, e_in: int) {
    EPS: f32 : 1e-5
    e: int = e_in
    edge: []int = w.edges[e * 4:]
    s, t: int
    if edge[2] == EV_UNDEF {
        s, t = edge[0], edge[1]
    } else if edge[3] == EV_UNDEF {
        s, t = edge[1], edge[0]
    } else {
        return
    }
    npts: int = len(pts)
    pt: int = npts
    c: vec3
    r: f32 = -1
    for u in 0 ..< npts {
        if u == s || u == t {
            continue
        }
        if vcross2(pts[s], pts[t], pts[u]) > EPS {
            if r < 0 {
                pt = u
                c, r, _ = circumCircle(pts[s], pts[t], pts[u])
                continue
            }
            d: f32 = vdist2(c, pts[u])
            tol: f32 : 0.001
            if d > r * (1 + tol) {
                continue
            } else if d < r * (1 - tol) {
                pt = u
                c, r, _ = circumCircle(pts[s], pts[t], pts[u])
            } else {
                if overlapEdges(pts, w.edges, w.edge_count, s, u) {
                    continue
                }
                if overlapEdges(pts, w.edges, w.edge_count, t, u) {
                    continue
                }
                pt = u
                c, r, _ = circumCircle(pts[s], pts[t], pts[u])
            }
        }
    }
    if pt < npts {
        updateLeftFace(w.edges[e * 4:], s, t, faces^)
        e = findEdge(w.edges, w.edge_count, pt, s)
        if e == EV_UNDEF {
            addDetailEdge(w, max_edges, pt, s, faces^, EV_UNDEF)
        } else {
            updateLeftFace(w.edges[e * 4:], pt, s, faces^)
        }
        e = findEdge(w.edges, w.edge_count, t, pt)
        if e == EV_UNDEF {
            addDetailEdge(w, max_edges, t, pt, faces^, EV_UNDEF)
        } else {
            updateLeftFace(w.edges[e * 4:], t, pt, faces^)
        }
        faces^ += 1
    } else {
        updateLeftFace(w.edges[e * 4:], s, t, EV_HULL)
    }
}

// Delaunay triangulation of the points inside the hull, the hull edges fixed
delaunayHull :: proc(w: ^DetailWork, pts: []vec3, hull: []int) {
    faces: int = 0
    w.edge_count = 0
    max_edges: int = len(pts) * 10
    j: int = len(hull) - 1
    for i in 0 ..< len(hull) {
        addDetailEdge(w, max_edges, hull[j], hull[i], EV_HULL, EV_UNDEF)
        j = i
    }
    current: int = 0
    for current < w.edge_count {
        if w.edges[current * 4 + 2] == EV_UNDEF {
            completeFacet(w, pts, max_edges, &faces, current)
        }
        if w.edges[current * 4 + 3] == EV_UNDEF {
            completeFacet(w, pts, max_edges, &faces, current)
        }
        current += 1
    }
    faces = min(faces, len(w.tris) / 4)
    w.tri_count = faces
    for i in 0 ..< faces * 4 {
        w.tris[i] = -1
    }
    for i in 0 ..< w.edge_count {
        e: []int = w.edges[i * 4:]
        if e[3] >= 0 && e[3] < faces {
            t: []int = w.tris[e[3] * 4:]
            if t[0] == -1 {
                t[0], t[1] = e[0], e[1]
            } else if t[0] == e[1] {
                t[2] = e[0]
            } else if t[1] == e[0] {
                t[2] = e[1]
            }
        }
        if e[2] >= 0 && e[2] < faces {
            t: []int = w.tris[e[2] * 4:]
            if t[0] == -1 {
                t[0], t[1] = e[1], e[0]
            } else if t[0] == e[0] {
                t[2] = e[1]
            } else if t[1] == e[1] {
                t[2] = e[0]
            }
        }
    }
    for i := 0; i < w.tri_count; i += 1 {
        t: []int = w.tris[i * 4:]
        if t[0] == -1 || t[1] == -1 || t[2] == -1 {
            last: []int = w.tris[(w.tri_count - 1) * 4:]
            t[0], t[1], t[2], t[3] = last[0], last[1], last[2], last[3]
            w.tri_count -= 1
            i -= 1
        }
    }
}

polyMinExtent :: proc(verts: []vec3) -> f32 {
    min_dist: f32 = max(f32)
    n: int = len(verts)
    for i in 0 ..< n {
        ni: int = (i + 1) % n
        max_edge_dist: f32 = 0
        for j in 0 ..< n {
            if j == i || j == ni {
                continue
            }
            max_edge_dist = max(max_edge_dist, distancePtSeg2d(verts[j], verts[i], verts[ni]))
        }
        min_dist = min(min_dist, max_edge_dist)
    }
    return math.sqrt(min_dist)
}

// A fan of triangles over the hull, started at the ear with the shortest outline and advanced on the shorter diagonal
triangulateHull :: proc(w: ^DetailWork, verts: []vec3, hull: []int, nin: int) {
    nhull: int = len(hull)
    start, left, right: int = 0, 1, nhull - 1
    dmin: f32 = max(f32)
    for i in 0 ..< nhull {
        if hull[i] >= nin {
            continue
        }
        pi: int = prevIndex(i, nhull)
        ni: int = nextIndex(i, nhull)
        pv: vec3 = verts[hull[pi]]
        cv: vec3 = verts[hull[i]]
        nv: vec3 = verts[hull[ni]]
        d: f32 = vdist2(pv, cv) + vdist2(cv, nv) + vdist2(nv, pv)
        if d < dmin {
            start, left, right = i, ni, pi
            dmin = d
        }
    }
    w.tri_count = 0
    pushTri :: proc(w: ^DetailWork, a, b, c: int) {
        if (w.tri_count + 1) * 4 > len(w.tris) {
            return
        }
        t: []int = w.tris[w.tri_count * 4:]
        t[0], t[1], t[2], t[3] = a, b, c, 0
        w.tri_count += 1
    }
    pushTri(w, hull[start], hull[left], hull[right])
    for nextIndex(left, nhull) != right {
        nleft: int = nextIndex(left, nhull)
        nright: int = prevIndex(right, nhull)
        dleft: f32 = vdist2(verts[hull[left]], verts[hull[nleft]]) + vdist2(verts[hull[nleft]], verts[hull[right]])
        dright: f32 = vdist2(verts[hull[right]], verts[hull[nright]]) + vdist2(verts[hull[left]], verts[hull[nright]])
        if dleft < dright {
            pushTri(w, hull[left], hull[nleft], hull[right])
            left = nleft
        } else {
            pushTri(w, hull[left], hull[nright], hull[right])
            right = nright
        }
    }
}

jitterX :: proc(i: int) -> f32 {
    return f32((u32(i) * 0x8da6b343) & 0xffff) / 65535.0 * 2.0 - 1.0
}

jitterY :: proc(i: int) -> f32 {
    return f32((u32(i) * 0xd8163841) & 0xffff) / 65535.0 * 2.0 - 1.0
}

onHull :: proc(a, b: int, hull: []int) -> bool {
    nhull: int = len(hull)
    if a >= nhull || b >= nhull {
        return false
    }
    j: int = nhull - 1
    for i in 0 ..< nhull {
        if a == hull[j] && b == hull[i] {
            return true
        }
        j = i
    }
    return false
}

// Bit 0, 2 and 4: the edge a-b, b-c, c-a is on the polygon boundary
setTriFlags :: proc(w: ^DetailWork, hull: []int) {
    for i in 0 ..< w.tri_count {
        t: []int = w.tris[i * 4:]
        flags: int = 0
        flags |= onHull(t[0], t[1], hull) ? 1 : 0
        flags |= (onHull(t[1], t[2], hull) ? 1 : 0) << 2
        flags |= (onHull(t[2], t[0], hull) ? 1 : 0) << 4
        t[3] = flags
    }
}

// The detail of one polygon `in_` (world units relative to the grid origin): its outline sampled along the edges, then points added inside where the
// surface is farthest from the triangulation, until it is within `sample_max_error`. Gives the vertex count; the triangles are in `w`.
buildPolyDetail :: proc(w: ^DetailWork, in_: []vec3, sample_dist, sample_max_error: f32, search_radius: int, cs, ch: f32, hp: ^HeightPatch) -> int {
    nin: int = len(in_)
    hull_storage: [DETAIL_MAX_VERTS]int
    nhull: int = 0
    nverts: int = nin
    copy(w.verts[:nin], in_)
    w.edge_count = 0
    w.tri_count = 0
    ics: f32 = 1.0 / cs
    min_extent: f32 = polyMinExtent(w.verts[:nin])
    if sample_dist > 0 {
        j: int = nin - 1
        for i in 0 ..< nin {
            vj: vec3 = in_[j]
            vi: vec3 = in_[i]
            swapped: bool = false
            if abs(vj.x - vi.x) < 1e-6 {
                if vj.z > vi.z {
                    vj, vi = vi, vj
                    swapped = true
                }
            } else if vj.x > vi.x {
                vj, vi = vi, vj
                swapped = true
            }
            d3: vec3 = vi - vj
            d: f32 = math.sqrt(d3.x * d3.x + d3.z * d3.z)
            nn: int = 1 + int(math.floor(d / sample_dist))
            if nn >= DETAIL_MAX_VERTS_PER_EDGE {
                nn = DETAIL_MAX_VERTS_PER_EDGE - 1
            }
            if nverts + nn >= DETAIL_MAX_VERTS {
                nn = DETAIL_MAX_VERTS - 1 - nverts
            }
            edge: [DETAIL_MAX_VERTS_PER_EDGE + 1]vec3
            for k in 0 ..= nn {
                u: f32 = f32(k) / f32(nn)
                pos: vec3 = vj + d3 * u
                pos.y = f32(detailHeight(pos, ics, ch, search_radius, hp)) * ch
                edge[k] = pos
            }
            idx: [DETAIL_MAX_VERTS_PER_EDGE]int
            idx[0], idx[1] = 0, nn
            nidx: int = 2
            for k := 0; k < nidx - 1; {
                a: int = idx[k]
                b: int = idx[k + 1]
                maxd: f32 = 0
                maxi: int = -1
                for m in a + 1 ..< b {
                    dev: f32 = distancePtSeg(edge[m], edge[a], edge[b])
                    if dev > maxd {
                        maxd = dev
                        maxi = m
                    }
                }
                if maxi != -1 && maxd > sample_max_error * sample_max_error && nidx < DETAIL_MAX_VERTS_PER_EDGE {
                    for m := nidx; m > k; m -= 1 {
                        idx[m] = idx[m - 1]
                    }
                    idx[k + 1] = maxi
                    nidx += 1
                } else {
                    k += 1
                }
            }
            hull_storage[nhull] = j
            nhull += 1
            if swapped {
                for k := nidx - 2; k > 0; k -= 1 {
                    w.verts[nverts] = edge[idx[k]]
                    hull_storage[nhull] = nverts
                    nhull += 1
                    nverts += 1
                }
            } else {
                for k in 1 ..< nidx - 1 {
                    w.verts[nverts] = edge[idx[k]]
                    hull_storage[nhull] = nverts
                    nhull += 1
                    nverts += 1
                }
            }
            j = i
        }
    }
    hull: []int = hull_storage[:nhull]
    if min_extent < sample_dist * 2 {
        triangulateHull(w, w.verts[:nverts], hull, nin)
        setTriFlags(w, hull)
        return nverts
    }
    triangulateHull(w, w.verts[:nverts], hull, nin)
    if w.tri_count == 0 {
        return nverts
    }
    if sample_dist > 0 {
        bmin: vec3 = in_[0]
        bmax: vec3 = in_[0]
        for i in 1 ..< nin {
            bmin = {min(bmin.x, in_[i].x), min(bmin.y, in_[i].y), min(bmin.z, in_[i].z)}
            bmax = {max(bmax.x, in_[i].x), max(bmax.y, in_[i].y), max(bmax.z, in_[i].z)}
        }
        x0: int = int(math.floor(bmin.x / sample_dist))
        x1: int = int(math.ceil(bmax.x / sample_dist))
        z0: int = int(math.floor(bmin.z / sample_dist))
        z1: int = int(math.ceil(bmax.z / sample_dist))
        w.sample_count = 0
        for z in z0 ..< z1 {
            for x in x0 ..< x1 {
                pt: vec3 = {f32(x) * sample_dist, (bmax.y + bmin.y) * 0.5, f32(z) * sample_dist}
                if distToPoly(in_, pt) > -sample_dist / 2 {
                    continue
                }
                if (w.sample_count + 1) * 4 > len(w.samples) {
                    continue
                }
                s: []int = w.samples[w.sample_count * 4:]
                s[0], s[1], s[2], s[3] = x, int(detailHeight(pt, ics, ch, search_radius, hp)), z, 0
                w.sample_count += 1
            }
        }
        for _ in 0 ..< w.sample_count {
            if nverts >= DETAIL_MAX_VERTS {
                break
            }
            best_pt: vec3
            best_d: f32 = 0
            best_i: int = -1
            for i in 0 ..< w.sample_count {
                s: []int = w.samples[i * 4:]
                if s[3] != 0 {
                    continue
                }
                pt: vec3 = {f32(s[0]) * sample_dist + jitterX(i) * cs * 0.1, f32(s[1]) * ch, f32(s[2]) * sample_dist + jitterY(i) * cs * 0.1}
                if w.tri_count == 0 {
                    continue
                }
                d: f32 = distToTriMesh(pt, w.verts[:nverts], w.tris, w.tri_count)
                if d < 0 {
                    continue
                }
                if d > best_d {
                    best_d = d
                    best_i = i
                    best_pt = pt
                }
            }
            if best_d <= sample_max_error || best_i == -1 {
                break
            }
            w.samples[best_i * 4 + 3] = 1
            w.verts[nverts] = best_pt
            nverts += 1
            delaunayHull(w, w.verts[:nverts], hull)
        }
    }
    if w.tri_count > DETAIL_MAX_TRIS {
        w.tri_count = DETAIL_MAX_TRIS
    }
    setTriFlags(w, hull)
    return nverts
}

dirForOffset :: proc(x, z: int) -> int {
    DIRS: [5]int = {3, 0, -1, 2, 1}
    return DIRS[((z + 1) << 1) + x]
}

// A polygon without a region of its own (merged from several, or in none): the heights are grown from the span nearest to the polygon centre
seedArrayWithPolyCenter :: proc(w: ^DetailWork, chf: ^CompactHeightfield, poly: []u16, verts: []u16, bs: int, hp: ^HeightPatch) {
    OFFSET: [9][2]int = {{0, 0}, {-1, -1}, {0, -1}, {1, -1}, {1, 0}, {1, 1}, {0, 1}, {-1, 1}, {-1, 0}}
    start_x, start_y, start_span: int = 0, 0, -1
    dmin: int = UNSET_HEIGHT
    for j := 0; j < len(poly) && dmin > 0; j += 1 {
        for k := 0; k < 9 && dmin > 0; k += 1 {
            ax: int = int(verts[int(poly[j]) * 3]) + OFFSET[k][0]
            ay: int = int(verts[int(poly[j]) * 3 + 1])
            az: int = int(verts[int(poly[j]) * 3 + 2]) + OFFSET[k][1]
            if ax < hp.xmin || ax >= hp.xmin + hp.width || az < hp.ymin || az >= hp.ymin + hp.height {
                continue
            }
            c: CompactCell = chf.cells[(ax + bs) + (az + bs) * chf.width]
            for i := int(c.index); i < int(c.index + c.count) && dmin > 0; i += 1 {
                d: int = abs(ay - int(chf.spans[i].y))
                if d < dmin {
                    start_x, start_y, start_span = ax, az, i
                    dmin = d
                }
            }
        }
    }
    if start_span == -1 {
        return
    }
    pcx, pcy: int
    for p in poly {
        pcx += int(verts[int(p) * 3])
        pcy += int(verts[int(p) * 3 + 2])
    }
    pcx /= len(poly)
    pcy /= len(poly)
    clear(&w.queue)
    append(&w.queue, start_x, start_y, start_span)
    dirs: [4]int = {0, 1, 2, 3}
    for i in 0 ..< len(hp.data) {
        hp.data[i] = 0
    }
    cx, cy, ci: int = -1, -1, -1
    for {
        if len(w.queue) < 3 {
            break
        }
        ci = pop(&w.queue)
        cy = pop(&w.queue)
        cx = pop(&w.queue)
        if cx == pcx && cy == pcy {
            break
        }
        direct: int
        if cx == pcx {
            direct = dirForOffset(0, pcy > cy ? 1 : -1)
        } else {
            direct = dirForOffset(pcx > cx ? 1 : -1, 0)
        }
        dirs[direct], dirs[3] = dirs[3], dirs[direct]
        span: CompactSpan = chf.spans[ci]
        for i in 0 ..< 4 {
            dir: int = dirs[i]
            if getCon(span, dir) == NOT_CONNECTED {
                continue
            }
            nx: int = cx + dirX(dir)
            ny: int = cy + dirZ(dir)
            hpx: int = nx - hp.xmin
            hpy: int = ny - hp.ymin
            if hpx < 0 || hpx >= hp.width || hpy < 0 || hpy >= hp.height {
                continue
            }
            if hp.data[hpx + hpy * hp.width] != 0 {
                continue
            }
            hp.data[hpx + hpy * hp.width] = 1
            append(&w.queue, nx, ny, int(chf.cells[(nx + bs) + (ny + bs) * chf.width].index) + int(getCon(span, dir)))
        }
        dirs[direct], dirs[3] = dirs[3], dirs[direct]
    }
    if ci < 0 {
        return
    }
    clear(&w.queue)
    append(&w.queue, cx + bs, cy + bs, ci)
    for i in 0 ..< len(hp.data) {
        hp.data[i] = UNSET_HEIGHT
    }
    hp.data[cx - hp.xmin + (cy - hp.ymin) * hp.width] = chf.spans[ci].y
}

// The floor height of every cell of the polygon's bounding box: the spans of its own region, then grown outward over the connections
getHeightData :: proc(w: ^DetailWork, chf: ^CompactHeightfield, poly: []u16, verts: []u16, bs: int, hp: ^HeightPatch, region: u16) {
    clear(&w.queue)
    for i in 0 ..< hp.width * hp.height {
        hp.data[i] = UNSET_HEIGHT
    }
    empty: bool = true
    if region != MULTIPLE_REGS {
        for hy in 0 ..< hp.height {
            y: int = hp.ymin + hy + bs
            for hx in 0 ..< hp.width {
                x: int = hp.xmin + hx + bs
                c: CompactCell = chf.cells[x + y * chf.width]
                for i in int(c.index) ..< int(c.index + c.count) {
                    s: CompactSpan = chf.spans[i]
                    if s.reg == region {
                        hp.data[hx + hy * hp.width] = s.y
                        empty = false
                        border: bool = false
                        for dir in 0 ..< 4 {
                            if getCon(s, dir) != NOT_CONNECTED {
                                ax: int = x + dirX(dir)
                                ay: int = y + dirZ(dir)
                                ai: int = int(chf.cells[ax + ay * chf.width].index) + int(getCon(s, dir))
                                if chf.spans[ai].reg != region {
                                    border = true
                                    break
                                }
                            }
                        }
                        if border {
                            append(&w.queue, x, y, i)
                        }
                        break
                    }
                }
            }
        }
    }
    if empty {
        seedArrayWithPolyCenter(w, chf, poly, verts, bs, hp)
    }
    head: int = 0
    for head * 3 < len(w.queue) {
        cx: int = w.queue[head * 3]
        cy: int = w.queue[head * 3 + 1]
        ci: int = w.queue[head * 3 + 2]
        head += 1
        span: CompactSpan = chf.spans[ci]
        for dir in 0 ..< 4 {
            if getCon(span, dir) == NOT_CONNECTED {
                continue
            }
            ax: int = cx + dirX(dir)
            ay: int = cy + dirZ(dir)
            hx: int = ax - hp.xmin - bs
            hy: int = ay - hp.ymin - bs
            if hx < 0 || hx >= hp.width || hy < 0 || hy >= hp.height {
                continue
            }
            if hp.data[hx + hy * hp.width] != UNSET_HEIGHT {
                continue
            }
            ai: int = int(chf.cells[ax + ay * chf.width].index) + int(getCon(span, dir))
            hp.data[hx + hy * hp.width] = chf.spans[ai].y
            append(&w.queue, ax, ay, ai)
        }
    }
}

// rcBuildPolyMeshDetail. The result lives in `dmesh`, whose arrays grow in `allocator` (the bake's scratch).
buildPolyMeshDetail :: proc(dmesh: ^DetailMesh, mesh: ^PolyMesh, chf: ^CompactHeightfield, sample_dist, sample_max_error: f32, allocator: mem.Allocator) -> BakeError {
    failed: bool = false
    dmesh.meshes = make([dynamic][4]u32, allocator)
    dmesh.verts = make([dynamic]vec3, allocator)
    dmesh.tris = make([dynamic][4]u8, allocator)
    if mesh.vert_count == 0 || mesh.poly_count == 0 {
        return .NONE
    }
    nvp: int = mesh.nvp
    cs: f32 = mesh.cs
    ch: f32 = mesh.ch
    orig: vec3 = mesh.bmin
    border: int = mesh.border_size
    search_radius: int = max(1, int(math.ceil(mesh.max_edge_error)))

    bounds: []int = scratchMake(int, mesh.poly_count * 4, allocator, &failed)
    poly: []vec3 = scratchMake(vec3, nvp, allocator, &failed)
    if failed {
        return .OUT_OF_MEMORY
    }
    max_hw, max_hh, poly_verts: int
    for i in 0 ..< mesh.poly_count {
        p: []u16 = mesh.polys[i * nvp:]
        xmin, xmax, ymin, ymax: int = chf.width, 0, chf.height, 0
        for j in 0 ..< nvp {
            if p[j] == MESH_NULL_IDX {
                break
            }
            v: []u16 = mesh.verts[int(p[j]) * 3:]
            xmin = min(xmin, int(v[0]))
            xmax = max(xmax, int(v[0]))
            ymin = min(ymin, int(v[2]))
            ymax = max(ymax, int(v[2]))
            poly_verts += 1
        }
        xmin = max(0, xmin - 1)
        xmax = min(chf.width, xmax + 1)
        ymin = max(0, ymin - 1)
        ymax = min(chf.height, ymax + 1)
        bounds[i * 4], bounds[i * 4 + 1], bounds[i * 4 + 2], bounds[i * 4 + 3] = xmin, xmax, ymin, ymax
        if xmin >= xmax || ymin >= ymax {
            continue
        }
        max_hw = max(max_hw, xmax - xmin)
        max_hh = max(max_hh, ymax - ymin)
    }
    hp: HeightPatch
    hp.data = scratchMake(u16, max_hw * max_hh, allocator, &failed)
    w: ^DetailWork = new(DetailWork, allocator)
    w.tris = scratchMake(int, 260 * 4, allocator, &failed)
    w.edges = scratchMake(int, DETAIL_MAX_VERTS * 10 * 4, allocator, &failed)
    w.queue = make([dynamic]int, 0, 512, allocator)
    if sample_dist > 0 {
        // samples lie on a grid of `sample_dist` over the bounding box of one polygon
        per_x: int = int(f32(max_hw) * cs / sample_dist) + 3
        per_z: int = int(f32(max_hh) * cs / sample_dist) + 3
        w.samples = scratchMake(int, per_x * per_z * 4, allocator, &failed)
    }
    if failed || w == nil {
        return .OUT_OF_MEMORY
    }
    reserve(&dmesh.verts, poly_verts + poly_verts / 2)
    reserve(&dmesh.tris, (poly_verts + poly_verts / 2) * 2)
    for i in 0 ..< mesh.poly_count {
        p: []u16 = mesh.polys[i * nvp:]
        npoly: int = 0
        for j in 0 ..< nvp {
            if p[j] == MESH_NULL_IDX {
                break
            }
            v: []u16 = mesh.verts[int(p[j]) * 3:]
            poly[j] = {f32(v[0]) * cs, f32(v[1]) * ch, f32(v[2]) * cs}
            npoly += 1
        }
        hp.xmin = bounds[i * 4]
        hp.ymin = bounds[i * 4 + 2]
        hp.width = bounds[i * 4 + 1] - bounds[i * 4]
        hp.height = bounds[i * 4 + 3] - bounds[i * 4 + 2]
        if hp.width <= 0 || hp.height <= 0 {
            // nothing to sample: keep the polygon as one fan
            hp.width, hp.height = 0, 0
        }
        nverts: int = 0
        if hp.width > 0 {
            getHeightData(w, chf, p[:npoly], mesh.verts, border, &hp, mesh.regs[i])
            nverts = buildPolyDetail(w, poly[:npoly], sample_dist, sample_max_error, search_radius, cs, ch, &hp)
        } else {
            copy(w.verts[:npoly], poly[:npoly])
            nverts = npoly
            hull: [DETAIL_MAX_VERTS]int
            for k in 0 ..< npoly {
                hull[k] = k
            }
            triangulateHull(w, w.verts[:npoly], hull[:npoly], npoly)
            setTriFlags(w, hull[:npoly])
        }
        meshes_entry: [4]u32 = {u32(len(dmesh.verts)), u32(nverts), u32(len(dmesh.tris)), u32(w.tri_count)}
        append(&dmesh.meshes, meshes_entry)
        for j in 0 ..< nverts {
            v: vec3 = w.verts[j]
            // the +ch is Recast's: the surface of a voxel is its top, one cell above the floor index
            append(&dmesh.verts, vec3{v.x + orig.x, v.y + orig.y + ch, v.z + orig.z})
        }
        for j in 0 ..< w.tri_count {
            t: []int = w.tris[j * 4:]
            append(&dmesh.tris, [4]u8{u8(t[0]), u8(t[1]), u8(t[2]), u8(t[3])})
        }
    }
    return .NONE
}
