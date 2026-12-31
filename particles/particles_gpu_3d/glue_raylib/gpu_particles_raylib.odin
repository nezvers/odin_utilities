package gpu_particles_raylib

// Draws a `gpu_particles.ParticleSystem` with raylib in ONE instanced draw call: a vertex array of its own (four corners of a quad and six
// indices, so a particle runs the vertex shader four times, not six; then the
// particles as per instance attributes t0..t7 of a buffer that lives on the GPU as long as the drawer). Only what was spawned, moved or killed
// since the last frame is copied into that buffer (`DrawerUpload`, the dirty runs of the ring), so a frame of a steady effect uploads a
// few kilobytes whatever the number of particles. The vertex shader is `particle_vertex` of the core package.
//
// Blend: premultiplied alpha, so every particle chooses its own mix of alpha over and added light (`SpawnParams.additive`) in the same draw.
// Depth: tested against the scene, not written. Ring order unless sorted (DrawerDrawSorted: the same buffer read through a list of slots
// as a GL texture buffer, which rlgl does not wrap: texture_buffers.odin): a soft sprite rarely
// shows the order; additive light never does.
// Soft particles: give `DrawerDraw` a `SceneDepth`, the opaque scene drawn a second time into a render texture of the picture's size with
// the depth shader of this glue (`DepthShaderLoad`, `DepthShaderBegin` for raylib's shapes or `.shader` on a model's materials); a sprite
// then fades out where it comes near that scene instead of being cut by it.

import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"
import "core:strings"
import gp ".."
import rsh "../../../rendering/shaders"
import rr "../../../rendering/glue_raylib"

VERTEX_HEAD :: `#version 330
layout(location = 0) in vec2 corner;
layout(location = 1) in vec4 a0;   // the particle of this instance's slot (the ring as vertex attributes)
layout(location = 2) in vec4 a1;
layout(location = 3) in vec4 a2;
layout(location = 4) in vec4 a3;
layout(location = 5) in vec4 a4;
layout(location = 6) in vec4 a5;
layout(location = 7) in vec4 a6;
layout(location = 8) in vec4 a7;
#ifdef SORTED
uniform samplerBuffer ring;   // the same buffer as eight RGBA32F texels a particle: instance i is the particle in slot order[i]
uniform samplerBuffer order;  // R32F: the slots back to front
#endif
uniform mat4 viewProj;
uniform vec4 timeNow;   // x = system time
uniform vec3 camRight;
uniform vec3 camUp;
uniform vec3 camPos;
uniform vec4 soft;          // as in the fragment shader: w = thickness, the quad goes to the puff's near face
uniform sampler2D atlas;    // also read here: the curve rows (texelFetch)
uniform vec4 curves;        // xy = the pixel of the first curve row in the atlas, zw = the pixel of the trim table
out vec2 fragUv;
out vec4 fragColour;
flat out float fragAdditive;
out float fragDepth;        // along the view direction (clip w), for the soft fade
out float fragShadow;       // the sun's visibility at the particle (1 without shadows)
uniform vec4 sunShadow;     // xyz = toward the sun, w = 1 when the sun's shadow is read
flat out float fragSoft;    // 0 for GROUND facing: a decal lies on the surface and would fade away
out vec2 fragCorner;        // the quad position and the sprite's size: the depth of its puff (particle_soft_reach)
flat out float fragSize;
`

VERTEX_MAIN :: `
void main() {
    vec4 t0 = a0; vec4 t1 = a1; vec4 t2 = a2; vec4 t3 = a3; vec4 t4 = a4; vec4 t5 = a5; vec4 t6 = a6; vec4 t7 = a7;
#ifdef SORTED
    int base = int(texelFetch(order, gl_InstanceID).r) * 8;
    t0 = texelFetch(ring, base); t1 = texelFetch(ring, base + 1); t2 = texelFetch(ring, base + 2); t3 = texelFetch(ring, base + 3);
    t4 = texelFetch(ring, base + 4); t5 = texelFetch(ring, base + 5); t6 = texelFetch(ring, base + 6); t7 = texelFetch(ring, base + 7);
#endif
    vec3 world;
    float size;
    float facing;
    vec2 quad = corner;
    if (!particle_vertex(t0, t1, t2, t3, t4, t5, t6, t7, timeNow.x, quad, camRight, camUp, camPos, atlas, curves, world, fragUv, fragColour, fragAdditive, size, facing)) {
        gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
        return;
    }
    gl_Position = viewProj * vec4(world, 1.0);
    fragDepth = gl_Position.w;
    // read per vertex: a puff's four corners blend a soft edge, and the kernel is not paid per fragment
    fragShadow = sunShadow.w > 0.5 ? r_shadow(world, camPos, sunShadow.xyz, 1.0) : 1.0;
    fragSoft = facing > 1.5 ? 0.0 : 1.0;
    fragSize = size;
    fragCorner = quad;
    if (soft.z > 0.5 && fragSoft > 0.5 && soft.w > 0.0) {
        float push = particle_soft_push(fragDepth, soft.w * 0.5 * fragSize);
        gl_Position = viewProj * vec4(camPos + (world - camPos) * push, 1.0);
    }
}
`

// premultiplied: rgb carries its own alpha, the alpha says how much of what is behind is covered (0 for pure added light)
FRAGMENT_HEAD :: `#version 330
in vec2 fragUv;
in vec4 fragColour;
flat in float fragAdditive;
in float fragDepth;
in float fragShadow;
flat in float fragSoft;
in vec2 fragCorner;
flat in float fragSize;
uniform sampler2D atlas;
uniform sampler2D sceneDepth;
uniform vec4 soft;          // x = far of the packed depth, y = softness, z = 1 when there is a scene depth (2: the half pass, see HalfPass; 3: a linear view depth, SceneDepth.view_depth; 4: both, see HookHalf), w = thickness
uniform float castCut;      // over 0: a shadow cascade is drawn, only what is this opaque casts
uniform vec3 sunPart;       // the share of particleLight that is the sun's: the shadow takes it away
uniform vec4 particleLight; // w: 0 display colours, 1 linear light (a float target tone mapped after the draw), 2 linear and lit by xyz (particle_light)
out vec4 finalColor;
`

FRAGMENT_MAIN :: `
void main() {
    vec4 c = texture(atlas, fragUv) * fragColour;
    if (soft.z > 0.5) {
        float scene = particle_scene_depth(texelFetch(sceneDepth, ivec2(gl_FragCoord.xy), 0), soft.z > 2.5 ? 3.0 : 1.0, soft.x);
        // the half pass has no depth buffer of the scene: what the fade does not hide is tested here
        if ((abs(soft.z - 2.0) < 0.5 || soft.z > 3.5) && (fragSoft < 0.5 || soft.y <= 0.0) && r_half_hidden(scene, fragDepth)) discard;
        if (fragSoft > 0.5) {
            c.a *= particle_soft_fade(scene, fragDepth, particle_soft_reach(fragSize, soft.w, fragCorner), soft.y);
        }
    }
    if (c.a < 1.0 / 255.0) discard;
    if (castCut > 0.0 && c.a * (1.0 - fragAdditive) < castCut) discard;
    vec3 rgb = particle_light(c.rgb, particleLight.w, particleLight.xyz - sunPart * (1.0 - fragShadow), fragAdditive);
    finalColor = vec4(rgb * c.a, c.a * (1.0 - fragAdditive));
}
`

// The opaque scene's depth for soft particles: draw what hides particles with it into a render texture cleared white (`DepthClear`)
DEPTH_VERTEX :: `#version 330
in vec3 vertexPosition;
uniform mat4 mvp;
out float depth;
void main() {
    gl_Position = mvp * vec4(vertexPosition, 1.0);
    depth = gl_Position.w;
}
`

DEPTH_FRAGMENT_HEAD :: `#version 330
in float depth;
uniform float far;
out vec4 finalColor;
`

DEPTH_FRAGMENT_MAIN :: `
void main() {
    finalColor = vec4(particle_depth_pack(depth, far), 1.0);
}
`

// What the particles fade against: `texture` is a depth texture made with the depth shader (the size of the picture), `far` the range
// that shader packed, `softness` how far in front of the scene (world units) a sprite starts to fade, `thickness` how deep a sprite's puff
// is as a share of its width (0 a flat card, 1 a ball: see gp.ParticleSoftFade). A zero texture is no soft fade. `half`: the draw goes
// into a HalfPass (`HalfPassScene` fills this in), the texture is its half depth and the shader does the depth test. `view_depth`: the
// texture holds the view depth itself in r (rendering's scene drawer, `SceneDepthFromHook`), not packed. `linear_light`: the target is a
// float one that is tone mapped after the draw, so the colours are written as linear light; there `light` (not zero) lights the blended
// part of each particle (`rscene.FrameDiffuseLight`: the sun and the sky on a puff), the additive part stays emitted light.
SceneDepth :: struct {
    texture:      rl.Texture2D,
    far:          f32,
    softness:     f32,
    thickness:    f32,
    half:         bool,
    view_depth:   bool,
    linear_light: bool,
    light:        [3]f32,
    // the sun's shadow on the blended light (`SceneDepthFromHook` with `sun`): `light` minus `sun` times the shadow at each particle
    sun:          [3]f32,
    sun_dir:      [3]f32,
    ibl:          u32,
    shadow_map:   u32,
    receive:      bool,
    // a shadow cascade (`SceneCastFromHook`): only the particles at least `cast_cutoff` opaque are drawn, placed by `cast_matrix`, depth only
    casting:      bool,
    cast_cutoff:  f32,
    cast_matrix:  rl.Matrix,
}

// What the particles fade against and write in the TRANSPARENT stage of rendering's scene drawer (`rr.SceneInputs.hook`, with `depth`
// asked for): its linear view depth and, with its float target, linear light lit by `light` (`rscene.FrameDiffuseLight` of the frame;
// zero: unlit). No soft fade when the frame made no depth.
SceneDepthFromHook :: proc(view: rr.SceneHookView, softness, thickness: f32, light: [3]f32 = {}, sun: [3]f32 = {}) -> SceneDepth {
    texture: rl.Texture2D = {id = view.depth, width = i32(view.width), height = i32(view.height), mipmaps = 1, format = .UNCOMPRESSED_R32}
    receive: bool = sun != {} && view.shadow_count > 0 && view.ibl != 0 && view.shadow != 0
    return {
        texture = texture, far = view.frame.far, softness = softness, thickness = thickness, view_depth = true, linear_light = view.linear, light = light,
        sun = sun, sun_dir = view.frame.sun_dir, ibl = view.ibl, shadow_map = view.shadow, receive = receive,
    }
}

// What the particles draw in the SHADOW stage of rendering's scene drawer (`rr.SceneInputs.hook`): the cascade of `view`, the blended particles
// whose alpha is at least `cutoff` (smoke at 0.4 casts its core; additive ones such as fire cast nothing), billboards facing the camera.
SceneCastFromHook :: proc(view: rr.SceneHookView, cutoff: f32) -> SceneDepth {
    // a light's view (`.LIGHT_SHADOW`) is a perspective matrix that already gives clip and depth
    if view.stage == .LIGHT_SHADOW { return {casting = true, cast_cutoff = cutoff, cast_matrix = rl.Matrix(view.light_clip)} }
    r0, r1, r2 := view.light[0], view.light[1], view.light[2]
    // the rows as the shapes' casters take them: clip xy = r0, r1 . world, depth 2 z - 1
    m: matrix[4, 4]f32 = {
        r0.x, r0.y, r0.z, r0.w,
        r1.x, r1.y, r1.z, r1.w,
        2 * r2.x, 2 * r2.y, 2 * r2.z, 2 * r2.w - 1,
        0, 0, 0, 1,
    }
    return {casting = true, cast_cutoff = cutoff, cast_matrix = rl.Matrix(m)}
}

DepthShader :: struct {
    shader: rl.Shader,
    far:    i32,
}

// Compiles the depth shader. False when it did not compile.
DepthShaderLoad :: proc() -> (d: DepthShader, ok: bool) {
    fragment: cstring = strings.clone_to_cstring(strings.concatenate({DEPTH_FRAGMENT_HEAD, gp.PARTICLE_DEPTH_GLSL, DEPTH_FRAGMENT_MAIN}, context.temp_allocator), context.temp_allocator)
    d.shader = rl.LoadShaderFromMemory(DEPTH_VERTEX, fragment)
    if d.shader.id == 0 || d.shader.id == rlgl.GetShaderIdDefault() {
        return {}, false
    }
    d.far = rl.GetShaderLocation(d.shader, "far")
    return d, true
}

DepthShaderUnload :: proc(d: ^DepthShader) {
    if d.shader.id != 0 { rl.UnloadShader(d.shader) }
    d^ = {}
}

// Sets the range and starts raylib's shader mode, for its shapes (DrawCube, DrawPlane ...); a model takes `d.shader` on its materials and
// `DepthShaderSetFar`. End with rl.EndShaderMode.
DepthShaderBegin :: proc(d: DepthShader, far: f32) {
    DepthShaderSetFar(d, far)
    rl.BeginShaderMode(d.shader)
}

DepthShaderSetFar :: proc(d: DepthShader, far: f32) {
    far_value: f32 = far
    rl.SetShaderValue(d.shader, d.far, &far_value, .FLOAT)
}

// The mode of `particle_light`: 0 display colours, 1 linear light, 2 linear and lit
@(private)
particleLightMode :: proc(linear: bool, light: [3]f32) -> f32 {
    if !linear { return 0 }
    return 2 if light != {} else 1
}

// The clear of a depth texture: white is `far`, nothing in front
DEPTH_CLEAR :: rl.Color{255, 255, 255, 255}

// The particle shader and its uniforms. The sorted draw has a program of its own: a branch on a uniform for it cost the ring's vertex
// shader 0.12 ms at 500 000 (TINY row of PARTICLES_MEASURE, 0.46 to 0.58 ms) although it was never taken.
ParticleProgram :: struct {
    shader: rl.Shader,
    view_proj, time_now, cam_right, cam_up, cam_pos, atlas, scene_depth, soft, ring, order_sampler, curves, light, sun_shadow, sun_part, cast_cut, ibl, shadow_map: i32,
}

Drawer :: struct {
    program:        ParticleProgram, // the ring in slot order, its particles as vertex attributes
    sorted_program: ParticleProgram, // SORTED: the ring read through the order
    quad:         rr.InstanceShape,  // the four corners and two triangles, t0..t7 of the ring at locations 1..8 (rendering's instanced drawing)
    instances:    rr.InstanceBuffer, // the particles, `capacity` of them
    order:        u32, // vertex buffer of the slots of a sorted draw (f32), `capacity` of them
    ring_view:    u32, // texture buffer views of `instances` (RGBA32F) and `order` (R32F), for the sorted draw's texelFetch
    order_view:   u32,
    capacity:     int,
    uploaded:     int,  // bytes copied by the last DrawerUpload
    timer:        GpuTimer, // GPU time of the draws, see DrawerGpuMs
}

// The GPU time of a recent particle draw in ms (the newest whose result the driver has, a few frames old), without waiting for the GPU:
// the number to give ParticleBudgetUpdate. False before the first result and where there are no timer queries (the web).
DrawerGpuMs :: proc(d: ^Drawer) -> (ms: f32, ok: bool) {
    return gpuTimerPoll(&d.timer)
}

// Makes the shader and the GPU buffer for a system of `capacity` particles (the length of its ring). False when the shader did not compile.
DrawerInit :: proc(d: ^Drawer, capacity: int) -> bool {
    assert(capacity > 0)
    d^ = {}
    if !programLoad(&d.program, false) || !programLoad(&d.sorted_program, true) {
        DrawerUnload(d)
        return false
    }
    d.capacity = capacity

    corners: [8]f32 = {-1, -1, 1, -1, 1, 1, -1, 1}
    indices: [6]u16 = {0, 1, 2, 0, 2, 3}
    // the ring starts all dead (zero lifetime), uploaded as zeros once
    zeros: []gp.GpuParticle = make([]gp.GpuParticle, capacity, context.temp_allocator)
    if !rr.InstanceBufferLoad(&d.instances, capacity, gp.PARTICLE_BYTES, 8, raw_data(zeros)) || !rr.InstanceShapeLoad(&d.quad, &d.instances, corners[:], 2, indices[:]) {
        DrawerUnload(d)
        return false
    }
    d.order = rlgl.LoadVertexBuffer(nil, i32(capacity * size_of(f32)), true)

    views_ok: bool
    d.ring_view, d.order_view, views_ok = textureBuffersMake(d.instances.buffer, d.order, capacity)
    if !views_ok {
        DrawerUnload(d)
        return false
    }
    // after textureBuffersMake, which loads the GL procedures; without queries the drawer still draws, DrawerGpuMs answers false
    _ = gpuTimerMake(&d.timer)
    return true
}

DrawerUnload :: proc(d: ^Drawer) {
    rr.InstanceShapeUnload(&d.quad)
    rr.InstanceBufferUnload(&d.instances)
    if d.order != 0 { rlgl.UnloadVertexBuffer(d.order) }
    if d.ring_view != 0 {
        textureBuffersDelete(d.ring_view, d.order_view)
        gpuTimerDelete(&d.timer)
    }
    for p in ([2]^ParticleProgram{&d.program, &d.sorted_program}) {
        if p.shader.id != 0 && p.shader.id != rlgl.GetShaderIdDefault() {
            rl.UnloadShader(p.shader)
        }
    }
    d^ = {}
}

@(private)
programLoad :: proc(p: ^ParticleProgram, sorted: bool) -> bool {
    // the define goes right after the #version line, which has to be first
    head: string = VERTEX_HEAD
    newline: int = strings.index_byte(head, '\n') + 1
    vertex: cstring = strings.clone_to_cstring(strings.concatenate({head[:newline], "#define SORTED\n" if sorted else "", head[newline:], rr.SCENE_HOOK_SHADOW_VERTEX_GLSL, gp.PARTICLE_GLSL, gp.PARTICLE_DEPTH_GLSL, VERTEX_MAIN},
        context.temp_allocator), context.temp_allocator)
    // raylib's own loader: the Windows library does not export rlLoadShaderCode
    fragment: cstring = strings.clone_to_cstring(strings.concatenate({FRAGMENT_HEAD, gp.PARTICLE_DEPTH_GLSL, rsh.HALF_GLSL, FRAGMENT_MAIN}, context.temp_allocator), context.temp_allocator)
    p.shader = rl.LoadShaderFromMemory(vertex, fragment)
    if p.shader.id == 0 || p.shader.id == rlgl.GetShaderIdDefault() {
        return false
    }
    p.view_proj = rl.GetShaderLocation(p.shader, "viewProj")
    p.time_now = rl.GetShaderLocation(p.shader, "timeNow")
    p.cam_right = rl.GetShaderLocation(p.shader, "camRight")
    p.cam_up = rl.GetShaderLocation(p.shader, "camUp")
    p.cam_pos = rl.GetShaderLocation(p.shader, "camPos")
    p.atlas = rl.GetShaderLocation(p.shader, "atlas")
    p.scene_depth = rl.GetShaderLocation(p.shader, "sceneDepth")
    p.soft = rl.GetShaderLocation(p.shader, "soft")
    p.light = rl.GetShaderLocation(p.shader, "particleLight")
    p.sun_shadow = rl.GetShaderLocation(p.shader, "sunShadow")
    p.sun_part = rl.GetShaderLocation(p.shader, "sunPart")
    p.cast_cut = rl.GetShaderLocation(p.shader, "castCut")
    p.ibl = rl.GetShaderLocation(p.shader, "u_ibl")
    p.shadow_map = rl.GetShaderLocation(p.shader, "u_shadow")
    p.curves = rl.GetShaderLocation(p.shader, "curves")
    p.ring = rl.GetShaderLocation(p.shader, "ring")
    p.order_sampler = rl.GetShaderLocation(p.shader, "order")
    return true
}

// Copies what changed in the system's ring since the last call into the GPU buffer, and marks it clean.
DrawerUpload :: proc(d: ^Drawer, s: ^gp.ParticleSystem) {
    assert(len(s.particles) == d.capacity, "the drawer was made for another ring size")
    d.uploaded = 0
    runs, count := gp.ParticleSystemDirty(s)
    for run in runs[:count] {
        bytes: int = run[1] * gp.PARTICLE_BYTES
        rr.InstanceBufferUpdate(&d.instances, &s.particles[run[0]], run[0], run[1])
        d.uploaded += bytes
    }
    gp.ParticleSystemClean(s)
}

// Uploads what changed and draws the system with `atlas`, inside BeginMode3D (it takes raylib's camera from the current matrices).
// `scene`: soft particles against that depth (see SceneDepth). Nothing is drawn when nothing lives.
DrawerDraw :: proc(d: ^Drawer, s: ^gp.ParticleSystem, atlas: rl.Texture2D, scene: SceneDepth = {}) {
    DrawerUpload(d, s)
    ranges, count := gp.ParticleSystemDrawRanges(s)
    drawInstances(d, s, ranges[:count], atlas, scene, false)
}

// Draws the ring back to front: `order` is `b.order[:count]` after `ParticleSystemSortOrder(s, ...)`, the slots farthest first. Only
// they are copied (4 bytes a particle: 2 MB at 500 000), and the vertex shader reads the ring's buffer through them as a texture buffer;
// the ring uploads its spawns as in DrawerDraw, so switching between sorted and unsorted draws costs nothing.
DrawerDrawSorted :: proc(d: ^Drawer, s: ^gp.ParticleSystem, order: []f32, atlas: rl.Texture2D, scene: SceneDepth = {}) {
    assert(len(order) <= d.capacity)
    DrawerUpload(d, s)
    if len(order) > 0 {
        bytes: int = len(order) * size_of(f32)
        rlgl.UpdateVertexBuffer(d.order, &order[0], i32(bytes), 0)
        d.uploaded += bytes
    }
    drawInstances(d, s, {{0, len(order)}}, atlas, scene, true)
}

// `ranges`: runs of the ring (first, count), one draw each with the instance attributes pointed at the first slot; sorted: one run of the order.
@(private)
drawInstances :: proc(d: ^Drawer, s: ^gp.ParticleSystem, ranges: [][2]int, atlas: rl.Texture2D, scene: SceneDepth, sorted: bool) {
    if len(ranges) == 0 || ranges[0][1] == 0 {
        return
    }
    rlgl.DrawRenderBatchActive()
    view: rl.Matrix = rlgl.GetMatrixModelview()
    view_proj: rl.Matrix = scene.cast_matrix if scene.casting else rlgl.GetMatrixProjection() * view
    right: [3]f32 = {view[0, 0], view[0, 1], view[0, 2]}
    up: [3]f32 = {view[1, 0], view[1, 1], view[1, 2]}
    back: [3]f32 = {view[2, 0], view[2, 1], view[2, 2]}
    eye: [3]f32 = -(right * view[0, 3] + up * view[1, 3] + back * view[2, 3])
    time_now: [4]f32 = {s.time, 0, 0, 0}
    curves: [4]f32 = {s.curves.origin.x, s.curves.origin.y, s.curves.trim_origin.x, s.curves.trim_origin.y}

    rl.BeginBlendMode(.ALPHA_PREMULTIPLY)
    if scene.casting { rlgl.EnableDepthMask() } else { rlgl.DisableDepthMask() }
    rlgl.DisableBackfaceCulling()
    p: ^ParticleProgram = &d.sorted_program if sorted else &d.program
    rlgl.EnableShader(p.shader.id)
    rlgl.SetUniformMatrix(p.view_proj, view_proj)
    rlgl.SetUniform(p.time_now, &time_now, i32(rl.ShaderUniformDataType.VEC4), 1)
    rlgl.SetUniform(p.cam_right, &right, i32(rl.ShaderUniformDataType.VEC3), 1)
    rlgl.SetUniform(p.cam_up, &up, i32(rl.ShaderUniformDataType.VEC3), 1)
    rlgl.SetUniform(p.cam_pos, &eye, i32(rl.ShaderUniformDataType.VEC3), 1)
    // unit 0 by hand: rlSetUniformSampler only binds at raylib's own batch draw, which this draw is not
    unit: i32 = 0
    rlgl.SetUniform(p.atlas, &unit, i32(rl.ShaderUniformDataType.INT), 1)
    form: f32 = 0 if scene.texture.id == 0 else 4 if scene.half && scene.view_depth else 2 if scene.half else 3 if scene.view_depth else 1
    soft: [4]f32 = {max(scene.far, 1e-6), scene.softness, form, scene.thickness}
    rlgl.SetUniform(p.soft, &soft, i32(rl.ShaderUniformDataType.VEC4), 1)
    light: [4]f32 = {scene.light.x, scene.light.y, scene.light.z, particleLightMode(scene.linear_light, scene.light)}
    rlgl.SetUniform(p.light, &light, i32(rl.ShaderUniformDataType.VEC4), 1)
    sun_part: [3]f32 = scene.sun
    sun_shadow: [4]f32 = {scene.sun_dir.x, scene.sun_dir.y, scene.sun_dir.z, 1 if scene.receive else 0}
    cast_cut: f32 = scene.cast_cutoff if scene.casting else 0
    rlgl.SetUniform(p.cast_cut, &cast_cut, i32(rl.ShaderUniformDataType.FLOAT), 1)
    rlgl.SetUniform(p.sun_part, &sun_part, i32(rl.ShaderUniformDataType.VEC3), 1)
    rlgl.SetUniform(p.sun_shadow, &sun_shadow, i32(rl.ShaderUniformDataType.VEC4), 1)
    received: bool = rr.SceneHookShadowBind({ibl = scene.ibl, shadow = scene.shadow_map, shadow_count = 1 if scene.receive else 0}, p.ibl, p.shadow_map)
    defer if received { rr.SceneHookShadowUnbind() }
    rlgl.SetUniform(p.curves, &curves, i32(rl.ShaderUniformDataType.VEC4), 1)
    if scene.texture.id != 0 {
        depth_unit: i32 = 1
        rlgl.SetUniform(p.scene_depth, &depth_unit, i32(rl.ShaderUniformDataType.INT), 1)
        rlgl.ActiveTextureSlot(1)
        rlgl.EnableTexture(scene.texture.id)
    }
    if sorted {
        ring_unit, order_unit: i32 = 2, 3
        rlgl.SetUniform(p.ring, &ring_unit, i32(rl.ShaderUniformDataType.INT), 1)
        rlgl.SetUniform(p.order_sampler, &order_unit, i32(rl.ShaderUniformDataType.INT), 1)
        textureBuffersBind(d.ring_view, d.order_view)
    }
    rlgl.ActiveTextureSlot(0)
    rlgl.EnableTexture(atlas.id)
    // only the draw itself is timed: raylib's batch was flushed above, so none of the scene is in it
    timed: bool = gpuTimerBegin(&d.timer)
    // one draw per run, its rows pointed at the run's first slot (GL ES and WebGL have no base instance)
    for r in ranges { rr.InstanceShapeDraw(&d.quad, r[0], r[1]) }
    if timed { gpuTimerEnd(&d.timer) }
    rlgl.DisableTexture()
    if sorted {
        textureBuffersBind(0, 0)
    }
    if scene.texture.id != 0 {
        rlgl.ActiveTextureSlot(1)
        rlgl.DisableTexture()
        rlgl.ActiveTextureSlot(0)
    }
    rlgl.DisableShader()
    rlgl.EnableBackfaceCulling()
    rlgl.EnableDepthMask()
    rl.EndBlendMode()
}
