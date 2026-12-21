#+build !js
package box3d_sample_continuous

import "core:testing"
import b3o "../.."

@(test)
SamplesRunTest :: proc(t: ^testing.T) {
    failures := b3o.SmokeTest(frames = 20, keys = false)
    defer delete(failures)
    for failure in failures { testing.expect(t, false, failure) }
}
