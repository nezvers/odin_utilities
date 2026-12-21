package isosurface3d

// A sphere or a capsule (a standing character) moving through the terrain: where it first touches the surface, and a slide along what it meets. It works on the
// field directly: the triangles of the cells around the path are made into the scratch the caller gives and every one is swept exactly (face, edge and corner contacts of
// `geometry3d.SweepSphereTriangle`), so there is no collider to keep in step with the edits: the call after a dig already sees the dig.
//
// The scratch must hold the triangles of the path's box (the box of the start and the end, grown by the radius): about 2 per surface cell, `IsoSurfaceTrianglesMax` of a
// box of that size is the safe size. When it is too small the answer is not trustworthy and `fit` is false.
//
// Many movers in one frame: make the triangles of the area once with `IsoSurfaceArea` (a box that holds every path) and give them to the `...Area...` forms, which then
// never touch the field except for the start-inside test. The area must be made after the frame's edits and cover each path grown by the radius.

import "core:math"
import "core:math/linalg"
import geo "../geometry3d"

SweepHit :: geo.SweepHit

// The edges whose triangles can touch a sphere of `radius` anywhere on the way from `centre` to `centre + delta`
sweepEdges :: proc(low, high: Vec3) -> Edges {
    return {
        {int(math.floor(low.x)) - 1, int(math.floor(low.y)) - 1, int(math.floor(low.z)) - 1},
        {int(math.floor(high.x)) + 2, int(math.floor(high.y)) + 2, int(math.floor(high.z)) + 2},
    }
}

// The triangles of the box `low` to `high` (sample units), for the `...Area...` forms. ok is false when `out` was too small.
IsoSurfaceArea :: proc(field: []f32, size: Vec3i, iso: f32, low, high: Vec3, out: []Triangle) -> (count: int, ok: bool) {
    return IsoSurfaceIn(field, size, iso, sweepEdges(low, high), out)
}

// A sphere is a capsule whose ends are the same point
@(private)
bodyBox :: proc(body: geo.Capsule, delta: Vec3) -> (low, high: Vec3) {
    low = linalg.min(linalg.min(body.a, body.b), linalg.min(body.a + delta, body.b + delta)) - body.radius
    high = linalg.max(linalg.max(body.a, body.b), linalg.max(body.a + delta, body.b + delta)) + body.radius
    return
}

@(private)
bodyInside :: proc(field: []f32, size: Vec3i, iso: f32, body: geo.Capsule) -> bool {
    // the centre line is checked at the ends and in steps of half a radius
    length: f32 = linalg.length(body.b - body.a)
    steps: int = max(1, int(math.ceil(length / max(body.radius * 0.5, 0.01))))
    for i in 0 ..= steps {
        if IsoSurfaceSolid(field, size, iso, body.a + (body.b - body.a) * (f32(i) / f32(steps))) { return true }
    }
    return false
}

@(private)
bodySweep :: proc(field: []f32, size: Vec3i, iso: f32, area: []Triangle, body: geo.Capsule, delta: Vec3) -> (hit: SweepHit, found: bool) {
    if bodyInside(field, size, iso, body) { return {0, body.a, {}}, true }
    best: SweepHit = {t = 2}
    sphere: bool = body.a == body.b
    for tri in area {
        h: SweepHit
        ok: bool
        if sphere { h, ok = geo.SweepSphereTriangle({body.a, body.radius}, delta, tri) } else { h, ok = geo.SweepCapsuleTriangle(body, delta, tri) }
        if ok && h.t < best.t { best = h }
    }
    if best.t > 1 { return {}, false }
    return best, true
}

@(private)
meshedSweep :: proc(field: []f32, size: Vec3i, iso: f32, body: geo.Capsule, delta: Vec3, scratch: []Triangle) -> (hit: SweepHit, found: bool, fit: bool) {
    low, high := bodyBox(body, delta)
    count: int
    count, fit = IsoSurfaceIn(field, size, iso, sweepEdges(low, high), scratch)
    if !fit { return {}, false, false }
    hit, found = bodySweep(field, size, iso, scratch[:count], body, delta)
    return hit, found, true
}

// The first contact of a sphere moving from `centre` to `centre + delta`. `t` is the fraction of `delta` where it touches (0 = already touching and moving into the surface, or
// inside the solid, where `normal` is zero), `point` is on the surface and `normal` points out of the solid, toward the sphere. found is false when the way is free.
IsoSurfaceSphereSweep :: proc(
    field: []f32, size: Vec3i, iso: f32, centre: Vec3, radius: f32, delta: Vec3, scratch: []Triangle,
) -> (hit: SweepHit, found: bool, fit: bool) {
    return meshedSweep(field, size, iso, {centre, centre, radius}, delta, scratch)
}

// The same for a capsule: the segment `a` to `b` grown by `radius` (a standing character: feet sphere at a, head sphere at b). A hit with the capsule already overlapping
// the surface gets the approximate start normal of `geometry3d.SweepCapsuleTriangle`.
IsoSurfaceCapsuleSweep :: proc(
    field: []f32, size: Vec3i, iso: f32, a, b: Vec3, radius: f32, delta: Vec3, scratch: []Triangle,
) -> (hit: SweepHit, found: bool, fit: bool) {
    return meshedSweep(field, size, iso, {a, b, radius}, delta, scratch)
}

// The sweep of a sphere or capsule (`a == b`) against the triangles of an area made by IsoSurfaceArea; the field is read for the start test only.
IsoSurfaceAreaSweep :: proc(field: []f32, size: Vec3i, iso: f32, area: []Triangle, a, b: Vec3, radius: f32, delta: Vec3) -> (hit: SweepHit, found: bool) {
    return bodySweep(field, size, iso, area, {a, b, radius}, delta)
}

@(private)
bodySlide :: proc(
    field: []f32, size: Vec3i, iso: f32, area: []Triangle, use_area: bool, body: geo.Capsule, delta: Vec3, scratch: []Triangle, iterations: int,
) -> (offset: Vec3, hit: bool, fit: bool) {
    SKIN :: f32(1e-3)
    remaining: Vec3 = delta
    moving: geo.Capsule = body
    for _ in 0 ..< iterations {
        h: SweepHit
        found: bool
        if use_area {
            h, found = bodySweep(field, size, iso, area, moving, remaining)
        } else {
            ok: bool
            h, found, ok = meshedSweep(field, size, iso, moving, remaining, scratch)
            if !ok { return moving.a - body.a, hit, false }
        }
        if !found {
            return moving.a + remaining - body.a, hit, true
        }
        hit = true
        if h.normal == {} { return moving.a - body.a, true, true }
        step: Vec3 = remaining * h.t + h.normal * SKIN
        moving.a += step
        moving.b += step
        remaining *= 1 - h.t
        remaining -= h.normal * linalg.dot(remaining, h.normal)
        if linalg.length2(remaining) < 1e-12 { break }
    }
    return moving.a - body.a, hit, true
}

// Moves the sphere by `delta` and slides along the surfaces it meets: what is left of the move after a hit loses its part into the surface, up to `iterations` times. Returns the
// new centre and whether anything was hit. A sphere that starts inside the solid does not move.
IsoSurfaceSphereSlide :: proc(
    field: []f32, size: Vec3i, iso: f32, centre: Vec3, radius: f32, delta: Vec3, scratch: []Triangle, iterations: int = 4,
) -> (position: Vec3, hit: bool, fit: bool) {
    moved: Vec3
    moved, hit, fit = bodySlide(field, size, iso, nil, false, {centre, centre, radius}, delta, scratch, iterations)
    return centre + moved, hit, fit
}

// The same for a capsule; returns how far it moved (add it to both ends).
IsoSurfaceCapsuleSlide :: proc(
    field: []f32, size: Vec3i, iso: f32, a, b: Vec3, radius: f32, delta: Vec3, scratch: []Triangle, iterations: int = 4,
) -> (moved: Vec3, hit: bool, fit: bool) {
    return bodySlide(field, size, iso, nil, false, {a, b, radius}, delta, scratch, iterations)
}

// The slide of a sphere or capsule (`a == b`) against a prepared area: returns how far it moved. `area` must cover the whole slide (the move grown by the radius).
IsoSurfaceAreaSlide :: proc(
    field: []f32, size: Vec3i, iso: f32, area: []Triangle, a, b: Vec3, radius: f32, delta: Vec3, iterations: int = 4,
) -> (moved: Vec3, hit: bool) {
    moved, hit, _ = bodySlide(field, size, iso, area, true, {a, b, radius}, delta, nil, iterations)
    return
}

// Settings of a walking character
Walk :: struct {
    up:          Vec3,       // unit length: the direction away from the ground
    step_height: f32,        // the highest ledge it climbs
    snap:        f32,        // how far below its feet it still counts as standing (walking downhill keeps contact)
    min_ground:  f32,        // the least dot(normal, up) of ground it can stand on (0.7: slopes up to about 45 degrees)
}

// One walking step of a capsule: raise by the step height, slide along the ground by `move` (its part along `up` is dropped), then come back down by the step height plus the
// snap distance onto what is there. That climbs ledges up to the step height and follows a slope down. Returns how far the capsule moved (add it to both ends) and whether it
// stands on ground it can stand on (a slope steeper than `min_ground` is not stood on: the capsule comes back down only as far as the raise, and gravity is yours to add as a
// separate move). A wall higher than the step height blocks, a lower one is stepped onto.
IsoSurfaceCapsuleWalk :: proc(
    field: []f32, size: Vec3i, iso: f32, a, b: Vec3, radius: f32, move: Vec3, walk: Walk, scratch: []Triangle,
) -> (moved: Vec3, grounded: bool, fit: bool) {
    flat: Vec3 = move - walk.up * linalg.dot(move, walk.up)
    raised: Vec3
    raised_hit: bool
    raised, raised_hit, fit = IsoSurfaceCapsuleSlide(field, size, iso, a, b, radius, walk.up * walk.step_height, scratch, 1)
    if !fit { return {}, false, false }
    _ = raised_hit
    start: Vec3 = raised
    across: Vec3
    across, _, fit = IsoSurfaceCapsuleSlide(field, size, iso, a + start, b + start, radius, flat, scratch)
    if !fit { return {}, false, false }
    start += across
    down: Vec3 = -walk.up * (walk.step_height + walk.snap)
    // a wall that the capsule leans on can catch the descent (the surface is never exactly vertical): a hit on ground it cannot stand on pushes it off a little and the descent goes on
    for _ in 0 ..< 3 {
        h, found, ok := IsoSurfaceCapsuleSweep(field, size, iso, a + start, b + start, radius, down, scratch)
        if !ok { return {}, false, false }
        if !found { break }
        if h.normal != {} && linalg.dot(h.normal, walk.up) >= walk.min_ground {
            return start + down * h.t, true, true
        }
        if h.normal == {} { break }
        start += down * h.t + h.normal * 0.02
        down *= 1 - h.t
    }
    // no ground to stand on: back down by the raise only
    return start - walk.up * walk.step_height, false, true
}
