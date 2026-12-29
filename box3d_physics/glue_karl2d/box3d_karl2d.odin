package box3d_karl2d

// The GPU scene of box3d_odin (scene_gpu.odin) drawn by the 3D layer of the Karl2D fork with its depth buffer and the official samples'
// shape shaders: a custom shader per kind (shaders/shapes_karl2d.glsl with shaders/shapes.glsl spliced in, shaders/shapes_karl2d.hlsl
// for D3D11), instances of six texels, the unit cube for cubes and
// impostor proxies, three corners for the triangles. Opaque first, then the transparent instances far to near, blended premultiplied
// (depth tested, not written), as the official renderer. Before them the shadow casters, into the layer's sun shadow (`r3d_shadow_begin`, a
// depth texture read with hardware compares; `B3_LAYER_CASTER` shaders): SIMPLE one map, CASCADED the four cascades of scene_shadow.odin
// (same splits and fit) in its quadrants, every opaque shape once per cascade. The opaque instances are written once a frame into an instance
// buffer per kind that lives as long as the renderer, and the cascades and the scene draw from it (`r3d_draw_buffer`); the transparent ones,
// sorted and drawn once, from a smaller buffer per kind, the sky from a buffer of its one instance. A draw from the caller's memory
// (`r3d_draw_packed`) maps the layer's whole shared instance texture with discard on D3D11 (about 0.17 ms a call on a desktop GPU), so
// only transparent instances past `TRANSPARENT_CAPACITY` of a kind still go that way.

import "core:slice"
import "core:strings"
import "core:time"
import k2 "../../karl2d"
import b3o ".."
import rk "../../rendering/glue_karl2d"
import rp "../../rendering/projected"
import rshaders "../../rendering/shaders"

// The face of the labels: the font every demo_kit demo draws its text with
@(private = "file")
TEXT_FONT :: #load("../../assets/fonts/FiraCode-Regular.ttf")
// The layout of a frame's labels (1 MB, static: the Renderer may live anywhere)
@(private = "file")
text_glyphs: [b3o.GPU_TEXT_CAPACITY]rp.TextGlyph

@(private)
SHAPES_GLSL :: #load("shaders/shapes_karl2d.glsl", string)
@(private)
SHAPES_HLSL :: #load("shaders/shapes_karl2d.hlsl", string)
@(private)
MARKER :: "//B3_SHAPES"
@(private)
LIGHTING_MARKER :: "//R_LIGHTING"
@(private)
INSTANCE_TEXELS :: size_of(b3o.GpuInstance) / 16
// transparent instances of a kind a frame drawn from its buffer (384 KB each); a frame with more draws the rest from its own memory
@(private)
TRANSPARENT_CAPACITY :: 4096

@(private)
KIND_DEFINES := [b3o.GpuKind]string{.CUBE = "#define KIND_CUBE\n", .SPHERE = "#define KIND_SPHERE\n", .CAPSULE = "#define KIND_CAPSULE\n", .TRIANGLE = "#define KIND_TRIANGLE\n"}

Renderer :: struct {
    shaders:     [b3o.GpuKind]k2.R3d_Shader,
    sky:         k2.R3d_Shader,
    casters:     [b3o.GpuKind]k2.R3d_Shader,
    depths:      [b3o.GpuKind]k2.R3d_Shader,   // the prepass of the ambient occlusion: the shape shaders with B3_DEPTH_ONLY
    ao:          rk.AmbientOcclusion,
    ao_ok:       bool,
    probe:       rk.RenderTarget,              // 1x1, read back by `RendererWait`
    ibl:         k2.Texture,             // the atlas of scene_ibl.odin, RGBA32F, read with texel fetches as the albedo map
    ibl_version: int,
    cube:        k2.R3d_Mesh,
    triangle:    k2.R3d_Mesh,
    target:      rk.RenderTarget,
    opaque:      [b3o.GpuKind]k2.R3d_Instance_Buffer,   // the opaque instances of this frame, at the capacity of the scene
    transparent: [b3o.GpuKind]k2.R3d_Instance_Buffer,   // the first TRANSPARENT_CAPACITY transparent instances of this frame
    sky_buffer:  k2.R3d_Instance_Buffer,                // the sky's one instance (zeros: the shader reads the material)
    overlays:    rk.Overlays,                           // lines and points against the prepass depth (b3o.gpu_overlays)
    edges:       rk.Overlays,                           // the shape edges, over the overlay program with a buffer of their own
    highlight:   rk.Highlight,                          // the selected body's outline against the prepass depth (b3o.gpu_outline)
    text:        rk.WorldText,                          // the labels in the scene with a halo (b3o.gpu_text)
    selected:    [b3o.GpuKind]k2.R3d_Instance_Buffer,   // its instances, written once a frame
    tone:        rk.ToneMap,                            // the float scene target and the tone map pass (not in a browser: per fragment there)
    tone_used:   bool,                                  // the last RendererDraw went through it
    msaa_used:   bool,                                  // and its float target was multisampled
    prepass_used: bool,                                 // and the rasterized opaque shapes went depth only into its samples first
}

// After the window opened and the layer started (`r3d_init`). False when a shader did not compile.
RendererInit :: proc(r: ^Renderer) -> bool {
    text: string = SHAPES_GLSL
    at: int = strings.index(text, MARKER)
    assert(at >= 0)
    glsl_body: string = strings.concatenate({text[:at], b3o.GPU_SHAPES_GLSL, text[at + len(MARKER):]}, context.temp_allocator)
    // rendering's shared lighting in HLSL, at its marker (the GLSL has it in front of GPU_SHAPES_GLSL)
    hlsl: string = SHAPES_HLSL
    hlsl_at: int = strings.index(hlsl, LIGHTING_MARKER)
    assert(hlsl_at >= 0)
    hlsl_body: string = strings.concatenate({hlsl[:hlsl_at], rshaders.LIGHTING_HLSL, hlsl[hlsl_at + len(LIGHTING_MARKER):]}, context.temp_allocator)
    shader :: proc(define, glsl_body, hlsl_body: string) -> (k2.R3d_Shader, bool) {
        return k2.r3d_shader_create({
            glsl = strings.concatenate({define, glsl_body}, context.temp_allocator),
            hlsl = strings.concatenate({define, hlsl_body}, context.temp_allocator),
            instance_texels = INSTANCE_TEXELS,
        })
    }
    for kind in b3o.GpuKind {
        ok: bool
        r.shaders[kind], ok = shader(KIND_DEFINES[kind], glsl_body, hlsl_body)
        if !ok { return false }
    }
    sky_ok: bool
    r.sky, sky_ok = shader("#define KIND_SKY\n", glsl_body, hlsl_body)
    if !sky_ok { return false }
    for kind in b3o.GpuKind {
        ok: bool
        r.casters[kind], ok = shader(strings.concatenate({"#define B3_LAYER_CASTER\n", KIND_DEFINES[kind]}, context.temp_allocator), glsl_body, hlsl_body)
        if !ok { return false }
        r.depths[kind], ok = shader(strings.concatenate({"#define B3_DEPTH_ONLY\n", KIND_DEFINES[kind]}, context.temp_allocator), glsl_body, hlsl_body)
        if !ok { return false }
    }
    r.ao_ok = rk.AoLoad(&r.ao)
    corners: [8][3]f32 = b3o.GPU_CUBE_CORNERS
    indices16: [36]u16 = b3o.GPU_CUBE_INDICES
    vertices: [8]k2.R3d_Vertex
    for c, i in corners {
        vertices[i] = {position = c, normal = c * 2, color = {255, 255, 255, 255}}
    }
    indices: [36]u32
    for index, i in indices16 { indices[i] = u32(index) }
    ok: bool
    r.cube, ok = k2.r3d_mesh_create(vertices[:], indices[:])
    if !ok { return false }
    weights: [3][3]f32 = b3o.GPU_TRIANGLE_CORNERS
    corner_vertices: [3]k2.R3d_Vertex
    for w, i in weights {
        corner_vertices[i] = {position = w, normal = {0, 1, 0}, color = {255, 255, 255, 255}}
    }
    r.triangle, ok = k2.r3d_mesh_create(corner_vertices[:], {0, 1, 2})
    if !ok { return false }
    for kind in b3o.GpuKind {
        r.opaque[kind], ok = k2.r3d_instance_buffer_create(b3o.GPU_TRIANGLE_CAPACITY if kind == .TRIANGLE else b3o.GPU_SHAPE_CAPACITY, INSTANCE_TEXELS)
        if !ok { return false }
        r.transparent[kind], ok = k2.r3d_instance_buffer_create(TRANSPARENT_CAPACITY, INSTANCE_TEXELS)
        if !ok { return false }
    }
    r.sky_buffer, ok = k2.r3d_instance_buffer_create(1, INSTANCE_TEXELS)
    if !ok { return false }
    dummy: b3o.GpuInstance
    k2.r3d_instance_buffer_update(r.sky_buffer, 0, &dummy, 1)
    // the overlays test against the occlusion's depth prepass, so they need its passes
    b3o.gpu_overlays = r.ao_ok && rk.OverlaysLoad(&r.overlays, b3o.GPU_OVERLAY_CAPACITY) && rk.OverlaysLoadSharing(&r.edges, &r.overlays, b3o.GPU_EDGE_CAPACITY)
    outline_ok: bool = r.ao_ok && rk.HighlightLoad(&r.highlight)
    for kind in b3o.GpuKind {
        if !outline_ok { break }
        r.selected[kind], outline_ok = k2.r3d_instance_buffer_create(b3o.GPU_HIGHLIGHT_TRIANGLE_CAPACITY if kind == .TRIANGLE else b3o.GPU_HIGHLIGHT_CAPACITY, INSTANCE_TEXELS)
    }
    b3o.gpu_outline = outline_ok
    b3o.gpu_text = rk.WorldTextLoad(&r.text, TEXT_FONT, text_glyphs[:])
    // without it the shapes tone map per fragment, as before
    _ = rk.ToneMapLoad(&r.tone)
    return true
}

RendererUnload :: proc(r: ^Renderer) {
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
    rk.AoUnload(&r.ao)
    rk.OverlaysUnload(&r.edges)
    rk.OverlaysUnload(&r.overlays)
    b3o.gpu_overlays = false
    rk.HighlightUnload(&r.highlight)
    for buffer in r.selected {
        if buffer != {} { k2.r3d_instance_buffer_destroy(buffer) }
    }
    b3o.gpu_outline = false
    rk.WorldTextUnload(&r.text)
    b3o.gpu_text = false
    rk.ToneMapUnload(&r.tone)
    rk.TargetUnload(&r.probe)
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
    rk.TargetUnload(&r.target)
    r^ = {}
}

// `blend` false: the opaque instances of the kind, from its buffer; true: `instances`, the transparent ones
@(private)
// `coverage`: opaque shapes of a multisampled target; the spheres and capsules turn their silhouette into covered samples
drawKind :: proc(r: ^Renderer, kind: b3o.GpuKind, instances: []b3o.GpuInstance, frame: b3o.GpuFrame, blend: bool, coverage: bool = false) {
    if len(instances) == 0 { return }
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = r.shaders[kind]
    material.unlit = true
    // the atlas is read with texel fetches; a NEAREST sampler also keeps the float texture complete in WebGL without float filtering
    material.albedo = r.ibl
    material.nearest = true
    // impostor boxes from the inside too (the eye may sit in one), mesh triangles from both sides; the cubes too, so their winding does
    // not have to match the layer's front face
    material.double_sided = true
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
        buffered: int = min(len(instances), TRANSPARENT_CAPACITY)
        k2.r3d_draw_buffer(mesh, material, r.transparent[kind], buffered)
        if len(instances) > buffered {
            k2.r3d_draw_packed(mesh, material, raw_data(instances[buffered:]), len(instances) - buffered, INSTANCE_TEXELS)
        }
    } else {
        k2.r3d_draw_buffer(mesh, material, r.opaque[kind], len(instances))
    }
}

// The casters into the layer's sun shadow, every opaque shape once per cascade (the layer gives each its quadrant's viewport), which
// `environment` then carries into the scene (false: the layer made no map, the shapes are lit everywhere)
@(private)
drawShadows :: proc(r: ^Renderer, camera: k2.R3d_Camera, environment: k2.R3d_Environment) -> bool {
    if !k2.r3d_shadow_begin(camera, environment) { return false }
    for c in 0 ..< k2.r3d_shadow_cascades() {
        k2.r3d_shadow_cascade(c)
        for kind in b3o.GpuKind {
            opaque, _ := b3o.GpuSceneInstances(kind)
            if len(opaque) == 0 { continue }
            material: k2.R3d_Material = k2.r3d_material_default()
            material.shader = r.casters[kind]
            material.unlit = true
            material.double_sided = true
            mesh: k2.R3d_Mesh = r.triangle if kind == .TRIANGLE else r.cube
            k2.r3d_draw_buffer(mesh, material, r.opaque[kind], len(opaque))
        }
    }
    k2.r3d_shadow_end()
    return true
}

// Waits until the GPU finished the frame sent before (for timing, `-define:B3_MEASURE` of the demo)
RendererWait :: proc(r: ^Renderer) {
    rk.GpuWait(&r.probe)
}

// The last `RendererDraw` made the ambient occlusion
RendererOcclusion :: proc(r: ^Renderer) -> bool {
    return r.ao.result != {}
}

// The last ambient occlusion was made at half resolution (`gpu_render.ao_resolution`)
RendererOcclusionHalf :: proc(r: ^Renderer) -> bool {
    return r.ao.result != {} && r.ao.result_half
}

// The last `RendererDraw` drew the scene into the float target and tone mapped it once (not in a browser)
RendererToneMapped :: proc(r: ^Renderer) -> bool {
    return r.tone_used
}

// The last `RendererDraw` drew into a multisampled float target (`gpu_render.msaa`)
RendererMultisampled :: proc(r: ^Renderer) -> bool {
    return r.msaa_used
}

// The last `RendererDraw` drew the rasterized opaque shapes depth only into the multisampled target first (`gpu_render.msaa_prepass`)
RendererPrepassed :: proc(r: ^Renderer) -> bool {
    return r.prepass_used
}

// Depth only into the samples (`R3d_Material.depth_only`): the shading after it then passes the layer's GEQUAL only where it is what is
// seen, so each sample is shaded once (b3o.GPU_PREPASS_KINDS says why only these kinds)
@(private)
drawPrepass :: proc(r: ^Renderer) {
    for kind in b3o.GPU_PREPASS_KINDS {
        opaque, _ := b3o.GpuSceneInstances(kind)
        if len(opaque) == 0 { continue }
        material: k2.R3d_Material = k2.r3d_material_default()
        material.shader = r.depths[kind]
        material.unlit = true
        material.double_sided = true
        material.depth_only = true
        k2.r3d_draw_buffer(r.triangle if kind == .TRIANGLE else r.cube, material, r.opaque[kind], len(opaque))
    }
}

// gfx/gtao.c: the linear depth of the opaque shapes into rendering's prepass target, then its passes; the shapes read `r.ao.result`
@(private)
drawOcclusion :: proc(r: ^Renderer, frame: b3o.GpuFrame, camera: k2.R3d_Camera) {
    drawDepth(r, camera)
    rk.AoRun(&r.ao, frame.gtao, frame.fov_degrees, camera)
}

// The linear view depth of the opaque shapes into the occlusion's prepass target, which the occlusion and the overlays read
@(private)
drawDepth :: proc(r: ^Renderer, camera: k2.R3d_Camera) {
    rk.AoDepthBegin(&r.ao)
    k2.r3d_begin_scene(camera, k2.r3d_environment_default())
    for kind in b3o.GpuKind {
        opaque, _ := b3o.GpuSceneInstances(kind)
        if len(opaque) == 0 { continue }
        material: k2.R3d_Material = k2.r3d_material_default()
        material.shader = r.depths[kind]
        material.unlit = true
        material.double_sided = true
        k2.r3d_draw_buffer(r.triangle if kind == .TRIANGLE else r.cube, material, r.opaque[kind], len(opaque))
    }
    k2.r3d_end_scene()
}

// The selected body's shapes alone into the highlight's depth target, with the prepass shaders (the mask of their full projection)
@(private)
drawHighlightDepth :: proc(r: ^Renderer, camera: k2.R3d_Camera) {
    rk.HighlightDepthBegin(&r.highlight)
    k2.r3d_begin_scene(camera, k2.r3d_environment_default())
    for kind in b3o.GpuKind {
        selected: []b3o.GpuInstance = b3o.GpuHighlightInstances(kind)
        if len(selected) == 0 { continue }
        material: k2.R3d_Material = k2.r3d_material_default()
        material.shader = r.depths[kind]
        material.unlit = true
        material.double_sided = true
        k2.r3d_draw_buffer(r.triangle if kind == .TRIANGLE else r.cube, material, r.selected[kind], len(selected))
    }
    k2.r3d_end_scene()
}

// sky.glsl, after the opaque shapes and before the transparent ones: one dummy instance, the triangle's corners in the material
@(private)
drawSky :: proc(r: ^Renderer, frame: b3o.GpuFrame, aspect: f32) {
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = r.sky
    material.unlit = true
    material.double_sided = true
    material.albedo = r.ibl
    material.nearest = true
    corners: [3]b3o.Vec3 = b3o.GpuSkyCorners(frame, aspect)
    material.user[0] = {corners[0].x, corners[0].y, corners[0].z, frame.sky.x}
    material.user[1] = {corners[1].x, corners[1].y, corners[1].z, frame.sky.y}
    material.user[2] = {corners[2].x, corners[2].y, corners[2].z, frame.tone.x}
    material.user[3] = {frame.sun_dir.x, frame.sun_dir.y, frame.sun_dir.z, frame.tone.y}
    k2.r3d_draw_buffer(r.triangle, material, r.sky_buffer, 1)
}

// Draws the recorded scene into the renderer's render texture of `width` x `height` (made again when the size changes) over `background`
// and answers its texture (row 0 on top).
RendererDraw :: proc(r: ^Renderer, frame: b3o.GpuFrame, width, height: int, background: k2.Color) -> ^k2.Texture {
    rk.TargetFit(&r.target, width, height, .RGBA_8_Norm)
    if r.ibl == {} || r.ibl_version != frame.ibl_version {
        if r.ibl == {} { r.ibl = k2.create_texture(b3o.GPU_IBL_WIDTH, b3o.GPU_IBL_HEIGHT, .RGBA_32_Float) }
        k2.update_texture(r.ibl, slice.to_bytes(b3o.GpuIblPixels()), {0, 0, b3o.GPU_IBL_WIDTH, b3o.GPU_IBL_HEIGHT})
        r.ibl_version = frame.ibl_version
    }
    camera: k2.R3d_Camera = {position = frame.eye, target = frame.target, up = frame.up, fov_y_degrees = frame.fov_degrees, near = frame.near, far = frame.far}
    environment: k2.R3d_Environment = k2.r3d_environment_default()
    environment.sun_direction = frame.sun_dir
    // the modes of scene_shadow.odin as the layer's sun shadow: the same distances, map sizes, splits (PSSM from SPLIT_NEAR) and texel snap
    switch b3o.gpu_shadow_mode {
    case .OFF:
    case .SIMPLE:
        environment.shadow = {mode = .Simple, distance = b3o.GPU_SHADOW_SIMPLE_FAR, size = b3o.GPU_SHADOW_SIMPLE_SIZE}
    case .CASCADED:
        environment.shadow = {
            mode = .Cascaded, distance = b3o.GPU_SHADOW_SPLIT_FAR, size = 2 * b3o.GPU_SHADOW_CASCADE_SIZE, cascades = b3o.GPU_SHADOW_CASCADES,
            split_near = b3o.GPU_SHADOW_SPLIT_NEAR, split_lambda = b3o.GPU_SHADOW_LAMBDA,
        }
    }
    // the opaque instances once, for the cascades and the scene, and the transparent ones (outside of a scene: the layer flushes its batch first)
    for kind in b3o.GpuKind {
        opaque, clear := b3o.GpuSceneInstances(kind)
        if len(opaque) > 0 { k2.r3d_instance_buffer_update(r.opaque[kind], 0, raw_data(opaque), len(opaque)) }
        if len(clear) > 0 { k2.r3d_instance_buffer_update(r.transparent[kind], 0, raw_data(clear), min(len(clear), TRANSPARENT_CAPACITY)) }
    }
    overlays: []rp.Overlay = b3o.GpuOverlays()
    edges: []rp.Overlay = b3o.GpuEdges()
    rk.OverlaysUpload(&r.overlays, overlays)
    rk.OverlaysUpload(&r.edges, edges)
    text_count: int = rp.TextGlyphs(b3o.GpuTextList(), &r.text.atlas, r.text.glyphs) if b3o.gpu_text else 0
    rk.WorldTextUpload(&r.text, r.text.glyphs[:text_count])
    highlight: bool = b3o.gpu_outline && b3o.GpuHighlightAny()
    if highlight {
        for kind in b3o.GpuKind {
            selected: []b3o.GpuInstance = b3o.GpuHighlightInstances(kind)
            if len(selected) > 0 { k2.r3d_instance_buffer_update(r.selected[kind], 0, raw_data(selected), len(selected)) }
        }
    }
    r.ao.result = {}
    depth_ok: bool = false
    if (frame.ao || len(overlays) > 0 || len(edges) > 0) && r.ao_ok && rk.AoFit(&r.ao, width, height) {
        depth_ok = true
        ao_frame: b3o.GpuFrame = frame
        if !frame.ao {
            drawDepth(r, camera)
        } else if b3o.GpuAoResolve(&ao_frame, width, height) {
            // the automatic resolution times the passes (the depth prepass included) between two waits, on a few frames only
            rk.GpuWait(&r.probe)
            start: time.Tick = time.tick_now()
            drawOcclusion(r, ao_frame, camera)
            rk.GpuWait(&r.probe)
            b3o.GpuAoTimed(f32(time.duration_milliseconds(time.tick_since(start))))
        } else {
            drawOcclusion(r, ao_frame, camera)
        }
    }
    highlight = highlight && rk.HighlightFit(&r.highlight, width, height)
    if highlight { drawHighlightDepth(r, camera) }
    // the official renderer's order: the scene (transparent shapes blended in linear light) into a float target, tone mapped once; a
    // negative saturation makes the shapes' r_tonemap hand out linear light
    hdr: bool = frame.float_target && rk.ToneMapFit(&r.tone, width, height, b3o.GPU_SCENE_SAMPLES if frame.msaa else 1)
    msaa: bool = hdr && r.tone.scene.samples > 1
    r.msaa_used = msaa
    r.prepass_used = false
    r.tone_used = hdr
    scene: b3o.GpuFrame = frame
    if hdr { scene.tone.y = -1 }
    k2.set_render_texture(r.tone.scene.texture if hdr else r.target.texture)
    // after the target is set: the layer fits the map to the aspect of the target (both are the size of the view)
    if environment.shadow.mode != .Off && !drawShadows(r, camera, environment) { environment.shadow = {} }
    k2.clear(background)
    k2.r3d_begin_scene(camera, environment)
    if frame.msaa_prepass && msaa {
        drawPrepass(r)
        r.prepass_used = true
    }
    for kind in b3o.GpuKind {
        opaque, _ := b3o.GpuSceneInstances(kind)
        drawKind(r, kind, opaque, scene, false, msaa)
    }
    drawSky(r, scene, f32(width) / f32(max(height, 1)))
    // the edges of the opaque shapes in linear light, under the transparent shapes, as `RenderEdgesInMSAA` of the official renderer (a blended
    // material writes no depth, so the transparent shapes still test against the opaque ones)
    if hdr && depth_ok { rk.OverlaysDraw(&r.edges, edges, frame.fov_degrees, r.ao.depth.texture.texture) }
    for kind in b3o.GpuKind {
        _, clear := b3o.GpuSceneInstances(kind)
        drawKind(r, kind, clear, scene, true)
    }
    if hdr {
        k2.r3d_end_scene()
        rk.ToneMapResolve(&r.tone)
        k2.set_render_texture(r.target.texture)
        k2.clear(background)
        k2.r3d_begin_scene(camera, k2.r3d_environment_default())
        rk.ToneMapDraw(&r.tone, frame.tone, frame.dither)
    }
    if highlight { rk.HighlightDraw(&r.highlight, rk.HIGHLIGHT_SELECT_COLOR, rk.HIGHLIGHT_SELECT_THICKNESS) }
    // without the float target the edges go over the tone mapped scene (their linear colours read as display colours there)
    if depth_ok && !hdr { rk.OverlaysDraw(&r.edges, edges, frame.fov_degrees, r.ao.depth.texture.texture) }
    if depth_ok { rk.OverlaysDraw(&r.overlays, overlays, frame.fov_degrees, r.ao.depth.texture.texture) }
    rk.WorldTextDraw(&r.text, r.text.glyphs[:text_count])
    k2.r3d_end_scene()
    k2.set_render_texture(nil)
    return &r.target.texture.texture
}
