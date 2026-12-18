package navmesh

import geo "../geometry3d"

// How a collision library hands its geometry to a baker. Godot's NavigationMeshSourceGeometryData3D is a triangle soup that parsers fill from nodes; here
// the baker asks a `Source` for the triangles inside a box and the library answers through a procedure, so a huge heightmap or octree is only asked for the
// tile being baked, and no library has to import this one (the adapters live in `navmesh/sources`, one per library).

// A buffer of the caller's that a source fills. `overflow` is set when a triangle did not fit: the baker then bakes a smaller box or reports the failure.
TriangleSink :: struct {
    triangles: []geo.Triangle,
    count:     int,
    overflow:  bool,
}

SinkAdd :: proc(sink: ^TriangleSink, t: geo.Triangle) -> bool {
    if sink.count >= len(sink.triangles) {
        sink.overflow = true
        return false
    }
    sink.triangles[sink.count] = t
    sink.count += 1
    return true
}

SinkClear :: proc(sink: ^TriangleSink) {
    sink.count = 0
    sink.overflow = false
}

// `collect` adds every triangle of the world that touches `bounds` (more is allowed, the baker clips); it stops as soon as SinkAdd says no
Source :: struct {
    user:    rawptr,
    bounds:  geo.Box, // the whole extent of the geometry
    collect: proc(user: rawptr, bounds: geo.Box, sink: ^TriangleSink),
}

SourceCollect :: proc(source: Source, bounds: geo.Box, sink: ^TriangleSink) {
    source.collect(source.user, bounds, sink)
}

// A fixed list of triangles as a source (a mesh that was loaded, a test scene)
TriangleList :: struct {
    triangles: []geo.Triangle,
}

SourceFromList :: proc(list: ^TriangleList) -> Source {
    bounds: geo.Box = {{max(f32), max(f32), max(f32)}, {min(f32), min(f32), min(f32)}}
    for t in list.triangles {
        for p in ([3]geo.vec3{t.a, t.b, t.c}) {
            bounds.min = {min(bounds.min.x, p.x), min(bounds.min.y, p.y), min(bounds.min.z, p.z)}
            bounds.max = {max(bounds.max.x, p.x), max(bounds.max.y, p.y), max(bounds.max.z, p.z)}
        }
    }
    return Source{user = list, bounds = bounds, collect = collectList}
}

collectList :: proc(user: rawptr, bounds: geo.Box, sink: ^TriangleSink) {
    list: ^TriangleList = cast(^TriangleList)user
    for t in list.triangles {
        if !geo.OverlapsBoxTriangle(bounds, t) {
            continue
        }
        if !SinkAdd(sink, t) {
            return
        }
    }
}
