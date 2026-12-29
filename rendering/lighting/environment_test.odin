#+build !js
package render_lighting

// A test file of its own: the package builds for the web, where core:testing does not compile

import "core:fmt"
import "core:math"
import "core:testing"
import "core:time"

@(private = "file")
constantSky :: proc(dir: Vec3, data: rawptr) -> Vec3 {
    return {0.5, 1, 2}
}

@(private = "file")
test_ibl_pixels: [ENVIRONMENT_WIDTH * ENVIRONMENT_HEIGHT][4]f32
@(private = "file")
test_bake_pixels: [ENVIRONMENT_WIDTH * ENVIRONMENT_HEIGHT][4]f32  // the tests run side by side: one buffer each

// Under a sky of one radiance L everywhere: the irradiance is pi * L in every direction, every prefiltered level is L, and the BRDF table
// is a split sum (A + B at most 1 away from grazing angles, where the reference integration itself goes over 1; a smooth surface seen head
// on keeps all of F0)
@(test)
test_ibl_of_a_constant_sky :: proc(t: ^testing.T) {
    EnvironmentBakeWith(test_ibl_pixels[:], constantSky, nil)
    sh: [9]Vec3
    for i in 0 ..< 9 { sh[i] = test_ibl_pixels[ENVIRONMENT_SH_ROW * ENVIRONMENT_WIDTH + i].xyz }
    for n in ([?]Vec3{{0, 1, 0}, {1, 0, 0}, {0, 0, -1}, normalize({1, -2, 3})}) {
        e: Vec3 = ShIrradiance(sh, n)
        testing.expectf(t, abs(e.z - 2 * math.PI) < 0.02 * 2 * math.PI && abs(e.x - 0.5 * math.PI) < 0.02 * 0.5 * math.PI, "irradiance %v toward %v is pi * L", e, n)
    }
    for level in 0 ..< ENVIRONMENT_LEVELS {
        for dir in ([?]Vec3{{0, 1, 0}, normalize({-1, 0.2, 0.5}), {0, 0, -1}}) {
            c: Vec3 = EnvironmentLevelSample(test_ibl_pixels[:], level, dir)
            testing.expectf(t, abs(c.y - 1) < 1e-3, "level %d toward %v is %v", level, dir, c)
        }
    }
    for y in 0 ..< ENVIRONMENT_LUT_SIZE {
        for x in ENVIRONMENT_LUT_SIZE / 4 ..< ENVIRONMENT_LUT_SIZE {
            ab: [4]f32 = test_ibl_pixels[(ENVIRONMENT_LUT_ROW + y) * ENVIRONMENT_WIDTH + x]
            testing.expectf(t, ab.x >= 0 && ab.y >= 0 && ab.x + ab.y <= 1.01, "table (%d, %d) = %v", x, y, ab.xy)
        }
    }
    head_on: [2]f32 = BrdfIntegrate(1, 0.05)
    testing.expectf(t, head_on.x > 0.95 && head_on.y < 0.05, "a smooth surface head on: %v", head_on)
    // Burley against Lambert's 1: a smooth surface darkens toward a grazing view (fd90 goes to 0), a rough one brightens there (the retro
    // reflection Burley adds) and is held under 1 head on by the renormalization (1 / 1.51)
    smooth_head_on: f32 = BurleyIntegrate(1, 0.05)
    smooth_grazing: f32 = BurleyIntegrate(0.1, 0.05)
    rough_head_on: f32 = BurleyIntegrate(1, 1)
    rough_grazing: f32 = BurleyIntegrate(0.1, 1)
    testing.expectf(t, smooth_head_on > 0.9 && smooth_head_on < 1, "Burley, smooth head on: %v", smooth_head_on)
    testing.expectf(t, smooth_grazing < 0.6 * smooth_head_on, "Burley, smooth at a grazing angle: %v", smooth_grazing)
    testing.expectf(t, abs(rough_head_on - 1 / 1.51 * 1.04) < 0.05, "Burley, rough head on: %v", rough_head_on)
    testing.expectf(t, rough_grazing > 1.2 * rough_head_on, "Burley, rough at a grazing angle: %v", rough_grazing)
    for y in 0 ..< ENVIRONMENT_LUT_SIZE {
        for x in 0 ..< ENVIRONMENT_LUT_SIZE {
            d: f32 = test_ibl_pixels[(ENVIRONMENT_LUT_ROW + y) * ENVIRONMENT_WIDTH + x].z
            testing.expectf(t, d > 0.05 && d < 1.1, "Burley table (%d, %d) = %v", x, y, d)
        }
    }
}

// A constant sky of luminance L is brought to the ambient asked for
@(test)
test_ambient_scale_of_a_constant_sky :: proc(t: ^testing.T) {
    pixels: []([4]f32) = make([][4]f32, ENVIRONMENT_WIDTH * ENVIRONMENT_HEIGHT)
    defer delete(pixels)
    coef: [9]Vec3 = ShProject(constantSky, nil)
    for c, i in coef { pixels[ENVIRONMENT_SH_ROW * ENVIRONMENT_WIDTH + i] = {c.x, c.y, c.z, 0} }
    l: f32 = 0.5 * 0.2126 + 1 * 0.7152 + 2 * 0.0722
    scale: f32 = EnvironmentAmbientScale(pixels, 0.22)
    testing.expectf(t, abs(scale * l - 0.22) < 0.01, "scale %v brings luminance %v to %v", scale, l, scale * l)
}

@(test)
test_octahedral_map_round_trip :: proc(t: ^testing.T) {
    for d in ([?]Vec3{{0, 1, 0}, {0, -1, 0}, {1, 0, 0}, {0, 0, 1}, {0, 0, -1}, normalize({1, 2, -3}), normalize({-0.3, -0.2, -0.9})}) {
        back: Vec3 = OctaDecode(OctaEncode(d))
        testing.expectf(t, dot(back, d) > 0.99999, "%v came back as %v", d, back)
    }
}

// The sky of the official defaults: a blue zenith brighter in blue than red, brighter toward the sun, black when the sun is below the
// horizon; the bake is timed (a drawer bakes when it starts)
@(test)
test_preetham_sky_and_bake :: proc(t: ^testing.T) {
    sun: Vec3 = normalize(Vec3{0.5, 0.8, 0.4})
    zenith: Vec3 = PreethamSkyScaled({0, 1, 0}, sun, SKY_TURBIDITY, 1)
    testing.expectf(t, zenith.z > zenith.x && zenith.z > 0, "the zenith is blue: %v", zenith)
    toward: Vec3 = PreethamSkyScaled(normalize(sun + {0, 0.1, 0}), sun, SKY_TURBIDITY, 1)
    away: Vec3 = PreethamSkyScaled(normalize({-sun.x, 0.3, -sun.z}), sun, SKY_TURBIDITY, 1)
    testing.expectf(t, toward.y > away.y, "brighter toward the sun: %v against %v", toward, away)
    testing.expect_value(t, SkyFade({1, -0.1, 0}), 0)
    testing.expect_value(t, SkyFade(sun), 1)

    start: time.Tick = time.tick_now()
    EnvironmentBake(test_bake_pixels[:], sun, SKY_TURBIDITY)
    fmt.printfln("environment bake: %.1f ms", time.duration_milliseconds(time.tick_since(start)))
    up: Vec3 = EnvironmentLevelSample(test_bake_pixels[:], 0, {0, 1, 0})
    testing.expect(t, abs(up.z - zenith.z) < 0.05 * zenith.z, "level 0 holds the sky")
}
