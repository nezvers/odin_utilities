package navmesh

// A baked mesh as a chunk of a serial file (see ../../binary_serialization): polygons, links, bridges, joints and region costs, so a game can ship the bake instead
// of baking at start. Reading fills the storage of a mesh the caller made (`NavMeshInit`) and refuses bad data (counts over the capacity, indices out of range,
// polygons that are not 3 to MAX_CORNERS corners) before the mesh is touched, nothing allocates. The vertex lookup table and the polygon boxes are not stored,
// they are made again. Costs of regions come back only into a `mesh.regions` slice that is long enough.

import "core:math"
import serial "../../binary_serialization"

TAG_NAVMESH :: #force_inline proc "contextless" () -> serial.Tag { return serial.MakeTag('N', 'A', 'V', 'M') }

NAVMESH_CHUNK_VERSION :: u16(1)

// The chunk of a mesh. Use `WriterInitCounting` first to learn the size.
NavMeshWrite :: proc(writer: ^serial.Writer, mesh: ^NavMesh) {
    serial.ChunkBegin(writer, TAG_NAVMESH(), NAVMESH_CHUNK_VERSION)
    serial.WriteF32(writer, mesh.weld)
    serial.WriteF32(writer, mesh.travel_cost)
    serial.WriteF32(writer, mesh.enter_cost)
    serial.WriteU32(writer, u32(mesh.vertex_count))
    serial.WriteU32(writer, u32(mesh.corner_count))
    serial.WriteU32(writer, u32(mesh.polygon_count))
    serial.WriteU32(writer, u32(mesh.bridge_count))
    serial.WriteU32(writer, u32(mesh.joint_count))
    serial.WriteU32(writer, u32(len(mesh.regions)))
    serial.WriteU32(writer, u32(mesh.link_count))
    for i in 0 ..< mesh.vertex_count {
        writeVec3(writer, mesh.vertices[i])
    }
    for i in 0 ..< mesh.corner_count {
        serial.WriteI32(writer, mesh.corners[i])
        serial.WriteI32(writer, mesh.neighbours[i])
    }
    for i in 0 ..< mesh.polygon_count {
        poly: Polygon = mesh.polygons[i]
        serial.WriteI32(writer, poly.first)
        serial.WriteI32(writer, poly.count)
        serial.WriteU32(writer, poly.layers)
        serial.WriteI32(writer, poly.region)
    }
    for i in 0 ..< mesh.bridge_count {
        bridge: Bridge = mesh.bridges[i]
        serial.WriteI32(writer, bridge.polygon)
        serial.WriteI32(writer, bridge.other)
        writeVec3(writer, bridge.a)
        writeVec3(writer, bridge.b)
    }
    for i in 0 ..< mesh.joint_count {
        joint: Joint = mesh.joints[i]
        serial.WriteI32(writer, joint.polygon)
        serial.WriteI32(writer, joint.other)
        writeVec3(writer, joint.from)
        writeVec3(writer, joint.to)
        serial.WriteF32(writer, joint.enter_cost)
        serial.WriteF32(writer, joint.travel_cost)
        serial.WriteU32(writer, joint.layers)
        serial.WriteI32(writer, joint.def)
    }
    for region in mesh.regions {
        serial.WriteF32(writer, region.travel_cost)
        serial.WriteF32(writer, region.enter_cost)
        serial.WriteBool(writer, region.disabled)
    }
    serial.ChunkEnd(writer)
}

writeVec3 :: proc(writer: ^serial.Writer, v: vec3) {
    serial.WriteF32(writer, v.x)
    serial.WriteF32(writer, v.y)
    serial.WriteF32(writer, v.z)
}

readVec3 :: proc(reader: ^serial.Reader) -> vec3 {
    x: f32 = serial.ReadF32(reader)
    y: f32 = serial.ReadF32(reader)
    z: f32 = serial.ReadF32(reader)
    return {x, y, z}
}

// Read the mesh chunk of `file` (a reader over the chunks, from `FileOpen`) into `mesh`, which was made with `NavMeshInit` over storage big enough. Gives false for
// no chunk, a newer version, bad data or too little room; the mesh is then unchanged. The grid of `NavMeshGridBuild` has to be built again.
NavMeshRead :: proc(file: serial.Reader, mesh: ^NavMesh) -> bool {
    version, payload, found := serial.ChunkFind(file, TAG_NAVMESH())
    if !found || version > NAVMESH_CHUNK_VERSION {
        return false
    }
    reader: ^serial.Reader = &payload
    weld: f32 = serial.ReadF32(reader)
    travel: f32 = serial.ReadF32(reader)
    enter: f32 = serial.ReadF32(reader)
    vertex_count: int = int(serial.ReadU32(reader))
    corner_count: int = int(serial.ReadU32(reader))
    polygon_count: int = int(serial.ReadU32(reader))
    bridge_count: int = int(serial.ReadU32(reader))
    joint_count: int = int(serial.ReadU32(reader))
    region_count: int = int(serial.ReadU32(reader))
    link_count: int = int(serial.ReadU32(reader))
    if !serial.ReaderOk(reader) || vertex_count > len(mesh.vertices) || corner_count > len(mesh.corners) || polygon_count > len(mesh.polygons) ||
       bridge_count > len(mesh.bridges) || joint_count > len(mesh.joints) || region_count > len(mesh.regions) || !(weld > 0) || math.is_nan(travel) || math.is_nan(enter) {
        return false
    }
    // the sizes are known: the data left has to hold them before anything is written
    need: int = vertex_count * 12 + corner_count * 8 + polygon_count * 16 + bridge_count * 32 + joint_count * 48 + region_count * 9
    if serial.ReaderRemaining(reader) < need {
        return false
    }
    // validate on a copy of the reader, then read for real
    check: serial.Reader = payload
    for _ in 0 ..< vertex_count { readVec3(&check) }
    for _ in 0 ..< corner_count {
        corner: i32 = serial.ReadI32(&check)
        neighbour: i32 = serial.ReadI32(&check)
        if corner < 0 || int(corner) >= vertex_count || neighbour < -1 || int(neighbour) >= polygon_count { return false }
    }
    covered: int = 0
    for _ in 0 ..< polygon_count {
        first: i32 = serial.ReadI32(&check)
        count: i32 = serial.ReadI32(&check)
        serial.ReadU32(&check)
        serial.ReadI32(&check)
        if count < 3 || count > MAX_CORNERS || first < 0 || int(first) + int(count) > corner_count { return false }
        covered += int(count)
    }
    for _ in 0 ..< bridge_count {
        polygon: i32 = serial.ReadI32(&check)
        other: i32 = serial.ReadI32(&check)
        readVec3(&check)
        readVec3(&check)
        if polygon < 0 || int(polygon) >= polygon_count || other < 0 || int(other) >= polygon_count { return false }
    }
    for _ in 0 ..< joint_count {
        polygon: i32 = serial.ReadI32(&check)
        other: i32 = serial.ReadI32(&check)
        readVec3(&check)
        readVec3(&check)
        serial.ReadF32(&check)
        serial.ReadF32(&check)
        serial.ReadU32(&check)
        serial.ReadI32(&check)
        if polygon < 0 || int(polygon) >= polygon_count || other < 0 || int(other) >= polygon_count { return false }
    }
    if !serial.ReaderOk(&check) {
        return false
    }

    mesh.weld = weld
    mesh.travel_cost = travel
    mesh.enter_cost = enter
    mesh.vertex_count, mesh.corner_count, mesh.polygon_count = vertex_count, corner_count, polygon_count
    mesh.bridge_count, mesh.joint_count, mesh.link_count = bridge_count, joint_count, link_count
    for i in 0 ..< vertex_count {
        mesh.vertices[i] = readVec3(reader)
    }
    for i in 0 ..< corner_count {
        mesh.corners[i] = serial.ReadI32(reader)
        mesh.neighbours[i] = serial.ReadI32(reader)
    }
    for i in 0 ..< polygon_count {
        poly: Polygon
        poly.first = serial.ReadI32(reader)
        poly.count = serial.ReadI32(reader)
        poly.layers = serial.ReadU32(reader)
        poly.region = serial.ReadI32(reader)
        poly.lo = mesh.vertices[mesh.corners[poly.first]]
        poly.hi = poly.lo
        for k in 1 ..< int(poly.count) {
            p: vec3 = mesh.vertices[mesh.corners[int(poly.first) + k]]
            poly.lo = {min(poly.lo.x, p.x), min(poly.lo.y, p.y), min(poly.lo.z, p.z)}
            poly.hi = {max(poly.hi.x, p.x), max(poly.hi.y, p.y), max(poly.hi.z, p.z)}
        }
        mesh.polygons[i] = poly
    }
    for i in 0 ..< bridge_count {
        mesh.bridges[i] = Bridge{polygon = serial.ReadI32(reader), other = serial.ReadI32(reader), a = readVec3(reader), b = readVec3(reader)}
    }
    for i in 0 ..< joint_count {
        joint: Joint
        joint.polygon = serial.ReadI32(reader)
        joint.other = serial.ReadI32(reader)
        joint.from = readVec3(reader)
        joint.to = readVec3(reader)
        joint.enter_cost = serial.ReadF32(reader)
        joint.travel_cost = serial.ReadF32(reader)
        joint.layers = serial.ReadU32(reader)
        joint.def = serial.ReadI32(reader)
        mesh.joints[i] = joint
    }
    mesh.regions = mesh.regions[:region_count]
    for i in 0 ..< region_count {
        mesh.regions[i] = NavRegion{travel_cost = serial.ReadF32(reader), enter_cost = serial.ReadF32(reader), disabled = serial.ReadBool(reader)}
    }
    rebuildLookup(mesh)
    mesh.revision += 1
    mesh.grid = nil
    return true
}

// The hash table of the weld, made again from the vertices
rebuildLookup :: proc(mesh: ^NavMesh) {
    for i in 0 ..< len(mesh.lookup) {
        mesh.lookup[i] = 0
    }
    mask: u32 = u32(len(mesh.lookup) - 1)
    for v in 0 ..< mesh.vertex_count {
        slot: u32 = keyHash(vertexKey(mesh, mesh.vertices[v])) & mask
        for mesh.lookup[slot] != 0 {
            slot = (slot + 1) & mask
        }
        mesh.lookup[slot] = i32(v + 1)
    }
}
