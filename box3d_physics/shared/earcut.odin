package box3d_shared

import "core:sync"
import "core:testing"

// Port of mapbox earcut.hpp (ISC license, Mapbox) as the Box3D samples use it: one polygon ring, indices out.
// Differences, all because of the memory rules: the nodes come from a caller provided pool and the triangles go into a caller provided
// slice (the C++ uses new and std::vector); holes (eliminateHoles) and the z-order hash (only for rings of more than 80 points, the C++
// switches it on at that size) are not ported, the samples triangulate small rings without holes.

EarcutNode :: struct {
    i: int,
    x: f64,
    y: f64,
    prev: ^EarcutNode,
    next: ^EarcutNode,
}

@(private="file")
EarcutState :: struct {
    pool: []EarcutNode,
    used: int,
    out: []u32,
    count: int,
}

// Triangulate `ring` (x, y of each point). Returns the number of indices written to `out` (3 per triangle), 0 when the ring
// is degenerate. `pool` needs ring length plus 2 nodes for each split of the ring (4 times the length is always enough).
Earcut :: proc(ring: [][2]f64, pool: []EarcutNode, out: []u32) -> int {
    state: EarcutState = {pool = pool, out = out}
    last: ^EarcutNode = earcutLinkedList(&state, ring, true)
    if last == nil || last.prev == last.next { return 0 }
    earcutLinked(&state, last, 0)
    return state.count
}

@(private="file")
earcutNewNode :: proc(state: ^EarcutState, i: int, x, y: f64) -> ^EarcutNode {
    assert(state.used < len(state.pool), "earcut node pool is too small")
    node: ^EarcutNode = &state.pool[state.used]
    state.used += 1
    node^ = {i = i, x = x, y = y}
    return node
}

@(private="file")
earcutInsertNode :: proc(state: ^EarcutState, i: int, x, y: f64, last: ^EarcutNode) -> ^EarcutNode {
    p: ^EarcutNode = earcutNewNode(state, i, x, y)
    if last == nil {
        p.prev = p
        p.next = p
    } else {
        p.next = last.next
        p.prev = last
        last.next.prev = p
        last.next = p
    }
    return p
}

@(private="file")
earcutRemoveNode :: proc(p: ^EarcutNode) {
    p.next.prev = p.prev
    p.prev.next = p.next
}

@(private="file")
earcutEquals :: proc(a, b: ^EarcutNode) -> bool {
    return a.x == b.x && a.y == b.y
}

// twice the signed area of the triangle p q r
@(private="file")
earcutArea :: proc(p, q, r: ^EarcutNode) -> f64 {
    return (q.y - p.y) * (r.x - q.x) - (q.x - p.x) * (r.y - q.y)
}

@(private="file")
earcutSign :: proc(value: f64) -> int {
    return int(0 < value) - int(value < 0)
}

@(private="file")
earcutLinkedList :: proc(state: ^EarcutState, ring: [][2]f64, clockwise: bool) -> ^EarcutNode {
    length: int = len(ring)
    sum: f64 = 0
    j: int = length - 1 if length > 0 else 0
    for i in 0 ..< length {
        sum += (ring[j].x - ring[i].x) * (ring[i].y + ring[j].y)
        j = i
    }

    last: ^EarcutNode
    if clockwise == (sum > 0) {
        for i in 0 ..< length {
            last = earcutInsertNode(state, i, ring[i].x, ring[i].y, last)
        }
    } else {
        for i := length - 1; i >= 0; i -= 1 {
            last = earcutInsertNode(state, i, ring[i].x, ring[i].y, last)
        }
    }

    if last != nil && earcutEquals(last, last.next) {
        earcutRemoveNode(last)
        last = last.next
    }
    return last
}

// Remove duplicate and collinear points
@(private="file")
earcutFilterPoints :: proc(start: ^EarcutNode, end_in: ^EarcutNode = nil) -> ^EarcutNode {
    if start == nil { return nil }
    end: ^EarcutNode = end_in if end_in != nil else start
    p: ^EarcutNode = start
    again: bool
    for {
        again = false
        if earcutEquals(p, p.next) || earcutArea(p.prev, p, p.next) == 0 {
            earcutRemoveNode(p)
            p = p.prev
            end = p
            if p == p.next { break }
            again = true
        } else {
            p = p.next
        }
        if !(again || p != end) { break }
    }
    return end
}

@(private="file")
earcutPush :: proc(state: ^EarcutState, a, b, c: ^EarcutNode) {
    assert(state.count + 3 <= len(state.out), "earcut output is too small")
    state.out[state.count] = u32(a.i)
    state.out[state.count + 1] = u32(b.i)
    state.out[state.count + 2] = u32(c.i)
    state.count += 3
}

@(private="file")
earcutLinked :: proc(state: ^EarcutState, ear_in: ^EarcutNode, pass: int) {
    ear: ^EarcutNode = ear_in
    if ear == nil { return }
    stop: ^EarcutNode = ear
    for ear.prev != ear.next {
        prev: ^EarcutNode = ear.prev
        next: ^EarcutNode = ear.next
        if earcutIsEar(ear) {
            earcutPush(state, prev, ear, next)
            earcutRemoveNode(ear)
            // skipping the next vertex leads to fewer sliver triangles
            ear = next.next
            stop = next.next
            continue
        }
        ear = next
        if ear == stop {
            if pass == 0 {
                earcutLinked(state, earcutFilterPoints(ear), 1)
            } else if pass == 1 {
                ear = earcutCureLocalIntersections(state, earcutFilterPoints(ear))
                earcutLinked(state, ear, 2)
            } else if pass == 2 {
                earcutSplit(state, ear)
            }
            break
        }
    }
}

@(private="file")
earcutIsEar :: proc(ear: ^EarcutNode) -> bool {
    a: ^EarcutNode = ear.prev
    b: ^EarcutNode = ear
    c: ^EarcutNode = ear.next
    if earcutArea(a, b, c) >= 0 { return false }  // reflex, can't be an ear
    p: ^EarcutNode = ear.next.next
    for p != ear.prev {
        if earcutPointInTriangle(a.x, a.y, b.x, b.y, c.x, c.y, p.x, p.y) && earcutArea(p.prev, p, p.next) >= 0 {
            return false
        }
        p = p.next
    }
    return true
}

@(private="file")
earcutPointInTriangle :: proc(ax, ay, bx, by, cx, cy, px, py: f64) -> bool {
    return (cx - px) * (ay - py) >= (ax - px) * (cy - py) &&
           (ax - px) * (by - py) >= (bx - px) * (ay - py) &&
           (bx - px) * (cy - py) >= (cx - px) * (by - py)
}

@(private="file")
earcutCureLocalIntersections :: proc(state: ^EarcutState, start_in: ^EarcutNode) -> ^EarcutNode {
    start: ^EarcutNode = start_in
    p: ^EarcutNode = start
    for {
        a: ^EarcutNode = p.prev
        b: ^EarcutNode = p.next.next
        if !earcutEquals(a, b) && earcutIntersects(a, p, p.next, b) && earcutLocallyInside(a, b) && earcutLocallyInside(b, a) {
            earcutPush(state, a, p, b)
            earcutRemoveNode(p)
            earcutRemoveNode(p.next)
            start = b
            p = b
        }
        p = p.next
        if p == start { break }
    }
    return earcutFilterPoints(p)
}

@(private="file")
earcutSplit :: proc(state: ^EarcutState, start: ^EarcutNode) {
    a: ^EarcutNode = start
    for {
        b: ^EarcutNode = a.next.next
        for b != a.prev {
            if a.i != b.i && earcutIsValidDiagonal(a, b) {
                c: ^EarcutNode = earcutSplitPolygon(state, a, b)
                a = earcutFilterPoints(a, a.next)
                c = earcutFilterPoints(c, c.next)
                earcutLinked(state, a, 0)
                earcutLinked(state, c, 0)
                return
            }
            b = b.next
        }
        a = a.next
        if a == start { break }
    }
}

@(private="file")
earcutIsValidDiagonal :: proc(a, b: ^EarcutNode) -> bool {
    return a.next.i != b.i && a.prev.i != b.i && !earcutIntersectsPolygon(a, b) &&
        ((earcutLocallyInside(a, b) && earcutLocallyInside(b, a) && earcutMiddleInside(a, b) &&
          (earcutArea(a.prev, a, b.prev) != 0 || earcutArea(a, b.prev, b) != 0)) ||
         (earcutEquals(a, b) && earcutArea(a.prev, a, a.next) > 0 && earcutArea(b.prev, b, b.next) > 0))
}

@(private="file")
earcutOnSegment :: proc(p, q, r: ^EarcutNode) -> bool {
    return q.x <= max(p.x, r.x) && q.x >= min(p.x, r.x) && q.y <= max(p.y, r.y) && q.y >= min(p.y, r.y)
}

@(private="file")
earcutIntersects :: proc(p1, q1, p2, q2: ^EarcutNode) -> bool {
    o1: int = earcutSign(earcutArea(p1, q1, p2))
    o2: int = earcutSign(earcutArea(p1, q1, q2))
    o3: int = earcutSign(earcutArea(p2, q2, p1))
    o4: int = earcutSign(earcutArea(p2, q2, q1))
    if o1 != o2 && o3 != o4 { return true }
    if o1 == 0 && earcutOnSegment(p1, p2, q1) { return true }
    if o2 == 0 && earcutOnSegment(p1, q2, q1) { return true }
    if o3 == 0 && earcutOnSegment(p2, p1, q2) { return true }
    if o4 == 0 && earcutOnSegment(p2, q1, q2) { return true }
    return false
}

@(private="file")
earcutIntersectsPolygon :: proc(a, b: ^EarcutNode) -> bool {
    p: ^EarcutNode = a
    for {
        if p.i != a.i && p.next.i != a.i && p.i != b.i && p.next.i != b.i && earcutIntersects(p, p.next, a, b) {
            return true
        }
        p = p.next
        if p == a { break }
    }
    return false
}

@(private="file")
earcutLocallyInside :: proc(a, b: ^EarcutNode) -> bool {
    if earcutArea(a.prev, a, a.next) < 0 {
        return earcutArea(a, b, a.next) >= 0 && earcutArea(a, a.prev, b) >= 0
    }
    return earcutArea(a, b, a.prev) < 0 || earcutArea(a, a.next, b) < 0
}

@(private="file")
earcutMiddleInside :: proc(a, b: ^EarcutNode) -> bool {
    p: ^EarcutNode = a
    inside: bool
    px: f64 = (a.x + b.x) / 2
    py: f64 = (a.y + b.y) / 2
    for {
        if ((p.y > py) != (p.next.y > py)) && p.next.y != p.y && (px < (p.next.x - p.x) * (py - p.y) / (p.next.y - p.y) + p.x) {
            inside = !inside
        }
        p = p.next
        if p == a { break }
    }
    return inside
}

// Link two polygon vertices with a bridge: splits the ring in two
@(private="file")
earcutSplitPolygon :: proc(state: ^EarcutState, a, b: ^EarcutNode) -> ^EarcutNode {
    a2: ^EarcutNode = earcutNewNode(state, a.i, a.x, a.y)
    b2: ^EarcutNode = earcutNewNode(state, b.i, b.x, b.y)
    an: ^EarcutNode = a.next
    bp: ^EarcutNode = b.prev

    a.next = b
    b.prev = a

    a2.next = an
    an.prev = a2

    b2.next = a2
    a2.prev = b2

    bp.next = b2
    b2.prev = bp
    return b2
}

// The triangles of an L shaped (non convex) ring cover exactly its area
@(test)
EarcutLShapeTest :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)
    ring: [6][2]f64 = {{0, 0}, {2, 0}, {2, 1}, {1, 1}, {1, 2}, {0, 2}}
    pool: [6 * 4]EarcutNode
    out: [12]u32
    count: int = Earcut(ring[:], pool[:], out[:])
    testing.expect_value(t, count, 12)
    area: f64 = 0
    for k := 0; k + 3 <= count; k += 3 {
        a: [2]f64 = ring[out[k]]
        b: [2]f64 = ring[out[k + 1]]
        c: [2]f64 = ring[out[k + 2]]
        area += abs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)) * 0.5
    }
    testing.expect(t, abs(area - 3) < 1e-9, "the triangles do not cover the ring")
}
