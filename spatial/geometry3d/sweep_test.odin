#+build !js
package geometry3d

import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:testing"

// Tests of obb.odin and sweep.odin (the same web reason as geometry3d_test.odin).

random_vec :: proc(range: f32) -> vec3 {
    return {(rand.float32() * 2 - 1) * range, (rand.float32() * 2 - 1) * range, (rand.float32() * 2 - 1) * range}
}

random_obb :: proc(range: f32) -> Obb {
    axis: vec3 = linalg.normalize0(random_vec(1) + {0, 0.01, 0})
    q: quaternion128 = linalg.quaternion_angle_axis_f32(rand.float32() * math.TAU, axis)
    return ObbFromQuaternion(random_vec(range), {0.5 + rand.float32() * 1.5, 0.5 + rand.float32() * 1.5, 0.5 + rand.float32() * 1.5}, q)
}

@(test)
test_an_oriented_box_with_no_turn_acts_like_the_plain_box :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(21)
    for _ in 0 ..< 300 {
        b: Box = BoxFromCentre(random_vec(3), {1 + rand.float32(), 1 + rand.float32(), 1 + rand.float32()})
        o: Obb = ObbFromBox(b)
        p: vec3 = random_vec(6)
        testing.expect(t, near(ClosestObbPoint(o, p), ClosestBoxPoint(b, p)), "closest point")
        testing.expect(t, ContainsObbPoint(o, p) == ContainsBoxPoint(b, p), "contains")
        ray: Ray = RayMake(random_vec(8), random_vec(2))
        h1, ok1 := RaycastObb(ray, o)
        h2, ok2 := RaycastBox(ray, b)
        testing.expect(t, ok1 == ok2, "ray hit agrees")
        if ok1 && ok2 { testing.expect(t, math.abs(h1.t - h2.t) < 1e-4 && near(h1.normal, h2.normal), "ray hit equal") }
        testing.expect(t, near(ObbBounds(o).min, b.min) && near(ObbBounds(o).max, b.max), "bounds")
    }
}

@(test)
test_a_turned_box_is_hit_on_its_slanted_face :: proc(t: ^testing.T) {
    // a unit cube turned 45 degrees about y: its corner points along x, at distance sqrt(2) from the centre
    q: quaternion128 = linalg.quaternion_angle_axis_f32(math.PI / 4, {0, 1, 0})
    o: Obb = ObbFromQuaternion({0, 0, 0}, {1, 1, 1}, q)
    h, ok := RaycastObb({{-10, 0, 0}, {1, 0, 0}}, o)
    testing.expect(t, ok && math.abs(h.t - (10 - math.SQRT_TWO)) < 1e-4, "hits the corner edge")
    testing.expect(t, ContainsObbPoint(o, {1.3, 0, 0}) && !ContainsObbPoint(o, {1.5, 0, 0}), "corner reach")
    bounds: Box = ObbBounds(o)
    testing.expect(t, math.abs(bounds.max.x - math.SQRT_TWO) < 1e-4 && math.abs(bounds.max.y - 1) < 1e-4, "bounds")
}

@(test)
test_oriented_box_overlap_and_push_out :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(22)
    pairs: int
    for _ in 0 ..< 2000 {
        a: Obb = random_obb(2)
        b: Obb = random_obb(2)
        overlap: bool = OverlapsObbObb(a, b)
        // a point of one inside the other proves an overlap
        for _ in 0 ..< 20 {
            p: vec3 = ObbToWorld(a, {(rand.float32() * 2 - 1) * a.half.x, (rand.float32() * 2 - 1) * a.half.y, (rand.float32() * 2 - 1) * a.half.z})
            if ContainsObbPoint(b, p) { testing.expect(t, overlap, "a shared point means an overlap") }
        }
        contact, ok := PenetrationObbObb(a, b)
        testing.expect(t, ok == overlap, "penetration agrees with overlaps")
        if !ok { continue }
        pairs += 1
        moved: Obb = b
        moved.centre += contact.normal * (contact.depth + 1e-3)
        testing.expect(t, !OverlapsObbObb(a, moved), "moving by the depth separates")
    }
    testing.expect(t, pairs > 200, "enough overlapping pairs")
}

@(test)
test_sphere_against_an_oriented_box :: proc(t: ^testing.T) {
    q: quaternion128 = linalg.quaternion_angle_axis_f32(0.7, linalg.normalize0(vec3{1, 2, 3}))
    o: Obb = ObbFromQuaternion({1, 2, 3}, {1, 2, 0.5}, q)
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(23)
    for _ in 0 ..< 500 {
        s: Sphere = {random_vec(4) + {1, 2, 3}, 0.3 + rand.float32()}
        d: f32 = linalg.length(s.centre - ClosestObbPoint(o, s.centre))
        testing.expect(t, OverlapsSphereObb(s, o) == (d <= s.radius), "overlap by distance")
        c, ok := PenetrationSphereObb(s, o)
        testing.expect(t, ok == (d <= s.radius), "penetration agrees")
        if ok {
            // the box moves by normal * depth: the sphere then only touches it
            moved: Obb = o
            moved.centre += c.normal * (c.depth + 1e-3)
            testing.expect(t, !OverlapsSphereObb(s, moved), "moving by the depth separates")
        }
    }
}

// How far the moving sphere's centre is from the still shape (0 inside it); the stepping check below asks it at every step
Distance :: proc(p: vec3, data: rawptr) -> f32

// Walks the move in small steps: a reported hit has to sit at distance `radius` from the shape with no earlier step closer than that, and a miss has to keep that distance all the
// way. Paths that start in contact are not judged here.
checkSweep :: proc(t: ^testing.T, centre: vec3, radius: f32, delta: vec3, hit: SweepHit, ok: bool, distance: Distance, data: rawptr, label: string) {
    STEPS :: 4000
    if distance(centre, data) < radius { return }
    first: f32 = -1
    for i in 0 ..= STEPS {
        f: f32 = f32(i) / STEPS
        if distance(centre + delta * f, data) < radius - 2e-3 {
            first = f
            break
        }
    }
    if !ok {
        testing.expectf(t, first < 0, "%s: no hit reported but the sphere is inside at %v", label, first)
        return
    }
    testing.expectf(t, math.abs(distance(centre + delta * hit.t, data) - radius) < 2e-3, "%s: at the hit the sphere should touch", label)
    testing.expectf(t, first < 0 || first >= hit.t - 1e-4, "%s: hit at %v but the sphere is already inside at %v", label, hit.t, first)
    testing.expectf(t, first < 0 || first <= hit.t + 0.01, "%s: hit at %v much before the path enters, at %v", label, hit.t, first)
    testing.expect(t, linalg.dot(hit.normal, delta) <= 0, "the normal faces the motion")
    testing.expect(t, math.abs(linalg.length(hit.normal) - 1) < 1e-3 || hit.normal == {}, "unit normal")
}

@(test)
test_sphere_sweeps_match_stepping :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(31)
    hits: [6]int
    for _ in 0 ..< 400 {
        centre: vec3 = random_vec(6)
        radius: f32 = 0.3 + rand.float32()
        delta: vec3 = random_vec(12)
        mover: Sphere = {centre, radius}

        other: Sphere = {random_vec(4), 0.5 + rand.float32() * 2}
        h, ok := SweepSphereSphere(mover, delta, other)
        checkSweep(t, centre, radius, delta, h, ok, proc(p: vec3, data: rawptr) -> f32 {
            s: ^Sphere = cast(^Sphere)data
            return linalg.length(p - ClosestSpherePoint(s^, p))
        }, &other, "sphere")
        if ok { hits[0] += 1 }

        capsule: Capsule = {random_vec(4), random_vec(4), 0.3 + rand.float32()}
        h, ok = SweepSphereCapsule(mover, delta, capsule)
        checkSweep(t, centre, radius, delta, h, ok, proc(p: vec3, data: rawptr) -> f32 {
            c: ^Capsule = cast(^Capsule)data
            return linalg.length(p - ClosestCapsulePoint(c^, p))
        }, &capsule, "capsule")
        if ok { hits[1] += 1 }

        box: Box = BoxFromCentre(random_vec(4), {0.5 + rand.float32() * 2, 0.5 + rand.float32() * 2, 0.5 + rand.float32() * 2})
        h, ok = SweepSphereBox(mover, delta, box)
        checkSweep(t, centre, radius, delta, h, ok, proc(p: vec3, data: rawptr) -> f32 {
            b: ^Box = cast(^Box)data
            return linalg.length(p - ClosestBoxPoint(b^, p))
        }, &box, "box")
        if ok { hits[2] += 1 }

        tri: Triangle = {random_vec(6), random_vec(6), random_vec(6)}
        h, ok = SweepSphereTriangle(mover, delta, tri)
        checkSweep(t, centre, radius, delta, h, ok, proc(p: vec3, data: rawptr) -> f32 {
            tr: ^Triangle = cast(^Triangle)data
            return linalg.length(p - ClosestTrianglePoint(tr^, p))
        }, &tri, "triangle")
        if ok { hits[3] += 1 }

        obb: Obb = random_obb(3)
        h, ok = SweepSphereObb(mover, delta, obb)
        checkSweep(t, centre, radius, delta, h, ok, proc(p: vec3, data: rawptr) -> f32 {
            o: ^Obb = cast(^Obb)data
            return linalg.length(p - ClosestObbPoint(o^, p))
        }, &obb, "obb")
        if ok { hits[4] += 1 }

        plane: Plane = PlaneFromPointNormal(random_vec(3), random_vec(1))
        h, ok = SweepSpherePlane(mover, delta, plane)
        checkSweep(t, centre, radius, delta, h, ok, proc(p: vec3, data: rawptr) -> f32 {
            pl: ^Plane = cast(^Plane)data
            return math.abs(PlaneDistance(pl^, p))
        }, &plane, "plane")
        if ok { hits[5] += 1 }
    }
    for count, i in hits { testing.expectf(t, count > 20, "shape %d was hit only %d times of 400", i, count) }
}

@(test)
test_sweep_contacts_on_faces_edges_and_corners_of_a_box :: proc(t: ^testing.T) {
    b: Box = {{-1, -1, -1}, {1, 1, 1}}
    s: Sphere = {{0, 0, 5}, 0.5}
    h, ok := SweepSphereBox(s, {0, 0, -10}, b)
    testing.expect(t, ok && math.abs(h.t - 0.35) < 1e-4 && near(h.normal, {0, 0, 1}) && near(h.point, {0, 0, 1}), "face")
    // along the top edge x = 1, z = 1: the contact normal leans 45 degrees
    h, ok = SweepSphereBox({{3, 0, 3}, 0.5}, {-4, 0, -4}, b)
    testing.expect(t, ok && near(h.normal, {math.SQRT_TWO / 2, 0, math.SQRT_TWO / 2}, 1e-3) && near(h.point, {1, 0, 1}, 1e-3), "edge")
    // straight at a corner: the centre stops one radius from it
    h, ok = SweepSphereBox({{4, 4, 4}, 0.5}, {-8, -8, -8}, b)
    corner_gap: f32 = linalg.length(vec3{4, 4, 4} + vec3{-8, -8, -8} * h.t - vec3{1, 1, 1})
    testing.expect(t, ok && math.abs(corner_gap - 0.5) < 1e-3 && near(h.point, {1, 1, 1}, 1e-3), "corner")
    // passes beside the box
    _, ok = SweepSphereBox({{3, 0, 3}, 0.5}, {0, 0, -10}, b)
    testing.expect(t, !ok, "miss")
}

@(test)
test_sweeps_that_start_in_contact :: proc(t: ^testing.T) {
    b: Box = {{-1, -1, -1}, {1, 1, 1}}
    resting: Sphere = {{0, 0, 1.5}, 0.5}           // touching the top face
    _, ok := SweepSphereBox(resting, {0, 0, 1}, b)
    testing.expect(t, !ok, "moving away is free")
    _, ok = SweepSphereBox(resting, {3, 0, 0}, b)
    testing.expect(t, !ok, "running along is free")
    h: SweepHit
    h, ok = SweepSphereBox(resting, {0, 0, -1}, b)
    testing.expect(t, ok && h.t == 0 && near(h.normal, {0, 0, 1}), "moving in stops at once")
    sunk: Sphere = {{0, 0, 1.2}, 0.5}              // overlaps by 0.3
    h, ok = SweepSphereBox(sunk, {0, 0, -1}, b)
    testing.expect(t, ok && h.t == 0 && near(h.normal, {0, 0, 1}), "overlapping and moving in")
    _, ok = SweepSphereBox(sunk, {0, 0, 1}, b)
    testing.expect(t, !ok, "overlapping and leaving is free")
    h, ok = SweepSphereBox({{0, 0, 0}, 0.5}, {1, 0, 0}, b)
    testing.expect(t, ok && h.t == 0 && h.normal == {}, "centre inside the solid")
    _, ok = SweepSphereBox({{0, 5, 0}, 0.5}, {}, b)
    testing.expect(t, !ok, "no move, no hit")
}

@(test)
test_box_sweeps_match_stepping :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(41)
    STEPS :: 2000
    hits: int
    for _ in 0 ..< 600 {
        moving: Box = BoxFromCentre(random_vec(6), {0.3 + rand.float32(), 0.3 + rand.float32(), 0.3 + rand.float32()})
        other: Box = BoxFromCentre(random_vec(4), {0.5 + rand.float32() * 2, 0.5 + rand.float32() * 2, 0.5 + rand.float32() * 2})
        delta: vec3 = random_vec(12)
        if OverlapsBoxBox(moving, other) { continue }
        h, ok := SweepBoxBox(moving, delta, other)
        first: f32 = -1
        for i in 0 ..= STEPS {
            f: f32 = f32(i) / STEPS
            if OverlapsBoxBox({moving.min + delta * f, moving.max + delta * f}, other) {
                first = f
                break
            }
        }
        testing.expectf(t, ok == (first >= 0), "hit %v, stepping %v", ok, first)
        if ok && first >= 0 {
            hits += 1
            testing.expectf(t, h.t <= first + 1e-4 && h.t >= first - 2.0 / STEPS, "fraction %v against stepping %v", h.t, first)
            testing.expect(t, linalg.dot(h.normal, delta) < 0, "normal faces the motion")
        }
    }
    testing.expect(t, hits > 40, "enough boxes were hit")
    // touching: a box on top of another can slide but not sink
    base: Box = {{-1, -1, -1}, {1, 1, 1}}
    top: Box = {{-0.5, 1, -0.5}, {0.5, 2, 0.5}}
    _, ok := SweepBoxBox(top, {3, 0, 0}, base)
    testing.expect(t, !ok, "sliding along the top")
    h, got := SweepBoxBox(top, {0, -1, 0}, base)
    testing.expect(t, got && h.t == 0 && near(h.normal, {0, 1, 0}), "sinking stops")
}

segmentHitsTriangle :: proc(a, b: vec3, tri: Triangle) -> bool {
    length: f32 = linalg.length(b - a)
    _, ok := RaycastTriangle({a, (b - a) / length}, tri, length)
    return ok
}

@(test)
test_triangle_triangle_overlap_matches_edges_through_faces :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(51)
    overlapping: int
    for _ in 0 ..< 3000 {
        a: Triangle = {random_vec(2), random_vec(2), random_vec(2)}
        b: Triangle = {random_vec(2), random_vec(2), random_vec(2)}
        // two triangles that are not in one plane meet exactly when an edge of one goes through the other
        expected: bool = segmentHitsTriangle(a.a, a.b, b) || segmentHitsTriangle(a.b, a.c, b) || segmentHitsTriangle(a.c, a.a, b) ||
                         segmentHitsTriangle(b.a, b.b, a) || segmentHitsTriangle(b.b, b.c, a) || segmentHitsTriangle(b.c, b.a, a)
        if expected { overlapping += 1 }
        testing.expect(t, OverlapsTriangleTriangle(a, b) == expected, "agrees with edge tests")
    }
    testing.expect(t, overlapping > 200, "enough overlapping pairs")
    flat: Triangle = {{0, 0, 0}, {4, 0, 0}, {0, 4, 0}}
    testing.expect(t, OverlapsTriangleTriangle(flat, {{1, 1, 0}, {5, 1, 0}, {1, 5, 0}}), "coplanar overlap")
    testing.expect(t, !OverlapsTriangleTriangle(flat, {{3, 3, 0}, {6, 3, 0}, {3, 6, 0}}), "coplanar apart")
    testing.expect(t, OverlapsTriangleTriangle(flat, {{4, 0, 0}, {6, 0, 0}, {5, 2, 0}}), "touching at a corner")
}

@(test)
test_capsule_overlaps_agree_with_sampling_the_segment :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(52)
    for _ in 0 ..< 1500 {
        c: Capsule = {random_vec(4), random_vec(4), 0.2 + rand.float32() * 0.6}
        box: Box = BoxFromCentre(random_vec(3), {0.5 + rand.float32(), 0.5 + rand.float32(), 0.5 + rand.float32()})
        tri: Triangle = {random_vec(3), random_vec(3), random_vec(3)}
        obb: Obb = random_obb(2)
        plane: Plane = PlaneFromPointNormal(random_vec(3), random_vec(1))
        low_box, low_tri, low_obb, low_plane: f32 = math.F32_MAX, math.F32_MAX, math.F32_MAX, math.F32_MAX
        for i in 0 ..= 400 {
            p: vec3 = c.a + (c.b - c.a) * (f32(i) / 400)
            low_box = min(low_box, linalg.length(p - ClosestBoxPoint(box, p)))
            low_tri = min(low_tri, DistanceTrianglePoint(tri, p))
            low_obb = min(low_obb, linalg.length(p - ClosestObbPoint(obb, p)))
            low_plane = min(low_plane, math.abs(PlaneDistance(plane, p)))
        }
        // sampling can only miss a little: inside the radius by a margin it must overlap, outside by a margin it must not
        margin: f32 = 0.02
        if low_box < c.radius - margin { testing.expect(t, OverlapsCapsuleBox(c, box), "box overlap") }
        if low_box > c.radius + margin { testing.expect(t, !OverlapsCapsuleBox(c, box), "box apart") }
        if low_tri < c.radius - margin { testing.expect(t, OverlapsCapsuleTriangle(c, tri), "triangle overlap") }
        if low_tri > c.radius + margin { testing.expect(t, !OverlapsCapsuleTriangle(c, tri), "triangle apart") }
        if low_obb < c.radius - margin { testing.expect(t, OverlapsCapsuleObb(c, obb), "obb overlap") }
        if low_obb > c.radius + margin { testing.expect(t, !OverlapsCapsuleObb(c, obb), "obb apart") }
        if low_plane < c.radius - margin { testing.expect(t, OverlapsCapsulePlane(c, plane), "plane overlap") }
        if low_plane > c.radius + margin && (PlaneDistance(plane, c.a) < 0) == (PlaneDistance(plane, c.b) < 0) {
            testing.expect(t, !OverlapsCapsulePlane(c, plane), "plane apart")
        }
    }
}

// Moves the capsule in steps and finds the first step that touches; the sweep has to stop between that step and the one before it
checkCapsuleSweep :: proc(t: ^testing.T, c: Capsule, delta: vec3, hit: SweepHit, ok: bool, touches: proc(c: Capsule, data: rawptr) -> bool, data: rawptr, label: string) -> bool {
    STEPS :: 3000
    if touches(c, data) { return false }
    first: int = -1
    for i in 0 ..= STEPS {
        f: f32 = f32(i) / STEPS
        if touches({c.a + delta * f, c.b + delta * f, c.radius}, data) {
            first = i
            break
        }
    }
    if first >= 0 {
        testing.expectf(t, ok, "%s: steps touch at %d but no hit", label, first)
        if ok {
            testing.expectf(t, hit.t * STEPS <= f32(first) + 0.01 && hit.t * STEPS >= f32(first) - 1.01, "%s: fraction %v, steps say %v", label, hit.t, f32(first) / STEPS)
            testing.expectf(t, linalg.dot(hit.normal, delta) <= 1e-4, "%s: the normal faces the motion", label)
        }
        return ok
    }
    if ok {
        // a graze the steps jumped over: the capsule must at least be at touching distance there
        slightly: Capsule = {c.a + delta * hit.t, c.b + delta * hit.t, c.radius + 5e-3}
        testing.expectf(t, touches(slightly, data), "%s: hit at %v but the steps never touch and it is not a graze", label, hit.t)
    }
    return ok
}

@(test)
test_capsule_sweeps_match_stepping :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(61)
    hits: [7]int
    for _ in 0 ..< 400 {
        centre: vec3 = random_vec(5)
        c: Capsule = {centre, centre + linalg.normalize0(random_vec(1) + {0, 0.1, 0}) * (0.5 + rand.float32() * 1.5), 0.2 + rand.float32() * 0.5}
        delta: vec3 = random_vec(10)

        sphere: Sphere = {random_vec(3), 0.5 + rand.float32() * 1.5}
        h, ok := SweepCapsuleSphere(c, delta, sphere)
        if checkCapsuleSweep(t, c, delta, h, ok, proc(c: Capsule, d: rawptr) -> bool { return OverlapsCapsuleSphere(c, (cast(^Sphere)d)^) }, &sphere, "sphere") { hits[0] += 1 }

        other: Capsule = {random_vec(3), random_vec(3), 0.2 + rand.float32() * 0.6}
        h, ok = SweepCapsuleCapsule(c, delta, other)
        if checkCapsuleSweep(t, c, delta, h, ok, proc(c: Capsule, d: rawptr) -> bool { return OverlapsCapsuleCapsule(c, (cast(^Capsule)d)^) }, &other, "capsule") { hits[1] += 1 }

        box: Box = BoxFromCentre(random_vec(3), {0.5 + rand.float32() * 1.5, 0.5 + rand.float32() * 1.5, 0.5 + rand.float32() * 1.5})
        h, ok = SweepCapsuleBox(c, delta, box)
        if checkCapsuleSweep(t, c, delta, h, ok, proc(c: Capsule, d: rawptr) -> bool { return OverlapsCapsuleBox(c, (cast(^Box)d)^) }, &box, "box") { hits[2] += 1 }

        tri: Triangle = {random_vec(5), random_vec(5), random_vec(5)}
        h, ok = SweepCapsuleTriangle(c, delta, tri)
        if checkCapsuleSweep(t, c, delta, h, ok, proc(c: Capsule, d: rawptr) -> bool { return OverlapsCapsuleTriangle(c, (cast(^Triangle)d)^) }, &tri, "triangle") { hits[3] += 1 }

        obb: Obb = random_obb(3)
        h, ok = SweepCapsuleObb(c, delta, obb)
        if checkCapsuleSweep(t, c, delta, h, ok, proc(c: Capsule, d: rawptr) -> bool { return OverlapsCapsuleObb(c, (cast(^Obb)d)^) }, &obb, "obb") { hits[4] += 1 }

        plane: Plane = PlaneFromPointNormal(random_vec(3), random_vec(1))
        h, ok = SweepCapsulePlane(c, delta, plane)
        if checkCapsuleSweep(t, c, delta, h, ok, proc(c: Capsule, d: rawptr) -> bool { return OverlapsCapsulePlane(c, (cast(^Plane)d)^) }, &plane, "plane") { hits[5] += 1 }
    }
    for count, i in hits[:6] { testing.expectf(t, count > 20, "shape %d was hit only %d times of 400", i, count) }
}

@(test)
test_a_capsule_lands_on_a_box_and_stops_in_contact :: proc(t: ^testing.T) {
    b: Box = {{-2, -1, -2}, {2, 0, 2}}
    standing: Capsule = {{0, 1.5, 0}, {0, 3, 0}, 0.5}
    h, ok := SweepCapsuleBox(standing, {0, -5, 0}, b)
    testing.expect(t, ok && math.abs(h.t - 0.2) < 1e-4 && near(h.normal, {0, 1, 0}) && near(h.point, {0, 0, 0}), "lands on the top")
    lying: Capsule = {{-1, 1, 0}, {1, 1, 0}, 0.5}
    h, ok = SweepCapsuleBox(lying, {0, -5, 0}, b)
    testing.expect(t, ok && math.abs(h.t - 0.1) < 1e-4 && near(h.normal, {0, 1, 0}), "a lying capsule lands on its side")
    // a lying capsule over a thin wall: only its side reaches the wall
    h, ok = SweepCapsuleBox({{0, 2, -1}, {0, 2, 1}, 0.5}, {0, -5, 0}, {{-5, -5, -0.2}, {5, 0, 0.2}})
    testing.expect(t, ok && math.abs(h.t - 0.3) < 1e-4, "side against an edge")
    resting: Capsule = {{0, 0.5, 0}, {0, 2, 0}, 0.5}
    _, ok = SweepCapsuleBox(resting, {3, 0, 0}, b)
    testing.expect(t, !ok, "sliding along the top is free")
    _, ok = SweepCapsuleBox(resting, {0, 1, 0}, b)
    testing.expect(t, !ok, "leaving is free")
    h, ok = SweepCapsuleBox(resting, {0, -1, 0}, b)
    testing.expect(t, ok && h.t == 0 && near(h.normal, {0, 1, 0}), "pressing in stops at once")
}

// Shapes that are moved by `delta * f`
movedObb :: proc(o: Obb, delta: vec3, f: f32) -> Obb {
    m: Obb = o
    m.centre += delta * f
    return m
}

movedTriangle :: proc(tri: Triangle, delta: vec3, f: f32) -> Triangle {
    return {tri.a + delta * f, tri.b + delta * f, tri.c + delta * f}
}

// Steps the move and compares the first step that touches with the sweep (see checkCapsuleSweep); `touches(f)` says whether the mover at fraction f touches
checkPolySweep :: proc(t: ^testing.T, delta: vec3, hit: SweepHit, ok: bool, touches: proc(f: f32, data: rawptr) -> bool, data: rawptr, label: string) -> bool {
    STEPS :: 3000
    if touches(0, data) { return false }
    first: int = -1
    for i in 1 ..= STEPS {
        if touches(f32(i) / STEPS, data) {
            first = i
            break
        }
    }
    if first >= 0 {
        testing.expectf(t, ok, "%s: steps touch at %d but no hit", label, first)
        if ok {
            testing.expectf(t, hit.t * STEPS <= f32(first) + 0.01 && hit.t * STEPS >= f32(first) - 1.01, "%s: fraction %v, steps say %v", label, hit.t, f32(first) / STEPS)
            testing.expectf(t, linalg.dot(hit.normal, delta) <= 1e-4, "%s: the normal faces the motion", label)
        }
        return ok
    }
    if ok {
        // a graze the steps jumped over: something has to touch within a hair after the hit
        near_hit: bool
        for k in 0 ..= 20 { if touches(min(hit.t + f32(k) * 2e-4, 1), data) { near_hit = true } }
        testing.expectf(t, near_hit, "%s: hit at %v but the steps never touch", label, hit.t)
    }
    return ok
}

PolyPair :: struct {
    mover_obb:  Obb,
    mover_tri:  Triangle,
    still_obb:  Obb,
    still_tri:  Triangle,
    delta:      vec3,
}

@(test)
test_oriented_box_and_triangle_sweeps_match_stepping :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(81)
    hits: [4]int
    for _ in 0 ..< 500 {
        pair: PolyPair = {
            mover_obb = random_obb(5),
            mover_tri = {random_vec(5), random_vec(5), random_vec(5)},
            still_obb = random_obb(3),
            still_tri = {random_vec(4), random_vec(4), random_vec(4)},
            delta = random_vec(10),
        }
        pair.mover_obb.half *= 0.6
        h, ok := SweepObbObb(pair.mover_obb, pair.delta, pair.still_obb)
        if checkPolySweep(t, pair.delta, h, ok, proc(f: f32, d: rawptr) -> bool {
            p: ^PolyPair = cast(^PolyPair)d
            return OverlapsObbObb(movedObb(p.mover_obb, p.delta, f), p.still_obb)
        }, &pair, "obb/obb") { hits[0] += 1 }

        h, ok = SweepObbTriangle(pair.mover_obb, pair.delta, pair.still_tri)
        if checkPolySweep(t, pair.delta, h, ok, proc(f: f32, d: rawptr) -> bool {
            p: ^PolyPair = cast(^PolyPair)d
            return OverlapsObbTriangle(movedObb(p.mover_obb, p.delta, f), p.still_tri)
        }, &pair, "obb/triangle") { hits[1] += 1 }

        h, ok = SweepTriangleObb(pair.mover_tri, pair.delta, pair.still_obb)
        if checkPolySweep(t, pair.delta, h, ok, proc(f: f32, d: rawptr) -> bool {
            p: ^PolyPair = cast(^PolyPair)d
            return OverlapsObbTriangle(p.still_obb, movedTriangle(p.mover_tri, p.delta, f))
        }, &pair, "triangle/obb") { hits[2] += 1 }

        h, ok = SweepTriangleTriangle(pair.mover_tri, pair.delta, pair.still_tri)
        if checkPolySweep(t, pair.delta, h, ok, proc(f: f32, d: rawptr) -> bool {
            p: ^PolyPair = cast(^PolyPair)d
            return OverlapsTriangleTriangle(movedTriangle(p.mover_tri, p.delta, f), p.still_tri)
        }, &pair, "triangle/triangle") { hits[3] += 1 }
    }
    for count, i in hits { testing.expectf(t, count > 20, "pair %d was hit only %d times of 500", i, count) }
}

@(test)
test_a_turned_box_lands_on_a_floor_and_a_triangle_on_a_box :: proc(t: ^testing.T) {
    floor: Obb = ObbFromBox({{-10, -1, -10}, {10, 0, 10}})
    // a cube turned 45 degrees about z rests on its corner: the lowest point is sqrt(2) below the centre
    q: quaternion128 = linalg.quaternion_angle_axis_f32(math.PI / 4, {0, 0, 1})
    cube: Obb = ObbFromQuaternion({0, 5, 0}, {1, 1, 1}, q)
    h, ok := SweepObbObb(cube, {0, -10, 0}, floor)
    testing.expect(t, ok && math.abs(h.t - (5 - math.SQRT_TWO) / 10) < 1e-4 && near(h.normal, {0, 1, 0}) && math.abs(h.point.y) < 1e-4, "lands on its corner")
    // a triangle above a box, falling
    tri: Triangle = {{-1, 3, -1}, {1, 3, -1}, {0, 3, 1}}
    h, ok = SweepTriangleObb(tri, {0, -6, 0}, floor)
    testing.expect(t, ok && math.abs(h.t - 0.5) < 1e-4 && near(h.normal, {0, 1, 0}), "triangle lands")
    // resting: free along and away, stopped into
    resting: Obb = ObbFromBox({{-1, 0, -1}, {1, 2, 1}})
    _, ok = SweepObbObb(resting, {3, 0, 0}, floor)
    testing.expect(t, !ok, "sliding along is free")
    _, ok = SweepObbObb(resting, {0, 1, 0}, floor)
    testing.expect(t, !ok, "leaving is free")
    h, ok = SweepObbObb(resting, {0, -1, 0}, floor)
    testing.expect(t, ok && h.t == 0 && near(h.normal, {0, 1, 0}), "pressing in stops at once")
    // two triangles crossing: an edge through a face
    h, ok = SweepTriangleTriangle({{-1, 2, 0}, {1, 2, 0}, {0, 2, 2}}, {0, -4, 0}, {{-2, 0, -1}, {2, 0, -1}, {0, 0, 3}})
    testing.expect(t, ok && math.abs(h.t - 0.5) < 1e-4, "triangle on triangle")
}
