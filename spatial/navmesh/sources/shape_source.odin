package navmesh_sources

import "core:math"
import nav ".."
import geo "../../geometry3d"

// Solid shapes of `geometry3d` (boxes, oriented boxes, spheres, capsules) and a flat ground as the geometry of a bake: a level built from primitives, a
// prototype, a test scene. The shapes are the caller's slices; every one is turned into triangles with outward normals when the baker asks for its box.
// A sphere or capsule is a mesh of `segments` points round (default 12): a coarse sphere is smaller than the real one between its points, so the agent
// keeps its distance to the points and may brush a bit closer between them.

// The twelve triangles of a box with any orientation
SinkAddObb :: proc(sink: ^nav.TriangleSink, obb: geo.Obb) {
    if sink.count + 12 > len(sink.triangles) {
        sink.overflow = true
        return
    }
    c: [8]geo.vec3
    for i in 0 ..< 8 {
        sx: f32 = 1 if i & 1 != 0 else -1
        sy: f32 = 1 if i & 2 != 0 else -1
        sz: f32 = 1 if i & 4 != 0 else -1
        c[i] = obb.centre + obb.axes[0] * (sx * obb.half.x) + obb.axes[1] * (sy * obb.half.y) + obb.axes[2] * (sz * obb.half.z)
    }
    faces: [6][4]int = {{0, 1, 3, 2}, {4, 6, 7, 5}, {0, 4, 5, 1}, {2, 3, 7, 6}, {0, 2, 6, 4}, {1, 5, 7, 3}}
    for face in faces {
        for pair in ([2][3]int{{0, 1, 2}, {0, 2, 3}}) {
            addOutward(sink, {c[face[pair[0]]], c[face[pair[1]]], c[face[pair[2]]]}, obb.centre)
        }
    }
}

// A triangle turned so that its normal points away from `inside`; a sliver is dropped
addOutward :: proc(sink: ^nav.TriangleSink, t: geo.Triangle, inside: geo.vec3) {
    n: geo.vec3 = {
        (t.b.y - t.a.y) * (t.c.z - t.a.z) - (t.b.z - t.a.z) * (t.c.y - t.a.y),
        (t.b.z - t.a.z) * (t.c.x - t.a.x) - (t.b.x - t.a.x) * (t.c.z - t.a.z),
        (t.b.x - t.a.x) * (t.c.y - t.a.y) - (t.b.y - t.a.y) * (t.c.x - t.a.x),
    }
    if n.x * n.x + n.y * n.y + n.z * n.z < 1e-12 {
        return
    }
    m: geo.vec3 = (t.a + t.b + t.c) / 3 - inside
    out: geo.Triangle = t
    if n.x * m.x + n.y * m.y + n.z * m.z < 0 {
        out.b, out.c = t.c, t.b
    }
    nav.SinkAdd(sink, out)
}

// A capsule (a sphere when its two ends are the same point) as rings of `segments` points: a half sphere round each end, joined along the axis
SinkAddCapsule :: proc(sink: ^nav.TriangleSink, capsule: geo.Capsule, segments: int = 12) {
    n: int = max(segments, 6)
    half_rings: int = max(n / 4, 2)
    axis: geo.vec3 = capsule.b - capsule.a
    length: f32 = math.sqrt(axis.x * axis.x + axis.y * axis.y + axis.z * axis.z)
    up: geo.vec3 = {0, 1, 0}
    if length > 1e-6 {
        up = axis / length
    }
    // a frame round the axis
    helper: geo.vec3 = {1, 0, 0} if abs(up.x) < 0.9 else {0, 0, 1}
    u: geo.vec3 = cross3(up, helper)
    u = u / math.sqrt(u.x * u.x + u.y * u.y + u.z * u.z)
    v: geo.vec3 = cross3(up, u)
    rings: int = 2 * (half_rings + 1)
    if sink.count + (rings - 1) * n * 2 > len(sink.triangles) {
        sink.overflow = true
        return
    }
    ring_point :: proc(capsule: geo.Capsule, up, u, v: geo.vec3, ring, half_rings, n, k: int) -> geo.vec3 {
        end_b: bool = ring > half_rings
        step: int = ring - (half_rings + 1) if end_b else ring
        // the first half sweeps from the pole (-axis) to the equator, the second from the equator to the pole (+axis)
        phi: f32 = f32(half_rings - step if end_b else step) / f32(half_rings) * (math.PI / 2)
        radius: f32 = capsule.radius * math.sin(phi)
        along: f32 = capsule.radius * math.cos(phi)
        centre: geo.vec3 = capsule.b if end_b else capsule.a
        angle: f32 = f32(k) / f32(n) * 2 * math.PI
        return centre + up * (along if end_b else -along) + (u * math.cos(angle) + v * math.sin(angle)) * radius
    }
    for ring in 0 ..< rings - 1 {
        for k in 0 ..< n {
            p00: geo.vec3 = ring_point(capsule, up, u, v, ring, half_rings, n, k)
            p01: geo.vec3 = ring_point(capsule, up, u, v, ring, half_rings, n, (k + 1) % n)
            p10: geo.vec3 = ring_point(capsule, up, u, v, ring + 1, half_rings, n, k)
            p11: geo.vec3 = ring_point(capsule, up, u, v, ring + 1, half_rings, n, (k + 1) % n)
            // the inside point is the nearest point of the axis segment
            mid: geo.vec3 = (p00 + p01 + p10 + p11) * 0.25
            t: f32 = 0
            if length > 1e-6 {
                t = clamp(((mid.x - capsule.a.x) * axis.x + (mid.y - capsule.a.y) * axis.y + (mid.z - capsule.a.z) * axis.z) / (length * length), 0, 1)
            }
            inside: geo.vec3 = capsule.a + axis * t
            addOutward(sink, {p00, p01, p11}, inside)
            addOutward(sink, {p00, p11, p10}, inside)
        }
    }
}

SinkAddSphere :: proc(sink: ^nav.TriangleSink, sphere: geo.Sphere, segments: int = 12) {
    SinkAddCapsule(sink, geo.Capsule{a = sphere.centre, b = sphere.centre, radius = sphere.radius}, segments)
}

cross3 :: proc(a, b: geo.vec3) -> geo.vec3 {
    return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}
}

// A flat ground: the rectangle (x, z) from `low` to `high` at height `y`, two triangles facing up
SinkAddGround :: proc(sink: ^nav.TriangleSink, low, high: [2]f32, y: f32) {
    nav.SinkAdd(sink, geo.Triangle{{low.x, y, low.y}, {low.x, y, high.y}, {high.x, y, low.y}})
    nav.SinkAdd(sink, geo.Triangle{{high.x, y, high.y}, {high.x, y, low.y}, {low.x, y, high.y}})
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
