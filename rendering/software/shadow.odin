package render_software

// Sun shadows of the software renderer: the Hard shadow of the GPU glues done on the CPU, so their shadowed pictures have a reference to compare with.
// One depth map from the light, fitted orthographically around the bounding sphere of the mesh (1.02 times its radius, the eye two radii out), filled by
// its own rasterizer (both faces cast, Blend parts do not, alpha is ignored as everywhere here), read with one filtered compare: the four texels around the
// point compared with its depth and mixed bilinearly, which is what a GL shadow sampler with linear filtering does. The point is moved along the surface
// normal by 1.5 texels times the sine of the light angle and compared half a texel of depth in front, as the GPU glues do. The map is the caller's buffer.

import "core:math"
import rmesh "../mesh"

// The size the GPU glues use for their Hard shadow
SHADOW_MAP_SIZE :: 2048

ShadowMap :: struct {
    size:   int,
    depth:  []f32,          // size * size, 0 near the light .. 1 far; the caller makes it (ShadowMapBytes)
    light:  Vec3,           // toward the light, unit length
    center: Vec3,
    radius: f32,            // of the fitted sphere (1.02 times the mesh's)
    right, up: Vec3,        // the map's axes in the world
    texel:  f32,            // one texel in world units
    bias:   f32,            // in depth units
}

ShadowMapBytes :: proc(size: int) -> int {
    return size * size * size_of(f32)
}

// Fits the map to the mesh under the light (`light` toward it, any length) and draws the depth of the triangles of `indices` into it; the triangles of
// Blend parts (`parts`, may be empty) cast nothing, as on the GPU
ShadowMapRender :: proc(shadow: ^ShadowMap, light: Vec3, vertices: []rmesh.Vertex, indices: []u32, parts: []rmesh.Part = nil) {
    assert(shadow.size > 0 && len(shadow.depth) >= shadow.size * shadow.size)
    for &d in shadow.depth[:shadow.size * shadow.size] { d = 1 }
    if len(vertices) == 0 { return }
    // the bounding sphere as the GPU glues take it: the middle of the box and the farthest vertex from it
    low, high: Vec3 = vertices[0].position, vertices[0].position
    for v in vertices {
        low = {min(low.x, v.position.x), min(low.y, v.position.y), min(low.z, v.position.z)}
        high = {max(high.x, v.position.x), max(high.y, v.position.y), max(high.z, v.position.z)}
    }
    center: Vec3 = (low + high) * 0.5
    radius: f32
    for v in vertices { radius = max(radius, math.sqrt(dot(v.position - center, v.position - center))) }
    radius = max(radius, 1e-6) * 1.02
    shadow.light = normalize(light)
    shadow.center, shadow.radius = center, radius
    up_hint: Vec3 = {0, 0, 1} if abs(shadow.light.y) > 0.999 else {0, 1, 0}
    shadow.right = normalize(cross(up_hint, shadow.light))
    shadow.up = cross(shadow.light, shadow.right)
    shadow.texel = 2 * radius / f32(shadow.size)
    shadow.bias = 0.5 * shadow.texel / (2 * radius)

    part: int
    for t := 0; t + 2 < len(indices); t += 3 {
        for part < len(parts) && t >= parts[part].index_offset + parts[part].index_count { part += 1 }
        if part < len(parts) && t >= parts[part].index_offset && parts[part].alpha_mode == .Blend { continue }
        a: [3]f32 = shadowProject(shadow, vertices[indices[t]].position)
        b: [3]f32 = shadowProject(shadow, vertices[indices[t + 1]].position)
        c: [3]f32 = shadowProject(shadow, vertices[indices[t + 2]].position)
        shadowTriangle(shadow, a, b, c)
    }
}

// The place of a world point in the map: texels in x and y, depth 0..1 in z
@(private)
shadowProject :: proc(shadow: ^ShadowMap, p: Vec3) -> [3]f32 {
    d: Vec3 = p - shadow.center
    size: f32 = f32(shadow.size)
    // the eye is two radii toward the light, the depth runs from one radius in front of it to three
    distance: f32 = 2 * shadow.radius - dot(d, shadow.light)
    return {(dot(d, shadow.right) / shadow.radius * 0.5 + 0.5) * size, (dot(d, shadow.up) / shadow.radius * 0.5 + 0.5) * size, (distance - shadow.radius) / (2 * shadow.radius)}
}

// Depth of a triangle at the texel centres it covers (orthographic: the depth is linear in the map)
@(private)
shadowTriangle :: proc(shadow: ^ShadowMap, a, b, c: [3]f32) {
    area: f32 = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
    if abs(area) < 1e-12 { return }
    inv_area: f32 = 1 / area
    min_x: int = max(int(math.floor(min(a.x, b.x, c.x))), 0)
    max_x: int = min(int(math.ceil(max(a.x, b.x, c.x))), shadow.size - 1)
    min_y: int = max(int(math.floor(min(a.y, b.y, c.y))), 0)
    max_y: int = min(int(math.ceil(max(a.y, b.y, c.y))), shadow.size - 1)
    for y in min_y ..= max_y {
        py: f32 = f32(y) + 0.5
        for x in min_x ..= max_x {
            px: f32 = f32(x) + 0.5
            w0: f32 = ((b.x - px) * (c.y - py) - (b.y - py) * (c.x - px)) * inv_area
            w1: f32 = ((c.x - px) * (a.y - py) - (c.y - py) * (a.x - px)) * inv_area
            w2: f32 = 1 - w0 - w1
            if w0 < 0 || w1 < 0 || w2 < 0 { continue }
            z: f32 = a.z * w0 + b.z * w1 + c.z * w2
            index: int = y * shadow.size + x
            if z < shadow.depth[index] { shadow.depth[index] = z }
        }
    }
}

// 1 lit, 0 in shadow: the point `world` with the surface normal `n` (turned to the viewer) and the cosine of the light angle `ndl`
ShadowLight :: proc(shadow: ^ShadowMap, world: Vec3, n: Vec3, ndl: f32) -> f32 {
    if ndl <= 0 { return 1 }
    sine: f32 = math.sqrt(max(1 - ndl * ndl, 0))
    p: [3]f32 = shadowProject(shadow, world + n * (1.5 * shadow.texel * sine))
    size: f32 = f32(shadow.size)
    if p.x < 0 || p.y < 0 || p.x > size || p.y > size || p.z > 1 { return 1 }
    ref: f32 = p.z - shadow.bias
    // half a texel inside the map, then the four texels around the point weighted bilinearly
    sx: f32 = clamp(p.x, 0.5, size - 0.5) - 0.5
    sy: f32 = clamp(p.y, 0.5, size - 0.5) - 0.5
    x0, y0: int = int(math.floor(sx)), int(math.floor(sy))
    fx, fy: f32 = sx - f32(x0), sy - f32(y0)
    tap :: proc(shadow: ^ShadowMap, x, y: int, ref: f32) -> f32 {
        cx, cy: int = clamp(x, 0, shadow.size - 1), clamp(y, 0, shadow.size - 1)
        return 1 if ref <= shadow.depth[cy * shadow.size + cx] else 0
    }
    top: f32 = tap(shadow, x0, y0, ref) * (1 - fx) + tap(shadow, x0 + 1, y0, ref) * fx
    bottom: f32 = tap(shadow, x0, y0 + 1, ref) * (1 - fx) + tap(shadow, x0 + 1, y0 + 1, ref) * fx
    return top * (1 - fy) + bottom * fy
}
