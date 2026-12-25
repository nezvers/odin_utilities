package box3d_raylib

// The GPU scene of box3d_odin (scene_gpu.odin) drawn by raylib with a depth buffer and the official samples' shape shaders
// (shaders/shapes.glsl): a program per kind, the unit cube for cubes and the impostor proxies, three corners for the triangles, the six
// vec4 of an instance as attributes 1..6 with divisor 1, uploaded kind by kind into one dynamic buffer. Opaque first, then the
// transparent instances far to near with premultiplied blending and no depth write, as the official renderer.

import "core:math"
import "core:strings"
import rl "vendor:raylib"
import "vendor:raylib/rlgl"
import b3o ".."

@(private)
VERTEX_HEAD :: `#version 330
layout(location = 0) in vec3 in_pos;
layout(location = 1) in vec4 i_row0;
layout(location = 2) in vec4 i_row1;
layout(location = 3) in vec4 i_row2;
layout(location = 4) in vec4 i_color;
layout(location = 5) in vec4 i_params;
layout(location = 6) in vec4 i_material;
uniform mat4 u_view_proj;
`

@(private)
FRAGMENT_HEAD :: `#version 330
uniform mat4 u_view_proj;
uniform vec3 u_eye;
uniform vec3 u_sun_dir;
uniform vec4 u_sun;
uniform vec2 u_tone;
uniform vec4 u_grid;
out vec4 out_color;
`

// cube.glsl: the corner placed by the 3x4 rows, the normal from the derivatives
@(private)
CUBE_VERTEX :: `
out vec3 v_world;
flat out vec4 v_color;
flat out vec4 v_material;
void main() {
	vec4 p = vec4(in_pos, 1.0);
	v_world = vec3(dot(i_row0, p), dot(i_row1, p), dot(i_row2, p));
	v_color = i_color;
	v_material = i_material;
	gl_Position = u_view_proj * vec4(v_world, 1.0);
}
`

@(private)
CUBE_FRAGMENT :: `
in vec3 v_world;
flat in vec4 v_color;
flat in vec4 v_material;
void main() {
	vec3 n = b3_flat_normal(v_world, u_eye);
	vec3 v = normalize(u_eye - v_world);
	out_color = b3_shade(n, v, u_sun_dir, u_sun, v_color.rgb, v_material, v_color.a, u_tone);
}
`

// sphere.glsl and capsule.glsl: a box around the shape (sphere: 2 r on every side; capsule: 2 (h + r) along x), the ray traced in the
// fragment shader, which writes the hit's depth
@(private)
IMPOSTOR_VERTEX :: `
out vec3 v_proxy;
flat out vec3 v_center;
flat out vec4 v_params;
flat out vec3 v_row0;
flat out vec3 v_row1;
flat out vec3 v_row2;
flat out vec4 v_color;
flat out vec4 v_material;
void main() {
	vec3 center = vec3(i_row0.w, i_row1.w, i_row2.w);
#ifdef CAPSULE
	vec3 obj = vec3(in_pos.x * 2.0 * (i_params.x + i_params.y), in_pos.y * 2.0 * i_params.y, in_pos.z * 2.0 * i_params.y);
#else
	vec3 obj = in_pos * 2.0 * i_params.x;
#endif
	vec3 world = center + vec3(dot(i_row0.xyz, obj), dot(i_row1.xyz, obj), dot(i_row2.xyz, obj));
	v_proxy = world;
	v_center = center;
	v_params = i_params;
	v_row0 = i_row0.xyz;
	v_row1 = i_row1.xyz;
	v_row2 = i_row2.xyz;
	v_color = i_color;
	v_material = i_material;
	gl_Position = u_view_proj * vec4(world, 1.0);
}
`

@(private)
IMPOSTOR_FRAGMENT :: `
in vec3 v_proxy;
flat in vec3 v_center;
flat in vec4 v_params;
flat in vec3 v_row0;
flat in vec3 v_row1;
flat in vec3 v_row2;
flat in vec4 v_color;
flat in vec4 v_material;
void main() {
	vec3 ro = u_eye;
	vec3 rd = normalize(v_proxy - ro);
	float t;
	float coverage;
#ifdef CAPSULE
	vec3 n;
	vec3 axis = vec3(v_row0.x, v_row1.x, v_row2.x);
	bool hit = b3_capsule_hit(ro, rd, v_center, axis, v_params.x, v_params.y, t, n, coverage);
	vec3 n_obj = b3_to_object(n, v_row0, v_row1, v_row2);
	vec3 surface = b3_ring_surface(n_obj, v_color.rgb, 0.0);
#else
	bool hit = b3_sphere_hit(ro, rd, v_center, v_params.x, t, coverage);
	vec3 n = normalize(ro + t * rd - v_center);
	vec3 n_obj = b3_to_object(n, v_row0, v_row1, v_row2);
	vec3 surface = b3_ring_surface(n_obj, v_color.rgb, 1.0);
#endif
	if (!hit) {
		discard;
	}
	vec3 world = ro + t * rd;
	vec4 clip = u_view_proj * vec4(world, 1.0);
	gl_FragDepth = clip.z / clip.w * 0.5 + 0.5;
	out_color = b3_shade(n, -rd, u_sun_dir, u_sun, surface, v_material, v_color.a * coverage, u_tone);
}
`

// geom.glsl on a world space triangle: the corner picked by the weights of in_pos, the face normal turned toward the eye
@(private)
TRIANGLE_VERTEX :: `
out vec3 v_world;
flat out vec3 v_normal;
flat out vec4 v_color;
flat out vec4 v_material;
void main() {
	v_world = i_row0.xyz * in_pos.x + i_row1.xyz * in_pos.y + i_row2.xyz * in_pos.z;
	v_normal = i_params.xyz;
	v_color = i_color;
	v_material = i_material;
	gl_Position = u_view_proj * vec4(v_world, 1.0);
}
`

@(private)
TRIANGLE_FRAGMENT :: `
in vec3 v_world;
flat in vec3 v_normal;
flat in vec4 v_color;
flat in vec4 v_material;
void main() {
	vec3 n = normalize(v_normal);
	if (dot(n, u_eye - v_world) < 0.0) {
		n = -n;
	}
	vec3 base = b3_ground(v_world, n, v_color.rgb, v_material, u_grid);
	out_color = b3_shade(n, normalize(u_eye - v_world), u_sun_dir, u_sun, base, v_material, v_color.a, u_tone);
}
`

Program :: struct {
    shader: rl.Shader,
    view_proj, eye, sun_dir, sun, tone, grid: i32,
}

Renderer :: struct {
    programs:  [b3o.GpuKind]Program,
    cube_vao, cube_corners, cube_indices: u32,
    triangle_vao, triangle_corners: u32,
    instances: u32,
    capacity:  int,
    target:    rl.RenderTexture2D,
}

@(private)
programLoad :: proc(p: ^Program, vertex_main, fragment_main: string, define: string) -> bool {
    vertex: cstring = strings.clone_to_cstring(strings.concatenate({VERTEX_HEAD, define, vertex_main}, context.temp_allocator), context.temp_allocator)
    fragment: cstring = strings.clone_to_cstring(strings.concatenate({FRAGMENT_HEAD, define, b3o.GPU_SHAPES_GLSL, fragment_main}, context.temp_allocator), context.temp_allocator)
    p.shader = rl.LoadShaderFromMemory(vertex, fragment)
    if !rl.IsShaderValid(p.shader) { return false }
    p.view_proj = rl.GetShaderLocation(p.shader, "u_view_proj")
    p.eye = rl.GetShaderLocation(p.shader, "u_eye")
    p.sun_dir = rl.GetShaderLocation(p.shader, "u_sun_dir")
    p.sun = rl.GetShaderLocation(p.shader, "u_sun")
    p.tone = rl.GetShaderLocation(p.shader, "u_tone")
    p.grid = rl.GetShaderLocation(p.shader, "u_grid")
    return true
}

// The six instance attributes of the bound vertex array, reading the instance buffer from its start
@(private)
instanceAttributes :: proc(r: ^Renderer) {
    rlgl.EnableVertexBuffer(r.instances)
    for k in 0 ..< 6 {
        index: u32 = u32(1 + k)
        rlgl.SetVertexAttribute(index, 4, rlgl.FLOAT, false, size_of(b3o.GpuInstance), i32(k * 16))
        rlgl.EnableVertexAttribute(index)
        rlgl.SetVertexAttributeDivisor(index, 1)
    }
}

// After InitWindow. False when a shader did not compile.
RendererInit :: proc(r: ^Renderer) -> bool {
    ok: bool = programLoad(&r.programs[.CUBE], CUBE_VERTEX, CUBE_FRAGMENT, "") &&
        programLoad(&r.programs[.SPHERE], IMPOSTOR_VERTEX, IMPOSTOR_FRAGMENT, "") &&
        programLoad(&r.programs[.CAPSULE], IMPOSTOR_VERTEX, IMPOSTOR_FRAGMENT, "#define CAPSULE\n") &&
        programLoad(&r.programs[.TRIANGLE], TRIANGLE_VERTEX, TRIANGLE_FRAGMENT, "")
    if !ok { return false }
    r.capacity = b3o.GPU_TRIANGLE_CAPACITY
    r.instances = rlgl.LoadVertexBuffer(nil, i32(r.capacity * size_of(b3o.GpuInstance)), true)

    corners: [8][3]f32 = b3o.GPU_CUBE_CORNERS
    indices: [36]u16 = b3o.GPU_CUBE_INDICES
    r.cube_vao = rlgl.LoadVertexArray()
    rlgl.EnableVertexArray(r.cube_vao)
    r.cube_corners = rlgl.LoadVertexBuffer(&corners, size_of(corners), false)
    r.cube_indices = rlgl.LoadVertexBufferElement(&indices, size_of(indices), false)
    rlgl.SetVertexAttribute(0, 3, rlgl.FLOAT, false, 0, 0)
    rlgl.EnableVertexAttribute(0)
    instanceAttributes(r)
    rlgl.DisableVertexArray()

    weights: [3][3]f32 = b3o.GPU_TRIANGLE_CORNERS
    r.triangle_vao = rlgl.LoadVertexArray()
    rlgl.EnableVertexArray(r.triangle_vao)
    r.triangle_corners = rlgl.LoadVertexBuffer(&weights, size_of(weights), false)
    rlgl.SetVertexAttribute(0, 3, rlgl.FLOAT, false, 0, 0)
    rlgl.EnableVertexAttribute(0)
    instanceAttributes(r)
    rlgl.DisableVertexArray()
    return true
}

RendererUnload :: proc(r: ^Renderer) {
    for p in r.programs {
        if p.shader.id != 0 { rl.UnloadShader(p.shader) }
    }
    if r.cube_vao != 0 { rlgl.UnloadVertexArray(r.cube_vao) }
    if r.triangle_vao != 0 { rlgl.UnloadVertexArray(r.triangle_vao) }
    for buffer in ([4]u32{r.cube_corners, r.cube_indices, r.triangle_corners, r.instances}) {
        if buffer != 0 { rlgl.UnloadVertexBuffer(buffer) }
    }
    if r.target.id != 0 { rl.UnloadRenderTexture(r.target) }
    r^ = {}
}

// A perspective projection of OpenGL's clip range (rlgl's depth test: less, cleared to 1)
@(private)
perspective :: proc(fov_degrees, aspect, near, far: f32) -> matrix[4, 4]f32 {
    f: f32 = 1 / math.tan(fov_degrees * math.RAD_PER_DEG * 0.5)
    return {
        f / aspect, 0, 0, 0,
        0, f, 0, 0,
        0, 0, (far + near) / (near - far), 2 * far * near / (near - far),
        0, 0, -1, 0,
    }
}

@(private)
drawKind :: proc(r: ^Renderer, kind: b3o.GpuKind, instances: []b3o.GpuInstance, frame: b3o.GpuFrame, view_proj: rl.Matrix) {
    if len(instances) == 0 { return }
    count: int = min(len(instances), r.capacity)
    rlgl.UpdateVertexBuffer(r.instances, raw_data(instances), i32(count * size_of(b3o.GpuInstance)), 0)
    p: ^Program = &r.programs[kind]
    rlgl.EnableShader(p.shader.id)
    rlgl.SetUniformMatrix(p.view_proj, view_proj)
    eye: [3]f32 = frame.eye
    sun_dir: [3]f32 = frame.sun_dir
    sun: [4]f32 = frame.sun
    tone: [2]f32 = frame.tone
    grid: [4]f32 = frame.grid_offset
    rlgl.SetUniform(p.eye, &eye, i32(rl.ShaderUniformDataType.VEC3), 1)
    rlgl.SetUniform(p.sun_dir, &sun_dir, i32(rl.ShaderUniformDataType.VEC3), 1)
    rlgl.SetUniform(p.sun, &sun, i32(rl.ShaderUniformDataType.VEC4), 1)
    rlgl.SetUniform(p.tone, &tone, i32(rl.ShaderUniformDataType.VEC2), 1)
    rlgl.SetUniform(p.grid, &grid, i32(rl.ShaderUniformDataType.VEC4), 1)
    if kind == .CUBE {
        rlgl.EnableBackfaceCulling()
    } else {
        // impostor boxes from the inside too (the eye may sit in one), triangles of meshes from both sides
        rlgl.DisableBackfaceCulling()
    }
    if kind == .TRIANGLE {
        rlgl.EnableVertexArray(r.triangle_vao)
        rlgl.DrawVertexArrayInstanced(0, 3, i32(count))
    } else {
        rlgl.EnableVertexArray(r.cube_vao)
        rlgl.DrawVertexArrayElementsInstanced(0, 36, nil, i32(count))
    }
    rlgl.DisableVertexArray()
    rlgl.DisableShader()
}

// Draws the recorded scene into the renderer's render texture of `width` x `height` (made again when the size changes) over `background`.
// Answers the texture, upside down as OpenGL render textures are.
RendererDraw :: proc(r: ^Renderer, frame: b3o.GpuFrame, width, height: int, background: rl.Color) -> ^rl.Texture2D {
    if r.target.id == 0 || int(r.target.texture.width) != width || int(r.target.texture.height) != height {
        if r.target.id != 0 { rl.UnloadRenderTexture(r.target) }
        r.target = rl.LoadRenderTexture(i32(width), i32(height))
    }
    view_proj: rl.Matrix = rl.Matrix(perspective(frame.fov_degrees, f32(width) / f32(max(height, 1)), frame.near, frame.far) * frame.view)
    rl.BeginTextureMode(r.target)
    rl.ClearBackground(background)
    rlgl.DrawRenderBatchActive()
    rlgl.EnableDepthTest()
    for kind in b3o.GpuKind {
        opaque, _ := b3o.GpuSceneInstances(kind)
        drawKind(r, kind, opaque, frame, view_proj)
    }
    rl.BeginBlendMode(.ALPHA_PREMULTIPLY)
    rlgl.DisableDepthMask()
    for kind in b3o.GpuKind {
        _, clear := b3o.GpuSceneInstances(kind)
        drawKind(r, kind, clear, frame, view_proj)
    }
    rlgl.EnableDepthMask()
    rl.EndBlendMode()
    rlgl.EnableBackfaceCulling()
    rlgl.DisableDepthTest()
    rl.EndTextureMode()
    return &r.target.texture
}
