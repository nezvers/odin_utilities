#+build !js
package meshopt_preview

import "core:testing"
import mo ".."

@(test)
RenderQuadTest :: proc(t: ^testing.T) {
    vertices: [4]mo.Vertex = {
        {position = {-1, -1, 0}, normal = {0, 0, 1}},
        {position = {1, -1, 0}, normal = {0, 0, 1}},
        {position = {1, 1, 0}, normal = {0, 0, 1}},
        {position = {-1, 1, 0}, normal = {0, 0, 1}},
    }
    indices: [6]u32 = {0, 1, 2, 0, 2, 3}
    pixels: [64 * 64 * 4]u8
    depth: [64 * 64]f32
    target: Target = {width = 64, height = 64, pixels = pixels[:], depth = depth[:]}
    camera: Camera = CAMERA_DEFAULT
    camera.yaw, camera.pitch = 0, 0
    lo, hi := mo.MeshBounds(vertices[:])
    CameraFrame(&camera, lo, hi)
    scratch: [4]Projected
    Render(&target, camera, {smooth = true}, vertices[:], indices[:], scratch[:])
    // the centre is the quad (not the background), the corner is the background
    centre: int = (32 * 64 + 32) * 4
    testing.expect(t, pixels[centre] != BACKGROUND.r || pixels[centre + 1] != BACKGROUND.g, "the quad covers the centre")
    testing.expect_value(t, [4]u8{pixels[0], pixels[1], pixels[2], pixels[3]}, BACKGROUND)
    testing.expect(t, depth[32 * 64 + 32] > 0 && depth[32 * 64 + 32] < max(f32))

    // a camera that looks from behind shows the same quad lit from the other side (two sided)
    camera.yaw = 3.14159
    Render(&target, camera, {smooth = false, wireframe = true}, vertices[:], indices[:], scratch[:])
    testing.expect(t, pixels[centre] != BACKGROUND.r || pixels[centre + 1] != BACKGROUND.g, "visible from behind")
}

@(test)
CameraTest :: proc(t: ^testing.T) {
    camera: Camera = CAMERA_DEFAULT
    CameraFrame(&camera, {-1, -1, -1}, {1, 1, 1})
    testing.expect(t, camera.distance > 1.7)
    before: Vec3 = camera.target
    CameraPan(&camera, 0.1, 0)
    testing.expect(t, camera.target != before)
    CameraOrbit(&camera, 0, 10)
    testing.expect(t, camera.pitch <= 1.5)
}
