package navmesh

import "core:math"
import "core:slice"
import geo "../geometry3d"

// A navigation mesh: convex polygons that an agent can stand on, joined along shared edges. Godot's NavigationMesh holds the same (vertices plus polygons), its
// NavigationServer links the edges and answers the path queries; this package does both in plain arrays that the caller provides.
//
// Conventions: +y is up, every polygon is stored counter clockwise seen from above (AddPolygon turns a clockwise one around), polygons are convex (the bakers
// make them so, a hand made one is trusted), and edge i of a polygon runs from corner i to corner i + 1.
//
// Limits: queries are linear in the polygon count (every polygon has a box that rejects most of them cheaply); a 2D map is a mesh with y = 0 and a map that is
// several meshes is one mesh with regions (`NavMeshAppend`, `NavMeshLinkRegions`).

vec3 :: geo.vec3

NONE :: -1

// Godot allows 12 vertices per polygon at most (NavigationMesh.vertices_per_polygon)
MAX_CORNERS :: 12

LAYERS_ALL :: u32(0xFFFFFFFF)

DEFAULT_WELD :: f32(0.001)

Polygon :: struct {
    first:  i32, // index of the first corner in NavMesh.corners
    count:  i32,
    layers: u32, // navigation layers: a query only walks polygons that share a bit with its own mask
    region: i32, // which region of a map the polygon came from (`NavMeshAppend`); its costs are in NavMesh.regions
    lo, hi: vec3, // box around the corners, so a query skips a far polygon without looking at its corners
}

// An edge as a pair of vertices (smaller index first) and the corner it came from, sorted to find the polygon on the other side
EdgeKey :: struct {
    lo, hi: i32,
    corner: i32,
}

// The caller's arrays. `lookup` is the hash table that welds vertices: a power of two and at least twice the vertex capacity.
NavMeshStorage :: struct {
    vertices:   []vec3,
    corners:    []i32,
    neighbours: []i32,
    polygons:   []Polygon,
    lookup:     []i32,
    edges:      []EdgeKey,
    bridges:    []Bridge, // may be empty: a mesh of one region needs none
    joints:     []Joint,  // may be empty: no jumps or ladders
}

NavMesh :: struct {
    using storage:  NavMeshStorage,
    vertex_count:   int,
    corner_count:   int,
    polygon_count:  int,
    // Vertices closer than this (on a grid of this size) are one vertex; Recast output lies on its cell grid, so any small value joins its polygons
    weld:           f32,
    // Godot's region travel_cost and enter_cost: the path search multiplies the length walked on this mesh by travel_cost and adds enter_cost when it steps onto the mesh
    travel_cost:    f32,
    enter_cost:     f32,
    // set by NavMeshLink: polygon edges shared with another polygon
    link_count:     int,
    bridge_count:   int, // sorted by polygon after NavMeshLinkRegions
    joint_count:    int, // sorted by polygon after NavMeshLinkJoints
    // Optional costs per region (index = Polygon.region); without them every polygon uses travel_cost and enter_cost above
    regions:        []NavRegion,
    // Optional acceleration (`NavMeshGridBuild`); used while its revision is the mesh's
    grid:           ^NavGrid,
    revision:       u32, // counts changes of the polygons
}

// What Godot's NavigationRegion has: the walk inside it costs `travel_cost` per metre, stepping onto it from another region `enter_cost` once
NavRegion :: struct {
    travel_cost: f32,
    enter_cost:  f32,
    disabled:    bool, // Godot's `enabled` = false: queries ignore the region's polygons (a door that is shut, a bridge that is up); no rebake needed
}

// Whether queries may use the polygon: a layer in common and its region not disabled
polygonOn :: proc(mesh: ^NavMesh, polygon: int, layers: u32) -> bool {
    poly: Polygon = mesh.polygons[polygon]
    if poly.layers & layers == 0 {
        return false
    }
    return !(int(poly.region) < len(mesh.regions) && mesh.regions[poly.region].disabled)
}

// A joint between polygons of different regions (`NavMeshLinkRegions`): their edges do not share vertices, differ in length and lie a margin apart, and one
// edge can face several polygons, so these are a list beside `neighbours`. `a` to `b` is the part of the edge a path crosses, seen leaving `polygon`
// (a is on the right, b on the left, as for an edge).
Bridge :: struct {
    polygon, other: i32,
    a, b:           vec3,
}

// Allocate the arrays once (top level setup). `max_corners` is the sum of the vertex counts of all polygons.
NavMeshStorageMake :: proc(max_vertices, max_corners, max_polygons: int, max_bridges: int = 0, max_joints: int = 0, allocator := context.allocator) -> NavMeshStorage {
    size: int = 1
    for size < max_vertices * 2 {
        size *= 2
    }
    return NavMeshStorage{
        vertices   = make([]vec3, max_vertices, allocator),
        corners    = make([]i32, max_corners, allocator),
        neighbours = make([]i32, max_corners, allocator),
        polygons   = make([]Polygon, max_polygons, allocator),
        lookup     = make([]i32, size, allocator),
        edges      = make([]EdgeKey, max_corners, allocator),
        bridges    = make([]Bridge, max_bridges, allocator),
        joints     = make([]Joint, max_joints, allocator),
    }
}

NavMeshStorageFree :: proc(storage: NavMeshStorage, allocator := context.allocator) {
    delete(storage.vertices, allocator)
    delete(storage.corners, allocator)
    delete(storage.neighbours, allocator)
    delete(storage.polygons, allocator)
    delete(storage.lookup, allocator)
    delete(storage.edges, allocator)
    delete(storage.bridges, allocator)
    delete(storage.joints, allocator)
}

NavMeshInit :: proc(mesh: ^NavMesh, storage: NavMeshStorage, weld: f32 = DEFAULT_WELD) {
    assert(len(storage.lookup) >= 2 * len(storage.vertices) && len(storage.lookup) & (len(storage.lookup) - 1) == 0, "lookup: a power of two, twice the vertices")
    assert(len(storage.neighbours) >= len(storage.corners) && len(storage.edges) >= len(storage.corners))
    mesh^ = NavMesh{storage = storage, weld = weld, travel_cost = 1, enter_cost = 0}
}

// Forget the polygons and vertices, keep the arrays
NavMeshClear :: proc(mesh: ^NavMesh) {
    slice.zero(mesh.lookup)
    mesh.vertex_count = 0
    mesh.corner_count = 0
    mesh.polygon_count = 0
    mesh.revision += 1
    mesh.link_count = 0
    mesh.bridge_count = 0
    mesh.joint_count = 0
}

// Make `dst` the same map as `src` (both made over storage of the same sizes: the weld table has to match). Only the filled part is copied. `dst` keeps its own
// grid and `regions` slices (the costs of regions are copied when they fit); its revision moves on so a grid built before is seen as stale. False when dst is too small.
NavMeshCopy :: proc(dst, src: ^NavMesh) -> bool {
    if src.vertex_count > len(dst.vertices) || src.corner_count > len(dst.corners) || src.polygon_count > len(dst.polygons) ||
       src.bridge_count > len(dst.bridges) || src.joint_count > len(dst.joints) || len(dst.lookup) != len(src.lookup) || len(src.regions) > len(dst.regions) {
        return false
    }
    copy(dst.vertices[:src.vertex_count], src.vertices[:src.vertex_count])
    copy(dst.corners[:src.corner_count], src.corners[:src.corner_count])
    copy(dst.neighbours[:src.corner_count], src.neighbours[:src.corner_count])
    copy(dst.polygons[:src.polygon_count], src.polygons[:src.polygon_count])
    copy(dst.bridges[:src.bridge_count], src.bridges[:src.bridge_count])
    copy(dst.joints[:src.joint_count], src.joints[:src.joint_count])
    copy(dst.lookup, src.lookup)
    copy(dst.regions, src.regions)
    dst.vertex_count, dst.corner_count, dst.polygon_count = src.vertex_count, src.corner_count, src.polygon_count
    dst.bridge_count, dst.joint_count, dst.link_count = src.bridge_count, src.joint_count, src.link_count
    dst.weld, dst.travel_cost, dst.enter_cost = src.weld, src.travel_cost, src.enter_cost
    dst.revision += 1
    return true
}

vertexKey :: proc(mesh: ^NavMesh, p: vec3) -> [3]i32 {
    inv: f32 = 1 / mesh.weld
    return {i32(math.floor(p.x * inv + 0.5)), i32(math.floor(p.y * inv + 0.5)), i32(math.floor(p.z * inv + 0.5))}
}

keyHash :: proc(k: [3]i32) -> u32 {
    return u32(k.x) * 73856093 ~ u32(k.y) * 19349663 ~ u32(k.z) * 83492791
}

// The index of the vertex at p, a new one when none is within the weld grid; NONE when the vertex array is full
NavMeshAddVertex :: proc(mesh: ^NavMesh, p: vec3) -> int {
    key: [3]i32 = vertexKey(mesh, p)
    mask: u32 = u32(len(mesh.lookup) - 1)
    slot: u32 = keyHash(key) & mask
    for mesh.lookup[slot] != 0 {
        index: int = int(mesh.lookup[slot]) - 1
        if vertexKey(mesh, mesh.vertices[index]) == key {
            return index
        }
        slot = (slot + 1) & mask
    }
    if mesh.vertex_count >= len(mesh.vertices) {
        return NONE
    }
    index: int = mesh.vertex_count
    mesh.vertices[index] = p
    mesh.vertex_count += 1
    mesh.lookup[slot] = i32(index + 1)
    return index
}

// Area of the polygon seen from above, positive when the corners run counter clockwise
signedArea :: proc(points: []vec3) -> f32 {
    sum: f32 = 0
    for i in 0 ..< len(points) {
        a: vec3 = points[i]
        b: vec3 = points[(i + 1) % len(points)]
        sum += a.x * b.z - b.x * a.z
    }
    return sum * 0.5
}

// Add a convex polygon of 3 to MAX_CORNERS points. A clockwise one is turned around; one with no area seen from above (a wall) is refused. Gives the polygon
// index, or NONE when it was refused or an array is full (a vertex array that fills up midway leaves its new vertices behind, unused).
NavMeshAddPolygon :: proc(mesh: ^NavMesh, points: []vec3, layers: u32 = 1, region: i32 = 0) -> int {
    count: int = len(points)
    if count < 3 || count > MAX_CORNERS || mesh.polygon_count >= len(mesh.polygons) || mesh.corner_count + count > len(mesh.corners) {
        return NONE
    }
    area: f32 = signedArea(points)
    if math.abs(area) < 1e-9 {
        return NONE
    }
    poly: Polygon = {first = i32(mesh.corner_count), count = i32(count), layers = layers, region = region, lo = points[0], hi = points[0]}
    for i in 0 ..< count {
        source: int = i if area > 0 else count - 1 - i
        p: vec3 = points[source]
        index: int = NavMeshAddVertex(mesh, p)
        if index == NONE {
            return NONE
        }
        mesh.corners[mesh.corner_count + i] = i32(index)
        poly.lo = {min(poly.lo.x, p.x), min(poly.lo.y, p.y), min(poly.lo.z, p.z)}
        poly.hi = {max(poly.hi.x, p.x), max(poly.hi.y, p.y), max(poly.hi.z, p.z)}
    }
    mesh.corner_count += count
    mesh.polygons[mesh.polygon_count] = poly
    mesh.polygon_count += 1
    mesh.revision += 1
    return mesh.polygon_count - 1
}

// The 3 or more corner points of a polygon, copied into `out` (at least MAX_CORNERS long); gives the count
NavMeshPolygonPoints :: proc(mesh: ^NavMesh, polygon: int, out: []vec3) -> int {
    poly: Polygon = mesh.polygons[polygon]
    for i in 0 ..< int(poly.count) {
        out[i] = mesh.vertices[mesh.corners[int(poly.first) + i]]
    }
    return int(poly.count)
}

// The two ends of edge `edge` of a polygon (edge i runs from corner i to corner i + 1)
NavMeshEdge :: proc(mesh: ^NavMesh, polygon: int, edge: int) -> (a, b: vec3) {
    poly: Polygon = mesh.polygons[polygon]
    next: int = (edge + 1) % int(poly.count)
    a = mesh.vertices[mesh.corners[int(poly.first) + edge]]
    b = mesh.vertices[mesh.corners[int(poly.first) + next]]
    return
}

// The polygon across edge `edge`, NONE on the border of the mesh (valid after NavMeshLink)
NavMeshNeighbour :: proc(mesh: ^NavMesh, polygon: int, edge: int) -> int {
    return int(mesh.neighbours[int(mesh.polygons[polygon].first) + edge])
}

edgeLess :: proc(a, b: EdgeKey) -> bool {
    if a.lo != b.lo {
        return a.lo < b.lo
    }
    if a.hi != b.hi {
        return a.hi < b.hi
    }
    return a.corner < b.corner
}

// polygons are stored in order, so the owner of a corner is the last polygon that starts at or before it
cornerOwner :: proc(mesh: ^NavMesh, corner: i32) -> i32 {
    lo: int = 0
    hi: int = mesh.polygon_count - 1
    for lo < hi {
        mid: int = (lo + hi + 1) / 2
        if mesh.polygons[mid].first <= corner {
            lo = mid
        } else {
            hi = mid - 1
        }
    }
    return i32(lo)
}

// Join the polygons that share an edge (the same two vertices). Edges shared by three or more polygons (a fold) are joined in pairs in sorted order. Gives the
// number of joined edges; call again after polygons were added.
NavMeshLink :: proc(mesh: ^NavMesh) -> int {
    for i in 0 ..< mesh.corner_count {
        mesh.neighbours[i] = NONE
    }
    mesh.bridge_count = 0
    count: int = 0
    for p in 0 ..< mesh.polygon_count {
        poly: Polygon = mesh.polygons[p]
        n: int = int(poly.count)
        for i in 0 ..< n {
            a: i32 = mesh.corners[int(poly.first) + i]
            b: i32 = mesh.corners[int(poly.first) + (i + 1) % n]
            mesh.edges[count] = EdgeKey{lo = min(a, b), hi = max(a, b), corner = i32(int(poly.first) + i)}
            count += 1
        }
    }
    edges: []EdgeKey = mesh.edges[:count]
    slice.sort_by(edges, edgeLess)
    joined: int = 0
    i: int = 0
    for i + 1 < count {
        a: EdgeKey = edges[i]
        b: EdgeKey = edges[i + 1]
        if a.lo == b.lo && a.hi == b.hi {
            mesh.neighbours[a.corner] = cornerOwner(mesh, b.corner)
            mesh.neighbours[b.corner] = cornerOwner(mesh, a.corner)
            joined += 1
            i += 2
        } else {
            i += 1
        }
    }
    mesh.link_count = joined
    return joined
}

// Area of a polygon seen from above
NavMeshPolygonArea :: proc(mesh: ^NavMesh, polygon: int) -> f32 {
    points: [MAX_CORNERS]vec3
    n: int = NavMeshPolygonPoints(mesh, polygon, points[:])
    return signedArea(points[:n])
}
