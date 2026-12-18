package heightmap

// What a game physics layer needs from the terrain next to its other colliders (octree, bsp3d, grid_collision3d, boxes): the same queries as `bsp3d` for every shape (sweep and slide of a
// sphere, a capsule and a box, a blocked test, rays), a bounding box for the broadphase, the triangles under a box for a narrowphase of its own, and a contact (normal, depth) for a
// solver. A world of many maps (tiles of an open world) is an array of `Heightmap` with their `origin`s: ask the tiles whose `HeightmapBounds` meet the shape's swept box and take the
// smallest `t`, the same way as with any other collider. All of it is exact against the surface the map defines (`geometry3d` does the triangle work); heights are not copied.

import "core:math"
import "core:math/linalg"
import geo "../geometry3d"

// The box around the whole surface (x and z from the footprint, y from the lowest to the highest sample): what a broadphase stores for the map
HeightmapBounds :: proc(map_: ^Heightmap) -> geo.Box {
    low, high := HeightmapExtent(map_)
    return {{low.x, map_.low, low.y}, {high.x, map_.high, high.y}}
}

// The cells whose footprint a box covers (clamped to the map), and false when the box is outside or wholly above the highest sample
@(private = "file")
cellsUnder :: proc(map_: ^Heightmap, box: geo.Box) -> (x0, x1, z0, z1: int, any: bool) {
    if box.min.y > map_.high { return }
    x0 = int(math.floor((box.min.x - map_.origin.x) / map_.cell))
    x1 = int(math.floor((box.max.x - map_.origin.x) / map_.cell))
    z0 = int(math.floor((box.min.z - map_.origin.y) / map_.cell))
    z1 = int(math.floor((box.max.z - map_.origin.y) / map_.cell))
    if x1 < 0 || z1 < 0 || x0 > map_.width - 2 || z0 > map_.depth - 2 { return }
    return max(x0, 0), min(x1, map_.width - 2), max(z0, 0), min(z1, map_.depth - 2), true
}

// The triangles of the surface that can meet a box (the cells under it that are not wholly below it), written to `out`; returns how many (it stops when `out` is full)
HeightmapTriangles :: proc(map_: ^Heightmap, box: geo.Box, out: []geo.Triangle) -> (count: int) {
    x0, x1, z0, z1, any := cellsUnder(map_, box)
    if !any { return }
    for iz in z0 ..= z1 {
        for ix in x0 ..= x1 {
            h00, h10, h01, h11 := corners(map_, ix, iz)
            if box.min.y > max(h00, h10, h01, h11) { continue }
            for triangle in cellTriangles(map_, ix, iz) {
                if count == len(out) { return }
                out[count] = triangle
                count += 1
            }
        }
    }
    return
}

// A point under the surface: outside the footprint there is no surface (the height there is the border's, but nothing is solid), so a tile answers only for its own columns
@(private = "package")
below :: proc(map_: ^Heightmap, p: vec3) -> bool {
    surface, inside := HeightmapHeight(map_, p.x, p.z)
    return inside && p.y < surface
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// blocked tests

HeightmapSphereBlocked :: proc(map_: ^Heightmap, centre: vec3, radius: f32) -> bool {
    if below(map_, centre) { return true }
    x0, x1, z0, z1, any := cellsUnder(map_, {centre - radius, centre + radius})
    if !any { return false }
    for iz in z0 ..= z1 {
        for ix in x0 ..= x1 {
            for triangle in cellTriangles(map_, ix, iz) {
                if geo.OverlapsSphereTriangle({centre, radius}, triangle) { return true }
            }
        }
    }
    return false
}

// A capsule (the segment `a` to `b`) overlaps the surface, or an end is under it
HeightmapCapsuleBlocked :: proc(map_: ^Heightmap, a, b: vec3, radius: f32) -> bool {
    if below(map_, a) || below(map_, b) { return true }
    x0, x1, z0, z1, any := cellsUnder(map_, geo.CapsuleBounds({a, b, radius}))
    if !any { return false }
    for iz in z0 ..= z1 {
        for ix in x0 ..= x1 {
            for triangle in cellTriangles(map_, ix, iz) {
                if geo.OverlapsCapsuleTriangle({a, b, radius}, triangle) { return true }
            }
        }
    }
    return false
}

// An axis aligned box overlaps the surface, or its centre is under it
HeightmapBoxBlocked :: proc(map_: ^Heightmap, box: geo.Box) -> bool {
    if below(map_, (box.min + box.max) * 0.5) { return true }
    x0, x1, z0, z1, any := cellsUnder(map_, box)
    if !any { return false }
    for iz in z0 ..= z1 {
        for ix in x0 ..= x1 {
            for triangle in cellTriangles(map_, ix, iz) {
                if geo.OverlapsBoxTriangle(box, triangle) { return true }
            }
        }
    }
    return false
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// contacts for a solver

// How deep a sphere sits in the surface: the deepest triangle. `normal` is the way out (from the ground toward the sphere), moving the sphere by `normal * depth` separates them
// (`geometry3d.Contact`'s convention with the ground as the first shape). A centre under the surface gets the surface normal and the depth to the surface plus the radius.
HeightmapSphereContact :: proc(map_: ^Heightmap, centre: vec3, radius: f32) -> (contact: geo.Contact, ok: bool) {
    if surface, inside := HeightmapHeight(map_, centre.x, centre.z); inside && centre.y < surface {
        return {HeightmapNormal(map_, centre.x, centre.z), surface - centre.y + radius}, true
    }
    x0, x1, z0, z1, any := cellsUnder(map_, {centre - radius, centre + radius})
    if !any { return }
    for iz in z0 ..= z1 {
        for ix in x0 ..= x1 {
            for triangle in cellTriangles(map_, ix, iz) {
                away: vec3 = centre - geo.ClosestTrianglePoint(triangle, centre)
                distance: f32 = linalg.length(away)
                if distance >= radius { continue }
                depth: f32 = radius - distance
                if !ok || depth > contact.depth {
                    n: vec3 = geo.TriangleNormal(triangle)
                    if n.y < 0 { n = -n }
                    contact, ok = {away / distance if distance > 1e-6 else n, depth}, true
                }
            }
        }
    }
    return
}

// The deepest contact of a capsule (the segment `a` to `b`): `geometry3d.PenetrationCapsuleTriangle` against the triangles under it, pushed out upward when the plate cuts it, and an
// end under the surface is lifted like a sphere centre. Exact: no sampling of the axis.
HeightmapCapsuleContact :: proc(map_: ^Heightmap, a, b: vec3, radius: f32) -> (contact: geo.Contact, ok: bool) {
    for end in ([2]vec3{a, b}) {
        if surface, inside := HeightmapHeight(map_, end.x, end.z); inside && end.y < surface {
            if h: geo.Contact = {HeightmapNormal(map_, end.x, end.z), surface - end.y + radius}; !ok || h.depth > contact.depth { contact, ok = h, true }
        }
    }
    x0, x1, z0, z1, any := cellsUnder(map_, geo.CapsuleBounds({a, b, radius}))
    if !any { return }
    for iz in z0 ..= z1 {
        for ix in x0 ..= x1 {
            for triangle in cellTriangles(map_, ix, iz) {
                if h, got := geo.PenetrationCapsuleTriangle({a, b, radius}, triangle, {0, 1, 0}); got && (!ok || h.depth > contact.depth) { contact, ok = h, true }
            }
        }
    }
    return
}

// The deepest contact of an oriented box (`geometry3d.PenetrationObbTriangle`, the plate's face pushes up). A centre under the surface is lifted until the box's lowest point is on it.
HeightmapBoxContact :: proc(map_: ^Heightmap, box: geo.Obb) -> (contact: geo.Contact, ok: bool) {
    if surface, inside := HeightmapHeight(map_, box.centre.x, box.centre.z); inside && box.centre.y < surface {
        reach: f32 = box.half.x * abs(box.axes[0].y) + box.half.y * abs(box.axes[1].y) + box.half.z * abs(box.axes[2].y)
        contact, ok = {HeightmapNormal(map_, box.centre.x, box.centre.z), surface - (box.centre.y - reach)}, true
    }
    x0, x1, z0, z1, any := cellsUnder(map_, geo.ObbBounds(box))
    if !any { return }
    for iz in z0 ..= z1 {
        for ix in x0 ..= x1 {
            for triangle in cellTriangles(map_, ix, iz) {
                if h, got := geo.PenetrationObbTriangle(box, triangle, {0, 1, 0}); got && (!ok || h.depth > contact.depth) { contact, ok = h, true }
            }
        }
    }
    return
}

// Pushes a capsule out of the ground: the deepest contact each round, up to 16 rounds. `a` and `b` move together; true when they moved.
HeightmapCapsuleResolve :: proc(map_: ^Heightmap, a, b: ^vec3, radius: f32) -> (moved: bool) {
    for _ in 0 ..< 16 {
        contact, ok := HeightmapCapsuleContact(map_, a^, b^, radius)
        if !ok { break }
        shift: vec3 = contact.normal * (contact.depth + 1e-5)
        a^ += shift
        b^ += shift
        moved = true
    }
    return
}

// The same for a box
HeightmapBoxResolve :: proc(map_: ^Heightmap, box: ^geo.Obb) -> (moved: bool) {
    for _ in 0 ..< 16 {
        contact, ok := HeightmapBoxContact(map_, box^)
        if !ok { break }
        box.centre += contact.normal * (contact.depth + 1e-5)
        moved = true
    }
    return
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// sweeps and slides

// The first contact of a capsule (the segment `a` to `b`, `radius`) moving by `delta`: `t` the fraction of `delta`, `point` on the surface, `normal` away from the ground. Exact
// (`geometry3d.SweepCapsuleTriangle`: end caps and sides against faces, edges and corners). An end under the surface is a hit at 0 with a zero normal.
HeightmapCapsuleSweep :: proc(map_: ^Heightmap, a, b: vec3, radius: f32, delta: vec3) -> (hit: geo.SweepHit, ok: bool) {
    if below(map_, a) { return {0, a, {}}, true }
    if below(map_, b) { return {0, b, {}}, true }
    bounds: geo.Box = geo.BoxMerge(geo.CapsuleBounds({a, b, radius}), geo.CapsuleBounds({a + delta, b + delta, radius}))
    x0, x1, z0, z1, any := cellsUnder(map_, bounds)
    if !any { return }
    for iz in z0 ..= z1 {
        for ix in x0 ..= x1 {
            h00, h10, h01, h11 := corners(map_, ix, iz)
            if bounds.min.y > max(h00, h10, h01, h11) { continue }
            for triangle in cellTriangles(map_, ix, iz) {
                // computed around the capsule's start: squared distances lose their precision far from the origin (see HeightmapSphereSweep)
                local: geo.Triangle = {triangle.a - a, triangle.b - a, triangle.c - a}
                if h, got := geo.SweepCapsuleTriangle({{}, b - a, radius}, delta, local); got && (!ok || h.t < hit.t) {
                    hit, ok = h, true
                    hit.point += a
                }
            }
        }
    }
    if ok && hit.normal.y < 0 { hit.normal = -hit.normal }
    return
}

// The first contact of a box (`geometry3d.Obb`, make one with `ObbFromBox`) moving by `delta`, it does not turn on the way. A centre under the surface is a hit at 0 with a zero normal;
// a box that overlaps a triangle at the start is stopped by it only when the move goes into it (the triangle's face normal, approximate near its edge).
HeightmapBoxSweep :: proc(map_: ^Heightmap, box: geo.Obb, delta: vec3) -> (hit: geo.SweepHit, ok: bool) {
    if below(map_, box.centre) { return {0, box.centre, {}}, true }
    bounds: geo.Box = geo.BoxMerge(geo.ObbBounds(box), geo.ObbBounds({box.centre + delta, box.half, box.axes}))
    x0, x1, z0, z1, any := cellsUnder(map_, bounds)
    if !any { return }
    local_box: geo.Obb = box
    local_box.centre = {}
    for iz in z0 ..= z1 {
        for ix in x0 ..= x1 {
            h00, h10, h01, h11 := corners(map_, ix, iz)
            if bounds.min.y > max(h00, h10, h01, h11) { continue }
            for triangle in cellTriangles(map_, ix, iz) {
                local: geo.Triangle = {triangle.a - box.centre, triangle.b - box.centre, triangle.c - box.centre}
                if h, got := geo.SweepObbTriangle(local_box, delta, local); got && (!ok || h.t < hit.t) {
                    hit, ok = h, true
                    hit.point += box.centre
                }
            }
        }
    }
    if ok && hit.normal.y < 0 { hit.normal = -hit.normal }
    return
}

// Moves a capsule by `delta` sliding along the ground (like `HeightmapSphereSlide`); gives how far it moved (`a` and `b` both move by it) and whether the ground touched it. The end is
// pushed out of the ground (`HeightmapCapsuleResolve`), so it never ends inside it.
HeightmapCapsuleSlide :: proc(map_: ^Heightmap, a, b: vec3, radius: f32, delta: vec3, iterations: int = 4) -> (moved: vec3, hit: bool) {
    remaining: vec3 = delta
    for _ in 0 ..< iterations {
        h, ok := HeightmapCapsuleSweep(map_, a + moved, b + moved, radius, remaining)
        if !ok {
            moved += remaining
            break
        }
        hit = true
        if h.normal == {} { return moved, true }
        moved += remaining * h.t + h.normal * HEIGHTMAP_SLIDE_SKIN
        remaining *= 1 - h.t
        remaining -= h.normal * linalg.dot(remaining, h.normal)
        if linalg.length2(remaining) < 1e-12 { break }
    }
    ra, rb: vec3 = a + moved, b + moved
    if HeightmapCapsuleResolve(map_, &ra, &rb, radius) {
        moved = ra - a
        hit = true
    }
    return moved, hit
}

// Moves a box by `delta` sliding along the ground; the end is pushed out of the ground (`HeightmapBoxResolve`) like the others.
HeightmapBoxSlide :: proc(map_: ^Heightmap, box: geo.Obb, delta: vec3, iterations: int = 4) -> (moved: vec3, hit: bool) {
    remaining: vec3 = delta
    for _ in 0 ..< iterations {
        moving: geo.Obb = box
        moving.centre += moved
        h, ok := HeightmapBoxSweep(map_, moving, remaining)
        if !ok {
            moved += remaining
            break
        }
        hit = true
        if h.normal == {} { return moved, true }
        moved += remaining * h.t + h.normal * HEIGHTMAP_SLIDE_SKIN
        remaining *= 1 - h.t
        remaining -= h.normal * linalg.dot(remaining, h.normal)
        if linalg.length2(remaining) < 1e-12 { break }
    }
    end: geo.Obb = box
    end.centre += moved
    if HeightmapBoxResolve(map_, &end) {
        moved = end.centre - box.centre
        hit = true
    }
    return moved, hit
}
