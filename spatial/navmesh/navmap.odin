package navmesh

import "core:math"
import "core:slice"

// A map of several regions in one mesh (Godot's NavigationMap with NavigationRegions): every region adds its polygons with `NavMeshAppend` (or
// `NavMeshAddPolygon` with a region number), `NavMeshLinkAll` joins what shares vertices and then the edges of different regions that lie within
// `margin` of each other (Godot's edge_connection_margin), so tiles baked apart or placed side by side form one walkable surface. Removing a region
// compacts the arrays and the map is linked again.

regionTravel :: proc(mesh: ^NavMesh, region: i32) -> f32 {
    if int(region) < len(mesh.regions) {
        return mesh.regions[region].travel_cost
    }
    return mesh.travel_cost
}

regionEnter :: proc(mesh: ^NavMesh, region: i32) -> f32 {
    if int(region) < len(mesh.regions) {
        return mesh.regions[region].enter_cost
    }
    return mesh.enter_cost
}

// Copy the polygons of `source` into the map as region `region`, moved by `offset`; `layers` replaces the polygons' own when it is not 0. Gives false when
// the map is full (what was added stays: remove the region to take it back). The map needs `NavMeshLinkAll` afterwards.
NavMeshAppend :: proc(map_: ^NavMesh, source: ^NavMesh, region: i32, offset: vec3 = {}, layers: u32 = 0) -> bool {
    points: [MAX_CORNERS]vec3
    for p in 0 ..< source.polygon_count {
        n: int = NavMeshPolygonPoints(source, p, points[:])
        for i in 0 ..< n {
            points[i] += offset
        }
        use: u32 = layers if layers != 0 else source.polygons[p].layers
        if NavMeshAddPolygon(map_, points[:n], use, region) == NONE {
            if map_.polygon_count >= len(map_.polygons) || map_.corner_count + n > len(map_.corners) || map_.vertex_count + n > len(map_.vertices) {
                return false
            }
        }
    }
    return true
}

// Take every polygon of a region out and the vertices only they used; the map has to be linked again (`NavMeshLinkAll`). Gives how many polygons went.
NavMeshRemoveRegion :: proc(map_: ^NavMesh, region: i32) -> int {
    removed: int = 0
    kept: int = 0
    corners: int = 0
    for p in 0 ..< map_.polygon_count {
        poly: Polygon = map_.polygons[p]
        if poly.region == region {
            removed += 1
            continue
        }
        for i in 0 ..< int(poly.count) {
            map_.corners[corners + i] = map_.corners[int(poly.first) + i]
        }
        poly.first = i32(corners)
        corners += int(poly.count)
        map_.polygons[kept] = poly
        kept += 1
    }
    map_.polygon_count = kept
    map_.revision += 1
    map_.bridge_count = 0
    map_.joint_count = 0
    map_.corner_count = corners
    if removed == 0 {
        return 0
    }
    // the lookup table doubles as the remap while the vertices are packed (it holds at least twice the vertex count), then it is rebuilt
    slice.zero(map_.lookup)
    for i in 0 ..< corners {
        map_.lookup[map_.corners[i]] = 1
    }
    count: int = 0
    for v in 0 ..< map_.vertex_count {
        if map_.lookup[v] != 0 {
            map_.vertices[count] = map_.vertices[v]
            map_.lookup[v] = i32(count + 1)
            count += 1
        }
    }
    for i in 0 ..< corners {
        map_.corners[i] = map_.lookup[map_.corners[i]] - 1
    }
    map_.vertex_count = count
    slice.zero(map_.lookup)
    mask: u32 = u32(len(map_.lookup) - 1)
    for v in 0 ..< count {
        slot: u32 = keyHash(vertexKey(map_, map_.vertices[v])) & mask
        for map_.lookup[slot] != 0 {
            slot = (slot + 1) & mask
        }
        map_.lookup[slot] = i32(v + 1)
    }
    return removed
}

// The part of edge a-b that faces edge c-d: both are projected on a-b. Gives the two points on a-b (in order along it) and the length; 0 when they do not overlap.
overlapEdges3 :: proc(a, b, c, d: vec3) -> (p0, p1: vec3, length: f32) {
    u: vec3 = b - a
    edge_length: f32 = math.sqrt(u.x * u.x + u.y * u.y + u.z * u.z)
    if edge_length < 1e-9 {
        return a, a, 0
    }
    dir: vec3 = u / edge_length
    tc: f32 = (c.x - a.x) * dir.x + (c.y - a.y) * dir.y + (c.z - a.z) * dir.z
    td: f32 = (d.x - a.x) * dir.x + (d.y - a.y) * dir.y + (d.z - a.z) * dir.z
    t0: f32 = max(0, min(tc, td))
    t1: f32 = min(edge_length, max(tc, td))
    if t1 <= t0 {
        return a, a, 0
    }
    return a + dir * t0, a + dir * t1, t1 - t0
}

segmentDistance :: proc(p, a, b: vec3) -> f32 {
    ab: vec3 = b - a
    len2: f32 = ab.x * ab.x + ab.y * ab.y + ab.z * ab.z
    t: f32 = 0
    if len2 > 0 {
        t = clamp(((p.x - a.x) * ab.x + (p.y - a.y) * ab.y + (p.z - a.z) * ab.z) / len2, 0, 1)
    }
    q: vec3 = a + ab * t - p
    return math.sqrt(q.x * q.x + q.y * q.y + q.z * q.z)
}

// The segment a path crosses to get from `polygon` to the polygon it reached by `via` (an edge index, or -2 - n for bridge n): the whole edge, or the
// part of a joint between regions that the edges share.
NavMeshPortal :: proc(mesh: ^NavMesh, polygon: int, via: int) -> (a, b: vec3) {
    if via >= 0 {
        return NavMeshEdge(mesh, polygon, via)
    }
    bridge: Bridge = mesh.bridges[-2 - via]
    return bridge.a, bridge.b
}

// Index of the first bridge of a polygon in `mesh.bridges` (sorted by polygon) and how many there are
bridgesOf :: proc(mesh: ^NavMesh, polygon: int) -> int {
    lo: int = 0
    hi: int = mesh.bridge_count
    for lo < hi {
        mid: int = (lo + hi) / 2
        if int(mesh.bridges[mid].polygon) < polygon {
            lo = mid + 1
        } else {
            hi = mid
        }
    }
    return lo
}

bridgeCount :: proc(mesh: ^NavMesh, polygon: int, first: int) -> int {
    count: int = 0
    for first + count < mesh.bridge_count && int(mesh.bridges[first + count].polygon) == polygon {
        count += 1
    }
    return count
}

freeEdgeMinX :: proc(mesh: ^NavMesh, key: EdgeKey) -> f32 {
    a, b := NavMeshEdge(mesh, int(key.lo), int(key.hi))
    return min(a.x, b.x)
}

// Join the free edges (no neighbour) of different regions that face each other: they run opposite ways (the regions lie on either side), overlap along
// their length and both ends of the overlap are within `margin` (3D) of the other edge. Every such pair is a joint, an edge can have several (a tile next to
// two smaller ones). Gives the joints made (two bridges each, one for each way); `mesh.bridges` is the room, and a full one stops the linking (the count
// then is less than the pairs there are). Run after `NavMeshLink`.
NavMeshLinkRegions :: proc(mesh: ^NavMesh, margin: f32) -> int {
    mesh.bridge_count = 0
    count: int = 0
    for p in 0 ..< mesh.polygon_count {
        poly: Polygon = mesh.polygons[p]
        for e in 0 ..< int(poly.count) {
            if mesh.neighbours[int(poly.first) + e] < 0 {
                mesh.edges[count] = EdgeKey{lo = i32(p), hi = i32(e), corner = poly.first + i32(e)}
                count += 1
            }
        }
    }
    free: []EdgeKey = mesh.edges[:count]
    slice.sort_by_with_data(free, proc(a, b: EdgeKey, data: rawptr) -> bool {
        mesh: ^NavMesh = cast(^NavMesh)data
        return freeEdgeMinX(mesh, a) < freeEdgeMinX(mesh, b)
    }, mesh)
    made: int = 0
    for i in 0 ..< count {
        ki: EdgeKey = free[i]
        a, b := NavMeshEdge(mesh, int(ki.lo), int(ki.hi))
        max_x: f32 = max(a.x, b.x) + margin
        for j in i + 1 ..< count {
            kj: EdgeKey = free[j]
            c, d := NavMeshEdge(mesh, int(kj.lo), int(kj.hi))
            if min(c.x, d.x) > max_x {
                break
            }
            if mesh.polygons[kj.lo].region == mesh.polygons[ki.lo].region {
                continue
            }
            u: vec3 = b - a
            v: vec3 = d - c
            lu: f32 = math.sqrt(u.x * u.x + u.y * u.y + u.z * u.z)
            lv: f32 = math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
            if lu < 1e-9 || lv < 1e-9 || (u.x * v.x + u.y * v.y + u.z * v.z) / (lu * lv) > -0.85 {
                continue
            }
            p0, p1, overlap := overlapEdges3(a, b, c, d)
            if overlap < 1e-3 || segmentDistance(p0, c, d) > margin || segmentDistance(p1, c, d) > margin {
                continue
            }
            q0, q1, _ := overlapEdges3(c, d, a, b)
            if mesh.bridge_count + 2 > len(mesh.bridges) {
                return finishBridges(mesh, made)
            }
            mesh.bridges[mesh.bridge_count] = Bridge{polygon = ki.lo, other = kj.lo, a = p0, b = p1}
            mesh.bridges[mesh.bridge_count + 1] = Bridge{polygon = kj.lo, other = ki.lo, a = q0, b = q1}
            mesh.bridge_count += 2
            made += 1
        }
    }
    return finishBridges(mesh, made)
}

finishBridges :: proc(mesh: ^NavMesh, made: int) -> int {
    bridges: []Bridge = mesh.bridges[:mesh.bridge_count]
    slice.stable_sort_by(bridges, proc(a, b: Bridge) -> bool { return a.polygon < b.polygon })
    mesh.link_count += made
    return made
}

// `NavMeshLink` then `NavMeshLinkRegions`: what to call after regions were added or removed
NavMeshLinkAll :: proc(mesh: ^NavMesh, margin: f32) -> int {
    return NavMeshLink(mesh) + NavMeshLinkRegions(mesh, margin)
}
