package render_karl2d

// The GPU scene of rendering/scene drawn by the 3D layer of the Karl2D fork with its depth buffer and the shape shaders of shapes.odin (a
// custom shader per kind: shaders/shapes_karl2d.glsl with rendering/shaders' shapes spliced in, shapes_karl2d.hlsl for D3D11), instances
// of six texels, the unit cube for cubes and impostor proxies, three corners for the triangles. The order of the official renderer, as the
// raylib glue's scene_drawer.odin: the casters into the layer's sun shadow (`r3d_shadow_begin`, a depth texture read with hardware
// compares; `R_LAYER_CASTER` shaders: SIMPLE one map, CASCADED the four cascades of rendering/scene in its quadrants), the depth prepass and
// ambient occlusion, then into the float target the opaque shapes, the sky, the edges, the transparent ones far to near (premultiplied,
// depth tested, not written), one tone map pass, the outline, the overlays and the labels. The opaque instances are written once a frame
// into an instance buffer per kind that lives as long as the drawer, and the cascades and the scene draw from it (`r3d_draw_buffer`); the
// transparent ones from a smaller buffer per kind, the sky from a buffer of its one instance. A draw from the caller's memory
// (`r3d_draw_packed`) maps the layer's whole shared instance texture with discard on D3D11 (about 0.17 ms a call on a desktop GPU), so only
// transparent instances past `SCENE_TRANSPARENT_CAPACITY` of a kind still go that way. Uploaded models stand among the shapes
// (`SceneInputs.models`, scene_models.odin), and the caller draws its own things after the opaque and after the transparent shapes
// (`SceneInputs.hook`).

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:time"
import k2 "../../karl2d"
import rlight "../lighting"
import rp "../projected"
import rscene "../scene"
import rshaders "../shaders"

@(private)
SCENE_SHAPES_GLSL :: rshaders.LIGHTING_GLSL + rshaders.SHAPES_GLSL

// The storage and capacities of a scene drawer, given once (GPU memory: an instance buffer per kind at its capacity)
SceneConfig :: struct {
    shape_capacity:     int,             // opaque cubes, spheres and capsules a frame, each
    triangle_capacity:  int,             // opaque triangles a frame
    highlight_capacity: int,             // highlighted instances of a cube, sphere or capsule kind a frame
    highlight_triangle_capacity: int,    // highlighted triangles a frame
    overlay_capacity:   int,             // lines and points a frame
    edge_capacity:      int,             // shape edges a frame
    font:               []u8,            // the face of the labels (TrueType); empty: no labels
    glyphs:             []rp.TextGlyph,  // the glyphs of a frame's labels
    model_capacity:     int,             // models a frame (`SceneInputs.models`), at most SCENE_MODELS_MAX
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
    models:   []SceneModel,      // uploaded models placed in the scene; past `SceneConfig.model_capacity` they are left out
    hook:     SceneHook,         // the caller's own draws among the shapes (particles, splats, impostors); zero: none
}

// Where in the frame the hook is called
SceneStage :: enum {
    OPAQUE,         // after the opaque shapes and models, before the sky: an opaque material is depth tested and written
    TRANSPARENT,    // after the transparent shapes and blended parts: a blended material (`R3d_Material.blend`) writes no depth
    SHADOW,         // once per cascade of the layer's sun shadow (only when the frame has shadows), inside `r3d_shadow_begin`: `r3d_draw_*` casts depth only,
                    // from the light (the layer's camera is the light there: a shader that needs the viewer gets it from `view.camera`)
    DEPTH,          // in the ambient occlusion's depth prepass (only when the frame makes one: `hook.depth`, the occlusion or overlays), inside a scene of
                    // the camera: write the linear view depth, `-(view * world).z`, as the colour
    HALF_DEPTH,     // only with `SceneHook.half`: once per frame OUTSIDE any scene of the layer, before the shadows, with the linear view depth in
                    // `view.depth`: the hook may `set_render_texture` and run scenes (a scene consumes the layer's shadow map, which is why this is first)
    HALF,           // only with `SceneHook.half`: outside any scene, after the shadows of the frame: a scene the hook runs with `view.camera` and
                    // `view.environment` receives the sun's shadow. The drawer sets its own target again after and makes the shadows again for its scene
    LIGHT_SHADOW,   // once per view of a light's shadow (only when a light asks for shadows and `SceneHook.light_cast`), inside the scene of the view whose
                    // camera is the light (`view.camera`): the layer has no viewport, so a hook's shader moves the clip position into the view's tile
                    // (`view.light_tile`) and writes the distance from the light packed into the colour, as the casters of shapes_karl2d.glsl do
                    // (`R_LIGHT_VIEW`: r_light_remap, r_light_pack, a discard outside the tile). A hook's casters are opaque draws
}

// What the hook draws with: it is called inside the layer's scene of the target (`r3d_begin_scene` with `camera` and `environment`), so
// `r3d_draw_*` draws into the scene's target and depth. A draw from the caller's memory maps the layer's shared instance texture on D3D11
// (`r3d_draw_one`, `r3d_draw_packed`: about 0.17 ms a call): many instances go through an `R3d_Instance_Buffer` of the caller.
SceneHookView :: struct {
    stage:        SceneStage,
    frame:        rscene.Frame,             // the shading frame: its sun, sky and tone
    camera:       k2.R3d_Camera,
    environment:  k2.R3d_Environment,       // the layer's sun and shadow of this frame
    width:        int,
    height:       int,
    linear:       bool,                     // the target is the float one: write linear light, it is tone mapped once after (else display colours)
    multisampled: bool,
    depth:        k2.Texture,               // the linear view depth of the opaque shapes (R32F, the AO prepass, 0 is the sky) for soft edges; zero when the frame made none
    cascade:      int,                      // stage SHADOW: the cascade being drawn
    light_view:   int,                      // stage LIGHT_SHADOW: which view of the frame's `LightShadows`
    light_tile:   [4]f32,                   // and its tile of the atlas: origin x and y in texels, the atlas width and height
}

// The caller's own draws inside the scene, called once per stage
SceneHook :: struct {
    draw:  proc(data: rawptr, view: SceneHookView),
    data:  rawptr,
    depth: bool,                            // make the linear depth even when neither the occlusion nor overlays ask for it
    half:  bool,                            // call the `.HALF` stage too (it needs `depth`)
    // the hook casts into the views of the lights' shadows (stage `.LIGHT_SHADOW`). The views are kept while nothing moved (rscene.LightShadowKey),
    // and the drawer cannot see what the hook draws: `light_version` says it, a number the caller changes whenever what the hook casts
    // changes; 0 means it always may have, so the views are drawn every frame
    light_cast:    bool,
    light_version: u64,
}

@(private)
SCENE_INSTANCE_TEXELS :: size_of(rscene.Instance) / 16
// transparent instances of a kind a frame drawn from its buffer (384 KB each); a frame with more draws the rest from its own memory
@(private)
SCENE_TRANSPARENT_CAPACITY :: 4096

@(private)
SCENE_KIND_DEFINES := [rscene.Kind]string{.CUBE = "#define KIND_CUBE\n", .SPHERE = "#define KIND_SPHERE\n", .CAPSULE = "#define KIND_CAPSULE\n", .TRIANGLE = "#define KIND_TRIANGLE\n"}

SceneDrawer :: struct {
    shaders:     [rscene.Kind]k2.R3d_Shader,
    sky:         k2.R3d_Shader,
    casters:     [rscene.Kind]k2.R3d_Shader,
    light_casters: [rscene.Kind]k2.R3d_Shader,  // the casters into a local light's view: R_LIGHT_VIEW, the colour is the distance from the light
    light_atlas: RenderTarget,                  // the views side by side (rscene.LightShadowOrigin), 8 bit with the distance from the light packed into the colour; the shapes read it as their emissive map
    light_shadowed: bool,                       // the last SceneDraw drew views
    light_clear:    k2.R3d_Shader,              // clears one tile of the atlas by a draw that always passes the depth test (R_TILE_CLEAR, R3d_Material.depth_always)
    light_clear_buffer: k2.R3d_Instance_Buffer,
    light_view_keys: [rscene.LIGHT_SHADOW_VIEWS_MAX]u64,   // what each view of the atlas shows (rscene.LightShadowViewKeys): a view whose key stays is not drawn again
    light_key:      u64,                        // what the atlas shows (rscene.LightShadowKey), 0 when it holds nothing: an unchanged scene keeps it
    light_key_size: [2]int,
    light_hook_version: u64,
    light_scene_key: u64,                       // the opaque instances the atlas was drawn for: a change makes every view again
    light_drawn:    int,                        // views drawn by the last SceneDraw, 0 when the atlas was kept
    depths:      [rscene.Kind]k2.R3d_Shader,   // the prepass of the ambient occlusion: the shape shaders with R_DEPTH_ONLY
    ao:          AmbientOcclusion,
    ao_ok:       bool,
    probe:       RenderTarget,              // 1x1, read back by `SceneDrawerWait`
    ibl:         k2.Texture,             // the sky atlas of rendering/scene, RGBA32F, read with texel fetches as the albedo map
    ibl_version: int,
    cube:        k2.R3d_Mesh,
    triangle:    k2.R3d_Mesh,
    target:      RenderTarget,
    opaque:      [rscene.Kind]k2.R3d_Instance_Buffer,   // the opaque instances of this frame, at the capacity of the scene
    transparent: [rscene.Kind]k2.R3d_Instance_Buffer,   // the first SCENE_TRANSPARENT_CAPACITY transparent instances of this frame
    sky_buffer:  k2.R3d_Instance_Buffer,                // the sky's one instance (zeros: the shader reads the material)
    overlays:    Overlays,                           // lines and points against the prepass depth
    edges:       Overlays,                           // the shape edges, over the overlay program with a buffer of their own
    highlight:   Highlight,                          // the outline of the highlighted instances, a mask of their depth
    text:        WorldText,                          // the labels in the scene with a halo
    // what loaded: the caller sends overlays, edges, an outline and labels only when it did (else it draws them its own way)
    overlays_ok, outline_ok, text_ok: bool,
    selected:    [rscene.Kind]k2.R3d_Instance_Buffer,   // its instances, written once a frame
    tone:        ToneMap,                            // the float scene target and the tone map pass (not in a browser: per fragment there)
    tone_used:   bool,                                  // the last SceneDraw went through it
    msaa_used:   bool,                                  // and its float target was multisampled
    govern:      bool,                                  // a frame over GOVERN_MS is made cheaper (Android: see `govern` below)
    govern_level: int,                                  // 0: as asked, 1: at most GOVERN_SCALE, 2: and without MSAA, 3: and without the occlusion
    scale:       f32,                                   // the side of the drawn picture over the view's (0: 1, RENDER_SCALE); the caller draws it at the view's size
    govern_frames: int,
    stage_start: time.Tick,                             // RENDERING_STAGES: the clock of the last mark,
    stage_ms:    [STAGE_COUNT]f64,                      // the sum of each stage since the last line,
    stage_frames: int,
    prepass_used: bool,                                 // and the rasterized opaque shapes went depth only into its samples first
    model_shader: k2.R3d_Shader,                        // the models' shading (KIND_MODEL) and their depth (R_DEPTH_ONLY)
    model_depth:  k2.R3d_Shader,
    model_light:  k2.R3d_Shader,                        // the casters of a model into a local light's view (R_LIGHT_VIEW)
    model_buffers: [SCENE_MODELS_MAX]k2.R3d_Instance_Buffer,   // one instance each: the placement of a model of this frame
    model_capacity: int,
    hook:        SceneHook,                             // of the running SceneDraw, for the stages inside the shadow and depth passes
    hook_view:   SceneHookView,
}

// After the window opened and the layer started (`r3d_init`). False when a shader did not compile.
SceneDrawerInit :: proc(r: ^SceneDrawer, config: SceneConfig) -> bool {
    r.govern = ODIN_PLATFORM_SUBTARGET == .Android && GOVERN
    r.scale = clamp(f32(RENDER_SCALE), 0.25, 1)
    text: string = SHAPES_KARL2D_GLSL
    at: int = strings.index(text, SHAPES_MARKER)
    assert(at >= 0)
    glsl_body: string = strings.concatenate({text[:at], SCENE_SHAPES_GLSL, text[at + len(SHAPES_MARKER):]}, context.temp_allocator)
    // rendering's shared lighting in HLSL, at its marker (the GLSL has it in front of GPU_SHAPES_GLSL)
    hlsl: string = SHAPES_KARL2D_HLSL
    hlsl_at: int = strings.index(hlsl, LIGHTING_MARKER)
    assert(hlsl_at >= 0)
    hlsl_body: string = strings.concatenate({hlsl[:hlsl_at], rshaders.LIGHTING_HLSL, hlsl[hlsl_at + len(LIGHTING_MARKER):]}, context.temp_allocator)
    shader :: proc(define, glsl_body, hlsl_body: string) -> (k2.R3d_Shader, bool) {
        return k2.r3d_shader_create({
            glsl = strings.concatenate({"#define R_LIGHT_ATLAS_UP\n" if LIGHT_TILES_FLIP else "", define, glsl_body}, context.temp_allocator),
            hlsl = strings.concatenate({define, hlsl_body}, context.temp_allocator),
            instance_texels = SCENE_INSTANCE_TEXELS,
        })
    }
    for kind in rscene.Kind {
        ok: bool
        r.shaders[kind], ok = shader(SCENE_KIND_DEFINES[kind], glsl_body, hlsl_body)
        if !ok { return false }
    }
    sky_ok: bool
    r.sky, sky_ok = shader("#define KIND_SKY\n", glsl_body, hlsl_body)
    if !sky_ok { return false }
    for kind in rscene.Kind {
        ok: bool
        r.casters[kind], ok = shader(strings.concatenate({"#define R_LAYER_CASTER\n", SCENE_KIND_DEFINES[kind]}, context.temp_allocator), glsl_body, hlsl_body)
        if !ok { return false }
        r.light_casters[kind], ok = shader(strings.concatenate({"#define R_LAYER_CASTER\n#define R_LIGHT_VIEW\n", SCENE_KIND_DEFINES[kind]}, context.temp_allocator), glsl_body, hlsl_body)
        if !ok { return false }
        r.depths[kind], ok = shader(strings.concatenate({"#define R_DEPTH_ONLY\n", SCENE_KIND_DEFINES[kind]}, context.temp_allocator), glsl_body, hlsl_body)
        if !ok { return false }
    }
    clear_ok: bool
    r.light_clear, clear_ok = shader("#define R_LAYER_CASTER\n#define R_LIGHT_VIEW\n#define R_TILE_CLEAR\n#define KIND_TRIANGLE\n", glsl_body, hlsl_body)
    if !clear_ok { return false }
    r.light_clear_buffer, clear_ok = k2.r3d_instance_buffer_create(1, SCENE_INSTANCE_TEXELS)
    if !clear_ok { return false }
    clear_rows: [SCENE_INSTANCE_TEXELS][4]f32
    k2.r3d_instance_buffer_update(r.light_clear_buffer, 0, &clear_rows, 1)
    // a model is one instance of the layer's own layout (`r3d_instance_from_matrix`)
    model_shader :: proc(define, glsl_body, hlsl_body: string) -> (k2.R3d_Shader, bool) {
        return k2.r3d_shader_create({
            glsl = strings.concatenate({"#define R_LIGHT_ATLAS_UP\n" if LIGHT_TILES_FLIP else "", "#define KIND_MODEL\n", define, glsl_body}, context.temp_allocator),
            hlsl = strings.concatenate({"#define KIND_MODEL\n", define, hlsl_body}, context.temp_allocator),
        })
    }
    model_ok: bool
    r.model_shader, model_ok = model_shader("", glsl_body, hlsl_body)
    if !model_ok { return false }
    r.model_depth, model_ok = model_shader("#define R_DEPTH_ONLY\n", glsl_body, hlsl_body)
    if !model_ok { return false }
    r.model_light, model_ok = model_shader("#define R_LAYER_CASTER\n#define R_LIGHT_VIEW\n", glsl_body, hlsl_body)
    if !model_ok { return false }
    assert(config.model_capacity >= 0 && config.model_capacity <= SCENE_MODELS_MAX)
    for i in 0 ..< config.model_capacity {
        r.model_buffers[i], model_ok = k2.r3d_instance_buffer_create(1, k2.R3D_INSTANCE_TEXELS)
        if !model_ok { return false }
        r.model_capacity = i + 1
    }
    r.ao_ok = AoLoad(&r.ao)
    corners: [8][3]f32 = rscene.CUBE_CORNERS
    indices16: [36]u16 = rscene.CUBE_INDICES
    vertices: [8]k2.R3d_Vertex
    for c, i in corners {
        vertices[i] = {position = c, normal = c * 2, color = {255, 255, 255, 255}}
    }
    indices: [36]u32
    for index, i in indices16 { indices[i] = u32(index) }
    ok: bool
    r.cube, ok = k2.r3d_mesh_create(vertices[:], indices[:])
    if !ok { return false }
    weights: [3][3]f32 = rscene.TRIANGLE_CORNERS
    corner_vertices: [3]k2.R3d_Vertex
    for w, i in weights {
        corner_vertices[i] = {position = w, normal = {0, 1, 0}, color = {255, 255, 255, 255}}
    }
    r.triangle, ok = k2.r3d_mesh_create(corner_vertices[:], {0, 1, 2})
    if !ok { return false }
    for kind in rscene.Kind {
        r.opaque[kind], ok = k2.r3d_instance_buffer_create(config.triangle_capacity if kind == .TRIANGLE else config.shape_capacity, SCENE_INSTANCE_TEXELS)
        if !ok { return false }
        r.transparent[kind], ok = k2.r3d_instance_buffer_create(SCENE_TRANSPARENT_CAPACITY, SCENE_INSTANCE_TEXELS)
        if !ok { return false }
    }
    r.sky_buffer, ok = k2.r3d_instance_buffer_create(1, SCENE_INSTANCE_TEXELS)
    if !ok { return false }
    dummy: rscene.Instance
    k2.r3d_instance_buffer_update(r.sky_buffer, 0, &dummy, 1)
    // the overlays test against the occlusion's depth prepass, so they need its passes
    r.overlays_ok = r.ao_ok && OverlaysLoad(&r.overlays, config.overlay_capacity) && OverlaysLoadSharing(&r.edges, &r.overlays, config.edge_capacity)
    outline_ok: bool = r.ao_ok && HighlightLoad(&r.highlight)
    for kind in rscene.Kind {
        if !outline_ok { break }
        r.selected[kind], outline_ok = k2.r3d_instance_buffer_create(config.highlight_triangle_capacity if kind == .TRIANGLE else config.highlight_capacity, SCENE_INSTANCE_TEXELS)
    }
    r.outline_ok = outline_ok
    r.text_ok = len(config.font) > 0 && WorldTextLoad(&r.text, config.font, config.glyphs)
    // without it the shapes tone map per fragment, as before
    _ = ToneMapLoad(&r.tone)
    return true
}

SceneDrawerUnload :: proc(r: ^SceneDrawer) {
    for shader in r.shaders {
        if shader != {} { k2.r3d_shader_destroy(shader) }
    }
    if r.sky != {} { k2.r3d_shader_destroy(r.sky) }
    for shader in r.casters {
        if shader != {} { k2.r3d_shader_destroy(shader) }
    }
    for shader in r.depths {
        if shader != {} { k2.r3d_shader_destroy(shader) }
    }
    for shader in r.light_casters {
        if shader != {} { k2.r3d_shader_destroy(shader) }
    }
    if r.light_clear != {} { k2.r3d_shader_destroy(r.light_clear) }
    if r.light_clear_buffer != {} { k2.r3d_instance_buffer_destroy(r.light_clear_buffer) }
    TargetUnload(&r.light_atlas)
    AoUnload(&r.ao)
    OverlaysUnload(&r.edges)
    OverlaysUnload(&r.overlays)
    HighlightUnload(&r.highlight)
    for buffer in r.selected {
        if buffer != {} { k2.r3d_instance_buffer_destroy(buffer) }
    }
    WorldTextUnload(&r.text)
    ToneMapUnload(&r.tone)
    TargetUnload(&r.probe)
    if r.ibl != {} { k2.destroy_texture(r.ibl) }
    if r.cube != {} { k2.r3d_mesh_destroy(r.cube) }
    if r.triangle != {} { k2.r3d_mesh_destroy(r.triangle) }
    for buffer in r.opaque {
        if buffer != {} { k2.r3d_instance_buffer_destroy(buffer) }
    }
    for buffer in r.transparent {
        if buffer != {} { k2.r3d_instance_buffer_destroy(buffer) }
    }
    if r.sky_buffer != {} { k2.r3d_instance_buffer_destroy(r.sky_buffer) }
    if r.model_shader != {} { k2.r3d_shader_destroy(r.model_shader) }
    if r.model_depth != {} { k2.r3d_shader_destroy(r.model_depth) }
    if r.model_light != {} { k2.r3d_shader_destroy(r.model_light) }
    for buffer in r.model_buffers[:r.model_capacity] {
        if buffer != {} { k2.r3d_instance_buffer_destroy(buffer) }
    }
    TargetUnload(&r.target)
    r^ = {}
}

// `blend` false: the opaque instances of the kind, from its buffer; true: `instances`, the transparent ones
@(private)
// `coverage`: opaque shapes of a multisampled target; the spheres and capsules turn their silhouette into covered samples
sceneDrawKind :: proc(r: ^SceneDrawer, kind: rscene.Kind, instances: []rscene.Instance, frame: rscene.Frame, blend: bool, coverage: bool = false) {
    if len(instances) == 0 { return }
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = r.shaders[kind]
    material.unlit = true
    // the atlas is read with texel fetches; a NEAREST sampler also keeps the float texture complete in WebGL without float filtering
    material.albedo = r.ibl
    material.nearest = true
    if r.light_shadowed { material.emissive_map = r.light_atlas.texture.texture }
    // impostor boxes from the inside too (the eye may sit in one), mesh triangles from both sides; a cube only from the front, as
    // raylib's drawer: without a depth prepass (no MSAA, no float target) its back faces were shaded too, and the Karl2D GL scene took
    // about 1 ms more on a Steam Deck than with the prepass. A transparent cube too: the official renderer's cube_pipeline_xp culls its
    // back faces (both faces blended in the mesh's triangle order would also put a back face over a front one in some views).
    material.double_sided = kind != .CUBE
    material.blend = blend
    material.blend_mode = .Premultiplied
    material.user[0] = {frame.sun_dir.x, frame.sun_dir.y, frame.sun_dir.z, 0}
    material.user[1] = frame.sun
    ao: bool = frame.ao && r.ao.result != {}
    a2c: bool = coverage && !blend && (kind == .SPHERE || kind == .CAPSULE)
    material.alpha_to_coverage = a2c
    material.user[2] = {frame.tone.x, frame.tone.y, 1 if ao else 0, 1 if a2c else 0}
    if ao { material.occlusion_map = r.ao.result }
    material.user[3] = frame.grid_offset
    mesh: k2.R3d_Mesh = r.triangle if kind == .TRIANGLE else r.cube
    if blend {
        // far to near: the buffer holds the first ones, the rest (a rare frame) follow from memory
        buffered: int = min(len(instances), SCENE_TRANSPARENT_CAPACITY)
        k2.r3d_draw_buffer(mesh, material, r.transparent[kind], buffered)
        if len(instances) > buffered {
            k2.r3d_draw_packed(mesh, material, raw_data(instances[buffered:]), len(instances) - buffered, SCENE_INSTANCE_TEXELS)
        }
    } else {
        k2.r3d_draw_buffer(mesh, material, r.opaque[kind], len(instances))
    }
}

// The casters into the layer's sun shadow, every opaque shape once per cascade (the layer gives each its quadrant's viewport), which
// `environment` then carries into the scene (false: the layer made no map, the shapes are lit everywhere)
@(private)
sceneDrawShadows :: proc(r: ^SceneDrawer, scene: ^rscene.Scene, models: []SceneModel, model_count: int, camera: k2.R3d_Camera, environment: k2.R3d_Environment) -> bool {
    if !k2.r3d_shadow_begin(camera, environment) { return false }
    for c in 0 ..< k2.r3d_shadow_cascades() {
        k2.r3d_shadow_cascade(c)
        for kind in rscene.Kind {
            opaque, _ := rscene.SceneInstances(scene, kind)
            if len(opaque) == 0 { continue }
            material: k2.R3d_Material = k2.r3d_material_default()
            material.shader = r.casters[kind]
            material.unlit = true
            material.double_sided = true
            mesh: k2.R3d_Mesh = r.triangle if kind == .TRIANGLE else r.cube
            k2.r3d_draw_buffer(mesh, material, r.opaque[kind], len(opaque))
        }
        sceneModelsCast(r, models, model_count)
        if r.hook.draw != nil {
            view: SceneHookView = r.hook_view
            view.stage = .SHADOW
            view.cascade = c
            view.environment = environment
            r.hook.draw(r.hook.data, view)
        }
    }
    k2.r3d_shadow_end()
    return true
}

// The views of the lights' shadows (rscene.LightShadowFit): every opaque shape once per view, drawn by a scene of the layer whose camera is the light
// (a perspective view; the casters write their distance from it, packed into the colour) into the view's tile of one atlas target: the layer has no
// viewport, so the casters' vertex shader moves the clip position into the tile (`R_LIGHT_VIEW`, material.user[0]). Models cast too (scene_models.odin).
@(private)
sceneDrawLightShadows :: proc(r: ^SceneDrawer, scene: ^rscene.Scene, models: []SceneModel, model_count: int, frame: rscene.Frame, s: rscene.LightShadows, redraw: [rscene.LIGHT_SHADOW_VIEWS_MAX]bool, whole: bool) {
    atlas: [2]int = r.light_atlas.size
    k2.set_render_texture(r.light_atlas.texture)
    if whole { k2.clear({0, 0, 0, 0}) }
    for v in 0 ..< s.count {
        if !redraw[v] { continue }
        view: rscene.LightShadowView = s.views[v]
        light: rscene.Light = frame.lights[view.light]
        camera: k2.R3d_Camera = {
            position = light.position, target = light.position + view.axis, up = rscene.LightViewUp(view.axis),
            fov_y_degrees = view.fov * 180 / math.PI, near = rscene.LIGHT_SHADOW_NEAR, far = light.range,
        }
        origin: [2]int = rscene.LightShadowOrigin(v)
        k2.r3d_begin_scene(camera, k2.r3d_environment_default())
        if !whole {
            // only this view is drawn again: its tile goes back to the cleared colour and the far depth, the other tiles stay
            clear: k2.R3d_Material = k2.r3d_material_default()
            clear.shader = r.light_clear
            clear.unlit = true
            clear.double_sided = true
            clear.depth_always = true
            clear.user[0] = {f32(origin.x), f32(origin.y), f32(atlas.x), f32(atlas.y)}
            k2.r3d_draw_buffer(r.triangle, clear, r.light_clear_buffer, 1)
        }
        for kind in rscene.Kind {
            opaque, _ := rscene.SceneInstances(scene, kind)
            if len(opaque) == 0 { continue }
            material: k2.R3d_Material = k2.r3d_material_default()
            material.shader = r.light_casters[kind]
            material.unlit = true
            material.double_sided = true
            material.user[0] = {f32(origin.x), f32(origin.y), f32(atlas.x), f32(atlas.y)}
            mesh: k2.R3d_Mesh = r.triangle if kind == .TRIANGLE else r.cube
            k2.r3d_draw_buffer(mesh, material, r.opaque[kind], len(opaque))
        }
        sceneModelsLightCast(r, models, model_count, {f32(origin.x), f32(origin.y), f32(atlas.x), f32(atlas.y)})
        if r.hook.draw != nil && r.hook.light_cast {
            hook_view: SceneHookView = r.hook_view
            hook_view.stage = .LIGHT_SHADOW
            hook_view.camera = camera
            hook_view.light_view = v
            hook_view.light_tile = {f32(origin.x), f32(origin.y), f32(atlas.x), f32(atlas.y)}
            r.hook.draw(r.hook.data, hook_view)
        }
        k2.r3d_end_scene()
    }
    k2.set_render_texture(nil)
}

// How many light views the last `SceneDraw` drew: 0 when nothing that they show had moved and the atlas of the frame before was kept
SceneLightViewsDrawn :: proc(r: ^SceneDrawer) -> int {
    return r.light_drawn
}

// The last `SceneDraw` drew shadow views for lights
SceneLightShadows :: proc(r: ^SceneDrawer) -> bool {
    return r.light_shadowed
}

// Waits until the GPU finished the frame sent before (for timing)
SceneDrawerWait :: proc(r: ^SceneDrawer) {
    GpuWaitFor(&r.probe, &r.target)
}

// The last `SceneDraw` made the ambient occlusion
SceneOcclusion :: proc(r: ^SceneDrawer) -> bool {
    return r.ao.result != {}
}

// The last ambient occlusion was made at half resolution (`Settings.ao_resolution`)
SceneOcclusionHalf :: proc(r: ^SceneDrawer) -> bool {
    return r.ao.result != {} && r.ao.result_half
}

// The last `SceneDraw` drew the scene into the float target and tone mapped it once (not in a browser)
SceneToneMapped :: proc(r: ^SceneDrawer) -> bool {
    return r.tone_used
}

// The last `SceneDraw` drew into a multisampled float target (`Settings.msaa`)
SceneMultisampled :: proc(r: ^SceneDrawer) -> bool {
    return r.msaa_used
}

// The last `SceneDraw` drew the rasterized opaque shapes depth only into the multisampled target first (`Settings.msaa_prepass`)
ScenePrepassed :: proc(r: ^SceneDrawer) -> bool {
    return r.prepass_used
}

// Depth only into the samples (`R3d_Material.depth_only`): the shading after it then passes the layer's GEQUAL only where it is what is
// seen, so each sample is shaded once (`rscene.PREPASS_KINDS` says why only these kinds)
@(private)
sceneDrawPrepass :: proc(r: ^SceneDrawer, scene: ^rscene.Scene, models: []SceneModel, model_count: int, frame: rscene.Frame) {
    for kind in rscene.PREPASS_KINDS {
        opaque, _ := rscene.SceneInstances(scene, kind)
        if len(opaque) == 0 { continue }
        material: k2.R3d_Material = k2.r3d_material_default()
        material.shader = r.depths[kind]
        material.unlit = true
        material.double_sided = kind != .CUBE
        material.depth_only = true
        k2.r3d_draw_buffer(r.triangle if kind == .TRIANGLE else r.cube, material, r.opaque[kind], len(opaque))
    }
    sceneModelsDraw(r, models, model_count, .PREPASS, frame)
}

// gfx/gtao.c: the linear depth of the opaque shapes into rendering's prepass target, then its passes; the shapes read `r.ao.result`
@(private)
sceneDrawOcclusion :: proc(r: ^SceneDrawer, scene: ^rscene.Scene, models: []SceneModel, model_count: int, frame: rscene.Frame, camera: k2.R3d_Camera) {
    sceneDrawDepth(r, scene, models, model_count, frame, camera)
    AoRun(&r.ao, frame.gtao, frame.fov_degrees, camera)
}

// The linear view depth of the opaque shapes into the occlusion's prepass target, which the occlusion and the overlays read
@(private)
sceneDrawDepth :: proc(r: ^SceneDrawer, scene: ^rscene.Scene, models: []SceneModel, model_count: int, frame: rscene.Frame, camera: k2.R3d_Camera) {
    AoDepthBegin(&r.ao)
    k2.r3d_begin_scene(camera, k2.r3d_environment_default())
    for kind in rscene.Kind {
        opaque, _ := rscene.SceneInstances(scene, kind)
        if len(opaque) == 0 { continue }
        material: k2.R3d_Material = k2.r3d_material_default()
        material.shader = r.depths[kind]
        material.unlit = true
        material.double_sided = kind != .CUBE
        k2.r3d_draw_buffer(r.triangle if kind == .TRIANGLE else r.cube, material, r.opaque[kind], len(opaque))
    }
    sceneModelsDraw(r, models, model_count, .DEPTH, frame)
    if r.hook.draw != nil {
        view: SceneHookView = r.hook_view
        view.stage = .DEPTH
        view.frame = frame
        r.hook.draw(r.hook.data, view)
    }
    k2.r3d_end_scene()
}

// The highlighted instances alone into the highlight's depth target, with the prepass shaders (the mask of their full projection)
@(private)
sceneDrawHighlightDepth :: proc(r: ^SceneDrawer, scene: ^rscene.Scene, camera: k2.R3d_Camera) {
    HighlightDepthBegin(&r.highlight)
    k2.r3d_begin_scene(camera, k2.r3d_environment_default())
    for kind in rscene.Kind {
        selected: []rscene.Instance = rscene.SceneHighlight(scene, kind)
        if len(selected) == 0 { continue }
        material: k2.R3d_Material = k2.r3d_material_default()
        material.shader = r.depths[kind]
        material.unlit = true
        material.double_sided = kind != .CUBE
        k2.r3d_draw_buffer(r.triangle if kind == .TRIANGLE else r.cube, material, r.selected[kind], len(selected))
    }
    k2.r3d_end_scene()
}

// sky.glsl, after the opaque shapes and before the transparent ones: one dummy instance, the triangle's corners in the material
@(private)
sceneDrawSky :: proc(r: ^SceneDrawer, frame: rscene.Frame, aspect: f32) {
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = r.sky
    material.unlit = true
    material.double_sided = true
    material.albedo = r.ibl
    material.nearest = true
    corners: [3]rscene.Vec3 = rscene.SkyCorners(frame, aspect)
    material.user[0] = {corners[0].x, corners[0].y, corners[0].z, frame.sky.x}
    material.user[1] = {corners[1].x, corners[1].y, corners[1].z, frame.sky.y}
    material.user[2] = {corners[2].x, corners[2].y, corners[2].z, frame.tone.x}
    material.user[3] = {frame.sun_dir.x, frame.sun_dir.y, frame.sun_dir.z, frame.tone.y}
    k2.r3d_draw_buffer(r.triangle, material, r.sky_buffer, 1)
}

// The tile masks of the local lights (rendering/scene lights.odin), rows of the sky atlas written each frame; one set for every drawer, as
// SceneDraw uploads it at once. Whether the fragment rows count from the bottom of the picture:
light_tile_texels: [rscene.SKY_WIDTH * rscene.TILES_ROWS_MAX][4]f32
LIGHT_TILES_FLIP :: k2.RENDER_BACKEND_NAME == "gl" || k2.RENDER_BACKEND_NAME == "webgl"

// Draws the scene of `inputs` into the drawer's render texture of `width` x `height` (made again when the size changes) over `background`
// and answers its texture (row 0 on top).
// A phone's GPU runs a frame of one job: the Mali-T830 of the test phone took 230 to 690 ms for the occlusion on a multisampled scene (9 ms without
// either), and the kernel driver of that phone restarted the whole phone when the program was killed while such a job ran (2027-01-01). So on Android every
// GOVERN_EVERY frames a frame is timed between two GPU waits, and one over GOVERN_MS takes a step down for good: no MSAA, then no occlusion.
GOVERN_EVERY :: 16
GOVERN_MS :: 50.0
GOVERN_SCALE :: 0.5    // the first step: a quarter of the pixels, every stage costs about a quarter (the phone's Mali: a frame of 1080p took 0.4 to 0.9 s)
RENDER_SCALE :: #config(RENDERING_SCALE, 1.0)   // the scale a drawer starts with (a measurement, or a program that always draws smaller)

// The side of the drawn picture over the view's, 0.25 to 1; the picture is then drawn stretched by the caller
SceneDrawerScale :: proc(r: ^SceneDrawer, scale: f32) {
    r.scale = clamp(scale, 0.25, 1)
}

// `-define:RENDERING_STAGES=true`: every stage of a frame is timed between two exact GPU waits (`GpuWaitFor` on what the stage wrote), and the
// mean of each over STAGE_EVERY frames is printed as a `[STAGES]` line. The waits make the frame slower than it is.
STAGES :: #config(RENDERING_STAGES, false)
STAGE_EVERY :: 30
STAGE_NAMES :: [?]string{"occlusion", "light shadows", "sun shadows, shapes, sky, resolve", "tone map and the rest"}
STAGE_COUNT :: len(STAGE_NAMES)

// Ends stage `index`: waits for the GPU on `source` and adds the time since the last mark
stageMark :: proc(r: ^SceneDrawer, index: int, source: ^RenderTarget) {
    when STAGES {
        if source.texture.render_target != k2.RENDER_TARGET_NONE { GpuWaitFor(&r.probe, source) }
        now: time.Tick = time.tick_now()
        r.stage_ms[index] += time.duration_milliseconds(time.tick_diff(r.stage_start, now))
        r.stage_start = now
    }
}

stageBegin :: proc(r: ^SceneDrawer) {
    when STAGES {
        GpuWaitFor(&r.probe, &r.target)
        r.stage_start = time.tick_now()
    }
}

stageEnd :: proc(r: ^SceneDrawer, width, height: int, frame: rscene.Frame) {
    when STAGES {
        r.stage_frames += 1
        if r.stage_frames >= STAGE_EVERY {
            names: [STAGE_COUNT]string = STAGE_NAMES
            total: f64
            for ms in r.stage_ms { total += ms }
            fmt.printfln("[STAGES] %d x %d, ao %v, msaa %v, float target %v: %.1f ms a frame", width, height, frame.ao, frame.msaa, frame.float_target, total / STAGE_EVERY)
            for name, i in names { fmt.printfln("[STAGES]   %-36s %7.1f ms", name, r.stage_ms[i] / STAGE_EVERY) }
            r.stage_ms = {}
            r.stage_frames = 0
        }
    }
}
GOVERN :: #config(RENDERING_GOVERN, true)   // false: a measurement of the cases the governor would step down from

SceneDraw :: proc(r: ^SceneDrawer, inputs: SceneInputs, view_width, view_height: int, background: k2.Color) -> ^k2.Texture {
    frame: rscene.Frame = inputs.frame
    scale: f32 = r.scale if r.scale > 0 else 1
    governed: bool
    govern_start: time.Tick
    if r.govern {
        if r.govern_level >= 1 { scale = min(scale, GOVERN_SCALE) }
        if r.govern_level >= 2 { frame.msaa = false }
        if r.govern_level >= 3 { frame.ao = false }
        r.govern_frames += 1
        if r.govern_level < 3 && r.govern_frames > 2 * GOVERN_EVERY && r.govern_frames % GOVERN_EVERY == 0 && (frame.msaa || frame.ao) {
            GpuWait(&r.probe)
            govern_start = time.tick_now()
            governed = true
        }
    }
    defer if governed {
        GpuWait(&r.probe)
        ms: f64 = time.duration_milliseconds(time.tick_since(govern_start))
        if ms > GOVERN_MS {
            r.govern_level += 1
            fmt.eprintfln("the 3D scene took %.0f ms on this GPU: %v", ms, "half the side length from now on" if r.govern_level == 1 else "no MSAA from now on" if r.govern_level == 2 else "no occlusion from now on")
        }
    }
    // everything below draws at the scaled size: the targets, the occlusion, the lights' tiles, the camera's aspect stay the view's
    width: int = max(1, int(f32(view_width) * scale))
    height: int = max(1, int(f32(view_height) * scale))
    TargetFit(&r.target, width, height, .RGBA_8_Norm)
    scene: ^rscene.Scene = inputs.scene
    if r.ibl == {} || r.ibl_version != frame.ibl_version {
        if r.ibl == {} { r.ibl = k2.create_texture(rscene.SKY_WIDTH, rscene.SKY_HEIGHT, .RGBA_32_Float) }
        k2.update_texture(r.ibl, slice.to_bytes(inputs.sky.pixels), {0, 0, rscene.SKY_WIDTH, rscene.SKY_HEIGHT})
        r.ibl_version = frame.ibl_version
    }
    // the local lights are a row of the atlas, written every frame
    tiles: rscene.LightTiles = rscene.LightTilesMake(frame, width, height, LIGHT_TILES_FLIP, light_tile_texels[:])
    light_shadows: rscene.LightShadows = rscene.LightShadowFit(frame)
    if light_shadows.count > 0 {
        size: int = rscene.LIGHT_SHADOW_SIZE
        rows: int = (rscene.LIGHT_SHADOW_VIEWS_MAX + rscene.LIGHT_SHADOW_COLUMNS - 1) / rscene.LIGHT_SHADOW_COLUMNS
        if !TargetFit(&r.light_atlas, size * rscene.LIGHT_SHADOW_COLUMNS, size * rows, .RGBA_8_Norm) {
            light_shadows = {}
        }
    }
    r.light_shadowed = light_shadows.count > 0
    if !r.light_shadowed { r.light_key = 0 }
    lights: [rscene.LIGHTS_TEXELS][4]f32 = rscene.LightTexels(frame, tiles, r.light_shadowed)
    k2.update_texture(r.ibl, slice.to_bytes(lights[:]), {0, rscene.LIGHTS_ROW, rscene.LIGHTS_TEXELS, 1})
    // the head of the row also as a uniform of the shading programs (R_LIGHT_HEAD), where the layer has them (D3D11 reads the texel)
    head: [1][4]f32 = {lights[0]}
    for kind in rscene.Kind { k2.r3d_shader_set_uniforms(r.shaders[kind], head[:]) }
    k2.r3d_shader_set_uniforms(r.model_shader, head[:])
    if r.light_shadowed {
        shadow_texels: [rscene.LIGHT_SHADOW_TEXELS][4]f32 = rscene.LightShadowTexels(light_shadows)
        k2.update_texture(r.ibl, slice.to_bytes(shadow_texels[:]), {rscene.LIGHT_SHADOW_TEXEL0, rscene.LIGHTS_ROW, rscene.LIGHT_SHADOW_TEXELS, 1})
    }
    if tiles.size > 0 {
        k2.update_texture(r.ibl, slice.to_bytes(light_tile_texels[:rscene.SKY_WIDTH * tiles.grid_h]), {0, rscene.TILES_ROW, rscene.SKY_WIDTH, f32(tiles.grid_h)})
        k2.update_texture(r.ibl, slice.to_bytes(light_tile_texels[rscene.SKY_WIDTH * (rscene.TILES_ROWS_MAX - 1):]), {0, rscene.BINS_ROW, rscene.SKY_WIDTH, 1})
    }
    camera: k2.R3d_Camera = {position = frame.eye, target = frame.target, up = frame.up, fov_y_degrees = frame.fov_degrees, near = frame.near, far = frame.far}
    environment: k2.R3d_Environment = k2.r3d_environment_default()
    environment.sun_direction = frame.sun_dir
    // the modes of rendering/scene as the layer's sun shadow: the same distances, map sizes, splits (PSSM from SPLIT_NEAR) and texel snap
    switch inputs.shadow {
    case .OFF:
    case .SIMPLE:
        environment.shadow = {mode = .Simple, distance = rscene.SHADOW_SIMPLE_FAR, size = rscene.SHADOW_SIMPLE_SIZE}
    case .CASCADED:
        environment.shadow = {
            mode = .Cascaded, distance = rscene.SHADOW_SPLIT_FAR, size = 2 * rscene.SHADOW_CASCADE_SIZE, cascades = rscene.SHADOW_CASCADES,
            split_near = rscene.SHADOW_SPLIT_NEAR, split_lambda = rscene.SHADOW_LAMBDA,
        }
    }
    // the opaque instances once, for the cascades and the scene, and the transparent ones (outside of a scene: the layer flushes its batch first)
    for kind in rscene.Kind {
        opaque, clear := rscene.SceneInstances(scene, kind)
        if len(opaque) > 0 { k2.r3d_instance_buffer_update(r.opaque[kind], 0, raw_data(opaque), len(opaque)) }
        if len(clear) > 0 { k2.r3d_instance_buffer_update(r.transparent[kind], 0, raw_data(clear), min(len(clear), SCENE_TRANSPARENT_CAPACITY)) }
    }
    models: []SceneModel = inputs.models
    model_count: int = sceneModelsUpload(r, models)
    overlays: []rp.Overlay = inputs.overlays if r.overlays_ok else nil
    edges: []rp.Overlay = inputs.edges if r.overlays_ok else nil
    OverlaysUpload(&r.overlays, overlays)
    OverlaysUpload(&r.edges, edges)
    text_count: int = rp.TextGlyphs(inputs.labels, &r.text.atlas, r.text.glyphs) if r.text_ok && inputs.labels != nil else 0
    WorldTextUpload(&r.text, r.text.glyphs[:text_count])
    highlight: bool = inputs.outline && r.outline_ok && rscene.SceneHighlightAny(scene)
    if highlight {
        for kind in rscene.Kind {
            selected: []rscene.Instance = rscene.SceneHighlight(scene, kind)
            if len(selected) > 0 { k2.r3d_instance_buffer_update(r.selected[kind], 0, raw_data(selected), len(selected)) }
        }
    }
    r.hook = inputs.hook
    r.hook_view = {frame = frame, camera = camera, environment = environment, width = width, height = height}
    r.ao.result = {}
    depth_ok: bool = false
    stageBegin(r)
    if (frame.ao || len(overlays) > 0 || len(edges) > 0 || (inputs.hook.draw != nil && inputs.hook.depth)) && r.ao_ok && AoFit(&r.ao, width, height) {
        depth_ok = true
        ao_frame: rscene.Frame = frame
        if !frame.ao {
            sceneDrawDepth(r, scene, models, model_count, frame, camera)
        } else if inputs.ao_auto != nil && rscene.AoResolve(&ao_frame, inputs.ao_auto, width, height) {
            // the automatic resolution times the passes (the depth prepass included) between two waits, on a few frames only
            GpuWait(&r.probe)
            start: time.Tick = time.tick_now()
            sceneDrawOcclusion(r, scene, models, model_count, ao_frame, camera)
            GpuWait(&r.probe)
            rscene.AoTimed(inputs.ao_auto, f32(time.duration_milliseconds(time.tick_since(start))))
        } else {
            sceneDrawOcclusion(r, scene, models, model_count, ao_frame, camera)
        }
    }
    stageMark(r, 0, &r.ao.final)
    highlight = highlight && HighlightFit(&r.highlight, width, height)
    if highlight { sceneDrawHighlightDepth(r, scene, camera) }
    // the official renderer's order: the scene (transparent shapes blended in linear light) into a float target, tone mapped once; a
    // negative saturation makes the shapes' r_tonemap hand out linear light
    hdr: bool = frame.float_target && ToneMapFit(&r.tone, width, height, rscene.SCENE_SAMPLES if frame.msaa else 1)
    msaa: bool = hdr && r.tone.scene.samples > 1
    r.msaa_used = msaa
    r.prepass_used = false
    r.tone_used = hdr
    shading: rscene.Frame = frame
    if hdr { shading.tone.y = -1 }
    half_stage: bool = inputs.hook.draw != nil && inputs.hook.half && depth_ok
    if half_stage {
        depth_view: SceneHookView = {
            stage = .HALF_DEPTH, frame = shading, camera = camera, environment = environment, width = width, height = height,
            linear = hdr, multisampled = msaa, depth = r.ao.depth.texture.texture,
        }
        inputs.hook.draw(inputs.hook.data, depth_view)
    }
    r.light_drawn = 0
    if r.light_shadowed {
        scene_key: u64 = rscene.LightShadowSceneKey(scene)
        key: u64 = rscene.LightShadowKeyOf(scene_key, light_shadows, sceneModelsLightKey(models[:model_count]) ~ r.hook.light_version * 0x9E3779B97F4A7C15)
        hook_moves: bool = r.hook.light_cast && r.hook.light_version == 0
        if key != r.light_key || r.light_atlas.size != r.light_key_size || hook_moves {
            // a view whose own key stayed keeps its tile (the hook's casts are in no key: the whole atlas when it moves or it changed its version)
            caster_store: [SCENE_MODELS_MAX]rscene.LightCaster
            view_keys: [rscene.LIGHT_SHADOW_VIEWS_MAX]u64
            rscene.LightShadowViewKeys(light_shadows, sceneModelsLightCasters(models[:model_count], caster_store[:]), r.hook.light_version * 0x9E3779B97F4A7C15, &view_keys)
            whole: bool = r.light_key == 0 || r.light_atlas.size != r.light_key_size || hook_moves || scene_key != r.light_scene_key || r.hook.light_cast && r.hook.light_version != r.light_hook_version
            redraw: [rscene.LIGHT_SHADOW_VIEWS_MAX]bool
            drawn: int
            for v in 0 ..< light_shadows.count {
                redraw[v] = whole || view_keys[v] != r.light_view_keys[v]
                if redraw[v] { drawn += 1 }
            }
            // every view again: the clear of the whole target is cheaper than a clear by a draw for each
            whole = whole || drawn == light_shadows.count
            sceneDrawLightShadows(r, scene, models, model_count, frame, light_shadows, redraw, whole)
            r.light_view_keys = view_keys
            r.light_scene_key = scene_key
            r.light_key, r.light_key_size, r.light_drawn, r.light_hook_version = key, r.light_atlas.size, drawn, r.hook.light_version
        }
    }
    stageMark(r, 1, &r.light_atlas)
    k2.set_render_texture(r.tone.scene.texture if hdr else r.target.texture)
    // after the target is set: the layer fits the map to the aspect of the target (both are the size of the view)
    if environment.shadow.mode != .Off && !sceneDrawShadows(r, scene, models, model_count, camera, environment) { environment.shadow = {} }
    if half_stage {
        half_view: SceneHookView = {
            stage = .HALF, frame = shading, camera = camera, environment = environment, width = width, height = height,
            linear = hdr, multisampled = msaa, depth = r.ao.depth.texture.texture,
        }
        inputs.hook.draw(inputs.hook.data, half_view)
        k2.set_render_texture(r.tone.scene.texture if hdr else r.target.texture)
        // a scene of the hook used the map up: the shadows again for ours
        if environment.shadow.mode != .Off { _ = sceneDrawShadows(r, scene, models, model_count, camera, environment) }
    }
    k2.clear(background)
    k2.r3d_begin_scene(camera, environment)
    if frame.msaa_prepass && msaa {
        sceneDrawPrepass(r, scene, models, model_count, shading)
        r.prepass_used = true
    }
    for kind in rscene.Kind {
        opaque, _ := rscene.SceneInstances(scene, kind)
        sceneDrawKind(r, kind, opaque, shading, false, msaa)
    }
    sceneModelsDraw(r, models, model_count, .OPAQUE, shading)
    hook_view: SceneHookView = {
        stage = .OPAQUE, frame = shading, camera = camera, environment = environment, width = width, height = height,
        linear = hdr, multisampled = msaa, depth = r.ao.depth.texture.texture if depth_ok else {},
    }
    if inputs.hook.draw != nil { inputs.hook.draw(inputs.hook.data, hook_view) }
    sceneDrawSky(r, shading, f32(width) / f32(max(height, 1)))
    // the edges of the opaque shapes in linear light, under the transparent shapes, as `RenderEdgesInMSAA` of the official renderer (a blended
    // material writes no depth, so the transparent shapes still test against the opaque ones)
    if hdr && depth_ok { OverlaysDraw(&r.edges, edges, frame.fov_degrees, r.ao.depth.texture.texture) }
    for kind in rscene.Kind {
        _, clear := rscene.SceneInstances(scene, kind)
        sceneDrawKind(r, kind, clear, shading, true)
    }
    sceneModelsDraw(r, models, model_count, .BLEND, shading)
    hook_view.stage = .TRANSPARENT
    if inputs.hook.draw != nil { inputs.hook.draw(inputs.hook.data, hook_view) }
    if hdr {
        k2.r3d_end_scene()
        ToneMapResolve(&r.tone)
        stageMark(r, 2, &r.tone.scene)
        k2.set_render_texture(r.target.texture)
        k2.clear(background)
        k2.r3d_begin_scene(camera, k2.r3d_environment_default())
        ToneMapDraw(&r.tone, frame.tone, frame.dither)
    }
    if highlight { HighlightDraw(&r.highlight, HIGHLIGHT_SELECT_COLOR, HIGHLIGHT_SELECT_THICKNESS) }
    // without the float target the edges go over the tone mapped scene (their linear colours read as display colours there)
    if depth_ok && !hdr { OverlaysDraw(&r.edges, edges, frame.fov_degrees, r.ao.depth.texture.texture) }
    if depth_ok { OverlaysDraw(&r.overlays, overlays, frame.fov_degrees, r.ao.depth.texture.texture) }
    WorldTextDraw(&r.text, r.text.glyphs[:text_count])
    k2.r3d_end_scene()
    k2.set_render_texture(nil)
    stageMark(r, 3, &r.target)
    stageEnd(r, width, height, frame)
    return &r.target.texture.texture
}
