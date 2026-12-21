// Port of box3d/shared/sat_benchmark.c and sat_benchmark.h: GJK (ShapeDistance) on hull pairs held inside the speculative margin.
//
// not ported: the SAT half. `b3ComputeSeparatingAxis`, `b3GetBestAxis` and `b3SetSIMDWidth` are internal to the Box3D library (the C++ samples only
// build this with BOX3D_INTERNAL_BENCHMARKS, linked statically) and the bindings do not export them. The pair placement and the GJK timing work as
// in C, `satMs` and `earlyReturnCount` stay zero, and SetSimdWidth / GetSimdWidth are left out.
package box3d_shared

import b3 "vendor:box3d"
import b3o ".."
import "core:sync"
import "core:testing"

SatHullType :: enum i32 {
    complex,
    rock,
    cylinder,
}

SAT_HULL_TYPE_COUNT :: len(SatHullType)

SAT_PAIR_COUNT :: 1000

SatBenchmarkData :: struct {
    hullA:             ^b3.HullData,
    hullB:             ^b3.HullData,
    innerRadiusA:      f32,
    innerRadiusB:      f32,

    // Hull A sits at the origin so these are the poses of B in the frame of A
    transforms:        [SAT_PAIR_COUNT]b3.Transform,

    // Converged GJK caches for a warm started distance query
    caches:            [SAT_PAIR_COUNT]b3.SimplexCache,

    targetDistance:    f32,
    maxPlacementError: f32,
}

SatBenchmarkResult :: struct {
    distanceMs:        f32,
    satMs:             f32,
    queryCount:        int,
    averageDistance:   f32,
    averageSeparation: f32,
    averageIterations: f32,

    // Should be zero, otherwise the placement let SAT exit early
    earlyReturnCount:  int,
}

GetSatHullName :: proc(type: SatHullType) -> string {
    switch type {
    case .complex: return "complex"
    case .rock: return "rock"
    case .cylinder: return "cylinder"
    }
    return "unknown"
}

@(private = "file")
benchCreateSatHull :: proc(type: SatHullType) -> ^b3.HullData {
    switch type {
    case .complex: return CreateComplexHull(0.5)
    case .rock: return b3.CreateRock(0.5)
    case .cylinder: return b3.CreateCylinder(1, 0.1, -0.5, 32)
    }
    assert(false)
    return nil
}

@(private = "file")
benchGetBoundingRadius :: proc(hull: ^b3.HullData) -> f32 {
    center: b3.Vec3 = b3.AABB_Center(hull.aabb)
    extents: b3.Vec3 = b3.AABB_Extents(hull.aabb)
    return b3.Length(center) + b3.Length(extents)
}

// `data` is provided by the caller (no hidden allocation); it is overwritten
CreateSatBenchmark :: proc(data: ^SatBenchmarkData, typeA: SatHullType, typeB: SatHullType) {
    data^ = {}
    data.hullA = benchCreateSatHull(typeA)
    data.hullB = benchCreateSatHull(typeB)
    data.innerRadiusA = data.hullA.innerRadius
    data.innerRadiusB = data.hullB.innerRadius

    hullA: ^b3.HullData = data.hullA
    hullB: ^b3.HullData = data.hullB

    input: b3.DistanceInput = {
        proxyA = {cast([^]b3.Vec3)b3.GetHullPoints(hullA).?, hullA.vertexCount, 0},
        proxyB = {cast([^]b3.Vec3)b3.GetHullPoints(hullB).?, hullB.vertexCount, 0},
        useRadii = false,
    }

    target: f32 = 0.5 * b3.SPECULATIVE_DISTANCE()
    tolerance: f32 = 0.01 * target
    reach: f32 = benchGetBoundingRadius(hullA) + benchGetBoundingRadius(hullB) + 0.5

    data.targetDistance = target
    data.maxPlacementError = 0

    // a seed of its own, so the placement does not touch the sample's random numbers
    rng: b3o.Rng = b3o.RngInit(1234)

    for i in 0 ..< SAT_PAIR_COUNT {
        q: b3.Quat = b3o.RngQuat(&rng)
        direction: b3.Vec3 = b3.RotateVector(b3o.RngQuat(&rng), b3.Vec3_axisX)
        transform: b3.Transform = {reach * direction, q}

        // Newton iteration, the gradient of distance with respect to the position of B is the normal. Distance is 1-Lipschitz so each step
        // lands at or above the target and never overlaps.
        cache: b3.SimplexCache
        err: f32 = 0
        for _ in 0 ..< 20 {
            input.transform = transform
            output: b3.DistanceOutput = b3.ShapeDistance(input, &cache, nil, 0)
            err = output.distance - target
            if abs(err) < tolerance {
                break
            }

            transform.p = transform.p - err * output.normal
        }

        data.transforms[i] = transform
        data.caches[i] = cache
        data.maxPlacementError = max(data.maxPlacementError, abs(err))
    }
}

DestroySatBenchmark :: proc(data: ^SatBenchmarkData) {
    if data.hullA != nil { b3.DestroyHull(data.hullA) }
    if data.hullB != nil { b3.DestroyHull(data.hullB) }
    data^ = {}
}

// Disabling the inscribed sphere bound makes SAT evaluate every face and edge candidate (only SAT reads the radius)
EnableSatInscribedSphere :: proc(data: ^SatBenchmarkData, flag: bool) {
    // A hugely negative radius drives the SAT upper bound so high that no candidate is skipped. It must stay finite or the bound becomes NaN.
    disabledRadius: f32 = -b3.HUGE()
    data.hullA.innerRadius = data.innerRadiusA if flag else disabledRadius
    data.hullB.innerRadius = data.innerRadiusB if flag else disabledRadius
}

RunSatBenchmark :: proc(data: ^SatBenchmarkData, repeatCount: int, warmStartDistance: bool) -> SatBenchmarkResult {
    hullA: ^b3.HullData = data.hullA
    hullB: ^b3.HullData = data.hullB

    input: b3.DistanceInput = {
        proxyA = {cast([^]b3.Vec3)b3.GetHullPoints(hullA).?, hullA.vertexCount, 0},
        proxyB = {cast([^]b3.Vec3)b3.GetHullPoints(hullB).?, hullB.vertexCount, 0},
        useRadii = false,
    }

    distanceSum: f32 = 0
    iterationSum: int = 0

    ticks: u64 = b3.GetTicks()

    for _ in 0 ..< repeatCount {
        for i in 0 ..< SAT_PAIR_COUNT {
            input.transform = data.transforms[i]
            cache: b3.SimplexCache = data.caches[i] if warmStartDistance else {}
            output: b3.DistanceOutput = b3.ShapeDistance(input, &cache, nil, 0)
            distanceSum += output.distance
            iterationSum += int(output.iterations)
        }
    }

    distanceMs: f32 = b3.GetMillisecondsAndReset(&ticks)

    queryCount: int = repeatCount * SAT_PAIR_COUNT
    return {
        distanceMs = distanceMs,
        satMs = 0,
        queryCount = queryCount,
        averageDistance = distanceSum / f32(queryCount),
        averageSeparation = 0,
        averageIterations = f32(iterationSum) / f32(queryCount),
        earlyReturnCount = 0,
    }
}

@(private = "file")
sat_test_lock: sync.Mutex

@(test)
SatBenchmarkTest :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)

    data: ^SatBenchmarkData = new(SatBenchmarkData)
    defer free(data)

    for type in SatHullType {
        CreateSatBenchmark(data, type, type)
        testing.expectf(t, data.maxPlacementError < 0.01 * data.targetDistance * 2, "%s placement error %f", GetSatHullName(type), data.maxPlacementError)

        result: SatBenchmarkResult = RunSatBenchmark(data, 1, true)
        testing.expect_value(t, result.queryCount, SAT_PAIR_COUNT)
        testing.expectf(t, abs(result.averageDistance - data.targetDistance) < 0.1 * data.targetDistance, "%s average distance %f", GetSatHullName(type), result.averageDistance)
        EnableSatInscribedSphere(data, false)
        EnableSatInscribedSphere(data, true)
        DestroySatBenchmark(data)
    }
}
