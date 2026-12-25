package gpu_particles_raylib

// Draws a `gpu_particles.ParticleSystem` with raylib in ONE instanced draw call: a vertex array of its own (four corners of a quad and six
// indices, so a particle runs the vertex shader four times, not six; then the
// particles as per instance attributes t0..t7 of a buffer that lives on the GPU as long as the drawer). Only what was spawned, moved or killed
// since the last frame is copied into that buffer (`DrawerUpload`, the dirty runs of the ring), so a frame of a steady effect uploads a
// few kilobytes whatever the number of particles. The vertex shader is `particle_vertex` of the core package.
//
// Blend: premultiplied alpha, so every particle chooses its own mix of alpha over and added light (`SpawnParams.additive`) in the same draw.
// Depth: tested against the scene, not written. Ring order unless sorted (DrawerDrawSorted): a soft sprite rarely
// shows the order; additive light never does.
// Soft particles: give `DrawerDraw` a `SceneDepth`, the opaque scene drawn a second time into a render texture of the picture's size with
// the depth shader of this glue (`DepthShaderLoad`, `DepthShaderBegin` for raylib's shapes or `.shader` on a model's materials); a sprite
// then fades out where it comes near that scene instead of being cut by it.

import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"
import "core:strings"
import gp ".."

VERTEX_HEAD :: `#version 330
layout(location = 0) in vec2 corner;
layout(location = 1) in vec4 t0;
layout(location = 2) in vec4 t1;
layout(location = 3) in vec4 t2;
layout(location = 4) in vec4 t3;
layout(location = 5) in vec4 t4;
layout(location = 6) in vec4 t5;
layout(location = 7) in vec4 t6;
layout(location = 8) in vec4 t7;
uniform mat4 viewProj;
uniform vec4 timeNow;   // x = system time
uniform vec3 camRight;
uniform vec3 camUp;
uniform vec3 camPos;
uniform vec4 soft;          // as in the fragment shader: w = thickness, the quad goes to the puff's near face
out vec2 fragUv;
out vec4 fragColour;
flat out float fragAdditive;
out float fragDepth;        // along the view direction (clip w), for the soft fade
flat out float fragSoft;    // 0 for GROUND facing: a decal lies on the surface and would fade away
out vec2 fragCorner;        // the quad position and the sprite's size: the depth of its puff (particle_soft_reach)
flat out float fragSize;
`

VERTEX_MAIN :: `
void main() {
    vec3 world;
    if (!particle_vertex(t0, t1, t2, t3, t4, t5, t6, t7, timeNow.x, corner, camRight, camUp, camPos, world, fragUv, fragColour, fragAdditive)) {
        gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
        return;
    }
    gl_Position = viewProj * vec4(world, 1.0);
    fragDepth = gl_Position.w;
    fragSoft = floor(t7.w / 4.0) > 1.5 ? 0.0 : 1.0;
    fragSize = mix(t5.x, t5.y, (timeNow.x - t0.w) / t1.w);
    fragCorner = corner;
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
flat in float fragSoft;
in vec2 fragCorner;
flat in float fragSize;
uniform sampler2D atlas;
uniform sampler2D sceneDepth;
uniform vec4 soft;          // x = far of the packed depth, y = softness, z = 1 when there is a scene depth, w = thickness
out vec4 finalColor;
`

FRAGMENT_MAIN :: `
void main() {
    vec4 c = texture(atlas, fragUv) * fragColour;
    if (soft.z > 0.5 && fragSoft > 0.5) {
        float scene = particle_depth_unpack(texelFetch(sceneDepth, ivec2(gl_FragCoord.xy), 0).rgb, soft.x);
        c.a *= particle_soft_fade(scene, fragDepth, particle_soft_reach(fragSize, soft.w, fragCorner), soft.y);
    }
    if (c.a < 1.0 / 255.0) discard;
    finalColor = vec4(c.rgb * c.a, c.a * (1.0 - fragAdditive));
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
// is as a share of its width (0 a flat card, 1 a ball: see gp.ParticleSoftFade). A zero texture is no soft fade.
SceneDepth :: struct {
    texture:   rl.Texture2D,
    far:       f32,
    softness:  f32,
    thickness: f32,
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

// The clear of a depth texture: white is `far`, nothing in front
DEPTH_CLEAR :: rl.Color{255, 255, 255, 255}

Drawer :: struct {
    shader:       rl.Shader,
    vao:          u32,
    corners:      u32, // vertex buffer of the four corners
    indices:      u32, // the two triangles of the quad
    instances:    u32, // vertex buffer of the particles, `capacity` of them
    capacity:     int,
    view_proj, time_now, cam_right, cam_up, cam_pos, atlas, scene_depth, soft: i32,
    uploaded:     int,  // bytes copied by the last DrawerUpload
    stale:        bool, // a sorted draw used the buffer: it no longer holds the ring, the next ring draw copies all of it
}

// Makes the shader and the GPU buffer for a system of `capacity` particles (the length of its ring). False when the shader did not compile.
DrawerInit :: proc(d: ^Drawer, capacity: int) -> bool {
    assert(capacity > 0)
    d^ = {}
    vertex: cstring = strings.clone_to_cstring(strings.concatenate({VERTEX_HEAD, gp.PARTICLE_GLSL, gp.PARTICLE_DEPTH_GLSL, VERTEX_MAIN}, context.temp_allocator), context.temp_allocator)
    // raylib's own loader: the Windows library does not export rlLoadShaderCode
    fragment: cstring = strings.clone_to_cstring(strings.concatenate({FRAGMENT_HEAD, gp.PARTICLE_DEPTH_GLSL, FRAGMENT_MAIN}, context.temp_allocator), context.temp_allocator)
    d.shader = rl.LoadShaderFromMemory(vertex, fragment)
    if d.shader.id == 0 || d.shader.id == rlgl.GetShaderIdDefault() {
        d^ = {}
        return false
    }
    d.view_proj = rl.GetShaderLocation(d.shader, "viewProj")
    d.time_now = rl.GetShaderLocation(d.shader, "timeNow")
    d.cam_right = rl.GetShaderLocation(d.shader, "camRight")
    d.cam_up = rl.GetShaderLocation(d.shader, "camUp")
    d.cam_pos = rl.GetShaderLocation(d.shader, "camPos")
    d.atlas = rl.GetShaderLocation(d.shader, "atlas")
    d.scene_depth = rl.GetShaderLocation(d.shader, "sceneDepth")
    d.soft = rl.GetShaderLocation(d.shader, "soft")
    d.capacity = capacity

    corners: [8]f32 = {-1, -1, 1, -1, 1, 1, -1, 1}
    indices: [6]u16 = {0, 1, 2, 0, 2, 3}
    d.vao = rlgl.LoadVertexArray()
    rlgl.EnableVertexArray(d.vao)
    d.corners = rlgl.LoadVertexBuffer(&corners, size_of(corners), false)
    // bound while the vertex array is, so it belongs to it
    d.indices = rlgl.LoadVertexBufferElement(&indices, size_of(indices), false)
    rlgl.SetVertexAttribute(0, 2, rlgl.FLOAT, false, 0, 0)
    rlgl.EnableVertexAttribute(0)
    // the ring starts all dead (zero lifetime), uploaded as zeros once
    zeros: []gp.GpuParticle = make([]gp.GpuParticle, capacity, context.temp_allocator)
    d.instances = rlgl.LoadVertexBuffer(raw_data(zeros), i32(capacity * gp.PARTICLE_BYTES), true)
    for k in 0 ..< 8 {
        index: u32 = u32(1 + k)
        rlgl.SetVertexAttribute(index, 4, rlgl.FLOAT, false, gp.PARTICLE_BYTES, i32(k * 16))
        rlgl.EnableVertexAttribute(index)
        rlgl.SetVertexAttributeDivisor(index, 1)
    }
    rlgl.DisableVertexArray()
    return true
}

DrawerUnload :: proc(d: ^Drawer) {
    if d.vao != 0 {
        rlgl.UnloadVertexBuffer(d.corners)
        rlgl.UnloadVertexBuffer(d.indices)
        rlgl.UnloadVertexBuffer(d.instances)
        rlgl.UnloadVertexArray(d.vao)
    }
    if d.shader.id != 0 {
        rl.UnloadShader(d.shader)
    }
    d^ = {}
}

// Copies what changed in the system's ring since the last call into the GPU buffer, and marks it clean.
DrawerUpload :: proc(d: ^Drawer, s: ^gp.ParticleSystem) {
    assert(len(s.particles) == d.capacity, "the drawer was made for another ring size")
    d.uploaded = 0
    if d.stale {
        d.stale = false
        if s.high_water > 0 {
            d.uploaded = s.high_water * gp.PARTICLE_BYTES
            rlgl.UpdateVertexBuffer(d.instances, &s.particles[0], i32(d.uploaded), 0)
        }
        gp.ParticleSystemClean(s)
        return
    }
    runs, count := gp.ParticleSystemDirty(s)
    for run in runs[:count] {
        bytes: int = run[1] * gp.PARTICLE_BYTES
        rlgl.UpdateVertexBuffer(d.instances, &s.particles[run[0]], i32(bytes), i32(run[0] * gp.PARTICLE_BYTES))
        d.uploaded += bytes
    }
    gp.ParticleSystemClean(s)
}

// Uploads what changed and draws the system with `atlas`, inside BeginMode3D (it takes raylib's camera from the current matrices).
// `scene`: soft particles against that depth (see SceneDepth). Nothing is drawn when nothing lives.
DrawerDraw :: proc(d: ^Drawer, s: ^gp.ParticleSystem, atlas: rl.Texture2D, scene: SceneDepth = {}) {
    DrawerUpload(d, s)
    drawInstances(d, s.time, gp.ParticleSystemDrawCount(s), atlas, scene)
}

// Draws `sorted` (`b.sorted[:count]` after `ParticleSystemSort(s, ...)`, back to front) instead of the ring: they are copied into the
// buffer from its first slot every frame, so the cost grows with what lives (61 MB of copy at 500 000; a few thousand smoke sprites are
// cheap). The ring's dirty runs are dropped; a later DrawerDraw of the ring copies the whole ring once.
DrawerDrawSorted :: proc(d: ^Drawer, s: ^gp.ParticleSystem, sorted: []gp.GpuParticle, atlas: rl.Texture2D, scene: SceneDepth = {}) {
    assert(len(sorted) <= d.capacity)
    d.uploaded = 0
    if len(sorted) > 0 {
        d.uploaded = len(sorted) * gp.PARTICLE_BYTES
        rlgl.UpdateVertexBuffer(d.instances, &sorted[0], i32(d.uploaded), 0)
    }
    gp.ParticleSystemClean(s)
    d.stale = true
    drawInstances(d, s.time, len(sorted), atlas, scene)
}

@(private)
drawInstances :: proc(d: ^Drawer, time: f32, count: int, atlas: rl.Texture2D, scene: SceneDepth) {
    if count == 0 {
        return
    }
    rlgl.DrawRenderBatchActive()
    view: rl.Matrix = rlgl.GetMatrixModelview()
    view_proj: rl.Matrix = rlgl.GetMatrixProjection() * view
    right: [3]f32 = {view[0, 0], view[0, 1], view[0, 2]}
    up: [3]f32 = {view[1, 0], view[1, 1], view[1, 2]}
    back: [3]f32 = {view[2, 0], view[2, 1], view[2, 2]}
    eye: [3]f32 = -(right * view[0, 3] + up * view[1, 3] + back * view[2, 3])
    time_now: [4]f32 = {time, 0, 0, 0}

    rl.BeginBlendMode(.ALPHA_PREMULTIPLY)
    rlgl.DisableDepthMask()
    rlgl.DisableBackfaceCulling()
    rlgl.EnableShader(d.shader.id)
    rlgl.SetUniformMatrix(d.view_proj, view_proj)
    rlgl.SetUniform(d.time_now, &time_now, i32(rl.ShaderUniformDataType.VEC4), 1)
    rlgl.SetUniform(d.cam_right, &right, i32(rl.ShaderUniformDataType.VEC3), 1)
    rlgl.SetUniform(d.cam_up, &up, i32(rl.ShaderUniformDataType.VEC3), 1)
    rlgl.SetUniform(d.cam_pos, &eye, i32(rl.ShaderUniformDataType.VEC3), 1)
    // unit 0 by hand: rlSetUniformSampler only binds at raylib's own batch draw, which this draw is not
    unit: i32 = 0
    rlgl.SetUniform(d.atlas, &unit, i32(rl.ShaderUniformDataType.INT), 1)
    soft: [4]f32 = {max(scene.far, 1e-6), scene.softness, 1 if scene.texture.id != 0 else 0, scene.thickness}
    rlgl.SetUniform(d.soft, &soft, i32(rl.ShaderUniformDataType.VEC4), 1)
    if scene.texture.id != 0 {
        depth_unit: i32 = 1
        rlgl.SetUniform(d.scene_depth, &depth_unit, i32(rl.ShaderUniformDataType.INT), 1)
        rlgl.ActiveTextureSlot(1)
        rlgl.EnableTexture(scene.texture.id)
    }
    rlgl.ActiveTextureSlot(0)
    rlgl.EnableTexture(atlas.id)
    rlgl.EnableVertexArray(d.vao)
    // nil: the indices come from the element buffer of the vertex array (u16, as rlgl draws them)
    rlgl.DrawVertexArrayElementsInstanced(0, 6, nil, i32(count))
    rlgl.DisableVertexArray()
    rlgl.DisableTexture()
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
