// Build time and query cost of bsp2d against a loop over all the walls, on a field of boxes.
// Run from odin_utilities/spatial/bsp2d: odin run tool/bench -o:speed
package main

import "core:fmt"
import "core:math"
import "core:math/rand"
import "core:time"
import bsp "../.."

Big :: bsp.Bsp2(65536, 65536)

main :: proc() {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(5)
    tree: ^Big = new(Big)
    fmt.println("boxes   walls   pieces   build ms   point tree/loop ms   ray tree/loop ms   circle sweep ms   box sweep ms   (20000 queries)")
    for side in ([]int{8, 16, 32, 64}) {
        count: int = side * side
        walls := make([]bsp.Wall, count * 4)
        defer delete(walls)
        for i in 0 ..< count {
            cx: f32 = f32(i % side) * 10
            cy: f32 = f32(i / side) * 10
            x0, y0: f32 = cx + 1 + rand.float32() * 2, cy + 1 + rand.float32() * 2
            x1, y1: f32 = x0 + 2 + rand.float32() * 4, y0 + 2 + rand.float32() * 4
            walls[i * 4 + 0] = {{x0, y0}, {x1, y0}}
            walls[i * 4 + 1] = {{x1, y0}, {x1, y1}}
            walls[i * 4 + 2] = {{x1, y1}, {x0, y1}}
            walls[i * 4 + 3] = {{x0, y1}, {x0, y0}}
        }
        scratch := make([]bsp.Wall, bsp.BspScratchSize(len(walls)))
        defer delete(scratch)
        start := time.tick_now()
        ok := bsp.BspBuild(tree, walls, scratch)
        build: f64 = time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
        if !ok { fmt.println(count, "build failed"); continue }

        size: f32 = f32(side) * 10
        points := make([]bsp.Vec2, 20000)
        defer delete(points)
        for &p in points { p = {rand.float32() * size, rand.float32() * size} }
        sink: int
        start = time.tick_now()
        for p in points { if bsp.BspPointSolid(tree, p) { sink += 1 } }
        t_point: f64 = time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
        // the loop: a point is inside a box when it is behind all four of its walls
        start = time.tick_now()
        for p in points {
            for i := 0; i < len(walls); i += 4 {
                inside: bool = true
                for k in 0 ..< 4 {
                    n: bsp.Vec2 = bsp.WallNormal(walls[i + k])
                    if n.x * (p.x - walls[i + k].a.x) + n.y * (p.y - walls[i + k].a.y) > 0 { inside = false; break }
                }
                if inside { sink += 1; break }
            }
        }
        l_point: f64 = time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
        start = time.tick_now()
        for p in points {
            a: f32 = rand.float32() * math.TAU
            if _, hit := bsp.BspRaycast(tree, p, {math.cos(a), math.sin(a)}, 60); hit { sink += 1 }
        }
        t_ray: f64 = time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
        start = time.tick_now()
        for p in points {
            a: f32 = rand.float32() * math.TAU
            d: bsp.Vec2 = {math.cos(a), math.sin(a)}
            best: f32 = 60
            for w in walls {
                e: bsp.Vec2 = w.b - w.a
                den: f32 = d.x * e.y - d.y * e.x
                if abs(den) < 1e-9 { continue }
                q: bsp.Vec2 = w.a - p
                t: f32 = (q.x * e.y - q.y * e.x) / den
                u: f32 = (q.x * d.y - q.y * d.x) / den
                if t >= 0 && t < best && u >= 0 && u <= 1 { best = t; sink += 1 }
            }
        }
        l_ray: f64 = time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
        // circle sweeps of radius 0.5 along 4 units in a random direction (no loop to compare: the loop would be the sweep of every wall)
        start = time.tick_now()
        for p in points {
            a: f32 = rand.float32() * math.TAU
            if _, hit := bsp.BspCircleSweep(tree, p, 0.5, {math.cos(a), math.sin(a)} * 4); hit { sink += 1 }
        }
        t_sweep: f64 = time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
        start = time.tick_now()
        for p in points {
            a: f32 = rand.float32() * math.TAU
            if _, hit := bsp.BspBoxSweep(tree, p, {0.5, 0.5}, {math.cos(a), math.sin(a)} * 4); hit { sink += 1 }
        }
        t_box: f64 = time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
        fmt.printf("%5d %7d %8d %10.2f %12.2f / %-9.2f %10.2f / %-9.2f %10.2f %10.2f\n", count, len(walls), bsp.BspWallCount(tree), build, t_point, l_point, t_ray, l_ray, t_sweep, t_box)
        if sink < 0 { fmt.println(sink) }
    }
}
