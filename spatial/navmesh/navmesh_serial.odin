package navmesh

// A baked mesh as a chunk of a serial file (see ../../binary_serialization): polygons, links, bridges, joints and region costs, so a game can ship the bake instead
// of baking at start. Reading fills the storage of a mesh the caller made (`NavMeshInit`) and refuses bad data (counts over the capacity, indices out of range,
// polygons that are not 3 to MAX_CORNERS corners) before the mesh is touched, nothing allocates. The vertex lookup table and the polygon boxes are not stored,
// they are made again. Costs of regions come back only into a `mesh.regions` slice that is long enough.

import "core:math"
import serial "../../binary_serialization"
import geo "../geometry3d"

TAG_NAVMESH :: #force_inline proc "contextless" () -> serial.Tag { return serial.MakeTag('N', 'A', 'V', 'M') }

NAVMESH_CHUNK_VERSION :: u16(1)

// The chunk of a mesh. Use `WriterInitCounting` first to learn the size.
NavMeshWrite :: proc(writer: ^serial.Writer, mesh: ^NavMesh) {
    serial.ChunkBegin(writer, TAG_NAVMESH(), NAVMESH_CHUNK_VERSION)
    writeMeshBody(writer, mesh)
    serial.ChunkEnd(writer)
}

// What a mesh chunk holds, also the body of a tile chunk
writeMeshBody :: proc(writer: ^serial.Writer, mesh: ^NavMesh) {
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
    return readMeshBody(&payload, mesh)
}

// Read what `writeMeshBody` wrote (the reader stands at its start) into `mesh`; the checks and the rules of `NavMeshRead` apply
readMeshBody :: proc(source: ^serial.Reader, mesh: ^NavMesh) -> bool {
    payload: serial.Reader = source^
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

// ------------------------------------------------------------------------------------------------------------------------------------------------------------
// What belongs to a shipped bake besides the mesh: the joint definitions (to link the ladders again after a rebake), the layout of the tiles (to go on rebaking
// tile by tile) and the outlines an editor made (to open them again). Each is a chunk of its own, so a file holds what the game needs.

TAG_JOINT_DEFS :: #force_inline proc "contextless" () -> serial.Tag { return serial.MakeTag('N', 'A', 'V', 'J') }
TAG_TILE_LAYOUT :: #force_inline proc "contextless" () -> serial.Tag { return serial.MakeTag('N', 'A', 'V', 'T') }
TAG_OUTLINE :: #force_inline proc "contextless" () -> serial.Tag { return serial.MakeTag('N', 'A', 'V', 'O') }

SERIAL_EXTRA_VERSION :: u16(1)
JOINT_DEFS_VERSION :: u16(3) // 2: a definition has a radius, 3: and the two regions (older chunks are still read)

JOINT_DEF_SIZE :: 49 // two points, the flag, two costs, the layers, the radius, the two regions (version 2 has no regions: 41, version 1 no radius: 37)

JointDefsWrite :: proc(writer: ^serial.Writer, defs: []JointDef) {
    serial.ChunkBegin(writer, TAG_JOINT_DEFS(), JOINT_DEFS_VERSION)
    serial.WriteU32(writer, u32(len(defs)))
    for def in defs {
        writeVec3(writer, def.start)
        writeVec3(writer, def.end)
        serial.WriteBool(writer, def.bidirectional)
        serial.WriteF32(writer, def.enter_cost)
        serial.WriteF32(writer, def.travel_cost)
        serial.WriteU32(writer, def.layers)
        serial.WriteF32(writer, def.radius)
        serial.WriteU32(writer, u32(def.start_region))
        serial.WriteU32(writer, u32(def.end_region))
    }
    serial.ChunkEnd(writer)
}

// Read the definitions into `out`; gives how many and false for no chunk, bad data or an `out` that is too short (nothing written then)
JointDefsRead :: proc(file: serial.Reader, out: []JointDef) -> (count: int, ok: bool) {
    version, payload, found := serial.ChunkFind(file, TAG_JOINT_DEFS())
    if !found || version > JOINT_DEFS_VERSION {
        return 0, false
    }
    reader: ^serial.Reader = &payload
    size: int = JOINT_DEF_SIZE if version >= 3 else (JOINT_DEF_SIZE - 8 if version == 2 else JOINT_DEF_SIZE - 12)
    count = serial.ReadCount(reader, len(out), size)
    if !serial.ReaderOk(reader) {
        return 0, false
    }
    for i in 0 ..< count {
        def: JointDef
        def.start = readVec3(reader)
        def.end = readVec3(reader)
        def.bidirectional = serial.ReadBool(reader)
        def.enter_cost = serial.ReadF32(reader)
        def.travel_cost = serial.ReadF32(reader)
        def.layers = serial.ReadU32(reader)
        if version >= 2 {
            def.radius = serial.ReadF32(reader)
        }
        if version >= 3 {
            def.start_region = i32(serial.ReadU32(reader))
            def.end_region = i32(serial.ReadU32(reader))
        }
        out[i] = def
    }
    if !serial.ReaderOk(reader) {
        return 0, false
    }
    return count, true
}

// How a map was cut into tiles: what `NavMeshRebakeTiles` and `RebakeJobMake` need besides the config (which the game keeps in code)
TileLayout :: struct {
    area:      geo.Box,
    tile_size: f32,
    margin:    f32,
}

TileLayoutWrite :: proc(writer: ^serial.Writer, layout: TileLayout) {
    serial.ChunkBegin(writer, TAG_TILE_LAYOUT(), SERIAL_EXTRA_VERSION)
    writeVec3(writer, layout.area.min)
    writeVec3(writer, layout.area.max)
    serial.WriteF32(writer, layout.tile_size)
    serial.WriteF32(writer, layout.margin)
    serial.ChunkEnd(writer)
}

TileLayoutRead :: proc(file: serial.Reader) -> (layout: TileLayout, ok: bool) {
    version, payload, found := serial.ChunkFind(file, TAG_TILE_LAYOUT())
    if !found || version > SERIAL_EXTRA_VERSION {
        return {}, false
    }
    reader: ^serial.Reader = &payload
    layout.area.min = readVec3(reader)
    layout.area.max = readVec3(reader)
    layout.tile_size = serial.ReadF32(reader)
    layout.margin = serial.ReadF32(reader)
    if !serial.ReaderOk(reader) || !(layout.tile_size > 0) || math.is_nan(layout.margin) {
        return {}, false
    }
    return layout, true
}

// An outline of 2D points (the corners an `OutlineEditor` works on) under a number of the game's choosing: several outlines live in one file
OutlineWrite :: proc(writer: ^serial.Writer, id: u32, points: [][2]f32) {
    serial.ChunkBegin(writer, TAG_OUTLINE(), SERIAL_EXTRA_VERSION)
    serial.WriteU32(writer, id)
    serial.WriteU32(writer, u32(len(points)))
    for p in points {
        serial.WriteF32(writer, p.x)
        serial.WriteF32(writer, p.y)
    }
    serial.ChunkEnd(writer)
}

// The outline with this id into `out`; gives how many points
OutlineRead :: proc(file: serial.Reader, id: u32, out: [][2]f32) -> (count: int, ok: bool) {
    scan: serial.Reader = file
    for {
        tag, version, payload, next_ok := serial.ChunkNext(&scan)
        if !next_ok {
            return 0, false
        }
        if tag != TAG_OUTLINE() || version > SERIAL_EXTRA_VERSION {
            continue
        }
        reader: ^serial.Reader = &payload
        found_id: u32 = serial.ReadU32(reader)
        if found_id != id {
            continue
        }
        count = serial.ReadCount(reader, len(out), 8)
        if !serial.ReaderOk(reader) {
            return 0, false
        }
        for i in 0 ..< count {
            out[i] = {serial.ReadF32(reader), serial.ReadF32(reader)}
        }
        if !serial.ReaderOk(reader) {
            return 0, false
        }
        return count, true
    }
}

// ------------------------------------------------------------------------------------------------------------------------------------------------------------
// A streamed map: one chunk per tile (`NavMeshBakeTiles` makes a tile a region: region = column + row * columns), so a game loads the tiles near the player and
// drops the far ones instead of holding the whole level. A tile chunk is a small mesh of its own (its polygons, moved into the map as a region on load).

TAG_TILE :: #force_inline proc "contextless" () -> serial.Tag { return serial.MakeTag('N', 'A', 'V', 'L') }

// Write region `tile` of `map_` as a chunk. `scratch` is a mesh made over storage big enough for one tile (the baker's `tile` mesh will do): the region is copied
// into it first. False when the region has no polygon or does not fit.
NavTileWrite :: proc(writer: ^serial.Writer, map_: ^NavMesh, tile: i32, scratch: ^NavMesh) -> bool {
    NavMeshClear(scratch)
    scratch.weld = map_.weld
    points: [MAX_CORNERS]vec3
    for p in 0 ..< map_.polygon_count {
        if map_.polygons[p].region != tile {
            continue
        }
        n: int = NavMeshPolygonPoints(map_, p, points[:])
        if NavMeshAddPolygon(scratch, points[:n], map_.polygons[p].layers, tile) == NONE {
            if scratch.polygon_count >= len(scratch.polygons) || scratch.corner_count + n > len(scratch.corners) || scratch.vertex_count + n > len(scratch.vertices) {
                return false
            }
        }
    }
    if scratch.polygon_count == 0 {
        return false
    }
    NavMeshLink(scratch)
    serial.ChunkBegin(writer, TAG_TILE(), SERIAL_EXTRA_VERSION)
    serial.WriteU32(writer, u32(tile))
    writeMeshBody(writer, scratch)
    serial.ChunkEnd(writer)
    return true
}

// How many tile chunks a file has
NavTileCount :: proc(file: serial.Reader) -> int {
    return serial.ChunkCount(file, TAG_TILE())
}

// Put the tile into the map as region `tile`, replacing the region when it is loaded already (reloading is how a changed file goes in). `scratch` is the mesh
// the chunk is read into (storage for one tile). `margin` > 0 joins the seams afterwards (`NavMeshLinkAll`, cheap for a few tiles, 10 ms at 40,000 polygons);
// 0 leaves that to the caller, who loads several tiles and links once. Joints need `NavMeshLinkJoints` again. False for a tile that is not in the file, bad
// data or a map that is full (a tile that did not fit is taken out again).
NavTileLoad :: proc(file: serial.Reader, tile: i32, map_: ^NavMesh, scratch: ^NavMesh, margin: f32 = 0) -> bool {
    scan: serial.Reader = file
    for {
        tag, version, payload, ok := serial.ChunkNext(&scan)
        if !ok {
            return false
        }
        if tag != TAG_TILE() || version > SERIAL_EXTRA_VERSION {
            continue
        }
        reader: ^serial.Reader = &payload
        if i32(serial.ReadU32(reader)) != tile || !serial.ReaderOk(reader) {
            continue
        }
        if !readMeshBody(reader, scratch) {
            return false
        }
        NavMeshRemoveRegion(map_, tile)
        if !NavMeshAppend(map_, scratch, tile) {
            NavMeshRemoveRegion(map_, tile)
            return false
        }
        if margin > 0 {
            NavMeshLinkAll(map_, margin)
            NavMeshGridRefresh(map_)
        }
        return true
    }
}

// Take the tile out of the map again (the region goes, the seams are joined again when `margin` > 0). Gives how many polygons went.
NavTileUnload :: proc(map_: ^NavMesh, tile: i32, margin: f32 = 0) -> int {
    removed: int = NavMeshRemoveRegion(map_, tile)
    if removed > 0 && margin > 0 {
        NavMeshLinkAll(map_, margin)
        NavMeshGridRefresh(map_)
    }
    return removed
}
