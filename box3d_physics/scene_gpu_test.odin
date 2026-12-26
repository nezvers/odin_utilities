#+build !js
package box3d_odin

// A test file of its own: box3d_odin builds for the web, where core:testing does not compile

import "core:fmt"
import "core:math"
import "core:testing"
import "core:time"
import b3 "box3d"

// The GPU scene: solid draws go to it instead of the software list while it is on, opaque and transparent apart, the transparent far to near,
// colours in linear light, the ground material on what SetGroundShape marked
@(test)
test_gpu_scene_records_solid_shapes_apart_from_the_software_list :: proc(t: ^testing.T) {
    GpuSceneEnable(true)
    defer GpuSceneEnable(false)
    draw_list.tri_count = 0

    eye: Vec3 = {0, 0, 10}
    DrawSolidSphere({p = {0, 0, 0}, q = b3.Quat(1)}, {radius = 1}, {1, 1, 1, 1})
    DrawSolidSphere({p = {0, 0, -5}, q = b3.Quat(1)}, {radius = 1}, {0.5, 0.5, 0.5, 0.5})
    DrawSolidSphere({p = {0, 0, -20}, q = b3.Quat(1)}, {radius = 1}, {0.5, 0.5, 0.5, 0.5})
    DrawSolidSphere({p = {0, 0, 5}, q = b3.Quat(1)}, {radius = 1}, {0.5, 0.5, 0.5, 0.5})
    DrawTriangleSolid({0, 0, 0}, {1, 0, 0}, {0, 0, 1}, {1, 1, 1, 1})
    GpuSceneFinish(eye)

    testing.expect_value(t, draw_list.tri_count, 0)
    testing.expect_value(t, GpuSceneCount(), 5)
    opaque, clear := GpuSceneInstances(.SPHERE)
    testing.expect_value(t, len(opaque), 1)
    testing.expect_value(t, len(clear), 3)
    // far to near: z = -20, -5, 5 from an eye at z = 10
    testing.expect_value(t, clear[0].row2.w, -20)
    testing.expect_value(t, clear[1].row2.w, -5)
    testing.expect_value(t, clear[2].row2.w, 5)
    testing.expect(t, abs(clear[0].color.r - SrgbToLinear(0.5)) < 1e-6, "colours are linear")
    testing.expect_value(t, opaque[0].params.x, 1)

    triangles, _ := GpuSceneInstances(.TRIANGLE)
    testing.expect_value(t, len(triangles), 1)
    // the face normal of a, b, c (CCW seen from above is +y)
    testing.expect(t, abs(abs(triangles[0].params.y) - 1) < 1e-6, "the triangle carries its face normal")
    testing.expect_value(t, triangles[0].material.z, 0)

    gpu_material.ground = true
    DrawTriangleSolid({0, 0, 0}, {1, 0, 0}, {0, 0, 1}, {1, 1, 1, 1})
    gpu_material = {}
    triangles, _ = GpuSceneInstances(.TRIANGLE)
    testing.expect_value(t, triangles[1].material.z, 1)
    testing.expect_value(t, triangles[1].material.w, GPU_GRID_CELL)

    GpuSceneClear()
    testing.expect_value(t, GpuSceneCount(), 0)
}

@(private = "file")
constantSky :: proc(dir: Vec3, data: rawptr) -> Vec3 {
    return {0.5, 1, 2}
}

@(private = "file")
test_ibl_pixels: [GPU_IBL_WIDTH * GPU_IBL_HEIGHT][4]f32
@(private = "file")
test_bake_pixels: [GPU_IBL_WIDTH * GPU_IBL_HEIGHT][4]f32  // the tests run side by side: one buffer each

// Under a sky of one radiance L everywhere: the irradiance is pi * L in every direction, every prefiltered level is L, and the BRDF table
// is a split sum (A + B at most 1 away from grazing angles, where the reference integration itself goes over 1; a smooth surface seen head
// on keeps all of F0)
@(test)
test_ibl_of_a_constant_sky :: proc(t: ^testing.T) {
    gpuIblBakeWith(test_ibl_pixels[:], constantSky, nil)
    sh: [9]Vec3
    for i in 0 ..< 9 { sh[i] = test_ibl_pixels[GPU_IBL_SH_ROW * GPU_IBL_WIDTH + i].xyz }
    for n in ([?]Vec3{{0, 1, 0}, {1, 0, 0}, {0, 0, -1}, Vec3Normalize({1, -2, 3})}) {
        e: Vec3 = GpuShIrradiance(sh, n)
        testing.expectf(t, abs(e.z - 2 * math.PI) < 0.02 * 2 * math.PI && abs(e.x - 0.5 * math.PI) < 0.02 * 0.5 * math.PI, "irradiance %v toward %v is pi * L", e, n)
    }
    for level in 0 ..< GPU_IBL_LEVELS {
        for dir in ([?]Vec3{{0, 1, 0}, Vec3Normalize({-1, 0.2, 0.5}), {0, 0, -1}}) {
            c: Vec3 = GpuIblLevelSample(test_ibl_pixels[:], level, dir)
            testing.expectf(t, abs(c.y - 1) < 1e-3, "level %d toward %v is %v", level, dir, c)
        }
    }
    for y in 0 ..< GPU_IBL_LUT_SIZE {
        for x in GPU_IBL_LUT_SIZE / 4 ..< GPU_IBL_LUT_SIZE {
            ab: [4]f32 = test_ibl_pixels[(GPU_IBL_LUT_ROW + y) * GPU_IBL_WIDTH + x]
            testing.expectf(t, ab.x >= 0 && ab.y >= 0 && ab.x + ab.y <= 1.01, "table (%d, %d) = %v", x, y, ab.xy)
        }
    }
    head_on: [2]f32 = GpuBrdfIntegrate(1, 0.05)
    testing.expectf(t, head_on.x > 0.95 && head_on.y < 0.05, "a smooth surface head on: %v", head_on)
}

@(test)
test_octahedral_map_round_trip :: proc(t: ^testing.T) {
    for d in ([?]Vec3{{0, 1, 0}, {0, -1, 0}, {1, 0, 0}, {0, 0, 1}, {0, 0, -1}, Vec3Normalize({1, 2, -3}), Vec3Normalize({-0.3, -0.2, -0.9})}) {
        back: Vec3 = OctaDecode(OctaEncode(d))
        testing.expectf(t, Vec3Dot(back, d) > 0.99999, "%v came back as %v", d, back)
    }
}

// The sky of the official defaults: a blue zenith brighter in blue than red, brighter toward the sun, black when the sun is below the
// horizon; the bake is timed (a drawer bakes when it starts)
@(test)
test_preetham_sky_and_bake :: proc(t: ^testing.T) {
    sun: Vec3 = Vec3Normalize(GPU_SUN_DIRECTION)
    zenith: Vec3 = PreethamSkyScaled({0, 1, 0}, sun, GPU_TURBIDITY, 1)
    testing.expectf(t, zenith.z > zenith.x && zenith.z > 0, "the zenith is blue: %v", zenith)
    toward: Vec3 = PreethamSkyScaled(Vec3Normalize(sun + {0, 0.1, 0}), sun, GPU_TURBIDITY, 1)
    away: Vec3 = PreethamSkyScaled(Vec3Normalize({-sun.x, 0.3, -sun.z}), sun, GPU_TURBIDITY, 1)
    testing.expectf(t, toward.y > away.y, "brighter toward the sun: %v against %v", toward, away)
    testing.expect_value(t, GpuSkyFade({1, -0.1, 0}), 0)
    testing.expect_value(t, GpuSkyFade(sun), 1)

    start: time.Tick = time.tick_now()
    GpuIblBake(test_bake_pixels[:], sun, GPU_TURBIDITY)
    fmt.printfln("IBL bake: %.1f ms", time.duration_milliseconds(time.tick_since(start)))
    up: Vec3 = GpuIblLevelSample(test_bake_pixels[:], 0, {0, 1, 0})
    testing.expect(t, abs(up.z - zenith.z) < 0.05 * zenith.z, "level 0 holds the sky")
}

// A frame of a camera at `eye` turned by `yaw` about the vertical, looking 20 degrees down; no bake (GpuFrameOf would bake the sky)
@(private="file")
test_shadow_frame :: proc(eye: Vec3, yaw: f32) -> (frame: GpuFrame) {
    pitch: f32 = -20 * math.RAD_PER_DEG
    frame.eye = eye
    frame.look = {math.sin(yaw) * math.cos(pitch), math.sin(pitch), -math.cos(yaw) * math.cos(pitch)}
    frame.right = Vec3Normalize(Vec3Cross(frame.look, {0, 1, 0}))
    frame.up = Vec3Cross(frame.right, frame.look)
    frame.tan_half_fov = math.tan(f32(30 * math.RAD_PER_DEG))
    frame.near = 0.1
    frame.sun_dir = Vec3Normalize({0.5, 0.8, 0.4})
    return
}

// The modes: SIMPLE one map over the near part of the view, CASCADED four from the official split distances, OFF none
@(test)
test_shadow_modes :: proc(t: ^testing.T) {
    frame: GpuFrame = test_shadow_frame({3, 6, 12}, 0.4)
    simple: GpuShadow = GpuShadowFit(frame, 1.5, .SIMPLE)
    testing.expect_value(t, simple.count, 1)
    testing.expect_value(t, simple.map_size, GPU_SHADOW_SIMPLE_SIZE)
    testing.expect_value(t, simple.fits[0].far, GPU_SHADOW_SIMPLE_FAR)
    cascaded: GpuShadow = GpuShadowFit(frame, 1.5, .CASCADED)
    testing.expect_value(t, cascaded.count, GPU_SHADOW_CASCADES)
    testing.expect_value(t, cascaded.map_size, 2 * GPU_SHADOW_CASCADE_SIZE)
    testing.expect(t, abs(cascaded.fits[0].near - GPU_SHADOW_SPLIT_NEAR) < 1e-4 && abs(cascaded.fits[3].far - GPU_SHADOW_SPLIT_FAR) < 1e-3, "the official split distances")
    off: GpuShadow = GpuShadowFit(frame, 1.5, .OFF)
    testing.expect_value(t, off.count, 0)
}

// The shadow row of the atlas: its own row after the BRDF table, the mode, count and sizes where the shaders read them
@(test)
test_shadow_row_layout :: proc(t: ^testing.T) {
    testing.expect_value(t, GPU_SHADOW_ROW, GPU_IBL_LUT_ROW + GPU_IBL_LUT_SIZE)
    testing.expect(t, GPU_SHADOW_TEXELS <= GPU_IBL_WIDTH)
    frame: GpuFrame = test_shadow_frame({0, 4, 8}, 0)
    s: GpuShadow = GpuShadowFit(frame, 1.5, .CASCADED)
    texels: [GPU_SHADOW_TEXELS][4]f32 = GpuShadowTexels(s, frame)
    testing.expect_value(t, texels[15], [4]f32{f32(GpuShadowMode.CASCADED), 4, GPU_SHADOW_CASCADE_SIZE, 2 * GPU_SHADOW_CASCADE_SIZE})
    testing.expect_value(t, texels[5], s.fits[1].rows[2])
    testing.expect_value(t, texels[12], [4]f32{s.fits[0].far, s.fits[1].far, s.fits[2].far, s.fits[3].far})
}
