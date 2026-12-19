#+build !js
package navmesh

import "core:testing"
import serial "../../binary_serialization"
import geo "../geometry3d"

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

@(test)
test_a_file_holds_the_mesh_the_joint_definitions_the_tile_layout_and_outlines :: proc(t: ^testing.T) {
    defs: [2]JointDef = {{start = {1, 2, 3}, end = {4, 5, 6}, bidirectional = true, enter_cost = 2, travel_cost = 0.5, layers = 3, radius = 2.5}, {start = {7, 0, 7}, end = {8, 1, 8}, layers = 1, start_region = 3, end_region = 5}}
    layout: TileLayout = {area = {{0, -1, 0}, {40, 3, 20}}, tile_size = 20, margin = 0.4}
    outline_a: [3][2]f32 = {{0, 0}, {4, 0}, {2, 3}}
    outline_b: [4][2]f32 = {{10, 10}, {12, 10}, {12, 12}, {10, 12}}
    storage, mesh := smallMap()
    defer NavMeshStorageFree(storage)
    addRect(&mesh, 0, 0, 10, 10, 0)

    counting: serial.Writer
    serial.WriterInitCounting(&counting)
    serial.FileBegin(&counting)
    write := proc(writer: ^serial.Writer, mesh: ^NavMesh, defs: []JointDef, layout: TileLayout, a, b: [][2]f32) {
        NavMeshWrite(writer, mesh)
        JointDefsWrite(writer, defs)
        TileLayoutWrite(writer, layout)
        OutlineWrite(writer, 7, a)
        OutlineWrite(writer, 9, b)
    }
    write(&counting, &mesh, defs[:], layout, outline_a[:], outline_b[:])
    buffer: []byte = make([]byte, serial.WriterNeeded(&counting))
    defer delete(buffer)
    writer: serial.Writer
    serial.WriterInit(&writer, buffer)
    serial.FileBegin(&writer)
    write(&writer, &mesh, defs[:], layout, outline_a[:], outline_b[:])
    bytes: []byte = serial.FileEnd(&writer)
    testing.expect(t, bytes != nil)

    file, _, opened := serial.FileOpen(bytes)
    testing.expect(t, opened)
    read_defs: [4]JointDef
    count, ok := JointDefsRead(file, read_defs[:])
    testing.expect(t, ok)
    testing.expect_value(t, count, 2)
    testing.expect_value(t, read_defs[0], defs[0])
    testing.expect_value(t, read_defs[1], defs[1])
    // too short a buffer: refused, nothing written
    short: [1]JointDef
    _, ok = JointDefsRead(file, short[:])
    testing.expect(t, !ok)
    got, got_ok := TileLayoutRead(file)
    testing.expect(t, got_ok)
    testing.expect_value(t, got, layout)
    points: [8][2]f32
    n: int
    n, ok = OutlineRead(file, 9, points[:])
    testing.expect(t, ok)
    testing.expect_value(t, n, 4)
    testing.expect_value(t, points[2], [2]f32{12, 12})
    n, ok = OutlineRead(file, 7, points[:])
    testing.expect_value(t, n, 3)
    testing.expect_value(t, points[1], [2]f32{4, 0})
    _, ok = OutlineRead(file, 8, points[:])
    testing.expect(t, !ok, "an id that is not in the file")
    // a file without them says so
    counting2: serial.Writer
    serial.WriterInitCounting(&counting2)
    serial.FileBegin(&counting2)
    NavMeshWrite(&counting2, &mesh)
    buffer2: []byte = make([]byte, serial.WriterNeeded(&counting2))
    defer delete(buffer2)
    writer2: serial.Writer
    serial.WriterInit(&writer2, buffer2)
    serial.FileBegin(&writer2)
    NavMeshWrite(&writer2, &mesh)
    bytes2: []byte = serial.FileEnd(&writer2)
    file2, _, _ := serial.FileOpen(bytes2)
    _, ok = JointDefsRead(file2, read_defs[:])
    testing.expect(t, !ok)
    _, got_ok = TileLayoutRead(file2)
    testing.expect(t, !got_ok)
}

@(test)
test_joint_definitions_of_version_one_load_without_a_radius :: proc(t: ^testing.T) {
    buffer: [256]byte
    writer: serial.Writer
    serial.WriterInit(&writer, buffer[:])
    serial.FileBegin(&writer)
    serial.ChunkBegin(&writer, TAG_JOINT_DEFS(), 1)
    serial.WriteU32(&writer, 1)
    writeVec3(&writer, {1, 2, 3})
    writeVec3(&writer, {4, 5, 6})
    serial.WriteBool(&writer, true)
    serial.WriteF32(&writer, 2)
    serial.WriteF32(&writer, 0.5)
    serial.WriteU32(&writer, 3)
    serial.ChunkEnd(&writer)
    bytes: []byte = serial.FileEnd(&writer)
    file, _, opened := serial.FileOpen(bytes)
    testing.expect(t, opened)
    defs: [2]JointDef
    count, ok := JointDefsRead(file, defs[:])
    testing.expect(t, ok)
    testing.expect_value(t, count, 1)
    testing.expect_value(t, defs[0], JointDef{start = {1, 2, 3}, end = {4, 5, 6}, bidirectional = true, enter_cost = 2, travel_cost = 0.5, layers = 3})
}

@(test)
test_tiles_stream_in_and_out_of_a_map :: proc(t: ^testing.T) {
    triangles: [64]geo.Triangle
    count: int = plateTriangles(0, 0, 40, 20, 0, triangles[:])
    count += boxTriangles(geo.Box{{19, 0, 0}, {21, 2, 12}}, triangles[count:])
    list: TriangleList = {triangles = triangles[:count]}
    source: Source = SourceFromList(&list)
    config: BakeConfig = testConfig(.WATERSHED)
    config.agent_radius = 0.4
    scratch: []byte = make([]byte, 24 * 1024 * 1024)
    defer delete(scratch)
    pool: []geo.Triangle = make([]geo.Triangle, 200)
    defer delete(pool)
    tile_storage: NavMeshStorage = NavMeshStorageMake(10000, 50000, 10000)
    defer NavMeshStorageFree(tile_storage)
    tile: NavMesh
    NavMeshInit(&tile, tile_storage)
    full_storage: NavMeshStorage = NavMeshStorageMake(20000, 100000, 20000, 1000)
    defer NavMeshStorageFree(full_storage)
    full: NavMesh
    NavMeshInit(&full, full_storage)
    area: geo.Box = {{0, -1, 0}, {40, 3, 20}}
    testing.expect_value(t, NavMeshBakeTiles(&full, &tile, config, source, area, 20, 0.4, pool, nil, scratch), BakeError.NONE)

    // every tile of the baked map as a chunk of a file
    counting: serial.Writer
    serial.WriterInitCounting(&counting)
    serial.FileBegin(&counting)
    for i in 0 ..< 2 {
        testing.expect(t, NavTileWrite(&counting, &full, i32(i), &tile))
    }
    buffer: []byte = make([]byte, serial.WriterNeeded(&counting))
    defer delete(buffer)
    writer: serial.Writer
    serial.WriterInit(&writer, buffer)
    serial.FileBegin(&writer)
    for i in 0 ..< 2 {
        NavTileWrite(&writer, &full, i32(i), &tile)
    }
    bytes: []byte = serial.FileEnd(&writer)
    testing.expect(t, bytes != nil)
    file, _, opened := serial.FileOpen(bytes)
    testing.expect(t, opened)
    testing.expect_value(t, NavTileCount(file), 2)
    testing.expect(t, !NavTileWrite(&counting, &full, 7, &tile), "a region that is not there writes nothing")

    // load them into an empty map one at a time
    map_storage: NavMeshStorage = NavMeshStorageMake(20000, 100000, 20000, 1000)
    defer NavMeshStorageFree(map_storage)
    streamed: NavMesh
    NavMeshInit(&streamed, map_storage)
    out: [64]vec3
    paths: PathStorage = PathStorageMake(20000)
    defer PathStorageFree(paths)
    testing.expect(t, NavTileLoad(file, 0, &streamed, &tile, 0.4))
    testing.expect(t, streamed.polygon_count > 0 && streamed.polygon_count < full.polygon_count)
    across: PathResult = NavMeshPath(&streamed, &paths, {5, 0, 5}, {35, 0, 5}, out[:])
    testing.expect_value(t, across.status, PathStatus.PARTIAL) // the other half is not there yet
    testing.expect(t, NavTileLoad(file, 1, &streamed, &tile, 0.4))
    testing.expect_value(t, streamed.polygon_count, full.polygon_count)
    a: PathResult = NavMeshPath(&streamed, &paths, {5, 0, 5}, {35, 0, 5}, out[:])
    b: PathResult = NavMeshPath(&full, &paths, {5, 0, 5}, {35, 0, 5}, out[:])
    testing.expect_value(t, a.status, PathStatus.FOUND)
    testing.expect(t, abs(a.length - b.length) < 0.05, "the streamed map answers like the baked one")
    // loading a tile again replaces it
    testing.expect(t, NavTileLoad(file, 1, &streamed, &tile, 0.4))
    testing.expect_value(t, streamed.polygon_count, full.polygon_count)
    // unloading takes it out
    removed: int = NavTileUnload(&streamed, 1, 0.4)
    testing.expect(t, removed > 0)
    testing.expect_value(t, streamed.polygon_count + removed, full.polygon_count)
    // a tile that is not in the file, and a map without room, leave the map as it was
    testing.expect(t, !NavTileLoad(file, 5, &streamed, &tile, 0.4))
    small_storage: NavMeshStorage = NavMeshStorageMake(20, 40, 4, 8)
    defer NavMeshStorageFree(small_storage)
    small: NavMesh
    NavMeshInit(&small, small_storage)
    testing.expect(t, !NavTileLoad(file, 0, &small, &tile, 0.4))
    testing.expect_value(t, small.polygon_count, 0)
}
