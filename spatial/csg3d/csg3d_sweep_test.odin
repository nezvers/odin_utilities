#+build !js
package csg3d

import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:testing"

// Points inside a sphere: the centre and a shell of the radius (a Fibonacci spiral). A sphere touches the solid when one of them is inside it (a few points can miss a thin contact,
// which only makes the tests below a little forgiving in one direction).
@(private="file")
SHELL :: 400

@(private="file")
shellPoint :: proc(centre: vec3, radius: f32, k: int) -> vec3 {
    y: f32 = 1 - 2 * (f32(k) + 0.5) / SHELL
    ring: f32 = math.sqrt(1 - y * y)
    angle: f32 = f32(k) * 2.399963
    return centre + radius * vec3{math.cos(angle) * ring, y, math.sin(angle) * ring}
}

@(private="file")
touches :: proc(csg: ^Csg, root: i32, centre: vec3, radius: f32) -> bool {
    if CsgContains(csg, root, centre) { return true }
    for k in 0 ..< SHELL { if CsgContains(csg, root, shellPoint(centre, radius, k)) { return true } }
    return false
}

// A union of every kind of primitive: the walk is exact there
@(private="file")
unionScene :: proc(csg: ^Csg) -> i32 {
    parts: [5]i32 = {
        CsgSphere(csg, {{0, 0, 0}, 2}),
        CsgBox(csg, {{3, -1, -1}, {5, 1, 1}}),
        CsgCapsule(csg, {{-4, -2, 0}, {-4, 2, 1}, 0.8}),
        CsgObb(csg, {{0, 4, 0}, {1.2, 0.6, 0.9}, {{0.8, 0.6, 0}, {-0.6, 0.8, 0}, {0, 0, 1}}}),
        CsgPlane(csg, {{0, -1, 0}, -6}),
    }
    root: i32 = parts[0]
    for i in 1 ..< len(parts) { root = CsgUnion(csg, root, parts[i]) }
    return root
}

@(test)
test_a_sphere_sweep_stops_where_stepping_does :: proc(t: ^testing.T) {
    buffer: [32]Node
    csg: Csg
    CsgInit(&csg, buffer[:])
    root: i32 = unionScene(&csg)
    testing.expect(t, root != NONE, "the scene fits")
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(5)
    hits: int
    for _ in 0 ..< 300 {
        radius: f32 = 0.3 + rand.float32() * 0.4
        o: vec3 = {rand.float32() * 24 - 12, rand.float32() * 14 - 4, rand.float32() * 24 - 12}
        d: vec3 = linalg.normalize(vec3{rand.float32() * 2 - 1, rand.float32() * 2 - 1, rand.float32() * 2 - 1})
        LENGTH :: f32(14)
        if touches(&csg, root, o, radius * 1.01) { continue }
        hit, ok, exact := CsgSphereSweep(&csg, root, o, radius, d * LENGTH)
        STEP :: f32(0.02)
        first: f32 = -1
        for s: f32 = STEP; s <= LENGTH; s += STEP {
            if touches(&csg, root, o + d * s, radius) { first = s; break }
        }
        if first < 0 && !ok { continue }
        if !ok {
            // the steps may have caught a sliver the sweep passed: only a clear touch is an error
            testing.expectf(t, first < 0, "stepping touches at %v, the sweep found nothing (%v %v)", first, o, d)
            continue
        }
        if first < 0 { continue }
        hits += 1
        travelled: f32 = hit.t * LENGTH
        testing.expectf(t, exact, "the budget held")
        testing.expectf(t, travelled <= first + 0.03 && travelled >= first - 0.05 / max(-linalg.dot(hit.normal, d), 0.1), "the sweep stops at %v, stepping at %v", travelled, first)
        testing.expectf(t, near(linalg.length(hit.normal), 1, 1e-3) && linalg.dot(hit.normal, d) < 0.01, "the normal is unit and faces the move")
    }
    testing.expect(t, hits > 60, "enough sweeps hit")
}

// Intersections and subtractions: the walk may stop early (lower bound) but never inside the solid, and a slide never ends touching
@(test)
test_a_slide_stays_out_of_a_carved_solid :: proc(t: ^testing.T) {
    buffer: [32]Node
    csg: Csg
    CsgInit(&csg, buffer[:])
    root: i32 = makeScene(&csg)
    testing.expect(t, root != NONE, "the scene fits")
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(12)
    slid: int
    for _ in 0 ..< 400 {
        radius: f32 = 0.3 + rand.float32() * 0.5
        o: vec3 = {rand.float32() * 20 - 10, rand.float32() * 20 - 10, rand.float32() * 20 - 10}
        if touches(&csg, root, o, radius * 1.02) { continue }
        position: vec3 = o
        for _ in 0 ..< 12 {
            delta: vec3 = {rand.float32() * 6 - 3, rand.float32() * 6 - 3, rand.float32() * 6 - 3}
            next, hit := CsgSphereSlide(&csg, root, position, radius, delta)
            testing.expectf(t, !touches(&csg, root, next, radius * 0.97), "the slide ended in the solid at %v (radius %v)", next, radius)
            if hit { slid += 1 }
            position = next
        }
    }
    testing.expect(t, slid > 100, "many slides met the solid")
}

// A bore the sphere fits through and one it does not
@(test)
test_a_sphere_passes_a_bore_it_fits :: proc(t: ^testing.T) {
    buffer: [8]Node
    csg: Csg
    CsgInit(&csg, buffer[:])
    block: i32 = CsgBox(&csg, {{-3, -3, -3}, {3, 3, 3}})
    bore: i32 = CsgCapsule(&csg, {{0, 0, -5}, {0, 0, 5}, 1})
    root: i32 = CsgSubtract(&csg, block, bore)
    _, small_hit, _ := CsgSphereSweep(&csg, root, {0, 0, -5}, 0.6, {0, 0, 10})
    testing.expect(t, !small_hit, "a sphere of 0.6 goes through a bore of radius 1")
    big, big_ok, _ := CsgSphereSweep(&csg, root, {0, 0, -5}, 1.3, {0, 0, 10})
    testing.expect(t, big_ok, "a sphere of 1.3 does not")
    // the walk ignores the bore until the sphere is in it, so it stops at the face of the block (a lower bound: early, never late)
    testing.expectf(t, big_ok && big.t * 10 > 0.5 && big.t * 10 < 1.3, "it stops at the block: %v", big.t * 10)
    // already inside the solid, and touching but moving away
    in_hit, in_ok, _ := CsgSphereSweep(&csg, root, {2, 2, 2}, 0.5, {1, 0, 0})
    testing.expect(t, in_ok && in_hit.t == 0 && in_hit.normal == {}, "a centre in the solid is a hit at 0")
    _, away_ok, _ := CsgSphereSweep(&csg, root, {0, 0, 3.5}, 0.5, {0, 0, 5})
    testing.expect(t, !away_ok, "touching the top and moving away is no hit")
}
