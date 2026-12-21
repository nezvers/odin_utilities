#+build !js
package box3d_sample_determinism

import "core:testing"
import b3o "../.."

@(test)
SamplesRunTest :: proc(t: ^testing.T) {
    failures := b3o.SmokeTest()
    defer delete(failures)
    for failure in failures { testing.expect(t, false, failure) }
}
