package gpu_particles_karl2d

// Draws a `gpu_particles.ParticleSystem` with the 3D layer of the Karl2D fork in ONE draw: the particles ARE the layer's instances (a
// GpuParticle is the 128 bytes of an `R3d_Instance`, nothing is converted). They live in an instance buffer of the layer as long as the
// drawer (`r3d_instance_buffer_create`); a draw copies only the slots written since the last one into it, as the raylib glue does. The quad
// is a mesh of four corners, the vertex stage is `particle_vertex` of the core (`shaders/particle_karl2d.glsl`, `.hlsl` for D3D11).
//
// The material blends premultiplied (`R3d_Blend_Mode.Premultiplied`): additive and alpha particles mix in one draw, as with raylib.
// Depth is tested, not written. Call between `r3d_begin_scene` and `r3d_end_scene`; the layer has to be started (`r3d_init`).
//
// Soft particles: give `DrawerDraw` a `SceneDepth`, the opaque scene drawn a second time into a render texture of the picture's size,
// cleared white, with the materials of `DepthMaterial` (the depth shader of this glue). The layer cannot hand out its depth buffer, so the
// depth goes through colour, the same on GL, WebGL and D3D11.

import k2 "../../../karl2d"
import "core:strings"
import gp ".."

PARTICLE_KARL2D_GLSL :: #load("shaders/particle_karl2d.glsl", string)
PARTICLE_KARL2D_HLSL :: #load("shaders/particle_karl2d.hlsl", string)
PARTICLE_DEPTH_HLSL :: #load("shaders/particle_depth.hlsl", string)
DEPTH_KARL2D_GLSL :: #load("shaders/depth_karl2d.glsl", string)
DEPTH_KARL2D_HLSL :: #load("shaders/depth_karl2d.hlsl", string)

// What the particles fade against: `texture` a depth texture made with `DepthMaterial` (the size of the picture), `far` the range given
// to it, `softness` how far in front of the scene (world units) a sprite starts to fade, `thickness` how deep a sprite's puff is as a share
// of its width (0 a flat card, 1 a ball: see gp.ParticleSoftFade). TEXTURE_NONE is no soft fade.
SceneDepth :: struct {
    texture:   k2.Texture,
    far:       f32,
    softness:  f32,
    thickness: f32,
}

// The clear of a depth texture: white is `far`, nothing in front
DEPTH_CLEAR :: k2.Color{255, 255, 255, 255}

#assert(size_of(gp.GpuParticle) == size_of(k2.R3d_Instance))

Drawer :: struct {
    shader:   k2.R3d_Shader,
    mesh:     k2.R3d_Mesh,
    buffer:   k2.R3d_Instance_Buffer,
    capacity: int,
    uploaded: int,  // bytes the last draw copied to the GPU
    stale:    bool, // a sorted draw used the buffer: it no longer holds the ring, the next ring draw copies all of it
}

// Makes the shader, the quad and the instance buffer for a ring of `capacity` particles. False when the shader did not compile (or the layer
// was not started).
DrawerInit :: proc(d: ^Drawer, capacity: int) -> bool {
    d^ = {}
    glsl, _ := strings.replace(PARTICLE_KARL2D_GLSL, "//PARTICLE_VERTEX", gp.PARTICLE_GLSL, 1, context.temp_allocator)
    glsl, _ = strings.replace(glsl, "//PARTICLE_DEPTH", gp.PARTICLE_DEPTH_GLSL, 1, context.temp_allocator)
    hlsl, _ := strings.replace(PARTICLE_KARL2D_HLSL, "//PARTICLE_DEPTH", PARTICLE_DEPTH_HLSL, 1, context.temp_allocator)
    shader, shader_ok := k2.r3d_shader_create({glsl = glsl, hlsl = hlsl})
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
    if d.stale {
        d.stale = false
        if s.high_water > 0 {
            k2.r3d_instance_buffer_update(d.buffer, 0, &s.particles[0], s.high_water)
            d.uploaded = s.high_water * gp.PARTICLE_BYTES
        }
        gp.ParticleSystemClean(s)
        return
    }
    runs, count := gp.ParticleSystemDirty(s)
    for run in runs[:count] {
        k2.r3d_instance_buffer_update(d.buffer, run[0], &s.particles[run[0]], run[1])
        d.uploaded += run[1] * gp.PARTICLE_BYTES
    }
    gp.ParticleSystemClean(s)
}

// Uploads what changed and draws the system with `atlas` (`nearest`: pixel art sprites keep hard edges). `scene`: soft particles against
// that depth (see SceneDepth). Nothing is drawn when nothing lives.
DrawerDraw :: proc(d: ^Drawer, s: ^gp.ParticleSystem, atlas: k2.Texture, nearest: bool = false, scene: SceneDepth = {}) {
    DrawerUpload(d, s)
    drawInstances(d, s.time, gp.ParticleSystemDrawCount(s), atlas, nearest, scene)
}

// Draws `sorted` (`b.sorted[:count]` after `ParticleSystemSort(s, ...)`, back to front) instead of the ring: they are copied into the
// buffer from its first slot every frame, so the cost grows with what lives (61 MB of copy at 500 000; a few thousand smoke sprites are
// cheap). The ring's dirty runs are dropped; a later DrawerDraw of the ring copies the whole ring once.
DrawerDrawSorted :: proc(d: ^Drawer, s: ^gp.ParticleSystem, sorted: []gp.GpuParticle, atlas: k2.Texture, nearest: bool = false, scene: SceneDepth = {}) {
    assert(len(sorted) <= d.capacity)
    d.uploaded = 0
    if len(sorted) > 0 {
        k2.r3d_instance_buffer_update(d.buffer, 0, &sorted[0], len(sorted))
        d.uploaded = len(sorted) * gp.PARTICLE_BYTES
    }
    gp.ParticleSystemClean(s)
    d.stale = true
    drawInstances(d, s.time, len(sorted), atlas, nearest, scene)
}

@(private)
drawInstances :: proc(d: ^Drawer, time: f32, count: int, atlas: k2.Texture, nearest: bool, scene: SceneDepth) {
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
    material.user[0] = {time, 0, 0, 0}
    if scene.texture != k2.TEXTURE_NONE {
        material.emissive_map = scene.texture
        material.user[1] = {max(scene.far, 1e-6), scene.softness, 1, scene.thickness}
    }
    k2.r3d_draw_buffer(d.mesh, material, d.buffer, count)
}

// The depth shader of soft particles, for the materials of the opaque scene in its depth pass (`DepthMaterial`). Destroy it with
// r3d_shader_destroy. False when it did not compile (or the layer was not started).
DepthShaderCreate :: proc() -> (k2.R3d_Shader, bool) {
    glsl, _ := strings.replace(DEPTH_KARL2D_GLSL, "//PARTICLE_DEPTH", gp.PARTICLE_DEPTH_GLSL, 1, context.temp_allocator)
    hlsl, _ := strings.replace(DEPTH_KARL2D_HLSL, "//PARTICLE_DEPTH", PARTICLE_DEPTH_HLSL, 1, context.temp_allocator)
    return k2.r3d_shader_create({glsl = glsl, hlsl = hlsl})
}

// A material that writes the depth along the view direction, packed in the range `far`, for drawing the opaque scene into a depth texture
DepthMaterial :: proc(shader: k2.R3d_Shader, far: f32) -> k2.R3d_Material {
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = shader
    material.unlit = true
    material.user[0] = {far, 0, 0, 0}
    return material
}
