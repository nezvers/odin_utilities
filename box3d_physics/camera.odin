package box3d_odin

// The orbit camera of the Box3D samples (box3d/samples/host/camera.cpp) without the fly mode and the render transform: y is up, the eye sits at
// `pivot + radius * forward` and looks at the pivot. The samples place it with `CameraSetView(yaw degrees, pitch degrees, radius, pivot)`.
// Software projection (draw.odin) uses `CameraProject`, so no framework matrix is needed.

import "core:math"

Vec2 :: [2]f32
Vec3 :: [3]f32
Rect :: struct {
    x, y, w, h: f32,
}

CAMERA_MIN_DISTANCE :: 0.1
CAMERA_MAX_DISTANCE :: 2000.0
CAMERA_PITCH_LIMIT :: math.PI * 0.5 - 0.01

Camera :: struct {
    pivot: Vec3,
    yaw: f32,               // radians, around y
    pitch: f32,             // radians
    radius: f32,            // distance from the pivot
    fov: f32,               // vertical, radians
    near: f32,
    far: f32,
    size: Vec2,             // the screen in pixels
    // derived by CameraUpdate
    eye: Vec3,
    right: Vec3,
    up: Vec3,
    forward: Vec3,          // from the pivot to the eye: the camera looks along minus forward
    focal: f32,             // pixels per unit of x / z at depth 1
}

CameraInit :: proc(camera: ^Camera, size: Vec2) {
    camera^ = {
        yaw = 35 * math.RAD_PER_DEG,
        pitch = 25 * math.RAD_PER_DEG,
        radius = 25,
        fov = 60 * math.RAD_PER_DEG,
        near = 0.1,
        far = 2000,
        size = size,
    }
    CameraUpdate(camera)
}

// The samples' signature: angles in degrees
CameraSetView :: proc(camera: ^Camera, yaw_degrees, pitch_degrees, radius: f32, pivot: Vec3) {
    camera.pivot = pivot
    CameraSetOrbit(camera, yaw_degrees * math.RAD_PER_DEG, pitch_degrees * math.RAD_PER_DEG, radius)
}

CameraSetOrbit :: proc(camera: ^Camera, yaw, pitch, radius: f32) {
    camera.yaw = yaw
    camera.pitch = clamp(pitch, -CAMERA_PITCH_LIMIT, CAMERA_PITCH_LIMIT)
    camera.radius = clamp(radius, CAMERA_MIN_DISTANCE, CAMERA_MAX_DISTANCE)
    CameraUpdate(camera)
}

// Recompute the basis and the eye after the pivot, the angles or the screen changed
CameraUpdate :: proc(camera: ^Camera) {
    cp: f32 = math.cos(camera.pitch)
    forward: Vec3 = {math.sin(camera.yaw) * cp, math.sin(camera.pitch), math.cos(camera.yaw) * cp}
    world_up: Vec3 = {0, 1, 0}
    up: Vec3 = Vec3Normalize(world_up - forward * Vec3Dot(world_up, forward))
    camera.forward = forward
    camera.up = up
    camera.right = Vec3Normalize(Vec3Cross(up, forward))
    camera.eye = camera.pivot + forward * camera.radius
    camera.focal = camera.size.y * 0.5 / math.tan(camera.fov * 0.5)
}

// Orbit: pixels of mouse motion to angles
CameraOrbit :: proc(camera: ^Camera, delta: Vec2) {
    CameraSetOrbit(camera, camera.yaw - delta.x * 0.005, camera.pitch + delta.y * 0.005, camera.radius)
}

// Pan the pivot in the plane of the screen
CameraPan :: proc(camera: ^Camera, delta: Vec2) {
    scale: f32 = camera.radius / camera.focal
    camera.pivot += camera.right * (-delta.x * scale) + camera.up * (delta.y * scale)
    CameraUpdate(camera)
}

// A wheel notch scales the distance
CameraZoom :: proc(camera: ^Camera, wheel: f32) {
    CameraSetOrbit(camera, camera.yaw, camera.pitch, camera.radius * math.pow(0.9, wheel))
}

// Point of the world to the camera frame: x right, y up, z towards the eye (the camera looks along minus z)
CameraToView :: proc "contextless" (camera: ^Camera, point: Vec3) -> Vec3 {
    d: Vec3 = point - camera.eye
    return {Vec3Dot(d, camera.right), Vec3Dot(d, camera.up), Vec3Dot(d, camera.forward)}
}

// Camera frame to the screen (pixels, y down). `depth` is the distance in front of the eye, positive when visible.
CameraViewToScreen :: proc "contextless" (camera: ^Camera, view: Vec3) -> (screen: Vec2, depth: f32) {
    depth = -view.z
    inverse: f32 = camera.focal / max(depth, 1e-4)
    return {camera.size.x * 0.5 + view.x * inverse, camera.size.y * 0.5 - view.y * inverse}, depth
}

CameraProject :: proc "contextless" (camera: ^Camera, point: Vec3) -> (screen: Vec2, depth: f32) {
    return CameraViewToScreen(camera, CameraToView(camera, point))
}

// Ray from a screen pixel through the world: origin on the eye, unit direction
CameraPickRay :: proc(camera: ^Camera, pixel: Vec2) -> (origin: Vec3, direction: Vec3) {
    x: f32 = (pixel.x - camera.size.x * 0.5) / camera.focal
    y: f32 = (camera.size.y * 0.5 - pixel.y) / camera.focal
    direction = Vec3Normalize(camera.right * x + camera.up * y - camera.forward)
    return camera.eye, direction
}

Vec3Dot :: proc "contextless" (a, b: Vec3) -> f32 {
    return a.x * b.x + a.y * b.y + a.z * b.z
}

Vec3Cross :: proc "contextless" (a, b: Vec3) -> Vec3 {
    return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}
}

Vec3Length :: proc "contextless" (a: Vec3) -> f32 {
    return math.sqrt(Vec3Dot(a, a))
}

Vec3Normalize :: proc "contextless" (a: Vec3) -> Vec3 {
    length: f32 = Vec3Length(a)
    if length < 1e-12 { return {} }
    return a / length
}
