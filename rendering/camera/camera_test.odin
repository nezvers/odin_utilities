#+build !js
package render_camera

import "core:testing"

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
