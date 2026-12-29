package render_karl2d

// Ground truth ambient occlusion (rendering/lighting ambient_occlusion.odin, the shader text of rendering/shaders) on the Karl2D layer: the
// targets and the full screen passes, the same steps as glue_raylib's. The caller draws its opaque surfaces into `ao.depth` (after
// `AoDepthBegin`, inside its own r3d_begin_scene / r3d_end_scene) with a shader that writes the positive linear view depth to its colour; the
// target is R32F, as the depth levels (R16F where GLES renders only to half floats), and cleared to 0, which the passes read as the sky. `AoRun` then makes the
// visibility in `ao.result`, which the caller's shading reads with a texel fetch at its fragment's pixel (a nearest material map, so WebGL
// keeps the float texture complete). Each pass is one instance of a triangle over its target (shaders/ambient_occlusion_karl2d.*), drawn from
// an instance buffer of its own that is written only when its rows change (a new size, field of view or setting): `r3d_draw_packed` filled
// the layer's shared instance texture (2 MB, mapped with discard) once a pass, which made the passes cost 2.0 ms on D3D11 against 0.75 on GL.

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
@(private = "file")
AO_PASSES :: rlight.GTAO_DEPTH_LEVELS - 1 + 1 + rlight.GTAO_MAX_DENOISE_PASSES + 1   // the levels, the main pass, the denoise passes, the upsample

AmbientOcclusion :: struct {
    width, height: int,
    depth: RenderTarget,                                 // level 0, the prepass
    levels: [rlight.GTAO_DEPTH_LEVELS]RenderTarget,      // 1 .. 4 (0 unused)
    work: RenderTarget,                                  // RGBA8: the noisy term, the packed edges (0..1 and 4 x 2 bits: 8 bits hold them, as XeGTAO stores them)
    terms: [2]RenderTarget,                              // RGBA8: the denoise passes before the last, back and forth
    upsampled: RenderTarget,                             // R32F, the size of the view: the half resolution visibility brought back (`half_resolution`)
    final: RenderTarget,                                 // float: the last denoise pass, scaled by GTAO_OCCLUSION_SCALE (up to 1.5, as the official samples keep it)
    result: k2.Texture,                                  // the visibility of the last `AoRun`
    result_half: bool,                                   // it was made at half resolution
    prefilter, main, main_half, denoise, upsample: k2.R3d_Shader,
    baked: [rlight.GTAO_BAKED_PROGRAMS]BakedShader,     // main passes with the settings as constants (`aoBakedMain`)
    triangle: k2.R3d_Mesh,
    passes: [AO_PASSES]k2.R3d_Instance_Buffer,   // one instance each, the rows of the pass
    written: [AO_PASSES][AO_TEXELS][4]f32,       // what `passes` holds (all zero: not written yet)
}

// A main pass with the settings as constants: `state` 0 free, 1 made for `key`, -1 failed to compile for `key` (not tried again)
@(private = "file")
BakedShader :: struct {
    key:    rlight.GtaoBakedKey,
    shader: k2.R3d_Shader,
    state:  int,
}

@(private = "file")
aoShader :: proc(define: string, glsl_head: string = "", hlsl_head: string = "") -> (k2.R3d_Shader, bool) {
    glsl: string = AO_GLSL
    hlsl: string = AO_HLSL
    at: int = strings.index(glsl, AO_MARKER)
    hlsl_at: int = strings.index(hlsl, AO_MARKER)
    assert(at >= 0 && hlsl_at >= 0)
    return k2.r3d_shader_create({
        glsl = strings.concatenate({define, glsl_head, glsl[:at], rshaders.AMBIENT_OCCLUSION_GLSL, glsl[at + len(AO_MARKER):]}, context.temp_allocator),
        hlsl = strings.concatenate({define, hlsl_head, hlsl[:hlsl_at], rshaders.AMBIENT_OCCLUSION_HLSL, hlsl[hlsl_at + len(AO_MARKER):]}, context.temp_allocator),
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
    ao.main_half, ok = aoShader("#define R_GTAO_MAIN\n#define R_GTAO_TOP_LEVEL 3\n")
    if !ok { return false }
    ao.upsample, ok = aoShader("#define R_GTAO_UPSAMPLE\n")
    if !ok { return false }
    corners: [3]k2.R3d_Vertex = {{position = {1, 0, 0}}, {position = {0, 1, 0}}, {position = {0, 0, 1}}}
    ao.triangle, ok = k2.r3d_mesh_create(corners[:], {0, 1, 2})
    if !ok { return false }
    for &pass in ao.passes {
        pass, ok = k2.r3d_instance_buffer_create(1, AO_TEXELS)
        if !ok { return false }
    }
    return true
}

AoUnload :: proc(ao: ^AmbientOcclusion) {
    aoTargetsFree(ao)
    for shader in ([]k2.R3d_Shader{ao.prefilter, ao.main, ao.main_half, ao.denoise, ao.upsample}) {
        if shader != {} { k2.r3d_shader_destroy(shader) }
    }
    for b in ao.baked {
        if b.state == 1 { k2.r3d_shader_destroy(b.shader) }
    }
    if ao.triangle != {} { k2.r3d_mesh_destroy(ao.triangle) }
    for pass in ao.passes {
        if pass != {} { k2.r3d_instance_buffer_destroy(pass) }
    }
    ao^ = {}
}

@(private = "file")
aoTargetsFree :: proc(ao: ^AmbientOcclusion) {
    TargetUnload(&ao.depth)
    for &t in ao.levels { TargetUnload(&t) }
    TargetUnload(&ao.work)
    for &t in ao.terms { TargetUnload(&t) }
    TargetUnload(&ao.final)
    TargetUnload(&ao.upsampled)
    ao.width, ao.height, ao.result = 0, 0, {}
}

// The targets for a view of `width` x `height`, made again only when the size changed
AoFit :: proc(ao: ^AmbientOcclusion, width, height: int) -> bool {
    if width == ao.width && height == ao.height && ao.depth.texture.render_target != k2.RENDER_TARGET_NONE { return true }
    aoTargetsFree(ao)
    if width <= 0 || height <= 0 { return false }
    ok: bool = TargetFit(&ao.depth, width, height, .R_32_Float) && TargetFit(&ao.work, width, height, .RGBA_8_Norm) && TargetFit(&ao.terms[0], width, height, .RGBA_8_Norm) &&
        TargetFit(&ao.terms[1], width, height, .RGBA_8_Norm) && TargetFit(&ao.final, width, height, .RGBA_32_Float)
    for level in 1 ..< rlight.GTAO_DEPTH_LEVELS {
        w, h := rlight.GtaoLevelSize(width, height, level)
        ok = ok && TargetFit(&ao.levels[level], w, h, .R_32_Float)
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
aoPass :: proc(ao: ^AmbientOcclusion, index: int, shader: k2.R3d_Shader, target: ^RenderTarget, rows: ^[AO_TEXELS][4]f32, textures: []k2.Texture, camera: k2.R3d_Camera) {
    if ao.written[index] != rows^ {
        k2.r3d_instance_buffer_update(ao.passes[index], 0, rows, 1)
        ao.written[index] = rows^
    }
    k2.set_render_texture(target.texture)
    // A pass writes every pixel of its target, and its triangle writes z = 0 on every backend, so the depth test (GEQUAL, cleared to 0)
    // passes against what the last frame left: only a new target, whose depth is undefined, is cleared. The clears of every frame cost
    // the Steam Deck about 0.3 ms at full resolution (AO Medium and High, Karl2D GL; 0.05 ms at half): not metadata only on that driver.
    if !target.cleared {
        k2.clear({0, 0, 0, 0})
        target.cleared = true
    }
    k2.r3d_begin_scene(camera, k2.r3d_environment_default())
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = shader
    material.unlit = true
    material.double_sided = true
    material.nearest = true
    slots: [5]^k2.Texture = {&material.albedo, &material.normal_map, &material.emissive_map, &material.occlusion_map, &material.metal_map}
    for texture, i in textures { slots[i]^ = texture }
    // GL and WebGL read the rows as plain uniforms of the program (a draw runs at once, so the prefilter's four levels each get theirs);
    // D3D11 answers false and reads the instance texels
    k2.r3d_shader_set_uniforms(shader, rows[:])
    k2.r3d_draw_buffer(ao.triangle, material, ao.passes[index], 1)
    k2.r3d_end_scene()
}

// The main pass with the settings of `rows` as constants: the one made for them, else made now in a free slot; false when the slots are full
// or it did not compile (the caller draws with the pass that reads the rows)
@(private = "file")
aoBakedMain :: proc(ao: ^AmbientOcclusion, rows: rlight.GtaoUniforms, half: bool) -> (k2.R3d_Shader, bool) {
    key: rlight.GtaoBakedKey = rlight.GtaoBakedKeyOf(rows, half)
    for b in ao.baked {
        if b.state != 0 && b.key == key { return b.shader, b.state == 1 }
    }
    for &b in ao.baked {
        if b.state != 0 { continue }
        glsl, hlsl: [rshaders.AO_SETTINGS_HEAD_SIZE]u8
        glsl_head: string = rshaders.AmbientOcclusionSettingsHead(glsl[:], key.row2, key.row3, false)
        hlsl_head: string = rshaders.AmbientOcclusionSettingsHead(hlsl[:], key.row2, key.row3, true)
        if glsl_head == "" || hlsl_head == "" { return {}, false }
        b.key = key
        b.state = -1
        ok: bool
        b.shader, ok = aoShader("#define R_GTAO_MAIN\n#define R_GTAO_TOP_LEVEL 3\n" if half else "#define R_GTAO_MAIN\n", glsl_head, hlsl_head)
        if !ok {
            b.shader = {}
            return {}, false
        }
        b.state = 1
        return b.shader, true
    }
    return {}, false
}

// The depth levels, the main pass and the denoise passes of a view of `fov_y_degrees` (`camera` only starts the layer's scenes); leaves no
// render texture set. The visibility is then `ao.result`.
AoRun :: proc(ao: ^AmbientOcclusion, settings: rlight.GtaoSettings, fov_y_degrees: f32, camera: k2.R3d_Camera) {
    if ao.width == 0 { return }
    half: bool = settings.half_resolution
    pass_w, pass_h := rlight.GtaoPassSize(settings, ao.width, ao.height)
    // the main and denoise targets follow the size the passes run at, made again only when it changed (a switch of `half_resolution`)
    fitted: bool = TargetFit(&ao.work, pass_w, pass_h, .RGBA_8_Norm) && TargetFit(&ao.terms[0], pass_w, pass_h, .RGBA_8_Norm) &&
        TargetFit(&ao.terms[1], pass_w, pass_h, .RGBA_8_Norm) && TargetFit(&ao.final, pass_w, pass_h, .RGBA_32_Float)
    if half { fitted = fitted && TargetFit(&ao.upsampled, ao.width, ao.height, .R_32_Float) }
    if !fitted { return }
    rows: [AO_TEXELS][4]f32
    // the prefilter and the upsample work on the levels of the view, the main and denoise passes on the view they run at
    full: rlight.GtaoUniforms = rlight.GtaoConstants(settings, fov_y_degrees, ao.width, ao.height)
    pass: rlight.GtaoUniforms = rlight.GtaoConstants(settings, fov_y_degrees, pass_w, pass_h)
    for row, i in full { rows[i] = row }
    for level in 1 ..< rlight.GTAO_DEPTH_LEVELS {
        rows[5] = {f32(level), 0, 0, 0}
        source: k2.Texture = ao.depth.texture.texture if level == 1 else ao.levels[level - 1].texture.texture
        aoPass(ao, level - 1, ao.prefilter, &ao.levels[level], &rows, {source}, camera)
    }
    // the depth of the view the main pass runs at is level 0 of its reads: level 1 on the half view, whose deepest read is level 3 (4 of the view)
    levels: [rlight.GTAO_DEPTH_LEVELS]k2.Texture
    shift: int = 1 if half else 0
    for level in 0 ..< rlight.GTAO_DEPTH_LEVELS {
        from: int = min(level + shift, rlight.GTAO_DEPTH_LEVELS - 1)
        levels[level] = ao.depth.texture.texture if from == 0 else ao.levels[from].texture.texture
    }
    for row, i in pass { rows[i] = row }
    rows[5] = {}
    main, baked := aoBakedMain(ao, pass, half)
    if !baked { main = ao.main_half if half else ao.main }
    aoPass(ao, rlight.GTAO_DEPTH_LEVELS - 1, main, &ao.work, &rows, levels[:], camera)
    passes: int = rlight.GtaoDenoisePasses(settings)
    source: k2.Texture = ao.work.texture.texture
    for i in 0 ..< passes {
        rows[5] = {0, 1 if i == passes - 1 else 0, 0, 0}
        target: ^RenderTarget = &ao.final if i == passes - 1 else &ao.terms[i % 2]
        aoPass(ao, rlight.GTAO_DEPTH_LEVELS + i, ao.denoise, target, &rows, {source, ao.work.texture.texture}, camera)
        source = target.texture.texture
    }
    if half {
        for row, i in full { rows[i] = row }
        rows[5] = {}
        aoPass(ao, AO_PASSES - 1, ao.upsample, &ao.upsampled, &rows, {ao.depth.texture.texture, ao.levels[1].texture.texture, source}, camera)
        source = ao.upsampled.texture.texture
    }
    k2.set_render_texture(nil)
    ao.result = source
    ao.result_half = half
}
