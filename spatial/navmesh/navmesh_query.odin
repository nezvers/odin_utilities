package navmesh

import "core:math"
import geo "../geometry3d"

// Point queries on the mesh: the nearest point, the height of a polygon, a ray along the surface, a random point. Godot has these on NavigationServer
// (map_get_closest_point, map_get_random_point) and Detour calls the ray `raycast`.

ClosestPoint :: struct {
    point:            vec3,
    polygon:          int, // NONE when no polygon matches the layers
    distance_squared: f32,
}

boxDistanceSquared :: proc(p, lo, hi: vec3) -> f32 {
    d: vec3 = {max(lo.x - p.x, 0, p.x - hi.x), max(lo.y - p.y, 0, p.y - hi.y), max(lo.z - p.z, 0, p.z - hi.z)}
    return d.x * d.x + d.y * d.y + d.z * d.z
}

distanceSquared :: proc(a, b: vec3) -> f32 {
    d: vec3 = a - b
    return d.x * d.x + d.y * d.y + d.z * d.z
}

// Nearest point of one polygon: the nearest of its fan triangles
polygonClosest :: proc(mesh: ^NavMesh, polygon: int, p: vec3) -> (vec3, f32) {
    poly: Polygon = mesh.polygons[polygon]
    base: int = int(poly.first)
    a: vec3 = mesh.vertices[mesh.corners[base]]
    best: vec3 = a
    best_d: f32 = max(f32)
    for k in 1 ..< int(poly.count) - 1 {
        t: geo.Triangle = {a, mesh.vertices[mesh.corners[base + k]], mesh.vertices[mesh.corners[base + k + 1]]}
        q: vec3 = geo.ClosestTrianglePoint(t, p)
        d: f32 = distanceSquared(q, p)
        if d < best_d {
            best_d = d
            best = q
        }
    }
    return best, best_d
}

// The nearest point of the mesh to `p` over the polygons that share a layer with `layers`
NavMeshClosestPoint :: proc(mesh: ^NavMesh, p: vec3, layers: u32 = LAYERS_ALL) -> ClosestPoint {
    if grid := activeGrid(mesh); grid != nil {
        return closestWithGrid(mesh, grid, p, layers)
    }
    result: ClosestPoint = {polygon = NONE, distance_squared = max(f32)}
    for i in 0 ..< mesh.polygon_count {
        poly: Polygon = mesh.polygons[i]
        if !polygonOn(mesh, i, layers) || boxDistanceSquared(p, poly.lo, poly.hi) >= result.distance_squared {
            continue
        }
        q, d := polygonClosest(mesh, i, p)
        if d < result.distance_squared {
            result = ClosestPoint{point = q, polygon = i, distance_squared = d}
        }
    }
    return result
}

// The height of the polygon's surface above (x, z); false when (x, z) is outside the polygon seen from above
NavMeshHeightAt :: proc(mesh: ^NavMesh, polygon: int, x, z: f32) -> (y: f32, ok: bool) {
    poly: Polygon = mesh.polygons[polygon]
    base: int = int(poly.first)
    a: vec3 = mesh.vertices[mesh.corners[base]]
    for k in 1 ..< int(poly.count) - 1 {
        b: vec3 = mesh.vertices[mesh.corners[base + k]]
        c: vec3 = mesh.vertices[mesh.corners[base + k + 1]]
        // barycentric coordinates in the xz plane
        d: f32 = (b.z - c.z) * (a.x - c.x) + (c.x - b.x) * (a.z - c.z)
        if math.abs(d) < 1e-12 {
            continue
        }
        u: f32 = ((b.z - c.z) * (x - c.x) + (c.x - b.x) * (z - c.z)) / d
        v: f32 = ((c.z - a.z) * (x - c.x) + (a.x - c.x) * (z - c.z)) / d
        w: f32 = 1 - u - v
        EDGE :: f32(-1e-5)
        if u >= EDGE && v >= EDGE && w >= EDGE {
            return u * a.y + v * b.y + w * c.y, true
        }
    }
    return 0, false
}

// The polygon whose surface lies under or over `p`, within `up` above and `down` below it (the nearest one when several); NONE when there is none.
// The heights are what tell the floors of a building apart.
NavMeshFindPolygon :: proc(mesh: ^NavMesh, p: vec3, up, down: f32, layers: u32 = LAYERS_ALL) -> int {
    best: int = NONE
    best_dy: f32 = max(f32)
    candidates: []i32
    grid: ^NavGrid = activeGrid(mesh)
    if grid != nil {
        candidates = gridCell(grid, int((p.x - grid.origin.x) / grid.cell), int((p.z - grid.origin.y) / grid.cell))
        if p.x < grid.origin.x || p.z < grid.origin.y {
            candidates = nil
        }
    }
    count: int = len(candidates) if grid != nil else mesh.polygon_count
    for n in 0 ..< count {
        i: int = int(candidates[n]) if grid != nil else n
        poly: Polygon = mesh.polygons[i]
        if !polygonOn(mesh, i, layers) || p.x < poly.lo.x || p.x > poly.hi.x || p.z < poly.lo.z || p.z > poly.hi.z {
            continue
        }
        y, ok := NavMeshHeightAt(mesh, i, p.x, p.z)
        if !ok || y > p.y + up || y < p.y - down {
            continue
        }
        dy: f32 = math.abs(y - p.y)
        if dy < best_dy {
            best_dy = dy
            best = i
        }
    }
    return best
}

// A ray that ends this close (as a fraction of its length) before an edge counts as having reached the end
REACH_TOLERANCE :: f32(1e-5)

// Where a ray along the surface stopped. t is the fraction of from to to walked (seen from above; 1 = reached).
SurfaceHit :: struct {
    t:       f32,
    point:   vec3,
    polygon: int, // the polygon where the walk ended
    edge:    int, // the border edge that stopped it, NONE when it reached the end
    normal:  vec3, // of that edge, pointing out of the mesh
}

// Walk from `from`, which lies in `polygon`, towards `to` over the surface until the mesh ends (an edge with no neighbour or a polygon of other layers).
// The test of "can the agent walk straight there" without a path search. Works in the xz plane; the heights come from the polygons.
NavMeshRaycast :: proc(mesh: ^NavMesh, polygon: int, from, to: vec3, layers: u32 = LAYERS_ALL) -> SurfaceHit {
    hit: SurfaceHit = {t = 1, point = to, polygon = polygon, edge = NONE}
    sx: f32 = to.x - from.x
    sz: f32 = to.z - from.z
    current: int = polygon
    for _ in 0 ..= mesh.polygon_count {
        poly: Polygon = mesh.polygons[current]
        exit_t: f32 = max(f32)
        exit_edge: int = NONE
        for i in 0 ..< int(poly.count) {
            a, b := NavMeshEdge(mesh, current, i)
            // outward normal of a counter clockwise edge
            nx: f32 = b.z - a.z
            nz: f32 = a.x - b.x
            denom: f32 = nx * sx + nz * sz
            if denom <= 1e-12 {
                continue
            }
            num: f32 = nx * (a.x - from.x) + nz * (a.z - from.z)
            t: f32 = max(num / denom, 0)
            if t < exit_t {
                exit_t = t
                exit_edge = i
            }
        }
        // a ray that ends on an edge or vertex has reached it: rounding must not turn that into a crossing or a wall
        if exit_edge == NONE || exit_t >= 1 - REACH_TOLERANCE {
            hit.polygon = current
            if y, ok := NavMeshHeightAt(mesh, current, to.x, to.z); ok {
                hit.point.y = y
            }
            return hit
        }
        next: int = NavMeshNeighbour(mesh, current, exit_edge)
        if next == NONE {
            // a free edge may be joined to another region by a bridge: carry on in that polygon
            across: int = bridgeAcross(mesh, current, exit_edge, {from.x + sx * exit_t, 0, from.z + sz * exit_t}, layers)
            if across != NONE {
                current = across
                continue
            }
        }
        if next == NONE || !polygonOn(mesh, next, layers) {
            a, b := NavMeshEdge(mesh, current, exit_edge)
            hit.t = exit_t
            hit.polygon = current
            hit.edge = exit_edge
            nx: f32 = b.z - a.z
            nz: f32 = a.x - b.x
            length: f32 = math.sqrt(nx * nx + nz * nz)
            hit.normal = {nx / length, 0, nz / length}
            hit.point = {from.x + sx * exit_t, from.y, from.z + sz * exit_t}
            if y, ok := NavMeshHeightAt(mesh, current, hit.point.x, hit.point.z); ok {
                hit.point.y = y
            } else {
                hit.point.y = (a.y + b.y) * 0.5
            }
            return hit
        }
        current = next
    }
    return hit
}

// The polygon on the far side of a bridge that leaves `polygon` through its edge `edge` where the ray crosses it at `crossing` (xz), NONE when there is none. A
// bridge has no edge number: it belongs to the edge whose line both its ends are nearest to, and the crossing has to lie within its extent along that edge.
bridgeAcross :: proc(mesh: ^NavMesh, polygon, edge: int, crossing: vec3, layers: u32) -> int {
    first: int = bridgesOf(mesh, polygon)
    count: int = bridgeCount(mesh, polygon, first)
    if count == 0 {
        return NONE
    }
    a, b := NavMeshEdge(mesh, polygon, edge)
    along: vec3 = {b.x - a.x, 0, b.z - a.z}
    length: f32 = math.sqrt(along.x * along.x + along.z * along.z)
    if length <= 0 {
        return NONE
    }
    along = along / length
    for k in first ..< first + count {
        bridge: Bridge = mesh.bridges[k]
        if !polygonOn(mesh, int(bridge.other), layers) {
            continue
        }
        // the edge whose line the bridge ends are nearest to
        mine: f32 = max(edgeLineDistance(a, b, bridge.a), edgeLineDistance(a, b, bridge.b))
        nearest: bool = true
        for i in 0 ..< int(mesh.polygons[polygon].count) {
            if i == edge {
                continue
            }
            p, q := NavMeshEdge(mesh, polygon, i)
            if max(edgeLineDistance(p, q, bridge.a), edgeLineDistance(p, q, bridge.b)) < mine {
                nearest = false
                break
            }
        }
        if !nearest {
            continue
        }
        ta: f32 = (bridge.a.x - a.x) * along.x + (bridge.a.z - a.z) * along.z
        tb: f32 = (bridge.b.x - a.x) * along.x + (bridge.b.z - a.z) * along.z
        t: f32 = (crossing.x - a.x) * along.x + (crossing.z - a.z) * along.z
        if t >= min(ta, tb) - REACH_TOLERANCE && t <= max(ta, tb) + REACH_TOLERANCE {
            return int(bridge.other)
        }
    }
    return NONE
}

edgeLineDistance :: proc(a, b, p: vec3) -> f32 {
    dx: f32 = b.x - a.x
    dz: f32 = b.z - a.z
    return abs(dx * (p.z - a.z) - dz * (p.x - a.x)) / max(math.sqrt(dx * dx + dz * dz), 1e-12)
}

triangleArea :: proc(a, b, c: vec3) -> f32 {
    n: vec3 = {(b.y - a.y) * (c.z - a.z) - (b.z - a.z) * (c.y - a.y), (b.z - a.z) * (c.x - a.x) - (b.x - a.x) * (c.z - a.z), (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)}
    return 0.5 * math.sqrt(n.x * n.x + n.y * n.y + n.z * n.z)
}

// A random point on the mesh from four numbers in 0..1 (the caller owns the generator, so a run can be replayed): `r.x` picks the polygon, `r.y` its fan
// triangle, `r.z` and `r.w` the place in the triangle. `uniformly` weights the polygons by their surface; false gives every polygon the same chance (Godot's map_get_random_point has the same switch).
// Gives the polygon too, NONE when no polygon matches.
NavMeshRandomPoint :: proc(mesh: ^NavMesh, r: [4]f32, layers: u32 = LAYERS_ALL, uniformly: bool = true) -> (vec3, int) {
    total: f32 = 0
    count: int = 0
    for i in 0 ..< mesh.polygon_count {
        if !polygonOn(mesh, i, layers) {
            continue
        }
        count += 1
        total += uniformly ? polygonSurface(mesh, i) : 1
    }
    if count == 0 || total <= 0 {
        return {}, NONE
    }
    target: f32 = min(r.x, 0.999999) * total
    chosen: int = NONE
    sum: f32 = 0
    for i in 0 ..< mesh.polygon_count {
        if !polygonOn(mesh, i, layers) {
            continue
        }
        chosen = i
        sum += uniformly ? polygonSurface(mesh, i) : 1
        if sum > target {
            break
        }
    }
    return pointInPolygon(mesh, chosen, r), chosen
}

// A point in one polygon from `r.y` (the fan triangle, by surface), `r.z` and `r.w` (the place in it)
pointInPolygon :: proc(mesh: ^NavMesh, chosen: int, r: [4]f32) -> vec3 {
    poly: Polygon = mesh.polygons[chosen]
    base: int = int(poly.first)
    a: vec3 = mesh.vertices[mesh.corners[base]]
    surface: f32 = polygonSurface(mesh, chosen)
    pick: f32 = r.y * surface
    k: int = 1
    acc: f32 = 0
    for ; k < int(poly.count) - 1; k += 1 {
        acc += triangleArea(a, mesh.vertices[mesh.corners[base + k]], mesh.vertices[mesh.corners[base + k + 1]])
        if acc >= pick {
            break
        }
    }
    b: vec3 = mesh.vertices[mesh.corners[base + k]]
    c: vec3 = mesh.vertices[mesh.corners[base + k + 1]]
    s: f32 = math.sqrt(r.z)
    u: f32 = r.w
    return a * (1 - s) + b * (s * (1 - u)) + c * (s * u)
}

// A table of running sums over the polygons that match one layer mask: `NavMeshRandomPoint` adds up every polygon at every call, with the table a pick is a binary
// search. The caller's storage (one number per polygon); built for a mesh revision, a changed polygon list makes it stale (`NavSamplerCurrent`). Disabled regions
// are read when it is built: build it again after `NavRegion.disabled` changes.
NavSampler :: struct {
    sums:     []f32, // sums[i] = weight of the matching polygons up to and including polygon i
    total:    f32,
    layers:   u32,
    uniformly: bool, // weighted by surface (else every polygon the same)
    revision: u32,
    built:    bool,
}

NavSamplerMake :: proc(max_polygons: int, allocator := context.allocator) -> NavSampler {
    return NavSampler{sums = make([]f32, max_polygons, allocator)}
}

NavSamplerFree :: proc(sampler: NavSampler, allocator := context.allocator) {
    delete(sampler.sums, allocator)
}

// False when the mesh has more polygons than the table
NavSamplerBuild :: proc(mesh: ^NavMesh, sampler: ^NavSampler, layers: u32 = LAYERS_ALL, uniformly: bool = true) -> bool {
    sampler.built = false
    if mesh.polygon_count > len(sampler.sums) {
        return false
    }
    total: f32 = 0
    for i in 0 ..< mesh.polygon_count {
        if polygonOn(mesh, i, layers) {
            total += uniformly ? polygonSurface(mesh, i) : 1
        }
        sampler.sums[i] = total
    }
    sampler.total, sampler.layers, sampler.uniformly, sampler.revision, sampler.built = total, layers, uniformly, mesh.revision, true
    return true
}

NavSamplerCurrent :: proc(mesh: ^NavMesh, sampler: ^NavSampler) -> bool {
    return sampler.built && sampler.revision == mesh.revision
}

// The same answer as `NavMeshRandomPoint` for the same four numbers (its scan stops at the first polygon whose running sum passes the target: so does the search),
// without the scan. Falls back to the scan when the table is stale.
NavMeshRandomPointSampled :: proc(mesh: ^NavMesh, sampler: ^NavSampler, r: [4]f32) -> (vec3, int) {
    if !NavSamplerCurrent(mesh, sampler) {
        return NavMeshRandomPoint(mesh, r, sampler.layers, sampler.uniformly)
    }
    if sampler.total <= 0 {
        return {}, NONE
    }
    target: f32 = min(r.x, 0.999999) * sampler.total
    // the first polygon whose sum is above the target
    lo, hi: int = 0, mesh.polygon_count - 1
    for lo < hi {
        middle: int = (lo + hi) / 2
        if sampler.sums[middle] > target {
            hi = middle
        } else {
            lo = middle + 1
        }
    }
    return pointInPolygon(mesh, lo, r), lo
}

polygonSurface :: proc(mesh: ^NavMesh, polygon: int) -> f32 {
    poly: Polygon = mesh.polygons[polygon]
    base: int = int(poly.first)
    a: vec3 = mesh.vertices[mesh.corners[base]]
    sum: f32 = 0
    for k in 1 ..< int(poly.count) - 1 {
        sum += triangleArea(a, mesh.vertices[mesh.corners[base + k]], mesh.vertices[mesh.corners[base + k + 1]])
    }
    return sum
}
