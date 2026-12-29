package render_software

// A small software renderer for looking at a mesh: an orbit camera, a depth buffer and flat or smooth shading, random colors per triangle (to see what simplification
// did), normals as colors, and the edges of the triangles. It draws into a pixel buffer that the caller owns (RGBA, 8 bits) so every framework shows it the same way, with a
// texture made from the pixels; nothing here allocates. Written for inspecting a mesh, not for speed: a few hundred thousand triangles a frame in a release build.
//
// Textures: the base color texture and the normal map of a part (see texture.odin); the other maps are carried by the file format but not drawn.
// Limits: no transparency (a Mask part is not cut out, in its shadow either); a sun with the Hard shadow of the GPU glues is in shadow.odin.

import "core:math"
import rcam "../camera"
import rlight "../lighting"
import rmesh "../mesh"
import rtex "../texture"

Vec3 :: rcam.Vec3

ColorMode :: enum {
    Shaded,         // light grey, lit from the camera
    Triangles,      // a color for every triangle: the size of the triangles shows
    Normals,        // the normal as red, green, blue
}

Style :: struct {
    color_mode: ColorMode,
    wireframe:  bool,
    smooth:     bool,    // light with the vertex normals, else with the normal of the triangle
    normal_map: bool,    // bend the normal with the normal map of the part (Shaded only)
    metallic_roughness: bool,   // a metal part is darker in the diffuse light and has a highlight tinted by its color, a smooth one a narrow highlight (the GGX sun term of the GPU shaders, `rlight.SunSpecular`, no reflections; Shaded only)
    emissive_occlusion: bool,   // add the emissive color of the part (factor times map) and darken the ambient light with its occlusion map (Shaded only)
    light: Vec3,                // toward the light, a sun that stays while the camera turns (the `light_direction` of the GPU glues); zero: above the camera on the left
}

Target :: struct {
    width, height: int,
    pixels:        []u8,     // width * height * 4
    depth:         []f32,    // width * height
}

BACKGROUND :: [4]u8{28, 31, 36, 255}
WIRE_COLOR :: [4]u8{20, 24, 30, 255}
DEFAULT_COLOR :: [4]u8{190, 198, 210, 255}

@(private)
put :: proc(pixels: []u8, index: int, color: [4]u8) {
    pixels[index * 4], pixels[index * 4 + 1], pixels[index * 4 + 2], pixels[index * 4 + 3] = color.r, color.g, color.b, color.a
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

// How many bytes of pixels and depth a target of this size takes: the caller makes the buffers
TargetBytes :: proc(width: int, height: int) -> (pixels: int, depth: int) {
    return width * height * 4, width * height * size_of(f32)
}

Clear :: proc(target: ^Target) {
    for i in 0 ..< target.width * target.height {
        put(target.pixels, i, BACKGROUND)
        target.depth[i] = max(f32)
    }
}

// The place of a vertex on the screen (the scratch of Render, one per vertex)
Projected :: struct {
    x, y, z: f32,
    visible: bool,
}

// Draws the triangles; `scratch` holds the screen position of every vertex (len(vertices) entries)
Render :: proc(target: ^Target, camera: rcam.Camera, style: Style, vertices: []rmesh.Vertex, indices: []u32, scratch: []Projected) {
    RenderParts(target, camera, style, vertices, indices, nil, scratch)
}

// The base color of a part for the shaded view (its linear factor as sRGB, a gamma of 2.2 is close enough for a preview)
partColor :: proc(part: rmesh.Part) -> [4]u8 {
    channel :: proc(value: f32) -> u8 { return u8(math.pow(clamp(value, 0, 1), 1.0 / 2.2) * 255) }
    return {channel(part.color.r), channel(part.color.g), channel(part.color.b), 255}
}

// Render with the base color of the part that a triangle belongs to (`parts` empty: one color for all). Triangles outside of every part get the default color.
// `tangents` (len(vertices) entries, optional) holds the tangent frame of every vertex for the normal maps: the frames of the triangles around a vertex are added up, so the
// lighting is smooth across triangles; without it a normal map uses one frame per triangle (faint seams on a smooth surface).
// `shadow` (optional, made by `ShadowMapRender` under the same light as `style.light`) darkens the direct light where the mesh hides the sun.
RenderParts :: proc(target: ^Target, camera: rcam.Camera, style: Style, vertices: []rmesh.Vertex, indices: []u32, parts: []rmesh.Part, scratch: []Projected, textures: []rtex.Texture = nil, tangents: [][2]Vec3 = nil, shadow: ^ShadowMap = nil) {
    assert(len(scratch) >= len(vertices))
    Clear(target)
    if len(vertices) == 0 { return }
    basis: rcam.Basis = rcam.CameraBasis(camera)
    focal: f32 = 0.5 * f32(target.height) / math.tan(camera.fov * 0.5)
    cx, cy: f32 = f32(target.width) * 0.5, f32(target.height) * 0.5
    near: f32 = camera.distance * 0.01
    for v, i in vertices {
        d: Vec3 = v.position - basis.eye
        z: f32 = dot(d, basis.forward)
        if z < near {
            scratch[i].visible = false
            continue
        }
        scratch[i] = {x = cx + dot(d, basis.right) / z * focal, y = cy - dot(d, basis.up) / z * focal, z = z, visible = true}
    }
    // the light comes from above the camera on the left, so a surface that faces the camera is still shaded
    light: Vec3 = normalize(basis.forward * -1 + basis.up * 0.5 + basis.right * -0.35)
    if style.light != {} { light = normalize(style.light) }
    part: int
    // the frames of the vertices, only when a part has a normal map to draw
    use_frames: bool
    if style.normal_map && len(tangents) >= len(vertices) {
        for part in parts {
            if part.maps[.Normal] > 0 && part.maps[.Normal] <= len(textures) { use_frames = true }
        }
    }
    if use_frames {
        rmesh.VertexFrames(vertices, indices, tangents)
    }
    paint: PartPaint
    for t := 0; t + 2 < len(indices); t += 3 {
        // the parts are in index order, so the part of a triangle only moves forward
        paint = {base = DEFAULT_COLOR, factor = {1, 1, 1, 1}}
        for part < len(parts) && t >= parts[part].index_offset + parts[part].index_count { part += 1 }
        if part < len(parts) && t >= parts[part].index_offset {
            paint.base, paint.factor = partColor(parts[part]), parts[part].color
            // a texture that could not be decoded has an empty slot: the part keeps its color
            if image := parts[part].image; image > 0 && image <= len(textures) && textures[image - 1].width > 0 { paint.texture = &textures[image - 1] }
            if style.metallic_roughness {
                paint.metallic, paint.roughness = parts[part].metallic, parts[part].roughness
                if image := parts[part].maps[.MetallicRoughness]; image > 0 && image <= len(textures) && textures[image - 1].width > 0 { paint.metal_map = &textures[image - 1] }
                // zero metal factor and no map: the plain look, as on the GPU renderers
                paint.metal = paint.metallic > 0 || paint.metal_map != nil
            }
            if style.emissive_occlusion {
                // the emissive factor is linear, the picture is shaded in display space: the same gamma as the base color
                paint.emissive = {srgbFloat(parts[part].emissive[0]), srgbFloat(parts[part].emissive[1]), srgbFloat(parts[part].emissive[2])}
                if image := parts[part].maps[.Emissive]; image > 0 && image <= len(textures) && textures[image - 1].width > 0 { paint.emissive_map = &textures[image - 1] }
                if image := parts[part].maps[.Occlusion]; image > 0 && image <= len(textures) && textures[image - 1].width > 0 {
                    paint.occlusion_map = &textures[image - 1]
                    paint.occlusion_strength = parts[part].occlusion_strength if parts[part].occlusion_strength > 0 else 1
                }
            }
            if image := parts[part].maps[.Normal]; style.normal_map && image > 0 && image <= len(textures) && textures[image - 1].width > 0 {
                paint.normal_map = &textures[image - 1]
                paint.normal_scale = parts[part].normal_scale if parts[part].normal_scale > 0 else 1
            }
        }
        ia, ib, ic := indices[t], indices[t + 1], indices[t + 2]
        a, b, c := scratch[ia], scratch[ib], scratch[ic]
        if !(a.visible && b.visible && c.visible) {
            if a.visible || b.visible || c.visible {
                clipNear(target, style, light, basis, near, focal, {cx, cy}, {vertices[ia], vertices[ib], vertices[ic]}, {a.visible, b.visible, c.visible}, u32(t / 3), paint, {tangents[ia], tangents[ib], tangents[ic]} if use_frames else nil, shadow)
            }
            continue
        }
        triangle(target, style, light, basis.forward, basis.eye, vertices[ia], vertices[ib], vertices[ic], a, b, c, u32(t / 3), paint, tangents[ia:ia + 1] if use_frames else nil, tangents[ib:ib + 1] if use_frames else nil, tangents[ic:ic + 1] if use_frames else nil, shadow)
    }
}

// A triangle with a corner closer than the near distance: cut at the near plane (position, normal, uv and tangent frame interpolated), drawn as a fan of 1 or 2 triangles.
@(private)
clipNear :: proc(target: ^Target, style: Style, light: Vec3, basis: rcam.Basis, near: f32, focal: f32, center: [2]f32, corners: [3]rmesh.Vertex, inside: [3]bool, id: u32, paint: PartPaint, frames: Maybe([3][2]Vec3), shadow: ^ShadowMap) {
    depthOf :: proc(basis: rcam.Basis, v: rmesh.Vertex) -> f32 { return dot(v.position - basis.eye, basis.forward) }
    project :: proc(basis: rcam.Basis, focal: f32, center: [2]f32, v: rmesh.Vertex, z: f32) -> Projected {
        d: Vec3 = v.position - basis.eye
        return {x = center.x + dot(d, basis.right) / z * focal, y = center.y - dot(d, basis.up) / z * focal, z = z, visible = true}
    }
    poly: [4]rmesh.Vertex
    poly_screen: [4]Projected
    poly_frame: [4][2]Vec3
    corner_frames, has_frames := frames.?
    n: int
    for i in 0 ..< 3 {
        p: rmesh.Vertex = corners[i]
        q: rmesh.Vertex = corners[(i + 1) % 3]
        zp: f32 = depthOf(basis, p)
        zq: f32 = depthOf(basis, q)
        if inside[i] {
            poly[n], poly_screen[n] = p, project(basis, focal, center, p, zp)
            if has_frames { poly_frame[n] = corner_frames[i] }
            n += 1
        }
        if inside[i] != inside[(i + 1) % 3] {
            t: f32 = (near - zp) / (zq - zp)
            cut: rmesh.Vertex = {
                position = p.position + (q.position - p.position) * t,
                normal = p.normal + (q.normal - p.normal) * t,
                uv = p.uv + (q.uv - p.uv) * t,
            }
            poly[n], poly_screen[n] = cut, project(basis, focal, center, cut, near)
            if has_frames { poly_frame[n] = corner_frames[i] + (corner_frames[(i + 1) % 3] - corner_frames[i]) * t }
            n += 1
        }
    }
    if n >= 3 { triangle(target, style, light, basis.forward, basis.eye, poly[0], poly[1], poly[2], poly_screen[0], poly_screen[1], poly_screen[2], id, paint, poly_frame[0:1] if has_frames else nil, poly_frame[1:2] if has_frames else nil, poly_frame[2:3] if has_frames else nil, shadow) }
    if n == 4 { triangle(target, style, light, basis.forward, basis.eye, poly[0], poly[2], poly[3], poly_screen[0], poly_screen[2], poly_screen[3], id, paint, poly_frame[0:1] if has_frames else nil, poly_frame[2:3] if has_frames else nil, poly_frame[3:4] if has_frames else nil, shadow) }
}

// The uv of a pixel, perspective correct (the weights are divided by the depth of their corner: uv is not linear on the screen), and the level of detail of the pixel from the uv
// one pixel to the right and one down
@(private)
pixelUv :: proc(texture: rtex.Texture, va, vb, vc: rmesh.Vertex, a, b, c: Projected, inv_area: f32, px, py: f32) -> (uv: [2]f32, lod: f32) {
    uv = uvAt(va, vb, vc, a, b, c, inv_area, px, py)
    lod = rtex.TextureFootprintLod(texture, uvAt(va, vb, vc, a, b, c, inv_area, px + 1, py) - uv, uvAt(va, vb, vc, a, b, c, inv_area, px, py + 1) - uv)
    return
}

@(private)
uvAt :: proc(va, vb, vc: rmesh.Vertex, a, b, c: Projected, inv_area: f32, px, py: f32) -> [2]f32 {
    w0: f32 = ((b.x - px) * (c.y - py) - (b.y - py) * (c.x - px)) * inv_area
    w1: f32 = ((c.x - px) * (a.y - py) - (c.y - py) * (a.x - px)) * inv_area
    q0, q1, q2: f32 = w0 / a.z, w1 / b.z, (1 - w0 - w1) / c.z
    return (va.uv * q0 + vb.uv * q1 + vc.uv * q2) / (q0 + q1 + q2)
}

@(private)
normalTexel :: proc(texture: rtex.Texture, va, vb, vc: rmesh.Vertex, a, b, c: Projected, inv_area: f32, px, py: f32) -> [3]f32 {
    uv, lod := pixelUv(texture, va, vb, vc, a, b, c, inv_area, px, py)
    return rtex.TextureSampleLod(texture, uv, lod)
}

// What a part is painted with
@(private)
PartPaint :: struct {
    base:         [4]u8,
    factor:       [4]f32,       // the base color factor (linear)
    texture:      ^rtex.Texture,     // the base color texture or nil
    normal_map:   ^rtex.Texture,     // the normal map or nil
    normal_scale: f32,
    metal:        bool,
    metallic, roughness: f32,        // the factors of the part
    metal_map:    ^rtex.Texture,     // roughness in green, metallic in blue
    emissive:     [3]f32,            // display space (0..1), added after the shading
    emissive_map: ^rtex.Texture,
    occlusion_map: ^rtex.Texture,    // its red channel darkens the ambient light
    occlusion_strength: f32,
}

@(private)
srgbFloat :: proc(value: f32) -> f32 {
    return math.pow(clamp(value, 0, 1), 1.0 / 2.2)
}

@(private)
triangle :: proc(target: ^Target, style: Style, light: Vec3, forward: Vec3, eye: Vec3, va, vb, vc: rmesh.Vertex, a, b, c: Projected, id: u32, paint: PartPaint, frame_a, frame_b, frame_c: [][2]Vec3, shadow: ^ShadowMap) {
    texture: ^rtex.Texture = paint.texture
    factor: [4]f32 = paint.factor
    shaded_base: [4]u8 = paint.base
    area: f32 = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
    if abs(area) < 1e-6 { return }
    min_x: int = max(int(math.floor(min(a.x, b.x, c.x))), 0)
    max_x: int = min(int(math.ceil(max(a.x, b.x, c.x))), target.width - 1)
    min_y: int = max(int(math.floor(min(a.y, b.y, c.y))), 0)
    max_y: int = min(int(math.ceil(max(a.y, b.y, c.y))), target.height - 1)
    if min_x > max_x || min_y > max_y { return }

    face: Vec3 = normalize(cross(vb.position - va.position, vc.position - va.position))
    // two sided: a normal that points away from the camera is turned around, so a surface seen from behind is lit like one seen from the front (a wrong winding is not a hole)
    if dot(face, forward) > 0 { face = face * -1 }
    base: [4]u8
    #partial switch style.color_mode {
    case .Triangles:
        h: u32 = id * 2654435761
        base = {u8(70 + (h >> 8) % 160), u8(70 + (h >> 16) % 160), u8(70 + (h >> 24) % 160), 255}
    case:
        base = shaded_base
    }
    flat_light: f32 = 0.22 + 0.78 * max(dot(face, light), 0)
    inv_area: f32 = 1 / area
    // the tangent frame of the triangle from its uvs (glTF: u to the right, v down, the normal map has green up, so the bitangent points against v)
    tangent, bitangent: Vec3
    use_normal_map: bool = paint.normal_map != nil && style.color_mode == .Shaded
    if use_normal_map {
        valid: bool
        tangent, bitangent, valid = triangleFrame(va, vb, vc)
        use_normal_map = valid || len(frame_a) > 0
    }
    for y in min_y ..= max_y {
        py: f32 = f32(y) + 0.5
        for x in min_x ..= max_x {
            px: f32 = f32(x) + 0.5
            w0: f32 = ((b.x - px) * (c.y - py) - (b.y - py) * (c.x - px)) * inv_area
            w1: f32 = ((c.x - px) * (a.y - py) - (c.y - py) * (a.x - px)) * inv_area
            w2: f32 = 1 - w0 - w1
            if w0 < 0 || w1 < 0 || w2 < 0 { continue }
            // depth is interpolated as 1/z, which is linear on the screen
            z: f32 = 1 / (w0 / a.z + w1 / b.z + w2 / c.z)
            index: int = y * target.width + x
            if z >= target.depth[index] { continue }
            target.depth[index] = z
            color: [4]u8 = base
            pixel_base: [4]u8 = base
            // texture times the color factor (the glTF rule), as a base for the shading
            if texture != nil && style.color_mode == .Shaded {
                uv, lod := pixelUv(texture^, va, vb, vc, a, b, c, inv_area, px, py)
                texel: [3]f32 = rtex.TextureSampleLod(texture^, uv, lod)
                pixel_base = {u8(texel.r * clamp(factor.r, 0, 1)), u8(texel.g * clamp(factor.g, 0, 1)), u8(texel.b * clamp(factor.b, 0, 1)), 255}
            }
            n: Vec3 = face
            if style.smooth {
                n = normalize((va.normal * (w0 / a.z) + vb.normal * (w1 / b.z) + vc.normal * (w2 / c.z)) * z)
                if dot(n, forward) > 0 { n = n * -1 }
            }
            // the sun's share at this pixel, from the surface before its normal map bends it (as the GPU glues take it)
            lit: f32 = 1
            if shadow != nil && style.color_mode != .Normals {
                world: Vec3 = (va.position * (w0 / a.z) + vb.position * (w1 / b.z) + vc.position * (w2 / c.z)) * z
                lit = ShadowLight(shadow, world, n, dot(n, light))
            }
            if use_normal_map {
                pixel_tangent, pixel_bitangent: Vec3 = tangent, bitangent
                if len(frame_a) > 0 {
                    pixel_tangent = frame_a[0][0] * w0 + frame_b[0][0] * w1 + frame_c[0][0] * w2
                    pixel_bitangent = frame_a[0][1] * w0 + frame_b[0][1] * w1 + frame_c[0][1] * w2
                }
                if dot(pixel_tangent, pixel_tangent) > 1e-20 {
                    n = bendNormal(n, pixel_tangent, pixel_bitangent, normalTexel(paint.normal_map^, va, vb, vc, a, b, c, inv_area, px, py), paint.normal_scale)
                }
            }
            #partial switch style.color_mode {
            case .Normals:
                color = {u8((n.x * 0.5 + 0.5) * 255), u8((n.y * 0.5 + 0.5) * 255), u8((n.z * 0.5 + 0.5) * 255), 255}
            case:
                shade: f32 = flat_light
                if shadow != nil { shade = 0.22 + 0.78 * max(dot(face, light), 0) * lit }
                if style.smooth { shade = 0.22 + 0.78 * max(dot(n, light), 0) * lit }
                add: [3]f32
                if style.color_mode == .Shaded && style.emissive_occlusion {
                    if paint.occlusion_map != nil {
                        texel: [3]f32 = normalTexel(paint.occlusion_map^, va, vb, vc, a, b, c, inv_area, px, py)
                        // occlusion only takes away from the ambient part of the light
                        shade -= 0.22 * paint.occlusion_strength * (1 - texel.r / 255)
                    }
                    add = paint.emissive * 255
                    if paint.emissive_map != nil {
                        texel: [3]f32 = normalTexel(paint.emissive_map^, va, vb, vc, a, b, c, inv_area, px, py)
                        add = {add.x * texel.r / 255, add.y * texel.g / 255, add.z * texel.b / 255}
                    }
                }
                diffuse: f32 = 1
                if style.color_mode == .Shaded && paint.metal {
                    metallic, roughness: f32 = paint.metallic, paint.roughness
                    if paint.metal_map != nil {
                        texel: [3]f32 = normalTexel(paint.metal_map^, va, vb, vc, a, b, c, inv_area, px, py)
                        roughness *= texel.g / 255
                        metallic *= texel.b / 255
                    }
                    metallic, roughness = clamp(metallic, 0, 1), clamp(roughness, 0, 1)
                    // GGX of the GPU shaders (r_sun_specular) under the sun whose Lambert term is 0.78 n.l; dielectrics reflect 4 % white, metals their color
                    base: [3]f32 = {f32(pixel_base.r), f32(pixel_base.g), f32(pixel_base.b)} / 255
                    // toward the eye from this pixel's point of the surface, as the GPU glues take it
                    world: Vec3 = (va.position * (w0 / a.z) + vb.position * (w1 / b.z) + vc.position * (w2 / c.z)) * z
                    f0: [3]f32 = 0.04 * (1 - metallic) + base * metallic
                    add += rlight.SunSpecular(n, normalize(eye - world), light, f0, roughness) * (0.78 * math.PI * lit * 255)
                    diffuse = 1 - 0.65 * metallic
                }
                shade *= diffuse
                color = {u8(clamp(f32(pixel_base.r) * shade + add.x, 0, 255)), u8(clamp(f32(pixel_base.g) * shade + add.y, 0, 255)), u8(clamp(f32(pixel_base.b) * shade + add.z, 0, 255)), 255}
            }
            put(target.pixels, index, color)
        }
    }
    if style.wireframe {
        line(target, a, b)
        line(target, b, c)
        line(target, c, a)
    }
}

@(private)
triangleFrame :: proc(va, vb, vc: rmesh.Vertex) -> (tangent: Vec3, bitangent: Vec3, ok: bool) {
    return rmesh.TriangleFrame(va, vb, vc)
}

// The normal `n` bent by a texel of a normal map (0..255 per channel, tangent space: x along the tangent, y along the bitangent, z along the normal)
@(private)
bendNormal :: proc(n, tangent, bitangent: Vec3, texel: [3]f32, scale: f32) -> Vec3 {
    local: Vec3 = {texel.r / 255 * 2 - 1, texel.g / 255 * 2 - 1, texel.b / 255 * 2 - 1}
    local.x, local.y = local.x * scale, local.y * scale
    // the frame is made orthogonal to the interpolated normal; the bitangent keeps the side the uvs give it (mirrored uvs)
    t: Vec3 = normalize(tangent - n * dot(n, tangent))
    b: Vec3 = cross(n, t)
    if dot(b, bitangent) < 0 { b = b * -1 }
    bent: Vec3 = t * local.x + b * local.y + n * local.z
    if dot(bent, bent) < 1e-12 { return n }
    return normalize(bent)
}

// A line with the depth test (a little in front of the surface it lies on, so the edge is not eaten by its own triangles)
@(private)
line :: proc(target: ^Target, a, b: Projected) {
    dx, dy: f32 = b.x - a.x, b.y - a.y
    steps: int = int(max(abs(dx), abs(dy)))
    if steps == 0 { return }
    for i in 0 ..= steps {
        t: f32 = f32(i) / f32(steps)
        x, y: int = int(a.x + dx * t), int(a.y + dy * t)
        if x < 0 || y < 0 || x >= target.width || y >= target.height { continue }
        z: f32 = 1 / (1 / a.z * (1 - t) + 1 / b.z * t)
        index: int = y * target.width + x
        if z > target.depth[index] * 1.0005 { continue }
        put(target.pixels, index, WIRE_COLOR)
    }
}
