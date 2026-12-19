package mesh3d

import "core:math"
import geo "../geometry3d"

// A solid box as twelve triangles with outward fronts
BufferAddBox :: proc(buffer: ^Buffer, box: geo.Box) {
    if !BufferReserve(buffer, 12) {
        return
    }
    lo, hi: vec3 = box.min, box.max
    centre: vec3 = (lo + hi) * 0.5
    c: [8]vec3
    for i in 0 ..< 8 {
        c[i] = {hi.x if i & 1 != 0 else lo.x, hi.y if i & 2 != 0 else lo.y, hi.z if i & 4 != 0 else lo.z}
    }
    faces: [6][4]int = {{0, 1, 3, 2}, {4, 6, 7, 5}, {0, 4, 5, 1}, {2, 3, 7, 6}, {0, 2, 6, 4}, {1, 5, 7, 3}}
    for face in faces {
        for pair in ([2][3]int{{0, 1, 2}, {0, 2, 3}}) {
            addOutward(buffer, {c[face[pair[0]]], c[face[pair[1]]], c[face[pair[2]]]}, centre)
        }
    }
}

// The same with any orientation
BufferAddObb :: proc(buffer: ^Buffer, obb: geo.Obb) {
    if !BufferReserve(buffer, 12) {
        return
    }
    c: [8]vec3
    for i in 0 ..< 8 {
        sx: f32 = 1 if i & 1 != 0 else -1
        sy: f32 = 1 if i & 2 != 0 else -1
        sz: f32 = 1 if i & 4 != 0 else -1
        c[i] = obb.centre + obb.axes[0] * (sx * obb.half.x) + obb.axes[1] * (sy * obb.half.y) + obb.axes[2] * (sz * obb.half.z)
    }
    faces: [6][4]int = {{0, 1, 3, 2}, {4, 6, 7, 5}, {0, 4, 5, 1}, {2, 3, 7, 6}, {0, 2, 6, 4}, {1, 5, 7, 3}}
    for face in faces {
        for pair in ([2][3]int{{0, 1, 2}, {0, 2, 3}}) {
            addOutward(buffer, {c[face[pair[0]]], c[face[pair[1]]], c[face[pair[2]]]}, obb.centre)
        }
    }
}

// A capsule (a sphere when its two ends are the same point) as rings of `segments` points: a half sphere round each end, joined along the axis. The points lie
// on the true surface, so a coarse mesh is smaller than the real shape between its points.
BufferAddCapsule :: proc(buffer: ^Buffer, capsule: geo.Capsule, segments: int = 12) {
    n: int = max(segments, 6)
    half_rings: int = max(n / 4, 2)
    axis: vec3 = capsule.b - capsule.a
    length: f32 = math.sqrt(dot3(axis, axis))
    up: vec3 = {0, 1, 0}
    if length > 1e-6 {
        up = axis / length
    }
    // a frame round the axis
    helper: vec3 = {1, 0, 0} if abs(up.x) < 0.9 else {0, 0, 1}
    u: vec3 = cross3(up, helper)
    u = u / math.sqrt(dot3(u, u))
    v: vec3 = cross3(up, u)
    rings: int = 2 * (half_rings + 1)
    if !BufferReserve(buffer, (rings - 1) * n * 2) {
        return
    }
    ring_point :: proc(capsule: geo.Capsule, up, u, v: vec3, ring, half_rings, n, k: int) -> vec3 {
        end_b: bool = ring > half_rings
        step: int = ring - (half_rings + 1) if end_b else ring
        // the first half sweeps from the pole (-axis) to the equator, the second from the equator to the pole (+axis)
        phi: f32 = f32(half_rings - step if end_b else step) / f32(half_rings) * (math.PI / 2)
        radius: f32 = capsule.radius * math.sin(phi)
        along: f32 = capsule.radius * math.cos(phi)
        centre: vec3 = capsule.b if end_b else capsule.a
        angle: f32 = f32(k) / f32(n) * 2 * math.PI
        return centre + up * (along if end_b else -along) + (u * math.cos(angle) + v * math.sin(angle)) * radius
    }
    for ring in 0 ..< rings - 1 {
        for k in 0 ..< n {
            p00: vec3 = ring_point(capsule, up, u, v, ring, half_rings, n, k)
            p01: vec3 = ring_point(capsule, up, u, v, ring, half_rings, n, (k + 1) % n)
            p10: vec3 = ring_point(capsule, up, u, v, ring + 1, half_rings, n, k)
            p11: vec3 = ring_point(capsule, up, u, v, ring + 1, half_rings, n, (k + 1) % n)
            // the inside point is the nearest point of the axis segment
            mid: vec3 = (p00 + p01 + p10 + p11) * 0.25
            t: f32 = 0
            if length > 1e-6 {
                t = clamp(dot3(mid - capsule.a, axis) / (length * length), 0, 1)
            }
            inside: vec3 = capsule.a + axis * t
            addOutward(buffer, {p00, p01, p11}, inside)
            addOutward(buffer, {p00, p11, p10}, inside)
        }
    }
}

BufferAddSphere :: proc(buffer: ^Buffer, sphere: geo.Sphere, segments: int = 12) {
    BufferAddCapsule(buffer, geo.Capsule{a = sphere.centre, b = sphere.centre, radius = sphere.radius}, segments)
}

// A cylinder from `a` to `b` with flat caps, `segments` sides
BufferAddCylinder :: proc(buffer: ^Buffer, a, b: vec3, radius: f32, segments: int = 12) {
    n: int = max(segments, 3)
    axis: vec3 = b - a
    length: f32 = math.sqrt(dot3(axis, axis))
    if length <= 1e-6 || radius <= 0 || !BufferReserve(buffer, n * 4) {
        return
    }
    up: vec3 = axis / length
    helper: vec3 = {1, 0, 0} if abs(up.x) < 0.9 else {0, 0, 1}
    u: vec3 = cross3(up, helper)
    u = u / math.sqrt(dot3(u, u))
    v: vec3 = cross3(up, u)
    inside: vec3 = (a + b) * 0.5
    for k in 0 ..< n {
        a0: f32 = f32(k) / f32(n) * 2 * math.PI
        a1: f32 = f32(k + 1) / f32(n) * 2 * math.PI
        d0: vec3 = (u * math.cos(a0) + v * math.sin(a0)) * radius
        d1: vec3 = (u * math.cos(a1) + v * math.sin(a1)) * radius
        // a side's normal is radial, so the middle of the axis is inside for it as for the caps
        addOutward(buffer, {a + d0, a + d1, b + d1}, inside)
        addOutward(buffer, {a + d0, b + d1, b + d0}, inside)
        addOutward(buffer, {a, a + d1, a + d0}, inside)
        addOutward(buffer, {b, b + d0, b + d1}, inside)
    }
}

// A flat ground: the rectangle (x, z) from `low` to `high` at height `y`, two triangles facing up
BufferAddGround :: proc(buffer: ^Buffer, low, high: [2]f32, y: f32) {
    if !BufferReserve(buffer, 2) {
        return
    }
    BufferAdd(buffer, Triangle{{low.x, y, low.y}, {low.x, y, high.y}, {high.x, y, low.y}})
    BufferAdd(buffer, Triangle{{high.x, y, high.y}, {high.x, y, low.y}, {low.x, y, high.y}})
}
