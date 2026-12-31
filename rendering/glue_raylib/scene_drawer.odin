package render_raylib

// The GPU scene of rendering/scene drawn by raylib with a depth buffer and the shape shaders of rendering/shaders (shapes.glsl, the
// official Box3D samples' arithmetic): a program per kind, the unit cube for cubes and the impostor proxies, three corners for the
// triangles, the six vec4 of an instance as attributes 1..6 with divisor 1, uploaded kind by kind into one dynamic buffer. The order of
// the official renderer: the sun's shadow casters into a `ShadowMap` (cascades in its quadrants, read with one hardware compare per tap
// of the kernel, R_SHADOW_TAP), the depth prepass and ambient occlusion, then into the float target (multisampled, a depth only pass of
// the rasterized kinds first) the opaque shapes, the sky, the edges, the transparent shapes far to near (premultiplied, no depth write),
// one tone map pass, the outline of the highlighted instances, the overlays and the labels. The caller's own draws go in through
// `SceneInputs.hook` after the opaque shapes and after the transparent ones.

import "core:math"
import "core:strings"
import "core:time"
import rl "vendor:raylib"
import "vendor:raylib/rlgl"
import rlight "../lighting"
import rp "../projected"
import rscene "../scene"
import rshaders "../shaders"

@(private)
SCENE_SHAPES_GLSL :: rshaders.LIGHTING_GLSL + rshaders.SHAPES_GLSL

// The storage and capacities of a scene drawer, given once
SceneConfig :: struct {
    instance_capacity: int,              // instances of one kind a draw call takes at most (the largest kind); more are left out
    overlay_capacity:  int,              // lines and points in one buffer (more are drawn in runs)
    font:              []u8,             // the face of the labels (TrueType); empty: no labels
    glyphs:            []rp.TextGlyph,   // the glyphs of a frame's labels
}

// What a frame draws besides the scene's instances
SceneInputs :: struct {
    scene:    ^rscene.Scene,     // finished (`SceneFinish`)
    frame:    rscene.Frame,
    sky:      ^rscene.Sky,       // the atlas `FrameMake` baked; uploaded when `frame.ibl_version` moves
    shadow:   rscene.ShadowMode,
    ao_auto:  ^rlight.GtaoAuto,  // the AUTO resolution's choice, kept by the caller across frames
    overlays: []rp.Overlay,      // lines and points, tested against the scene's depth (`overlays_ok`)
    edges:    []rp.Overlay,      // shape edges in linear light, under the transparent shapes
    labels:   ^rp.List,          // its labels in the scene (`text_ok`); nil: none
    outline:  bool,              // ring the scene's highlighted instances (`outline_ok`)
    models:   []SceneModel,      // uploaded models placed in the scene (scene_models.odin)
    hook:     SceneHook,         // the caller's own draws among the shapes (particles, splats, impostors); zero: none
}

// Where in the frame the hook is called
SceneStage :: enum {
    OPAQUE,         // after the opaque shapes and models, before the sky: depth test and writes on, no blending
    TRANSPARENT,    // after the transparent shapes and blended parts: depth test on, writes off, premultiplied alpha blending
    SHADOW,         // once per cascade of the sun's shadow map (only when the frame has shadows), its framebuffer and viewport bound: draw the casters
                    // depth only with `view.light` as the shapes' casters do (clip xy = rows 0 and 1 . world, depth 2 z - 1 with z = row 2 . world)
    DEPTH,          // in the ambient occlusion's depth prepass (only when the frame makes one: `hook.depth`, the occlusion or overlays), the scene's
                    // matrices set: write the linear view depth, `dot(world - eye, look)` of `frame`, as the colour (the depth test and writes are on)
    LIGHT_SHADOW,   // once per view of a light's shadow (only when a light asks for shadows), its viewport bound on the light map: draw the casters
                    // depth only placed by `view.light_clip` (a perspective view: clip = light_clip . (world, 1), the hardware depth is compared)
}

// What the hook draws with. rlgl's projection and modelview are the scene's, so raylib's 3D calls (`DrawCube`, a mesh with its own
// shader) draw into the scene's target and depth; the drawer flushes the batch after the hook and puts its own state back.
SceneHookView :: struct {
    stage:        SceneStage,
    frame:        rscene.Frame,         // the shading frame: its sun, sky and tone
    view:         matrix[4, 4]f32,      // column vectors, as `frame.view`
    projection:   matrix[4, 4]f32,      // OpenGL's clip range
    width:        int,
    height:       int,
    linear:       bool,                 // the target is the float one: write linear light, it is tone mapped once after (else display colours)
    multisampled: bool,
    depth:        u32,                  // the linear view depth of the opaque shapes (R32F, the AO prepass) for soft edges; 0 when the frame made none
    // what a receiver of the sun's shadow binds: `ibl` (the sky atlas, whose row `rscene.SHADOW_ROW` holds the cascades) and `shadow` (the depth
    // texture, a hardware compare sampler); the shapes' text reads them with `r_shadow` (rendering/shaders `SHAPES_GLSL`, `R_IBL_TEXEL`, `R_SHADOW_TAP`)
    ibl:          u32,
    shadow:       u32,
    shadow_count: int,                  // cascades of this frame, 0: no shadows (the map is 1 x 1)
    light:        [4][4]f32,            // stage SHADOW: the rows of the cascade `cascade` (row 3 is 0, 0, 1, 0 as the shapes' casters take it)
    cascade:      int,
    light_clip:   matrix[4, 4]f32,      // stage LIGHT_SHADOW: the view's world to clip matrix (OpenGL depth range)
    light_view:   int,                  // and which view of the frame's `LightShadows` it is
    framebuffer:  u32,                  // the framebuffer the stage draws into: a hook that binds its own targets (`HookSurfaceBegin`) ends with `HookSurfaceEnd`
}

// The caller's own draws inside the scene, called once per stage
SceneHook :: struct {
    draw:  proc(data: rawptr, view: SceneHookView),
    data:  rawptr,
    depth: bool,                        // make the linear depth even when neither the occlusion nor overlays ask for it
    // the hook casts into the views of the lights' shadows (stage `.LIGHT_SHADOW`). The views are kept while nothing moved (rscene.LightShadowKey),
    // and the drawer cannot see what the hook draws: `light_version` says it, a number the caller changes whenever what the hook casts
    // changes; 0 means it always may have, so the views are drawn every frame
    light_cast:    bool,
    light_version: u64,
}

@(private)
SCENE_VERTEX_HEAD :: `#version 330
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
SCENE_FRAGMENT_OUT :: `
#ifdef R_DEPTH_ONLY
#define R_OUT(world, shaded) out_color = vec4(dot((world) - u_eye, u_look))
#else
#define R_OUT(world, shaded) out_color = (shaded)
#endif
`

@(private)
SCENE_FRAGMENT_HEAD :: `#version 330
uniform mat4 u_view_proj;
uniform vec3 u_eye;
uniform vec3 u_sun_dir;
uniform vec4 u_sun;
uniform vec2 u_tone;
uniform vec4 u_grid;
uniform vec2 u_sky;
uniform sampler2D u_ibl;
uniform sampler2DShadow u_shadow;
uniform sampler2DShadow u_light_map;
uniform sampler2D u_ao;
uniform float u_ao_on;
uniform float u_a2c;
uniform vec3 u_look;
#define R_IBL_TEXEL(p) texelFetch(u_ibl, p, 0)
#define R_AO_TERM (u_ao_on > 0.5 ? texelFetch(u_ao, ivec2(gl_FragCoord.xy), 0).r : 1.0)
#define R_SHADOW_TAP r_hardware_tap
out vec4 out_color;
float r_hardware_tap(vec2 uv, float ref, ivec2 origin, int size) {
	float edge = 0.5 / float(size);
	vec2 p = (clamp(uv, edge, 1.0 - edge) * float(size) + vec2(origin)) / vec2(textureSize(u_shadow, 0));
	return textureLod(u_shadow, vec3(p, ref), 0.0);
}
#define R_LIGHT_SHADOW_TAP r_light_tap
float r_light_tap(vec2 uv, float ref, float dist, ivec2 origin, int size) {
	float edge = 0.5 / float(size);
	vec2 p = (clamp(uv, edge, 1.0 - edge) * float(size) + vec2(origin)) / vec2(textureSize(u_light_map, 0));
	return textureLod(u_light_map, vec3(p, ref), 0.0);
}
`

// cube.glsl: the corner placed by the 3x4 rows, the normal from the derivatives
@(private)
SCENE_CUBE_VERTEX :: `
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
SCENE_CUBE_FRAGMENT :: `
in vec3 v_world;
flat in vec4 v_color;
flat in vec4 v_material;
void main() {
	vec3 n = r_flat_normal(v_world, u_eye);
	vec3 v = normalize(u_eye - v_world);
	R_OUT(v_world, r_shade(n, v, u_sun_dir, u_sun, v_color.rgb, v_material, v_color.a, u_tone, v_world, u_eye));
}
`

// sphere.glsl and capsule.glsl: a box around the shape (sphere: 2 r on every side; capsule: 2 (h + r) along x), the ray traced in the
// fragment shader, which writes the hit's depth
@(private)
SCENE_IMPOSTOR_VERTEX :: `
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
SCENE_IMPOSTOR_FRAGMENT :: `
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
	bool hit = r_capsule_hit(ro, rd, v_center, axis, v_params.x, v_params.y, t, n, coverage);
	vec3 n_obj = r_to_object(n, v_row0, v_row1, v_row2);
	vec3 surface = r_ring_surface(n_obj, v_color.rgb, 0.0);
#else
	bool hit = r_sphere_hit(ro, rd, v_center, v_params.x, t, coverage);
	vec3 n = normalize(ro + t * rd - v_center);
	vec3 n_obj = r_to_object(n, v_row0, v_row1, v_row2);
	vec3 surface = r_ring_surface(n_obj, v_color.rgb, 1.0);
#endif
	if (!hit) {
		discard;
	}
	vec3 world = ro + t * rd;
	vec4 clip = u_view_proj * vec4(world, 1.0);
	gl_FragDepth = clip.z / clip.w * 0.5 + 0.5;
	// multisampled with alpha-to-coverage (u_a2c 1): the colour stays whole and the alpha carries the coverage, which the hardware turns
	// into covered samples; else the silhouette is blended by its coverage
	vec4 shaded = r_shade(n, -rd, u_sun_dir, u_sun, surface, v_material, v_color.a * (u_a2c > 0.5 ? 1.0 : coverage), u_tone, world, u_eye);
	if (u_a2c > 0.5) { shaded.a *= coverage; }
	R_OUT(world, shaded);
}
`

// sky.glsl: one triangle at infinity over the view (`rscene.SkyCorners`), on the far plane: depth 1 and a test of less or equal pass only where no
// opaque shape is
@(private)
SCENE_SKY_VERTEX :: `
uniform vec3 u_corners[3];
out vec3 v_dir;
void main() {
	v_dir = u_corners[0] * in_pos.x + u_corners[1] * in_pos.y + u_corners[2] * in_pos.z;
	gl_Position = u_view_proj * vec4(v_dir, 0.0);
	gl_Position.z = 0.0;
}
`

@(private)
SCENE_SKY_FRAGMENT :: `
in vec3 v_dir;
void main() {
	out_color = r_sky(v_dir, u_sun_dir, u_sky, u_tone);
	gl_FragDepth = 1.0;
}
`

// geom.glsl on a world space triangle: the corner picked by the weights of in_pos, the face normal turned toward the eye
@(private)
SCENE_TRIANGLE_VERTEX :: `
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
SCENE_TRIANGLE_FRAGMENT :: `
in vec3 v_world;
flat in vec3 v_normal;
flat in vec4 v_color;
flat in vec4 v_material;
void main() {
	vec3 n = normalize(v_normal);
	if (dot(n, u_eye - v_world) < 0.0) {
		n = -n;
	}
	vec3 base = r_ground(v_world, n, v_color.rgb, v_material, u_grid);
	R_OUT(v_world, r_shade(n, normalize(u_eye - v_world), u_sun_dir, u_sun, base, v_material, v_color.a, u_tone, v_world, u_eye));
}
`

// The shadow casters of every kind (CUBE, SPHERE, CAPSULE or TRIANGLE defined): placed by the light rows u_light[0..2] into the cascade's
// viewport (u_light[3]: offset.xy, scale), depth only (the light depth l.z, less wins); impostors traced along the light
@(private)
SCENE_CASTER_VERTEX :: `
uniform vec4 u_light[4];
uniform vec4 u_persp;     // a light's perspective view: its position, 1; the sun's: 0 (u_light then holds the three rows and the viewport)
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
	if (u_persp.w > 0.5) {
		gl_Position = vec4(dot(u_light[0], w), dot(u_light[1], w), dot(u_light[2], w), dot(u_light[3], w));
	} else {
		gl_Position = vec4(l.xy * u_light[3].z + u_light[3].xy, 2.0 * l.z - 1.0, 1.0);
	}
}
`

@(private)
SCENE_CASTER_FRAGMENT :: `
uniform vec4 u_light[4];
uniform vec4 u_persp;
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
	bool hit = u_persp.w > 0.5 ? r_caster_hit_persp(v_world, u_persp.xyz, u_light[2], u_light[3], v_center, v_axis, v_params.x, v_params.y, true, d)
		: r_caster_hit(v_world, u_light[2], v_center, v_axis, v_params.x, v_params.y, true, d);
	if (!hit) {
		discard;
	}
	gl_FragDepth = d;
#else
	bool hit = u_persp.w > 0.5 ? r_caster_hit_persp(v_world, u_persp.xyz, u_light[2], u_light[3], v_center, v_axis, 0.0, v_params.x, false, d)
		: r_caster_hit(v_world, u_light[2], v_center, v_axis, 0.0, v_params.x, false, d);
	if (!hit) {
		discard;
	}
	gl_FragDepth = d;
#endif
	out_color = vec4(d);
}
`

@(private)
SCENE_KIND_DEFINES := [rscene.Kind]string{.CUBE = "#define CUBE\n", .SPHERE = "#define SPHERE\n", .CAPSULE = "#define CAPSULE\n", .TRIANGLE = "#define TRIANGLE\n"}

SceneProgram :: struct {
    shader: rl.Shader,
    view_proj, eye, sun_dir, sun, tone, grid, sky, ibl, shadow, corners, light, ao, ao_on, look, a2c, persp, light_map: i32,
}

SceneDrawer :: struct {
    programs:  [rscene.Kind]SceneProgram,
    sky:       SceneProgram,
    casters:   [rscene.Kind]SceneProgram,
    depths:    [rscene.Kind]SceneProgram,        // the prepass of the ambient occlusion: the shape programs with R_DEPTH_ONLY
    model_programs: [SceneModelPass]SceneModelProgram,  // the models' shading and depth only programs (BLEND shades with OPAQUE's)
    model_caster:   SceneModelProgram,
    ao:        AmbientOcclusion,
    ao_ok:     bool,                        // its passes compiled (not on the web)
    shadow:    ShadowMap,            // the sun's light depth, cascades in quadrants (1 x 1 while shadows are off)
    light_shadowed: bool,            // the last draw made views for lights
    light_key:      u64,             // what the light map shows (rscene.LightShadowKey), 0 when it holds nothing: an unchanged scene keeps it
    light_drawn:    int,             // views drawn by the last draw, 0 when the map was kept
    light_view_keys: [rscene.LIGHT_SHADOW_VIEWS_MAX]u64,   // what each view of the map shows (rscene.LightShadowViewKeys): a view whose key stays is not drawn again
    light_hook_version: u64,
    light_map_size: int,
    light_map: ShadowMap,            // the views of the lights' shadows side by side (rscene.LightShadows; 1 x 1 without)
    ibl:       u32,                     // the sky atlas of rendering/scene, RGBA32F
    ibl_version: int,
    // rendering's instanced drawing: one buffer of instance rows, the unit cube (impostor boxes too) and the triangle read it
    instances: InstanceBuffer,
    cube:      InstanceShape,
    triangle:  InstanceShape,
    target:    RenderTarget,
    overlays:  Overlays,             // lines and points against the prepass depth (desktop GL, as the occlusion)
    highlight: Highlight,            // the outline of the highlighted instances, a mask of their depth
    text:      WorldText,            // the labels in the scene with a halo (desktop GL, as the overlays)
    // what loaded: the caller sends overlays, edges, an outline and labels only when it did (else it draws them its own way)
    overlays_ok, outline_ok, text_ok: bool,
    tone:      ToneMap,              // the float scene target and the tone map pass (desktop GL); without it the shapes tone map per fragment
    tone_ok:   bool,
    tone_used: bool,                    // the last SceneDraw went through it
    msaa_used: bool,                    // and its float target was multisampled
    prepass_used: bool,                 // and the opaque shapes went depth only into its samples first
    hook:      SceneHook,               // of the running SceneDraw, for the stages inside the shadow and depth passes
    hook_view: SceneHookView,
}

@(private)
sceneProgramLoad :: proc(p: ^SceneProgram, vertex_main, fragment_main: string, define: string) -> bool {
    return sceneProgramLoadFrom(p, vertex_main, fragment_main, define, SCENE_VERTEX_HEAD)
}

// `vertex_head` starts the vertex text (its version line and inputs), the define follows it
@(private)
sceneProgramLoadFrom :: proc(p: ^SceneProgram, vertex_main, fragment_main: string, define: string, vertex_head: string) -> bool {
    vertex: cstring = strings.clone_to_cstring(strings.concatenate({vertex_head, define, vertex_main}, context.temp_allocator), context.temp_allocator)
    fragment: cstring = strings.clone_to_cstring(strings.concatenate({SCENE_FRAGMENT_HEAD, define, SCENE_FRAGMENT_OUT, SCENE_SHAPES_GLSL, fragment_main}, context.temp_allocator), context.temp_allocator)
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
    p.light = rl.GetShaderLocation(p.shader, "u_light")
    p.persp = rl.GetShaderLocation(p.shader, "u_persp")
    p.light_map = rl.GetShaderLocation(p.shader, "u_light_map")
    p.ao = rl.GetShaderLocation(p.shader, "u_ao")
    p.ao_on = rl.GetShaderLocation(p.shader, "u_ao_on")
    p.look = rl.GetShaderLocation(p.shader, "u_look")
    p.a2c = rl.GetShaderLocation(p.shader, "u_a2c")
    return true
}

// After InitWindow. False when a shader did not compile.
SceneDrawerInit :: proc(r: ^SceneDrawer, config: SceneConfig) -> bool {
    ok: bool = sceneProgramLoad(&r.programs[.CUBE], SCENE_CUBE_VERTEX, SCENE_CUBE_FRAGMENT, "") &&
        sceneProgramLoad(&r.programs[.SPHERE], SCENE_IMPOSTOR_VERTEX, SCENE_IMPOSTOR_FRAGMENT, "") &&
        sceneProgramLoad(&r.programs[.CAPSULE], SCENE_IMPOSTOR_VERTEX, SCENE_IMPOSTOR_FRAGMENT, "#define CAPSULE\n") &&
        sceneProgramLoad(&r.programs[.TRIANGLE], SCENE_TRIANGLE_VERTEX, SCENE_TRIANGLE_FRAGMENT, "") &&
        sceneProgramLoad(&r.sky, SCENE_SKY_VERTEX, SCENE_SKY_FRAGMENT, "")
    if !ok { return false }
    for kind in rscene.Kind {
        if !sceneProgramLoad(&r.casters[kind], SCENE_CASTER_VERTEX, SCENE_CASTER_FRAGMENT, SCENE_KIND_DEFINES[kind]) { return false }
    }
    ok = sceneProgramLoad(&r.depths[.CUBE], SCENE_CUBE_VERTEX, SCENE_CUBE_FRAGMENT, "#define R_DEPTH_ONLY\n") &&
        sceneProgramLoad(&r.depths[.SPHERE], SCENE_IMPOSTOR_VERTEX, SCENE_IMPOSTOR_FRAGMENT, "#define R_DEPTH_ONLY\n") &&
        sceneProgramLoad(&r.depths[.CAPSULE], SCENE_IMPOSTOR_VERTEX, SCENE_IMPOSTOR_FRAGMENT, "#define R_DEPTH_ONLY\n#define CAPSULE\n") &&
        sceneProgramLoad(&r.depths[.TRIANGLE], SCENE_TRIANGLE_VERTEX, SCENE_TRIANGLE_FRAGMENT, "#define R_DEPTH_ONLY\n") &&
        sceneModelsLoad(r)
    if !ok { return false }
    r.ao_ok = AO_AVAILABLE && AoLoad(&r.ao)
    // the overlays test against the occlusion's depth prepass, so they need its passes; the outline needs its depth targets
    r.overlays_ok = r.ao_ok && OverlaysLoad(&r.overlays, config.overlay_capacity)
    r.outline_ok = r.ao_ok && HighlightLoad(&r.highlight)
    r.text_ok = len(config.font) > 0 && WorldTextLoad(&r.text, config.font, config.glyphs)
    r.tone_ok = ToneMapLoad(&r.tone)
    if !ShadowMapResize(&r.shadow, 1) || !ShadowMapResize(&r.light_map, 1) { return false }
    if !InstanceBufferLoad(&r.instances, config.instance_capacity, size_of(rscene.Instance), 6) { return false }
    corners: [8][3]f32 = rscene.CUBE_CORNERS
    indices: [36]u16 = rscene.CUBE_INDICES
    weights: [3][3]f32 = rscene.TRIANGLE_CORNERS
    corner_floats: []f32 = ([^]f32)(&corners)[:8 * 3]
    weight_floats: []f32 = ([^]f32)(&weights)[:3 * 3]
    return InstanceShapeLoad(&r.cube, &r.instances, corner_floats, 3, indices[:]) && InstanceShapeLoad(&r.triangle, &r.instances, weight_floats, 3)
}

SceneDrawerUnload :: proc(r: ^SceneDrawer) {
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
    sceneModelsUnload(r)
    AoUnload(&r.ao)
    OverlaysUnload(&r.overlays)
    HighlightUnload(&r.highlight)
    WorldTextUnload(&r.text)
    ToneMapUnload(&r.tone)
    ShadowMapUnload(&r.shadow)
    ShadowMapUnload(&r.light_map)
    if r.ibl != 0 { rlgl.UnloadTexture(r.ibl) }
    InstanceShapeUnload(&r.cube)
    InstanceShapeUnload(&r.triangle)
    InstanceBufferUnload(&r.instances)
    TargetUnload(&r.target)
    r^ = {}
}

// A scenePerspective projection of OpenGL's clip range (rlgl's depth test: less, cleared to 1)
@(private)
scenePerspective :: proc(fov_degrees, aspect, near, far: f32) -> matrix[4, 4]f32 {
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
sceneProgramUse :: proc(r: ^SceneDrawer, p: ^SceneProgram, frame: rscene.Frame, view_proj: rl.Matrix) {
    rlgl.EnableShader(p.shader.id)
    rlgl.ActiveTextureSlot(0)
    rlgl.EnableTexture(r.ibl)
    unit: i32 = 0
    rlgl.SetUniform(p.ibl, &unit, i32(rl.ShaderUniformDataType.SAMPLER2D), 1)
    // with shadows off the shader reads nothing from it: the 1 x 1 map keeps the shadow sampler on a depth texture
    rlgl.ActiveTextureSlot(1)
    rlgl.EnableTexture(r.shadow.texture)
    shadow_unit: i32 = 1
    rlgl.SetUniform(p.shadow, &shadow_unit, i32(rl.ShaderUniformDataType.SAMPLER2D), 1)
    rlgl.ActiveTextureSlot(3)
    rlgl.EnableTexture(r.light_map.texture)
    light_map_unit: i32 = 3
    rlgl.SetUniform(p.light_map, &light_map_unit, i32(rl.ShaderUniformDataType.SAMPLER2D), 1)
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
sceneUpload :: proc(r: ^SceneDrawer, instances: []rscene.Instance) -> int {
    count: int = min(len(instances), r.instances.capacity)
    InstanceBufferUpdate(&r.instances, raw_data(instances), 0, count)
    return count
}

@(private)
sceneDrawKind :: proc(r: ^SceneDrawer, kind: rscene.Kind, instances: []rscene.Instance, frame: rscene.Frame, view_proj: rl.Matrix, coverage: bool = false) {
    if len(instances) == 0 { return }
    count: int = sceneUpload(r, instances)
    p: ^SceneProgram = &r.programs[kind]
    sceneProgramUse(r, p, frame, view_proj)
    // `coverage`: the opaque shapes of a multisampled target; only the impostors have a silhouette of their own to cover
    a2c: bool = coverage && (kind == .SPHERE || kind == .CAPSULE)
    a2c_value: f32 = 1 if a2c else 0
    if p.a2c >= 0 { rlgl.SetUniform(p.a2c, &a2c_value, i32(rl.ShaderUniformDataType.FLOAT), 1) }
    if a2c { AlphaToCoverage(true) }
    defer if a2c { AlphaToCoverage(false) }
    if kind == .CUBE {
        rlgl.EnableBackfaceCulling()
    } else {
        // impostor boxes from the inside too (the eye may sit in one), triangles of meshes from both sides
        rlgl.DisableBackfaceCulling()
    }
    sceneDrawInstances(r, kind, count)
    rlgl.DisableShader()
}

@(private)
sceneDrawInstances :: proc(r: ^SceneDrawer, kind: rscene.Kind, count: int) {
    InstanceShapeDraw(&r.triangle if kind == .TRIANGLE else &r.cube, 0, count)
}

// The shadow map: every opaque shape once per cascade (both faces: a caster's back may be what the light sees first
// at a grazing angle, and a mesh has no inside)
@(private)
sceneDrawShadows :: proc(r: ^SceneDrawer, scene: ^rscene.Scene, models: []SceneModel, s: rscene.Shadow) {
    if !ShadowMapResize(&r.shadow, s.map_size) || !ShadowMapBegin(&r.shadow) { return }
    rlgl.DisableBackfaceCulling()
    for kind in rscene.Kind {
        opaque, _ := rscene.SceneInstances(scene, kind)
        count: int = sceneUpload(r, opaque)
        if count == 0 { continue }
        p: ^SceneProgram = &r.casters[kind]
        rlgl.EnableShader(p.shader.id)
        for c in 0 ..< s.count {
            // a viewport per cascade: a shape larger than its cascade must not reach into the next quadrant
            ShadowMapCascade(&r.shadow, c, s.count)
            light: [4][4]f32 = {s.fits[c].rows[0], s.fits[c].rows[1], s.fits[c].rows[2], {0, 0, 1, 0}}
            rlgl.SetUniform(p.light, &light, i32(rl.ShaderUniformDataType.VEC4), 4)
            ortho: [4]f32
            rlgl.SetUniform(p.persp, &ortho, i32(rl.ShaderUniformDataType.VEC4), 1)
            sceneDrawInstances(r, kind, count)
        }
        rlgl.DisableShader()
    }
    if len(models) > 0 {
        for c in 0 ..< s.count {
            ShadowMapCascade(&r.shadow, c, s.count)
            light: [4][4]f32 = {s.fits[c].rows[0], s.fits[c].rows[1], s.fits[c].rows[2], {0, 0, 1, 0}}
            sceneModelsCast(r, models, &light, {})
        }
    }
    if r.hook.draw != nil {
        for c in 0 ..< s.count {
            ShadowMapCascade(&r.shadow, c, s.count)
            view: SceneHookView = r.hook_view
            view.stage = .SHADOW
            view.cascade = c
            view.light = {s.fits[c].rows[0], s.fits[c].rows[1], s.fits[c].rows[2], {0, 0, 1, 0}}
            rlgl.DisableBackfaceCulling()
            sceneHookCall(r, r.hook, view)
        }
    }
    rlgl.EnableBackfaceCulling()
    rlgl.DisableDepthTest()
    ShadowMapEnd(&r.shadow)
}

// The views of the lights' shadows (rscene.LightShadowFit): the same casters, drawn once per view with its perspective matrix into the view's square
// of the map
@(private)
sceneDrawLightShadows :: proc(r: ^SceneDrawer, scene: ^rscene.Scene, models: []SceneModel, frame: rscene.Frame, s: rscene.LightShadows, redraw: [rscene.LIGHT_SHADOW_VIEWS_MAX]bool, whole: bool) {
    if !ShadowMapResizeRect(&r.light_map, rscene.LIGHT_SHADOW_SIZE * rscene.LIGHT_SHADOW_COLUMNS, rscene.LIGHT_SHADOW_SIZE * ((rscene.LIGHT_SHADOW_VIEWS_MAX + rscene.LIGHT_SHADOW_COLUMNS - 1) / rscene.LIGHT_SHADOW_COLUMNS)) || !ShadowMapBegin(&r.light_map, whole) { return }
    if !whole {
        // only the views that changed: their tiles are cleared, the others stay
        for v in 0 ..< s.count {
            if !redraw[v] { continue }
            origin: [2]int = rscene.LightShadowOrigin(v)
            ShadowMapClearRect(&r.light_map, origin.x, origin.y, rscene.LIGHT_SHADOW_SIZE, rscene.LIGHT_SHADOW_SIZE)
        }
    }
    rlgl.DisableBackfaceCulling()
    for kind in rscene.Kind {
        opaque, _ := rscene.SceneInstances(scene, kind)
        count: int = sceneUpload(r, opaque)
        if count == 0 { continue }
        p: ^SceneProgram = &r.casters[kind]
        rlgl.EnableShader(p.shader.id)
        for v in 0 ..< s.count {
            if !redraw[v] { continue }
            origin: [2]int = rscene.LightShadowOrigin(v)
            ShadowMapRect(&r.light_map, origin.x, origin.y, rscene.LIGHT_SHADOW_SIZE, rscene.LIGHT_SHADOW_SIZE)
            light, persp := lightViewUniforms(frame, s.views[v])
            rlgl.SetUniform(p.light, &light, i32(rl.ShaderUniformDataType.VEC4), 4)
            rlgl.SetUniform(p.persp, &persp, i32(rl.ShaderUniformDataType.VEC4), 1)
            sceneDrawInstances(r, kind, count)
        }
        rlgl.DisableShader()
    }
    if len(models) > 0 {
        for v in 0 ..< s.count {
            if !redraw[v] { continue }
            origin: [2]int = rscene.LightShadowOrigin(v)
            ShadowMapRect(&r.light_map, origin.x, origin.y, rscene.LIGHT_SHADOW_SIZE, rscene.LIGHT_SHADOW_SIZE)
            light, persp := lightViewUniforms(frame, s.views[v])
            sceneModelsCast(r, models, &light, persp)
        }
    }
    if r.hook.draw != nil && r.hook.light_cast {
        for v in 0 ..< s.count {
            if !redraw[v] { continue }
            origin: [2]int = rscene.LightShadowOrigin(v)
            ShadowMapRect(&r.light_map, origin.x, origin.y, rscene.LIGHT_SHADOW_SIZE, rscene.LIGHT_SHADOW_SIZE)
            view: SceneHookView = r.hook_view
            view.stage = .LIGHT_SHADOW
            view.light_clip = s.views[v].clip
            view.light_view = v
            rlgl.DisableBackfaceCulling()
            sceneHookCall(r, r.hook, view)
        }
    }
    rlgl.EnableBackfaceCulling()
    rlgl.DisableDepthTest()
    ShadowMapEnd(&r.light_map)
}

// The rows of a view's world to clip matrix for the casters' `u_light`, and its eye with the perspective flag for `u_persp`
@(private)
lightViewUniforms :: proc(frame: rscene.Frame, view: rscene.LightShadowView) -> (light: [4][4]f32, persp: [4]f32) {
    m: matrix[4, 4]f32 = view.clip
    for row in 0 ..< 4 { light[row] = {m[row, 0], m[row, 1], m[row, 2], m[row, 3]} }
    l: rscene.Light = frame.lights[view.light]
    persp = {l.position.x, l.position.y, l.position.z, 1}
    return
}

// Waits until the GPU finished the frame sent before (for timing)
SceneDrawerWait :: proc(r: ^SceneDrawer) {
    GpuWait()
}

// The last `SceneDraw` made the ambient occlusion
SceneOcclusion :: proc(r: ^SceneDrawer) -> bool {
    return r.ao.result != 0
}

// The last ambient occlusion was made at half resolution (`Settings.ao_resolution`)
SceneOcclusionHalf :: proc(r: ^SceneDrawer) -> bool {
    return r.ao.result != 0 && r.ao.result_half
}

// How many light views the last `SceneDraw` drew: 0 when nothing that they show had moved and the map of the frame before was kept
SceneLightViewsDrawn :: proc(r: ^SceneDrawer) -> int {
    return r.light_drawn
}

// The last `SceneDraw` drew shadow views for lights
SceneLightShadows :: proc(r: ^SceneDrawer) -> bool {
    return r.light_shadowed
}

// The last `SceneDraw` drew the scene into the float target and tone mapped it once
SceneToneMapped :: proc(r: ^SceneDrawer) -> bool {
    return r.tone_used
}

// The last `SceneDraw` drew into a multisampled float target (`Settings.msaa`)
SceneMultisampled :: proc(r: ^SceneDrawer) -> bool {
    return r.msaa_used
}

// The last `SceneDraw` drew the opaque shapes depth only into the multisampled target first (`Settings.msaa_prepass`)
ScenePrepassed :: proc(r: ^SceneDrawer) -> bool {
    return r.prepass_used
}

// gfx/gtao.c: the linear depth of the opaque shapes, then rendering's passes; the shapes read `r.ao.result` (sceneProgramUse)
@(private)
sceneDrawOcclusion :: proc(r: ^SceneDrawer, scene: ^rscene.Scene, models: []SceneModel, frame: rscene.Frame, view_proj: rl.Matrix) {
    sceneDrawDepth(r, scene, models, frame, view_proj)
    AoRun(&r.ao, frame.gtao, frame.fov_degrees)
}

// The linear view depth of the opaque shapes into the occlusion's prepass target, which the occlusion and the overlays read
@(private)
sceneDrawDepth :: proc(r: ^SceneDrawer, scene: ^rscene.Scene, models: []SceneModel, frame: rscene.Frame, view_proj: rl.Matrix) {
    AoDepthBegin(&r.ao)
    for kind in rscene.Kind {
        opaque, _ := rscene.SceneInstances(scene, kind)
        if len(opaque) == 0 { continue }
        count: int = sceneUpload(r, opaque)
        sceneProgramUse(r, &r.depths[kind], frame, view_proj)
        if kind == .CUBE { rlgl.EnableBackfaceCulling() } else { rlgl.DisableBackfaceCulling() }
        sceneDrawInstances(r, kind, count)
        rlgl.DisableShader()
    }
    sceneModelsDraw(r, models, .DEPTH, frame, view_proj)
    if r.hook.draw != nil {
        view: SceneHookView = r.hook_view
        view.stage = .DEPTH
        view.frame = frame
        sceneHookCall(r, r.hook, view)
    }
    rlgl.EnableBackfaceCulling()
    AoDepthEnd(&r.ao)
}

// The highlighted instances alone into the highlight's depth target, with the prepass programs (the mask of their full projection)
@(private)
sceneDrawHighlightDepth :: proc(r: ^SceneDrawer, scene: ^rscene.Scene, frame: rscene.Frame, view_proj: rl.Matrix) {
    HighlightDepthBegin(&r.highlight)
    for kind in rscene.Kind {
        selected: []rscene.Instance = rscene.SceneHighlight(scene, kind)
        if len(selected) == 0 { continue }
        count: int = sceneUpload(r, selected)
        sceneProgramUse(r, &r.depths[kind], frame, view_proj)
        if kind == .CUBE { rlgl.EnableBackfaceCulling() } else { rlgl.DisableBackfaceCulling() }
        sceneDrawInstances(r, kind, count)
        rlgl.DisableShader()
    }
    rlgl.EnableBackfaceCulling()
    HighlightDepthEnd(&r.highlight)
}

// After the opaque shapes, before the transparent ones (DrawScene): no depth write
@(private)
sceneDrawSky :: proc(r: ^SceneDrawer, frame: rscene.Frame, view_proj: rl.Matrix, aspect: f32) {
    sceneProgramUse(r, &r.sky, frame, view_proj)
    corners: [3]rscene.Vec3 = rscene.SkyCorners(frame, aspect)
    rlgl.SetUniform(r.sky.corners, &corners, i32(rl.ShaderUniformDataType.VEC3), 3)
    rlgl.DisableBackfaceCulling()
    rlgl.DisableDepthMask()
    // one instance of the triangle, whatever row 0 of the buffer holds: the sky's vertex shader reads only the corner weights
    InstanceShapeDraw(&r.triangle, 0, 1)
    rlgl.EnableDepthMask()
    rlgl.DisableShader()
}

// The hook of a stage with rlgl's matrices set to the scene's; the stage's state again after it, whatever the hook changed
@(private)
sceneHookCall :: proc(r: ^SceneDrawer, hook: SceneHook, view: SceneHookView) {
    if hook.draw == nil { return }
    rlgl.DrawRenderBatchActive()
    view: SceneHookView = view
    view.framebuffer, _ = currentTarget()
    saved_projection: rl.Matrix = rlgl.GetMatrixProjection()
    saved_modelview: rl.Matrix = rlgl.GetMatrixModelview()
    rlgl.SetMatrixProjection(rl.Matrix(view.projection))
    rlgl.SetMatrixModelview(rl.Matrix(view.view))
    hook.draw(hook.data, view)
    rlgl.DrawRenderBatchActive()
    rlgl.SetMatrixProjection(saved_projection)
    rlgl.SetMatrixModelview(saved_modelview)
    rlgl.DisableShader()
    rlgl.EnableDepthTest()
    rlgl.EnableBackfaceCulling()
    if view.stage == .SHADOW || view.stage == .DEPTH || view.stage == .LIGHT_SHADOW { return }
    if view.stage == .OPAQUE {
        rl.EndBlendMode()
        rlgl.EnableDepthMask()
    } else {
        rl.BeginBlendMode(.ALPHA_PREMULTIPLY)
        rlgl.DisableDepthMask()
    }
}

// The tile masks of the local lights (rendering/scene lights.odin), rows of the sky atlas written each frame; one set for every drawer, as
// SceneDraw uploads it at once
light_tile_texels: [rscene.SKY_WIDTH * rscene.TILES_ROWS_MAX][4]f32

// Draws the scene of `inputs` into the drawer's render texture of `width` x `height` (made again when the size changes) over `background`.
// Answers the texture, upside down as OpenGL render textures are.
SceneDraw :: proc(r: ^SceneDrawer, inputs: SceneInputs, width, height: int, background: rl.Color) -> ^rl.Texture2D {
    TargetFit(&r.target, width, height)
    frame: rscene.Frame = inputs.frame
    scene: ^rscene.Scene = inputs.scene
    if r.ibl == 0 || r.ibl_version != frame.ibl_version {
        pixels: [][4]f32 = inputs.sky.pixels
        format: i32 = i32(rl.PixelFormat.UNCOMPRESSED_R32G32B32A32)
        if r.ibl == 0 {
            r.ibl = rlgl.LoadTexture(raw_data(pixels), rscene.SKY_WIDTH, rscene.SKY_HEIGHT, format, 1)
        } else {
            rlgl.UpdateTexture(r.ibl, 0, 0, rscene.SKY_WIDTH, rscene.SKY_HEIGHT, format, raw_data(pixels))
        }
        r.ibl_version = frame.ibl_version
    }
    aspect: f32 = f32(width) / f32(max(height, 1))
    shadow: rscene.Shadow = rscene.ShadowFit(frame, aspect, inputs.shadow)
    texels: [rscene.SHADOW_TEXELS][4]f32 = rscene.ShadowTexels(shadow, frame)
    rlgl.UpdateTexture(r.ibl, 0, rscene.SHADOW_ROW, rscene.SHADOW_TEXELS, 1, i32(rl.PixelFormat.UNCOMPRESSED_R32G32B32A32), &texels)
    tiles: rscene.LightTiles = rscene.LightTilesMake(frame, width, height, true, light_tile_texels[:])
    light_shadows: rscene.LightShadows = rscene.LightShadowFit(frame) if SHADOWS_AVAILABLE else {}
    lights: [rscene.LIGHTS_TEXELS][4]f32 = rscene.LightTexels(frame, tiles, light_shadows.count > 0)
    rlgl.UpdateTexture(r.ibl, 0, rscene.LIGHTS_ROW, rscene.LIGHTS_TEXELS, 1, i32(rl.PixelFormat.UNCOMPRESSED_R32G32B32A32), &lights)
    if light_shadows.count > 0 {
        shadow_texels: [rscene.LIGHT_SHADOW_TEXELS][4]f32 = rscene.LightShadowTexels(light_shadows)
        rlgl.UpdateTexture(r.ibl, rscene.LIGHT_SHADOW_TEXEL0, rscene.LIGHTS_ROW, rscene.LIGHT_SHADOW_TEXELS, 1, i32(rl.PixelFormat.UNCOMPRESSED_R32G32B32A32), &shadow_texels)
    }
    if tiles.size > 0 {
        rlgl.UpdateTexture(r.ibl, 0, rscene.TILES_ROW, rscene.SKY_WIDTH, i32(tiles.grid_h), i32(rl.PixelFormat.UNCOMPRESSED_R32G32B32A32), raw_data(light_tile_texels[:]))
    }
    projection: matrix[4, 4]f32 = scenePerspective(frame.fov_degrees, aspect, frame.near, frame.far)
    r.hook = inputs.hook
    r.hook_view = {
        frame = frame, view = frame.view, projection = projection, width = width, height = height,
        ibl = r.ibl, shadow_count = shadow.count,
    }
    if shadow.count > 0 { sceneDrawShadows(r, scene, inputs.models, shadow) }
    r.light_shadowed = light_shadows.count > 0
    r.light_drawn = 0
    if light_shadows.count > 0 {
        key: u64 = rscene.LightShadowKey(scene, light_shadows, sceneModelsLightKey(inputs.models) ~ inputs.hook.light_version * 0x9E3779B97F4A7C15)
        hook_moves: bool = inputs.hook.light_cast && inputs.hook.light_version == 0
        if key != r.light_key || r.light_map.size <= 1 || hook_moves {
            // a view whose own key stayed keeps its tile (the hook's casts are in no key: the whole map when it moves or it changed its version)
            caster_store: [16]rscene.LightCaster
            view_keys: [rscene.LIGHT_SHADOW_VIEWS_MAX]u64
            rscene.LightShadowViewKeys(scene, light_shadows, sceneModelsLightCasters(inputs.models, caster_store[:]), inputs.hook.light_version * 0x9E3779B97F4A7C15, &view_keys)
            whole: bool = r.light_key == 0 || r.light_map.size <= 1 || hook_moves || len(inputs.models) > len(caster_store) || inputs.hook.light_cast && inputs.hook.light_version != r.light_hook_version
            redraw: [rscene.LIGHT_SHADOW_VIEWS_MAX]bool
            drawn: int
            for v in 0 ..< light_shadows.count {
                redraw[v] = whole || view_keys[v] != r.light_view_keys[v]
                if redraw[v] { drawn += 1 }
            }
            whole = whole || drawn == light_shadows.count
            sceneDrawLightShadows(r, scene, inputs.models, frame, light_shadows, redraw, whole)
            r.light_view_keys = view_keys
            r.light_key, r.light_drawn, r.light_hook_version = key, drawn, inputs.hook.light_version
        }
    } else {
        r.light_key = 0
        if r.light_map.size > 1 { ShadowMapResize(&r.light_map, 1) }
    }
    r.hook_view.shadow = r.shadow.texture
    view_proj: rl.Matrix = rl.Matrix(projection * frame.view)
    r.ao.result = 0
    overlays: []rp.Overlay = inputs.overlays if r.overlays_ok else nil
    edges: []rp.Overlay = inputs.edges if r.overlays_ok else nil
    depth_ok: bool = false
    highlight: bool = inputs.outline && r.outline_ok && rscene.SceneHighlightAny(scene)
    if (frame.ao || len(overlays) > 0 || len(edges) > 0 || (inputs.hook.draw != nil && inputs.hook.depth)) && r.ao_ok && AoFit(&r.ao, width, height) {
        depth_ok = true
        ao_frame: rscene.Frame = frame
        if !frame.ao {
            sceneDrawDepth(r, scene, inputs.models, frame, view_proj)
        } else if inputs.ao_auto != nil && rscene.AoResolve(&ao_frame, inputs.ao_auto, width, height) {
            // the automatic resolution times the passes (the depth prepass included) between two waits, on a few frames only
            GpuWait()
            start: time.Tick = time.tick_now()
            sceneDrawOcclusion(r, scene, inputs.models, ao_frame, view_proj)
            GpuWait()
            rscene.AoTimed(inputs.ao_auto, f32(time.duration_milliseconds(time.tick_since(start))))
        } else {
            sceneDrawOcclusion(r, scene, inputs.models, ao_frame, view_proj)
        }
    }
    highlight = highlight && HighlightFit(&r.highlight, width, height)
    if highlight { sceneDrawHighlightDepth(r, scene, frame, view_proj) }
    rl.BeginTextureMode(r.target.texture)
    rl.ClearBackground(background)
    // the official renderer's order: the scene (transparent shapes blended in linear light) into a float target, tone mapped once; a
    // negative saturation makes the shapes' r_tonemap hand out linear light
    hdr: bool = frame.float_target && r.tone_ok && ToneMapFit(&r.tone, width, height, rscene.SCENE_SAMPLES if frame.msaa else 1)
    // a driver without a multisampled half float target draws a single sampled one
    if frame.float_target && r.tone_ok && !hdr && frame.msaa { hdr = ToneMapFit(&r.tone, width, height) }
    msaa: bool = hdr && r.tone.samples > 1
    r.msaa_used = msaa
    r.prepass_used = false
    r.tone_used = hdr
    shading: rscene.Frame = frame
    if hdr {
        shading.tone.y = -1
        ToneMapBegin(&r.tone)
    }
    rlgl.DrawRenderBatchActive()
    rlgl.EnableDepthTest()
    if frame.msaa_prepass && msaa {
        // depth only into the samples: the shading below then passes LEQUAL only where it is what is seen
        ColorWrites(false)
        for kind in rscene.PREPASS_KINDS {
            opaque, _ := rscene.SceneInstances(scene, kind)
            if len(opaque) == 0 { continue }
            count: int = sceneUpload(r, opaque)
            sceneProgramUse(r, &r.depths[kind], frame, view_proj)
            if kind == .CUBE { rlgl.EnableBackfaceCulling() } else { rlgl.DisableBackfaceCulling() }
            sceneDrawInstances(r, kind, count)
            rlgl.DisableShader()
        }
        sceneModelsDraw(r, inputs.models, .DEPTH, frame, view_proj)
        rlgl.DrawRenderBatchActive()
        ColorWrites(true)
        r.prepass_used = true
    }
    for kind in rscene.Kind {
        opaque, _ := rscene.SceneInstances(scene, kind)
        sceneDrawKind(r, kind, opaque, shading, view_proj, msaa)
    }
    sceneModelsDraw(r, inputs.models, .OPAQUE, shading, view_proj)
    hook_view: SceneHookView = {
        stage = .OPAQUE, frame = shading, view = frame.view, projection = projection, width = width, height = height,
        linear = hdr, multisampled = msaa, depth = r.ao.depth.texture if depth_ok else 0,
        ibl = r.ibl, shadow = r.shadow.texture, shadow_count = shadow.count,
    }
    sceneHookCall(r, inputs.hook, hook_view)
    sceneDrawSky(r, shading, view_proj, aspect)
    // the edges of the opaque shapes in linear light, under the transparent shapes, as `RenderEdgesInMSAA` of the official renderer
    if hdr && depth_ok {
        OverlaysDraw(&r.overlays, edges, view_proj, rl.Matrix(frame.view), frame.fov_degrees, width, height, r.ao.depth.texture)
        rlgl.EnableDepthTest()
    }
    rl.BeginBlendMode(.ALPHA_PREMULTIPLY)
    rlgl.DisableDepthMask()
    for kind in rscene.Kind {
        _, clear := rscene.SceneInstances(scene, kind)
        sceneDrawKind(r, kind, clear, shading, view_proj)
    }
    sceneModelsDraw(r, inputs.models, .BLEND, shading, view_proj)
    hook_view.stage = .TRANSPARENT
    sceneHookCall(r, inputs.hook, hook_view)
    rlgl.EnableDepthMask()
    rl.EndBlendMode()
    rlgl.EnableBackfaceCulling()
    rlgl.DisableDepthTest()
    if hdr {
        ToneMapEnd(&r.tone)
        ToneMapDraw(&r.tone, frame.tone, frame.dither)
    }
    if highlight { HighlightDraw(&r.highlight, HIGHLIGHT_SELECT_COLOR, HIGHLIGHT_SELECT_THICKNESS) }
    // without the float target the edges go over the tone mapped scene (their linear colours read as display colours there)
    if depth_ok && !hdr { OverlaysDraw(&r.overlays, edges, view_proj, rl.Matrix(frame.view), frame.fov_degrees, width, height, r.ao.depth.texture) }
    if depth_ok { OverlaysDraw(&r.overlays, overlays, view_proj, rl.Matrix(frame.view), frame.fov_degrees, width, height, r.ao.depth.texture) }
    if r.text_ok && inputs.labels != nil {
        count: int = rp.TextGlyphs(inputs.labels, &r.text.atlas, r.text.glyphs)
        WorldTextDraw(&r.text, r.text.glyphs[:count], view_proj, rl.Matrix(frame.view), width, height)
    }
    rl.EndTextureMode()
    return &r.target.texture.texture
}
