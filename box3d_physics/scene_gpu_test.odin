#+build !js
package box3d_odin

// A test file of its own: box3d_odin builds for the web, where core:testing does not compile

import "core:testing"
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
