// Build time and query cost of bsp3d against a loop over all the triangles, on a field of boxes.
// Run from odin_utilities/spatial/bsp3d: odin run tool/bench -o:speed
package main

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:time"
import bsp "../.."
import gm "../../../geometry3d"

Big :: bsp.Bsp3(262144, 262144)

boxTriangles :: proc(out: []bsp.Triangle, at: int, lo, hi: gm.vec3) {
    n: int = at
    for axis in 0 ..< 3 {
        u: int = (axis + 1) % 3
        w: int = (axis + 2) % 3
        for sign in 0 ..< 2 {
            corners: [4]gm.vec3
            for k in 0 ..< 4 {
                c: gm.vec3
                c[axis] = hi[axis] if sign == 1 else lo[axis]
                c[u] = hi[u] if (k == 1 || k == 2) else lo[u]
                c[w] = hi[w] if (k == 2 || k == 3) else lo[w]
                corners[k] = c
            }
            outward: gm.vec3
            outward[axis] = 1 if sign == 1 else -1
            for tri in ([2][3]int{{0, 1, 2}, {0, 2, 3}}) {
                t: bsp.Triangle = {corners[tri[0]], corners[tri[1]], corners[tri[2]]}
                if linalg.dot(linalg.cross(t.b - t.a, t.c - t.a), outward) < 0 { t.b, t.c = t.c, t.b }
                out[n] = t
                n += 1
            }
        }
    }
}

main :: proc() {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(5)
    tree: ^Big = new(Big)
    fmt.println("boxes   triangles   pieces   build ms   point tree/loop ms   ray tree/loop ms   sphere sweep tree/loop ms   capsule sweep tree/loop ms   box sweep tree/loop ms   (5000 queries)")
    for side in ([]int{4, 6, 8, 10}) {
        count: int = side * side * side
        tris := make([]bsp.Triangle, count * 12)
        defer delete(tris)
        for i in 0 ..< count {
            c: gm.vec3 = {f32(i % side), f32((i / side) % side), f32(i / (side * side))} * 10
            lo: gm.vec3 = c + {1, 1, 1} + {rand.float32(), rand.float32(), rand.float32()} * 2
            boxTriangles(tris, i * 12, lo, lo + {2, 2, 2} + {rand.float32(), rand.float32(), rand.float32()} * 4)
        }
        scratch := make([]bsp.Triangle, bsp.BspScratchSize(len(tris)))
        defer delete(scratch)
        start := time.tick_now()
        ok := bsp.BspBuild(tree, tris, scratch)
        build: f64 = time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
        if !ok { fmt.println(count, "build failed"); continue }
        size: f32 = f32(side) * 10
        points := make([]gm.vec3, 5000)
        defer delete(points)
        for &p in points { p = {rand.float32(), rand.float32(), rand.float32()} * size }
        sink: int
        start = time.tick_now()
        for p in points { if bsp.BspPointSolid(tree, p) { sink += 1 } }
        t_point: f64 = time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
        // the loop: a point is inside a closed convex box when it is behind all of its triangles' planes
        start = time.tick_now()
        for p in points {
            for i := 0; i < len(tris); i += 12 {
                inside: bool = true
                for k in 0 ..< 12 {
                    tri: gm.Triangle = tris[i + k]
                    if linalg.dot(gm.TriangleNormal(tri), p - tri.a) > 0 { inside = false; break }
                }
                if inside { sink += 1; break }
            }
        }
        l_point: f64 = time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
        dirs := make([]gm.vec3, 5000)
        defer delete(dirs)
        for &d in dirs { d = linalg.normalize0(gm.vec3{rand.float32() - 0.5, rand.float32() - 0.5, rand.float32() - 0.5}) }
        start = time.tick_now()
        for p, i in points { if _, hit := bsp.BspRaycast(tree, p, dirs[i], 30); hit { sink += 1 } }
        t_ray: f64 = time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
        start = time.tick_now()
        for p, i in points {
            ray: gm.Ray = {p, dirs[i]}
            best: f32 = 30
            for tri in tris {
                if h, got := gm.RaycastTriangle(ray, tri, best); got && h.t < best { best = h.t; sink += 1 }
            }
        }
        l_ray: f64 = time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
        // sweeps of a sphere and of a capsule 1.5 units long, both of radius 0.5, 4 units along a random direction; the loop is the geometry3d sweep against every triangle
        MOVE :: 4
        start = time.tick_now()
        for p, i in points { if _, hit := bsp.BspSphereSweep(tree, p, 0.5, dirs[i] * MOVE); hit { sink += 1 } }
        t_sphere: f64 = time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
        start = time.tick_now()
        for p, i in points { if _, hit := bsp.BspCapsuleSweep(tree, p, p + {0, 1.5, 0}, 0.5, dirs[i] * MOVE); hit { sink += 1 } }
        t_capsule: f64 = time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
        box_at :: proc(p: gm.vec3) -> gm.Obb { return gm.ObbFromBox(gm.BoxFromCentre(p, {0.5, 0.5, 0.5})) }
        start = time.tick_now()
        for p, i in points { if _, hit := bsp.BspBoxSweep(tree, box_at(p), dirs[i] * MOVE); hit { sink += 1 } }
        t_box: f64 = time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
        // the loops run on 500 queries and are scaled to 5000: they are slow
        start = time.tick_now()
        for p, i in points[:500] {
            for tri in tris { if _, got := gm.SweepSphereTriangle({p, 0.5}, dirs[i] * MOVE, tri); got { sink += 1 } }
        }
        l_sphere: f64 = time.duration_milliseconds(time.tick_diff(start, time.tick_now())) * 10
        start = time.tick_now()
        for p, i in points[:500] {
            for tri in tris { if _, got := gm.SweepCapsuleTriangle({p, p + {0, 1.5, 0}, 0.5}, dirs[i] * MOVE, tri); got { sink += 1 } }
        }
        l_capsule: f64 = time.duration_milliseconds(time.tick_diff(start, time.tick_now())) * 10
        start = time.tick_now()
        for p, i in points[:500] {
            for tri in tris { if _, got := gm.SweepObbTriangle(box_at(p), dirs[i] * MOVE, tri); got { sink += 1 } }
        }
        l_box: f64 = time.duration_milliseconds(time.tick_diff(start, time.tick_now())) * 10
        fmt.printf("%5d %9d %8d %10.2f %12.2f / %-9.2f %10.2f / %-9.2f %10.2f / %-9.2f %10.2f / %-9.2f %10.2f / %-9.2f\n", count, len(tris), bsp.BspTriangleCount(tree), build, t_point, l_point, t_ray, l_ray, t_sphere, l_sphere, t_capsule, l_capsule, t_box, l_box)
        if sink < 0 { fmt.println(sink, math.PI) }
    }
}
