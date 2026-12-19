#+build !js
package navmesh

import "core:testing"

// Two floors that nothing joins, 10 m apart, and a ladder from one to the other
jointMap :: proc() -> (NavMeshStorage, NavMesh) {
    storage: NavMeshStorage = NavMeshStorageMake(200, 800, 100, 0, 8)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    addRect(&mesh, 0, 0, 10, 10, 0)
    addRect(&mesh, 20, 0, 30, 10, 0, 4)
    NavMeshLink(&mesh)
    return storage, mesh
}

@(test)
test_a_path_takes_a_joint_and_writes_both_ends :: proc(t: ^testing.T) {
    storage, mesh := jointMap()
    defer NavMeshStorageFree(storage)
    out: [16]vec3
    testing.expect_value(t, pathOn(&mesh, {5, 0, 5}, {25, 4, 5}, out[:]).status, PathStatus.PARTIAL)
    defs: [1]JointDef = {{start = {10, 0, 5}, end = {20, 4, 5}, bidirectional = true, travel_cost = 1, layers = 1}}
    count, ok := NavMeshLinkJoints(&mesh, defs[:])
    testing.expect(t, ok)
    testing.expect_value(t, count, 2)
    for mode in PathPostprocess {
        paths: PathStorage = PathStorageMake(mesh.polygon_count)
        defer PathStorageFree(paths)
        result: PathResult = NavMeshPath(&mesh, &paths, {5, 0, 5}, {25, 4, 5}, out[:], PathQuery{layers = LAYERS_ALL, postprocess = mode})
        testing.expect_value(t, result.status, PathStatus.FOUND)
        // the point where the walker starts the jump and the one it lands on are both in the path, in this order
        at_start, at_end: int = -1, -1
        for k in 0 ..< result.count {
            if out[k] == {10, 0, 5} && at_start < 0 { at_start = k }
            if out[k] == {20, 4, 5} && at_end < 0 { at_end = k }
        }
        testing.expectf(t, at_start >= 0 && at_end == at_start + 1, "%v: the jump is in the path (%d, %d)", mode, at_start, at_end)
    }
    // and back
    result: PathResult = pathOn(&mesh, {25, 4, 5}, {5, 0, 5}, out[:])
    testing.expect_value(t, result.status, PathStatus.FOUND)
}

@(test)
test_a_one_way_joint_and_its_layers :: proc(t: ^testing.T) {
    storage, mesh := jointMap()
    defer NavMeshStorageFree(storage)
    out: [16]vec3
    defs: [1]JointDef = {{start = {10, 0, 5}, end = {20, 4, 5}, travel_cost = 1, layers = 2}}
    NavMeshLinkJoints(&mesh, defs[:])
    paths: PathStorage = PathStorageMake(mesh.polygon_count)
    defer PathStorageFree(paths)
    // a query without the joint's layer does not take it
    testing.expect_value(t, NavMeshPath(&mesh, &paths, {5, 0, 5}, {25, 4, 5}, out[:], PathQuery{layers = 1}).status, PathStatus.PARTIAL)
    testing.expect_value(t, NavMeshPath(&mesh, &paths, {5, 0, 5}, {25, 4, 5}, out[:], PathQuery{layers = LAYERS_ALL}).status, PathStatus.FOUND)
    // one way only: not back
    testing.expect_value(t, NavMeshPath(&mesh, &paths, {25, 4, 5}, {5, 0, 5}, out[:], PathQuery{layers = LAYERS_ALL}).status, PathStatus.PARTIAL)
}

@(test)
test_a_costly_joint_loses_to_the_long_way_round :: proc(t: ^testing.T) {
    storage: NavMeshStorage = NavMeshStorageMake(200, 800, 100, 0, 8)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    addRect(&mesh, 0, 0, 10, 10, 0)
    addRect(&mesh, 20, 0, 30, 10, 0)
    // a corridor round the top joins the two rooms
    addRect(&mesh, 0, 10, 10, 14, 0)
    addRect(&mesh, 10, 10, 20, 14, 0)
    addRect(&mesh, 20, 10, 30, 14, 0)
    NavMeshLink(&mesh)
    out: [16]vec3
    defs: [1]JointDef = {{start = {10, 0, 2}, end = {20, 0, 2}, bidirectional = true, travel_cost = 1, layers = 1}}
    NavMeshLinkJoints(&mesh, defs[:])
    short: PathResult = pathOn(&mesh, {5, 0, 2}, {25, 0, 2}, out[:])
    testing.expect(t, short.length < 21, "the joint is the short way")
    defs[0].enter_cost = 100
    NavMeshLinkJoints(&mesh, defs[:])
    long: PathResult = pathOn(&mesh, {5, 0, 2}, {25, 0, 2}, out[:])
    testing.expect(t, long.length > 25, "the cost sends it round the corridor")
}

@(test)
test_path_points_say_what_they_are_and_a_joint_survives_simplify :: proc(t: ^testing.T) {
    storage, mesh := jointMap()
    defer NavMeshStorageFree(storage)
    defs: [1]JointDef = {{start = {10, 0, 5}, end = {20, 4, 5}, bidirectional = true, travel_cost = 1, layers = 1}}
    NavMeshLinkJoints(&mesh, defs[:])
    paths: PathStorage = PathStorageMake(mesh.polygon_count)
    defer PathStorageFree(paths)
    out: [16]vec3
    meta: [16]PathPoint
    // a huge epsilon drops every corner it may: the ends of the jump must stay
    result: PathResult = NavMeshPath(&mesh, &paths, {5, 0, 5}, {25, 4, 5}, out[:], PathQuery{layers = LAYERS_ALL, simplify_epsilon = 100, meta = meta[:]})
    testing.expect_value(t, result.status, PathStatus.FOUND)
    testing.expect_value(t, result.count, 4)
    kinds: [4]PathPointKind = {.START, .JOINT_FROM, .JOINT_TO, .END}
    for k in 0 ..< 4 {
        testing.expect_value(t, meta[k].kind, kinds[k])
    }
    testing.expect_value(t, meta[1].joint, meta[2].joint)
    testing.expect(t, meta[1].joint >= 0 && mesh.joints[meta[1].joint].from == out[1])
    testing.expect_value(t, meta[0].joint, i32(-1))
    testing.expect_value(t, meta[0].region, i32(0))
}

@(test)
test_a_definition_has_its_own_connection_radius :: proc(t: ^testing.T) {
    storage, mesh := jointMap()
    defer NavMeshStorageFree(storage)
    // the ends hang 3 m beside the floors: the default radius of 1 m does not reach, a radius of 4 on the definition does
    defs: [2]JointDef = {
        {start = {13, 0, 5}, end = {17, 4, 5}, bidirectional = true, layers = 1},
        {start = {13, 0, 5}, end = {17, 4, 5}, bidirectional = true, layers = 1, radius = 4},
    }
    count, _ := NavMeshLinkJoints(&mesh, defs[:])
    testing.expect_value(t, count, 2)
    for i in 0 ..< mesh.joint_count {
        testing.expect_value(t, mesh.joints[i].def, 1)
    }
    // a wide default radius takes the first one too, a definition's radius still wins when it is smaller
    count, _ = NavMeshLinkJoints(&mesh, defs[:], 4)
    testing.expect_value(t, count, 4)
    defs[1].radius = 0.5
    count, _ = NavMeshLinkJoints(&mesh, defs[:], 4)
    testing.expect_value(t, count, 2)
}

@(test)
test_one_definition_can_be_relinked_when_its_end_moves :: proc(t: ^testing.T) {
    storage, mesh := jointMap()
    defer NavMeshStorageFree(storage)
    addRect(&mesh, 40, 0, 50, 10, 0, 8) // a third floor, 8 m up
    NavMeshLink(&mesh)
    defs: [2]JointDef = {
        {start = {10, 0, 5}, end = {20, 4, 5}, bidirectional = true, travel_cost = 1, layers = 1},   // a ladder to the second floor
        {start = {10, 0, 8}, end = {20, 4, 8}, bidirectional = false, travel_cost = 1, layers = 1},  // and a one way jump beside it
    }
    count, _ := NavMeshLinkJoints(&mesh, defs[:])
    testing.expect_value(t, count, 3)
    out: [16]vec3
    testing.expect_value(t, pathOn(&mesh, {5, 0, 5}, {45, 8, 5}, out[:]).status, PathStatus.PARTIAL)
    // the lift carries the ladder's far end up to the third floor
    defs[0].end = {40, 8, 5}
    testing.expect(t, NavMeshRelinkJoint(&mesh, defs[:], 0))
    testing.expect_value(t, mesh.joint_count, 3)
    result: PathResult = pathOn(&mesh, {5, 0, 5}, {45, 8, 5}, out[:])
    testing.expect_value(t, result.status, PathStatus.FOUND)
    // sorted by polygon: the binary search of the path still finds every joint
    for i in 1 ..< mesh.joint_count {
        testing.expect(t, mesh.joints[i - 1].polygon <= mesh.joints[i].polygon)
    }
    // the other definition was not touched
    other: int = 0
    for i in 0 ..< mesh.joint_count {
        if mesh.joints[i].def == 1 {
            other += 1
            testing.expect_value(t, mesh.joints[i].to, vec3{20, 4, 8})
        }
    }
    testing.expect_value(t, other, 1)
    // an end out of reach unlinks the definition, back in reach links it again
    defs[0].end = {60, 8, 5}
    testing.expect(t, NavMeshRelinkJoint(&mesh, defs[:], 0))
    testing.expect_value(t, mesh.joint_count, 1)
    defs[0].end = {20, 4, 5}
    NavMeshRelinkJoint(&mesh, defs[:], 0)
    testing.expect_value(t, mesh.joint_count, 3)
    // the same joints as a full link
    full: [8]Joint
    copy(full[:], mesh.joints[:3])
    NavMeshLinkJoints(&mesh, defs[:])
    for i in 0 ..< 3 {
        testing.expect_value(t, mesh.joints[i], full[i])
    }
}

@(test)
test_a_joint_end_can_be_pinned_to_a_region :: proc(t: ^testing.T) {
    storage: NavMeshStorage = NavMeshStorageMake(200, 800, 100, 0, 8)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    addRect(&mesh, 0, 0, 10, 10, 0)           // polygon 0: the lower room, region 0
    addRect(&mesh, 0, 0, 10, 10, 1, 3)        // polygon 1: a room above it, region 1
    addRect(&mesh, 20, 0, 30, 10, 2)          // polygon 2: the far room, region 2
    NavMeshLink(&mesh)
    // the start hangs 2.5 m up: the upper room is the nearer one (0.5 m against 2.5 m)
    defs: [1]JointDef = {{start = {5, 2.5, 5}, end = {25, 0, 5}, bidirectional = false, travel_cost = 1, layers = 1, radius = 4}}
    NavMeshLinkJoints(&mesh, defs[:])
    testing.expect_value(t, mesh.joint_count, 1)
    testing.expect_value(t, mesh.joints[0].polygon, 1)
    // pinned to region 0 (stored +1) it lands in the lower room
    defs[0].start_region = 1
    NavMeshLinkJoints(&mesh, defs[:])
    testing.expect_value(t, mesh.joint_count, 1)
    testing.expect_value(t, mesh.joints[0].polygon, 0)
    testing.expect_value(t, mesh.joints[0].from.y, 0)
    // a region that has no polygon near enough: no joint
    defs[0].start_region = 4
    NavMeshLinkJoints(&mesh, defs[:])
    testing.expect_value(t, mesh.joint_count, 0)
    // the end pinned to the wrong region is out of reach too (region 1 is 25 m away in x)
    defs[0].start_region = 0
    defs[0].end_region = 2
    NavMeshLinkJoints(&mesh, defs[:])
    testing.expect_value(t, mesh.joint_count, 0)
    defs[0].end_region = 3
    NavMeshLinkJoints(&mesh, defs[:])
    testing.expect_value(t, mesh.joint_count, 1)
    testing.expect_value(t, mesh.joints[0].other, 2)
}
