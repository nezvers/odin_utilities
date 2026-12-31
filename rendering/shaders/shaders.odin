package render_shaders

import "core:fmt"

// The shader text every GPU drawer of the repository shares, as constants to put in front of a drawer's own code (or splice in at a marker of its file):
// the lighting arithmetic of the official Box3D samples (Cook-Torrance sun term, AgX tone map, Preetham sky, the 16 tap 7x7 shadow kernel). GLSL 3.30 /
// ES 3.00 for raylib, Karl2D's GL and WebGL 2 backends; HLSL for Karl2D's D3D11 backend. Imports nothing.

// The diffuse term of `brdf_evaluate`: "burley" (the default: Frostbite's renormalized Disney diffuse, Lagarde 2014; roughness gives
// the grazing retroreflection and the diffuse Fresnel) or "lambert" (the look of the official Box3D samples)
R_DIFFUSE :: #config(R_DIFFUSE, "burley")
#assert(R_DIFFUSE == "burley" || R_DIFFUSE == "lambert")
@(private="file")
DIFFUSE_DEFINE :: "#define R_DIFFUSE_LAMBERT\n" when R_DIFFUSE == "lambert" else ""

// The curve of `r_tonemap`: "gt" (the default: Uchimura's Gran Turismo curve, a linear middle, a contrast toe and a smooth shoulder,
// then sRGB) or "agx" (the curve of the official Box3D samples, which desaturates; they add saturation 1.4)
R_TONE_CURVE :: #config(R_TONE_CURVE, "gt")
#assert(R_TONE_CURVE == "gt" || R_TONE_CURVE == "agx")
@(private="file")
TONE_DEFINE :: "#define R_TONE_AGX\n" when R_TONE_CURVE == "agx" else ""

LIGHTING_GLSL :: DIFFUSE_DEFINE + TONE_DEFINE + #load("lighting.glsl", string)
LIGHTING_HLSL :: DIFFUSE_DEFINE + TONE_DEFINE + #load("lighting.hlsl", string)
// Ground truth ambient occlusion as full screen passes (`r_gtao_prefilter`, `r_gtao_main`, `r_gtao_denoise`; the drawer defines the reads, see the file)
AMBIENT_OCCLUSION_GLSL :: #load("ambient_occlusion.glsl", string)
AMBIENT_OCCLUSION_HLSL :: #load("ambient_occlusion.hlsl", string)
// Lines and points over a scene, hidden, dimmed or dashed behind it (`r_overlay_vertex`, `r_overlay_fragment`; the glue reads the instance and the depth, see the file)
OVERLAY_GLSL :: #load("overlay.glsl", string)
OVERLAY_HLSL :: #load("overlay.hlsl", string)
// The half resolution pass of a hook draw: `r_half_hidden` (the depth test against the nearest depth of a 2 x 2 block) and `r_half_upsample` (the depth aware composite)
HALF_GLSL :: #load("half.glsl", string)
HALF_HLSL :: #load("half.hlsl", string)
HIGHLIGHT_GLSL :: #load("highlight.glsl", string)
HIGHLIGHT_HLSL :: #load("highlight.hlsl", string)
WORLD_TEXT_GLSL :: #load("world_text.glsl", string)
// The shapes of rendering/scene (cubes, sphere and capsule impostors, triangles, the procedural ground grid, the sky): put `LIGHTING_GLSL` in
// front of it; the HLSL copy is part of rendering/glue_karl2d's shapes_karl2d.hlsl (change both)
SHAPES_GLSL :: #load("shapes.glsl", string)
WORLD_TEXT_HLSL :: #load("world_text.hlsl", string)

// Room for `AmbientOcclusionSettingsHead`: two rows of four numbers in %.9e and the words around them
AO_SETTINGS_HEAD_SIZE :: 512

// The settings rows of the ambient occlusion (`GtaoUniforms` rows 2 and 3 of rendering/lighting) as constants of a program, to put in front
// of the main pass: its arithmetic then folds them (0.19 ms less of 2.9 on a Steam Deck at 1280 x 720, both GL drawers). Row 3's slice
// count stays a read of the rows: a constant one unrolls the loop and was slower. Written into `buffer` (AO_SETTINGS_HEAD_SIZE); "" when it
// does not fit.
AmbientOcclusionSettingsHead :: proc(buffer: []u8, row2, row3: [4]f32, hlsl: bool) -> string {
    head: string
    if hlsl {
        head = fmt.bprintf(buffer, "#define R_GTAO_SETTINGS\nstatic const float4 R_GTAO_S2 = float4(%.9e, %.9e, %.9e, %.9e);\nstatic const float4 R_GTAO_S3 = float4(%.9e, %.9e, %.9e, 0.0);\n",
            row2[0], row2[1], row2[2], row2[3], row3[0], row3[1], row3[2])
    } else {
        head = fmt.bprintf(buffer, "#define R_GTAO_SETTINGS\nconst vec4 R_GTAO_S2 = vec4(%.9e, %.9e, %.9e, %.9e);\nconst vec4 R_GTAO_S3 = vec4(%.9e, %.9e, %.9e, 0.0);\n",
            row2[0], row2[1], row2[2], row2[3], row3[0], row3[1], row3[2])
    }
    // bprintf stops at the end of the buffer: a cut head would not compile
    if len(head) >= len(buffer) { return "" }
    return head
}
