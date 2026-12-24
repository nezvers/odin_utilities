package gpu_particles_2d_karl2d

// Draws a `gpu_particles_2d.ParticleSystem` with the Karl2D fork in ONE draw: Karl2D's 2D drawing has no instancing, so the draw goes through
// the 3D layer (`r3d_draw` with a custom shader, `shaders/particle_2d_karl2d.glsl`, `.hlsl` for D3D11) and the shader places the quads in
// pixels of a 2D `Camera` itself; the layer's 3D camera is not used. The ring goes to the layer as it is (`r3d_draw_packed` with 6 texel
// instances, no copy on the CPU); the layer still copies the drawn instances to the GPU every draw.
//
// Limits: alpha over only; `Camera.flip_y` is not followed. Call between `r3d_begin_scene` and `r3d_end_scene` (any 3D camera), with
// `Init_Options.depth_test = true` and the layer started (`r3d_init`); the particles are in front of what was drawn before them.

import k2 "../../../karl2d"
import "core:strings"
import gp ".."

PARTICLE_2D_KARL2D_GLSL :: #load("shaders/particle_2d_karl2d.glsl", string)
PARTICLE_2D_KARL2D_HLSL :: #load("shaders/particle_2d_karl2d.hlsl", string)

Drawer :: struct {
    shader: k2.R3d_Shader,
    mesh:   k2.R3d_Mesh,
}

// Makes the shader and the quad. False when the shader did not compile (or the layer was not started).
DrawerInit :: proc(d: ^Drawer) -> bool {
    d^ = {}
    glsl, _ := strings.replace(PARTICLE_2D_KARL2D_GLSL, "//PARTICLE_VERTEX_2D", gp.PARTICLE_2D_GLSL, 1, context.temp_allocator)
    shader, shader_ok := k2.r3d_shader_create({glsl = glsl, hlsl = PARTICLE_2D_KARL2D_HLSL, instance_texels = gp.PARTICLE_BYTES / 16})
    if !shader_ok {
        return false
    }
    vertices: [4]k2.R3d_Vertex = {
        {position = {0, 0, 0}, normal = {0, 0, 1}, uv = {0, 0}, color = k2.WHITE},
        {position = {1, 0, 0}, normal = {0, 0, 1}, uv = {1, 0}, color = k2.WHITE},
        {position = {1, 1, 0}, normal = {0, 0, 1}, uv = {1, 1}, color = k2.WHITE},
        {position = {0, 1, 0}, normal = {0, 0, 1}, uv = {0, 1}, color = k2.WHITE},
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
    if d.mesh != {} {
        k2.r3d_mesh_destroy(d.mesh)
    }
    if d.shader != {} {
        k2.r3d_shader_destroy(d.shader)
    }
    d^ = {}
}

// Draws the system with `atlas` as seen by `camera` into the current target of `target_size` pixels. `snap` > 0 rounds every position to a
// grid of that many world pixels. Nothing is drawn when nothing lives.
DrawerDraw :: proc(d: ^Drawer, s: ^gp.ParticleSystem, atlas: k2.Texture, camera: k2.Camera, target_size: [2]f32, snap: f32 = 0, nearest: bool = true) {
    // the layer copies what it draws each time: the dirty runs are not needed here
    gp.ParticleSystemClean(s)
    count: int = gp.ParticleSystemDrawCount(s)
    if count == 0 {
        return
    }
    view: k2.Mat4 = k2.camera_view_matrix(camera)
    atlas_size: k2.Vec2 = k2.get_texture_size(atlas)
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = d.shader
    material.unlit = true
    material.blend = true
    material.double_sided = true
    material.nearest = nearest
    material.albedo = atlas
    material.user[0] = {view[0, 0], view[0, 1], view[0, 3], s.time}
    material.user[1] = {view[1, 0], view[1, 1], view[1, 3], snap}
    material.user[2] = {target_size.x, target_size.y, atlas_size.x, atlas_size.y}
    k2.r3d_draw_packed(d.mesh, material, raw_data(s.particles), count, gp.PARTICLE_BYTES / 16)
}
