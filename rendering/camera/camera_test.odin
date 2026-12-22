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

@(test)
ProjectPickTest :: proc(t: ^testing.T) {
    camera: Camera = {target = {1, 2, 3}, yaw = 0.7, pitch = 0.3, distance = 10, fov = 1.0}
    basis: Basis = CameraBasis(camera)
    size: [2]f32 = {800, 600}
    // the target is the middle of the screen, a distance away
    screen, depth := CameraProject(camera, basis, size, camera.target)
    testing.expect(t, abs(screen.x - 400) < 1e-2 && abs(screen.y - 300) < 1e-2)
    testing.expect(t, abs(depth - 10) < 1e-3)
    // a ray through a pixel hits the pixel again when a point on it is projected
    origin, direction := CameraPickRay(camera, basis, size, {123, 456})
    on_ray: Vec3 = origin + direction * 7
    back, back_depth := CameraProject(camera, basis, size, on_ray)
    testing.expect(t, abs(back.x - 123) < 1e-2 && abs(back.y - 456) < 1e-2)
    testing.expect(t, back_depth > 0)
    // above the target is up the screen (smaller y)
    up, _ := CameraProject(camera, basis, size, camera.target + basis.up)
    testing.expect(t, up.y < 300)
}
