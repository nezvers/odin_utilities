#+build !js
package bsp2d

import "core:math"
import "core:math/rand"
import "core:testing"

// The library builds for the web, `core:testing` does not: the tests live here.

Tree :: Bsp2(512, 512)

// The four walls of a box, in the order that makes the fronts point outward
boxWalls :: proc(out: []Wall, at: int, x0, y0, x1, y1: f32) {
    out[at + 0] = {{x0, y0}, {x1, y0}}
    out[at + 1] = {{x1, y0}, {x1, y1}}
    out[at + 2] = {{x1, y1}, {x0, y1}}
    out[at + 3] = {{x0, y1}, {x0, y0}}
}

insideBox :: proc(x0, y0, x1, y1: f32, p: Vec2) -> bool {
    return p.x > x0 && p.x < x1 && p.y > y0 && p.y < y1
}

// Ray against a box by the slab method: the distance of the entry, or false
rayBox :: proc(o, d: Vec2, x0, y0, x1, y1: f32, max_t: f32) -> (t: f32, ok: bool) {
    lo, hi: f32 = 0, max_t
    mins: Vec2 = {x0, y0}
    maxs: Vec2 = {x1, y1}
    for axis in 0 ..< 2 {
        if abs(d[axis]) < 1e-9 {
            if o[axis] <= mins[axis] || o[axis] >= maxs[axis] { return 0, false }
            continue
        }
        a: f32 = (mins[axis] - o[axis]) / d[axis]
        b: f32 = (maxs[axis] - o[axis]) / d[axis]
        lo = max(lo, min(a, b))
        hi = min(hi, max(a, b))
    }
    return lo, lo <= hi
}

// A scene of boxes that do not overlap: one per cell of a 6 x 6 field, most cells filled
Scene :: struct {
    boxes: [36][4]f32,
    count: int,
    walls: [144]Wall,
}

makeScene :: proc(seed: u64) -> Scene {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(seed)
    scene: Scene
    for cy in 0 ..< 6 {
        for cx in 0 ..< 6 {
            if rand.float32() < 0.3 { continue }
            x0: f32 = f32(cx) * 10 + 0.5 + rand.float32() * 2
            y0: f32 = f32(cy) * 10 + 0.5 + rand.float32() * 2
            x1: f32 = x0 + 2 + rand.float32() * 5
            y1: f32 = y0 + 2 + rand.float32() * 5
            scene.boxes[scene.count] = {x0, y0, x1, y1}
            boxWalls(scene.walls[:], scene.count * 4, x0, y0, x1, y1)
            scene.count += 1
        }
    }
    return scene
}

@(test)
test_empty_and_one_box :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    scratch: [64]Wall
    testing.expect(t, BspBuild(tree, nil, scratch[:]), "empty builds")
    testing.expect(t, !BspPointSolid(tree, {1, 1}), "nothing is solid")
    _, hit := BspRaycast(tree, {0, 0}, {1, 0})
    testing.expect(t, !hit, "nothing to hit")
    walls: [4]Wall
    boxWalls(walls[:], 0, 2, 2, 4, 4)
    testing.expect(t, BspBuild(tree, walls[:], scratch[:]), "one box")
    testing.expect(t, BspPointSolid(tree, {3, 3}) && !BspPointSolid(tree, {1, 3}) && !BspPointSolid(tree, {5, 3}) && !BspPointSolid(tree, {3, 5}), "inside only")
    h, got := BspRaycast(tree, {0, 3}, {1, 0})
    testing.expect(t, got && math.abs(h.t - 2) < 1e-4 && h.normal == Vec2{-1, 0} && math.abs(h.point.x - 2) < 1e-4, "ray hits the left face with its normal")
    h, got = BspRaycast(tree, {3, 3}, {1, 0})
    testing.expect(t, got && h.t == 0, "a ray from inside hits at 0")
    _, got = BspRaycast(tree, {0, 3}, {1, 0}, 1)
    testing.expect(t, !got, "too short")
    _, got = BspRaycast(tree, {0, 3}, {-1, 0})
    testing.expect(t, !got, "away")
    testing.expect(t, BspLineOfSight(tree, {0, 0}, {6, 0}) && !BspLineOfSight(tree, {0, 3}, {6, 3}), "line of sight")
    testing.expect(t, BspWallCount(tree) == 4 && BspNodeCount(tree) == 4, "four pieces and nodes")
}

@(test)
test_points_and_rays_match_brute_force :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    scratch: [144 * SCRATCH_PER_WALL + 64]Wall
    for seed in 1 ..= 6 {
        scene: Scene = makeScene(u64(seed))
        testing.expect(t, BspBuild(tree, scene.walls[:scene.count * 4], scratch[:]), "builds")
        r: rand.Default_Random_State
        context.random_generator = rand.default_random_generator(&r)
        rand.reset(u64(seed) + 100)
        for _ in 0 ..< 600 {
            p: Vec2 = {rand.float32() * 70 - 5, rand.float32() * 70 - 5}
            inside: bool
            for b in scene.boxes[:scene.count] {
                if insideBox(b[0], b[1], b[2], b[3], p) { inside = true }
            }
            testing.expect(t, BspPointSolid(tree, p) == inside, "point")
            angle: f32 = rand.float32() * math.TAU
            d: Vec2 = {math.cos(angle), math.sin(angle)}
            best: f32 = 1e6
            found: bool
            for b in scene.boxes[:scene.count] {
                if tt, ok := rayBox(p, d, b[0], b[1], b[2], b[3], 1e6); ok && tt < best { best, found = tt, true }
            }
            h, got := BspRaycast(tree, p, d)
            testing.expect(t, got == found, "ray hit or miss")
            if got && found { testing.expect(t, math.abs(h.t - best) < 1e-2, "ray distance") }
            // line of sight is the ray cut to the distance
            q: Vec2 = p + d * 12
            visible: bool = !(found && best < 12)
            if !inside { testing.expect(t, BspLineOfSight(tree, p, q) == visible, "line of sight") }
        }
    }
}

@(test)
test_walls_are_cut_where_a_line_crosses_them :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    scratch: [8 * SCRATCH_PER_WALL + 64]Wall
    // two boxes where the long wall of the first lies along the side of the second's line: forces splits
    walls: [8]Wall
    boxWalls(walls[:], 0, 0, 0, 10, 2)
    // the second box stands above the first: its wall lines run through the first
    boxWalls(walls[:], 4, 4, 5, 6, 9)
    testing.expect(t, BspBuild(tree, walls[:], scratch[:]), "builds")
    testing.expect(t, BspPointSolid(tree, {1, 1}) && BspPointSolid(tree, {5, 7}) && !BspPointSolid(tree, {5, 3}), "both solid, the gap between empty")
    testing.expect(t, BspWallCount(tree) >= 8, "pieces")
}

@(test)
test_running_out_of_room_fails_cleanly :: proc(t: ^testing.T) {
    small: Bsp2(4, 4)
    scratch: [200]Wall
    scene: Scene = makeScene(3)
    testing.expect(t, !BspBuild(&small, scene.walls[:scene.count * 4], scratch[:]), "too many walls for the tree")
    testing.expect(t, BspWallCount(&small) == 0 && !BspPointSolid(&small, {5, 5}), "left empty")
    tree: ^Tree = new(Tree)
    defer free(tree)
    tiny: [10]Wall
    testing.expect(t, !BspBuild(tree, scene.walls[:scene.count * 4], tiny[:]), "scratch too small")
}

Visited :: struct {
    list: [64]Wall,
    n:    int,
}

collect :: proc(user: rawptr, wall: Wall) {
    v: ^Visited = cast(^Visited)user
    v.list[v.n] = wall
    v.n += 1
}

@(test)
test_visit_goes_near_to_far :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    scratch: [64]Wall
    walls: [12]Wall
    boxWalls(walls[:], 0, 0, 0, 2, 2)
    boxWalls(walls[:], 4, 10, 0, 12, 2)
    boxWalls(walls[:], 8, 20, 0, 22, 2)
    testing.expect(t, BspBuild(tree, walls[:], scratch[:]), "builds")
    v: Visited
    BspVisit(tree, {-5, 1}, &v, collect)
    testing.expect(t, v.n == 12, "every piece once")
    // the pieces of the box at x 0 come before those of the box at x 20
    first_far: int = -1
    last_near: int = -1
    for i in 0 ..< v.n {
        x: f32 = (v.list[i].a.x + v.list[i].b.x) * 0.5
        if x < 3 { last_near = i }
        if x > 19 && first_far < 0 { first_far = i }
    }
    testing.expect(t, last_near < first_far, "near box first")
    back: Visited
    BspVisit(tree, {-5, 1}, &back, collect, true)
    testing.expect(t, back.n == 12 && back.list[0].a.x > 9, "back to front starts at the far side")
}

@(test)
test_circle_blocked :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    scratch: [64]Wall
    walls: [4]Wall
    boxWalls(walls[:], 0, 2, 2, 4, 4)
    testing.expect(t, BspBuild(tree, walls[:], scratch[:]), "builds")
    testing.expect(t, BspCircleBlocked(tree, {1.5, 3}, 0.6), "touches the left face")
    testing.expect(t, !BspCircleBlocked(tree, {1, 3}, 0.5), "clear")
    testing.expect(t, BspCircleBlocked(tree, {3, 3}, 0.1), "inside")
}

near :: proc(a, b: Vec2, tolerance: f32 = 1e-3) -> bool {
    d: Vec2 = a - b
    return math.sqrt(d.x * d.x + d.y * d.y) <= tolerance
}

@(test)
test_a_circle_sweep_meets_a_face_and_a_corner :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    scratch: [64]Wall
    walls: [4]Wall
    boxWalls(walls[:], 0, 4, -2, 6, 2)
    testing.expect(t, BspBuild(tree, walls[:], scratch[:]), "builds")
    h, ok := BspCircleSweep(tree, {0, 0}, 1, {10, 0})
    testing.expect(t, ok && math.abs(h.t - 0.3) < 1e-4 && h.normal == Vec2{-1, 0} && math.abs(h.point.x - 4) < 1e-4, "the face: the centre stops one radius before it")
    _, ok = BspCircleSweep(tree, {0, 0}, 1, {2, 0})
    testing.expect(t, !ok, "too short to reach")
    _, ok = BspCircleSweep(tree, {0, 3.2}, 1, {10, 0})
    testing.expect(t, !ok, "passes above")
    _, ok = BspCircleSweep(tree, {0, 2.5}, 1, {10, 0})
    testing.expect(t, ok, "the corner is touched")
    h, ok = BspCircleSweep(tree, {0, 3}, 1.5, {10, 0})
    at: Vec2 = Vec2{0, 3} + Vec2{10, 0} * h.t
    testing.expect(t, ok && near(h.point, {4, 2}) && near(at - h.point, {0, 0}, 1.5001) && math.abs(math.sqrt((at.x - 4) * (at.x - 4) + (at.y - 2) * (at.y - 2)) - 1.5) < 1e-3, "the corner: the centre is one radius from it")
    h, ok = BspCircleSweep(tree, {5, 0}, 0.5, {10, 0})
    testing.expect(t, ok && h.t == 0 && h.normal == Vec2{}, "inside a solid")
    h, ok = BspCircleSweep(tree, {3.5, 0}, 1, {5, 0})
    testing.expect(t, ok && h.t == 0 && h.normal == Vec2{-1, 0}, "touching and moving in")
    _, ok = BspCircleSweep(tree, {3.5, 0}, 1, {-5, 0})
    testing.expect(t, !ok, "touching and moving away")
}

// The first contact found by walking the path in small steps and testing the circle against the boxes: the sweep must agree to within a step
@(test)
test_circle_sweeps_match_stepping :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    scratch: [144 * SCRATCH_PER_WALL + 64]Wall
    STEPS :: 1000
    for seed in 1 ..= 4 {
        scene: Scene = makeScene(u64(seed))
        testing.expect(t, BspBuild(tree, scene.walls[:scene.count * 4], scratch[:]), "builds")
        r: rand.Default_Random_State
        context.random_generator = rand.default_random_generator(&r)
        rand.reset(u64(seed) + 500)
        for _ in 0 ..< 400 {
            centre: Vec2 = {rand.float32() * 70 - 5, rand.float32() * 70 - 5}
            radius: f32 = 0.3 + rand.float32() * 1.2
            delta: Vec2 = {rand.float32() * 24 - 12, rand.float32() * 24 - 12}
            overlaps :: proc(scene: ^Scene, c: Vec2, r: f32) -> bool {
                for b in scene.boxes[:scene.count] {
                    nearest: Vec2 = {clamp(c.x, b[0], b[2]), clamp(c.y, b[1], b[3])}
                    d: Vec2 = c - nearest
                    if d.x * d.x + d.y * d.y <= r * r { return true }
                }
                return false
            }
            if overlaps(&scene, centre, radius) { continue }
            first: int = -1
            for k in 1 ..= STEPS {
                if overlaps(&scene, centre + delta * (f32(k) / STEPS), radius) { first = k; break }
            }
            h, ok := BspCircleSweep(tree, centre, radius, delta)
            if first < 0 {
                testing.expect(t, !ok || h.t > 0, "no hit by stepping")
            } else {
                testing.expect(t, ok, "hit by stepping")
                if ok { testing.expectf(t, h.t <= f32(first) / STEPS + 1e-4 && h.t >= f32(first - 1) / STEPS - 3e-3, "time %v, stepping %v", h.t, f32(first) / STEPS) }
            }
        }
    }
}

@(test)
test_a_slide_follows_a_wall_and_never_enters :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    scratch: [64]Wall
    walls: [4]Wall
    boxWalls(walls[:], 0, 4, -300, 6, 300)
    testing.expect(t, BspBuild(tree, walls[:], scratch[:]), "builds")
    position, hit := BspCircleSlide(tree, {0, 0}, 1, {10, 5})
    testing.expect(t, hit && math.abs(position.x - 3) < 0.01 && math.abs(position.y - 5) < 0.01, "stops at the wall and keeps the part along it")
    position = {0, 0}
    for _ in 0 ..< 200 {
        position, _ = BspCircleSlide(tree, position, 1, {0.7, 0.4})
        testing.expectf(t, position.x < 3.01 && !BspCircleBlocked(tree, position, 0.99), "never inside: %v", position)
    }
}

@(test)
test_box_sweeps_match_stepping :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    scratch: [144 * SCRATCH_PER_WALL + 64]Wall
    STEPS :: 1000
    hits: int
    for seed in 1 ..= 4 {
        scene: Scene = makeScene(u64(seed))
        testing.expect(t, BspBuild(tree, scene.walls[:scene.count * 4], scratch[:]), "builds")
        r: rand.Default_Random_State
        context.random_generator = rand.default_random_generator(&r)
        rand.reset(u64(seed) + 700)
        for _ in 0 ..< 400 {
            centre: Vec2 = {rand.float32() * 70 - 5, rand.float32() * 70 - 5}
            half: Vec2 = {0.3 + rand.float32() * 1.2, 0.3 + rand.float32() * 1.2}
            delta: Vec2 = {rand.float32() * 24 - 12, rand.float32() * 24 - 12}
            overlaps :: proc(scene: ^Scene, c, h: Vec2) -> bool {
                for b in scene.boxes[:scene.count] {
                    if c.x + h.x >= b[0] && c.x - h.x <= b[2] && c.y + h.y >= b[1] && c.y - h.y <= b[3] { return true }
                }
                return false
            }
            if overlaps(&scene, centre, half) { continue }
            first: int = -1
            for k in 1 ..= STEPS {
                if overlaps(&scene, centre + delta * (f32(k) / STEPS), half) { first = k; break }
            }
            h, ok := BspBoxSweep(tree, centre, half, delta)
            if first < 0 {
                testing.expect(t, !ok || h.t > 0, "no hit by stepping")
            } else {
                testing.expect(t, ok, "hit by stepping")
                if ok {
                    hits += 1
                    testing.expectf(t, h.t <= f32(first) / STEPS + 1e-4 && h.t >= f32(first - 1) / STEPS - 3e-3, "time %v, stepping %v", h.t, f32(first) / STEPS)
                    testing.expect(t, h.normal.x * delta.x + h.normal.y * delta.y <= 1e-4, "the normal faces the motion")
                }
            }
        }
    }
    testing.expect(t, hits > 100, "enough boxes were hit")
}

@(test)
test_a_box_slides_along_a_wall_and_stays_out :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    scratch: [64]Wall
    walls: [4]Wall
    boxWalls(walls[:], 0, 4, -300, 6, 300)
    testing.expect(t, BspBuild(tree, walls[:], scratch[:]), "builds")
    position, hit := BspBoxSlide(tree, {0, 0}, {1, 2}, {10, 5})
    testing.expect(t, hit && math.abs(position.x - 3) < 0.01 && math.abs(position.y - 5) < 0.01, "stops at the wall and keeps the part along it")
    position = {0, 0}
    for _ in 0 ..< 200 {
        position, _ = BspBoxSlide(tree, position, {1, 2}, {0.7, 0.4})
        testing.expectf(t, position.x < 3.01, "never inside: %v", position)
    }
    // heading at the corner of a small box: the contact stops the box, the slide keeps what is left along the face it chose, never inside the box
    boxWalls(walls[:], 0, 4, 4, 8, 8)
    testing.expect(t, BspBuild(tree, walls[:], scratch[:]), "builds again")
    position, hit = BspBoxSlide(tree, {0, 0}, {1, 1}, {10, 10})
    testing.expectf(t, hit && !(position.x > 3.011 && position.y > 3.011), "stopped at the corner: %v", position)
}

// Tiny and zero length walls: a regular polygon whose edges are cut by pieces a hair long, and a wall of no length. The tree must keep every piece (the stored length is the perimeter) and
// answer points as the polygon does. A wall of no length has no line to split by and must not stop the build.
@(test)
test_tiny_and_empty_walls_are_kept :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    SIDES :: 40
    corners: [SIDES]Vec2
    for i in 0 ..< SIDES {
        angle: f32 = f32(i) * math.TAU / SIDES
        corners[i] = {math.cos(angle) * 5, math.sin(angle) * 5}
    }
    for variant in 0 ..< 8 {
        sizes: [4]f32 = {1e-3, 1e-4, 1e-5, 1e-6}
        tiny: f32 = sizes[variant % 4]
        empty_wall: bool = variant >= 4
        walls: [SIDES * 3 + 1]Wall
        count: int
        perimeter: f32
        for i in 0 ..< SIDES {
            a, b: Vec2 = corners[i], corners[(i + 1) % SIDES]
            d: Vec2 = b - a
            length: f32 = math.sqrt(d.x * d.x + d.y * d.y)
            // the edge in three pieces: a hair, the rest, and a hair again at the other end
            e: Vec2 = d * (tiny / length)
            walls[count + 0] = {a, a + e}
            walls[count + 1] = {a + e, b - e}
            walls[count + 2] = {b - e, b}
            count += 3
            perimeter += length
        }
        if empty_wall {
            walls[count] = {{1, 1}, {1, 1}}
            count += 1
        }
        scratch: [SIDES * 3 * SCRATCH_PER_WALL + 64]Wall
        testing.expectf(t, BspBuild(tree, walls[:count], scratch[:]), "tiny %v (empty wall %v): the build holds", tiny, empty_wall)
        stored: f32
        for w in tree.walls[:tree.wall_count] {
            d: Vec2 = w.b - w.a
            stored += math.sqrt(d.x * d.x + d.y * d.y)
        }
        testing.expectf(t, math.abs(stored - perimeter) < 1e-3, "tiny %v (empty wall %v): the stored walls are as long as the perimeter: %v of %v", tiny, empty_wall, stored, perimeter)
        r: rand.Default_Random_State
        context.random_generator = rand.default_random_generator(&r)
        rand.reset(3)
        checked: int
        for _ in 0 ..< 2000 {
            p: Vec2 = {rand.float32() * 12 - 6, rand.float32() * 12 - 6}
            inside: bool = true
            margin: f32 = max(f32)
            for i in 0 ..< SIDES {
                a, b: Vec2 = corners[i], corners[(i + 1) % SIDES]
                d: Vec2 = b - a
                n: Vec2 = {d.y, -d.x} / math.sqrt(d.x * d.x + d.y * d.y)
                s: f32 = n.x * (p.x - a.x) + n.y * (p.y - a.y)
                if s > 0 { inside = false }
                margin = min(margin, math.abs(s))
            }
            if inside || margin < 0.01 { if margin < 0.01 { continue } }
            checked += 1
            testing.expectf(t, BspPointSolid(tree, p) == inside, "tiny %v (empty wall %v): point %v", tiny, empty_wall, p)
        }
        testing.expect(t, checked > 1000, "enough points")
    }
}

// A hair of a wall as the splitter: the first wall of the list is a chamfer of 1e-3 on a box far from the origin, and with nothing to prefer it is chosen (all scores tie). Its line is
// exact for the floats it was given, so the tree must still answer as the polygon does. (A guard against such splitters was removed for lack of a failing case: this is the case.)
@(test)
test_a_tiny_wall_as_the_splitter :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    X0, Y0, X1, Y1, C :: f32(1000), f32(1000), f32(1010), f32(1010), f32(1e-3)
    chamfer: Wall = {{X1, Y1 - C}, {X1 - C, Y1}}
    walls: [5]Wall = {
        chamfer,
        {{X0, Y0}, {X1, Y0}},
        {{X1, Y0}, {X1, Y1 - C}},
        {{X1 - C, Y1}, {X0, Y1}},
        {{X0, Y1}, {X0, Y0}},
    }
    scratch: [5 * SCRATCH_PER_WALL + 64]Wall
    testing.expect(t, BspBuild(tree, walls[:], scratch[:]), "builds")
    testing.expect(t, tree.walls[tree.nodes[tree.root].first] == chamfer, "the chamfer is the splitter")
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(8)
    checked: int
    for _ in 0 ..< 3000 {
        p: Vec2 = {995 + rand.float32() * 20, 995 + rand.float32() * 20}
        near: f32 = min(math.abs(p.x - X0), math.abs(p.x - X1), math.abs(p.y - Y0), math.abs(p.y - Y1))
        if near < 0.01 { continue }
        checked += 1
        inside: bool = p.x > X0 && p.x < X1 && p.y > Y0 && p.y < Y1
        testing.expectf(t, BspPointSolid(tree, p) == inside, "point %v", p)
    }
    testing.expect(t, checked > 2000, "enough points")
    // a box that is all hairs, far from the origin
    small: [4]Wall
    boxWalls(small[:], 0, 1000, 1000, 1000.004, 1000.004)
    testing.expect(t, BspBuild(tree, small[:], scratch[:]), "the small box builds")
    testing.expect(t, BspPointSolid(tree, {1000.002, 1000.002}), "inside the small box")
    testing.expect(t, !BspPointSolid(tree, {1000.02, 1000.002}) && !BspPointSolid(tree, {999.99, 1000.002}), "outside the small box")
}
