package navmesh_sources

import nav ".."
import geo "../../geometry3d"
import mesh "../../mesh3d"

// Solid shapes of `geometry3d` (boxes, oriented boxes, spheres, capsules) and a flat ground as the geometry of a bake: a level built from primitives, a
// prototype, a test scene. The shapes are the caller's slices; every one is turned into triangles with outward normals when the baker asks for its box.
// A sphere or capsule is a mesh of `segments` points round (default 12): a coarse sphere is smaller than the real one between its points, so the agent
// keeps its distance to the points and may brush a bit closer between them.

// The shapes are `mesh3d`'s (outward fronts, an overflow adds nothing); these are the names a navmesh source uses
SinkAddObb :: proc(sink: ^nav.TriangleSink, obb: geo.Obb) {
    mesh.BufferAddObb(sink, obb)
}

SinkAddCapsule :: proc(sink: ^nav.TriangleSink, capsule: geo.Capsule, segments: int = 12) {
    mesh.BufferAddCapsule(sink, capsule, segments)
}

SinkAddSphere :: proc(sink: ^nav.TriangleSink, sphere: geo.Sphere, segments: int = 12) {
    mesh.BufferAddSphere(sink, sphere, segments)
}

// A flat ground: the rectangle (x, z) from `low` to `high` at height `y`, two triangles facing up
SinkAddGround :: proc(sink: ^nav.TriangleSink, low, high: [2]f32, y: f32) {
    mesh.BufferAddGround(sink, low, high, y)
}

// The shapes of a level; every slice is optional
ShapeSourceData :: struct {
    boxes:       []geo.Box,
    obbs:        []geo.Obb,
    spheres:     []geo.Sphere,
    capsules:    []geo.Capsule,
    has_ground:  bool,
    ground_low:  [2]f32,
    ground_high: [2]f32,
    ground_y:    f32,
    segments:    int, // points round a sphere or capsule, 0 = 12
}

ShapeSource :: proc(data: ^ShapeSourceData) -> nav.Source {
    bounds: geo.Box = {{max(f32), max(f32), max(f32)}, {min(f32), min(f32), min(f32)}}
    grow :: proc(bounds: ^geo.Box, box: geo.Box) {
        bounds.min = {min(bounds.min.x, box.min.x), min(bounds.min.y, box.min.y), min(bounds.min.z, box.min.z)}
        bounds.max = {max(bounds.max.x, box.max.x), max(bounds.max.y, box.max.y), max(bounds.max.z, box.max.z)}
    }
    for b in data.boxes {
        grow(&bounds, b)
    }
    for o in data.obbs {
        grow(&bounds, obbBounds(o))
    }
    for s in data.spheres {
        grow(&bounds, geo.Box{s.centre - s.radius, s.centre + s.radius})
    }
    for c in data.capsules {
        grow(&bounds, capsuleBounds(c))
    }
    if data.has_ground {
        grow(&bounds, geo.Box{{data.ground_low.x, data.ground_y, data.ground_low.y}, {data.ground_high.x, data.ground_y, data.ground_high.y}})
    }
    return nav.Source{user = data, bounds = bounds, collect = proc(user: rawptr, query: geo.Box, sink: ^nav.TriangleSink) {
        data: ^ShapeSourceData = cast(^ShapeSourceData)user
        segments: int = data.segments if data.segments > 0 else 12
        if data.has_ground {
            low: [2]f32 = {max(data.ground_low.x, query.min.x), max(data.ground_low.y, query.min.z)}
            high: [2]f32 = {min(data.ground_high.x, query.max.x), min(data.ground_high.y, query.max.z)}
            if low.x < high.x && low.y < high.y && data.ground_y >= query.min.y && data.ground_y <= query.max.y {
                SinkAddGround(sink, low, high, data.ground_y)
            }
        }
        for b in data.boxes {
            if BoxesOverlap(b, query) {
                SinkAddBox(sink, b)
            }
        }
        for o in data.obbs {
            if BoxesOverlap(obbBounds(o), query) {
                SinkAddObb(sink, o)
            }
        }
        for s in data.spheres {
            if BoxesOverlap(geo.Box{s.centre - s.radius, s.centre + s.radius}, query) {
                SinkAddSphere(sink, s, segments)
            }
        }
        for c in data.capsules {
            if BoxesOverlap(capsuleBounds(c), query) {
                SinkAddCapsule(sink, c, segments)
            }
        }
    }}
}

obbBounds :: proc(o: geo.Obb) -> geo.Box {
    extent: geo.vec3
    extent = {
        abs(o.axes[0].x) * o.half.x + abs(o.axes[1].x) * o.half.y + abs(o.axes[2].x) * o.half.z,
        abs(o.axes[0].y) * o.half.x + abs(o.axes[1].y) * o.half.y + abs(o.axes[2].y) * o.half.z,
        abs(o.axes[0].z) * o.half.x + abs(o.axes[1].z) * o.half.y + abs(o.axes[2].z) * o.half.z,
    }
    return {o.centre - extent, o.centre + extent}
}

capsuleBounds :: proc(c: geo.Capsule) -> geo.Box {
    return {
        {min(c.a.x, c.b.x) - c.radius, min(c.a.y, c.b.y) - c.radius, min(c.a.z, c.b.z) - c.radius},
        {max(c.a.x, c.b.x) + c.radius, max(c.a.y, c.b.y) + c.radius, max(c.a.z, c.b.z) + c.radius},
    }
}
