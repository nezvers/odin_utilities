#+build !js
package navmesh

import "core:testing"
import serial "../../binary_serialization"

@(test)
test_a_saved_mesh_loads_into_another_and_answers_the_same :: proc(t: ^testing.T) {
    storage, mesh := smallMap()
    defer NavMeshStorageFree(storage)
    regions: [3]NavRegion = {{travel_cost = 1}, {travel_cost = 3, enter_cost = 2}, {travel_cost = 1, disabled = false}}
    mesh.regions = regions[:]
    addRect(&mesh, 0, 0, 10, 10, 0)
    addRect(&mesh, 10.05, 0, 20, 10, 1)
    addRect(&mesh, 30, 0, 40, 10, 2, 4)
    NavMeshLinkAll(&mesh, 0.1)
    defs: [1]JointDef = {{start = {20, 0, 5}, end = {30, 4, 5}, bidirectional = true, travel_cost = 1, layers = 1}}
    // joints need room
    joint_storage: [4]Joint
    mesh.joints = joint_storage[:]
    NavMeshLinkJoints(&mesh, defs[:])

    counting: serial.Writer
    serial.WriterInitCounting(&counting)
    serial.FileBegin(&counting)
    NavMeshWrite(&counting, &mesh)
    buffer: []byte = make([]byte, serial.WriterNeeded(&counting))
    defer delete(buffer)
    writer: serial.Writer
    serial.WriterInit(&writer, buffer)
    serial.FileBegin(&writer)
    NavMeshWrite(&writer, &mesh)
    bytes: []byte = serial.FileEnd(&writer)
    testing.expect(t, bytes != nil)

    // load into a fresh mesh
    other_storage, other := smallMap()
    defer NavMeshStorageFree(other_storage)
    other_regions: [4]NavRegion
    other.regions = other_regions[:]
    other_joints: [4]Joint
    other.joints = other_joints[:]
    file, _, opened := serial.FileOpen(bytes)
    testing.expect(t, opened)
    testing.expect(t, NavMeshRead(file, &other))
    testing.expect_value(t, other.polygon_count, mesh.polygon_count)
    testing.expect_value(t, other.vertex_count, mesh.vertex_count)
    testing.expect_value(t, other.bridge_count, mesh.bridge_count)
    testing.expect_value(t, other.joint_count, mesh.joint_count)
    testing.expect_value(t, len(other.regions), 3)
    testing.expect_value(t, other.regions[1].travel_cost, f32(3))
    out_a, out_b: [16]vec3
    a: PathResult = pathOn(&mesh, {2, 0, 5}, {38, 4, 5}, out_a[:])
    b: PathResult = pathOn(&other, {2, 0, 5}, {38, 4, 5}, out_b[:])
    testing.expect_value(t, b.status, PathStatus.FOUND)
    testing.expect_value(t, b.count, a.count)
    testing.expect(t, abs(a.length - b.length) < 1e-4, "the same way")
    // the weld table was rebuilt: a polygon added now reuses the vertex (0, 0, 0)
    before: int = other.vertex_count
    NavMeshAddPolygon(&other, []vec3{{0, 0, 0}, {0, 0, -5}, {5, 0, -5}, {5, 0, 0}})
    testing.expect_value(t, other.vertex_count, before + 3) // only (0, 0, 0) existed

    // a changed byte (checksum), a truncated file and a too small mesh are refused
    bad: []byte = make([]byte, len(bytes))
    defer delete(bad)
    copy(bad, bytes)
    bad[len(bad) - 3] ~= 0xFF
    _, _, ok := serial.FileOpen(bad)
    testing.expect(t, !ok)
    tiny_storage: NavMeshStorage = NavMeshStorageMake(5, 12, 3)
    defer NavMeshStorageFree(tiny_storage)
    tiny: NavMesh
    NavMeshInit(&tiny, tiny_storage)
    testing.expect(t, !NavMeshRead(file, &tiny))
    testing.expect_value(t, tiny.polygon_count, 0)
}

// Data that opens (checksum fine) but lies about indices is refused, not trusted
@(test)
test_a_chunk_with_indices_out_of_range_is_refused :: proc(t: ^testing.T) {
    storage, mesh := smallMap()
    defer NavMeshStorageFree(storage)
    addRect(&mesh, 0, 0, 10, 10, 0)
    NavMeshLink(&mesh)
    mesh.neighbours[0] = 99 // a neighbour that is not a polygon
    counting: serial.Writer
    serial.WriterInitCounting(&counting)
    serial.FileBegin(&counting)
    NavMeshWrite(&counting, &mesh)
    buffer: []byte = make([]byte, serial.WriterNeeded(&counting))
    defer delete(buffer)
    writer: serial.Writer
    serial.WriterInit(&writer, buffer)
    serial.FileBegin(&writer)
    NavMeshWrite(&writer, &mesh)
    bytes: []byte = serial.FileEnd(&writer)
    file, _, opened := serial.FileOpen(bytes)
    testing.expect(t, opened)
    other_storage, other := smallMap()
    defer NavMeshStorageFree(other_storage)
    testing.expect(t, !NavMeshRead(file, &other))
    testing.expect_value(t, other.polygon_count, 0)
}
