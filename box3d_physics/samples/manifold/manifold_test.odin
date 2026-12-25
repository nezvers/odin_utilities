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
    // the C++ file registers these 14 samples of the category; the browser lists them sorted by name, as SortSamples of the C++ does
    names: [14]string = {"Capsule vs Capsule", "Capsule vs Hull", "Capsule vs Sphere", "Edge Axis Wedge", "Ghost Oracle", "Hull Culling", "Hull Ghost Manifold", "Hull vs Hull", "Hull vs Sphere", "Sphere Ghost Manifold", "Sphere vs Sphere", "Triangle vs Capsule", "Triangle vs Hull", "Triangle vs Sphere"}
    testing.expect_value(t, b3o.SampleCount(), len(names))
    for name, i in names {
        testing.expect_value(t, b3o.GetSample(i).name, name)
        testing.expect_value(t, b3o.GetSample(i).category, "Manifold")
    }
}
