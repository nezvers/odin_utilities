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

@(test)
RenderPartsTest :: proc(t: ^testing.T) {
    // two triangles side by side, one red and one blue
    vertices: [6]mo.Vertex = {
        {position = {-2, -1, 0}, normal = {0, 0, 1}}, {position = {-0.2, -1, 0}, normal = {0, 0, 1}}, {position = {-0.2, 1, 0}, normal = {0, 0, 1}},
        {position = {0.2, -1, 0}, normal = {0, 0, 1}}, {position = {2, -1, 0}, normal = {0, 0, 1}}, {position = {2, 1, 0}, normal = {0, 0, 1}},
    }
    indices: [6]u32 = {0, 1, 2, 3, 4, 5}
    parts: [2]mo.Part = {{index_offset = 0, index_count = 3, color = {1, 0, 0, 1}}, {index_offset = 3, index_count = 3, color = {0, 0, 1, 1}}}
    pixels: [64 * 64 * 4]u8
    depth: [64 * 64]f32
    target: Target = {width = 64, height = 64, pixels = pixels[:], depth = depth[:]}
    camera: Camera = CAMERA_DEFAULT
    camera.yaw, camera.pitch = 0, 0
    lo, hi := mo.MeshBounds(vertices[:])
    CameraFrame(&camera, lo, hi)
    scratch: [6]Projected
    RenderParts(&target, camera, {smooth = true}, vertices[:], indices[:], parts[:], scratch[:])
    // a pixel inside each triangle: the left one is red, the right one blue
    left: int = (44 * 64 + 12) * 4
    right: int = (44 * 64 + 52) * 4
    testing.expect(t, pixels[left] > pixels[left + 2], "the first part is red")
    testing.expect(t, pixels[right + 2] > pixels[right], "the second part is blue")
}
