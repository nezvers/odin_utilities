#+build !js
package box3d_shared

import "core:sync"
import "core:testing"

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
