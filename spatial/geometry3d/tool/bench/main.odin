// Times the sweeps of geometry3d: ns per call for a pair that meets and a pair that is far apart (the common case in a game: most candidates from a broad phase do not touch).
// Run optimised, a debug build says nothing about speed: odin run tool/bench -o:speed
package main

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:time"
import gm "../.."

CALLS :: 200_000

// Rotating, jittered scenes so that the compiler cannot hoist anything and the branches are not always the same
Scene :: struct {
    sphere:   gm.Sphere,
    capsule:  gm.Capsule,
    box:      gm.Box,
    obb:      gm.Obb,
    triangle: gm.Triangle,
}

sceneAt :: proc(i: int, offset: gm.vec3) -> Scene {
    f: f32 = f32(i % 64) / 64
    q: quaternion128 = linalg.quaternion_angle_axis_f32(f * math.TAU, linalg.normalize0(gm.vec3{1, 2, 3}))
    shift: gm.vec3 = offset + {f * 0.3, 0, -f * 0.2}
    return {
        sphere = {shift, 0.5},
        capsule = {shift + {0, -0.5, 0}, shift + {0, 0.7, 0}, 0.4},
        box = gm.BoxFromCentre(shift, {0.6, 0.6, 0.6}),
        obb = gm.ObbFromQuaternion(shift, {0.6, 0.5, 0.7}, q),
        triangle = {shift + {-0.7, 0, -0.7}, shift + {0.7, 0, -0.5}, shift + {0, 0.3, 0.8}},
    }
}

time_it :: proc(label: string, still_near, still_far: gm.vec3, call: proc(mover, still: Scene, delta: gm.vec3) -> bool) {
    delta: gm.vec3 = {10, 0.2, 0}
    for pair in 0 ..< 2 {
        offset: gm.vec3 = still_near if pair == 0 else still_far
        hits: int
        sw: time.Stopwatch
        time.stopwatch_start(&sw)
        for i in 0 ..< CALLS {
            if call(sceneAt(i, {0, 0, 0}), sceneAt(i + 7, offset), delta) { hits += 1 }
        }
        time.stopwatch_stop(&sw)
        ns: f64 = f64(time.duration_nanoseconds(time.stopwatch_duration(sw))) / CALLS
        fmt.printf("%-28s %-5s %7.1f ns/call   (%d of %d hit)\n", label, "meets" if pair == 0 else "far", ns, hits, CALLS)
    }
}

main :: proc() {
    near: gm.vec3 = {4, 0.3, 0.2}
    far: gm.vec3 = {60, 40, 40}
    time_it("sphere / box", near, far, proc(a, b: Scene, d: gm.vec3) -> bool { _, ok := gm.SweepSphereBox(a.sphere, d, b.box); return ok })
    time_it("sphere / triangle", near, far, proc(a, b: Scene, d: gm.vec3) -> bool { _, ok := gm.SweepSphereTriangle(a.sphere, d, b.triangle); return ok })
    time_it("capsule / box", near, far, proc(a, b: Scene, d: gm.vec3) -> bool { _, ok := gm.SweepCapsuleBox(a.capsule, d, b.box); return ok })
    time_it("capsule / triangle", near, far, proc(a, b: Scene, d: gm.vec3) -> bool { _, ok := gm.SweepCapsuleTriangle(a.capsule, d, b.triangle); return ok })
    time_it("capsule / capsule", near, far, proc(a, b: Scene, d: gm.vec3) -> bool { _, ok := gm.SweepCapsuleCapsule(a.capsule, d, b.capsule); return ok })
    time_it("box / box (axis aligned)", near, far, proc(a, b: Scene, d: gm.vec3) -> bool { _, ok := gm.SweepBoxBox(a.box, d, b.box); return ok })
    time_it("obb / obb", near, far, proc(a, b: Scene, d: gm.vec3) -> bool { _, ok := gm.SweepObbObb(a.obb, d, b.obb); return ok })
    time_it("obb / triangle", near, far, proc(a, b: Scene, d: gm.vec3) -> bool { _, ok := gm.SweepObbTriangle(a.obb, d, b.triangle); return ok })
    time_it("triangle / triangle", near, far, proc(a, b: Scene, d: gm.vec3) -> bool { _, ok := gm.SweepTriangleTriangle(a.triangle, d, b.triangle); return ok })
}
