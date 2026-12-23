package splats_karl2d

// Draws splats with the 3D layer of the Karl2D fork the way null3D does (`packages/splats/src/splats.wgsl`): ONE instanced draw of a quad
// through a custom shader of the layer (`shaders/splat.glsl` and `splat.hlsl`, `R3d_Shader`); the sorted splats are the instances (the three
// rows are the factored covariance and the centre, the tint is the colour) and the vertex stage repeats `SplatProject`. The CPU projects
// only for the depth sort and culling (SplatsProject + SplatsSort). The layer's own camera is not used: the picture is in pixels of the
// `View`, the draw goes into the current render texture of that size, between `r3d_begin_scene` and `r3d_end_scene` (any camera).
//
// Limits: alpha over (`R3d_Material.blend`), no depth; the layer has to be started (`demo_kit/glue_karl2d` `R3dStart` or `r3d_init`).

import k2 "../../karl2d"
import splats "../"

SPLAT_GLSL :: #load("shaders/splat.glsl", string)
SPLAT_HLSL :: #load("shaders/splat.hlsl", string)

Drawer :: struct {
    shader:     k2.R3d_Shader,
    mesh:       k2.R3d_Mesh,
    sh_texture: k2.Texture, // the harmonics (DrawerSetSh), used as the albedo texture of the draw
}

DrawerInit :: proc(d: ^Drawer) -> bool {
    d^ = {}
    shader, shader_ok := k2.r3d_shader_create({glsl = SPLAT_GLSL, hlsl = SPLAT_HLSL})
    if !shader_ok {
        return false
    }
    vertices: [4]k2.R3d_Vertex = {
        {position = {-1, -1, 0}, normal = {0, 0, 1}, uv = {0, 0}, color = k2.WHITE},
        {position = {1, -1, 0}, normal = {0, 0, 1}, uv = {1, 0}, color = k2.WHITE},
        {position = {1, 1, 0}, normal = {0, 0, 1}, uv = {1, 1}, color = k2.WHITE},
        {position = {-1, 1, 0}, normal = {0, 0, 1}, uv = {0, 1}, color = k2.WHITE},
    }
    indices: [6]u32 = {0, 1, 2, 0, 2, 3}
    mesh, mesh_ok := k2.r3d_mesh_create(vertices[:], indices[:])
    if !mesh_ok {
        k2.r3d_shader_destroy(shader)
        return false
    }
    d^ = {shader = shader, mesh = mesh}
    return true
}

DrawerUnload :: proc(d: ^Drawer) {
    DrawerClearSh(d)
    if d.mesh != {} {
        k2.r3d_mesh_destroy(d.mesh)
    }
    if d.shader != {} {
        k2.r3d_shader_destroy(d.shader)
    }
    d^ = {}
}

// Uploads the spherical harmonics of a cloud (file order, `splats.ShPerSplat(degree)` half floats a splat) as a float texture the shader reads
// by `Splat.id`: 192 bytes a splat on the GPU (RGBA 32 bit float, this framework has no 16 bit float format). False when the texture
// could not be made. `DrawerDraw` shades with it when given an `ShView`.
DrawerSetSh :: proc(d: ^Drawer, sh: []f16, degree: int, splat_count: int) -> bool {
    DrawerClearSh(d)
    if degree <= 0 || splat_count <= 0 {
        return false
    }
    height: int = splats.ShTextureHeight(splat_count)
    texture, ok := k2.create_texture(splats.SH_TEXTURE_WIDTH, height, .RGBA_32_Float)
    if !ok {
        return false
    }
    packed: [splats.SH_ROW_SPLATS * splats.SH_TEXELS * 4]f16
    floats: [splats.SH_ROW_SPLATS * splats.SH_TEXELS * 4]f32
    for row in 0 ..< height {
        first: int = row * splats.SH_ROW_SPLATS
        count: int = min(splats.SH_ROW_SPLATS, splat_count - first)
        splats.ShPackRow(sh, degree, first, count, packed[:])
        for i in 0 ..< count * splats.SH_TEXELS * 4 {
            floats[i] = f32(packed[i])
        }
        bytes: []u8 = (cast([^]u8)raw_data(floats[:]))[:count * splats.SH_TEXELS * 16]
        if !k2.update_texture(texture, bytes, {0, f32(row), f32(count * splats.SH_TEXELS), 1}) {
            k2.destroy_texture(texture)
            return false
        }
    }
    d.sh_texture = texture
    return true
}

DrawerClearSh :: proc(d: ^Drawer) {
    if d.sh_texture != k2.TEXTURE_NONE {
        k2.destroy_texture(d.sh_texture)
    }
    d.sh_texture = k2.TEXTURE_NONE
}

@(private)
instanceOf :: proc(s: splats.Splat, color: [4]u8, grow: f32, sh: ^splats.ShView) -> k2.R3d_Instance {
    m: k2.Mat4 = 1
    for r in 0 ..< 3 {
        m[r, 0] = s.axes[0][r] * grow
        m[r, 1] = s.axes[1][r] * grow
        m[r, 2] = s.axes[2][r] * grow
        m[r, 3] = s.position[r]
    }
    instance: k2.R3d_Instance = k2.r3d_instance_from_matrix(m)
    instance.tint = {f32(color.r) / 255, f32(color.g) / 255, f32(color.b) / 255, f32(color.a) / 255}
    instance.params[2] = {0, 0, 0, -1}
    if sh != nil {
        direction: [3]f32 = sh.frame * (s.position - sh.eye)
        instance.params[2] = {direction.x, direction.y, direction.z, f32(s.id)}
    }
    return instance
}

// Draws `order` (indices into `projected`, back to front, from SplatsSort) with the splats they point at (`projected[i].source`) into the
// current render texture of `view.size` pixels, inside a scene. `scratch` takes one instance a splat.
DrawerDraw :: proc(d: Drawer, all: []splats.Splat, projected: []splats.Projected, order: []u32, view: splats.View, scratch: []k2.R3d_Instance, sh: ^splats.ShView = nil) {
    if len(order) == 0 {
        return
    }
    assert(len(scratch) >= len(order))
    for index, k in order {
        p: splats.Projected = projected[index]
        scratch[k] = instanceOf(all[p.source], p.color, p.grow, sh if d.sh_texture != k2.TEXTURE_NONE else nil)
    }
    r: matrix[3, 3]f32 = view.rotation
    shift: [3]f32 = -(view.rotation * view.eye)
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = d.shader
    material.unlit = true
    material.blend = true
    material.double_sided = true
    material.albedo = d.sh_texture
    material.user[0] = {r[0, 0], r[0, 1], r[0, 2], view.focal.x}
    material.user[1] = {r[1, 0], r[1, 1], r[1, 2], view.focal.y}
    material.user[2] = {r[2, 0], r[2, 1], r[2, 2], view.size.x}
    material.user[3] = {shift.x, shift.y, shift.z, view.size.y}
    k2.r3d_draw(d.mesh, material, scratch[:len(order)])
}
