#+build !js
package box3d_shared

import "core:sync"
import "core:testing"

@(test)
MeshDropTest :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)
    testing.expect_value(t, GetMeshDropBodyIndex(nil), -1)
    testing.expect_value(t, GetMeshDropBodyIndex(rawptr(uintptr(5))), 4)
    testing.expect_value(t, GetMeshDropBodyIndex(rawptr(uintptr(MESH_DROP_BODY_COUNT + 1))), -1)
    testing.expect(t, GetMeshDropSeed(1, 0) != GetMeshDropSeed(1, 1))
    testing.expect(t, GetMeshDropSeed(0, 0) != 0)

    settings: MeshDropSettings = GetDefaultMeshDropSettings()
    depth: ^MeshDropDepth = new(MeshDropDepth)
    defer free(depth)
    ResetMeshDropDepth(depth, settings, nil)
    testing.expect_value(t, depth.probeCount, 8)
    testing.expect_value(t, depth.maxIndex, -1)

    // a point high above the flat part of the wave is far from it, a point under the wave is negative
    above: f32 = getWaveDistance(depth, {0.5, 3, 0.5})
    below: f32 = getWaveDistance(depth, {0.5, -3, 0.5})
    testing.expect(t, above > 1)
    testing.expect(t, below < -1)
}
