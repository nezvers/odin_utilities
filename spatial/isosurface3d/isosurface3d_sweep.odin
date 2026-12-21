package isosurface3d

// A sphere moving through the terrain: where it first touches the surface, and a slide along what it meets (a character or a ball on editable ground). It works on the
// field directly: the triangles of the cells around the path are made into the scratch the caller gives and every one is swept exactly (face, edge and corner contacts of
// `geometry3d.SweepSphereTriangle`), so there is no collider to keep in step with the edits: the call after a dig already sees the dig.
//
// The scratch must hold the triangles of the path's box (the box of the start and the end, grown by the radius): about 2 per surface cell, `IsoSurfaceTrianglesMax` of a
// box of that size is the safe size. When it is too small the answer is not trustworthy and `fit` is false.

import "core:math"
import "core:math/linalg"
import geo "../geometry3d"

SweepHit :: geo.SweepHit

// The edges whose triangles can touch a sphere of `radius` anywhere on the way from `centre` to `centre + delta`
sweepEdges :: proc(centre: Vec3, radius: f32, delta: Vec3) -> Edges {
    low: Vec3 = linalg.min(centre, centre + delta) - radius
    high: Vec3 = linalg.max(centre, centre + delta) + radius
    return {
        {int(math.floor(low.x)) - 1, int(math.floor(low.y)) - 1, int(math.floor(low.z)) - 1},
        {int(math.floor(high.x)) + 2, int(math.floor(high.y)) + 2, int(math.floor(high.z)) + 2},
    }
}

// The first contact of a sphere moving from `centre` to `centre + delta`. `t` is the fraction of `delta` where it touches (0 = already touching and moving into the surface, or
// inside the solid, where `normal` is zero), `point` is on the surface and `normal` points out of the solid, toward the sphere. found is false when the way is free.
IsoSurfaceSphereSweep :: proc(
    field: []f32, size: Vec3i, iso: f32, centre: Vec3, radius: f32, delta: Vec3, scratch: []Triangle,
) -> (hit: SweepHit, found: bool, fit: bool) {
    if IsoSurfaceSolid(field, size, iso, centre) { return {0, centre, {}}, true, true }
    count: int
    count, fit = IsoSurfaceIn(field, size, iso, sweepEdges(centre, radius, delta), scratch)
    if !fit { return {}, false, false }
    best: SweepHit = {t = 2}
    for tri in scratch[:count] {
        h, ok := geo.SweepSphereTriangle({centre, radius}, delta, tri)
        if ok && h.t < best.t { best = h }
    }
    if best.t > 1 { return {}, false, true }
    return best, true, true
}

// Moves the sphere by `delta` and slides along the surfaces it meets: what is left of the move after a hit loses its part into the surface, up to `iterations` times. Returns the
// new centre and whether anything was hit. A sphere that starts inside the solid does not move.
IsoSurfaceSphereSlide :: proc(
    field: []f32, size: Vec3i, iso: f32, centre: Vec3, radius: f32, delta: Vec3, scratch: []Triangle, iterations: int = 4,
) -> (position: Vec3, hit: bool, fit: bool) {
    SKIN :: f32(1e-3)
    position = centre
    remaining: Vec3 = delta
    for _ in 0 ..< iterations {
        h, found, ok := IsoSurfaceSphereSweep(field, size, iso, position, radius, remaining, scratch)
        if !ok { return position, hit, false }
        if !found { return position + remaining, hit, true }
        hit = true
        if h.normal == {} { return position, true, true }
        position += remaining * h.t + h.normal * SKIN
        remaining *= 1 - h.t
        remaining -= h.normal * linalg.dot(remaining, h.normal)
        if linalg.length2(remaining) < 1e-12 { break }
    }
    return position, hit, true
}
