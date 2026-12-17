package geometry3d

import "core:math"
import "core:math/linalg"

// A box with any orientation: a centre, the half size along each of its own axes and those axes (unit length, at right angles to each other, a hand written struct is
// trusted). Most queries move the other shape into the box's own frame, where the box is the plain `Box{-half, half}`, and move the answer back.

Obb :: struct {
    centre: vec3,
    half:   vec3,
    axes:   [3]vec3,
}

ObbFromBox :: proc(b: Box) -> Obb {
    return {BoxCentre(b), BoxHalfSize(b), {{1, 0, 0}, {0, 1, 0}, {0, 0, 1}}}
}

// The box turned by a unit quaternion
ObbFromQuaternion :: proc(centre, half: vec3, q: quaternion128) -> Obb {
    return {
        centre,
        half,
        {
            linalg.quaternion_mul_vector3(q, vec3{1, 0, 0}),
            linalg.quaternion_mul_vector3(q, vec3{0, 1, 0}),
            linalg.quaternion_mul_vector3(q, vec3{0, 0, 1}),
        },
    }
}

// Coordinates along the box's axes, measured from its centre
ObbToLocal :: proc(o: Obb, p: vec3) -> vec3 {
    d: vec3 = p - o.centre
    return {linalg.dot(d, o.axes[0]), linalg.dot(d, o.axes[1]), linalg.dot(d, o.axes[2])}
}

ObbToWorld :: proc(o: Obb, local: vec3) -> vec3 {
    return o.centre + ObbDirectionToWorld(o, local)
}

// Turns a direction from the box's frame to the world (no centre added)
ObbDirectionToWorld :: proc(o: Obb, local: vec3) -> vec3 {
    return o.axes[0] * local.x + o.axes[1] * local.y + o.axes[2] * local.z
}

ObbDirectionToLocal :: proc(o: Obb, d: vec3) -> vec3 {
    return {linalg.dot(d, o.axes[0]), linalg.dot(d, o.axes[1]), linalg.dot(d, o.axes[2])}
}

// The axis aligned box around it (for a tree or a grid)
ObbBounds :: proc(o: Obb) -> Box {
    reach: vec3 = {}
    for i in 0 ..< 3 { reach += abs_vec(o.axes[i]) * o.half[i] }
    return {o.centre - reach, o.centre + reach}
}

// Same bit order as BoxCorners
ObbCorners :: proc(o: Obb) -> (corners: [8]vec3) {
    for i in 0 ..< 8 {
        corners[i] = ObbToWorld(o, {o.half.x if i & 1 != 0 else -o.half.x, o.half.y if i & 2 != 0 else -o.half.y, o.half.z if i & 4 != 0 else -o.half.z})
    }
    return
}

obbLocalBox :: proc(o: Obb) -> Box {
    return {-o.half, o.half}
}

ClosestObbPoint :: proc(o: Obb, p: vec3) -> vec3 {
    return ObbToWorld(o, ClosestBoxPoint(obbLocalBox(o), ObbToLocal(o, p)))
}

ContainsObbPoint :: proc(o: Obb, p: vec3) -> bool {
    return ContainsBoxPoint(obbLocalBox(o), ObbToLocal(o, p))
}

RaycastObb :: proc(r: Ray, o: Obb, max_distance: f32 = math.F32_MAX) -> (hit: Hit, ok: bool) {
    local: Ray = {ObbToLocal(o, r.origin), ObbDirectionToLocal(o, r.direction)}
    h, got := RaycastBox(local, obbLocalBox(o), max_distance)
    if !got { return }
    return {h.t, ObbToWorld(o, h.point), ObbDirectionToWorld(o, h.normal)}, true
}

OverlapsSphereObb :: proc(s: Sphere, o: Obb) -> bool {
    return OverlapsSphereBox({ObbToLocal(o, s.centre), s.radius}, obbLocalBox(o))
}

// The separating axis test on the 15 axes of two boxes (3 + 3 faces, 9 edge pairs); touching counts
OverlapsObbObb :: proc(a, b: Obb) -> bool {
    _, ok := PenetrationObbObb(a, b)
    return ok
}

PenetrationSphereObb :: proc(s: Sphere, o: Obb) -> (contact: Contact, ok: bool) {
    c, got := PenetrationSphereBox({ObbToLocal(o, s.centre), s.radius}, obbLocalBox(o))
    if !got { return }
    return {ObbDirectionToWorld(o, c.normal), c.depth}, true
}

// The axis with the least overlap among the 15 separating axes is the way out. An edge axis has to be clearly shallower than the best face axis to win (parallel edges give
// no axis at all), which keeps the normal from flickering between nearly equal axes of a stack of boxes.
PenetrationObbObb :: proc(a, b: Obb) -> (contact: Contact, ok: bool) {
    d: vec3 = b.centre - a.centre
    axes: [15]vec3
    count: int = 6
    for i in 0 ..< 3 {
        axes[i] = a.axes[i]
        axes[3 + i] = b.axes[i]
    }
    for i in 0 ..< 3 {
        for j in 0 ..< 3 {
            c: vec3 = linalg.cross(a.axes[i], b.axes[j])
            length2: f32 = linalg.dot(c, c)
            if length2 < 1e-6 { continue }
            axes[count] = c / math.sqrt(length2)
            count += 1
        }
    }
    best: f32 = math.F32_MAX
    normal: vec3
    for k in 0 ..< count {
        axis: vec3 = axes[k]
        reach_a: f32 = 0
        reach_b: f32 = 0
        for i in 0 ..< 3 {
            reach_a += a.half[i] * math.abs(linalg.dot(axis, a.axes[i]))
            reach_b += b.half[i] * math.abs(linalg.dot(axis, b.axes[i]))
        }
        along: f32 = linalg.dot(axis, d)
        depth: f32 = reach_a + reach_b - math.abs(along)
        if depth < 0 { return }
        limit: f32 = best if k < 6 else best * 0.95
        if depth < limit {
            best = depth
            normal = axis if along >= 0 else -axis
        }
    }
    return {normal, best}, true
}
