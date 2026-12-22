package render_camera

// An orbit camera: a target, yaw, pitch, distance and field of view, with the moves (orbit, zoom, pan) and the frame of the screen directions. Only math, shared by every renderer.

import "core:math"

Vec3 :: [3]f32

Camera :: struct {
    target:   Vec3,
    yaw:      f32,
    pitch:    f32,
    distance: f32,
    fov:      f32,    // vertical field of view in radians
}

CAMERA_DEFAULT :: Camera{yaw = 0.6, pitch = 0.35, distance = 3, fov = 0.8}

// A camera that sees the whole box of a mesh
CameraFrame :: proc(camera: ^Camera, lo: Vec3, hi: Vec3) {
    camera.target = (lo + hi) * 0.5
    extent: Vec3 = hi - lo
    radius: f32 = 0.5 * math.sqrt(extent.x * extent.x + extent.y * extent.y + extent.z * extent.z)
    camera.distance = max(radius, 1e-4) / math.sin(camera.fov * 0.5) * 1.05
}

CameraOrbit :: proc(camera: ^Camera, delta_yaw: f32, delta_pitch: f32) {
    camera.yaw += delta_yaw
    camera.pitch = clamp(camera.pitch + delta_pitch, -1.5, 1.5)
}

CameraZoom :: proc(camera: ^Camera, factor: f32) {
    camera.distance = max(camera.distance * factor, 1e-4)
}

// Moves the target across the view plane by a fraction of the view height (right and up are the screen directions)
CameraPan :: proc(camera: ^Camera, right: f32, up: f32) {
    basis := CameraBasis(camera^)
    scale: f32 = 2 * camera.distance * math.tan(camera.fov * 0.5)
    camera.target += (basis.right * -right + basis.up * up) * scale
}

CameraEye :: proc(camera: Camera) -> Vec3 {
    return camera.target + Vec3{
        camera.distance * math.cos(camera.pitch) * math.sin(camera.yaw),
        camera.distance * math.sin(camera.pitch),
        camera.distance * math.cos(camera.pitch) * math.cos(camera.yaw),
    }
}

// The screen directions of a camera
Basis :: struct {
    eye, forward, right, up: Vec3,
}

CameraBasis :: proc(camera: Camera) -> Basis {
    eye: Vec3 = CameraEye(camera)
    forward: Vec3 = normalize(camera.target - eye)
    right: Vec3 = normalize(cross(forward, {0, 1, 0}))
    return {eye = eye, forward = forward, right = right, up = cross(right, forward)}
}

@(private)
dot :: proc(a, b: Vec3) -> f32 { return a.x * b.x + a.y * b.y + a.z * b.z }

@(private)
cross :: proc(a, b: Vec3) -> Vec3 { return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x} }

@(private)
normalize :: proc(v: Vec3) -> Vec3 {
    length: f32 = math.sqrt(dot(v, v))
    return v / length if length > 1e-20 else {0, 1, 0}
}
