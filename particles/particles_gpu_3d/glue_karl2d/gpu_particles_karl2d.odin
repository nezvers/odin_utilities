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
// depth goes through colour, the same on GL, WebGL and D3D11: in r of a float render texture, or packed in 24 bits of an RGBA8 one.

import k2 "../../../karl2d"
import "core:slice"
import "core:strings"
import gp ".."
import rsh "../../../rendering/shaders"
import rk "../../../rendering/glue_karl2d"

PARTICLE_KARL2D_GLSL :: #load("shaders/particle_karl2d.glsl", string)
PARTICLE_KARL2D_HLSL :: #load("shaders/particle_karl2d.hlsl", string)
PARTICLE_DEPTH_HLSL :: #load("shaders/particle_depth.hlsl", string)
DEPTH_KARL2D_GLSL :: #load("shaders/depth_karl2d.glsl", string)
DEPTH_KARL2D_HLSL :: #load("shaders/depth_karl2d.hlsl", string)

// What the particles fade against: `texture` a depth texture made with `DepthMaterial` (the size of the picture), `far` the range given
// to it, `softness` how far in front of the scene (world units) a sprite starts to fade, `thickness` how deep a sprite's puff is as a share
// of its width (0 a flat card, 1 a ball: see gp.ParticleSoftFade). TEXTURE_NONE is no soft fade.
// `float` says the texture is a float render texture (`.RGBA_32_Float`) whose materials were made with `DepthMaterial(..., float = true)`:
// the depth is stored in r as a share of `far`, not packed in 24 bits of rgb. `half`: the draw goes into a HalfPass (`HalfPassScene` fills
// this in), the texture is its half depth and the shader does the depth test. `view_depth`: the texture holds the view depth itself in r,
// 0 the sky (rendering's scene drawer, `SceneDepthFromHook`). `linear_light`: the target is a float one that is tone mapped after the
// draw, so the colours are written as linear light; there `light` (not zero) lights the blended part of each particle
// (`rscene.FrameDiffuseLight`: the sun and the sky on a puff), the additive part stays emitted light.
SceneDepth :: struct {
    texture:      k2.Texture,
    far:          f32,
    softness:     f32,
    thickness:    f32,
    float:        bool,
    half:         bool,
    view_depth:   bool,
    linear_light: bool,
    light:        [3]f32,
    // the sun's part of `light` (`rscene.FrameSunDiffuse`) and whether the layer's sun shadow takes it away (`SceneDepthFromHook`: when `sun` is
    // given and the environment has shadows); the shader looks the shadow up with the layer's own `r3d_sun_shadow`
    sun:          [3]f32,
    receive:      bool,
    // a shadow cascade (`SceneCastFromHook`): the blended particles at least `cast_cutoff` opaque write depth, the layer's camera is the light
    casting:      bool,
    cast_cutoff:  f32,
    light_tile:   [4]f32,   // over zero in w: the cast is into a light's view and tile (`SceneCastFromHook` with the stage LIGHT_SHADOW): origin x and y, atlas width and height
}

// What the particles fade against and write in the TRANSPARENT stage of rendering's scene drawer (`rk.SceneInputs.hook`, with `depth`
// asked for): its linear view depth and, with its float target, linear light lit by `light` (`rscene.FrameDiffuseLight` of the frame;
// zero: unlit). No soft fade when the frame made no depth.
SceneDepthFromHook :: proc(view: rk.SceneHookView, softness, thickness: f32, light: [3]f32 = {}, sun: [3]f32 = {}) -> SceneDepth {
    return {
        texture = view.depth, far = view.frame.far, softness = softness, thickness = thickness, view_depth = true, linear_light = view.linear, light = light,
        sun = sun, receive = sun != {} && light != {} && view.linear && view.environment.shadow.mode != .Off,
    }
}

// What the particles draw in the `.SHADOW` stage of rendering's scene drawer (`rk.SceneInputs.hook`), inside the layer's shadow pass: the blended
// particles whose alpha is at least `cutoff` (smoke at 0.4 casts its core; additive ones such as fire cast nothing), billboards facing the light.
SceneCastFromHook :: proc(view: rk.SceneHookView, cutoff: f32) -> SceneDepth {
    if view.stage == .LIGHT_SHADOW { return {casting = true, cast_cutoff = cutoff, light_tile = view.light_tile} }
    return {casting = true, cast_cutoff = cutoff}
}

// The clear of a depth texture: white is `far`, nothing in front
DEPTH_CLEAR :: k2.Color{255, 255, 255, 255}

#assert(size_of(gp.GpuParticle) == size_of(k2.R3d_Instance))

Drawer :: struct {
    shader:   k2.R3d_Shader,
    mesh:     k2.R3d_Mesh,
    buffer:   k2.R3d_Instance_Buffer,
    order:    k2.Texture, // the slots of a sorted draw, back to front: R32F, ORDER_WIDTH a row (the material's occlusion map)
    capacity: int,
    uploaded: int,  // bytes the last draw copied to the GPU
    // the layer has one timer for everything (r3d_timer_*): a second drawer in the same frame sets this, so DrawerGpuMs keeps meaning
    // the first drawer's draw
    untimed:  bool,
}

ORDER_WIDTH :: 1024

// Makes the shader, the quad and the instance buffer for a ring of `capacity` particles. False when the shader did not compile (or the layer
// was not started).
DrawerInit :: proc(d: ^Drawer, capacity: int) -> bool {
    d^ = {}
    glsl, _ := strings.replace(PARTICLE_KARL2D_GLSL, "//PARTICLE_VERTEX", gp.PARTICLE_GLSL, 1, context.temp_allocator)
    glsl, _ = strings.replace(glsl, "//PARTICLE_DEPTH", gp.PARTICLE_DEPTH_GLSL, 1, context.temp_allocator)
    glsl, _ = strings.replace(glsl, "//PARTICLE_HALF", rsh.HALF_GLSL, 1, context.temp_allocator)
    hlsl, _ := strings.replace(PARTICLE_KARL2D_HLSL, "//PARTICLE_DEPTH", PARTICLE_DEPTH_HLSL, 1, context.temp_allocator)
    hlsl, _ = strings.replace(hlsl, "//PARTICLE_HALF", rsh.HALF_HLSL, 1, context.temp_allocator)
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
    order, order_ok := k2.create_texture(ORDER_WIDTH, (capacity + ORDER_WIDTH - 1) / ORDER_WIDTH, .R_32_Float)
    if !order_ok {
        k2.r3d_instance_buffer_destroy(buffer)
        k2.r3d_mesh_destroy(mesh)
        k2.r3d_shader_destroy(shader)
        return false
    }
    d^ = {shader = shader, mesh = mesh, buffer = buffer, order = order, capacity = capacity}
    return true
}

DrawerUnload :: proc(d: ^Drawer) {
    if d.order != k2.TEXTURE_NONE {
        k2.destroy_texture(d.order)
    }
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

// The GPU time of a recent particle draw in ms (the newest whose result the driver has, a few frames old), without waiting for the GPU:
// the number to give ParticleBudgetUpdate. The layer has one timer: another user of `r3d_timer_begin` in the same frames mixes in. False
// before the first result and where the backend has no timer queries (WebGL).
DrawerGpuMs :: proc(d: ^Drawer) -> (ms: f32, ok: bool) {
    return k2.r3d_timer_read()
}

// Uploads what changed and draws the system with `atlas` (`nearest`: pixel art sprites keep hard edges). `scene`: soft particles against
// that depth (see SceneDepth). Nothing is drawn when nothing lives.
DrawerDraw :: proc(d: ^Drawer, s: ^gp.ParticleSystem, atlas: k2.Texture, nearest: bool = false, scene: SceneDepth = {}) {
    DrawerUpload(d, s)
    ranges, count := gp.ParticleSystemDrawRanges(s)
    drawInstances(d, s, ranges[:count], atlas, nearest, scene, false)
}

// Draws the ring back to front: `order` is `b.order[:count]` after `ParticleSystemSortOrder(s, ...)`, the slots farthest first. Only
// they are copied (4 bytes a particle: 2 MB at 500 000) into the order texture, and the vertex shader reads the ring through them; the
// ring uploads its spawns as in DrawerDraw, so switching between sorted and unsorted draws costs nothing.
DrawerDrawSorted :: proc(d: ^Drawer, s: ^gp.ParticleSystem, order: []f32, atlas: k2.Texture, nearest: bool = false, scene: SceneDepth = {}) {
    assert(len(order) <= d.capacity)
    DrawerUpload(d, s)
    rows: int = len(order) / ORDER_WIDTH
    if rows > 0 {
        k2.update_texture(d.order, slice.to_bytes(order[:rows * ORDER_WIDTH]), {0, 0, ORDER_WIDTH, f32(rows)})
    }
    if rest := len(order) - rows * ORDER_WIDTH; rest > 0 {
        k2.update_texture(d.order, slice.to_bytes(order[rows * ORDER_WIDTH:]), {0, f32(rows), f32(rest), 1})
    }
    d.uploaded += len(order) * size_of(f32)
    drawInstances(d, s, {{0, len(order)}}, atlas, nearest, scene, true)
}

// `ranges`: runs of the ring (first, count), one draw each with the first slot in material.user[2].y; sorted: one run of the order.
@(private)
drawInstances :: proc(d: ^Drawer, s: ^gp.ParticleSystem, ranges: [][2]int, atlas: k2.Texture, nearest: bool, scene: SceneDepth, sorted: bool) {
    if len(ranges) == 0 || ranges[0][1] == 0 {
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
    // yzw: the light of particle_light (its mode in user[2].w)
    material.user[0] = {s.time, scene.light.x, scene.light.y, scene.light.z}
    // the curve rows of the atlas (read in the vertex shader)
    material.user[3] = {s.curves.origin.x, s.curves.origin.y, s.curves.trim_origin.x, s.curves.trim_origin.y}
    if scene.texture != k2.TEXTURE_NONE {
        material.emissive_map = scene.texture
        material.user[1] = {max(scene.far, 1e-6), scene.softness, 3 if scene.view_depth else 2 if scene.float else 1, scene.thickness}
    }
    // mode 3: lit and the sun's part taken away by the shadow (the sun's part rides in the tint, which no custom shader of ours otherwise reads)
    if scene.linear_light { material.user[2].w = (3 if scene.receive else 2) if scene.light != {} else 1 }
    if scene.receive { material.tint = {scene.sun.x, scene.sun.y, scene.sun.z, 1} }
    if scene.casting {
        // the layer drops blended materials from its shadow pass: a cast is an opaque draw that cuts out below the cutoff (mode 4 of the shader)
        material.blend = false
        material.user[1].x = scene.cast_cutoff
        material.user[2].w = 4
        if scene.light_tile.w > 0 {
            // the view of a local light: its tile in user[0].yzw and the atlas height in user[1].y (mode 5 of the shader)
            material.user[0] = {s.time, scene.light_tile.x, scene.light_tile.y, scene.light_tile.z}
            material.user[1].y = scene.light_tile.w
            material.user[2].w = 5
        }
    }
    if sorted {
        material.occlusion_map = d.order
        material.user[2].x = 1
    }
    if scene.half {
        material.user[2].z = 1
        // the half target keeps what the particles cover in its alpha, for the composite
        material.blend_mode = .Premultiplied_Coverage
    }
    // the layer sends a draw inside a scene at once, so the timer holds these draws alone (nothing is timed outside a scene)
    timed: bool = !d.untimed && !scene.casting && k2.r3d_timer_begin()
    for r in ranges {
        if !sorted {
            material.user[2].y = f32(r[0])
        }
        k2.r3d_draw_buffer(d.mesh, material, d.buffer, r[1])
    }
    if timed { k2.r3d_timer_end() }
}

// The depth shader of soft particles, for the materials of the opaque scene in its depth pass (`DepthMaterial`). Destroy it with
// r3d_shader_destroy. False when it did not compile (or the layer was not started).
DepthShaderCreate :: proc() -> (k2.R3d_Shader, bool) {
    glsl, _ := strings.replace(DEPTH_KARL2D_GLSL, "//PARTICLE_DEPTH", gp.PARTICLE_DEPTH_GLSL, 1, context.temp_allocator)
    hlsl, _ := strings.replace(DEPTH_KARL2D_HLSL, "//PARTICLE_DEPTH", PARTICLE_DEPTH_HLSL, 1, context.temp_allocator)
    return k2.r3d_shader_create({glsl = glsl, hlsl = hlsl})
}

// A material that writes the depth along the view direction, packed in the range `far`, for drawing the opaque scene into a depth texture;
// with `float` into r of a float texture as a share of `far` (the clear, white, is `far` either way)
DepthMaterial :: proc(shader: k2.R3d_Shader, far: f32, float: bool = false) -> k2.R3d_Material {
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = shader
    material.unlit = true
    material.user[0] = {far, 1 if float else 0, 0, 0}
    return material
}
