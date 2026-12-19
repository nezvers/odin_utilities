package navmesh

import "core:slice"

// Godot's NavigationLink: a connection between two points that are not joined by the mesh (a jump, a ladder, a teleporter, a door the mesh does not
// cross). The definition (`JointDef`) has the two end points; `NavMeshLinkJoints` finds the polygon under each end and stores directed `Joint`s, a
// bidirectional definition makes two. The path search steps through a joint like through an edge, pays its costs, and the path writes the point where the
// walker has to start the jump and the point it lands on one after the other: the game plays the jump between them.

// What the game defines, as NavigationLink3D has it
JointDef :: struct {
    start, end:    vec3,
    bidirectional: bool,
    enter_cost:    f32, // paid once when the path takes it
    travel_cost:   f32, // per metre of the straight line between the ends (0 is free)
    layers:        u32, // a query takes it only when its layers share a bit
    radius:        f32, // how far an end may be from the mesh (Godot's link_connection_radius); 0 takes the `radius` of `NavMeshLinkJoints`
    start_region:  i32, // region number + 1 the start has to land in (a room, a tile, a platform); 0 = the nearest polygon of any region
    end_region:    i32, // the same for the end
}

// The nearest point of the polygons of `region` (`region_plus_one` 0 = every polygon), over every layer
closestInRegion :: proc(mesh: ^NavMesh, p: vec3, region_plus_one: i32) -> ClosestPoint {
    if region_plus_one == 0 {
        return NavMeshClosestPoint(mesh, p)
    }
    result: ClosestPoint = {polygon = NONE, distance_squared = max(f32)}
    for i in 0 ..< mesh.polygon_count {
        poly: Polygon = mesh.polygons[i]
        if poly.region != region_plus_one - 1 || boxDistanceSquared(p, poly.lo, poly.hi) >= result.distance_squared {
            continue
        }
        q, d := polygonClosest(mesh, i, p)
        if d < result.distance_squared {
            result = ClosestPoint{point = q, polygon = i, distance_squared = d}
        }
    }
    return result
}

// One direction of a definition, tied to the polygons
Joint :: struct {
    polygon, other: i32,
    from, to:       vec3, // on the mesh: the ends moved to the nearest point of their polygon
    enter_cost:     f32,
    travel_cost:    f32,
    layers:         u32,
    def:            i32, // index in the definitions given to NavMeshLinkJoints
}

// Join the polygons under the ends of every definition (an end farther than the definition's `radius`, else `radius`, from the mesh makes the definition unused: Godot's link_connection_radius is
// 1 m). Replaces what was linked before. Gives the number of directed joints; stops with false when `mesh.joints` is too small. Call it again after the mesh
// changed (a rebake or a removed region moves polygon numbers).
NavMeshLinkJoints :: proc(mesh: ^NavMesh, defs: []JointDef, radius: f32 = 1) -> (count: int, ok: bool) {
    mesh.joint_count = 0
    ok = true
    for def, i in defs {
        if !addJointsOf(mesh, def, i, radius) {
            ok = false
        }
    }
    sortJoints(mesh)
    return mesh.joint_count, ok
}

// The directed joints of one definition appended at the end (unsorted); false when `mesh.joints` is full. An end too far from the mesh adds nothing.
addJointsOf :: proc(mesh: ^NavMesh, def: JointDef, index: int, radius: f32) -> bool {
    a: ClosestPoint = closestInRegion(mesh, def.start, def.start_region)
    b: ClosestPoint = closestInRegion(mesh, def.end, def.end_region)
    reach: f32 = def.radius if def.radius > 0 else radius
    if a.polygon == NONE || b.polygon == NONE || a.distance_squared > reach * reach || b.distance_squared > reach * reach {
        return true
    }
    for direction in 0 ..< (2 if def.bidirectional else 1) {
        if mesh.joint_count == len(mesh.joints) {
            return false
        }
        from, to: ClosestPoint = a, b
        if direction == 1 {
            from, to = b, a
        }
        mesh.joints[mesh.joint_count] = Joint{
            polygon = i32(from.polygon), other = i32(to.polygon), from = from.point, to = to.point,
            enter_cost = def.enter_cost, travel_cost = def.travel_cost, layers = def.layers, def = i32(index),
        }
        mesh.joint_count += 1
    }
    return true
}

sortJoints :: proc(mesh: ^NavMesh) {
    slice.stable_sort_by(mesh.joints[:mesh.joint_count], proc(a, b: Joint) -> bool {
        // by polygon, then by definition: the order does not depend on which definition was linked last
        return a.polygon < b.polygon || (a.polygon == b.polygon && a.def < b.def)
    })
}

// Link one definition again after the game moved its ends (a lift, a boat, a door that was carried away): the joints of `defs[index]` are taken out and made from
// the new ends, the others stay as they are, so a platform that moves every frame costs a closest point query per end and a sort of the joint list, not a link of
// all of them. An end that is out of reach now leaves the definition unused until it comes back. False when `mesh.joints` is full (the definition is then unlinked).
NavMeshRelinkJoint :: proc(mesh: ^NavMesh, defs: []JointDef, index: int, radius: f32 = 1) -> bool {
    kept: int = 0
    for i in 0 ..< mesh.joint_count {
        if int(mesh.joints[i].def) != index {
            mesh.joints[kept] = mesh.joints[i]
            kept += 1
        }
    }
    mesh.joint_count = kept
    ok: bool = addJointsOf(mesh, defs[index], index, radius)
    sortJoints(mesh)
    return ok
}

// Index of the first joint of a polygon (sorted by polygon) and how many there are
jointsOf :: proc(mesh: ^NavMesh, polygon: int) -> int {
    lo: int = 0
    hi: int = mesh.joint_count
    for lo < hi {
        mid: int = (lo + hi) / 2
        if int(mesh.joints[mid].polygon) < polygon {
            lo = mid + 1
        } else {
            hi = mid
        }
    }
    return lo
}

jointCount :: proc(mesh: ^NavMesh, polygon: int, first: int) -> int {
    count: int = 0
    for first + count < mesh.joint_count && int(mesh.joints[first + count].polygon) == polygon {
        count += 1
    }
    return count
}

// The joint a path node was reached by (`via_edge` of the node), if it was one: edges are numbers from 0, bridges -2 - n, joints -2 - bridge_count - n
jointOf :: proc(mesh: ^NavMesh, via: i32) -> (joint: Joint, is_joint: bool) {
    n: int = -2 - int(via) - mesh.bridge_count
    if via >= 0 || n < 0 {
        return {}, false
    }
    return mesh.joints[n], true
}
