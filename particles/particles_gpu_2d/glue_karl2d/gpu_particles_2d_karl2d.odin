package gpu_particles_2d_karl2d

// Draws a `gpu_particles_2d.ParticleSystem` with the Karl2D fork in ONE draw: Karl2D's 2D drawing has no instancing, so the draw goes through
// the 3D layer (`r3d_draw` with a custom shader, `shaders/particle_2d_karl2d.glsl`, `.hlsl` for D3D11) and the shader places the quads in
// pixels of a 2D `Camera` itself; the layer's 3D camera is not used. The ring lives in an instance buffer of the layer as it is (6 texel
// instances, `r3d_instance_buffer_create`); a draw copies only the slots written since the last one into it, as the raylib glue does.
//
// `Camera.flip_y` is followed as Karl2D's 2D drawing does (a y up world; see `ParticleCorner`). Call between `r3d_begin_scene` and `r3d_end_scene` (any 3D camera), with
// `Init_Options.depth_test = true` and the layer started (`r3d_init`); the particles are in front of what was drawn before them.

import k2 "../../../karl2d"
import "core:math"
import "core:strings"
import gp ".."

PARTICLE_2D_KARL2D_GLSL :: #load("shaders/particle_2d_karl2d.glsl", string)
PARTICLE_2D_KARL2D_HLSL :: #load("shaders/particle_2d_karl2d.hlsl", string)

Drawer :: struct {
    shader:   k2.R3d_Shader,
    mesh:     k2.R3d_Mesh,
    buffer:   k2.R3d_Instance_Buffer,
    capacity: int,
    uploaded: int, // bytes the last draw copied to the GPU
}

// Makes the shader, the quad and the instance buffer for a ring of `capacity` particles. False when the shader did not compile (or the layer
// was not started).
DrawerInit :: proc(d: ^Drawer, capacity: int) -> bool {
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
    buffer, buffer_ok := k2.r3d_instance_buffer_create(capacity, gp.PARTICLE_BYTES / 16)
    if !buffer_ok {
        k2.r3d_mesh_destroy(mesh)
        k2.r3d_shader_destroy(shader)
        return false
    }
    d^ = {shader = shader, mesh = mesh, buffer = buffer, capacity = capacity}
    return true
}

DrawerUnload :: proc(d: ^Drawer) {
    if d.buffer != {} {
        k2.r3d_instance_buffer_destroy(d.buffer)
    }
    if d.mesh != {} {
        k2.r3d_mesh_destroy(d.mesh)
    }
    if d.shader != {} {
        k2.r3d_shader_destroy(d.shader)
    }
    d^ = {}
}

// Copies what changed in the system's ring since the last call into the instance buffer, and marks it clean.
DrawerUpload :: proc(d: ^Drawer, s: ^gp.ParticleSystem) {
    assert(len(s.particles) == d.capacity, "the drawer was made for another ring size")
    d.uploaded = 0
    runs, count := gp.ParticleSystemDirty(s)
    for run in runs[:count] {
        k2.r3d_instance_buffer_update(d.buffer, run[0], &s.particles[run[0]], run[1])
        d.uploaded += run[1] * gp.PARTICLE_BYTES
    }
    gp.ParticleSystemClean(s)
}

// Uploads what changed and draws the system with `atlas` as seen by `camera` into the current target of `target_size` pixels. `snap` > 0 rounds every position to a
// grid of that many world pixels. `blend` as raylib's blend mode (`.Additive` for glowing systems, `.Premultiplied` with a premultiplied
// atlas). Nothing is drawn when nothing lives.
DrawerDraw :: proc(d: ^Drawer, s: ^gp.ParticleSystem, atlas: k2.Texture, camera: k2.Camera, target_size: [2]f32, snap: f32 = 0, nearest: bool = true, blend: k2.R3d_Blend_Mode = .Alpha) {
    DrawerUpload(d, s)
    ranges, count := gp.ParticleSystemDrawRanges(s)
    if count == 0 {
        return
    }
    view: k2.Mat4 = k2.camera_view_matrix(camera)
    atlas_size: k2.Vec2 = k2.get_texture_size(atlas)
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = d.shader
    material.unlit = true
    material.blend = true
    material.blend_mode = blend
    material.double_sided = true
    material.nearest = nearest
    material.albedo = atlas
    material.user[0] = {view[0, 0], view[0, 1], view[0, 3], s.time}
    material.user[1] = {view[1, 0], view[1, 1], view[1, 3], snap}
    material.user[2] = {target_size.x, target_size.y, atlas_size.x, atlas_size.y}
    // the curve rows and the trim table, packed x + y * ATLAS_LIMIT (whole pixels: exact), so the first slot fits in .w
    curve_at: f32 = math.round(s.curves.origin.x) + math.round(s.curves.origin.y) * gp.ATLAS_LIMIT
    trim_at: f32 = math.round(s.curves.trim_origin.x) + math.round(s.curves.trim_origin.y) * gp.ATLAS_LIMIT
    material.user[3] = {1 if camera.flip_y else 0, curve_at, trim_at, 0}
    // one draw per run of the ring that can hold a living particle, its first slot in user[3].w
    for r in ranges[:count] {
        material.user[3].w = f32(r[0])
        k2.r3d_draw_buffer(d.mesh, material, d.buffer, r[1])
    }
}
