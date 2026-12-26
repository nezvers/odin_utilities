package render_karl2d

// Ground truth ambient occlusion (rendering/lighting ambient_occlusion.odin, the shader text of rendering/shaders) on the Karl2D layer: the
// targets and the full screen passes, the same steps as glue_raylib's. The caller draws its opaque surfaces into `ao.depth` (after
// `AoDepthBegin`, inside its own r3d_begin_scene / r3d_end_scene) with a shader that writes the positive linear view depth to its colour; the
// target is RGBA32F (the layer's render textures are RGBA32F or RGBA8) and cleared to 0, which the passes read as the sky. `AoRun` then makes the
// visibility in `ao.result`, which the caller's shading reads with a texel fetch at its fragment's pixel (a nearest material map, so WebGL
// keeps the float texture complete). Each pass is one instance of a triangle over its target (shaders/ambient_occlusion_karl2d.*).

import "core:strings"
import k2 "../../karl2d"
import rlight "../lighting"
import rshaders "../shaders"

@(private = "file")
AO_GLSL :: #load("shaders/ambient_occlusion_karl2d.glsl", string)
@(private = "file")
AO_HLSL :: #load("shaders/ambient_occlusion_karl2d.hlsl", string)
@(private = "file")
AO_MARKER :: "//R_GTAO"
@(private = "file")
AO_TEXELS :: 6

AmbientOcclusion :: struct {
    width, height: int,
    depth: RenderTarget,                                 // level 0, the prepass
    levels: [rlight.GTAO_DEPTH_LEVELS]RenderTarget,      // 1 .. 4 (0 unused)
    work: RenderTarget,                                  // the noisy term, the packed edges
    terms: [2]RenderTarget,                              // the denoise passes, back and forth
    result: k2.Texture,                                  // the visibility of the last `AoRun`
    prefilter, main, denoise: k2.R3d_Shader,
    triangle: k2.R3d_Mesh,
}

@(private = "file")
aoShader :: proc(define: string) -> (k2.R3d_Shader, bool) {
    glsl: string = AO_GLSL
    hlsl: string = AO_HLSL
    at: int = strings.index(glsl, AO_MARKER)
    hlsl_at: int = strings.index(hlsl, AO_MARKER)
    assert(at >= 0 && hlsl_at >= 0)
    return k2.r3d_shader_create({
        glsl = strings.concatenate({define, glsl[:at], rshaders.AMBIENT_OCCLUSION_GLSL, glsl[at + len(AO_MARKER):]}, context.temp_allocator),
        hlsl = strings.concatenate({define, hlsl[:hlsl_at], rshaders.AMBIENT_OCCLUSION_HLSL, hlsl[hlsl_at + len(AO_MARKER):]}, context.temp_allocator),
        instance_texels = AO_TEXELS,
    })
}

// After the layer started (`r3d_init`). False when a pass did not compile.
AoLoad :: proc(ao: ^AmbientOcclusion) -> bool {
    ok: bool
    ao.prefilter, ok = aoShader("#define R_GTAO_PREFILTER\n")
    if !ok { return false }
    ao.main, ok = aoShader("#define R_GTAO_MAIN\n")
    if !ok { return false }
    ao.denoise, ok = aoShader("#define R_GTAO_DENOISE\n")
    if !ok { return false }
    corners: [3]k2.R3d_Vertex = {{position = {1, 0, 0}}, {position = {0, 1, 0}}, {position = {0, 0, 1}}}
    ao.triangle, ok = k2.r3d_mesh_create(corners[:], {0, 1, 2})
    return ok
}

AoUnload :: proc(ao: ^AmbientOcclusion) {
    aoTargetsFree(ao)
    for shader in ([]k2.R3d_Shader{ao.prefilter, ao.main, ao.denoise}) {
        if shader != {} { k2.r3d_shader_destroy(shader) }
    }
    if ao.triangle != {} { k2.r3d_mesh_destroy(ao.triangle) }
    ao^ = {}
}

@(private = "file")
aoTargetsFree :: proc(ao: ^AmbientOcclusion) {
    TargetUnload(&ao.depth)
    for &t in ao.levels { TargetUnload(&t) }
    TargetUnload(&ao.work)
    for &t in ao.terms { TargetUnload(&t) }
    ao.width, ao.height, ao.result = 0, 0, {}
}

// The targets for a view of `width` x `height`, made again only when the size changed
AoFit :: proc(ao: ^AmbientOcclusion, width, height: int) -> bool {
    if width == ao.width && height == ao.height && ao.depth.texture.render_target != k2.RENDER_TARGET_NONE { return true }
    aoTargetsFree(ao)
    if width <= 0 || height <= 0 { return false }
    ok: bool = TargetFit(&ao.depth, width, height) && TargetFit(&ao.work, width, height) && TargetFit(&ao.terms[0], width, height) && TargetFit(&ao.terms[1], width, height)
    for level in 1 ..< rlight.GTAO_DEPTH_LEVELS {
        w, h := rlight.GtaoLevelSize(width, height, level)
        ok = ok && TargetFit(&ao.levels[level], w, h)
    }
    if !ok {
        aoTargetsFree(ao)
        return false
    }
    ao.width, ao.height = width, height
    return true
}

// Sets the prepass target and clears it; the caller then draws its opaque surfaces between r3d_begin_scene and r3d_end_scene
AoDepthBegin :: proc(ao: ^AmbientOcclusion) {
    k2.set_render_texture(ao.depth.texture)
    k2.clear({0, 0, 0, 0})
}

@(private = "file")
aoPass :: proc(ao: ^AmbientOcclusion, shader: k2.R3d_Shader, target: ^RenderTarget, rows: ^[AO_TEXELS][4]f32, textures: []k2.Texture, camera: k2.R3d_Camera) {
    k2.set_render_texture(target.texture)
    k2.clear({0, 0, 0, 0})
    k2.r3d_begin_scene(camera, k2.r3d_environment_default())
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = shader
    material.unlit = true
    material.double_sided = true
    material.nearest = true
    slots: [5]^k2.Texture = {&material.albedo, &material.normal_map, &material.emissive_map, &material.occlusion_map, &material.metal_map}
    for texture, i in textures { slots[i]^ = texture }
    k2.r3d_draw_packed(ao.triangle, material, rows, 1, AO_TEXELS)
    k2.r3d_end_scene()
}

// The depth levels, the main pass and the denoise passes of a view of `fov_y_degrees` (`camera` only starts the layer's scenes); leaves no
// render texture set. The visibility is then `ao.result`.
AoRun :: proc(ao: ^AmbientOcclusion, settings: rlight.GtaoSettings, fov_y_degrees: f32, camera: k2.R3d_Camera) {
    if ao.width == 0 { return }
    u: rlight.GtaoUniforms = rlight.GtaoConstants(settings, fov_y_degrees, ao.width, ao.height)
    rows: [AO_TEXELS][4]f32
    for row, i in u { rows[i] = row }
    for level in 1 ..< rlight.GTAO_DEPTH_LEVELS {
        rows[5] = {f32(level), 0, 0, 0}
        source: k2.Texture = ao.depth.texture.texture if level == 1 else ao.levels[level - 1].texture.texture
        aoPass(ao, ao.prefilter, &ao.levels[level], &rows, {source}, camera)
    }
    levels: [rlight.GTAO_DEPTH_LEVELS]k2.Texture
    levels[0] = ao.depth.texture.texture
    for level in 1 ..< rlight.GTAO_DEPTH_LEVELS { levels[level] = ao.levels[level].texture.texture }
    aoPass(ao, ao.main, &ao.work, &rows, levels[:], camera)
    passes: int = rlight.GtaoDenoisePasses(settings)
    source: k2.Texture = ao.work.texture.texture
    for i in 0 ..< passes {
        rows[5] = {0, 1 if i == passes - 1 else 0, 0, 0}
        target: ^RenderTarget = &ao.terms[i % 2]
        aoPass(ao, ao.denoise, target, &rows, {source, ao.work.texture.texture}, camera)
        source = target.texture.texture
    }
    k2.set_render_texture(nil)
    ao.result = source
}
