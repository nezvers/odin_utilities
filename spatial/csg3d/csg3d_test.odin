#+build !js
package csg3d

import "core:math/linalg"
import "core:math/rand"
import "core:testing"
import gm "../geometry3d"

near :: proc(a, b: f32, tolerance: f32 = 1e-3) -> bool {
    return abs(a - b) <= tolerance
}

// A tree of every kind: ((box + sphere) - capsule) with a turned box intersected with a half space, all added to the first
@(private="file")
makeScene :: proc(csg: ^Csg) -> i32 {
    box: i32 = CsgBox(csg, {{-4, -3, -4}, {4, 3, 4}})
    ball: i32 = CsgSphere(csg, {{3, 1, 0}, 3})
    body: i32 = CsgUnion(csg, box, ball)
    bore: i32 = CsgCapsule(csg, {{-6, 0, 0}, {6, 1, 1}, 1.2})
    carved: i32 = CsgSubtract(csg, body, bore)
    crate: i32 = CsgObb(csg, gm.ObbFromQuaternion({0, 4, 0}, {2, 2, 2}, linalg.quaternion_angle_axis_f32(0.7, linalg.normalize(vec3{1, 1, 0}))))
    cut: i32 = CsgPlane(csg, {linalg.normalize(vec3{0.3, 1, 0.2}), 4.5})
    top: i32 = CsgIntersect(csg, crate, cut)
    return CsgUnion(csg, carved, top)
}

@(test)
test_a_hollow_sphere :: proc(t: ^testing.T) {
    buffer: [8]Node
    csg: Csg
    CsgInit(&csg, buffer[:])
    shell: i32 = CsgSubtract(&csg, CsgSphere(&csg, {{0, 0, 0}, 2}), CsgSphere(&csg, {{0, 0, 0}, 1}))
    testing.expect(t, CsgContains(&csg, shell, {1.5, 0, 0}), "the shell is solid")
    testing.expect(t, !CsgContains(&csg, shell, {0.5, 0, 0}), "the hole is empty")
    testing.expect(t, !CsgContains(&csg, shell, {2.5, 0, 0}), "outside is empty")
    // from outside the outer surface faces the ray
    hit, ok, exact := CsgRaycast(&csg, shell, {5, 0, 0}, {-1, 0, 0})
    testing.expect(t, ok && exact && near(hit.t, 3) && near(hit.normal.x, 1), "the outer surface")
    // from the middle the inner surface faces into the hole: out of the solid
    hit, ok, _ = CsgRaycast(&csg, shell, {0, 0, 0}, {1, 0, 0})
    testing.expect(t, ok && near(hit.t, 1) && near(hit.normal.x, -1), "the inner surface looks into the hole")
    // from inside the wall it hits at once
    hit, ok, _ = CsgRaycast(&csg, shell, {1.5, 0, 0}, {1, 0, 0})
    testing.expect(t, ok && hit.t == 0 && hit.normal == {}, "starting inside")
    _, ok, _ = CsgRaycast(&csg, shell, {5, 5, 0}, {-1, 0, 0})
    testing.expect(t, !ok, "a miss")
    bounds: gm.Box = CsgBounds(&csg, shell)
    testing.expect(t, bounds.min == vec3{-2, -2, -2} && bounds.max == vec3{2, 2, 2}, "the bounds of the left side")
}

@(test)
test_one_primitive_agrees_with_geometry3d :: proc(t: ^testing.T) {
    buffer: [4]Node
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(5)
    sphere: gm.Sphere = {{1, 0.5, -1}, 2.2}
    box: gm.Box = {{-3, -2, -1}, {2, 3, 4}}
    capsule: gm.Capsule = {{-2, -1, 0}, {3, 2, 1}, 1.1}
    compared: int
    for _ in 0 ..< 400 {
        o: vec3 = {rand.float32() * 24 - 12, rand.float32() * 24 - 12, rand.float32() * 24 - 12}
        aim: vec3 = {rand.float32() * 6 - 3, rand.float32() * 6 - 3, rand.float32() * 6 - 3}
        d: vec3 = linalg.normalize(aim - o)
        ray: gm.Ray = {o, d}
        for kind in 0 ..< 3 {
            csg: Csg
            CsgInit(&csg, buffer[:])
            node: i32
            want: gm.Hit
            want_ok: bool
            switch kind {
            case 0: node = CsgSphere(&csg, sphere); want, want_ok = gm.RaycastSphere(ray, sphere)
            case 1: node = CsgBox(&csg, box); want, want_ok = gm.RaycastBox(ray, box)
            case 2: node = CsgCapsule(&csg, capsule); want, want_ok = gm.RaycastCapsule(ray, capsule)
            }
            if gm.ContainsSpherePoint(sphere, o) && kind == 0 { continue }
            if gm.ContainsBoxPoint(box, o) && kind == 1 { continue }
            if gm.ContainsCapsulePoint(capsule, o) && kind == 2 { continue }
            got, ok, _ := CsgRaycast(&csg, node, o, d)
            testing.expectf(t, ok == want_ok, "kind %d: hit %v, geometry3d %v", kind, ok, want_ok)
            if ok && want_ok {
                compared += 1
                testing.expectf(t, near(got.t, want.t, 2e-3), "kind %d: t %v, geometry3d %v", kind, got.t, want.t)
                testing.expectf(t, linalg.dot(got.normal, want.normal) > 0.99, "kind %d: normal %v, geometry3d %v", kind, got.normal, want.normal)
            }
        }
    }
    testing.expect(t, compared > 150, "enough rays hit")
}

@(test)
test_rays_match_stepping_through_a_scene :: proc(t: ^testing.T) {
    buffer: [32]Node
    csg: Csg
    CsgInit(&csg, buffer[:])
    root: i32 = makeScene(&csg)
    testing.expect(t, root != NONE, "the scene fits")
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(9)
    STEPS :: 4000
    hits: int
    for _ in 0 ..< 600 {
        o: vec3 = {rand.float32() * 30 - 15, rand.float32() * 30 - 15, rand.float32() * 30 - 15}
        aim: vec3 = {rand.float32() * 10 - 5, rand.float32() * 10 - 5, rand.float32() * 10 - 5}
        d: vec3 = linalg.normalize(aim - o)
        if CsgContains(&csg, root, o) { continue }
        LENGTH :: f32(40)
        first: int = -1
        for k in 1 ..= STEPS {
            if CsgContains(&csg, root, o + d * (LENGTH * f32(k) / STEPS)) { first = k; break }
        }
        hit, ok, exact := CsgRaycast(&csg, root, o, d, LENGTH)
        testing.expect(t, exact, "no pairs were dropped")
        if first < 0 {
            // stepping can miss a thin sliver, so a hit the steps did not see is no failure
            continue
        }
        testing.expect(t, ok, "stepping found a solid, the ray did not")
        if !ok { continue }
        hits += 1
        step: f32 = LENGTH / STEPS
        testing.expectf(t, hit.t <= f32(first) * step + 1e-3 && hit.t >= f32(first - 1) * step - 0.02, "t %v, stepping %v", hit.t, f32(first) * step)
        testing.expectf(t, near(linalg.length(hit.normal), 1, 1e-3), "the normal is a unit vector: %v", hit.normal)
        testing.expect(t, linalg.dot(hit.normal, d) <= 1e-3, "the normal faces the ray")
    }
    testing.expect(t, hits > 150, "enough rays hit the scene")
}

@(test)
test_bounds_hold_every_inside_point :: proc(t: ^testing.T) {
    buffer: [32]Node
    csg: Csg
    CsgInit(&csg, buffer[:])
    // without the half space, which is unbounded
    box: i32 = CsgBox(&csg, {{-4, -3, -4}, {4, 3, 4}})
    ball: i32 = CsgSphere(&csg, {{3, 1, 0}, 3})
    both: i32 = CsgIntersect(&csg, box, ball)
    all: i32 = CsgUnion(&csg, both, CsgCapsule(&csg, {{-6, 0, 0}, {6, 1, 1}, 1.2}))
    bounds: gm.Box = CsgBounds(&csg, all)
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(3)
    inside: int
    for _ in 0 ..< 20000 {
        p: vec3 = {rand.float32() * 16 - 8, rand.float32() * 16 - 8, rand.float32() * 16 - 8}
        if CsgContains(&csg, all, p) {
            inside += 1
            testing.expectf(t, gm.ContainsBoxPoint(bounds, p), "%v is inside but outside the bounds", p)
        }
    }
    testing.expect(t, inside > 100, "enough points were inside")
}

@(test)
test_a_full_buffer_fails_instead_of_growing :: proc(t: ^testing.T) {
    buffer: [2]Node
    csg: Csg
    CsgInit(&csg, buffer[:])
    a: i32 = CsgSphere(&csg, {{0, 0, 0}, 1})
    b: i32 = CsgSphere(&csg, {{1, 0, 0}, 1})
    u: i32 = CsgUnion(&csg, a, b)
    testing.expect(t, a != NONE && b != NONE && u == NONE, "the node after a full buffer does not fit")
    testing.expect(t, CsgUnion(&csg, a, NONE) == NONE, "a failed child fails the parent")
    CsgClear(&csg)
    testing.expect(t, CsgSphere(&csg, {{0, 0, 0}, 1}) == 0 && CsgCount(&csg) == 1, "clear starts again")
}
