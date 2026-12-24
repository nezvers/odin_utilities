package demo_common

import "core:math"
import rcam "../../rendering/camera"
import rmesh "../../rendering/mesh"
import rsamples "../../rendering/samples"
import rsoft "../../rendering/software"
import splats ".."

// The objects of the scene from a real mesh renderer (`rendering/software`) instead of the analytic spheres of `splats.ObjectsRender`: a tilted torus above a floor of
// triangles. The renderer's depth buffer is already the distance along the view direction, which is what `splats.SceneDepth` wants, so only the background pixels
// (it leaves `max(f32)`) are turned into the demo's background and `DEPTH_FAR`.

MESH_TORUS_SCALE :: 1.15
MESH_FLOOR_HALF :: 10      // in cells of one unit: a grid, not one quad, so the near plane cuts it triangle by triangle

MeshObjects :: struct {
    vertices: []rmesh.Vertex,
    indices:  []u32,
    parts:    []rmesh.Part,
    scratch:  []rsoft.Projected,
    big_color: []u8,           // the picture at twice the size, before it is averaged down
    big_depth: []f32,
}

mesh_objects: MeshObjects

// Built on the first use and freed by `meshObjectsFree`: the vertices live on the heap for the life of the demo
meshObjectsMake :: proc() {
    if mesh_objects.vertices != nil { return }
    ring_vertices, ring_indices := rsamples.TorusMake(48, 24, context.allocator)
    defer delete(ring_vertices)
    defer delete(ring_indices)
    cells: int = 2 * MESH_FLOOR_HALF
    floor_count: int = (cells + 1) * (cells + 1)
    vertices := make([]rmesh.Vertex, len(ring_vertices) + floor_count)
    indices: [dynamic]u32
    reserve(&indices, len(ring_indices) + cells * cells * 6)
    // the ring turned about x so that it leans, lifted above the floor
    tilt: f32 = 0.6
    sin_t, cos_t := math.sin(tilt), math.cos(tilt)
    for v, i in ring_vertices {
        p: [3]f32 = v.position * MESH_TORUS_SCALE
        n: [3]f32 = v.normal
        vertices[i] = {
            position = {p.x, p.y * cos_t - p.z * sin_t + 1.5, p.y * sin_t + p.z * cos_t},
            normal = {n.x, n.y * cos_t - n.z * sin_t, n.y * sin_t + n.z * cos_t},
            uv = v.uv,
        }
    }
    for index in ring_indices { append(&indices, index) }
    ring_end: int = len(indices)
    base: int = len(ring_vertices)
    for z in 0 ..= cells {
        for x in 0 ..= cells {
            vertices[base + z * (cells + 1) + x] = {position = {f32(x - MESH_FLOOR_HALF), 0, f32(z - MESH_FLOOR_HALF)}, normal = {0, 1, 0}}
        }
    }
    for z in 0 ..< cells {
        for x in 0 ..< cells {
            a: u32 = u32(base + z * (cells + 1) + x)
            b: u32 = a + 1
            c: u32 = a + u32(cells + 1)
            d: u32 = c + 1
            // seen from above (+y) the order a, c, b is counter clockwise
            append(&indices, a, c, b, b, c, d)
        }
    }
    parts := make([]rmesh.Part, 2)
    parts[0] = {index_offset = 0, index_count = ring_end, color = {0.9, 0.35, 0.2, 1}}
    parts[1] = {index_offset = ring_end, index_count = len(indices) - ring_end, color = {0.35, 0.37, 0.4, 1}}
    mesh_objects = {vertices = vertices, indices = indices[:], parts = parts, scratch = make([]rsoft.Projected, len(vertices))}
}

meshObjectsFree :: proc() {
    delete(mesh_objects.vertices)
    delete(mesh_objects.indices)
    delete(mesh_objects.parts)
    delete(mesh_objects.scratch)
    delete(mesh_objects.big_color)
    delete(mesh_objects.big_depth)
    mesh_objects = {}
}

// The camera of the demo (`target`, azimuth and elevation of its orbit, `distance`, the vertical field of view in degrees) as the renderer's orbit camera
meshObjectsCamera :: proc(target: [3]f32, azimuth_angle, elevation_angle, camera_distance, fov_degrees: f32) -> rcam.Camera {
    return {target = target, yaw = 0.5 * math.PI - azimuth_angle, pitch = elevation_angle, distance = camera_distance, fov = fov_degrees * math.PI / 180}
}

// Draws the mesh into `color` (RGBA, width * height) and `depth` (width * height) the way `splats.ObjectsRender` fills them. The mesh is drawn at twice the size and
// every pixel averages its 2 x 2 samples, so the edges of the objects are soft; the depth of an edge pixel is the nearest of its covered samples (the fade follows
// the object that is there), the background samples count as the background colour in the average.
meshObjectsRender :: proc(camera: rcam.Camera, width, height: int, background: [3]u8, color: []u8, depth: []f32) {
    assert(len(color) >= width * height * 4 && len(depth) >= width * height)
    meshObjectsMake()
    big_w, big_h: int = width * 2, height * 2
    if len(mesh_objects.big_color) < big_w * big_h * 4 {
        delete(mesh_objects.big_color)
        delete(mesh_objects.big_depth)
        mesh_objects.big_color = make([]u8, big_w * big_h * 4)
        mesh_objects.big_depth = make([]f32, big_w * big_h)
    }
    target: rsoft.Target = {width = big_w, height = big_h, pixels = mesh_objects.big_color[:big_w * big_h * 4], depth = mesh_objects.big_depth[:big_w * big_h]}
    rsoft.RenderParts(&target, camera, {color_mode = .Shaded, smooth = true}, mesh_objects.vertices, mesh_objects.indices, mesh_objects.parts, mesh_objects.scratch)
    meshObjectsClean(target.pixels, target.depth, background)
    for y in 0 ..< height {
        for x in 0 ..< width {
            sum: [3]int
            nearest: f32 = splats.DEPTH_FAR
            for dy in 0 ..< 2 {
                for dx in 0 ..< 2 {
                    at: int = (y * 2 + dy) * big_w + x * 2 + dx
                    sum += {int(target.pixels[at * 4]), int(target.pixels[at * 4 + 1]), int(target.pixels[at * 4 + 2])}
                    nearest = min(nearest, target.depth[at])
                }
            }
            out: int = y * width + x
            color[out * 4], color[out * 4 + 1], color[out * 4 + 2], color[out * 4 + 3] = u8((sum.x + 2) / 4), u8((sum.y + 2) / 4), u8((sum.z + 2) / 4), 255
            depth[out] = nearest
        }
    }
}

// What the renderer did not cover becomes the demo's background at the far depth, so a splat is never faded by empty pixels
meshObjectsClean :: proc(color: []u8, depth: []f32, background: [3]u8) {
    for i in 0 ..< len(depth) {
        if depth[i] >= max(f32) {
            depth[i] = splats.DEPTH_FAR
            color[i * 4], color[i * 4 + 1], color[i * 4 + 2], color[i * 4 + 3] = background.r, background.g, background.b, 255
        }
    }
}
