#+build !js
package geometry3d

import "core:math/linalg"
import "core:math/rand"
import "core:testing"

@(private = "file")
randomVec :: proc(gen: rand.Generator, low, high: f32) -> vec3 {
    return {rand.float32_range(low, high, gen), rand.float32_range(low, high, gen), rand.float32_range(low, high, gen)}
}

@(private = "file")
segmentDistance :: proc(c: Capsule, t: Triangle) -> f32 {
    nearest: f32 = 1e30
    for k in 0 ..= 64 {
        p: vec3 = c.a + (c.b - c.a) * (f32(k) / 64)
        nearest = min(nearest, linalg.length(p - ClosestTrianglePoint(t, p)))
    }
    return nearest
}

@(test)
test_capsule_triangle_contacts_separate_the_shapes :: proc(t: ^testing.T) {
    state: rand.Default_Random_State = rand.create(61)
    gen: rand.Generator = rand.default_random_generator(&state)
    overlapping: int
    for _ in 0 ..< 2000 {
        tri: Triangle = {randomVec(gen, -2, 2), randomVec(gen, -2, 2), randomVec(gen, -2, 2)}
        if linalg.length(linalg.cross(tri.b - tri.a, tri.c - tri.a)) < 0.3 { continue }
        a: vec3 = randomVec(gen, -2, 2)
        capsule: Capsule = {a, a + randomVec(gen, -1.2, 1.2), rand.float32_range(0.1, 0.8, gen)}
        contact, ok := PenetrationCapsuleTriangle(capsule, tri)
        testing.expect(t, ok == OverlapsCapsuleTriangle(capsule, tri), "contact and overlap disagree")
        if !ok { continue }
        overlapping += 1
        testing.expectf(t, abs(linalg.length(contact.normal) - 1) < 1e-3 && contact.depth > 0, "contact %v", contact)
        // moved out by the depth the capsule is clear (the approach by samples of the segment: a hair of slack)
        moved: Capsule = {capsule.a + contact.normal * contact.depth, capsule.b + contact.normal * contact.depth, capsule.radius}
        testing.expectf(t, !OverlapsCapsuleTriangle({moved.a, moved.b, moved.radius - 2e-3}, tri), "still overlapping after %v", contact)
    }
    testing.expect(t, overlapping > 200, "capsules should often overlap")
}

@(test)
test_box_triangle_contacts_separate_the_shapes :: proc(t: ^testing.T) {
    state: rand.Default_Random_State = rand.create(62)
    gen: rand.Generator = rand.default_random_generator(&state)
    overlapping: int
    for _ in 0 ..< 2000 {
        tri: Triangle = {randomVec(gen, -2, 2), randomVec(gen, -2, 2), randomVec(gen, -2, 2)}
        if linalg.length(linalg.cross(tri.b - tri.a, tri.c - tri.a)) < 0.3 { continue }
        centre: vec3 = randomVec(gen, -2, 2)
        half: vec3 = {rand.float32_range(0.1, 0.8, gen), rand.float32_range(0.1, 0.8, gen), rand.float32_range(0.1, 0.8, gen)}
        box: Box = {centre - half, centre + half}
        contact, ok := PenetrationObbTriangle(ObbFromBox(box), tri)
        testing.expect(t, ok == OverlapsBoxTriangle(box, tri), "contact and overlap disagree")
        if !ok { continue }
        overlapping += 1
        testing.expectf(t, abs(linalg.length(contact.normal) - 1) < 1e-3 && contact.depth > 0, "contact %v", contact)
        shift: vec3 = contact.normal * (contact.depth + 2e-3)
        testing.expectf(t, !OverlapsBoxTriangle({box.min + shift, box.max + shift}, tri), "still overlapping after %v", contact)
        // and it is the shallowest of the axes tried: pushing less along the same normal does not separate them
        less: vec3 = contact.normal * (contact.depth - 0.05)
        if contact.depth > 0.06 { testing.expect(t, OverlapsBoxTriangle({box.min + less, box.max + less}, tri), "pushed out by less than the depth") }
    }
    testing.expect(t, overlapping > 200, "boxes should often overlap")
}

@(test)
test_a_preferred_side_wins_for_a_shape_through_the_plate :: proc(t: ^testing.T) {
    tri: Triangle = {{-5, 0, -5}, {-5, 0, 5}, {5, 0, -5}}
    up: vec3 = {0, 1, 0}
    // a capsule and a box centred just under the plate, which the shallowest way out would push down
    capsule: Capsule = {{-1, -0.3, -1}, {-1, 0.1, -1}, 0.5}
    c, ok := PenetrationCapsuleTriangle(capsule, tri, up)
    testing.expect(t, ok && c.normal.y > 0.99 && abs(c.depth - 0.8) < 1e-4, "capsule: up and by 0.8")
    box: Obb = ObbFromBox({{-1.5, -0.4, -1.5}, {-0.5, 0.2, -0.5}})
    b, got := PenetrationObbTriangle(box, tri, up)
    testing.expectf(t, got && b.normal.y > 0.99 && abs(b.depth - 0.4) < 1e-4, "box: up and by 0.4, got %v", b)
}
