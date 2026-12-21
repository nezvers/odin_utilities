#+build !js
package box3d_shared

import "core:sync"
import "core:testing"

// Box3D world creation is not thread safe and the test runner is multi threaded: the tests of the scenarios in this package take turns
ScenarioTestLock: sync.Mutex

@(test)
UtilsRngTest :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)
    a: Rng = {seed = 12345}
    b: Rng = {seed = 12345}
    for _ in 0 ..< 100 {
        x: f32 = RngFloatRange(&a, -1, 1)
        testing.expect(t, x >= -1 && x <= 1)
        testing.expect_value(t, RngFloatRange(&b, -1, 1), x)
    }
    // the first XorShift32 step of 12345, as in utils.h
    c: Rng = {seed = 12345}
    x: u32 = 12345
    x ~= x << 13
    x ~= x >> 17
    x ~= x << 5
    testing.expect_value(t, RngInt(&c), i32(x % 32768))
    testing.expect(t, GetNumberOfCores() >= 1)
}
