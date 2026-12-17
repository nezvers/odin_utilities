#+build !js
package csg3d

import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:testing"
import gm "../geometry3d"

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
    // the overlap test: the sphere that does not fit the bore reaches the wall, the one that fits does not, and a capsule or box likewise
    small_probe: Probe = {kind = .CAPSULE, capsule = {{0, 0, 0}, {0, 0, 0}, 0.6}}
    big_probe: Probe = {kind = .CAPSULE, capsule = {{0, 0, 0}, {0, 0, 0}, 1.3}}
    box_probe: Probe = {kind = .BOX, obb = {{0, 0, 0}, {0.5, 0.5, 2}, {{1, 0, 0}, {0, 1, 0}, {0, 0, 1}}}}
    wide_box: Probe = {kind = .BOX, obb = {{0, 0, 0}, {1.4, 0.5, 2}, {{1, 0, 0}, {0, 1, 0}, {0, 0, 1}}}}
    testing.expect(t, !CsgProbeOverlaps(&csg, root, &small_probe) && CsgProbeOverlaps(&csg, root, &big_probe), "a sphere overlaps the bore wall only when it is wider than the bore")
    testing.expect(t, !CsgProbeOverlaps(&csg, root, &box_probe) && CsgProbeOverlaps(&csg, root, &wide_box), "a box likewise")
    // already inside the solid, and touching but moving away
    in_hit, in_ok, _ := CsgSphereSweep(&csg, root, {2, 2, 2}, 0.5, {1, 0, 0})
    testing.expect(t, in_ok && in_hit.t == 0 && in_hit.normal == {}, "a centre in the solid is a hit at 0")
    _, away_ok, _ := CsgSphereSweep(&csg, root, {0, 0, 3.5}, 0.5, {0, 0, 5})
    testing.expect(t, !away_ok, "touching the top and moving away is no hit")
}

// Points of a capsule (along the axis, on shells of the radius) and of a turned box (a grid inside it), scaled by `shrink` for the "never inside" checks
@(private="file")
capsuleTouches :: proc(csg: ^Csg, root: i32, c: gm.Capsule, shrink: f32) -> bool {
    for k in 0 ..= 8 {
        centre: vec3 = c.a + (c.b - c.a) * (f32(k) / 8)
        if CsgContains(csg, root, centre) { return true }
        for s in 0 ..< 60 { if CsgContains(csg, root, shellPoint(centre, c.radius * shrink, s * SHELL / 60)) { return true } }
    }
    return false
}

@(private="file")
boxTouches :: proc(csg: ^Csg, root: i32, o: gm.Obb, shrink: f32) -> bool {
    for i in -3 ..= 3 {
        for j in -3 ..= 3 {
            for k in -3 ..= 3 {
                p: vec3 = o.centre + o.axes[0] * (o.half.x * shrink * f32(i) / 3) + o.axes[1] * (o.half.y * shrink * f32(j) / 3) + o.axes[2] * (o.half.z * shrink * f32(k) / 3)
                if CsgContains(csg, root, p) { return true }
            }
        }
    }
    return false
}

@(private="file")
turned :: proc(centre, half: vec3, angle: f32) -> gm.Obb {
    c, s: f32 = math.cos(angle), math.sin(angle)
    return {centre, half, {{c, s, 0}, {-s, c, 0}, {0, 0, 1}}}
}

@(test)
test_capsule_and_box_sweeps_stop_where_stepping_does :: proc(t: ^testing.T) {
    buffer: [32]Node
    csg: Csg
    CsgInit(&csg, buffer[:])
    root: i32 = unionScene(&csg)
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(15)
    hits: [2]int
    for k in 0 ..< 240 {
        o: vec3 = {rand.float32() * 24 - 12, rand.float32() * 14 - 4, rand.float32() * 24 - 12}
        d: vec3 = linalg.normalize(vec3{rand.float32() * 2 - 1, rand.float32() * 2 - 1, rand.float32() * 2 - 1})
        LENGTH :: f32(14)
        is_box: bool = k % 2 == 1
        capsule: gm.Capsule = {o, o + vec3{0.3, 0.9, 0.2} * (0.5 + rand.float32()), 0.25 + rand.float32() * 0.3}
        box: gm.Obb = turned(o, {0.3 + rand.float32() * 0.4, 0.3 + rand.float32() * 0.4, 0.3 + rand.float32() * 0.4}, rand.float32() * 3)
        touches_at :: proc(csg: ^Csg, root: i32, is_box: bool, capsule: gm.Capsule, box: gm.Obb, shift: vec3, shrink: f32) -> bool {
            if is_box {
                moved: gm.Obb = box
                moved.centre += shift
                return boxTouches(csg, root, moved, shrink)
            }
            moved: gm.Capsule = capsule
            moved.a += shift
            moved.b += shift
            return capsuleTouches(csg, root, moved, shrink)
        }
        if touches_at(&csg, root, is_box, capsule, box, {}, 1.02) { continue }
        hit: gm.SweepHit
        ok: bool
        if is_box { hit, ok, _ = CsgBoxSweep(&csg, root, box, d * LENGTH) } else { hit, ok, _ = CsgCapsuleSweep(&csg, root, capsule, d * LENGTH) }
        STEP :: f32(0.03)
        first: f32 = -1
        for s: f32 = STEP; s <= LENGTH; s += STEP {
            if touches_at(&csg, root, is_box, capsule, box, d * s, 1) { first = s; break }
        }
        if first < 0 && !ok { continue }
        if !ok {
            testing.expectf(t, first < 0, "stepping touches at %v, the sweep found nothing (%v, box %v)", first, o, is_box)
            continue
        }
        if first < 0 { continue }
        hits[int(is_box)] += 1
        travelled: f32 = hit.t * LENGTH
        // never later than stepping (a touch found by sampling is a little late itself); early by the slack of the box or the sampling, more at a grazing angle
        graze: f32 = max(-linalg.dot(hit.normal, d), 0.1)
        testing.expectf(t, travelled <= first + 0.05 && travelled >= first - 0.25 / graze, "box %v: the sweep stops at %v, stepping at %v", is_box, travelled, first)
    }
    testing.expectf(t, hits[0] > 30 && hits[1] > 30, "enough sweeps hit: %v", hits)
}

@(test)
test_capsule_and_box_slides_stay_out_of_a_carved_solid :: proc(t: ^testing.T) {
    buffer: [32]Node
    csg: Csg
    CsgInit(&csg, buffer[:])
    root: i32 = makeScene(&csg)
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(22)
    slid: int
    for k in 0 ..< 160 {
        o: vec3 = {rand.float32() * 20 - 10, rand.float32() * 20 - 10, rand.float32() * 20 - 10}
        probe: Probe
        if k % 2 == 0 {
            probe = {kind = .CAPSULE, capsule = {o, o + vec3{0, 1.2, 0.3}, 0.3 + rand.float32() * 0.3}}
            if capsuleTouches(&csg, root, probe.capsule, 1.02) { continue }
        } else {
            probe = {kind = .BOX, obb = turned(o, {0.4, 0.5, 0.35}, rand.float32() * 3)}
            if boxTouches(&csg, root, probe.obb, 1.02) { continue }
        }
        for _ in 0 ..< 10 {
            delta: vec3 = {rand.float32() * 5 - 2.5, rand.float32() * 5 - 2.5, rand.float32() * 5 - 2.5}
            moved, hit := CsgProbeSlide(&csg, root, &probe, delta)
            probe.capsule.a += moved
            probe.capsule.b += moved
            probe.obb.centre += moved
            inside: bool = capsuleTouches(&csg, root, probe.capsule, 0.97) if probe.kind == .CAPSULE else boxTouches(&csg, root, probe.obb, 0.97)
            testing.expectf(t, !inside, "the %v slid into the solid at %v", probe.kind, o)
            if hit { slid += 1 }
        }
    }
    testing.expect(t, slid > 80, "many slides met the solid")
}

// The exact distance of a turned box to each kind of leaf against the points of the box: no point is nearer than the distance (a lower bound), and the nearest of 9^3 points is within the spacing of it
@(test)
test_box_distance_to_every_primitive_matches_points :: proc(t: ^testing.T) {
    buffer: [32]Node
    csg: Csg
    CsgInit(&csg, buffer[:])
    leaves: [5]i32 = {
        CsgSphere(&csg, {{0, 0, 0}, 1.5}),
        CsgBox(&csg, {{-1, -1, -1}, {1, 1, 1}}),
        CsgCapsule(&csg, {{-1, -2, 0.5}, {1, 2, 0}, 0.7}),
        CsgObb(&csg, {{0, 0, 0}, {1.2, 0.6, 0.9}, {{0.8, 0.6, 0}, {-0.6, 0.8, 0}, {0, 0, 1}}}),
        CsgPlane(&csg, {linalg.normalize(vec3{0.3, 1, 0.2}), 0.5}),
    }
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(41)
    for k in 0 ..< 400 {
        half: vec3 = {0.2 + rand.float32() * 0.5, 0.2 + rand.float32() * 0.5, 0.2 + rand.float32() * 0.5}
        box: gm.Obb = turned({rand.float32() * 8 - 4, rand.float32() * 8 - 4, rand.float32() * 8 - 4}, half, rand.float32() * 3)
        leaf: i32 = leaves[k % 5]
        distance, exact := BoxBound(&csg, leaf, box)
        testing.expect(t, exact, "a leaf is exact")
        nearest: f32 = max(f32)
        for i in -4 ..= 4 {
            for j in -4 ..= 4 {
                for l in -4 ..= 4 {
                    p: vec3 = box.centre + box.axes[0] * (half.x * f32(i) / 4) + box.axes[1] * (half.y * f32(j) / 4) + box.axes[2] * (half.z * f32(l) / 4)
                    nearest = min(nearest, CsgDistance(&csg, leaf, p))
                }
            }
        }
        testing.expectf(t, distance <= nearest + 1e-3, "leaf %d: the bound %v is above a point at %v", k % 5, distance, nearest)
        // sample spacing is a quarter of the half size at most (0.175 on the diagonal) and the nearest feature may fall between the samples
        testing.expectf(t, distance >= nearest - 0.2, "leaf %d: the bound %v is far under the nearest point %v", k % 5, distance, nearest)
    }
}

// In a union of leaves the box sweep touches at the true distance: where it stops the box is within 2e-4 of the solid, a little earlier it is clear, and the path to it never overlaps
@(test)
test_box_sweeps_in_a_union_touch_at_the_exact_distance :: proc(t: ^testing.T) {
    buffer: [32]Node
    csg: Csg
    CsgInit(&csg, buffer[:])
    root: i32 = unionScene(&csg)
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(52)
    stopped: int
    for _ in 0 ..< 200 {
        o: vec3 = {rand.float32() * 24 - 12, rand.float32() * 14 - 4, rand.float32() * 24 - 12}
        d: vec3 = linalg.normalize(vec3{rand.float32() * 2 - 1, rand.float32() * 2 - 1, rand.float32() * 2 - 1})
        box: gm.Obb = turned(o, {0.3 + rand.float32() * 0.4, 0.3 + rand.float32() * 0.4, 0.3 + rand.float32() * 0.4}, rand.float32() * 3)
        if start, _ := BoxBound(&csg, root, box); start <= 0.01 { continue }
        hit, ok, _ := CsgBoxSweep(&csg, root, box, d * 14)
        end: f32 = hit.t * 14 if ok else 14
        for s: f32 = 0; s <= end; s += 0.05 {
            at: gm.Obb = box
            at.centre += d * s
            clear, _ := BoxBound(&csg, root, at)
            testing.expectf(t, clear > -1e-3, "the path overlaps at %v (distance %v)", s, clear)
        }
        if !ok { continue }
        stopped += 1
        at: gm.Obb = box
        at.centre += d * end
        touching, _ := BoxBound(&csg, root, at)
        testing.expectf(t, abs(touching) < 2e-4 + 1e-4, "the box stops %v from the solid", touching)
    }
    testing.expect(t, stopped > 40, "many sweeps stopped")
}

// Through subtractions and intersections: when `BoxBound` says exact, its point lies on the solid (within 3e-4 of the field's surface) at that distance from the box, and no random point of the
// solid is nearer; when it says lower bound, no random point of the solid is nearer either
@(test)
test_box_bound_through_carvings_is_exact_when_it_says_so :: proc(t: ^testing.T) {
    buffer: [32]Node
    csg: Csg
    CsgInit(&csg, buffer[:])
    root: i32 = makeScene(&csg)
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(63)
    solid: [dynamic]vec3
    defer delete(solid)
    for len(solid) < 6000 {
        p: vec3 = {rand.float32() * 40 - 20, rand.float32() * 40 - 20, rand.float32() * 40 - 20}
        if CsgContains(&csg, root, p) { append(&solid, p) }
    }
    exact_count: int
    for _ in 0 ..< 300 {
        o: vec3 = {rand.float32() * 30 - 15, rand.float32() * 30 - 15, rand.float32() * 30 - 15}
        box: gm.Obb = turned(o, {0.3 + rand.float32() * 0.6, 0.3 + rand.float32() * 0.6, 0.3 + rand.float32() * 0.6}, rand.float32() * 3)
        d, exact, q := bodyBound(&csg, root, {is_box = true, obb = box})
        for p in solid { if d > 0 { testing.expectf(t, boxDistanceSigned(box, p) >= d - 1e-3, "a solid point is nearer (%v) than the bound %v", boxDistanceSigned(box, p), d) } }
        if !exact || d <= 0 { continue }
        exact_count += 1
        testing.expectf(t, abs(CsgDistance(&csg, root, q)) < 3e-4, "the point is %v from the surface", CsgDistance(&csg, root, q))
        testing.expectf(t, abs(boxDistanceSigned(box, q) - d) < 1e-3, "the point is %v from the box, the distance %v", boxDistanceSigned(box, q), d)
    }
    testing.expectf(t, exact_count > 100, "most boxes get an exact distance: %d", exact_count)
}

@(private="file")
segmentPointDistance :: proc(a, b, p: vec3) -> f32 {
    ab: vec3 = b - a
    len2: f32 = linalg.dot(ab, ab)
    s: f32 = 0 if len2 == 0 else clamp(linalg.dot(p - a, ab) / len2, 0, 1)
    return linalg.length(p - (a + ab * s))
}

// The segment of a capsule through carvings and unions, like the box: the bound never exceeds the distance to a solid point, an exact one has its point on the surface at that distance
@(test)
test_segment_bound_is_exact_when_it_says_so :: proc(t: ^testing.T) {
    buffer: [32]Node
    csg: Csg
    CsgInit(&csg, buffer[:])
    scenes: [2]i32 = {makeScene(&csg), 0}
    other: Csg
    buffer2: [32]Node
    CsgInit(&other, buffer2[:])
    scenes[1] = unionScene(&other)
    trees: [2]^Csg = {&csg, &other}
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(74)
    for scene in 0 ..< 2 {
        tree: ^Csg = trees[scene]
        solid: [dynamic]vec3
        defer delete(solid)
        for len(solid) < 6000 {
            p: vec3 = {rand.float32() * 40 - 20, rand.float32() * 40 - 20, rand.float32() * 40 - 20}
            if CsgContains(tree, scenes[scene], p) { append(&solid, p) }
        }
        exact_count: int
        for _ in 0 ..< 300 {
            a: vec3 = {rand.float32() * 30 - 15, rand.float32() * 30 - 15, rand.float32() * 30 - 15}
            b: vec3 = a + vec3{rand.float32() * 2 - 1, rand.float32() * 2 - 1, rand.float32() * 2 - 1} * 1.5
            d, exact, q := bodyBound(tree, scenes[scene], {a = a, b = b})
            if d > 0 { for p in solid { testing.expectf(t, segmentPointDistance(a, b, p) >= d - 1e-3, "scene %d: a solid point is nearer (%v) than the bound %v", scene, segmentPointDistance(a, b, p), d) } }
            if !exact || d <= 0 { continue }
            exact_count += 1
            testing.expectf(t, abs(CsgDistance(tree, scenes[scene], q)) < 3e-4, "scene %d: the point is %v from the surface", scene, CsgDistance(tree, scenes[scene], q))
            testing.expectf(t, abs(segmentPointDistance(a, b, q) - d) < 1e-3, "scene %d: the point is %v from the segment, the distance %v", scene, segmentPointDistance(a, b, q), d)
        }
        testing.expectf(t, exact_count > 100, "scene %d: most segments get an exact distance: %d", scene, exact_count)
    }
}

// Capsule sweeps in a union touch at the true distance: the segment is `radius` + at most 3e-4 from the solid where it stops, and the path before never overlaps
@(test)
test_capsule_sweeps_in_a_union_touch_at_the_exact_distance :: proc(t: ^testing.T) {
    buffer: [32]Node
    csg: Csg
    CsgInit(&csg, buffer[:])
    root: i32 = unionScene(&csg)
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(85)
    stopped: int
    for _ in 0 ..< 200 {
        o: vec3 = {rand.float32() * 24 - 12, rand.float32() * 14 - 4, rand.float32() * 24 - 12}
        d: vec3 = linalg.normalize(vec3{rand.float32() * 2 - 1, rand.float32() * 2 - 1, rand.float32() * 2 - 1})
        capsule: gm.Capsule = {o, o + vec3{0.3, 0.9, 0.2} * (0.5 + rand.float32()), 0.25 + rand.float32() * 0.3}
        if start, _ := SegmentBound(&csg, root, capsule.a, capsule.b); start - capsule.radius <= 0.01 { continue }
        hit, ok, _ := CsgCapsuleSweep(&csg, root, capsule, d * 14)
        end: f32 = hit.t * 14 if ok else 14
        for s: f32 = 0; s <= end; s += 0.05 {
            clear, _ := SegmentBound(&csg, root, capsule.a + d * s, capsule.b + d * s)
            testing.expectf(t, clear - capsule.radius > -1e-3, "the path overlaps at %v (clearance %v)", s, clear - capsule.radius)
        }
        if !ok { continue }
        stopped += 1
        touching, _ := SegmentBound(&csg, root, capsule.a + d * end, capsule.b + d * end)
        testing.expectf(t, abs(touching - capsule.radius) < 3e-4, "the capsule stops %v from the solid", touching - capsule.radius)
    }
    testing.expect(t, stopped > 40, "many sweeps stopped")
}

// Inside a bore (a tube through a block): a segment or a box wholly in it is exactly as far from the wall as its farthest point from the axis, with the wall point on the tube
@(test)
test_bodies_in_a_bore_get_the_exact_wall_distance :: proc(t: ^testing.T) {
    buffer: [8]Node
    csg: Csg
    CsgInit(&csg, buffer[:])
    block: i32 = CsgBox(&csg, {{-10, -10, -10}, {10, 10, 10}})
    tube: i32 = CsgCapsule(&csg, {{-14, 0, 0}, {14, 0, 0}, 3})
    root: i32 = CsgSubtract(&csg, block, tube)
    radial :: proc(p: vec3) -> f32 { return math.sqrt(p.y * p.y + p.z * p.z) }
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(96)
    for k in 0 ..< 200 {
        c: vec3 = {rand.float32() * 8 - 4, rand.float32() * 0.8 - 0.4, rand.float32() * 0.8 - 0.4}
        if k % 2 == 0 {
            a, b: vec3 = c, c + vec3{rand.float32() - 0.5, rand.float32() * 0.8 - 0.4, rand.float32() * 0.8 - 0.4}
            d, exact, q := bodyBound(&csg, root, {a = a, b = b})
            want: f32 = 3 - max(radial(a), radial(b))
            testing.expectf(t, exact && abs(d - want) < 1e-3, "segment: exact %v, distance %v, wanted %v", exact, d, want)
            testing.expectf(t, abs(radial(q) - 3) < 1e-3, "segment: the wall point is %v from the axis", radial(q))
        } else {
            box: gm.Obb = turned(c, {0.3, 0.3, 0.3}, rand.float32() * 3)
            d, exact, q := bodyBound(&csg, root, {is_box = true, obb = box})
            want: f32 = 3
            for corner in gm.ObbCorners(box) { want = min(want, 3 - radial(corner)) }
            testing.expectf(t, exact && abs(d - want) < 1e-3, "box: exact %v, distance %v, wanted %v", exact, d, want)
            testing.expectf(t, abs(radial(q) - 3) < 1e-3, "box: the wall point is %v from the axis", radial(q))
        }
    }
    // a box bore too (flat walls): the nearest face
    hole: i32 = CsgBox(&csg, {{-12, -2, -1}, {12, 2, 1}})
    root2: i32 = CsgSubtract(&csg, CsgBox(&csg, {{-10, -10, -10}, {10, 10, 10}}), hole)
    d, exact, wall := bodyBound(&csg, root2, {a = {0, 0.5, 0.2}, b = {1, 0.2, 0.7}})
    testing.expectf(t, abs(wall.z - 1) < 1e-3 && abs(wall.x - 1) < 1e-3 && abs(wall.y - 0.2) < 1e-3, "box bore: the wall point is %v", wall)
    testing.expectf(t, exact && abs(d - 0.3) < 1e-3, "box bore: exact %v, distance %v, wanted 0.3", exact, d)
}
