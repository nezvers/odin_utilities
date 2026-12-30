package box3d_raylib

// The GPU scene of box3d_odin (scene_gpu.odin) drawn by raylib with a depth buffer and the official samples' shape shaders
// (shaders/shapes.glsl): a program per kind, the unit cube for cubes and the impostor proxies, three corners for the triangles, the six
// vec4 of an instance as attributes 1..6 with divisor 1, uploaded kind by kind into one dynamic buffer. Opaque first, then the
// transparent instances far to near with premultiplied blending and no depth write, as the official renderer. Before them the shadow
// casters of scene_shadow.odin into the `ShadowMap` of rendering's raylib glue (a depth texture, cascades in its quadrants with a viewport
// each), read by the shapes with one hardware compare per tap of the kernel (R_SHADOW_TAP).

import "core:math"
import "core:strings"
import "core:time"
import rl "vendor:raylib"
import "vendor:raylib/rlgl"
import b3o ".."
import rr "../../rendering/glue_raylib"
import rlight "../../rendering/lighting"
import rp "../../rendering/projected"

// The face of the labels: the font every demo_kit demo draws its text with
@(private = "file")
TEXT_FONT :: #load("../../assets/fonts/FiraCode-Regular.ttf")
// The layout of a frame's labels (1 MB, static: the Renderer may live anywhere)
@(private = "file")
text_glyphs: [b3o.GPU_TEXT_CAPACITY]rp.TextGlyph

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

// after the program's defines: the prepass of the ambient occlusion writes the linear view depth instead of the shade (which it never computes)
@(private)
FRAGMENT_OUT :: `
#ifdef B3_DEPTH_ONLY
#define B3_OUT(world, shaded) out_color = vec4(dot((world) - u_eye, u_look))
#else
#define B3_OUT(world, shaded) out_color = (shaded)
#endif
`

@(private)
FRAGMENT_HEAD :: `#version 330
uniform mat4 u_view_proj;
uniform vec3 u_eye;
uniform vec3 u_sun_dir;
uniform vec4 u_sun;
uniform vec2 u_tone;
uniform vec4 u_grid;
uniform vec2 u_sky;
uniform sampler2D u_ibl;
` + SHADOW_SAMPLER + `
uniform sampler2D u_ao;
uniform float u_ao_on;
uniform float u_a2c;
uniform vec3 u_look;
#define R_IBL_TEXEL(p) texelFetch(u_ibl, p, 0)
#define B3_AO_TERM (u_ao_on > 0.5 ? texelFetch(u_ao, ivec2(gl_FragCoord.xy), 0).r : 1.0)
#define R_SHADOW_TAP b3_hardware_tap
out vec4 out_color;
` + SHADOW_TAP + `
`

// The shadow map of the shapes: one depth texture with the cascades in quadrants, or (B3_SHADOW_LAYERS) a depth texture per cascade, so a
// cascade that is not drawn in a frame keeps its texture (B3_SHADOW_ALTERNATE). The kernel hands the quadrant's origin either way: the layer is
// the quadrant's number (GLSL 3.30 indexes a sampler array only by a constant: a branch per layer).
B3_SHADOW_LAYERS :: #config(B3_SHADOW_LAYERS, false)
B3_SHADOW_ALTERNATE :: #config(B3_SHADOW_ALTERNATE, false)

when B3_SHADOW_LAYERS {
    @(private)
    SHADOW_SAMPLER :: "uniform sampler2DShadow u_shadow; uniform sampler2DShadow u_shadow1; uniform sampler2DShadow u_shadow2; uniform sampler2DShadow u_shadow3;"
    @(private)
    SHADOW_TAP :: `float b3_hardware_tap(vec2 uv, float ref, ivec2 origin, int size) {
	float edge = 0.5 / float(size);
	vec3 p = vec3(clamp(uv, edge, 1.0 - edge), ref);
	int layer = origin.x / size + 2 * (origin.y / size);
	if (layer == 0) return textureLod(u_shadow, p, 0.0);
	if (layer == 1) return textureLod(u_shadow1, p, 0.0);
	if (layer == 2) return textureLod(u_shadow2, p, 0.0);
	return textureLod(u_shadow3, p, 0.0);
}
#define B3_SHADOW_PCF b3_layer_pcf
float b3_layer_pcf(vec2 uv, float ref, float scale, ivec2 origin, int size);`
    // after the kernel's text (GPU_SHAPES_GLSL): the 16 taps on the cascade's sampler, the branch once per cascade
    @(private)
    SHADOW_PCF :: `
float b3_layer_taps(sampler2DShadow map, RShadowKernel k, float ref, int size) {
	float edge = 0.5 / float(size);
	float sum = 0.0;
	for (int y = 0; y < 4; y++) {
		for (int x = 0; x < 4; x++) {
			vec2 uv = clamp(k.base + vec2(k.uo[x], k.vo[y]) * k.step, edge, 1.0 - edge);
			sum += k.uw[x] * k.vw[y] * textureLod(map, vec3(uv, ref), 0.0);
		}
	}
	return sum / 2704.0;
}

float b3_layer_pcf(vec2 uv, float ref, float scale, ivec2 origin, int size) {
	RShadowKernel k = r_shadow_kernel(uv, scale, size);
	int layer = origin.x / size + 2 * (origin.y / size);
	if (layer == 0) return b3_layer_taps(u_shadow, k, ref, size);
	if (layer == 1) return b3_layer_taps(u_shadow1, k, ref, size);
	if (layer == 2) return b3_layer_taps(u_shadow2, k, ref, size);
	return b3_layer_taps(u_shadow3, k, ref, size);
}
`
} else {
    @(private)
    SHADOW_SAMPLER :: "uniform sampler2DShadow u_shadow;"
    @(private)
    SHADOW_TAP :: `float b3_hardware_tap(vec2 uv, float ref, ivec2 origin, int size) {
	float edge = 0.5 / float(size);
	vec2 p = (clamp(uv, edge, 1.0 - edge) * float(size) + vec2(origin)) / vec2(textureSize(u_shadow, 0));
	return textureLod(u_shadow, vec3(p, ref), 0.0);
}`
    @(private)
    SHADOW_PCF :: ""
}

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
	B3_OUT(v_world, b3_shade(n, v, u_sun_dir, u_sun, v_color.rgb, v_material, v_color.a, u_tone, v_world, u_eye));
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
	// multisampled with alpha-to-coverage (u_a2c 1): the colour stays whole and the alpha carries the coverage, which the hardware turns
	// into covered samples; else the silhouette is blended by its coverage
	vec4 shaded = b3_shade(n, -rd, u_sun_dir, u_sun, surface, v_material, v_color.a * (u_a2c > 0.5 ? 1.0 : coverage), u_tone, world, u_eye);
	if (u_a2c > 0.5) { shaded.a *= coverage; }
	B3_OUT(world, shaded);
}
`

// sky.glsl: one triangle at infinity over the view (GpuSkyCorners), on the far plane: depth 1 and a test of less or equal pass only where no
// opaque shape is
@(private)
SKY_VERTEX :: `
uniform vec3 u_corners[3];
out vec3 v_dir;
void main() {
	v_dir = u_corners[0] * in_pos.x + u_corners[1] * in_pos.y + u_corners[2] * in_pos.z;
	gl_Position = u_view_proj * vec4(v_dir, 0.0);
	gl_Position.z = 0.0;
}
`

@(private)
SKY_FRAGMENT :: `
in vec3 v_dir;
void main() {
	out_color = b3_sky(v_dir, u_sun_dir, u_sky, u_tone);
	gl_FragDepth = 1.0;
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
	B3_OUT(v_world, b3_shade(n, normalize(u_eye - v_world), u_sun_dir, u_sun, base, v_material, v_color.a, u_tone, v_world, u_eye));
}
`

// The shadow casters of every kind (CUBE, SPHERE, CAPSULE or TRIANGLE defined): placed by the light rows u_light[0..2] into the cascade's
// viewport (u_light[3]: offset.xy, scale), depth only (the light depth l.z, less wins); impostors traced along the light
@(private)
CASTER_VERTEX :: `
uniform vec4 u_light[4];
out vec3 v_world;
flat out vec3 v_center;
flat out vec3 v_axis;
flat out vec4 v_params;
void main() {
	vec3 world;
#if defined(TRIANGLE)
	world = i_row0.xyz * in_pos.x + i_row1.xyz * in_pos.y + i_row2.xyz * in_pos.z;
#elif defined(CUBE)
	vec4 p = vec4(in_pos, 1.0);
	world = vec3(dot(i_row0, p), dot(i_row1, p), dot(i_row2, p));
#else
	vec3 center = vec3(i_row0.w, i_row1.w, i_row2.w);
#ifdef CAPSULE
	vec3 obj = vec3(in_pos.x * 2.0 * (i_params.x + i_params.y), in_pos.y * 2.0 * i_params.y, in_pos.z * 2.0 * i_params.y);
#else
	vec3 obj = in_pos * 2.0 * i_params.x;
#endif
	world = center + vec3(dot(i_row0.xyz, obj), dot(i_row1.xyz, obj), dot(i_row2.xyz, obj));
#endif
	v_world = world;
	v_center = vec3(i_row0.w, i_row1.w, i_row2.w);
	v_axis = vec3(i_row0.x, i_row1.x, i_row2.x);
	v_params = i_params;
	vec4 w = vec4(world, 1.0);
	vec3 l = vec3(dot(u_light[0], w), dot(u_light[1], w), dot(u_light[2], w));
	gl_Position = vec4(l.xy * u_light[3].z + u_light[3].xy, 2.0 * l.z - 1.0, 1.0);
}
`

@(private)
CASTER_FRAGMENT :: `
uniform vec4 u_light[4];
in vec3 v_world;
flat in vec3 v_center;
flat in vec3 v_axis;
flat in vec4 v_params;
void main() {
	float d;
#if defined(CUBE) || defined(TRIANGLE)
	// from the rasterizer: an interpolated world point drifts by millimetres across a mesh triangle of 100 m, more than the bias of a near
	// cascade
	d = gl_FragCoord.z;
#elif defined(CAPSULE)
	if (!b3_caster_hit(v_world, u_light[2], v_center, v_axis, v_params.x, v_params.y, true, d)) {
		discard;
	}
	gl_FragDepth = d;
#else
	if (!b3_caster_hit(v_world, u_light[2], v_center, v_axis, 0.0, v_params.x, false, d)) {
		discard;
	}
	gl_FragDepth = d;
#endif
	out_color = vec4(d);
}
`

@(private)
KIND_DEFINES := [b3o.GpuKind]string{.CUBE = "#define CUBE\n", .SPHERE = "#define SPHERE\n", .CAPSULE = "#define CAPSULE\n", .TRIANGLE = "#define TRIANGLE\n"}

Program :: struct {
    shader: rl.Shader,
    view_proj, eye, sun_dir, sun, tone, grid, sky, ibl, shadow, corners, light, ao, ao_on, look, a2c: i32,
    shadow_layers: [3]i32,   // u_shadow1 .. 3 (B3_SHADOW_LAYERS)
}

Renderer :: struct {
    programs:  [b3o.GpuKind]Program,
    sky:       Program,
    casters:   [b3o.GpuKind]Program,
    depths:    [b3o.GpuKind]Program,        // the prepass of the ambient occlusion: the shape programs with B3_DEPTH_ONLY
    ao:        rr.AmbientOcclusion,
    ao_ok:     bool,                        // its passes compiled (not on the web)
    shadow:    rr.ShadowMap,            // the light depth of scene_shadow.odin, cascades in quadrants (1 x 1 while shadows are off)
    // B3_SHADOW_ALTERNATE: the frames drawn, the light rows each layer was last drawn with (the shapes read those for a layer that is kept),
    // and the layers that hold a picture of the map's current size
    shadow_frame: u64,
    shadow_fits:  [b3o.GPU_SHADOW_CASCADES]rlight.ShadowFit,
    shadow_kept:  u32,
    ibl:       u32,                     // the atlas of scene_ibl.odin, RGBA32F
    ibl_version: int,
    // rendering's instanced drawing: one buffer of GpuInstance rows, the unit cube (impostor boxes too) and the triangle read it
    instances: rr.InstanceBuffer,
    cube:      rr.InstanceShape,
    triangle:  rr.InstanceShape,
    target:    rr.RenderTarget,
    overlays:  rr.Overlays,             // lines and points against the prepass depth (b3o.gpu_overlays; desktop GL, as the occlusion)
    highlight: rr.Highlight,            // the selected body's outline against the prepass depth (b3o.gpu_outline)
    text:      rr.WorldText,            // the labels in the scene with a halo (b3o.gpu_text; desktop GL, as the overlays)
    tone:      rr.ToneMap,              // the float scene target and the tone map pass (desktop GL); without it the shapes tone map per fragment
    tone_ok:   bool,
    tone_used: bool,                    // the last RendererDraw went through it
    msaa_used: bool,                    // and its float target was multisampled
    prepass_used: bool,                 // and the opaque shapes went depth only into its samples first
}

@(private)
programLoad :: proc(p: ^Program, vertex_main, fragment_main: string, define: string) -> bool {
    vertex: cstring = strings.clone_to_cstring(strings.concatenate({VERTEX_HEAD, define, vertex_main}, context.temp_allocator), context.temp_allocator)
    fragment: cstring = strings.clone_to_cstring(strings.concatenate({FRAGMENT_HEAD, define, FRAGMENT_OUT, b3o.GPU_SHAPES_GLSL, SHADOW_PCF, fragment_main}, context.temp_allocator), context.temp_allocator)
    p.shader = rl.LoadShaderFromMemory(vertex, fragment)
    if !rl.IsShaderValid(p.shader) { return false }
    p.view_proj = rl.GetShaderLocation(p.shader, "u_view_proj")
    p.eye = rl.GetShaderLocation(p.shader, "u_eye")
    p.sun_dir = rl.GetShaderLocation(p.shader, "u_sun_dir")
    p.sun = rl.GetShaderLocation(p.shader, "u_sun")
    p.tone = rl.GetShaderLocation(p.shader, "u_tone")
    p.grid = rl.GetShaderLocation(p.shader, "u_grid")
    p.sky = rl.GetShaderLocation(p.shader, "u_sky")
    p.ibl = rl.GetShaderLocation(p.shader, "u_ibl")
    p.corners = rl.GetShaderLocation(p.shader, "u_corners")
    p.shadow = rl.GetShaderLocation(p.shader, "u_shadow")
    when B3_SHADOW_LAYERS {
        names: [3]cstring = {"u_shadow1", "u_shadow2", "u_shadow3"}
        for name, i in names { p.shadow_layers[i] = rl.GetShaderLocation(p.shader, name) }
    }
    p.light = rl.GetShaderLocation(p.shader, "u_light")
    p.ao = rl.GetShaderLocation(p.shader, "u_ao")
    p.ao_on = rl.GetShaderLocation(p.shader, "u_ao_on")
    p.look = rl.GetShaderLocation(p.shader, "u_look")
    p.a2c = rl.GetShaderLocation(p.shader, "u_a2c")
    return true
}

// After InitWindow. False when a shader did not compile.
RendererInit :: proc(r: ^Renderer) -> bool {
    ok: bool = programLoad(&r.programs[.CUBE], CUBE_VERTEX, CUBE_FRAGMENT, "") &&
        programLoad(&r.programs[.SPHERE], IMPOSTOR_VERTEX, IMPOSTOR_FRAGMENT, "") &&
        programLoad(&r.programs[.CAPSULE], IMPOSTOR_VERTEX, IMPOSTOR_FRAGMENT, "#define CAPSULE\n") &&
        programLoad(&r.programs[.TRIANGLE], TRIANGLE_VERTEX, TRIANGLE_FRAGMENT, "") &&
        programLoad(&r.sky, SKY_VERTEX, SKY_FRAGMENT, "")
    if !ok { return false }
    for kind in b3o.GpuKind {
        if !programLoad(&r.casters[kind], CASTER_VERTEX, CASTER_FRAGMENT, KIND_DEFINES[kind]) { return false }
    }
    ok = programLoad(&r.depths[.CUBE], CUBE_VERTEX, CUBE_FRAGMENT, "#define B3_DEPTH_ONLY\n") &&
        programLoad(&r.depths[.SPHERE], IMPOSTOR_VERTEX, IMPOSTOR_FRAGMENT, "#define B3_DEPTH_ONLY\n") &&
        programLoad(&r.depths[.CAPSULE], IMPOSTOR_VERTEX, IMPOSTOR_FRAGMENT, "#define B3_DEPTH_ONLY\n#define CAPSULE\n") &&
        programLoad(&r.depths[.TRIANGLE], TRIANGLE_VERTEX, TRIANGLE_FRAGMENT, "#define B3_DEPTH_ONLY\n")
    if !ok { return false }
    r.ao_ok = rr.AO_AVAILABLE && rr.AoLoad(&r.ao)
    // the overlays test against the occlusion's depth prepass, so they need its passes; the outline needs its depth targets
    b3o.gpu_overlays = r.ao_ok && rr.OverlaysLoad(&r.overlays, b3o.GPU_OVERLAY_CAPACITY)
    b3o.gpu_outline = r.ao_ok && rr.HighlightLoad(&r.highlight)
    b3o.gpu_text = rr.WorldTextLoad(&r.text, TEXT_FONT, text_glyphs[:])
    r.tone_ok = rr.ToneMapLoad(&r.tone)
    if !(rr.ShadowMapResizeLayers(&r.shadow, 1, 1) if B3_SHADOW_LAYERS else rr.ShadowMapResize(&r.shadow, 1)) { return false }
    if !rr.InstanceBufferLoad(&r.instances, b3o.GPU_TRIANGLE_CAPACITY, size_of(b3o.GpuInstance), 6) { return false }
    corners: [8][3]f32 = b3o.GPU_CUBE_CORNERS
    indices: [36]u16 = b3o.GPU_CUBE_INDICES
    weights: [3][3]f32 = b3o.GPU_TRIANGLE_CORNERS
    corner_floats: []f32 = ([^]f32)(&corners)[:8 * 3]
    weight_floats: []f32 = ([^]f32)(&weights)[:3 * 3]
    return rr.InstanceShapeLoad(&r.cube, &r.instances, corner_floats, 3, indices[:]) && rr.InstanceShapeLoad(&r.triangle, &r.instances, weight_floats, 3)
}

RendererUnload :: proc(r: ^Renderer) {
    for p in r.programs {
        if p.shader.id != 0 { rl.UnloadShader(p.shader) }
    }
    if r.sky.shader.id != 0 { rl.UnloadShader(r.sky.shader) }
    for p in r.casters {
        if p.shader.id != 0 { rl.UnloadShader(p.shader) }
    }
    for p in r.depths {
        if p.shader.id != 0 { rl.UnloadShader(p.shader) }
    }
    rr.AoUnload(&r.ao)
    rr.OverlaysUnload(&r.overlays)
    b3o.gpu_overlays = false
    rr.HighlightUnload(&r.highlight)
    b3o.gpu_outline = false
    rr.WorldTextUnload(&r.text)
    rr.ToneMapUnload(&r.tone)
    b3o.gpu_text = false
    rr.ShadowMapUnload(&r.shadow)
    if r.ibl != 0 { rlgl.UnloadTexture(r.ibl) }
    rr.InstanceShapeUnload(&r.cube)
    rr.InstanceShapeUnload(&r.triangle)
    rr.InstanceBufferUnload(&r.instances)
    rr.TargetUnload(&r.target)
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

// The uniforms every program takes, and the atlas at unit 0 (rlgl's sampler uniform binds only at its batch draw: bound here by hand)
@(private)
programUse :: proc(r: ^Renderer, p: ^Program, frame: b3o.GpuFrame, view_proj: rl.Matrix) {
    rlgl.EnableShader(p.shader.id)
    rlgl.ActiveTextureSlot(0)
    rlgl.EnableTexture(r.ibl)
    unit: i32 = 0
    rlgl.SetUniform(p.ibl, &unit, i32(rl.ShaderUniformDataType.SAMPLER2D), 1)
    // with shadows off the shader reads nothing from it: the 1 x 1 map keeps the shadow sampler on a depth texture
    rlgl.ActiveTextureSlot(1)
    rr.ShadowMapBind(&r.shadow)
    shadow_unit: i32 = 1
    rlgl.SetUniform(p.shadow, &shadow_unit, i32(rl.ShaderUniformDataType.SAMPLER2D), 1)
    when B3_SHADOW_LAYERS {
        // layers 1 .. 3 at units 3 .. 5 (2 is the visibility)
        layer_units: [3]i32 = {3, 4, 5}
        rr.ShadowMapBindLayers(&r.shadow, {1, 3, 4, 5})
        for i in 0 ..< 3 { rlgl.SetUniform(p.shadow_layers[i], &layer_units[i], i32(rl.ShaderUniformDataType.SAMPLER2D), 1) }
    }
    // the visibility of this frame; without it the atlas keeps the sampler on a float texture and the shader reads 1
    ao_on: f32 = 1 if r.ao.result != 0 && frame.ao else 0
    rlgl.ActiveTextureSlot(2)
    rlgl.EnableTexture(r.ao.result if ao_on > 0 else r.ibl)
    ao_unit: i32 = 2
    rlgl.SetUniform(p.ao, &ao_unit, i32(rl.ShaderUniformDataType.SAMPLER2D), 1)
    rlgl.SetUniform(p.ao_on, &ao_on, i32(rl.ShaderUniformDataType.FLOAT), 1)
    look: [3]f32 = frame.look
    rlgl.SetUniform(p.look, &look, i32(rl.ShaderUniformDataType.VEC3), 1)
    rlgl.ActiveTextureSlot(0)
    sky: [2]f32 = frame.sky
    rlgl.SetUniform(p.sky, &sky, i32(rl.ShaderUniformDataType.VEC2), 1)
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
}

// The instances into the instance buffer (as many as it holds); answers the count
@(private)
uploadKind :: proc(r: ^Renderer, instances: []b3o.GpuInstance) -> int {
    count: int = min(len(instances), r.instances.capacity)
    rr.InstanceBufferUpdate(&r.instances, raw_data(instances), 0, count)
    return count
}

@(private)
drawKind :: proc(r: ^Renderer, kind: b3o.GpuKind, instances: []b3o.GpuInstance, frame: b3o.GpuFrame, view_proj: rl.Matrix, coverage: bool = false) {
    if len(instances) == 0 { return }
    count: int = uploadKind(r, instances)
    p: ^Program = &r.programs[kind]
    programUse(r, p, frame, view_proj)
    // `coverage`: the opaque shapes of a multisampled target; only the impostors have a silhouette of their own to cover
    a2c: bool = coverage && (kind == .SPHERE || kind == .CAPSULE)
    a2c_value: f32 = 1 if a2c else 0
    if p.a2c >= 0 { rlgl.SetUniform(p.a2c, &a2c_value, i32(rl.ShaderUniformDataType.FLOAT), 1) }
    if a2c { rr.AlphaToCoverage(true) }
    defer if a2c { rr.AlphaToCoverage(false) }
    if kind == .CUBE {
        rlgl.EnableBackfaceCulling()
    } else {
        // impostor boxes from the inside too (the eye may sit in one), triangles of meshes from both sides
        rlgl.DisableBackfaceCulling()
    }
    drawInstances(r, kind, count)
    rlgl.DisableShader()
}

@(private)
drawInstances :: proc(r: ^Renderer, kind: b3o.GpuKind, count: int) {
    rr.InstanceShapeDraw(&r.triangle if kind == .TRIANGLE else &r.cube, 0, count)
}

// The shadow map of scene_shadow.odin: every opaque shape once per cascade (both faces: a caster's back may be what the light sees first
// at a grazing angle, and a mesh has no inside)
@(private)
drawShadows :: proc(r: ^Renderer, s: b3o.GpuShadow, drawn: u32) {
    when B3_SHADOW_LAYERS {
        if !rr.ShadowMapBegin(&r.shadow, drawn) { return }
    } else {
        if !rr.ShadowMapResize(&r.shadow, s.map_size) || !rr.ShadowMapBegin(&r.shadow) { return }
    }
    rlgl.DisableBackfaceCulling()
    for kind in b3o.GpuKind {
        opaque, _ := b3o.GpuSceneInstances(kind)
        count: int = uploadKind(r, opaque)
        if count == 0 { continue }
        p: ^Program = &r.casters[kind]
        rlgl.EnableShader(p.shader.id)
        for c in 0 ..< s.count {
            if drawn & (1 << u32(c)) == 0 { continue }
            // a viewport per cascade: a shape larger than its cascade must not reach into the next quadrant
            rr.ShadowMapCascade(&r.shadow, c, s.count)
            light: [4][4]f32 = {s.fits[c].rows[0], s.fits[c].rows[1], s.fits[c].rows[2], {0, 0, 1, 0}}
            rlgl.SetUniform(p.light, &light, i32(rl.ShaderUniformDataType.VEC4), 4)
            drawInstances(r, kind, count)
        }
        rlgl.DisableShader()
    }
    rlgl.EnableBackfaceCulling()
    rlgl.DisableDepthTest()
    rr.ShadowMapEnd(&r.shadow)
}

// The cascades drawn this frame (bit c: cascade c), every one but with B3_SHADOW_ALTERNATE: then cascades 2 and 3 take turns, and a kept one
// gets the light rows it was drawn with into `s` (its layer still holds that picture). A layered map is fitted here, and a new size draws all.
@(private)
shadowCascadesDrawn :: proc(r: ^Renderer, s: ^b3o.GpuShadow) -> u32 {
    every: u32 = (1 << u32(s.count)) - 1
    when !B3_SHADOW_LAYERS {
        return every
    } else {
        if s.count == 0 { return 0 }
        if r.shadow.size != s.size || r.shadow.layers != s.count {
            if !rr.ShadowMapResizeLayers(&r.shadow, s.size, s.count) { return 0 }
            r.shadow_kept = 0
        }
        drawn: u32 = every
        when B3_SHADOW_ALTERNATE {
            if s.count == 4 {
                far: u32 = 1 << 2 if r.shadow_frame % 2 == 0 else 1 << 3
                drawn = 0b0011 | far
                // a layer without a picture of this size is drawn now
                drawn |= every &~ r.shadow_kept
            }
        }
        r.shadow_frame += 1
        for c in 0 ..< s.count {
            if drawn & (1 << u32(c)) != 0 {
                r.shadow_fits[c] = s.fits[c]
            } else {
                s.fits[c] = r.shadow_fits[c]
            }
        }
        r.shadow_kept |= drawn
        return drawn
    }
}

// Waits until the GPU finished the frame sent before (for timing, `-define:B3_MEASURE` of the demo)
RendererWait :: proc(r: ^Renderer) {
    rr.GpuWait()
}

// The last `RendererDraw` made the ambient occlusion
RendererOcclusion :: proc(r: ^Renderer) -> bool {
    return r.ao.result != 0
}

// The last ambient occlusion was made at half resolution (`gpu_render.ao_resolution`)
RendererOcclusionHalf :: proc(r: ^Renderer) -> bool {
    return r.ao.result != 0 && r.ao.result_half
}

// The last `RendererDraw` drew the scene into the float target and tone mapped it once
RendererToneMapped :: proc(r: ^Renderer) -> bool {
    return r.tone_used
}

// The last `RendererDraw` drew into a multisampled float target (`gpu_render.msaa`)
RendererMultisampled :: proc(r: ^Renderer) -> bool {
    return r.msaa_used
}

// The last `RendererDraw` drew the opaque shapes depth only into the multisampled target first (`gpu_render.msaa_prepass`)
RendererPrepassed :: proc(r: ^Renderer) -> bool {
    return r.prepass_used
}

// gfx/gtao.c: the linear depth of the opaque shapes, then rendering's passes; the shapes read `r.ao.result` (programUse)
@(private)
drawOcclusion :: proc(r: ^Renderer, frame: b3o.GpuFrame, view_proj: rl.Matrix) {
    drawDepth(r, frame, view_proj)
    rr.AoRun(&r.ao, frame.gtao, frame.fov_degrees)
}

// The linear view depth of the opaque shapes into the occlusion's prepass target, which the occlusion and the overlays read
@(private)
drawDepth :: proc(r: ^Renderer, frame: b3o.GpuFrame, view_proj: rl.Matrix) {
    rr.AoDepthBegin(&r.ao)
    for kind in b3o.GpuKind {
        opaque, _ := b3o.GpuSceneInstances(kind)
        if len(opaque) == 0 { continue }
        count: int = uploadKind(r, opaque)
        programUse(r, &r.depths[kind], frame, view_proj)
        if kind == .CUBE { rlgl.EnableBackfaceCulling() } else { rlgl.DisableBackfaceCulling() }
        drawInstances(r, kind, count)
        rlgl.DisableShader()
    }
    rlgl.EnableBackfaceCulling()
    rr.AoDepthEnd(&r.ao)
}

// The selected body's shapes alone into the highlight's depth target, with the prepass programs (the mask of their full projection)
@(private)
drawHighlightDepth :: proc(r: ^Renderer, frame: b3o.GpuFrame, view_proj: rl.Matrix) {
    rr.HighlightDepthBegin(&r.highlight)
    for kind in b3o.GpuKind {
        selected: []b3o.GpuInstance = b3o.GpuHighlightInstances(kind)
        if len(selected) == 0 { continue }
        count: int = uploadKind(r, selected)
        programUse(r, &r.depths[kind], frame, view_proj)
        if kind == .CUBE { rlgl.EnableBackfaceCulling() } else { rlgl.DisableBackfaceCulling() }
        drawInstances(r, kind, count)
        rlgl.DisableShader()
    }
    rlgl.EnableBackfaceCulling()
    rr.HighlightDepthEnd(&r.highlight)
}

// After the opaque shapes, before the transparent ones (DrawScene): no depth write
@(private)
drawSky :: proc(r: ^Renderer, frame: b3o.GpuFrame, view_proj: rl.Matrix, aspect: f32) {
    programUse(r, &r.sky, frame, view_proj)
    corners: [3]b3o.Vec3 = b3o.GpuSkyCorners(frame, aspect)
    rlgl.SetUniform(r.sky.corners, &corners, i32(rl.ShaderUniformDataType.VEC3), 3)
    rlgl.DisableBackfaceCulling()
    rlgl.DisableDepthMask()
    // one instance of the triangle, whatever row 0 of the buffer holds: the sky's vertex shader reads only the corner weights
    rr.InstanceShapeDraw(&r.triangle, 0, 1)
    rlgl.EnableDepthMask()
    rlgl.DisableShader()
}

// Draws the recorded scene into the renderer's render texture of `width` x `height` (made again when the size changes) over `background`.
// Answers the texture, upside down as OpenGL render textures are.
RendererDraw :: proc(r: ^Renderer, frame: b3o.GpuFrame, width, height: int, background: rl.Color) -> ^rl.Texture2D {
    rr.TargetFit(&r.target, width, height)
    if r.ibl == 0 || r.ibl_version != frame.ibl_version {
        pixels: [][4]f32 = b3o.GpuIblPixels()
        format: i32 = i32(rl.PixelFormat.UNCOMPRESSED_R32G32B32A32)
        if r.ibl == 0 {
            r.ibl = rlgl.LoadTexture(raw_data(pixels), b3o.GPU_IBL_WIDTH, b3o.GPU_IBL_HEIGHT, format, 1)
        } else {
            rlgl.UpdateTexture(r.ibl, 0, 0, b3o.GPU_IBL_WIDTH, b3o.GPU_IBL_HEIGHT, format, raw_data(pixels))
        }
        r.ibl_version = frame.ibl_version
    }
    aspect: f32 = f32(width) / f32(max(height, 1))
    shadow: b3o.GpuShadow = b3o.GpuShadowFit(frame, aspect, b3o.gpu_shadow_mode)
    drawn: u32 = shadowCascadesDrawn(r, &shadow)
    texels: [b3o.GPU_SHADOW_TEXELS][4]f32 = b3o.GpuShadowTexels(shadow, frame)
    rlgl.UpdateTexture(r.ibl, 0, b3o.GPU_SHADOW_ROW, b3o.GPU_SHADOW_TEXELS, 1, i32(rl.PixelFormat.UNCOMPRESSED_R32G32B32A32), &texels)
    if shadow.count > 0 { drawShadows(r, shadow, drawn) }
    view_proj: rl.Matrix = rl.Matrix(perspective(frame.fov_degrees, aspect, frame.near, frame.far) * frame.view)
    r.ao.result = 0
    overlays: []rp.Overlay = b3o.GpuOverlays()
    edges: []rp.Overlay = b3o.GpuEdges()
    depth_ok: bool = false
    highlight: bool = b3o.gpu_outline && b3o.GpuHighlightAny()
    if (frame.ao || len(overlays) > 0 || len(edges) > 0) && r.ao_ok && rr.AoFit(&r.ao, width, height) {
        depth_ok = true
        ao_frame: b3o.GpuFrame = frame
        if !frame.ao {
            drawDepth(r, frame, view_proj)
        } else if b3o.GpuAoResolve(&ao_frame, width, height) {
            // the automatic resolution times the passes (the depth prepass included) between two waits, on a few frames only
            rr.GpuWait()
            start: time.Tick = time.tick_now()
            drawOcclusion(r, ao_frame, view_proj)
            rr.GpuWait()
            b3o.GpuAoTimed(f32(time.duration_milliseconds(time.tick_since(start))))
        } else {
            drawOcclusion(r, ao_frame, view_proj)
        }
    }
    highlight = highlight && rr.HighlightFit(&r.highlight, width, height)
    if highlight { drawHighlightDepth(r, frame, view_proj) }
    rl.BeginTextureMode(r.target.texture)
    rl.ClearBackground(background)
    // the official renderer's order: the scene (transparent shapes blended in linear light) into a float target, tone mapped once; a
    // negative saturation makes the shapes' r_tonemap hand out linear light
    hdr: bool = frame.float_target && r.tone_ok && rr.ToneMapFit(&r.tone, width, height, b3o.GPU_SCENE_SAMPLES if frame.msaa else 1)
    // a driver without a multisampled half float target draws a single sampled one
    if frame.float_target && r.tone_ok && !hdr && frame.msaa { hdr = rr.ToneMapFit(&r.tone, width, height) }
    msaa: bool = hdr && r.tone.samples > 1
    r.msaa_used = msaa
    r.prepass_used = false
    r.tone_used = hdr
    scene: b3o.GpuFrame = frame
    if hdr {
        scene.tone.y = -1
        rr.ToneMapBegin(&r.tone)
    }
    rlgl.DrawRenderBatchActive()
    rlgl.EnableDepthTest()
    if frame.msaa_prepass && msaa {
        // depth only into the samples: the shading below then passes LEQUAL only where it is what is seen
        rr.ColorWrites(false)
        for kind in b3o.GPU_PREPASS_KINDS {
            opaque, _ := b3o.GpuSceneInstances(kind)
            if len(opaque) == 0 { continue }
            count: int = uploadKind(r, opaque)
            programUse(r, &r.depths[kind], frame, view_proj)
            if kind == .CUBE { rlgl.EnableBackfaceCulling() } else { rlgl.DisableBackfaceCulling() }
            drawInstances(r, kind, count)
            rlgl.DisableShader()
        }
        rlgl.DrawRenderBatchActive()
        rr.ColorWrites(true)
        r.prepass_used = true
    }
    for kind in b3o.GpuKind {
        opaque, _ := b3o.GpuSceneInstances(kind)
        drawKind(r, kind, opaque, scene, view_proj, msaa)
    }
    drawSky(r, scene, view_proj, aspect)
    // the edges of the opaque shapes in linear light, under the transparent shapes, as `RenderEdgesInMSAA` of the official renderer
    if hdr && depth_ok {
        rr.OverlaysDraw(&r.overlays, edges, view_proj, rl.Matrix(frame.view), frame.fov_degrees, width, height, r.ao.depth.texture)
        rlgl.EnableDepthTest()
    }
    rl.BeginBlendMode(.ALPHA_PREMULTIPLY)
    rlgl.DisableDepthMask()
    for kind in b3o.GpuKind {
        _, clear := b3o.GpuSceneInstances(kind)
        drawKind(r, kind, clear, scene, view_proj)
    }
    rlgl.EnableDepthMask()
    rl.EndBlendMode()
    rlgl.EnableBackfaceCulling()
    rlgl.DisableDepthTest()
    if hdr {
        rr.ToneMapEnd(&r.tone)
        rr.ToneMapDraw(&r.tone, frame.tone, frame.dither)
    }
    if highlight { rr.HighlightDraw(&r.highlight, rr.HIGHLIGHT_SELECT_COLOR, rr.HIGHLIGHT_SELECT_THICKNESS) }
    // without the float target the edges go over the tone mapped scene (their linear colours read as display colours there)
    if depth_ok && !hdr { rr.OverlaysDraw(&r.overlays, edges, view_proj, rl.Matrix(frame.view), frame.fov_degrees, width, height, r.ao.depth.texture) }
    if depth_ok { rr.OverlaysDraw(&r.overlays, overlays, view_proj, rl.Matrix(frame.view), frame.fov_degrees, width, height, r.ao.depth.texture) }
    if b3o.gpu_text {
        count: int = rp.TextGlyphs(b3o.GpuTextList(), &r.text.atlas, r.text.glyphs)
        rr.WorldTextDraw(&r.text, r.text.glyphs[:count], view_proj, rl.Matrix(frame.view), width, height)
    }
    rl.EndTextureMode()
    return &r.target.texture.texture
}
