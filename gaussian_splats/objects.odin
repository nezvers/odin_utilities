package splats

// Opaque objects in front of or among the splats, and how a splat fades where it meets one (null3D `softness`: `alpha *= smoothstep(0, softness,
// scene_depth - splat_depth)`). A splat that is behind an object fades to nothing, one that is `softness` or more in front keeps its alpha, and one that
// pokes through the surface gets a soft edge instead of a cut. The draws take the depth of the objects as a buffer (`SceneDepth`); where it comes from is
// the caller's: a renderer that has a depth buffer gives it, and the demo renders a few spheres and a floor with `ObjectsRender` (rays in the camera
// space of the `View`, no triangles, so every framework shows the same objects and the tests can compare the pictures).
//
// Limits: a splat is faded over the chord of its ellipsoid along each pixel's ray (`Projected.depth_slope`, `depth_extent`), taken at the splat's centre and as one
// number for the whole chord (not an integral of alpha); the depth is the distance along the view direction, a nearest sample of a buffer that may be smaller than
// the picture (`ObjectsRender` can average several rays a pixel for soft edges), and `ObjectsRender` makes spheres and one floor only.

import "core:math"

// "Nothing here" in a depth buffer: far behind every splat, still finite for a shader
DEPTH_FAR :: 1e9

Sphere :: struct {
    centre: [3]f32,
    radius: f32,
    color:  [3]u8,
}

// The objects of a scene: spheres and, when `floor`, the plane y = `floor_y` (a checker, lit from above)
Objects :: struct {
    spheres: []Sphere,
    floor:   bool,
    floor_y: f32,
}

// The depth of the objects as the splat draws read it: `depth` holds width * height distances along the view direction (`DEPTH_FAR` where nothing is),
// row 0 on top like the pixels. `softness` is in the units of the scene; 0 switches the fade off.
SceneDepth :: struct {
    depth:         []f32,
    width, height: int,
    softness:      f32,
}

// The fade of a splat whose centre is `splat_depth` away and that reaches `splat_extent` either side of it along the view (`Projected.depth_extent`), where the objects
// are `scene_depth` away. null3D fades by the centre alone; a splat that is deep along the view (a floor seen at a grazing angle) would then be whole or gone at one
// pixel, so the soft edge starts at the splat's near face and is as long as the splat is thick plus the softness: gone when the object is at its near face, whole when
// the object is behind its far face by the softness. A splat of no thickness fades as before.
SceneFade :: proc(scene_depth, splat_depth, splat_extent, softness: f32) -> f32 {
    t: f32 = math.clamp((scene_depth - (splat_depth - splat_extent)) / (softness + 2 * splat_extent), 0, 1)
    return t * t * (3 - 2 * t)
}

// The depth under pixel (x, y) of a picture of `picture_w` x `picture_h` pixels (nearest sample of the buffer)
SceneDepthAt :: proc(scene: SceneDepth, x, y, picture_w, picture_h: int) -> f32 {
    sx: int = min(x * scene.width / picture_w, scene.width - 1)
    sy: int = min(y * scene.height / picture_h, scene.height - 1)
    return scene.depth[sy * scene.width + sx]
}

LIGHT :: [3]f32{-0.4, 0.8, 0.45}

// Renders the objects seen through `view` into `color` (RGBA8, `background` where nothing is hit) and `depth`, both `width` x `height` (the picture of
// the view scaled to that size). The ray of a pixel has z = 1 in camera space, so the parameter of a hit is its depth along the view direction.
// `samples` rays an axis per pixel (1 = one ray at the centre) are averaged for soft edges; the depth of a pixel is the nearest of its rays, so the fade follows
// the object that is there.
ObjectsRender :: proc(view: View, objects: Objects, width, height: int, background: [3]u8, color: []u8, depth: []f32, samples: int = 1) {
    assert(len(color) >= width * height * 4 && len(depth) >= width * height && samples >= 1)
    light: [3]f32 = LIGHT / math.sqrt(dot3(LIGHT, LIGHT))
    r: matrix[3, 3]f32 = view.rotation // rows: right, up, forward
    right: [3]f32 = {r[0, 0], r[0, 1], r[0, 2]}
    up: [3]f32 = {r[1, 0], r[1, 1], r[1, 2]}
    forward: [3]f32 = {r[2, 0], r[2, 1], r[2, 2]}
    for y in 0 ..< height {
        for x in 0 ..< width {
            sum: [3]f32
            nearest: f32 = DEPTH_FAR
            for sy in 0 ..< samples {
                for sx in 0 ..< samples {
                    py: f32 = (f32(y) + (f32(sy) + 0.5) / f32(samples)) * view.size.y / f32(height)
                    px: f32 = (f32(x) + (f32(sx) + 0.5) / f32(samples)) * view.size.x / f32(width)
                    ray: [3]f32 = right * ((px - view.centre.x) / view.focal.x) + up * ((py - view.centre.y) / view.focal.y) + forward
                    best: f32 = DEPTH_FAR
                    rgb: [3]f32 = {f32(background.r), f32(background.g), f32(background.b)}
                    for sphere in objects.spheres {
                        away: [3]f32 = view.eye - sphere.centre
                        a: f32 = dot3(ray, ray)
                        b: f32 = dot3(ray, away)
                        c: f32 = dot3(away, away) - sphere.radius * sphere.radius
                        disc: f32 = b * b - a * c
                        if disc < 0 {
                            continue
                        }
                        s: f32 = (-b - math.sqrt(disc)) / a
                        if s < view.near || s >= best {
                            continue
                        }
                        best = s
                        normal: [3]f32 = (away + ray * s) / sphere.radius
                        shade: f32 = 0.3 + 0.7 * max(dot3(normal, light), 0)
                        rgb = {f32(sphere.color.r), f32(sphere.color.g), f32(sphere.color.b)} * shade
                    }
                    if objects.floor && ray.y < -1e-6 {
                        s: f32 = (objects.floor_y - view.eye.y) / ray.y
                        if s >= view.near && s < best {
                            best = s
                            at: [3]f32 = view.eye + ray * s
                            cell: int = int(math.floor(at.x)) + int(math.floor(at.z))
                            grey: f32 = 120 if cell & 1 == 0 else 84
                            rgb = {grey, grey * 1.04, grey * 1.1} * (0.55 + 0.45 * light.y)
                        }
                    }
                    sum += rgb
                    nearest = min(nearest, best)
                }
            }
            rgb: [3]f32 = sum / f32(samples * samples)
            index: int = y * width + x
            depth[index] = nearest
            color[index * 4], color[index * 4 + 1], color[index * 4 + 2], color[index * 4 + 3] = u8(clamp(rgb.r, 0, 255) + 0.5), u8(clamp(rgb.g, 0, 255) + 0.5), u8(clamp(rgb.b, 0, 255) + 0.5), 255
        }
    }
}
