package gpu_particles_2d_raylib

// Draws a `gpu_particles_2d.ParticleSystem` with raylib in ONE instanced draw call: a vertex array of its own (four corners of a quad and six
// indices: a particle runs the vertex shader four times, not six, 0.76 against 0.52 ms at 500 000 in particles_gpu_3d; then
// the particles as per instance attributes of a buffer that lives on the GPU as long as the drawer). Only the slots written since the last
// frame are copied into that buffer. It draws in the current 2D space: plain drawing, BeginMode2D (any Camera2D: the shader takes raylib's
// current matrices) or a render texture. The vertex shader is `particle_vertex_2d` of the core.

import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"
import "core:strings"
import gp ".."

VERTEX_HEAD :: `#version 330
layout(location = 0) in vec2 corner;
layout(location = 1) in vec4 r0;
layout(location = 2) in vec4 r1;
layout(location = 3) in vec4 r2;
layout(location = 4) in vec4 r3;
layout(location = 5) in vec4 r4;
layout(location = 6) in vec4 r5;
uniform mat4 viewProj;
uniform vec4 params;                     // system time, snap, atlas width, atlas height
uniform float yUp;
uniform sampler2D atlas;                 // also read here: the curve rows (texelFetch)
uniform vec2 curves;                     // the pixel of the first curve row in the atlas
out vec2 fragUv;
out vec4 fragColour;
`

VERTEX_MAIN :: `
void main() {
    vec2 world;
    vec2 atlasPx;
    if (!particle_vertex_2d(r0, r1, r2, r3, r4, r5, params.x, corner, params.y, yUp, atlas, curves, world, atlasPx, fragColour)) {
        gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
        fragUv = vec2(0.0);
        return;
    }
    fragUv = atlasPx / params.zw;
    gl_Position = viewProj * vec4(world, 0.0, 1.0);
}
`

FRAGMENT :: `#version 330
in vec2 fragUv;
in vec4 fragColour;
uniform sampler2D atlas;
out vec4 finalColor;
void main() {
    vec4 c = texture(atlas, fragUv) * fragColour;
    if (c.a < 1.0 / 255.0) discard;
    finalColor = c;
}
`

Drawer :: struct {
    shader:    rl.Shader,
    vao:       u32,
    corners:   u32,
    indices:   u32,
    instances: u32,
    capacity:  int,
    view_proj, params, atlas, y_up, curves: i32,
    uploaded:  int, // bytes copied by the last DrawerUpload
}

// Makes the shader and the GPU buffer for a system of `capacity` particles (the length of its ring). False when the shader did not compile.
DrawerInit :: proc(d: ^Drawer, capacity: int) -> bool {
    assert(capacity > 0)
    d^ = {}
    vertex: cstring = strings.clone_to_cstring(strings.concatenate({VERTEX_HEAD, gp.PARTICLE_2D_GLSL, VERTEX_MAIN}, context.temp_allocator), context.temp_allocator)
    // raylib's own loader: the Windows library does not export rlLoadShaderCode
    d.shader = rl.LoadShaderFromMemory(vertex, FRAGMENT)
    if d.shader.id == 0 || d.shader.id == rlgl.GetShaderIdDefault() {
        d^ = {}
        return false
    }
    d.view_proj = rl.GetShaderLocation(d.shader, "viewProj")
    d.params = rl.GetShaderLocation(d.shader, "params")
    d.atlas = rl.GetShaderLocation(d.shader, "atlas")
    d.y_up = rl.GetShaderLocation(d.shader, "yUp")
    d.curves = rl.GetShaderLocation(d.shader, "curves")
    d.capacity = capacity

    corners: [8]f32 = {0, 0, 1, 0, 1, 1, 0, 1}
    indices: [6]u16 = {0, 1, 2, 0, 2, 3}
    d.vao = rlgl.LoadVertexArray()
    rlgl.EnableVertexArray(d.vao)
    d.corners = rlgl.LoadVertexBuffer(&corners, size_of(corners), false)
    // bound while the vertex array is, so it belongs to it
    d.indices = rlgl.LoadVertexBufferElement(&indices, size_of(indices), false)
    rlgl.SetVertexAttribute(0, 2, rlgl.FLOAT, false, 0, 0)
    rlgl.EnableVertexAttribute(0)
    zeros: []gp.GpuParticle = make([]gp.GpuParticle, capacity, context.temp_allocator)
    d.instances = rlgl.LoadVertexBuffer(raw_data(zeros), i32(capacity * gp.PARTICLE_BYTES), true)
    // six rows of floats, one attribute each
    pointInstances(d, 0)
    for k in 0 ..< gp.PARTICLE_BYTES / 16 {
        index: u32 = u32(1 + k)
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
    runs, count := gp.ParticleSystemDirty(s)
    for run in runs[:count] {
        bytes: int = run[1] * gp.PARTICLE_BYTES
        rlgl.UpdateVertexBuffer(d.instances, &s.particles[run[0]], i32(bytes), i32(run[0] * gp.PARTICLE_BYTES))
        d.uploaded += bytes
    }
    gp.ParticleSystemClean(s)
}

// Points the instance attributes (the six rows, locations 1..6) of the bound vertex array at slot `first` of the ring: a draw of a run
// starts there (GL ES and WebGL have no base instance). Back at 0 after a draw, so no attribute reaches past the buffer.
@(private)
pointInstances :: proc(d: ^Drawer, first: int) {
    rlgl.EnableVertexBuffer(d.instances)
    for k in 0 ..< gp.PARTICLE_BYTES / 16 {
        rlgl.SetVertexAttribute(u32(1 + k), 4, rlgl.FLOAT, false, gp.PARTICLE_BYTES, i32(first * gp.PARTICLE_BYTES + k * 16))
    }
}

// Uploads what changed and draws the system with `atlas` in the current 2D space. `snap` > 0 rounds every position to a grid of that many
// world pixels (pixel art scaled up: the scale). `blend` as raylib's BeginBlendMode. `y_up`: the current matrices make a world whose y
// grows upwards (the frames stay upright, see `ParticleCorner`). Nothing is drawn when nothing lives.
DrawerDraw :: proc(d: ^Drawer, s: ^gp.ParticleSystem, atlas: rl.Texture2D, snap: f32 = 0, blend: rl.BlendMode = .ALPHA, y_up: bool = false) {
    DrawerUpload(d, s)
    ranges, count := gp.ParticleSystemDrawRanges(s)
    if count == 0 {
        return
    }
    rlgl.DrawRenderBatchActive()
    // rlPushMatrix / rlTranslatef / rlScalef go to rlgl's own transform (raylib applies it to vertices on the CPU), not to the modelview:
    // taken in here too, so the particles follow them as raylib's own drawing does
    view_proj: rl.Matrix = rlgl.GetMatrixProjection() * rlgl.GetMatrixModelview() * rlgl.GetMatrixTransform()
    params: [4]f32 = {s.time, snap, f32(atlas.width), f32(atlas.height)}
    rl.BeginBlendMode(blend)
    rlgl.DisableBackfaceCulling()
    rlgl.EnableShader(d.shader.id)
    rlgl.SetUniformMatrix(d.view_proj, view_proj)
    rlgl.SetUniform(d.params, &params, i32(rl.ShaderUniformDataType.VEC4), 1)
    up: f32 = 1 if y_up else 0
    rlgl.SetUniform(d.y_up, &up, i32(rl.ShaderUniformDataType.FLOAT), 1)
    curves: [2]f32 = s.curves.origin
    rlgl.SetUniform(d.curves, &curves, i32(rl.ShaderUniformDataType.VEC2), 1)
    // unit 0 by hand: rlSetUniformSampler only binds at raylib's own batch draw, which this draw is not
    unit: i32 = 0
    rlgl.SetUniform(d.atlas, &unit, i32(rl.ShaderUniformDataType.INT), 1)
    rlgl.ActiveTextureSlot(0)
    rlgl.EnableTexture(atlas.id)
    rlgl.EnableVertexArray(d.vao)
    // one draw per run of the ring that can hold a living particle
    for r in ranges[:count] {
        pointInstances(d, r[0])
        // nil: the indices come from the element buffer of the vertex array (u16, as rlgl draws them)
        rlgl.DrawVertexArrayElementsInstanced(0, 6, nil, i32(r[1]))
    }
    pointInstances(d, 0)
    rlgl.DisableVertexArray()
    rlgl.DisableTexture()
    rlgl.DisableShader()
    rlgl.EnableBackfaceCulling()
    rl.EndBlendMode()
}
