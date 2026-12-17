#+build !js
package geometry3d

import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:testing"

// The library builds for the web, `core:testing` does not: the tests live here.

near :: proc(a, b: vec3, tolerance: f32 = 1e-4) -> bool {
    return linalg.length(a - b) <= tolerance
}

@(test)
test_plane_from_points_faces_by_the_right_hand_rule :: proc(t: ^testing.T) {
    p: Plane = PlaneFromPoints({0, 0, 1}, {1, 0, 1}, {0, 1, 1})
    testing.expect(t, near(p.normal, {0, 0, 1}), "normal +z")
    testing.expect(t, math.abs(p.distance - 1) < 1e-5, "distance 1")
    testing.expect(t, PlaneDistance(p, {3, 4, 3}) > 1.9, "in front")
    testing.expect(t, near(ClosestPlanePoint(p, {3, 4, 3}), {3, 4, 1}), "projected")
}

@(test)
test_closest_point_of_a_triangle_in_each_region :: proc(t: ^testing.T) {
    tri: Triangle = {{0, 0, 0}, {4, 0, 0}, {0, 4, 0}}
    testing.expect(t, near(ClosestTrianglePoint(tri, {1, 1, 5}), {1, 1, 0}), "face")
    testing.expect(t, near(ClosestTrianglePoint(tri, {-2, -2, 1}), {0, 0, 0}), "corner a")
    testing.expect(t, near(ClosestTrianglePoint(tri, {6, -1, 0}), {4, 0, 0}), "corner b")
    testing.expect(t, near(ClosestTrianglePoint(tri, {-1, 6, 0}), {0, 4, 0}), "corner c")
    testing.expect(t, near(ClosestTrianglePoint(tri, {2, -3, 0}), {2, 0, 0}), "edge ab")
    testing.expect(t, near(ClosestTrianglePoint(tri, {3, 3, 0}), {2, 2, 0}), "edge bc")
    testing.expect(t, near(ClosestTrianglePoint(tri, {-3, 2, 0}), {0, 2, 0}), "edge ca")
}

@(test)
test_closest_point_of_a_triangle_is_never_beaten_by_a_sample :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    gen: rand.Generator = rand.default_random_generator(&r)
    context.random_generator = gen
    rand.reset(7)
    for _ in 0 ..< 200 {
        tri: Triangle
        for k in 0 ..< 3 { tri.a[k], tri.b[k], tri.c[k] = rand.float32() * 6 - 3, rand.float32() * 6 - 3, rand.float32() * 6 - 3 }
        p: vec3 = {rand.float32() * 10 - 5, rand.float32() * 10 - 5, rand.float32() * 10 - 5}
        found: f32 = linalg.length(p - ClosestTrianglePoint(tri, p))
        for _ in 0 ..< 40 {
            u: f32 = rand.float32()
            v: f32 = rand.float32() * (1 - u)
            sample: vec3 = tri.a + (tri.b - tri.a) * u + (tri.c - tri.a) * v
            if linalg.length(p - sample) < found - 1e-4 {
                testing.expect(t, false, "a sample of the triangle is nearer than the closest point")
                return
            }
        }
    }
}

@(test)
test_closest_points_of_two_segments :: proc(t: ^testing.T) {
    a, b, d2 := ClosestLineLine({{-1, 0, 0}, {1, 0, 0}}, {{0, -1, 2}, {0, 1, 2}})
    testing.expect(t, near(a, {0, 0, 0}) && near(b, {0, 0, 2}) && math.abs(d2 - 4) < 1e-4, "crossing in projection, 2 apart")
    a, b, d2 = ClosestLineLine({{0, 0, 0}, {1, 0, 0}}, {{3, 1, 0}, {5, 1, 0}})
    testing.expect(t, near(a, {1, 0, 0}) && near(b, {3, 1, 0}) && math.abs(d2 - 5) < 1e-4, "end points")
    a, _, d2 = ClosestLineLine({{0, 0, 0}, {2, 0, 0}}, {{0, 1, 0}, {2, 1, 0}})
    testing.expect(t, math.abs(d2 - 1) < 1e-4, "parallel")
    _, _, d2 = ClosestLineLine({{1, 1, 1}, {1, 1, 1}}, {{1, 1, 3}, {1, 1, 3}})
    testing.expect(t, math.abs(d2 - 4) < 1e-4, "two points")
}

@(test)
test_closest_points_of_solids_are_inside_for_inside_points :: proc(t: ^testing.T) {
    box: Box = {{0, 0, 0}, {2, 2, 2}}
    testing.expect(t, near(ClosestBoxPoint(box, {1, 1, 1}), {1, 1, 1}), "inside box")
    testing.expect(t, near(ClosestBoxPoint(box, {5, 1, -3}), {2, 1, 0}), "outside box")
    s: Sphere = {{0, 0, 0}, 2}
    testing.expect(t, near(ClosestSpherePoint(s, {4, 0, 0}), {2, 0, 0}), "outside sphere")
    testing.expect(t, near(ClosestSpherePoint(s, {1, 0, 0}), {1, 0, 0}), "inside sphere")
    c: Capsule = {{0, 0, 0}, {0, 4, 0}, 1}
    testing.expect(t, near(ClosestCapsulePoint(c, {3, 2, 0}), {1, 2, 0}), "beside the capsule")
    testing.expect(t, near(ClosestCapsulePoint(c, {0, 7, 0}), {0, 5, 0}), "over the cap")
}

@(test)
test_contains :: proc(t: ^testing.T) {
    testing.expect(t, ContainsBoxPoint({{0, 0, 0}, {1, 1, 1}}, {1, 1, 1}), "corner counts")
    testing.expect(t, !ContainsBoxPoint({{0, 0, 0}, {1, 1, 1}}, {1.01, 0, 0}), "just outside")
    testing.expect(t, ContainsSphereSphere({{0, 0, 0}, 5}, {{1, 0, 0}, 3}), "inner sphere")
    testing.expect(t, !ContainsSphereSphere({{0, 0, 0}, 5}, {{3, 0, 0}, 3}), "sticks out")
    testing.expect(t, ContainsSphereBox({{0, 0, 0}, 2}, {{-1, -1, -1}, {1, 1, 1}}), "box in sphere")
    testing.expect(t, !ContainsSphereBox({{0, 0, 0}, 1.5}, {{-1, -1, -1}, {1, 1, 1}}), "corner out")
    testing.expect(t, ContainsTrianglePoint({{0, 0, 0}, {2, 0, 0}, {0, 2, 0}}, {0.5, 0.5, 0}), "on the face")
    testing.expect(t, !ContainsTrianglePoint({{0, 0, 0}, {2, 0, 0}, {0, 2, 0}}, {0.5, 0.5, 0.1}), "off the face")
    testing.expect(t, ContainsCapsulePoint({{0, 0, 0}, {0, 4, 0}, 1}, {0.9, 2, 0}), "in capsule")
    testing.expect(t, ContainsBoxSphere({{0, 0, 0}, {4, 4, 4}}, {{2, 2, 2}, 2}), "sphere in box")
}

@(test)
test_overlaps_of_the_simple_pairs :: proc(t: ^testing.T) {
    testing.expect(t, OverlapsSphereSphere({{0, 0, 0}, 1}, {{2, 0, 0}, 1}), "touching spheres")
    testing.expect(t, !OverlapsSphereSphere({{0, 0, 0}, 1}, {{2.01, 0, 0}, 1}), "apart spheres")
    testing.expect(t, OverlapsBoxBox({{0, 0, 0}, {1, 1, 1}}, {{1, 1, 1}, {2, 2, 2}}), "touching boxes")
    testing.expect(t, !OverlapsBoxBox({{0, 0, 0}, {1, 1, 1}}, {{0, 1.1, 0}, {1, 2, 1}}), "apart boxes")
    testing.expect(t, OverlapsSphereBox({{3, 0.5, 0.5}, 2.1}, {{0, 0, 0}, {1, 1, 1}}), "sphere reaches the face")
    testing.expect(t, !OverlapsSphereBox({{3, 3, 3}, 2}, {{0, 0, 0}, {1, 1, 1}}), "sphere misses the corner")
    plane: Plane = {{0, 1, 0}, 0}
    testing.expect(t, OverlapsSpherePlane({{0, 0.5, 0}, 1}, plane), "sphere crosses")
    testing.expect(t, !OverlapsSpherePlane({{0, 2, 0}, 1}, plane), "sphere above")
    testing.expect(t, OverlapsBoxPlane({{-1, -1, -1}, {1, 1, 1}}, plane), "box crosses")
    testing.expect(t, !OverlapsBoxPlane({{-1, 1, -1}, {1, 2, 1}}, plane), "box above")
    testing.expect(t, OverlapsLinePlane({{0, -1, 0}, {0, 1, 0}}, plane), "segment crosses")
    testing.expect(t, !OverlapsLinePlane({{0, 1, 0}, {0, 2, 0}}, plane), "segment above")
    testing.expect(t, OverlapsCapsuleCapsule({{0, 0, 0}, {0, 4, 0}, 1}, {{1.5, 2, 0}, {1.5, 6, 0}, 1}), "capsules side by side")
    testing.expect(t, !OverlapsCapsuleCapsule({{0, 0, 0}, {0, 4, 0}, 1}, {{3, 2, 0}, {3, 6, 0}, 1}), "capsules apart")
    testing.expect(t, OverlapsCapsuleSphere({{0, 0, 0}, {0, 4, 0}, 1}, {{1.8, 2, 0}, 1}), "capsule and sphere")
    testing.expect(t, OverlapsLineSphere({{-3, 0, 0}, {3, 0, 0}}, {{0, 0.5, 0}, 1}), "segment through sphere")
    testing.expect(t, !OverlapsLineSphere({{-3, 0, 0}, {-2, 0, 0}}, {{0, 0, 0}, 1}), "segment stops short")
    testing.expect(t, OverlapsLineBox({{-3, 0.5, 0.5}, {3, 0.5, 0.5}}, {{0, 0, 0}, {1, 1, 1}}), "segment through box")
    testing.expect(t, !OverlapsLineBox({{-3, 0.5, 0.5}, {-1, 0.5, 0.5}}, {{0, 0, 0}, {1, 1, 1}}), "segment before box")
    testing.expect(t, OverlapsLineBox({{0.2, 0.5, 0.5}, {0.4, 0.5, 0.5}}, {{0, 0, 0}, {1, 1, 1}}), "segment inside box")
}

@(test)
test_box_and_triangle_by_the_separating_axes :: proc(t: ^testing.T) {
    box: Box = {{0, 0, 0}, {2, 2, 2}}
    testing.expect(t, OverlapsBoxTriangle(box, {{1, 1, 1}, {1.5, 1, 1}, {1, 1.5, 1}}), "inside")
    testing.expect(t, OverlapsBoxTriangle(box, {{-1, 1, 1}, {3, 1, 1}, {1, 1, 4}}), "cuts through")
    testing.expect(t, !OverlapsBoxTriangle(box, {{3, 0, 0}, {4, 0, 0}, {3, 1, 0}}), "beside")
    // the plane of this triangle passes the box's corner at a distance, only an edge cross axis separates them
    testing.expect(t, !OverlapsBoxTriangle(box, {{2.5, 2.5, -1}, {2.5, 3.5, 3}, {4, 2.5, 3}}), "near the corner")
    testing.expect(t, OverlapsBoxTriangle(box, {{2, 2, 2}, {3, 3, 3}, {3, 2, 3}}), "touching a corner")
}

@(test)
test_box_triangle_agrees_with_sampling :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    gen: rand.Generator = rand.default_random_generator(&r)
    context.random_generator = gen
    rand.reset(11)
    box: Box = {{-1, -1, -1}, {1, 1, 1}}
    for _ in 0 ..< 400 {
        tri: Triangle
        for k in 0 ..< 3 { tri.a[k], tri.b[k], tri.c[k] = rand.float32() * 6 - 3, rand.float32() * 6 - 3, rand.float32() * 6 - 3 }
        sampled: bool
        for i in 0 ..< 30 {
            for j in 0 ..< 30 - i {
                u: f32 = f32(i) / 29
                v: f32 = f32(j) / 29
                if ContainsBoxPoint(box, tri.a + (tri.b - tri.a) * u + (tri.c - tri.a) * v) { sampled = true }
            }
        }
        // sampling can miss a thin crossing, so only a sample hit must be confirmed
        if sampled { testing.expect(t, OverlapsBoxTriangle(box, tri), "a sample is inside the box but the test says apart") }
    }
}

@(test)
test_rays_hit_planes_spheres_and_boxes_with_normals :: proc(t: ^testing.T) {
    h, ok := RaycastPlane({{0, 5, 0}, {0, -1, 0}}, {{0, 1, 0}, 0})
    testing.expect(t, ok && math.abs(h.t - 5) < 1e-5 && near(h.normal, {0, 1, 0}), "plane from above")
    _, ok = RaycastPlane({{0, 5, 0}, {1, 0, 0}}, {{0, 1, 0}, 0})
    testing.expect(t, !ok, "parallel to the plane")
    _, ok = RaycastPlane({{0, 5, 0}, {0, 1, 0}}, {{0, 1, 0}, 0})
    testing.expect(t, !ok, "plane behind")
    h, ok = RaycastSphere({{-5, 0, 0}, {1, 0, 0}}, {{0, 0, 0}, 1})
    testing.expect(t, ok && math.abs(h.t - 4) < 1e-5 && near(h.normal, {-1, 0, 0}) && near(h.point, {-1, 0, 0}), "sphere front")
    _, ok = RaycastSphere({{-5, 2, 0}, {1, 0, 0}}, {{0, 0, 0}, 1})
    testing.expect(t, !ok, "sphere miss")
    _, ok = RaycastSphere({{5, 0, 0}, {1, 0, 0}}, {{0, 0, 0}, 1})
    testing.expect(t, !ok, "sphere behind")
    h, ok = RaycastSphere({{0, 0, 0}, {1, 0, 0}}, {{0, 0, 0}, 1})
    testing.expect(t, ok && h.t == 0, "from inside hits at 0")
    _, ok = RaycastSphere({{-5, 0, 0}, {1, 0, 0}}, {{0, 0, 0}, 1}, 3)
    testing.expect(t, !ok, "too far")
    box: Box = {{0, 0, 0}, {2, 2, 2}}
    h, ok = RaycastBox({{-3, 1, 1}, {1, 0, 0}}, box)
    testing.expect(t, ok && math.abs(h.t - 3) < 1e-5 && near(h.normal, {-1, 0, 0}), "box min x face")
    h, ok = RaycastBox({{1, 5, 1}, {0, -1, 0}}, box)
    testing.expect(t, ok && math.abs(h.t - 3) < 1e-5 && near(h.normal, {0, 1, 0}), "box max y face")
    h, ok = RaycastBox({{1, 1, -4}, {0, 0, 1}}, box)
    testing.expect(t, ok && near(h.normal, {0, 0, -1}), "box min z face")
    _, ok = RaycastBox({{-3, 3, 1}, {1, 0, 0}}, box)
    testing.expect(t, !ok, "box miss, parallel")
    _, ok = RaycastBox({{-3, 1, 1}, {-1, 0, 0}}, box)
    testing.expect(t, !ok, "box behind")
    h, ok = RaycastBox({{1, 1, 1}, {0, 1, 0}}, box)
    testing.expect(t, ok && h.t == 0, "from inside the box")
    d: vec3 = linalg.normalize(vec3{1, 1, 1})
    h, ok = RaycastBox({{-1, -1, -1}, d}, box)
    testing.expect(t, ok && near(h.point, {0, 0, 0}, 1e-3), "diagonal into the corner")
}

@(test)
test_rays_hit_triangles_and_capsules :: proc(t: ^testing.T) {
    tri: Triangle = {{0, 0, 0}, {4, 0, 0}, {0, 4, 0}}
    h, ok := RaycastTriangle({{1, 1, 5}, {0, 0, -1}}, tri)
    testing.expect(t, ok && math.abs(h.t - 5) < 1e-5 && near(h.normal, {0, 0, 1}), "front face")
    h, ok = RaycastTriangle({{1, 1, -5}, {0, 0, 1}}, tri)
    testing.expect(t, ok && near(h.normal, {0, 0, -1}), "back face turns the normal")
    _, ok = RaycastTriangle({{3, 3, 5}, {0, 0, -1}}, tri)
    testing.expect(t, !ok, "outside the hypotenuse")
    _, ok = RaycastTriangle({{1, 1, 5}, {1, 0, 0}}, tri)
    testing.expect(t, !ok, "parallel")
    c: Capsule = {{0, 0, 0}, {0, 4, 0}, 1}
    h, ok = RaycastCapsule({{-5, 2, 0}, {1, 0, 0}}, c)
    testing.expect(t, ok && math.abs(h.t - 4) < 1e-4 && near(h.normal, {-1, 0, 0}), "side")
    h, ok = RaycastCapsule({{0, 9, 0}, {0, -1, 0}}, c)
    testing.expect(t, ok && math.abs(h.t - 4) < 1e-4 && near(h.normal, {0, 1, 0}), "top cap")
    _, ok = RaycastCapsule({{-5, 2, 3}, {1, 0, 0}}, c)
    testing.expect(t, !ok, "miss")
    h, ok = RaycastCapsule({{-5, -0.5, 0}, {1, 0, 0}}, c)
    testing.expect(t, ok && h.point.x < 0 && h.point.x > -1, "low cap, the sphere end")
    spheres: [3]Sphere = {{{0, 0, 10}, 1}, {{0, 0, 4}, 1}, {{0, 0, 7}, 1}}
    nearest, index := RaycastSpheres({{0, 0, 0}, {0, 0, 1}}, spheres[:])
    testing.expect(t, index == 1 && math.abs(nearest.t - 3) < 1e-5, "nearest of a slice")
}

@(test)
test_ray_hits_are_on_the_surface :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    gen: rand.Generator = rand.default_random_generator(&r)
    context.random_generator = gen
    rand.reset(3)
    box: Box = {{-1, -2, -1.5}, {2, 1, 1}}
    sphere: Sphere = {{0.5, -0.5, 0}, 1.7}
    for _ in 0 ..< 500 {
        o: vec3 = {rand.float32() * 12 - 6, rand.float32() * 12 - 6, rand.float32() * 12 - 6}
        ray: Ray = RayMake(o, {rand.float32() * 2 - 1, rand.float32() * 2 - 1, rand.float32() * 2 - 1})
        if h, ok := RaycastBox(ray, box); ok && h.t > 0 {
            testing.expect(t, ContainsBoxPoint(BoxGrow(box, 1e-3), h.point), "box hit is on the box")
            on_face: bool
            for axis in 0 ..< 3 {
                if math.abs(h.point[axis] - box.min[axis]) < 1e-3 || math.abs(h.point[axis] - box.max[axis]) < 1e-3 { on_face = true }
            }
            testing.expect(t, on_face, "box hit is on a face")
        }
        if h, ok := RaycastSphere(ray, sphere); ok && h.t > 0 {
            testing.expect(t, math.abs(linalg.length(h.point - sphere.centre) - sphere.radius) < 1e-3, "sphere hit is on the surface")
        }
    }
}

@(test)
test_penetration_moves_the_second_shape_out :: proc(t: ^testing.T) {
    c, ok := PenetrationSphereSphere({{0, 0, 0}, 1}, {{1.5, 0, 0}, 1})
    testing.expect(t, ok && near(c.normal, {1, 0, 0}) && math.abs(c.depth - 0.5) < 1e-5, "spheres")
    _, ok = PenetrationSphereSphere({{0, 0, 0}, 1}, {{3, 0, 0}, 1})
    testing.expect(t, !ok, "apart")
    c, ok = PenetrationSphereBox({{-0.5, 0.5, 0.5}, 1}, {{0, 0, 0}, {1, 1, 1}})
    testing.expect(t, ok && near(c.normal, {1, 0, 0}) && math.abs(c.depth - 0.5) < 1e-5, "sphere left of the box: the box goes +x")
    c, ok = PenetrationSphereBox({{0.5, 0.2, 0.5}, 0.3}, {{0, 0, 0}, {1, 1, 1}})
    testing.expect(t, ok && near(c.normal, {0, 1, 0}) && math.abs(c.depth - 0.5) < 1e-5, "centre inside, near the bottom: the box goes up")
    c, ok = PenetrationBoxBox({{0, 0, 0}, {2, 2, 2}}, {{1.5, 0.2, 0.2}, {3.5, 1.8, 1.8}})
    testing.expect(t, ok && near(c.normal, {1, 0, 0}) && math.abs(c.depth - 0.5) < 1e-5, "boxes along x")
    _, ok = PenetrationBoxBox({{0, 0, 0}, {1, 1, 1}}, {{2, 2, 2}, {3, 3, 3}})
    testing.expect(t, !ok, "boxes apart")
    // moving the second shape by the contact separates every overlapping pair
    a: Box = {{0, 0, 0}, {2, 2, 2}}
    b: Box = {{1, 1.6, 0.5}, {3, 3.6, 2.5}}
    c, ok = PenetrationBoxBox(a, b)
    moved: Box = {b.min + c.normal * (c.depth + 1e-3), b.max + c.normal * (c.depth + 1e-3)}
    testing.expect(t, ok && !OverlapsBoxBox(a, moved), "the pushed box is free")
}

@(test)
test_box_helpers :: proc(t: ^testing.T) {
    b: Box = BoxFromCentre({1, 2, 3}, {1, 1, 1})
    testing.expect(t, near(BoxCentre(b), {1, 2, 3}) && near(BoxHalfSize(b), {1, 1, 1}) && BoxVolume(b) == 8, "centre, half size, volume")
    m: Box = BoxMerge(b, {{5, 5, 5}, {6, 6, 6}})
    testing.expect(t, near(m.min, {0, 1, 2}) && near(m.max, {6, 6, 6}), "merge")
    corners: [8]vec3 = BoxCorners({{0, 0, 0}, {1, 2, 3}})
    testing.expect(t, near(corners[0], {0, 0, 0}) && near(corners[7], {1, 2, 3}) && near(corners[5], {1, 0, 3}), "corners")
    testing.expect(t, near(TriangleBounds({{0, 1, 2}, {3, 0, 1}, {1, 4, 0}}).max, {3, 4, 2}), "triangle bounds")
    r: Ray = RayMake({1, 1, 1}, {1, 1, 4})
    testing.expect(t, near(r.direction, {0, 0, 1}) && near(RayAt(r, 2), {1, 1, 3}), "ray make and at")
}

@(test)
test_a_camera_frustum_holds_what_the_camera_sees :: proc(t: ^testing.T) {
    f: Frustum = FrustumFromCamera({0, 0, 0}, {0, 0, -1}, {0, 1, 0}, math.to_radians(f32(90)), 2, 1, 100)
    testing.expect(t, ContainsFrustumPoint(f, {0, 0, -10}), "ahead")
    testing.expect(t, !ContainsFrustumPoint(f, {0, 0, 10}), "behind")
    testing.expect(t, !ContainsFrustumPoint(f, {0, 0, -0.5}), "before the near plane")
    testing.expect(t, !ContainsFrustumPoint(f, {0, 0, -101}), "past the far plane")
    // 90 degrees up and down: at distance 10 the half height is 10, the half width 20
    testing.expect(t, ContainsFrustumPoint(f, {19, 9, -10}) && !ContainsFrustumPoint(f, {21, 0, -10}) && !ContainsFrustumPoint(f, {0, 11, -10}) && !ContainsFrustumPoint(f, {0, -11, -10}), "the sides")
    testing.expect(t, OverlapsFrustumBox(f, {{-1, -1, -11}, {1, 1, -9}}) && !OverlapsFrustumBox(f, {{40, -1, -11}, {42, 1, -9}}), "boxes")
    testing.expect(t, OverlapsFrustumBox(f, {{-1, -1, -1.5}, {1, 1, -0.5}}), "a box through the near plane")
    testing.expect(t, OverlapsFrustumSphere(f, {{22, 0, -10}, 3}) && !OverlapsFrustumSphere(f, {{30, 0, -10}, 3}), "spheres")
}

@(test)
test_a_matrix_frustum_matches_the_camera_frustum :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(8)
    eye: vec3 = {3, 2, 5}
    target: vec3 = {-4, 1, -8}
    fov: f32 = math.to_radians(f32(60))
    camera: Frustum = FrustumFromCamera(eye, target - eye, {0, 1, 0}, fov, 1.5, 0.5, 60)
    view: matrix[4, 4]f32 = linalg.matrix4_look_at_f32(eye, target, {0, 1, 0})
    for zero_to_one in ([]bool{false, true}) {
        proj: matrix[4, 4]f32 = linalg.matrix4_perspective_f32(fov, 1.5, 0.5, 60, true)
        if zero_to_one {
            // depth z' = (z + w) / 2: the clip depth from 0 to 1
            squash: matrix[4, 4]f32 = {1, 0, 0, 0,  0, 1, 0, 0,  0, 0, 0.5, 0.5,  0, 0, 0, 1}
            proj = squash * proj
        }
        matrix_frustum: Frustum = FrustumFromViewProjection(proj * view, zero_to_one)
        agree: int
        inside: int
        for _ in 0 ..< 2000 {
            p: vec3 = {rand.float32() * 80 - 40, rand.float32() * 80 - 40, rand.float32() * 80 - 40}
            a, b := ContainsFrustumPoint(camera, p), ContainsFrustumPoint(matrix_frustum, p)
            if a == b { agree += 1 }
            if a { inside += 1 }
        }
        testing.expect(t, inside > 30, "some points are inside")
        testing.expectf(t, agree >= 1998, "zero_to_one %v: agree %d of 2000, inside %d", zero_to_one, agree, inside)
    }
}

@(test)
test_a_box_that_holds_an_inside_point_is_never_culled :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(9)
    f: Frustum = FrustumFromCamera({0, 0, 0}, {1, 0.2, -0.4}, {0, 1, 0}, math.to_radians(f32(50)), 1.3, 1, 40)
    for _ in 0 ..< 3000 {
        centre: vec3 = {rand.float32() * 80 - 40, rand.float32() * 80 - 40, rand.float32() * 80 - 40}
        b: Box = BoxFromCentre(centre, {rand.float32() * 4, rand.float32() * 4, rand.float32() * 4})
        // a sample inside of the box: when the frustum holds it the box must be reported
        sample: vec3 = b.min + (b.max - b.min) * vec3{rand.float32(), rand.float32(), rand.float32()}
        if ContainsFrustumPoint(f, sample) {
            testing.expect(t, OverlapsFrustumBox(f, b), "not culled")
        }
        s: Sphere = {centre, rand.float32() * 4}
        sample = centre + linalg.normalize0(vec3{rand.float32() - 0.5, rand.float32() - 0.5, rand.float32() - 0.5}) * s.radius * rand.float32()
        if ContainsFrustumPoint(f, sample) { testing.expect(t, OverlapsFrustumSphere(f, s), "sphere not culled") }
    }
}
