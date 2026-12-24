package gpu_particles_karl2d

// Draws a `gpu_particles.ParticleSystem` with the 3D layer of the Karl2D fork in ONE `r3d_draw` (the layer splits it per `r3d_init`
// capacity): the particles ARE the layer's instances (a GpuParticle is the 128 bytes of an `R3d_Instance`, nothing is converted), the quad
// is a mesh of four corners, the vertex stage is `particle_vertex` of the core (`shaders/particle_karl2d.glsl`, `.hlsl` for D3D11).
//
// Limits of the layer: it copies the instance data of every draw to the GPU (the drawn part of the ring, 128 bytes a slot, each frame;
// raylib's glue keeps the buffer and copies only what changed), and it blends alpha over only, so `SpawnParams.additive` does nothing here.
// Depth is tested, not written. Call between `r3d_begin_scene` and `r3d_end_scene`; the layer has to be started (`r3d_init`).

import k2 "../../../karl2d"
import "core:strings"
import gp ".."

PARTICLE_KARL2D_GLSL :: #load("shaders/particle_karl2d.glsl", string)
PARTICLE_KARL2D_HLSL :: #load("shaders/particle_karl2d.hlsl", string)

#assert(size_of(gp.GpuParticle) == size_of(k2.R3d_Instance))

Drawer :: struct {
    shader: k2.R3d_Shader,
    mesh:   k2.R3d_Mesh,
}

// Makes the shader and the quad. False when the shader did not compile (or the layer was not started).
DrawerInit :: proc(d: ^Drawer) -> bool {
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

// Draws the system with `atlas` (`nearest`: pixel art sprites keep hard edges). Nothing is drawn when nothing lives. The dirty runs of the
// system are marked clean: this layer uploads the whole drawn part anyway.
DrawerDraw :: proc(d: Drawer, s: ^gp.ParticleSystem, atlas: k2.Texture, nearest: bool = false) {
    gp.ParticleSystemClean(s)
    count: int = gp.ParticleSystemDrawCount(s)
    if count == 0 {
        return
    }
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = d.shader
    material.unlit = true
    material.blend = true
    material.double_sided = true
    material.nearest = nearest
    material.albedo = atlas
    material.user[0] = {s.time, 0, 0, 0}
    instances: []k2.R3d_Instance = (cast([^]k2.R3d_Instance)raw_data(s.particles))[:count]
    k2.r3d_draw(d.mesh, material, instances)
}
