#+build !js
package render_karl2d

// The sun shadow fit of rendering/lighting and the one the Karl2D 3D layer does for itself (`r3d_shadow_fit_cascades`) are the same arithmetic: a drawer that
// fits with one and draws or reads with the other (box3d_physics on Karl2D) puts its cascades where the layer has them. CPU only, no window.

import "core:math"
import "core:math/linalg"
import "core:testing"
import k2 "../../karl2d"
import rlight "../lighting"

@(test)
test_shadow_fit_equals_the_layer :: proc(t: ^testing.T) {
    camera: k2.R3d_Camera = {position = {3, 6, 12}, target = {7.5, 1.8, 1.4}, up = {0, 1, 0}, fov_y_degrees = 60, near = 0.1, far = 500}
    aspect: f32 = 16.0 / 9.0
    sun: k2.Vec3 = {0.5, 0.8, 0.4}
    look: rlight.Vec3 = linalg.normalize(camera.target - camera.position)
    right: rlight.Vec3 = linalg.normalize(linalg.cross(look, rlight.Vec3{0, 1, 0}))
    view: rlight.ShadowView = {
        eye = camera.position, look = look, right = right, up = linalg.cross(right, look),
        tan_half_fov = math.tan(math.to_radians(camera.fov_y_degrees) * 0.5), aspect = aspect,
    }
    cases: [2]struct { layer: k2.R3d_Shadow, ours: rlight.ShadowSettings } = {
        {{mode = .Simple, distance = 30, size = 2048}, {cascades = 1, size = 2048, near = camera.near, far = 30}},
        {{mode = .Cascaded, distance = 50, size = 4096, cascades = 4, split_near = 10, split_lambda = 0.5}, {cascades = 4, size = 2048, near = 10, far = 50, lambda = 0.5}},
    }
    for c in cases {
        layer, layer_count := k2.r3d_shadow_fit_cascades(camera, aspect, sun, c.layer)
        ours, count := rlight.ShadowFitCascades(view, sun, c.ours)
        testing.expect_value(t, count, layer_count)
        for i in 0 ..< count {
            l: k2.R3d_Shadow_Fit = layer[i]
            o: rlight.ShadowFit = ours[i]
            testing.expect_value(t, o.size, l.size)
            // the texel snap rounds both to the same lattice: equal to a small part of a texel
            if linalg.length(o.center - l.camera.target) > 0.01 * o.texel_world || abs(o.radius - l.camera.ortho_height / 2) > 1e-4 * o.radius ||
               abs(o.texel_world - l.texel_world) > 1e-4 * o.texel_world || abs(o.far - l.distance) > 1e-4 * o.far {
                testing.expectf(t, false, "%v cascade %d: ours %v, %v, %v, %v; the layer's %v, %v, %v, %v", c.layer.mode, i,
                    o.center, o.radius, o.texel_world, o.far, l.camera.target, l.camera.ortho_height / 2, l.texel_world, l.distance)
            }
            testing.expect(t, linalg.length(o.eye - l.camera.position) < 1e-3, "the light looks from the same place")
        }
    }
}
