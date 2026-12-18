package heightmap

import "core:math"
import "core:math/linalg"
import geo "../geometry3d"

// A height field: a grid of heights over the x/z plane, y is up. Every grid cell is two triangles split along the diagonal from its (0, 0) corner to its (1, 1) corner, and every query
// (height, normal, ray) answers for exactly those triangles, so a ball resting on `HeightmapHeight` and a ray cast agree. Nothing is allocated: the caller gives the heights.
//
// Limits: one resolution and one cell size for the whole map (no levels of detail, no holes), an edge of the map is a wall of no height (queries outside clamp to the border, a
// ray outside the map's footprint misses), heights written straight into `heights` need `HeightmapRefresh` before the next ray cast.

vec3 :: geo.vec3

Heightmap :: struct {
    heights: []f32,    // row after row: sample (ix, iz) is heights[iz * width + ix]
    width:   int,      // samples along x (at least 2)
    depth:   int,      // samples along z (at least 2)
    cell:    f32,      // distance between two samples
    origin:  [2]f32,   // x and z of sample (0, 0)
    low:     f32,      // the lowest and the highest sample, kept by HeightmapRefresh (a ray cast uses them to skip the empty space)
    high:    f32,
}

// A map over heights that already hold values (a noise grid written by the caller): they stay as they are
HeightmapView :: proc(map_: ^Heightmap, heights: []f32, width, depth: int, cell: f32, origin: [2]f32 = {}) {
    assert(width >= 2 && depth >= 2 && cell > 0)
    assert(len(heights) >= width * depth)
    map_^ = {heights = heights[:width * depth], width = width, depth = depth, cell = cell, origin = origin}
    HeightmapRefresh(map_)
}

// A map of width x depth samples over `heights` (which must hold that many), all at height 0
HeightmapInit :: proc(map_: ^Heightmap, heights: []f32, width, depth: int, cell: f32, origin: [2]f32 = {}) {
    for i in 0 ..< min(len(heights), width * depth) { heights[i] = 0 }
    HeightmapView(map_, heights, width, depth, cell, origin)
}

// The world rectangle the map covers: x and z of the first sample and of the last
HeightmapExtent :: proc(map_: ^Heightmap) -> (min, max: [2]f32) {
    min = map_.origin
    max = map_.origin + {f32(map_.width - 1), f32(map_.depth - 1)} * map_.cell
    return
}

// A sample by index; an index outside the map is clamped to the border
HeightmapAt :: proc(map_: ^Heightmap, ix, iz: int) -> f32 {
    return map_.heights[clamp(iz, 0, map_.depth - 1) * map_.width + clamp(ix, 0, map_.width - 1)]
}

// Finds the lowest and the highest sample again: call it after changing `heights` directly (the procs of this file that change heights do it themselves)
HeightmapRefresh :: proc(map_: ^Heightmap) {
    map_.low, map_.high = math.F32_MAX, -math.F32_MAX
    for h in map_.heights {
        map_.low, map_.high = min(map_.low, h), max(map_.high, h)
    }
}

HeightmapSet :: proc(map_: ^Heightmap, ix, iz: int, height: f32) {
    assert(ix >= 0 && ix < map_.width && iz >= 0 && iz < map_.depth)
    map_.heights[iz * map_.width + ix] = height
    map_.low, map_.high = min(map_.low, height), max(map_.high, height)
}

// Moves and stretches the heights so the lowest becomes `low` and the highest `high` (a flat map becomes `low`)
HeightmapRange :: proc(map_: ^Heightmap, low, high: f32) {
    HeightmapRefresh(map_)
    span: f32 = map_.high - map_.low
    for &h in map_.heights { h = low if span <= 0 else low + (h - map_.low) / span * (high - low) }
    HeightmapRefresh(map_)
}

// The cell under a point and where in it the point is (u along x, v along z, both 0 .. 1); a point outside the map is clamped to the border cell
@(private = "file")
locate :: proc(map_: ^Heightmap, x, z: f32) -> (ix, iz: int, u, v: f32, inside: bool) {
    gx: f32 = (x - map_.origin.x) / map_.cell
    gz: f32 = (z - map_.origin.y) / map_.cell
    inside = gx >= 0 && gz >= 0 && gx <= f32(map_.width - 1) && gz <= f32(map_.depth - 1)
    gx = clamp(gx, 0, f32(map_.width - 1))
    gz = clamp(gz, 0, f32(map_.depth - 1))
    ix = min(int(gx), map_.width - 2)
    iz = min(int(gz), map_.depth - 2)
    return ix, iz, gx - f32(ix), gz - f32(iz), inside
}

// The four corner heights of a cell: h00, h10 (next along x), h01 (next along z), h11
@(private = "file")
corners :: proc(map_: ^Heightmap, ix, iz: int) -> (h00, h10, h01, h11: f32) {
    row: int = iz * map_.width + ix
    return map_.heights[row], map_.heights[row + 1], map_.heights[row + map_.width], map_.heights[row + map_.width + 1]
}

// The height of the surface at (x, z); `inside` is false when the point is off the map (the height is then that of the nearest border point)
HeightmapHeight :: proc(map_: ^Heightmap, x, z: f32) -> (height: f32, inside: bool) {
    ix, iz, u, v, in_map := locate(map_, x, z)
    h00, h10, h01, h11 := corners(map_, ix, iz)
    if u >= v {
        height = h00 + u * (h10 - h00) + v * (h11 - h10)
    } else {
        height = h00 + u * (h11 - h01) + v * (h01 - h00)
    }
    return height, in_map
}

// The unit normal of the triangle under (x, z), pointing up
HeightmapNormal :: proc(map_: ^Heightmap, x, z: f32) -> vec3 {
    ix, iz, u, v, _ := locate(map_, x, z)
    h00, h10, h01, h11 := corners(map_, ix, iz)
    // the slope along x and along z of that triangle, per cell
    dx, dz: f32
    if u >= v {
        dx, dz = h10 - h00, h11 - h10
    } else {
        dx, dz = h11 - h01, h01 - h00
    }
    return linalg.normalize(vec3{-dx / map_.cell, 1, -dz / map_.cell})
}

// The angle between the surface and the flat ground under (x, z): 0 flat, pi / 2 upright
HeightmapSlope :: proc(map_: ^Heightmap, x, z: f32) -> f32 {
    return math.acos(clamp(HeightmapNormal(map_, x, z).y, -1, 1))
}

// The lowest and the highest point of the surface over a world rectangle (the samples around it count: the surface between them is flat triangles, so this is exact)
HeightmapRegionBounds :: proc(map_: ^Heightmap, min_xz, max_xz: [2]f32) -> (low, high: f32) {
    x0: int = int(math.floor((min_xz.x - map_.origin.x) / map_.cell))
    x1: int = int(math.ceil((max_xz.x - map_.origin.x) / map_.cell))
    z0: int = int(math.floor((min_xz.y - map_.origin.y) / map_.cell))
    z1: int = int(math.ceil((max_xz.y - map_.origin.y) / map_.cell))
    low, high = math.F32_MAX, -math.F32_MAX
    for iz in clamp(z0, 0, map_.depth - 1) ..= clamp(z1, 0, map_.depth - 1) {
        for ix in clamp(x0, 0, map_.width - 1) ..= clamp(x1, 0, map_.width - 1) {
            h: f32 = map_.heights[iz * map_.width + ix]
            low, high = min(low, h), max(high, h)
        }
    }
    return
}

// The two triangles of a cell in world coordinates
@(private = "package")
cellTriangles :: proc(map_: ^Heightmap, ix, iz: int) -> [2]geo.Triangle {
    h00, h10, h01, h11 := corners(map_, ix, iz)
    x0: f32 = map_.origin.x + f32(ix) * map_.cell
    z0: f32 = map_.origin.y + f32(iz) * map_.cell
    x1, z1: f32 = x0 + map_.cell, z0 + map_.cell
    return {
        {{x0, h00, z0}, {x0, h01, z1}, {x1, h11, z1}},
        {{x0, h00, z0}, {x1, h11, z1}, {x1, h10, z0}},
    }
}

// The first point of the surface that the ray meets within `max_distance`; the normal points up. A ray that starts below the surface hits it from underneath.
// It walks the cells the ray crosses (grid traversal of Amanatides and Woo) and tests a cell's two triangles only when the ray's height range over the cell meets the cell's.
HeightmapRaycast :: proc(map_: ^Heightmap, ray: geo.Ray, max_distance: f32 = math.F32_MAX) -> (hit: geo.Hit, ok: bool) {
    // the ray in cell units, clipped to the box of the map
    origin: vec3 = {(ray.origin.x - map_.origin.x) / map_.cell, ray.origin.y, (ray.origin.z - map_.origin.y) / map_.cell}
    direction: vec3 = {ray.direction.x / map_.cell, ray.direction.y, ray.direction.z / map_.cell}
    box_low: vec3 = {0, map_.low, 0}
    box_high: vec3 = {f32(map_.width - 1), map_.high, f32(map_.depth - 1)}
    t_in, t_out: f32 = 0, max_distance
    for axis in 0 ..< 3 {
        if abs(direction[axis]) < 1e-12 {
            if origin[axis] < box_low[axis] || origin[axis] > box_high[axis] { return }
            continue
        }
        a: f32 = (box_low[axis] - origin[axis]) / direction[axis]
        b: f32 = (box_high[axis] - origin[axis]) / direction[axis]
        t_in, t_out = max(t_in, min(a, b)), min(t_out, max(a, b))
    }
    if t_in > t_out { return }

    start: vec3 = origin + direction * t_in
    ix: int = clamp(int(math.floor(start.x)), 0, map_.width - 2)
    iz: int = clamp(int(math.floor(start.z)), 0, map_.depth - 2)
    step_x: int = 1 if direction.x > 0 else -1
    step_z: int = 1 if direction.z > 0 else -1
    // the ray parameter at which it leaves the current cell along x and along z, and how much one whole cell adds
    next_x: f32 = math.INF_F32
    next_z: f32 = math.INF_F32
    delta_x: f32 = math.INF_F32
    delta_z: f32 = math.INF_F32
    if abs(direction.x) > 1e-12 {
        delta_x = 1 / abs(direction.x)
        next_x = (f32(ix + (1 if step_x > 0 else 0)) - origin.x) / direction.x
    }
    if abs(direction.z) > 1e-12 {
        delta_z = 1 / abs(direction.z)
        next_z = (f32(iz + (1 if step_z > 0 else 0)) - origin.z) / direction.z
    }
    t: f32 = t_in
    for t <= t_out {
        t_exit: f32 = min(next_x, next_z, t_out)
        h00, h10, h01, h11 := corners(map_, ix, iz)
        cell_low: f32 = min(h00, h10, h01, h11)
        cell_high: f32 = max(h00, h10, h01, h11)
        y0: f32 = origin.y + direction.y * t
        y1: f32 = origin.y + direction.y * t_exit
        // a little slack: the clip and the traversal are rounded, the triangles decide
        slack: f32 = 1e-3 * max(1, abs(cell_high - cell_low))
        if min(y0, y1) <= cell_high + slack && max(y0, y1) >= cell_low - slack {
            triangles: [2]geo.Triangle = cellTriangles(map_, ix, iz)
            best: geo.Hit
            found: bool
            for triangle in triangles {
                if h, got := geo.RaycastTriangle(ray, triangle, max_distance); got && (!found || h.t < best.t) {
                    best, found = h, true
                }
            }
            if found {
                if best.normal.y < 0 { best.normal = -best.normal }
                return best, true
            }
        }
        if t_exit >= t_out { break }
        t = t_exit
        if next_x < next_z {
            ix += step_x
            next_x += delta_x
        } else {
            iz += step_z
            next_z += delta_z
        }
        if ix < 0 || ix > map_.width - 2 || iz < 0 || iz > map_.depth - 2 { break }
    }
    return
}

// Is the straight line from a to b clear of the surface?
HeightmapLineOfSight :: proc(map_: ^Heightmap, a, b: vec3) -> bool {
    d: vec3 = b - a
    length: f32 = linalg.length(d)
    if length < 1e-6 { return true }
    _, hit := HeightmapRaycast(map_, {a, d / length}, length * (1 - 1e-5))
    return !hit
}

// Pushes a sphere that dips into the surface out along the way the surface leads (the closest point of the triangles around it): true when it moved. A sphere centre below the
// surface is lifted onto it first. Several overlapping triangles are resolved one after another, up to 64 rounds, the deepest dent each time, which settles a sphere in a valley.
HeightmapResolveSphere :: proc(map_: ^Heightmap, centre: ^vec3, radius: f32) -> (moved: bool) {
    // a centre inside the ground is lifted onto the surface first: the push below only knows the side of a triangle's plane
    if surface, _ := HeightmapHeight(map_, centre.x, centre.z); centre.y < surface {
        centre.y = surface
        moved = true
    }
    reach: int = int(math.ceil(radius / map_.cell))
    for _ in 0 ..< 64 {
        ix, iz, _, _, _ := locate(map_, centre.x, centre.z)
        // the deepest dent first: pushing out of it often frees the others, and the next round looks again
        deepest: f32 = 0
        push: vec3
        for dz in -reach ..= reach {
            for dx in -reach ..= reach {
                cx, cz: int = ix + dx, iz + dz
                if cx < 0 || cz < 0 || cx > map_.width - 2 || cz > map_.depth - 2 { continue }
                for triangle in cellTriangles(map_, cx, cz) {
                    n: vec3 = linalg.normalize0(linalg.cross(triangle.c - triangle.a, triangle.b - triangle.a))
                    if n.y < 0 { n = -n }
                    nearest: vec3 = geo.ClosestTrianglePoint(triangle, centre^)
                    away: vec3 = centre^ - nearest
                    distance: f32 = linalg.length(away)
                    if distance >= radius - 1e-5 { continue }
                    // under the triangle's plane the way out is the normal, else the way the centre already leads
                    below: bool = linalg.dot(centre^ - triangle.a, n) < 0
                    direction: vec3 = n if below || distance < 1e-6 else away / distance
                    target: vec3 = nearest + direction * radius
                    if dent := radius - distance; dent > deepest {
                        deepest, push = dent, target
                    }
                }
            }
        }
        if deepest == 0 { break }
        centre^ = push
        moved = true
    }
    return
}

// Thermal erosion: material slides from a cell to a lower neighbour while the drop between them is steeper than `talus` (height per cell step), `strength` (0 .. 0.5) of the
// excess per neighbour and round. `scratch` must hold as many floats as the map; the four sided neighbourhood keeps the total height unchanged.
HeightmapErode :: proc(map_: ^Heightmap, scratch: []f32, rounds: int, talus: f32, strength: f32 = 0.25) {
    assert(len(scratch) >= len(map_.heights))
    limit: f32 = talus * map_.cell
    for _ in 0 ..< rounds {
        for i in 0 ..< len(map_.heights) { scratch[i] = 0 }
        for iz in 0 ..< map_.depth {
            for ix in 0 ..< map_.width {
                here: int = iz * map_.width + ix
                h: f32 = map_.heights[here]
                for offset in ([4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) {
                    nx, nz: int = ix + offset.x, iz + offset.y
                    if nx < 0 || nz < 0 || nx >= map_.width || nz >= map_.depth { continue }
                    there: int = nz * map_.width + nx
                    drop: f32 = h - map_.heights[there]
                    if drop > limit {
                        moving: f32 = (drop - limit) * strength
                        scratch[here] -= moving
                        scratch[there] += moving
                    }
                }
            }
        }
        for i in 0 ..< len(map_.heights) { map_.heights[i] += scratch[i] }
    }
    HeightmapRefresh(map_)
}

// The first touch of a sphere (centre, radius) moving by `delta` over the surface: `t` is the fraction of `delta`, `point` the touching point on the surface, `normal` points away from
// the ground (up on a floor). Faces, edges and corners are exact (each is `geometry3d.SweepSphereTriangle`); only the cells under the sphere's path are looked at. A centre below the surface
// is inside the ground: a hit at 0 with a zero normal. A sphere that already touches only hits when the move goes into the ground.
HeightmapSphereSweep :: proc(map_: ^Heightmap, centre: vec3, radius: f32, delta: vec3) -> (hit: geo.SweepHit, ok: bool) {
    if surface, _ := HeightmapHeight(map_, centre.x, centre.z); centre.y < surface { return {0, centre, {}}, true }
    low: [2]f32 = {min(centre.x, centre.x + delta.x) - radius, min(centre.z, centre.z + delta.z) - radius}
    high: [2]f32 = {max(centre.x, centre.x + delta.x) + radius, max(centre.z, centre.z + delta.z) + radius}
    x0: int = clamp(int(math.floor((low.x - map_.origin.x) / map_.cell)), 0, map_.width - 2)
    x1: int = clamp(int(math.floor((high.x - map_.origin.x) / map_.cell)), 0, map_.width - 2)
    z0: int = clamp(int(math.floor((low.y - map_.origin.y) / map_.cell)), 0, map_.depth - 2)
    z1: int = clamp(int(math.floor((high.y - map_.origin.y) / map_.cell)), 0, map_.depth - 2)
    // the cells the box covers, skipped when they lie entirely below the lowest point of the sphere's path
    path_low: f32 = min(centre.y, centre.y + delta.y) - radius
    for iz in z0 ..= z1 {
        for ix in x0 ..= x1 {
            h00, h10, h01, h11 := corners(map_, ix, iz)
            if path_low > max(h00, h10, h01, h11) { continue }
            for triangle in cellTriangles(map_, ix, iz) {
                // computed around the sphere's start: the sweep squares distances, and at a few kilometres from the origin a float cannot hold them (a hit was missed at x = 2000)
                local: geo.Triangle = {triangle.a - centre, triangle.b - centre, triangle.c - centre}
                if h, got := geo.SweepSphereTriangle({{}, radius}, delta, local); got && (!ok || h.t < hit.t) {
                    hit, ok = h, true
                    hit.point += centre
                }
            }
        }
    }
    if ok && hit.normal.y < 0 { hit.normal = -hit.normal }
    return
}

// How far a slide keeps off the surface it touched, so the next sweep does not start in contact
HEIGHTMAP_SLIDE_SKIN :: 1e-4

// Moves a sphere by `delta` and slides along the ground it meets: what is left of the move after a hit loses its part into the surface, up to `iterations` times. Gives the new
// centre and whether the ground stopped it at all. Where a slide runs along one triangle into the crease of the next the sweeps can leave the sphere a little inside (a sweep of a
// sphere that already touches ignores a surface it only moves along), so the end is pushed out with `HeightmapResolveSphere`: the result never dips into the ground.
HeightmapSphereSlide :: proc(map_: ^Heightmap, centre: vec3, radius: f32, delta: vec3, iterations: int = 4) -> (position: vec3, hit: bool) {
    position = centre
    remaining: vec3 = delta
    for _ in 0 ..< iterations {
        h, ok := HeightmapSphereSweep(map_, position, radius, remaining)
        if !ok {
            position += remaining
            break
        }
        hit = true
        if h.normal == {} { return position, true }
        position += remaining * h.t + h.normal * HEIGHTMAP_SLIDE_SKIN
        remaining *= 1 - h.t
        remaining -= h.normal * linalg.dot(remaining, h.normal)
        if linalg.length2(remaining) < 1e-12 { break }
    }
    if HeightmapResolveSphere(map_, &position, radius) { hit = true }
    return position, hit
}

// A vertical capsule (feet point, radius, total height) is stood in for by spheres of that radius a radius apart along its axis, bottom and top included. For a height field that is
// enough: the ground only reaches the capsule from below and the side, and between two spheres a radius apart the surface can dip into the capsule by at most radius * (1 - sqrt(0.75)),
// 13 % of the radius (a sharp ridge poking in between the spheres). The count is `HeightmapCapsuleSpheres`, the centre of sphere `k` `HeightmapCapsuleCentre`.
HeightmapCapsuleSpheres :: proc(radius, height: f32) -> int {
    assert(height >= 2 * radius)
    return max(2, int(math.ceil((height - 2 * radius) / radius)) + 1)
}

HeightmapCapsuleCentre :: proc(foot: vec3, radius, height: f32, k: int) -> vec3 {
    count: int = HeightmapCapsuleSpheres(radius, height)
    return foot + {0, radius + (height - 2 * radius) * f32(k) / f32(count - 1), 0}
}

// Pushes a capsule out of the ground, sphere by sphere (`HeightmapResolveSphere`), a few rounds: true when it moved. Returns the new feet point through `foot`.
HeightmapCapsuleResolve :: proc(map_: ^Heightmap, foot: ^vec3, radius, height: f32) -> (moved: bool) {
    count: int = HeightmapCapsuleSpheres(radius, height)
    for _ in 0 ..< 8 {
        changed: bool
        for k in 0 ..< count {
            centre: vec3 = HeightmapCapsuleCentre(foot^, radius, height, k)
            before: vec3 = centre
            if HeightmapResolveSphere(map_, &centre, radius) {
                foot^ += centre - before
                changed, moved = true, true
            }
        }
        if !changed { break }
    }
    return
}

// The first touch of a capsule moving by `delta`: the smallest of the sweeps of its spheres (`HeightmapSphereSweep`), `t` a fraction of `delta`, `normal` away from the ground.
HeightmapCapsuleSweep :: proc(map_: ^Heightmap, foot: vec3, radius, height: f32, delta: vec3) -> (hit: geo.SweepHit, ok: bool) {
    count: int = HeightmapCapsuleSpheres(radius, height)
    for k in 0 ..< count {
        if h, got := HeightmapSphereSweep(map_, HeightmapCapsuleCentre(foot, radius, height, k), radius, delta); got && (!ok || h.t < hit.t) {
            hit, ok = h, true
        }
    }
    return
}

// `HeightmapSphereSlide` for a capsule: moves the feet point by `delta`, sliding along the ground; gives the new feet point and whether the ground stopped the move.
HeightmapCapsuleSlide :: proc(map_: ^Heightmap, foot: vec3, radius, height: f32, delta: vec3, iterations: int = 4) -> (position: vec3, hit: bool) {
    position = foot
    remaining: vec3 = delta
    for _ in 0 ..< iterations {
        h, ok := HeightmapCapsuleSweep(map_, position, radius, height, remaining)
        if !ok {
            position += remaining
            break
        }
        hit = true
        if h.normal == {} { return position, true }
        position += remaining * h.t + h.normal * HEIGHTMAP_SLIDE_SKIN
        remaining *= 1 - h.t
        remaining -= h.normal * linalg.dot(remaining, h.normal)
        if linalg.length2(remaining) < 1e-12 { break }
    }
    if HeightmapCapsuleResolve(map_, &position, radius, height) { hit = true }
    return position, hit
}
