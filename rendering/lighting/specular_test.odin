#+build !js
package render_lighting

// A test file of its own: the package builds for the web, where core:testing does not compile

import "core:math"
import "core:testing"

@(test)
SunSpecularTest :: proc(t: ^testing.T) {
    up: Vec3 = {0, 1, 0}
    // head on: D = 1 / (pi alpha^2), the visibility 1/4, Fresnel f0
    roughness: f32 = 0.5
    alpha: f32 = roughness * roughness
    head_on: [3]f32 = SunSpecular(up, up, up, {0.04, 0.5, 1}, roughness)
    want: f32 = 1 / (4 * math.PI * alpha * alpha)
    testing.expectf(t, abs(head_on.x - 0.04 * want) < 1e-3 * want && abs(head_on.z - want) < 1e-3 * want, "head on %v, want %v times f0", head_on, want)
    // a light behind the surface gives nothing
    testing.expect(t, SunSpecular(up, up, {0, -1, 0}, {1, 1, 1}, roughness) == {})
    // a smoother surface has the higher, narrower peak
    smooth: [3]f32 = SunSpecular(up, up, up, {1, 1, 1}, 0.2)
    rough: [3]f32 = SunSpecular(up, up, up, {1, 1, 1}, 0.8)
    testing.expect(t, smooth.x > rough.x)
    off: Vec3 = {math.sin_f32(0.6), math.cos_f32(0.6), 0}
    testing.expect(t, SunSpecular(up, up, off, {1, 1, 1}, 0.2).x < 0.05 * smooth.x)
    testing.expect(t, SunSpecular(up, up, off, {1, 1, 1}, 0.8).x > 0.2 * rough.x)
    // grazing angles turn every surface toward a white mirror (Schlick)
    grazing_l: Vec3 = {math.sin_f32(1.5), math.cos_f32(1.5), 0}
    grazing_v: Vec3 = {-math.sin_f32(1.5), math.cos_f32(1.5), 0}
    grazing: [3]f32 = SunSpecular(up, grazing_v, grazing_l, {0.04, 0.04, 0.04}, 0.5)
    testing.expect(t, grazing.x > 0 && math.is_nan(grazing.x) == false)
}
