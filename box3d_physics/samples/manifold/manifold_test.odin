#+build !js
package box3d_sample_manifold

import "core:testing"
import b3o "../.."

@(test)
SamplesRunTest :: proc(t: ^testing.T) {
    failures := b3o.SmokeTest()
    defer delete(failures)
    for failure in failures { testing.expect(t, false, failure) }
}

@(test)
SamplesRegisteredTest :: proc(t: ^testing.T) {
    // the C++ file registers 14 samples of the category, in this order
    names: [14]string = {"Sphere vs Sphere", "Capsule vs Sphere", "Hull vs Sphere", "Triangle vs Sphere", "Capsule vs Capsule", "Capsule vs Hull", "Triangle vs Capsule", "Hull vs Hull", "Hull Culling", "Edge Axis Wedge", "Triangle vs Hull", "Hull Ghost Manifold", "Sphere Ghost Manifold", "Ghost Oracle"}
    testing.expect_value(t, b3o.SampleCount(), len(names))
    for name, i in names {
        testing.expect_value(t, b3o.GetSample(i).name, name)
        testing.expect_value(t, b3o.GetSample(i).category, "Manifold")
    }
}
