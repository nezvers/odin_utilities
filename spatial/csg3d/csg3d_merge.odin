package csg3d

import "core:math"
import "core:math/linalg"
import "core:slice"
import gm "../geometry3d"

// Merging the fragments of a boolean. A boolean cuts every piece by every plane of the other mesh, so a flat face arrives as dozens of triangles. Here the corners that lie within a
// tolerance are welded, the triangles that lie in one plane are grouped, each group is put together again (edges that two triangles share cancel, vertices that lie on an
// edge of another triangle split it first, so the T junctions inside a face vanish) and the outline is triangulated again after its straight-through corners are dropped.
// A group that is not simple (a hole, a corner where two outlines touch, more edges than room) is copied as it was: the result is always the same solid, only sometimes not smaller.
// The outline of a face loses its straight-through corners, so a neighbouring face that keeps one has a T junction there; the surface is still closed in volume (a tree built from
// the result answers like the original), it is not a watertight index mesh.

MERGE_POINTS_PER_TRIANGLE :: 3
MERGE_INTS_PER_TRIANGLE :: 44
MERGE_INTS_EXTRA :: 256

@(private="file")
LOOP_MAX :: 256
@(private="file")
SPLITS_MAX :: 16
@(private="file")
LOOPS_MAX :: 16

// The size of the `ints` scratch for a mesh of `count` triangles.
MergeIntsNeeded :: proc(count: int) -> int {
    return count * MERGE_INTS_PER_TRIANGLE + MERGE_INTS_EXTRA
}

@(private="file")
Merge :: struct {
    points: []vec3,
    ids:    []i32,
    gv:     []i32,
    edges:  [][2]i32,
    flags:  []i32,
    tol:    f32,
    out:    []gm.Triangle,
    count:  int,
}

@(private="file")
GroupResult :: enum {
    OK,
    FALLBACK,
    FULL,
}

@(private="file")
push :: proc(m: ^Merge, t: gm.Triangle) -> bool {
    if m.count >= len(m.out) { return false }
    m.out[m.count] = t
    m.count += 1
    return true
}

@(private="file")
cellHash :: proc(x, y, z: int) -> int {
    h: u32 = u32(i32(x)) * 73856093 ~ u32(i32(y)) * 19349663 ~ u32(i32(z)) * 83492791
    return int(h)
}

// The index of the welded vertex within `tol` of p, made when there is none. The 27 cells around p are asked, so two points on either side of a cell border still meet.
@(private="file")
weld :: proc(points: []vec3, table: []i32, used: ^int, p: vec3, tol: f32) -> i32 {
    inv: f32 = 1 / tol
    cx, cy, cz: int = int(math.floor(p.x * inv)), int(math.floor(p.y * inv)), int(math.floor(p.z * inv))
    for dz in -1 ..= 1 {
        for dy in -1 ..= 1 {
            for dx in -1 ..= 1 {
                h: int = cellHash(cx + dx, cy + dy, cz + dz) % len(table)
                for table[h] != 0 {
                    if linalg.length(points[table[h] - 1] - p) < tol { return table[h] - 1 }
                    h = (h + 1) % len(table)
                }
            }
        }
    }
    index: int = used^
    points[index] = p
    used^ += 1
    h: int = cellHash(cx, cy, cz) % len(table)
    for table[h] != 0 { h = (h + 1) % len(table) }
    table[h] = i32(index + 1)
    return i32(index)
}

@(private="file")
Keys :: struct {
    keys: []i32,
}

@(private="file")
keysLess :: proc(i, j: i32, data: rawptr) -> bool {
    keys: []i32 = (^Keys)(data).keys
    for k in 0 ..< 4 {
        a, b: i32 = keys[int(i) * 4 + k], keys[int(j) * 4 + k]
        if a != b { return a < b }
    }
    return i < j
}

@(private="file")
sameKeys :: proc(keys: []i32, i, j: i32) -> bool {
    for k in 0 ..< 4 { if keys[int(i) * 4 + k] != keys[int(j) * 4 + k] { return false } }
    return true
}

@(private="file")
edgeKeyLess :: proc(a, b: [2]i32) -> bool {
    amin, amax: i32 = min(a.x, a.y), max(a.x, a.y)
    bmin, bmax: i32 = min(b.x, b.y), max(b.x, b.y)
    if amin != bmin { return amin < bmin }
    return amax < bmax
}

@(private="file")
sameEdgeKey :: proc(a, b: [2]i32) -> bool {
    return min(a.x, a.y) == min(b.x, b.y) && max(a.x, a.y) == max(b.x, b.y)
}

@(private="file")
edgeFromLess :: proc(a, b: [2]i32) -> bool {
    return a.x < b.x
}

@(private="file")
findFrom :: proc(edges: [][2]i32, vertex: i32) -> int {
    low, high: int = 0, len(edges) - 1
    for low <= high {
        mid: int = (low + high) / 2
        if edges[mid].x == vertex { return mid }
        if edges[mid].x < vertex { low = mid + 1 } else { high = mid - 1 }
    }
    return -1
}

@(private="file")
Split :: struct {
    t: f32,
    w: i32,
}

// Drop the corners of an outline that lie on the line between their neighbours; the new count, or false for a spike or a collapsed outline.
@(private="file")
dropStraight :: proc(m: ^Merge, lp: ^[LOOP_MAX]i32, k_in: int) -> (k: int, ok: bool) {
    tol: f32 = m.tol
    k = k_in
    changed: bool = true
    for changed && k >= 3 {
        changed = false
        i: int = 0
        for i < k && k >= 3 {
            p, v, n: vec3 = m.points[lp[(i + k - 1) % k]], m.points[lp[i]], m.points[lp[(i + 1) % k]]
            e1, e2: vec3 = v - p, n - v
            base: f32 = linalg.length(n - p)
            if base < tol { return 0, false }
            if linalg.length(linalg.cross(e1, e2)) / base < tol {
                if linalg.dot(e1, e2) < 0 { return 0, false }
                for j in i ..< k - 1 { lp[j] = lp[j + 1] }
                k -= 1
                changed = true
            } else {
                i += 1
            }
        }
    }
    return k, k >= 3
}

// The outline `lp` (k corners, in the winding of the group, bridges to holes included) as triangles by ear clipping; `area` is what the triangles must add up to.
@(private="file")
cutLoop :: proc(m: ^Merge, lp: ^[LOOP_MAX]i32, k_in: int, gn: vec3, area: f32) -> GroupResult {
    tol: f32 = m.tol
    flat: f32 = tol * tol * 0.1
    k: int = k_in
    if k < 3 { return .FALLBACK }
    emitted: f32
    for k > 3 {
        found: int = -1
        for i in 0 ..< k {
            ia, ib, ic: i32 = lp[(i + k - 1) % k], lp[i], lp[(i + 1) % k]
            pa, pb, pc: vec3 = m.points[ia], m.points[ib], m.points[ic]
            if linalg.dot(linalg.cross(pb - pa, pc - pb), gn) <= flat { continue }
            blocked: bool
            for j in 0 ..< k {
                w: i32 = lp[j]
                if w == ia || w == ib || w == ic { continue }
                p: vec3 = m.points[w]
                if linalg.dot(linalg.cross(pb - pa, p - pa), gn) >= -flat && linalg.dot(linalg.cross(pc - pb, p - pb), gn) >= -flat && linalg.dot(linalg.cross(pa - pc, p - pc), gn) >= -flat {
                    blocked = true
                    break
                }
            }
            if !blocked { found = i; break }
        }
        if found >= 0 {
            pa, pb, pc: vec3 = m.points[lp[(found + k - 1) % k]], m.points[lp[found]], m.points[lp[(found + 1) % k]]
            if !push(m, {pa, pb, pc}) { return .FULL }
            emitted += 0.5 * linalg.dot(linalg.cross(pb - pa, pc - pa), gn)
        } else {
            // no ear: a corner that is flat only by rounding goes without a triangle
            for i in 0 ..< k {
                pa, pb, pc: vec3 = m.points[lp[(i + k - 1) % k]], m.points[lp[i]], m.points[lp[(i + 1) % k]]
                if abs(linalg.dot(linalg.cross(pb - pa, pc - pb), gn)) <= flat { found = i; break }
            }
            if found < 0 { return .FALLBACK }
        }
        for j in found ..< k - 1 { lp[j] = lp[j + 1] }
        k -= 1
    }
    pa, pb, pc: vec3 = m.points[lp[0]], m.points[lp[1]], m.points[lp[2]]
    last: f32 = 0.5 * linalg.dot(linalg.cross(pb - pa, pc - pa), gn)
    if last > flat {
        if !push(m, {pa, pb, pc}) { return .FULL }
        emitted += last
    }
    // the triangles must cover the outline: a wrong ear (an outline that crosses itself) shows here
    if abs(emitted - area) > 1e-3 * area + tol * tol { return .FALLBACK }
    return .OK
}

@(private="file")
mergeGroup :: proc(m: ^Merge, members: []i32) -> GroupResult {
    tol: f32 = m.tol
    gn: vec3
    for t in members {
        pa, pb, pc: vec3 = m.points[m.ids[int(t) * 3]], m.points[m.ids[int(t) * 3 + 1]], m.points[m.ids[int(t) * 3 + 2]]
        gn += linalg.cross(pb - pa, pc - pa)
    }
    if linalg.length(gn) < tol * tol { return .FALLBACK }
    gn = linalg.normalize(gn)

    nv: int
    for t in members { for k in 0 ..< 3 { m.gv[nv] = m.ids[int(t) * 3 + k]; nv += 1 } }
    slice.sort(m.gv[:nv])
    unique: int
    for i in 0 ..< nv {
        if i == 0 || m.gv[i] != m.gv[i - 1] { m.gv[unique] = m.gv[i]; unique += 1 }
    }
    gv: []i32 = m.gv[:unique]

    ne: int
    for t in members {
        for k in 0 ..< 3 {
            u, v: i32 = m.ids[int(t) * 3 + k], m.ids[int(t) * 3 + (k + 1) % 3]
            pu, pv: vec3 = m.points[u], m.points[v]
            seg: vec3 = pv - pu
            len2: f32 = linalg.dot(seg, seg)
            splits: [SPLITS_MAX]Split
            ns: int
            for w in gv {
                if w == u || w == v { continue }
                p: vec3 = m.points[w]
                s: f32 = linalg.dot(p - pu, seg) / len2
                if s <= 0 || s >= 1 { continue }
                if linalg.length(p - (pu + seg * s)) >= tol { continue }
                if ns >= SPLITS_MAX { return .FALLBACK }
                at: int = ns
                for at > 0 && splits[at - 1].t > s { splits[at] = splits[at - 1]; at -= 1 }
                splits[at] = {s, w}
                ns += 1
            }
            prev: i32 = u
            for s in 0 ..< ns {
                if ne >= len(m.edges) { return .FALLBACK }
                m.edges[ne] = {prev, splits[s].w}
                ne += 1
                prev = splits[s].w
            }
            if ne >= len(m.edges) { return .FALLBACK }
            m.edges[ne] = {prev, v}
            ne += 1
        }
    }
    edges: [][2]i32 = m.edges[:ne]
    slice.sort_by(edges, edgeKeyLess)
    // an edge met in both directions is inside the face. A fold (two triangles that overlap by a hair, left by cuts that met at slightly different corners) meets an edge more often in
    // one direction: the net count decides, so the overlap cancels and one edge stays when the face needs it
    nb: int
    i: int
    for i < ne {
        j: int = i + 1
        for j < ne && sameEdgeKey(edges[i], edges[j]) { j += 1 }
        forward: int
        for e in i ..< j { forward += 1 if edges[e].x == edges[i].x && edges[e].y == edges[i].y else -1 }
        if forward == 1 || forward == -1 {
            edges[nb] = edges[i] if forward == 1 else [2]i32{edges[i].y, edges[i].x}
            nb += 1
        } else if forward != 0 {
            return .FALLBACK
        }
        i = j
    }
    if nb < 3 { return .FALLBACK }
    boundary: [][2]i32 = edges[:nb]
    slice.sort_by(boundary, edgeFromLess)
    for e in 1 ..< nb { if boundary[e].x == boundary[e - 1].x { return .FALLBACK } }
    flags: []i32 = m.flags[:nb]
    for e in 0 ..< nb { flags[e] = 0 }
    all: [LOOP_MAX]i32
    starts, counts: [LOOPS_MAX]int
    areas: [LOOPS_MAX]f32
    nl, total: int
    for s in 0 ..< nb {
        if flags[s] != 0 { continue }
        lp: [LOOP_MAX]i32
        k: int
        cur: int = s
        for {
            flags[cur] = 1
            if k >= LOOP_MAX { return .FALLBACK }
            lp[k] = boundary[cur].x
            k += 1
            next: int = findFrom(boundary, boundary[cur].y)
            if next < 0 { return .FALLBACK }
            if next == s { break }
            if flags[next] != 0 { return .FALLBACK }
            cur = next
        }
        sum: vec3
        for c in 0 ..< k { sum += linalg.cross(m.points[lp[c]], m.points[lp[(c + 1) % k]]) }
        area: f32 = 0.5 * linalg.dot(sum, gn)
        if abs(area) <= tol * tol { return .FALLBACK }
        ok: bool
        k, ok = dropStraight(m, &lp, k)
        if !ok || nl >= LOOPS_MAX || total + k > LOOP_MAX { return .FALLBACK }
        starts[nl], counts[nl], areas[nl] = total, k, area
        for c in 0 ..< k { all[total + c] = lp[c] }
        total += k
        nl += 1
    }
    // a basis of the plane, turning the same way as the group normal, for the bridge tests
    axis_u: vec3 = linalg.normalize(linalg.cross(gn, vec3{1, 0, 0} if abs(gn.x) < 0.9 else vec3{0, 1, 0}))
    plane: Plane2 = {m.points, axis_u, linalg.cross(gn, axis_u)}
    for o in 0 ..< nl {
        if areas[o] <= 0 { continue }
        comb: [LOOP_MAX]i32
        kc: int = counts[o]
        for c in 0 ..< kc { comb[c] = all[starts[o] + c] }
        area: f32 = areas[o]
        // the holes of this outline: the ones whose smallest containing outline it is
        hole_list: [LOOPS_MAX]int
        nh: int
        for h in 0 ..< nl {
            if areas[h] >= 0 { continue }
            owner: int = -1
            for q in 0 ..< nl {
                if areas[q] <= 0 { continue }
                if inside2(&plane, all[starts[q]:starts[q] + counts[q]], all[starts[h]]) && (owner < 0 || areas[q] < areas[owner]) { owner = q }
            }
            if owner < 0 { return .FALLBACK }
            if owner == o { hole_list[nh] = h; nh += 1 }
        }
        for hi in 0 ..< nh {
            h: int = hole_list[hi]
            hole: []i32 = all[starts[h]:starts[h] + counts[h]]
            // the shortest bridge from a corner of the hole to a corner of the outline that crosses no edge and stays inside
            best: f32 = max(f32)
            bj, bi: int = -1, -1
            for j in 0 ..< len(hole) {
                for ci in 0 ..< kc {
                    d: f32 = linalg.length(m.points[hole[j]] - m.points[comb[ci]])
                    if d >= best { continue }
                    if !bridgeFree(&plane, m.tol, comb[:kc], hole, all[:], starts[:], counts[:], areas[:], nl, hole[j], comb[ci]) { continue }
                    best, bj, bi = d, j, ci
                }
            }
            if bj < 0 || kc + len(hole) + 2 > LOOP_MAX { return .FALLBACK }
            // outline up to the bridge, around the hole from its corner and back to it, the bridge again, the rest of the outline
            joined: [LOOP_MAX]i32
            n: int
            for ci in 0 ..= bi { joined[n] = comb[ci]; n += 1 }
            for j in 0 ..< len(hole) { joined[n] = hole[(bj + j) % len(hole)]; n += 1 }
            joined[n] = hole[bj]
            n += 1
            for ci in bi ..< kc { joined[n] = comb[ci]; n += 1 }
            comb = joined
            kc = n
            area += areas[h]
        }
        result: GroupResult = cutLoop(m, &comb, kc, gn, area)
        if result != .OK { return result }
    }
    return .OK
}

// The plane of a group as two axes (u x v is the group normal), to ask 2D questions about outlines
@(private="file")
Plane2 :: struct {
    points: []vec3,
    u, v:   vec3,
}

@(private="file")
at2 :: proc(pl: ^Plane2, id: i32) -> [2]f32 {
    p: vec3 = pl.points[id]
    return {linalg.dot(p, pl.u), linalg.dot(p, pl.v)}
}

// Even-odd test of the point `id` against the outline `poly`
@(private="file")
inside2 :: proc(pl: ^Plane2, poly: []i32, id: i32) -> bool {
    p: [2]f32 = at2(pl, id)
    result: bool
    for i in 0 ..< len(poly) {
        a, b: [2]f32 = at2(pl, poly[i]), at2(pl, poly[(i + 1) % len(poly)])
        if (a.y > p.y) != (b.y > p.y) && p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { result = !result }
    }
    return result
}

@(private="file")
cross2 :: proc(o, a, b: [2]f32) -> f32 {
    return (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
}

// Does the segment p..q run into the edge c..d (a proper crossing), or through the corner c?
@(private="file")
meets :: proc(pl: ^Plane2, tol: f32, p, q, c, d: i32) -> bool {
    if p == c || p == d || q == c || q == d { return false }
    a, b, e, f: [2]f32 = at2(pl, p), at2(pl, q), at2(pl, c), at2(pl, d)
    o1, o2, o3, o4: f32 = cross2(a, b, e), cross2(a, b, f), cross2(e, f, a), cross2(e, f, b)
    if o1 * o2 < 0 && o3 * o4 < 0 { return true }
    // a corner of the other edge on the segment
    length: f32 = linalg.length(b - a)
    if length == 0 { return false }
    s: f32 = linalg.dot(e - a, b - a) / (length * length)
    return s > 0 && s < 1 && abs(o1) / length < tol
}

@(private="file")
bridgeFree :: proc(pl: ^Plane2, tol: f32, comb, hole: []i32, all: []i32, starts, counts: []int, areas: []f32, nl: int, from, to: i32) -> bool {
    for i in 0 ..< len(comb) {
        if meets(pl, tol, from, to, comb[i], comb[(i + 1) % len(comb)]) { return false }
    }
    for h in 0 ..< nl {
        if areas[h] >= 0 { continue }
        ring: []i32 = all[starts[h]:starts[h] + counts[h]]
        for i in 0 ..< len(ring) {
            if meets(pl, tol, from, to, ring[i], ring[(i + 1) % len(ring)]) { return false }
        }
    }
    // inside the outline, not inside a hole: a chord across a notch crosses no edge but lies outside
    return midpointInside(pl, comb, hole, from, to)
}

// The middle of from..to lies inside the outline `comb` and outside the hole being bridged
@(private="file")
midpointInside :: proc(pl: ^Plane2, comb, hole: []i32, from, to: i32) -> bool {
    a, b: [2]f32 = at2(pl, from), at2(pl, to)
    mid: [2]f32 = (a + b) / 2
    inRing :: proc(pl: ^Plane2, ring: []i32, p: [2]f32) -> bool {
        result: bool
        for i in 0 ..< len(ring) {
            c, d: [2]f32 = at2(pl, ring[i]), at2(pl, ring[(i + 1) % len(ring)])
            if (c.y > p.y) != (d.y > p.y) && p.x < (d.x - c.x) * (p.y - c.y) / (d.y - c.y) + c.x { result = !result }
        }
        return result
    }
    return inRing(pl, comb, mid) && !inRing(pl, hole, mid)
}

// Merge the coplanar fragments of `triangles` (a boolean's output, or any closed mesh) into `out`; `tolerance` is the distance within which corners are one and a surface is flat
// (1e-4 for a mesh of a few units). `points` holds `MERGE_POINTS_PER_TRIANGLE` per triangle, `ints` `MergeIntsNeeded(count)`; both are scratch. Triangles that are alone in their plane are
// copied unchanged, a group that is not simple is copied as it was. False when the scratch is too small (nothing written) or `out` is full (the first triangles are in it).
CsgMeshMerge :: proc(triangles: []gm.Triangle, tolerance: f32, points: []vec3, ints: []i32, out: []gm.Triangle) -> (count: int, ok: bool) {
    n: int = len(triangles)
    if len(points) < n * MERGE_POINTS_PER_TRIANGLE || len(ints) < MergeIntsNeeded(n) || tolerance <= 0 { return 0, false }
    edge_cap: int = 8 * n + 64
    at: int
    carve :: proc(ints: []i32, at: ^int, size: int) -> []i32 {
        part: []i32 = ints[at^:at^ + size]
        at^ += size
        return part
    }
    ids: []i32 = carve(ints, &at, 3 * n)
    table: []i32 = carve(ints, &at, 8 * n + 1)
    keys: []i32 = carve(ints, &at, 4 * n)
    order: []i32 = carve(ints, &at, n)
    gv: []i32 = carve(ints, &at, 3 * n)
    edge_ints: []i32 = carve(ints, &at, 2 * edge_cap)
    flags: []i32 = carve(ints, &at, edge_cap)
    for i in 0 ..< len(table) { table[i] = 0 }

    used: int
    live: int
    for t in 0 ..< n {
        tri: gm.Triangle = triangles[t]
        a, b, c: i32 = weld(points, table, &used, tri.a, tolerance), weld(points, table, &used, tri.b, tolerance), weld(points, table, &used, tri.c, tolerance)
        ids[t * 3], ids[t * 3 + 1], ids[t * 3 + 2] = a, b, c
        if a == b || b == c || a == c { continue }
        pa, pb, pc: vec3 = points[a], points[b], points[c]
        normal: vec3 = linalg.cross(pb - pa, pc - pa)
        length: f32 = linalg.length(normal)
        if length < tolerance * tolerance { continue }
        normal /= length
        keys[t * 4] = i32(math.round(normal.x * 1e4))
        keys[t * 4 + 1] = i32(math.round(normal.y * 1e4))
        keys[t * 4 + 2] = i32(math.round(normal.z * 1e4))
        keys[t * 4 + 3] = i32(math.round(linalg.dot(normal, pa) / tolerance))
        order[live] = i32(t)
        live += 1
    }
    holder: Keys = {keys}
    slice.sort_by_with_data(order[:live], keysLess, &holder)

    m: Merge = {points = points, ids = ids, gv = gv, edges = slice.reinterpret([][2]i32, edge_ints), flags = flags, tol = tolerance, out = out}
    g: int
    for g < live {
        h: int = g + 1
        for h < live && sameKeys(keys, order[g], order[h]) { h += 1 }
        members: []i32 = order[g:h]
        start: int = m.count
        result: GroupResult = .FALLBACK
        if len(members) > 1 { result = mergeGroup(&m, members) }
        if result == .FULL { return m.count, false }
        if result == .FALLBACK {
            m.count = start
            for t in members { if !push(&m, triangles[t]) { return m.count, false } }
        }
        g = h
    }
    return m.count, true
}
