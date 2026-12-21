#+build !js
package box3d_shared

import "core:sync"
import "core:testing"
import b3 "../box3d"

// Separated poses have an exact reference, the union of the triangles. Without ghost handling the oracle has to find ghosts in every scene, which
// shows it has teeth. With ghost handling a pose fails as a ghost when a manifold carries a normal the union lacks at its deep points, and as a
// miss when the union closest pair goes unrepresented with ghost handling but not without it. Both are rare rather than absent, so each has a
// budget holding the current count (the counts belong to the first ORACLE_SCAN_POSES poses). The remaining ghost, wave pose 291, is a hull face
// normal admitted by a vertex cone with the deepest point half a linear slop from the vertex.
@(test)
MeshGhostOracleTest :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)
    ghost_budget: [OracleScene]int
    ghost_budget[.Wave] = 1
    missed_budget: [OracleScene]int
    for scene in OracleScene {
        mesh: ^b3.MeshData = CreateOracleMesh(scene)
        testing.expect(t, mesh != nil)
        if mesh == nil { continue }
        scan: OracleScan = ScanGhostOracle(mesh, scene, ORACLE_SCAN_POSES)
        b3.DestroyMesh(mesh)

        testing.expectf(t, scan.valid_count > ORACLE_SCAN_POSES / 2, "%s: valid %d", ORACLE_SCENE_NAMES[scene], scan.valid_count)
        testing.expectf(t, scan.raw_ghost_poses > 0, "%s: no unhandled ghost found", ORACLE_SCENE_NAMES[scene])
        testing.expectf(t, scan.ghost_poses <= ghost_budget[scene], "%s: ghosts %d of %d (first pose %d)", ORACLE_SCENE_NAMES[scene], scan.ghost_poses, ghost_budget[scene], scan.first_ghost)
        testing.expectf(t, scan.missed_poses <= missed_budget[scene], "%s: missed %d of %d (first pose %d)", ORACLE_SCENE_NAMES[scene], scan.missed_poses, missed_budget[scene], scan.first_missed)
    }
}
