package gpu_particles_karl2d

// Draws a `gpu_particles.ParticleSystem` with the 3D layer of the Karl2D fork in ONE draw: the particles ARE the layer's instances (a
// GpuParticle is the 128 bytes of an `R3d_Instance`, nothing is converted). They live in an instance buffer of the layer as long as the
// drawer (`r3d_instance_buffer_create`); a draw copies only the slots written since the last one into it, as the raylib glue does. The quad
// is a mesh of four corners, the vertex stage is `particle_vertex` of the core (`shaders/particle_karl2d.glsl`, `.hlsl` for D3D11).
//
// The material blends premultiplied (`R3d_Blend_Mode.Premultiplied`): additive and alpha particles mix in one draw, as with raylib.
// Depth is tested, not written. Call between `r3d_begin_scene` and `r3d_end_scene`; the layer has to be started (`r3d_init`).

import k2 "../../../karl2d"
import "core:strings"
import gp ".."

PARTICLE_KARL2D_GLSL :: #load("shaders/particle_karl2d.glsl", string)
PARTICLE_KARL2D_HLSL :: #load("shaders/particle_karl2d.hlsl", string)

#assert(size_of(gp.GpuParticle) == size_of(k2.R3d_Instance))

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
    glsl, _ := strings.replace(PARTICLE_KARL2D_GLSL, "//PARTICLE_VERTEX", gp.PARTICLE_GLSL, 1, context.temp_allocator)
    shader, shader_ok := k2.r3d_shader_create({glsl = glsl, hlsl = PARTICLE_KARL2D_HLSL})
    if !shader_ok {
        return false
    }
    vertices: [4]k2.R3d_Vertex = {
        {position = {-1, -1, 0}, normal = {0, 0, 1}, uv = {0, 1}, color = k2.WHITE},
        {position = {1, -1, 0}, normal = {0, 0, 1}, uv = {1, 1}, color = k2.WHITE},
        {position = {1, 1, 0}, normal = {0, 0, 1}, uv = {1, 0}, color = k2.WHITE},
        {position = {-1, 1, 0}, normal = {0, 0, 1}, uv = {0, 0}, color = k2.WHITE},
    }
    indices: [6]u32 = {0, 1, 2, 0, 2, 3}
    mesh, mesh_ok := k2.r3d_mesh_create(vertices[:], indices[:])
    if !mesh_ok {
        k2.r3d_shader_destroy(shader)
        return false
    }
    buffer, buffer_ok := k2.r3d_instance_buffer_create(capacity)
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

// Uploads what changed and draws the system with `atlas` (`nearest`: pixel art sprites keep hard edges). Nothing is drawn when nothing lives.
DrawerDraw :: proc(d: ^Drawer, s: ^gp.ParticleSystem, atlas: k2.Texture, nearest: bool = false) {
    DrawerUpload(d, s)
    count: int = gp.ParticleSystemDrawCount(s)
    if count == 0 {
        return
    }
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = d.shader
    material.unlit = true
    material.blend = true
    material.blend_mode = .Premultiplied
    material.double_sided = true
    material.nearest = nearest
    material.albedo = atlas
    material.user[0] = {s.time, 0, 0, 0}
    k2.r3d_draw_buffer(d.mesh, material, d.buffer, count)
}
