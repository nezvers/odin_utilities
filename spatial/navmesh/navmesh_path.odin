package navmesh

import "core:math"
import geo "../geometry3d"

// The path search of Godot's NavMeshQueries3D: A* over polygons where a node is a polygon entered at a point of the edge it was entered by (the point of the
// edge nearest to where the walk came from), then the corridor of polygons is turned into a path. Godot calls the three ways
// PATH_POSTPROCESSING_CORRIDORFUNNEL (string pulling, the default), EDGECENTERED and NONE.

PathPostprocess :: enum {
    CORRIDOR_FUNNEL, // the shortest path inside the corridor
    EDGE_CENTERED,   // start, the middle of every edge crossed, end
    NONE,            // start, the entry point the search used for every polygon, end
}

PathQuery :: struct {
    layers:           u32,
    postprocess:      PathPostprocess,
    // Godot's included_regions / excluded_regions: the path may only enter these regions (none given = any), and never these
    included_regions: []i32,
    excluded_regions: []i32,
    // Godot's path_return_max_length: the path is cut where it is this long (metres, 0 = whole); the status stays FOUND, `PathResult.cut` says it was cut
    max_length:       f32,
    // Godot's simplify_path with its epsilon: points that lie within the epsilon of the line between their neighbours are dropped (0 = off)
    simplify_epsilon: f32,
    // Godot's path_search_max_polygons: the search gives up after expanding this many polygons (0 = no limit) and answers with the nearest it got to (PARTIAL);
    // a bound on the time of one query
    search_max_polygons: int,
    // Godot's path_search_max_distance: polygons entered farther than this from the start (straight line, metres, 0 = no limit) are not searched
    search_max_distance: f32,
    // Godot's path_return_max_radius: the path is cut where it leaves the sphere of this radius round its start (0 = whole), `PathResult.cut` says it was cut
    return_max_radius: f32,
    // Room for what each path point is (`PathPoint`), as many as fit in `out`; empty = not asked for (the regions cost a closest point search per point)
    meta:             []PathPoint,
}

PathPointKind :: enum u8 {
    MIDDLE,     // a corner or crossing of the walk
    START,
    END,
    JOINT_FROM, // the game plays the crossing from here ...
    JOINT_TO,   // ... to here: the next point of the path
}

PathPoint :: struct {
    kind:   PathPointKind,
    joint:  i32, // JOINT_FROM / JOINT_TO: index in `mesh.joints`, else -1
    region: i32, // the region of the polygon under the point, -1 when none
}

regionAllowed :: proc(mesh: ^NavMesh, polygon: int, query: PathQuery) -> bool {
    region: i32 = mesh.polygons[polygon].region
    for r in query.excluded_regions {
        if r == region {
            return false
        }
    }
    if len(query.included_regions) == 0 {
        return true
    }
    for r in query.included_regions {
        if r == region {
            return true
        }
    }
    return false
}

PathStatus :: enum {
    FOUND,    // the path ends at the target point (projected onto the mesh)
    PARTIAL,  // the target cannot be reached: the path ends at the nearest point the search got to
    NO_START, // no polygon matches the layers
    FULL,     // the output array was too short: the path is cut
}

PathResult :: struct {
    count:  int, // points written to `out`
    status: PathStatus,
    length: f32,
    cut:    bool, // `max_length` ended the path early
}

PathNode :: struct {
    stamp:    u32, // the query that wrote the node: nothing is cleared between queries
    g:        f32,
    f:        f32,
    entry:    vec3,
    parent:   i32,
    via_edge: i32, // the edge of the PARENT that was crossed, or -2 - n for bridge n
    heap_pos: i32, // position in the open heap, NONE when closed
}

Portal :: struct {
    left, right: vec3,
}

// Work arrays of a search, sized by the polygon count of the mesh. One per thread; the same storage serves any mesh up to that size.
PathStorage :: struct {
    nodes:    []PathNode,
    heap:     []i32,
    corridor: []i32,
    portals:  []Portal,
    stamp:    u32,
}

PathStorageMake :: proc(polygon_count: int, allocator := context.allocator) -> PathStorage {
    return PathStorage{
        nodes    = make([]PathNode, polygon_count, allocator),
        heap     = make([]i32, polygon_count, allocator),
        corridor = make([]i32, polygon_count, allocator),
        portals  = make([]Portal, polygon_count + 2, allocator),
    }
}

PathStorageFree :: proc(storage: PathStorage, allocator := context.allocator) {
    delete(storage.nodes, allocator)
    delete(storage.heap, allocator)
    delete(storage.corridor, allocator)
    delete(storage.portals, allocator)
}

heapSwap :: proc(storage: ^PathStorage, i, j: int) {
    storage.heap[i], storage.heap[j] = storage.heap[j], storage.heap[i]
    storage.nodes[storage.heap[i]].heap_pos = i32(i)
    storage.nodes[storage.heap[j]].heap_pos = i32(j)
}

heapUp :: proc(storage: ^PathStorage, start: int) {
    i: int = start
    for i > 0 {
        parent: int = (i - 1) / 2
        if storage.nodes[storage.heap[i]].f >= storage.nodes[storage.heap[parent]].f {
            break
        }
        heapSwap(storage, i, parent)
        i = parent
    }
}

heapDown :: proc(storage: ^PathStorage, size, start: int) {
    i: int = start
    for {
        smallest: int = i
        for child in ([2]int{2 * i + 1, 2 * i + 2}) {
            if child < size && storage.nodes[storage.heap[child]].f < storage.nodes[storage.heap[smallest]].f {
                smallest = child
            }
        }
        if smallest == i {
            return
        }
        heapSwap(storage, i, smallest)
        i = smallest
    }
}

length3 :: proc(a, b: vec3) -> f32 {
    return math.sqrt(distanceSquared(a, b))
}

// cross product of (b - a) and (c - a) seen from above: positive when c lies left of a to b
side :: proc(a, b, c: vec3) -> f32 {
    return (b.x - a.x) * (c.z - a.z) - (b.z - a.z) * (c.x - a.x)
}

sameXZ :: proc(a, b: vec3) -> bool {
    dx: f32 = a.x - b.x
    dz: f32 = a.z - b.z
    return dx * dx + dz * dz < 1e-12
}

// A path from `from` to `to` over the mesh, written to `out`. Both points are first moved to the nearest point of the mesh; Godot does the same. Costs follow
// Godot: the distance walked times the mesh's travel_cost, plus enter_cost once for the mesh's polygons the walk steps onto from outside (a single mesh has
// none; the map of several meshes does).
NavMeshPath :: proc(mesh: ^NavMesh, storage: ^PathStorage, from, to: vec3, out: []vec3, query: PathQuery = {layers = LAYERS_ALL}) -> PathResult {
    assert(len(storage.nodes) >= mesh.polygon_count, "PathStorage is smaller than the mesh")
    result: PathResult = {status = .NO_START}
    start: ClosestPoint = NavMeshClosestPoint(mesh, from, query.layers)
    goal: ClosestPoint = NavMeshClosestPoint(mesh, to, query.layers)
    if start.polygon == NONE || goal.polygon == NONE || len(out) == 0 {
        return result
    }
    storage.stamp += 1
    stamp: u32 = storage.stamp
    storage.nodes[start.polygon] = PathNode{stamp = stamp, entry = start.point, parent = NONE, via_edge = NONE, heap_pos = 0, g = 0}
    // a joint can skip any distance, so the straight line to the goal is too long an estimate by what the joints may save (else a path round the long way
    // is taken before the one over a ladder is looked at)
    shortcut: f32 = 0
    for k in 0 ..< mesh.joint_count {
        shortcut += length3(mesh.joints[k].from, mesh.joints[k].to)
    }
    storage.nodes[start.polygon].f = max(length3(start.point, goal.point) - shortcut, 0)
    storage.heap[0] = i32(start.polygon)
    heap_size: int = 1
    best: int = start.polygon // the polygon the search got nearest to the goal, for a partial path
    best_h: f32 = storage.nodes[start.polygon].f
    reached: bool = false
    expanded: int = 0
    for heap_size > 0 {
        current: int = int(storage.heap[0])
        heap_size -= 1
        if heap_size > 0 {
            storage.heap[0] = storage.heap[heap_size]
            storage.nodes[storage.heap[0]].heap_pos = 0
            heapDown(storage, heap_size, 0)
        }
        storage.nodes[current].heap_pos = NONE
        if current == goal.polygon {
            reached = true
            break
        }
        if query.search_max_polygons > 0 && expanded >= query.search_max_polygons {
            break
        }
        expanded += 1
        node: PathNode = storage.nodes[current]
        h_here: f32 = length3(node.entry, goal.point)
        if h_here < best_h {
            best_h = h_here
            best = current
        }
        poly: Polygon = mesh.polygons[current]
        first_bridge: int = bridgesOf(mesh, current)
        edge_count: int = int(poly.count)
        bridges: int = bridgeCount(mesh, current, first_bridge)
        first_joint: int = jointsOf(mesh, current)
        for k in 0 ..< edge_count + bridges + jointCount(mesh, current, first_joint) {
            next: int
            a, b: vec3
            via: i32
            if k >= edge_count + bridges {
                // a joint: leave the polygon at `from`, arrive in the other at `to`
                j: int = first_joint + k - edge_count - bridges
                joint: Joint = mesh.joints[j]
                next = int(joint.other)
                if joint.layers & query.layers == 0 || !polygonOn(mesh, next, query.layers) || !regionAllowed(mesh, next, query) {
                    continue
                }
                ne: ^PathNode = &storage.nodes[next]
                if ne.stamp == stamp && ne.heap_pos == NONE {
                    continue
                }
                if query.search_max_distance > 0 && length3(joint.to, start.point) > query.search_max_distance {
                    continue
                }
                g: f32 = node.g + length3(node.entry, joint.from) * regionTravel(mesh, poly.region) + length3(joint.from, joint.to) * joint.travel_cost + joint.enter_cost
                if ne.stamp == stamp && g >= ne.g {
                    continue
                }
                was_open: bool = ne.stamp == stamp
                ne^ = PathNode{stamp = stamp, g = g, f = g + max(length3(joint.to, goal.point) - shortcut, 0), entry = joint.to, parent = i32(current), via_edge = i32(-2 - mesh.bridge_count - j), heap_pos = ne.heap_pos}
                if was_open {
                    heapUp(storage, int(ne.heap_pos))
                } else {
                    ne.heap_pos = i32(heap_size)
                    storage.heap[heap_size] = i32(next)
                    heap_size += 1
                    heapUp(storage, heap_size - 1)
                }
                continue
            }
            if k < edge_count {
                next = NavMeshNeighbour(mesh, current, k)
                if next == NONE {
                    continue
                }
                a, b = NavMeshEdge(mesh, current, k)
                via = i32(k)
            } else {
                bridge: int = first_bridge + k - edge_count
                next = int(mesh.bridges[bridge].other)
                a, b = mesh.bridges[bridge].a, mesh.bridges[bridge].b
                via = i32(-2 - bridge)
            }
            if !polygonOn(mesh, next, query.layers) || !regionAllowed(mesh, next, query) {
                continue
            }
            ne: ^PathNode = &storage.nodes[next]
            if ne.stamp == stamp && ne.heap_pos == NONE {
                continue // closed
            }
            entry: vec3 = geo.ClosestLinePoint(geo.Line{a, b}, node.entry)
            if query.search_max_distance > 0 && length3(entry, start.point) > query.search_max_distance {
                continue
            }
            g: f32 = node.g + length3(node.entry, entry) * regionTravel(mesh, poly.region)
            if mesh.polygons[next].region != poly.region {
                g += regionEnter(mesh, mesh.polygons[next].region)
            }
            if ne.stamp == stamp && g >= ne.g {
                continue
            }
            was_open: bool = ne.stamp == stamp
            ne^ = PathNode{stamp = stamp, g = g, f = g + max(length3(entry, goal.point) - shortcut, 0), entry = entry, parent = i32(current), via_edge = via, heap_pos = ne.heap_pos}
            if was_open {
                heapUp(storage, int(ne.heap_pos))
            } else {
                ne.heap_pos = i32(heap_size)
                storage.heap[heap_size] = i32(next)
                heap_size += 1
                heapUp(storage, heap_size - 1)
            }
        }
    }
    end_polygon: int = goal.polygon
    end_point: vec3 = goal.point
    result.status = .FOUND
    if !reached {
        end_polygon = best
        end_point, _ = polygonClosest(mesh, best, to)
        result.status = .PARTIAL
    }

    // the corridor, from the start polygon to the end polygon
    count: int = 0
    for p: int = end_polygon; p != NONE; p = int(storage.nodes[p].parent) {
        storage.corridor[count] = i32(p)
        count += 1
    }
    for i in 0 ..< count / 2 {
        storage.corridor[i], storage.corridor[count - 1 - i] = storage.corridor[count - 1 - i], storage.corridor[i]
    }

    written: int = 0
    emit := proc(out: []vec3, written: ^int, result: ^PathResult, p: vec3) {
        if written^ >= len(out) {
            result.status = .FULL
            return
        }
        out[written^] = p
        written^ += 1
    }
    emit(out, &written, &result, start.point)
    switch query.postprocess {
    case .NONE:
        for i in 1 ..< count {
            node: PathNode = storage.nodes[storage.corridor[i]]
            if joint, is_joint := jointOf(mesh, node.via_edge); is_joint {
                emit(out, &written, &result, joint.from)
            }
            emit(out, &written, &result, node.entry)
        }
    case .EDGE_CENTERED:
        for i in 1 ..< count {
            node: PathNode = storage.nodes[storage.corridor[i]]
            if joint, is_joint := jointOf(mesh, node.via_edge); is_joint {
                emit(out, &written, &result, joint.from)
                emit(out, &written, &result, joint.to)
                continue
            }
            a, b := NavMeshPortal(mesh, int(node.parent), int(node.via_edge))
            emit(out, &written, &result, (a + b) * 0.5)
        }
    case .CORRIDOR_FUNNEL:
        // the corridor is pulled tight between the joints: each one is walked from its start to its end as it is
        segment: int = 0
        segment_start: vec3 = start.point
        for i in 1 ..< count {
            node: PathNode = storage.nodes[storage.corridor[i]]
            if joint, is_joint := jointOf(mesh, node.via_edge); is_joint {
                funnel(mesh, storage, segment, i, segment_start, joint.from, out, &written, &result)
                emit(out, &written, &result, joint.to)
                segment, segment_start = i, joint.to
            }
        }
        funnel(mesh, storage, segment, count, segment_start, end_point, out, &written, &result)
        // the funnel wrote the end point itself
        finishPath(mesh, &result, out, written, query)
        return result
    }
    emit(out, &written, &result, end_point)
    finishPath(mesh, &result, out, written, query)
    return result
}

// The options that work on the finished path: simplify, then cut to the maximum length
finishPath :: proc(mesh: ^NavMesh, result: ^PathResult, out: []vec3, count: int, query: PathQuery) {
    written: int = count
    if query.simplify_epsilon > 0 && written > 2 {
        written = simplifyBetweenJoints(mesh, out[:written], query.simplify_epsilon)
    }
    if query.return_max_radius > 0 {
        for i in 1 ..< written {
            if length3(out[0], out[i]) > query.return_max_radius {
                // the point where the leg crosses the sphere: solve |p0 + t d - s|^2 = r^2 for the leg p0 -> p1
                d: vec3 = out[i] - out[i - 1]
                m: vec3 = out[i - 1] - out[0]
                qa: f32 = d.x * d.x + d.y * d.y + d.z * d.z
                qb: f32 = m.x * d.x + m.y * d.y + m.z * d.z
                qc: f32 = m.x * m.x + m.y * m.y + m.z * m.z - query.return_max_radius * query.return_max_radius
                t: f32 = 0
                if qa > 0 {
                    t = clamp((-qb + math.sqrt(max(qb * qb - qa * qc, 0))) / qa, 0, 1)
                }
                out[i] = out[i - 1] + d * t
                written = i + 1
                result.cut = true
                break
            }
        }
    }
    if query.max_length > 0 {
        walked: f32 = 0
        for i in 1 ..< written {
            leg: f32 = length3(out[i - 1], out[i])
            if walked + leg > query.max_length {
                out[i] = out[i - 1] + (out[i] - out[i - 1]) * ((query.max_length - walked) / leg)
                written = i + 1
                result.cut = true
                break
            }
            walked += leg
        }
    }
    result.count = written
    result.length = pathLength(out[:written])
    if len(query.meta) > 0 {
        fillPathMeta(mesh, out[:written], query)
    }
}

// The index k of the joint whose `from` and `to` are the points i and i + 1 (a path writes a joint's ends as consecutive points), else -1
jointLegAt :: proc(mesh: ^NavMesh, points: []vec3, i: int) -> int {
    if i + 1 >= len(points) {
        return -1
    }
    for k in 0 ..< mesh.joint_count {
        if mesh.joints[k].from == points[i] && mesh.joints[k].to == points[i + 1] {
            return k
        }
    }
    return -1
}

// Simplify each walk between joints on its own: the two points of a joint leg are the game's cue to jump and must stay
simplifyBetweenJoints :: proc(mesh: ^NavMesh, points: []vec3, epsilon: f32) -> int {
    if mesh.joint_count == 0 {
        return simplifyPath(points, epsilon)
    }
    written: int = 0
    start: int = 0
    for i in 0 ..< len(points) {
        if jointLegAt(mesh, points, i) < 0 && i != len(points) - 1 {
            continue
        }
        // the stretch start..i (i is a joint's start point or the end): the walk to it
        kept: int = simplifyPath(points[start:i + 1], epsilon)
        for k in 0 ..< kept {
            points[written + k] = points[start + k]
        }
        written += kept
        start = i + 1
    }
    return written
}

fillPathMeta :: proc(mesh: ^NavMesh, points: []vec3, query: PathQuery) {
    for i in 0 ..< min(len(points), len(query.meta)) {
        info: PathPoint = {kind = .MIDDLE, joint = -1, region = -1}
        if i == 0 {
            info.kind = .START
        } else if i == len(points) - 1 {
            info.kind = .END
        }
        if k := jointLegAt(mesh, points, i); k >= 0 {
            info.kind, info.joint = .JOINT_FROM, i32(k)
        } else if i > 0 {
            if k = jointLegAt(mesh, points, i - 1); k >= 0 {
                info.kind, info.joint = .JOINT_TO, i32(k)
            }
        }
        found: ClosestPoint = NavMeshClosestPoint(mesh, points[i], query.layers)
        if found.polygon != NONE {
            info.region = mesh.polygons[found.polygon].region
        }
        query.meta[i] = info
    }
}

// Ramer-Douglas-Peucker in place, no allocation: a range keeps its farthest point when that is farther than epsilon from the line of the range's ends and the two
// halves are done left to right, so the kept points come out in path order and are written over the points already read (the write index never passes the read
// one). A range remembers its first point itself: the slot it came from can be overwritten by then. The pending ranges wait on a fixed stack; a path that needs
// more than SIMPLIFY_DEPTH nested splits (a zig zag of hundreds of corners) keeps its ends of that range only.
SIMPLIFY_DEPTH :: 256

simplifyPath :: proc(points: []vec3, epsilon: f32) -> int {
    n: int = len(points)
    if n <= 2 {
        return n
    }
    Range :: struct {
        lo, hi: int,
        start:  vec3,
    }
    stack: [SIMPLIFY_DEPTH]Range
    top: int = 1
    stack[0] = Range{0, n - 1, points[0]}
    written: int = 1 // points[0] stays where it is
    for top > 0 {
        top -= 1
        r: Range = stack[top]
        end: vec3 = points[r.hi]
        farthest: int = -1
        best: f32 = epsilon
        for i in r.lo + 1 ..< r.hi {
            d: f32 = segmentDistance(points[i], r.start, end)
            if d > best {
                best, farthest = d, i
            }
        }
        if farthest < 0 || top + 2 > SIMPLIFY_DEPTH {
            points[written] = end
            written += 1
            continue
        }
        middle: vec3 = points[farthest]
        stack[top] = Range{farthest, r.hi, middle}
        stack[top + 1] = Range{r.lo, farthest, r.start}
        top += 2
    }
    return written
}

pathLength :: proc(points: []vec3) -> f32 {
    sum: f32 = 0
    for i in 1 ..< len(points) {
        sum += length3(points[i - 1], points[i])
    }
    return sum
}

// String pulling (Mikko Mononen's "simple stupid funnel algorithm"): walk the portals keeping the narrowest wedge from the apex, and every time one side
// crosses the other the crossed corner becomes a path point.
funnel :: proc(mesh: ^NavMesh, storage: ^PathStorage, first, last: int, start, end: vec3, out: []vec3, written: ^int, result: ^PathResult) {
    portals: []Portal = storage.portals
    n: int = 0
    portals[n] = Portal{start, start}
    n += 1
    for i in first + 1 ..< last {
        node: PathNode = storage.nodes[storage.corridor[i]]
        a, b := NavMeshPortal(mesh, int(node.parent), int(node.via_edge))
        // leaving a counter clockwise polygon through the edge a to b: b is on the left, a on the right
        portals[n] = Portal{left = b, right = a}
        n += 1
    }
    portals[n] = Portal{end, end}
    n += 1

    push := proc(out: []vec3, written: ^int, result: ^PathResult, p: vec3) {
        if written^ >= len(out) {
            result.status = .FULL
            return
        }
        // the start point is already written: a repeated point is dropped
        if written^ > 0 && out[written^ - 1] == p {
            return
        }
        out[written^] = p
        written^ += 1
    }

    apex: vec3 = start
    left: vec3 = start
    right: vec3 = start
    apex_index: int = 0
    left_index: int = 0
    right_index: int = 0
    i: int = 1
    for i < n {
        l: vec3 = portals[i].left
        r: vec3 = portals[i].right
        // tighten the right side
        if side(apex, right, r) >= 0 {
            if sameXZ(apex, right) || side(apex, left, r) < 0 {
                right = r
                right_index = i
            } else {
                // the right side crossed the left: the left corner is on the path
                push(out, written, result, left)
                apex = left
                apex_index = left_index
                left = apex
                right = apex
                left_index = apex_index
                right_index = apex_index
                i = apex_index + 1
                continue
            }
        }
        // tighten the left side
        if side(apex, left, l) <= 0 {
            if sameXZ(apex, left) || side(apex, right, l) > 0 {
                left = l
                left_index = i
            } else {
                push(out, written, result, right)
                apex = right
                apex_index = right_index
                left = apex
                right = apex
                left_index = apex_index
                right_index = apex_index
                i = apex_index + 1
                continue
            }
        }
        i += 1
    }
    push(out, written, result, end)
}
