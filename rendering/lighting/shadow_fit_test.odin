#+build !js
package render_lighting

// A test file of its own: the package builds for the web, where core:testing does not compile

import "core:math"
import "core:testing"

// A camera at `eye` turned by `yaw` about the vertical, looking 20 degrees down, 60 degrees of vertical field of view
@(private = "file")
test_view :: proc(eye: Vec3, yaw: f32, aspect: f32) -> (view: ShadowView) {
    pitch: f32 = -20 * math.RAD_PER_DEG
    view.eye = eye
    view.look = {math.sin(yaw) * math.cos(pitch), math.sin(pitch), -math.cos(yaw) * math.cos(pitch)}
    view.right = normalize(cross(view.look, {0, 1, 0}))
    view.up = cross(view.right, view.look)
    view.tan_half_fov = math.tan(f32(30 * math.RAD_PER_DEG))
    view.aspect = aspect
    return
}

@(private = "file")
TEST_SUN: Vec3 : {0.48795, 0.78072, 0.39036}    // {0.5, 0.8, 0.4} / 1.024695

// The splits are PSSM, and every point of a cascade's slice of the view lands inside its map and its depth range
@(test)
test_cascades_cover_their_slices :: proc(t: ^testing.T) {
    testing.expect(t, abs(ShadowSplit(0, 4, 10, 50, 0.5) - 10) < 1e-4, "the first split is the near distance")
    testing.expect(t, abs(ShadowSplit(4, 4, 10, 50, 0.5) - 50) < 1e-3, "the last split is the far distance")
    testing.expect(t, abs(ShadowSplit(2, 4, 10, 50, 0) - 30) < 1e-4, "lambda 0 splits uniformly")
    view: ShadowView = test_view({3, 6, 12}, 0.4, 16.0 / 9.0)
    for settings in ([2]ShadowSettings{{cascades = 1, size = 2048, near = 0.1, far = 30}, {cascades = 4, size = 2048, near = 10, far = 50}}) {
        fits, count := ShadowFitCascades(view, TEST_SUN, settings)
        testing.expect_value(t, count, settings.cascades)
        for c in 0 ..< count {
            f: ShadowFit = fits[c]
            if c > 0 { testing.expect(t, f.far > fits[c - 1].far && f.near == fits[c - 1].far, "slices follow each other") }
            for i in 0 ..= 4 {
                for sx in ([3]f32{-1, 0, 1}) {
                    for sy in ([3]f32{-1, 0, 1}) {
                        d: f32 = f.near + (f.far - f.near) * f32(i) / 4
                        h: f32 = d * view.tan_half_fov
                        p: Vec3 = view.eye + view.look * d + view.right * (sx * h * view.aspect) + view.up * (sy * h)
                        l: Vec3 = ShadowProject(f, p)
                        if abs(l.x) > 1.0001 || abs(l.y) > 1.0001 || l.z < 0 || l.z > 1 {
                            testing.expectf(t, false, "%d cascades, cascade %d: %v of the view at %v lands at %v", count, c, p, d, l)
                        }
                    }
                }
            }
        }
    }
    fits, _ := ShadowFitCascades(view, TEST_SUN, {cascades = 4, size = 2048, near = 10, far = 50})
    p: Vec3 = view.eye + view.look * 12
    testing.expect(t, ShadowProject(fits[0], p + TEST_SUN).z < ShadowProject(fits[0], p).z, "nearer the sun is a smaller depth")
    testing.expect(t, abs(fits[0].texel_world - 2 * fits[0].radius / 2048) < 1e-6, "a texel of the map in world units")
    _, none := ShadowFitCascades(view, TEST_SUN, {})
    testing.expect_value(t, none, 0)
}

// The texel snap: turning the camera about its eye moves a cascade by whole texels only, so a still shadow edge does not crawl
@(test)
test_cascades_move_by_whole_texels :: proc(t: ^testing.T) {
    settings: ShadowSettings = {cascades = 4, size = 2048, near = 10, far = 50}
    p: Vec3 = {1.3, 0.2, -4.1}
    a, _ := ShadowFitCascades(test_view({0, 4, 8}, 0, 16.0 / 9.0), TEST_SUN, settings)
    b, _ := ShadowFitCascades(test_view({0, 4, 8}, 0.05, 16.0 / 9.0), TEST_SUN, settings)
    for c in 0 ..< 4 {
        la: Vec3 = ShadowProject(a[c], p)
        lb: Vec3 = ShadowProject(b[c], p)
        for k in 0 ..< 2 {
            moved: f32 = (la[k] - lb[k]) * f32(settings.size) / 2
            if abs(moved - math.round(moved)) > 0.02 {
                testing.expectf(t, false, "cascade %d axis %d moved by %v texels", c, k, moved)
            }
        }
    }
}

// Quadrants left to right, bottom to top, the whole map for one
@(test)
test_quadrants :: proc(t: ^testing.T) {
    offset, scale := ShadowQuadrant(3, 4)
    testing.expect_value(t, offset, [2]f32{0.5, 0.5})
    testing.expect_value(t, scale, 0.5)
    offset, scale = ShadowQuadrant(1, 4)
    testing.expect_value(t, offset, [2]f32{0.5, -0.5})
    offset, scale = ShadowQuadrant(0, 1)
    testing.expect_value(t, offset, [2]f32{0, 0})
    testing.expect_value(t, scale, 1)
}
