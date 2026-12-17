package geometry3d

import "core:math"
import "core:math/linalg"

// The six planes of a view volume with their normals pointing INTO it (left, right, bottom, top, near, far): a point is inside when it is in front of every plane.
Frustum :: [6]Plane

// The frustum of a camera at `eye` looking along `forward`, `up` only says which way is up (it need not be exact or unit length). `fov_y` is the whole vertical angle in radians,
// `aspect` is width / height.
FrustumFromCamera :: proc(eye, forward, up: vec3, fov_y, aspect, near, far: f32) -> Frustum {
    f: vec3 = linalg.normalize0(forward)
    right: vec3 = linalg.normalize0(linalg.cross(f, up))
    u: vec3 = linalg.cross(right, f)
    ty: f32 = math.tan(fov_y * 0.5)
    tx: f32 = ty * aspect
    // a side plane holds the eye and the line along the edge of the view: its normal is the axis turned toward the inside by the slope
    return {
        PlaneFromPointNormal(eye, right + f * tx),
        PlaneFromPointNormal(eye, -right + f * tx),
        PlaneFromPointNormal(eye, u + f * ty),
        PlaneFromPointNormal(eye, -u + f * ty),
        PlaneFromPointNormal(eye + f * near, f),
        PlaneFromPointNormal(eye + f * far, -f),
    }
}

// The frustum of a view-projection matrix (clip = matrix * point, Odin's matrix[4, 4]f32). `zero_to_one`: the depth of the clip space runs 0 to 1 (Direct3D, Vulkan, Metal) instead of -1 to 1 (OpenGL).
FrustumFromViewProjection :: proc(m: matrix[4, 4]f32, zero_to_one: bool = false) -> Frustum {
    row :: proc(m: matrix[4, 4]f32, i: int) -> [4]f32 { return {m[i, 0], m[i, 1], m[i, 2], m[i, 3]} }
    r0, r1, r2, r3 := row(m, 0), row(m, 1), row(m, 2), row(m, 3)
    near: [4]f32 = r2 if zero_to_one else r3 + r2
    sums: [6][4]f32 = {r3 + r0, r3 - r0, r3 + r1, r3 - r1, near, r3 - r2}
    frustum: Frustum
    for s, i in sums {
        n: vec3 = {s.x, s.y, s.z}
        length: f32 = linalg.length(n)
        if length == 0 { continue }
        frustum[i] = {n / length, -s.w / length}
    }
    return frustum
}

ContainsFrustumPoint :: proc(f: Frustum, p: vec3) -> bool {
    for plane in f {
        if PlaneDistance(plane, p) < 0 { return false }
    }
    return true
}

// A sphere that is inside or crosses the frustum (touching counts). Conservative at the corners: a sphere beyond a corner but in front of every plane is reported.
OverlapsFrustumSphere :: proc(f: Frustum, s: Sphere) -> bool {
    for plane in f {
        if PlaneDistance(plane, s.centre) < -s.radius { return false }
    }
    return true
}

// A box that is inside or crosses the frustum (touching counts). Conservative at the corners and edges: a box that is in front of the far side of every plane but outside of the volume is
// reported (never the other way round: a box that touches the volume is always reported), which is what culling wants.
OverlapsFrustumBox :: proc(f: Frustum, b: Box) -> bool {
    centre: vec3 = BoxCentre(b)
    half: vec3 = BoxHalfSize(b)
    for plane in f {
        // the corner of the box farthest along the normal: when even that one is behind the plane, the whole box is
        if PlaneDistance(plane, centre) + linalg.dot(half, abs_vec(plane.normal)) < 0 { return false }
    }
    return true
}
