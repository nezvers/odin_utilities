#+build !js
package box3d_shared

import "core:sync"
import "core:testing"

// The triangles of an L shaped (non convex) ring cover exactly its area
@(test)
EarcutLShapeTest :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)
    ring: [6][2]f64 = {{0, 0}, {2, 0}, {2, 1}, {1, 1}, {1, 2}, {0, 2}}
    pool: [6 * 4]EarcutNode
    out: [12]u32
    count: int = Earcut(ring[:], pool[:], out[:])
    testing.expect_value(t, count, 12)
    area: f64 = 0
    for k := 0; k + 3 <= count; k += 3 {
        a: [2]f64 = ring[out[k]]
        b: [2]f64 = ring[out[k + 1]]
        c: [2]f64 = ring[out[k + 2]]
        area += abs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)) * 0.5
    }
    testing.expect(t, abs(area - 3) < 1e-9, "the triangles do not cover the ring")
}
