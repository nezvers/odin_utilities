package gpu_particles_2d_karl2d

// Draws a `gpu_particles_2d.ParticleSystem` with the Karl2D fork in ONE draw: Karl2D's 2D drawing has no instancing, so the draw goes through
// the 3D layer (`r3d_draw` with a custom shader, `shaders/particle_2d_karl2d.glsl`, `.hlsl` for D3D11) and the shader places the quads in
// pixels of a 2D `Camera` itself; the layer's 3D camera is not used. The layer's instances are 128 bytes, a 2D particle 96: the drawer keeps
// a copy of the ring as instances (`mirror`, the caller's buffer) and widens only the slots that changed since the last draw, so the CPU work
// per frame is what was spawned. The layer still copies the drawn instances to the GPU every draw.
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
    mirror: []k2.R3d_Instance, // the ring as the layer's instances
}

// Makes the shader and the quad. `mirror` must be as long as the system's ring. False when the shader did not compile (or the layer was not
// started).
DrawerInit :: proc(d: ^Drawer, mirror: []k2.R3d_Instance) -> bool {
    d^ = {}
    glsl, _ := strings.replace(PARTICLE_2D_KARL2D_GLSL, "//PARTICLE_VERTEX_2D", gp.PARTICLE_2D_GLSL, 1, context.temp_allocator)
    shader, shader_ok := k2.r3d_shader_create({glsl = glsl, hlsl = PARTICLE_2D_KARL2D_HLSL})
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
    for &instance in mirror {
        instance = {}
    }
    d^ = {shader = shader, mesh = mesh, mirror = mirror}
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

// One particle as the layer's eight texels: rows 0..4 as they are, then frame data and the tints as floats.
InstanceOf :: proc(p: gp.GpuParticle) -> k2.R3d_Instance {
    instance: k2.R3d_Instance
    instance.row0 = {p.position.x, p.position.y, p.velocity.x, p.velocity.y}
    instance.row1 = {p.acceleration.x, p.acceleration.y, p.drag, p.spawn_time}
    instance.row2 = {p.lifetime, p.rotation, p.spin, p.scale_end}
    instance.tint = {p.scale.x, p.scale.y, p.origin.x, p.origin.y}
    instance.params[0] = p.frame_rect
    instance.params[1] = {f32(p.frame_count), f32(p.frame_columns), p.frame_rate, f32(p.flags)}
    instance.params[2] = {f32(p.color_start.r), f32(p.color_start.g), f32(p.color_start.b), f32(p.color_start.a)} / 255
    instance.params[3] = {f32(p.color_end.r), f32(p.color_end.g), f32(p.color_end.b), f32(p.color_end.a)} / 255
    return instance
}

// Brings the mirror up to date with the slots that changed, and marks the system clean.
DrawerUpdate :: proc(d: ^Drawer, s: ^gp.ParticleSystem) {
    assert(len(d.mirror) == len(s.particles), "the mirror must be as long as the ring")
    runs, count := gp.ParticleSystemDirty(s)
    for run in runs[:count] {
        for slot in run[0] ..< run[0] + run[1] {
            d.mirror[slot] = InstanceOf(s.particles[slot])
        }
    }
    gp.ParticleSystemClean(s)
}

// Draws the system with `atlas` as seen by `camera` into the current target of `target_size` pixels. `snap` > 0 rounds every position to a
// grid of that many world pixels. Nothing is drawn when nothing lives.
DrawerDraw :: proc(d: ^Drawer, s: ^gp.ParticleSystem, atlas: k2.Texture, camera: k2.Camera, target_size: [2]f32, snap: f32 = 0, nearest: bool = true) {
    DrawerUpdate(d, s)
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
    k2.r3d_draw(d.mesh, material, d.mirror[:count])
}
