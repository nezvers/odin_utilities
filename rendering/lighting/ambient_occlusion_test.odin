#+build !js
package render_lighting

// A test file of its own: the package builds for the web, where core:testing does not compile

import "core:math"
import "core:testing"

// The constants of gfx/gtao.c ComputeUboInputs for a 60 degree view on 1280 x 720
@(test)
test_gtao_constants_follow_the_samples :: proc(t: ^testing.T) {
    u: GtaoUniforms = GtaoConstants(GTAO_DEFAULT, 60, 1280, 720)
    tan_y: f32 = math.tan(f32(30 * math.RAD_PER_DEG))
    tan_x: f32 = tan_y * 1280.0 / 720.0
    near :: proc(a, b: f32) -> bool { return abs(a - b) < 1e-5 }
    testing.expect(t, near(u[0].x, 1.0 / 1280) && near(u[0].y, 1.0 / 720))
    testing.expect(t, near(u[0].z, 2 * tan_x) && near(u[0].w, -2 * tan_y))
    testing.expect(t, near(u[1].x, -tan_x) && near(u[1].y, tan_y))
    testing.expect(t, near(u[1].z, 2 * tan_x / 1280) && near(u[1].w, -2 * tan_y / 720))
    testing.expect_value(t, u[2], [4]f32{0.5, 0.615, 1.457, 2.2})
    testing.expect_value(t, u[3].w, 3)
    testing.expect_value(t, u[4], [4]f32{3, 1.2, 1280, 720})
    // a pixel's view ray: the top left pixel centre is up and to the left of the axis
    x: f32 = (0.5 * u[0].x) * u[0].z + u[1].x
    y: f32 = (0.5 * u[0].y) * u[0].w + u[1].y
    testing.expect(t, x < 0 && y > 0)
}

@(test)
test_gtao_tiers_and_levels :: proc(t: ^testing.T) {
    slices, steps := GtaoSlices(.Medium)
    testing.expect(t, slices == 2 && steps == 2)
    slices, steps = GtaoSlices(.Ultra)
    testing.expect(t, slices == 9 && steps == 3)
    w, h := GtaoLevelSize(1280, 720, 4)
    testing.expect(t, w == 80 && h == 45)
    w, h = GtaoLevelSize(3, 2, 4)
    testing.expect(t, w == 1 && h == 1)
    settings: GtaoSettings = GTAO_DEFAULT
    settings.denoise_passes = 0
    testing.expect_value(t, GtaoDenoisePasses(settings), 1)
    settings.denoise_passes = 9
    testing.expect_value(t, GtaoDenoisePasses(settings), GTAO_MAX_DENOISE_PASSES)
}
