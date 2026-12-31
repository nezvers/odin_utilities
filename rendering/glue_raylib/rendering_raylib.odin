package render_raylib

// The GPU renderer of `rendering` for raylib: a mesh of `render_mesh` (vertices, indices, parts) uploaded once, drawn with one shader that lights it the way
// `render_software` does (a light above the camera on the left, 0.22 ambient, two sided, the base color factor times the base color texture), seen from a
// `render_camera` orbit camera. The same mesh, textures and camera as the CPU renderer, so a viewer can switch between them.
//
// Raylib meshes take 16 bit indices, so a part is uploaded as chunks of at most 65535 distinct vertices with an index buffer each (`rmesh.MeshIndexChunk`:
// the triangles in their order, a new chunk when the next one's vertices do not fit), so the GPU holds the mesh's vertices, not three per triangle. raylib's
// `DrawMesh` draws indexed only while `Mesh.indices` is set, so a chunk keeps its 16 bit indices in memory too (freed by `UnloadMesh`).
// The normal map of a part bends the normal in the shader with the tangent frames of the vertices (`rmesh.VertexFrames`), as `render_software` does.
// Transparency: a Mask part discards the pixels whose alpha (texture times the factor) is under its cutoff; a Blend part is drawn after the others in two passes
// (its back faces, then its front faces, by the vertex normal against the view), each far chunk to near chunk
// (a chunk is sorted by its center, the triangles inside of one are not: a part that has to look right from everywhere should be a Mask), without writing depth.
// The emissive color of a part (factor times map) is added after the shading and its occlusion map takes away from the ambient 0.22, as `render_software` does with `Style.emissive_occlusion`.
// Shadows (`ModelDraw(..., shadows = .Hard)`, desktop GL only): the model casts on itself from the light, drawn into a `ShadowMap` (shadow_map.odin) before the picture;
// the light is lowered to the ambient where the map says shadow and the highlight goes. `rlight.ShadowQuality`: Hard one map of SHADOW_SIZE texels around the bounding
// sphere read with one hardware compare per pixel (a 2x2 filter), normal offset 1.5 texels; Soft a map of SHADOW_SOFT_SIZE read with the 16 tap kernel of rendering/shaders; Cascaded
// four cascades of SHADOW_CASCADED_SIZE / 2 texels fitted to the view between the near plane and the far side of the model (`rlight.ShadowFitCascades`), read with the
// kernel, the last 10 % of a cascade blended into the next. Bias: half a texel of depth, the normal offset grows with the angle to the light. Blend parts cast no
// shadow, Mask parts cast with their holes.
// Sky light (`ModelDraw(..., environment_pixels = pixels)`, desktop GL only, pixels of `rlight.ENVIRONMENT_WIDTH * rlight.ENVIRONMENT_HEIGHT`): the image based
// light of a Preetham sky (`rlight.EnvironmentBake`, baked into the caller's pixels when the light moved, an RGBA32F texture in the material slot of the BRDF
// table, rendering/shaders `r_ibl`) in place of the flat 0.22 ambient, scaled so that a surface facing up gets the same brightness (`rlight.EnvironmentAmbientScale`:
// no tone mapping here, the sky changes the colour of the ambient light), darkened by the occlusion map; the sun term, the metal highlight and the emissive colour
// stay. Give a fixed `light_direction` with it: a light that follows the camera bakes again every frame (about 70 ms).
// Limits: Shaded only (no triangle colors, no normals as colors, no edges), the metallic roughness map gives a GGX highlight, no reflections without the sky light, triangles outside of every part are not drawn.

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:time"
import rl "vendor:raylib"
import "vendor:raylib/rlgl"
import rcam "../camera"
import rlight "../lighting"
import rmesh "../mesh"
import rshaders "../shaders"
import rtex "../texture"

// the web build has no shadows and no shared lighting: these are used by the desktop only
_ :: fmt
_ :: strings
_ :: rshaders
_ :: time

NO_TEXTURE :: -1
// a Blend part is cut into chunks of at most this many triangles, sorted far to near (as glue_karl2d's pieces): a whole part in one chunk blends its
// triangles in index order
BLEND_CHUNK_TRIANGLES :: 128
SHADOW_SIZE :: 2048
SHADOW_SOFT_SIZE :: 1024         // the kernel spans 7 texels: on a map around one model, coarser texels make a penumbra that shows (and cost less)
SHADOW_CASCADED_SIZE :: 4096     // four cascades of 2048 in its quadrants
SHADOW_BIAS_TEXELS :: 0.5
SHADOW_NORMAL_OFFSET_TEXELS :: 1.5

// A piece of a part that is on the GPU
Chunk :: struct {
    mesh:    rl.Mesh,
    color:   rl.Color,            // the factor of a textured part (linear, as the file has it), else the part color as it shows
    texture: int,                 // the index in Model.textures or NO_TEXTURE
    normal_map: int,              // the index in Model.textures or NO_TEXTURE
    normal_scale: f32,
    alpha_mode: rmesh.PartAlpha,
    alpha_cutoff: f32,
    depth_first: bool,            // a blended chunk drawn as one surface: depth first, then colour where it is equal (`rmesh.Part.depth_first`)
    emissive: [3]f32,             // display space, added after the shading
    emissive_map: int,
    occlusion_map: int,
    occlusion_strength: f32,
    metallic, roughness: f32,
    metal_map: int,
    center:  [3]f32,              // of the bounds of its vertices, to sort the blended chunks
    sources: []u32,               // the vertex of `ModelUpload` behind each vertex of the chunk, for `ModelPose`
}

// A mesh on the GPU, made by `ModelUpload`
Model :: struct {
    chunks:    []Chunk,
    textures:  []rl.Texture2D,    // one per image, an empty one (id 0) where the image could not be read
    center:    [3]f32,            // the bounding sphere of the vertices, for the shadow map
    radius:    f32,
    allocator: runtime.Allocator,
    pose_version: u32,                // counts `ModelPose` calls: the scene drawer redraws the light views when it changes
}

// The flat ambient light of the plain look; the sky light is scaled to it (rlight.EnvironmentAmbientScale)
AMBIENT :: 0.22

// The shader, a material and the picture the model is drawn into when it is read back
Renderer :: struct {
    shader:    rl.Shader,
    material:  rl.Material,
    light_loc: i32,
    view_loc:  i32,
    use_normal_loc:   i32,
    alpha_mode_loc:   i32,
    blend_side_loc:   i32,
    alpha_cutoff_loc: i32,
    emissive_loc:     i32,
    use_emissive_loc: i32,
    use_occlusion_loc: i32,
    occlusion_strength_loc: i32,
    use_metal_loc: i32,
    use_metal_map_loc: i32,
    metal_factors_loc: i32,
    normal_scale_loc: i32,
    light_matrix_locs: [rlight.SHADOW_CASCADES_MAX]i32,
    shadow_info_loc:  i32,
    shadow_texels_loc: i32,
    shadow_biases_loc: i32,
    shadow_splits_loc: i32,
    eye_loc:          i32,
    target:    RenderTarget,
    // the shadow pass: a depth only shader and the map it draws into (made at once at its full size, the unit of the map is bound even when shadows are off)
    depth_shader:     rl.Shader,
    depth_material:   rl.Material,
    depth_cutoff_loc: i32,
    shadow_map:       ShadowMap,
    // the sky light: its atlas texture, what it was baked for and which bake the texture holds
    use_environment_loc: i32,
    sky_scale_loc: i32,
    sky_scale:    f32,
    sky_texture:  u32,
    sky:          rlight.Environment,
    sky_uploaded: int,
    // the ambient occlusion of the sky light: its quality (High from RendererInit), how its resolution is chosen (Auto: measured by `ao_auto`),
    // the passes (loaded at the first draw that asks, `ao_state` 1 ready, -1 failed) and the prepass shader
    ao_quality:    rlight.GtaoQuality,
    ao_resolution: rlight.GtaoResolution,
    ao_auto:       rlight.GtaoAuto,
    ao_drawn:      bool,        // the last `ModelDraw` darkened the sky light by it
    use_ao_loc:   i32,
    ao:           AmbientOcclusion,
    ao_state:     int,
    ao_depth_shader:     rl.Shader,
    ao_depth_material:   rl.Material,
    ao_depth_cutoff_loc: i32,
    ao_depth_eye_loc:    i32,
    ao_depth_view_loc:   i32,
}

when ODIN_OS == .JS {
    VERTEX_SOURCE :: `#version 100
attribute vec3 vertexPosition;
attribute vec2 vertexTexCoord;
attribute vec3 vertexNormal;
attribute vec4 vertexTangent;
uniform mat4 mvp;
varying vec2 uv;
varying vec3 normal;
varying vec4 tangent;
void main() {
    uv = vertexTexCoord;
    normal = vertexNormal;
    tangent = vertexTangent;
    gl_Position = mvp * vec4(vertexPosition, 1.0);
}
`
    FRAGMENT_SOURCE :: `#version 100
precision mediump float;
varying vec2 uv;
varying vec3 normal;
varying vec4 tangent;
uniform sampler2D texture0;
uniform sampler2D normalMap;
uniform vec4 colDiffuse;
uniform vec3 lightDirection;
uniform vec3 viewDirection;
uniform float useNormalMap;
uniform float normalScale;
uniform float alphaMode;
uniform float alphaCutoff;
uniform sampler2D emissiveMap;
uniform sampler2D occlusionMap;
uniform vec3 emissiveColor;
uniform float useEmissiveMap;
uniform float useOcclusionMap;
uniform float occlusionStrength;
uniform sampler2D metalMap;
uniform vec2 metalFactors;
uniform float useMetal;
uniform float useMetalMap;
uniform float blendSide;     // 0 every face; 1 only those whose normal faces away from the eye, 2 only those that face it
void main() {
    vec3 n = normalize(normal);
    vec3 b0 = cross(n, tangent.xyz) * tangent.w;
    // the two passes of a blended chunk: back faces, then front faces, told by the vertex normal (the upload keeps the file's winding)
    if (blendSide > 0.5 && (dot(n, viewDirection) > 0.0) != (blendSide < 1.5)) { discard; }
    if (dot(n, viewDirection) > 0.0) { n = -n; }
    if (useNormalMap > 0.5 && dot(tangent.xyz, tangent.xyz) > 1e-20) {
        vec3 t = normalize(tangent.xyz - n * dot(n, tangent.xyz));
        vec3 b = cross(n, t);
        if (dot(b, b0) < 0.0) { b = -b; }
        vec3 local = texture2D(normalMap, uv).rgb * 2.0 - 1.0;
        vec3 bent = t * (local.x * normalScale) + b * (local.y * normalScale) + n * local.z;
        if (dot(bent, bent) > 1e-12) { n = normalize(bent); }
    }
    float shade = 0.22 + 0.78 * max(dot(n, lightDirection), 0.0);
    if (useOcclusionMap > 0.5) { shade -= 0.22 * occlusionStrength * (1.0 - texture2D(occlusionMap, uv).r); }
    vec3 emit = emissiveColor;
    if (useEmissiveMap > 0.5) { emit *= texture2D(emissiveMap, uv).rgb; }
    vec4 base = texture2D(texture0, uv) * colDiffuse;
    vec3 spec = vec3(0.0);
    if (useMetal > 0.5) {
        float metallic = metalFactors.x;
        float roughness = metalFactors.y;
        if (useMetalMap > 0.5) { vec3 mr = texture2D(metalMap, uv).rgb; roughness *= mr.g; metallic *= mr.b; }
        metallic = clamp(metallic, 0.0, 1.0);
        roughness = clamp(roughness, 0.0, 1.0);
        // GGX as r_sun_specular of rendering/shaders (not in front of this GLSL 100 text), under a sun of radiance 0.78 pi
        float ndl = max(dot(n, lightDirection), 0.0);
        float ndv = max(-dot(n, viewDirection), 1e-4);
        vec3 h = normalize(lightDirection - viewDirection);
        float a = max(roughness, 0.045) * max(roughness, 0.045);
        float a2 = a * a;
        float nh = max(dot(n, h), 0.0);
        float d = nh * nh * (a2 - 1.0) + 1.0;
        float vis = 0.5 / (ndl * sqrt(ndv * ndv * (1.0 - a2) + a2) + ndv * sqrt(ndl * ndl * (1.0 - a2) + a2) + 1e-5);
        vec3 f0 = mix(vec3(0.04), base.rgb, metallic);
        float t = 1.0 - max(-dot(viewDirection, h), 0.0);
        vec3 f = f0 + (vec3(1.0) - f0) * (t * t * t * t * t);
        spec = ndl > 0.0 ? a2 / (d * d) * vis * f * ndl * 0.78 : vec3(0.0);
        shade *= 1.0 - 0.65 * metallic;
    }
    if (alphaMode > 0.5 && alphaMode < 1.5 && base.a < alphaCutoff) { discard; }
    gl_FragColor = vec4(base.rgb * shade + spec + emit, alphaMode > 1.5 ? base.a : 1.0);
}
`
} else {
    VERTEX_SOURCE :: `#version 330
in vec3 vertexPosition;
in vec2 vertexTexCoord;
in vec3 vertexNormal;
in vec4 vertexTangent;
uniform mat4 mvp;
out vec2 uv;
out vec3 normal;
out vec4 tangent;
out vec3 world;
invariant gl_Position;
void main() {
    uv = vertexTexCoord;
    world = vertexPosition;
    normal = vertexNormal;
    tangent = vertexTangent;
    gl_Position = mvp * vec4(vertexPosition, 1.0);
}
`
    FRAGMENT_SOURCE :: `#version 330
in vec2 uv;
in vec3 normal;
in vec4 tangent;
in vec3 world;
uniform sampler2DShadow shadowMap;
uniform mat4 lightMatrices[4];
uniform vec4 shadowInfo;     // cascades (0: off), the kernel (1) or one tap (0), texels of a cascade, texels of the map
uniform vec4 shadowTexels;   // one texel in world units, per cascade
uniform vec4 shadowBiases;   // depth bias, per cascade
uniform vec4 shadowSplits;   // far view distance, per cascade
uniform vec3 eyePosition;
uniform sampler2D texture0;
uniform sampler2D normalMap;
uniform vec4 colDiffuse;
uniform vec3 lightDirection;
uniform vec3 viewDirection;
uniform float useNormalMap;
uniform float normalScale;
uniform float alphaMode;
uniform float alphaCutoff;
uniform sampler2D emissiveMap;
uniform sampler2D occlusionMap;
uniform vec3 emissiveColor;
uniform float useEmissiveMap;
uniform float useOcclusionMap;
uniform float occlusionStrength;
uniform sampler2D metalMap;
uniform vec2 metalFactors;
uniform float useMetal;
uniform float useMetalMap;
uniform float blendSide;     // 0 every face; 1 only those whose normal faces away from the eye, 2 only those that face it
out vec4 finalColor;
// one compare tap of the kernel in the cascade's quadrant, half a texel inside it
float modelTap(vec2 uv, float ref, ivec2 origin, int size) {
    float edge = 0.5 / float(size);
    return texture(shadowMap, vec3((clamp(uv, edge, 1.0 - edge) * float(size) + vec2(origin)) / shadowInfo.w, ref));
}
#define R_SHADOW_TAP modelTap
uniform sampler2D environmentMap;
uniform float useEnvironment;
uniform float skyScale;
uniform sampler2D aoMap;     // the visibility of the ambient occlusion passes, the size of the view
uniform float useAo;
#define R_IBL_TEXEL(p) texelFetch(environmentMap, p, 0)
`
    // the rest of the fragment shader, after rendering/shaders/lighting.glsl
    FRAGMENT_BODY :: `
// 1 lit, 0 in shadow from cascade c: the point moved along the surface normal (more where the light grazes, more for the wider kernel), into the light's clip
// space, one filtered compare or the kernel (smaller in the far cascades, so the blur stays the same in the world)
float cascadeShadow(int c, vec3 surface, float ndl) {
    int count = int(shadowInfo.x + 0.5);
    int size = int(shadowInfo.z + 0.5);
    bool soft = shadowInfo.y > 0.5;
    float texel = shadowTexels[c];
    float scale = soft ? clamp(shadowTexels.x / texel, 0.25, 1.0) : 1.0;
    float offset = soft ? (3.0 * scale + 0.5) * 1.41421 : 1.5;
    float sine = sqrt(max(1.0 - ndl * ndl, 0.0));
    vec4 l = lightMatrices[c] * vec4(world + surface * (offset * texel * sine), 1.0);
    vec3 p = l.xyz / l.w * 0.5 + 0.5;
    if (p.x < 0.0 || p.y < 0.0 || p.x > 1.0 || p.y > 1.0 || p.z > 1.0) return 1.0;
    float ref = p.z - shadowBiases[c];
    ivec2 origin = r_shadow_origin(c, count, size);
    if (!soft) return modelTap(p.xy, ref, origin, size);
    return r_shadow_pcf(p.xy, ref, scale, origin, size);
}
// the cascade of the view distance, the last 10 % of a cascade blended into the next; past the last one lit
float sunShadow(vec3 surface, float ndl) {
    int count = int(shadowInfo.x + 0.5);
    if (count == 0 || ndl <= 0.0) return 1.0;
    if (count == 1) return cascadeShadow(0, surface, ndl);
    float depth = dot(world - eyePosition, viewDirection);
    if (depth > shadowSplits[count - 1]) return 1.0;
    int c = 0;
    for (int i = 0; i < 3; i++) { if (i < count - 1 && depth > shadowSplits[i]) c = i + 1; }
    float s = cascadeShadow(c, surface, ndl);
    float start = c > 0 ? shadowSplits[max(c - 1, 0)] : 0.0;
    float band = (shadowSplits[c] - start) * 0.1;
    if (c < count - 1 && depth > shadowSplits[c] - band) {
        s = mix(s, cascadeShadow(min(c + 1, 3), surface, ndl), (depth - (shadowSplits[c] - band)) / band);
    }
    return s;
}
void main() {
    vec3 n = normalize(normal);
    vec3 b0 = cross(n, tangent.xyz) * tangent.w;
    // the two passes of a blended chunk: back faces, then front faces, told by the vertex normal (the upload keeps the file's winding)
    if (blendSide > 0.5 && (dot(n, viewDirection) > 0.0) != (blendSide < 1.5)) { discard; }
    if (dot(n, viewDirection) > 0.0) { n = -n; }
    float shadow = sunShadow(n, dot(n, lightDirection));
    if (useNormalMap > 0.5 && dot(tangent.xyz, tangent.xyz) > 1e-20) {
        vec3 t = normalize(tangent.xyz - n * dot(n, tangent.xyz));
        vec3 b = cross(n, t);
        if (dot(b, b0) < 0.0) { b = -b; }
        vec3 local = texture(normalMap, uv).rgb * 2.0 - 1.0;
        vec3 bent = t * (local.x * normalScale) + b * (local.y * normalScale) + n * local.z;
        if (dot(bent, bent) > 1e-12) { n = normalize(bent); }
    }
    float direct = 0.78 * max(dot(n, lightDirection), 0.0) * shadow;
    float shade = 0.22 + direct;
    float ao = 1.0;
    if (useOcclusionMap > 0.5) { ao -= occlusionStrength * (1.0 - texture(occlusionMap, uv).r); shade -= 0.22 * (1.0 - ao); }
    vec3 emit = emissiveColor;
    if (useEmissiveMap > 0.5) { emit *= texture(emissiveMap, uv).rgb; }
    vec4 base = texture(texture0, uv) * colDiffuse;
    vec3 spec = vec3(0.0);
    float metallic = 0.0;
    float roughness = 1.0;
    if (useMetal > 0.5) {
        metallic = metalFactors.x;
        roughness = metalFactors.y;
        if (useMetalMap > 0.5) { vec3 mr = texture(metalMap, uv).rgb; roughness *= mr.g; metallic *= mr.b; }
        metallic = clamp(metallic, 0.0, 1.0);
        roughness = clamp(roughness, 0.0, 1.0);
        // GGX under the sun whose Lambert term is 0.78 n.l (radiance 0.78 pi), as model_sky of the Karl2D glue and the software renderer
        spec = r_sun_specular(n, normalize(eyePosition - world), lightDirection, mix(vec3(0.04), base.rgb, metallic), roughness) * (0.78 * PBR_PI * shadow);
        shade *= 1.0 - 0.65 * metallic;
    }
    if (alphaMode > 0.5 && alphaMode < 1.5 && base.a < alphaCutoff) { discard; }
    vec3 color = base.rgb * shade;
    // the sky light in place of the flat ambient (model_sky.glsl of the Karl2D glue is the same)
    // the ambient occlusion darkens only the sky light, at the fragment's own pixel; a blended part is not in its prepass and keeps its light.
    // XeGTAO's visibility goes up to its occlusion scale (1.5): kept under 1, it only takes light away from the sky scaled to the flat ambient.
    if (useEnvironment > 0.5) {
        float gtao = useAo > 0.5 && alphaMode < 1.5 ? min(texelFetch(aoMap, ivec2(gl_FragCoord.xy), 0).r, 1.0) : 1.0;
        color = base.rgb * direct * (1.0 - 0.65 * metallic) + r_ibl(n, normalize(eyePosition - world), base.rgb, metallic, roughness) * (skyScale * ao * gtao);
    }
    finalColor = vec4(color + spec + emit, alphaMode > 1.5 ? base.a : 1.0);
}
`
    // the shadow pass: depth only, a Mask part cut out by its cutoff (0: opaque)
    DEPTH_VERTEX_SOURCE :: `#version 330
in vec3 vertexPosition;
in vec2 vertexTexCoord;
uniform mat4 mvp;
out vec2 uv;
void main() {
    uv = vertexTexCoord;
    gl_Position = mvp * vec4(vertexPosition, 1.0);
}
`
    DEPTH_FRAGMENT_SOURCE :: `#version 330
in vec2 uv;
uniform sampler2D texture0;
uniform vec4 colDiffuse;
uniform float alphaCutoff;
out vec4 finalColor;
void main() {
    if (alphaCutoff > 0.0 && (texture(texture0, uv) * colDiffuse).a < alphaCutoff) { discard; }
    finalColor = vec4(1.0);
}
`
    // the prepass of the ambient occlusion: the positive linear view depth of the opaque and masked parts
    AO_DEPTH_VERTEX_SOURCE :: `#version 330
in vec3 vertexPosition;
in vec2 vertexTexCoord;
uniform mat4 mvp;
uniform vec3 eyePosition;
uniform vec3 viewDirection;
out vec2 uv;
out float viewDepth;
void main() {
    uv = vertexTexCoord;
    viewDepth = dot(vertexPosition - eyePosition, viewDirection);
    gl_Position = mvp * vec4(vertexPosition, 1.0);
}
`
    AO_DEPTH_FRAGMENT_SOURCE :: `#version 330
in vec2 uv;
in float viewDepth;
uniform sampler2D texture0;
uniform vec4 colDiffuse;
uniform float alphaCutoff;
out vec4 finalColor;
void main() {
    if (alphaCutoff > 0.0 && (texture(texture0, uv) * colDiffuse).a < alphaCutoff) { discard; }
    finalColor = vec4(viewDepth);
}
`
}

// The shader and the material. Call once after the window is open.
RendererInit :: proc(renderer: ^Renderer) {
    when ODIN_OS == .JS {
        renderer.shader = rl.LoadShaderFromMemory(VERTEX_SOURCE, FRAGMENT_SOURCE)
    } else {
        fragment: cstring = strings.clone_to_cstring(strings.concatenate({FRAGMENT_SOURCE, MODEL_IBL_LAMBERT, rshaders.LIGHTING_GLSL, FRAGMENT_BODY}, context.temp_allocator), context.temp_allocator)
        renderer.shader = rl.LoadShaderFromMemory(VERTEX_SOURCE, fragment)
    }
    renderer.shader.locs[rl.ShaderLocationIndex.MATRIX_MVP] = rl.GetShaderLocation(renderer.shader, "mvp")
    renderer.shader.locs[rl.ShaderLocationIndex.COLOR_DIFFUSE] = rl.GetShaderLocation(renderer.shader, "colDiffuse")
    renderer.shader.locs[rl.ShaderLocationIndex.MAP_ALBEDO] = rl.GetShaderLocation(renderer.shader, "texture0")
    renderer.light_loc = rl.GetShaderLocation(renderer.shader, "lightDirection")
    renderer.shader.locs[rl.ShaderLocationIndex.MAP_NORMAL] = rl.GetShaderLocation(renderer.shader, "normalMap")
    renderer.view_loc = rl.GetShaderLocation(renderer.shader, "viewDirection")
    renderer.use_normal_loc = rl.GetShaderLocation(renderer.shader, "useNormalMap")
    renderer.normal_scale_loc = rl.GetShaderLocation(renderer.shader, "normalScale")
    renderer.alpha_mode_loc = rl.GetShaderLocation(renderer.shader, "alphaMode")
    renderer.blend_side_loc = rl.GetShaderLocation(renderer.shader, "blendSide")
    renderer.alpha_cutoff_loc = rl.GetShaderLocation(renderer.shader, "alphaCutoff")
    renderer.shader.locs[rl.ShaderLocationIndex.MAP_EMISSION] = rl.GetShaderLocation(renderer.shader, "emissiveMap")
    renderer.shader.locs[rl.ShaderLocationIndex.MAP_OCCLUSION] = rl.GetShaderLocation(renderer.shader, "occlusionMap")
    renderer.emissive_loc = rl.GetShaderLocation(renderer.shader, "emissiveColor")
    renderer.use_emissive_loc = rl.GetShaderLocation(renderer.shader, "useEmissiveMap")
    renderer.use_occlusion_loc = rl.GetShaderLocation(renderer.shader, "useOcclusionMap")
    renderer.occlusion_strength_loc = rl.GetShaderLocation(renderer.shader, "occlusionStrength")
    renderer.shader.locs[rl.ShaderLocationIndex.MAP_METALNESS] = rl.GetShaderLocation(renderer.shader, "metalMap")
    renderer.use_metal_loc = rl.GetShaderLocation(renderer.shader, "useMetal")
    renderer.use_metal_map_loc = rl.GetShaderLocation(renderer.shader, "useMetalMap")
    renderer.metal_factors_loc = rl.GetShaderLocation(renderer.shader, "metalFactors")
    renderer.material = rl.LoadMaterialDefault()
    renderer.material.shader = renderer.shader
    renderer.ao_quality = rlight.GTAO_DEFAULT.quality
    when SHADOWS_AVAILABLE {
        // the map sits in the slot of the height map, which this shader does not use: DrawMesh binds slot i to texture unit i
        renderer.shader.locs[rl.ShaderLocationIndex.MAP_HEIGHT] = rl.GetShaderLocation(renderer.shader, "shadowMap")
        for c in 0 ..< rlight.SHADOW_CASCADES_MAX {
            renderer.light_matrix_locs[c] = rl.GetShaderLocation(renderer.shader, fmt.ctprintf("lightMatrices[%d]", c))
        }
        renderer.shadow_info_loc = rl.GetShaderLocation(renderer.shader, "shadowInfo")
        renderer.shadow_texels_loc = rl.GetShaderLocation(renderer.shader, "shadowTexels")
        renderer.shadow_biases_loc = rl.GetShaderLocation(renderer.shader, "shadowBiases")
        renderer.shadow_splits_loc = rl.GetShaderLocation(renderer.shader, "shadowSplits")
        renderer.eye_loc = rl.GetShaderLocation(renderer.shader, "eyePosition")
        // the sky atlas in the slot of the BRDF table, a 2D slot this shader does not use otherwise
        renderer.shader.locs[rl.ShaderLocationIndex.MAP_BRDF] = rl.GetShaderLocation(renderer.shader, "environmentMap")
        renderer.use_environment_loc = rl.GetShaderLocation(renderer.shader, "useEnvironment")
        renderer.sky_scale_loc = rl.GetShaderLocation(renderer.shader, "skyScale")
        // the visibility of the ambient occlusion in the slot of the roughness map, which this shader does not use (the metal map carries it)
        renderer.shader.locs[rl.ShaderLocationIndex.MAP_ROUGHNESS] = rl.GetShaderLocation(renderer.shader, "aoMap")
        renderer.use_ao_loc = rl.GetShaderLocation(renderer.shader, "useAo")
        renderer.depth_shader = rl.LoadShaderFromMemory(DEPTH_VERTEX_SOURCE, DEPTH_FRAGMENT_SOURCE)
        renderer.depth_shader.locs[rl.ShaderLocationIndex.MATRIX_MVP] = rl.GetShaderLocation(renderer.depth_shader, "mvp")
        renderer.depth_shader.locs[rl.ShaderLocationIndex.COLOR_DIFFUSE] = rl.GetShaderLocation(renderer.depth_shader, "colDiffuse")
        renderer.depth_shader.locs[rl.ShaderLocationIndex.MAP_ALBEDO] = rl.GetShaderLocation(renderer.depth_shader, "texture0")
        renderer.depth_cutoff_loc = rl.GetShaderLocation(renderer.depth_shader, "alphaCutoff")
        renderer.depth_material = rl.LoadMaterialDefault()
        renderer.depth_material.shader = renderer.depth_shader
        ShadowMapResize(&renderer.shadow_map, SHADOW_SIZE)
        renderer.material.maps[rl.MaterialMapIndex.HEIGHT].texture = {id = renderer.shadow_map.texture, width = SHADOW_SIZE, height = SHADOW_SIZE, mipmaps = 1}
    }
}

RendererUnload :: proc(renderer: ^Renderer) {
    TargetUnload(&renderer.target)
    // not UnloadMaterial: it would unload the textures of the model and the shader a second time
    rl.MemFree(renderer.material.maps)
    rl.UnloadShader(renderer.shader)
    when SHADOWS_AVAILABLE {
        rl.MemFree(renderer.depth_material.maps)
        rl.UnloadShader(renderer.depth_shader)
        ShadowMapUnload(&renderer.shadow_map)
        if renderer.sky_texture != 0 { rlgl.UnloadTexture(renderer.sky_texture) }
        AoUnload(&renderer.ao)
        if renderer.ao_depth_shader.id != 0 {
            rl.MemFree(renderer.ao_depth_material.maps)
            rl.UnloadShader(renderer.ao_depth_shader)
        }
    }
    renderer^ = {}
}

// Puts the part ranges of a mesh on the GPU. `images` are the decoded textures of the parts (an empty one for an image that could not be read). `allocator` holds the
// chunk list and, while the upload runs, the vertex remap and the indices of a chunk. False when nothing could be uploaded.
ModelUpload :: proc(model: ^Model, vertices: []rmesh.Vertex, indices: []u32, parts: []rmesh.Part, images: []rtex.Texture, allocator: runtime.Allocator) -> bool {
    model.allocator = allocator
    if len(vertices) == 0 || len(indices) < 3 { return false }
    default_part: [1]rmesh.Part = {{index_offset = 0, index_count = len(indices), color = {1, 1, 1, 1}}}
    ranges: []rmesh.Part = parts if len(parts) > 0 else default_part[:]

    // the chunks of every part counted first, then made
    remap, remap_err := make([]rmesh.IndexRemap, len(vertices), allocator)
    if remap_err != nil { return false }
    defer delete(remap, allocator)
    generation: u32
    count: int
    for part in ranges {
        part_indices: []u32 = partIndices(indices, part)
        for start := 0; start < len(part_indices); {
            generation += 1
            n, _ := rmesh.MeshIndexChunk(chunkRange(part_indices[start:], part), rmesh.INDEX_CHUNK_VERTICES, remap, generation, nil, nil)
            if n == 0 { break }
            start += n * 3
            count += 1
        }
    }
    chunk_sources, sources_err := make([]u32, rmesh.INDEX_CHUNK_VERTICES, allocator)
    chunk_local, local_err := make([]u16, len(indices), allocator)
    defer delete(chunk_sources, allocator)
    defer delete(chunk_local, allocator)
    if sources_err != nil || local_err != nil { return false }
    chunks, chunk_err := make([]Chunk, count, allocator)
    textures, texture_err := make([]rl.Texture2D, len(images), allocator)
    if chunk_err != nil || texture_err != nil { return false }
    model.chunks, model.textures = chunks, textures
    low, high: [3]f32 = vertices[0].position, vertices[0].position
    for v in vertices {
        low = {min(low.x, v.position.x), min(low.y, v.position.y), min(low.z, v.position.z)}
        high = {max(high.x, v.position.x), max(high.y, v.position.y), max(high.z, v.position.z)}
    }
    model.center = (low + high) * 0.5
    for v in vertices {
        d: [3]f32 = v.position - model.center
        model.radius = max(model.radius, math.sqrt(d.x * d.x + d.y * d.y + d.z * d.z))
    }
    for image, i in images {
        if image.width <= 0 { continue }
        source: rl.Image = {data = raw_data(image.pixels), width = i32(image.width), height = i32(image.height), mipmaps = 1, format = .UNCOMPRESSED_R8G8B8A8}
        model.textures[i] = rl.LoadTextureFromImage(source)
        if image.filter == .Nearest {
            rl.SetTextureFilter(model.textures[i], .POINT)
        } else {
            rl.GenTextureMipmaps(&model.textures[i])
            rl.SetTextureFilter(model.textures[i], .TRILINEAR)
        }
        rl.SetTextureWrap(model.textures[i], .REPEAT)
    }

    // the frames of the vertices, only when a part has a normal map
    frames: [][2][3]f32
    for part in ranges { if part.maps[.Normal] > 0 { frames = make([][2][3]f32, len(vertices), allocator) } }
    defer delete(frames, allocator)
    if frames != nil { rmesh.VertexFrames(vertices, indices, frames) }

    made: int
    for part in ranges {
        texture: int = NO_TEXTURE
        alpha: u8 = u8(clamp(part.color.a, 0, 1) * 255)
        color: rl.Color = {u8(clamp(part.color.r, 0, 1) * 255), u8(clamp(part.color.g, 0, 1) * 255), u8(clamp(part.color.b, 0, 1) * 255), alpha}
        if image := part.image; image > 0 && image <= len(images) && model.textures[image - 1].id != 0 {
            texture = image - 1
        } else if len(parts) > 0 {
            // the color the CPU renderer shows for a part without a texture (the linear factor as an sRGB color)
            color = {srgb(part.color.r), srgb(part.color.g), srgb(part.color.b), alpha}
        } else {
            color = {190, 198, 210, 255}
            alpha = 255
        }
        normal_map: int = NO_TEXTURE
        if image := part.maps[.Normal]; image > 0 && image <= len(images) && model.textures[image - 1].id != 0 { normal_map = image - 1 }
        emissive_map, occlusion_map, metal_map: int = NO_TEXTURE, NO_TEXTURE, NO_TEXTURE
        if image := part.maps[.MetallicRoughness]; image > 0 && image <= len(images) && model.textures[image - 1].id != 0 { metal_map = image - 1 }
        if image := part.maps[.Emissive]; image > 0 && image <= len(images) && model.textures[image - 1].id != 0 { emissive_map = image - 1 }
        if image := part.maps[.Occlusion]; image > 0 && image <= len(images) && model.textures[image - 1].id != 0 { occlusion_map = image - 1 }
        part_indices: []u32 = partIndices(indices, part)
        for start := 0; start < len(part_indices) && made < len(model.chunks); {
            generation += 1
            n, vertex_count := rmesh.MeshIndexChunk(chunkRange(part_indices[start:], part), rmesh.INDEX_CHUNK_VERTICES, remap, generation, chunk_sources, chunk_local)
            if n == 0 { break }
            start += n * 3
            sources, clone_err := slice.clone(chunk_sources[:vertex_count], allocator)
            if clone_err != nil { break }
            model.chunks[made] = {sources = sources, mesh = chunkMesh(vertices, sources, chunk_local[:n * 3], frames if normal_map != NO_TEXTURE else nil), color = color, texture = texture, normal_map = normal_map, normal_scale = part.normal_scale if part.normal_scale > 0 else 1, alpha_mode = part.alpha_mode, depth_first = part.depth_first, alpha_cutoff = part.alpha_cutoff if part.alpha_cutoff > 0 else 0.5, emissive = {srgbFloat(part.emissive[0]), srgbFloat(part.emissive[1]), srgbFloat(part.emissive[2])}, emissive_map = emissive_map, occlusion_map = occlusion_map, metal_map = metal_map, metallic = part.metallic, roughness = part.roughness, occlusion_strength = part.occlusion_strength if part.occlusion_strength > 0 else 1, center = triangleCenter(vertices, sources)}
            made += 1
        }
    }
    model.chunks = model.chunks[:made]
    return made > 0
}

// The triangles a chunk of the part may take from `rest`: all of them, or BLEND_CHUNK_TRIANGLES of a Blend part
@(private)
chunkRange :: proc(rest: []u32, part: rmesh.Part) -> []u32 {
    return rest[:min(len(rest), BLEND_CHUNK_TRIANGLES * 3)] if part.alpha_mode == .Blend else rest
}

// The whole triangles of a part's index range
@(private)
partIndices :: proc(indices: []u32, part: rmesh.Part) -> []u32 {
    if part.index_offset < 0 || part.index_offset >= len(indices) { return nil }
    count: int = min(part.index_count, len(indices) - part.index_offset) / 3 * 3
    return indices[part.index_offset:][:count]
}

@(private)
triangleCenter :: proc(vertices: []rmesh.Vertex, indices: []u32) -> [3]f32 {
    low, high: [3]f32 = {max(f32), max(f32), max(f32)}, {min(f32), min(f32), min(f32)}
    for index in indices {
        low = {min(low.x, vertices[index].position.x), min(low.y, vertices[index].position.y), min(low.z, vertices[index].position.z)}
        high = {max(high.x, vertices[index].position.x), max(high.y, vertices[index].position.y), max(high.z, vertices[index].position.z)}
    }
    return (low + high) * 0.5
}

@(private)
srgbFloat :: proc(value: f32) -> f32 {
    return math.pow(clamp(value, 0, 1), 1.0 / 2.2)
}

@(private)
srgb :: proc(value: f32) -> u8 {
    return u8(math.pow(clamp(value, 0, 1), 1.0 / 2.2) * 255)
}

// The vertices `sources` of the mesh and the triangles `local` (indices into `sources`) on the GPU; the copies of the vertices in memory are freed
// again, the indices stay (raylib draws a mesh indexed only while it has them)
@(private)
chunkMesh :: proc(vertices: []rmesh.Vertex, sources: []u32, local: []u16, frames: [][2][3]f32) -> rl.Mesh {
    mesh: rl.Mesh
    count: int = len(sources)
    mesh.vertexCount = i32(count)
    mesh.triangleCount = i32(len(local) / 3)
    triangles: [^]u16 = cast([^]u16)rl.MemAlloc(u32(len(local) * size_of(u16)))
    copy(triangles[:len(local)], local)
    positions: [^]f32 = cast([^]f32)rl.MemAlloc(u32(count * 3 * size_of(f32)))
    normals: [^]f32 = cast([^]f32)rl.MemAlloc(u32(count * 3 * size_of(f32)))
    uvs: [^]f32 = cast([^]f32)rl.MemAlloc(u32(count * 2 * size_of(f32)))
    tangents: [^]f32 = cast([^]f32)rl.MemAlloc(u32(count * 4 * size_of(f32)))
    for index, i in sources {
        v: rmesh.Vertex = vertices[index]
        positions[i * 3], positions[i * 3 + 1], positions[i * 3 + 2] = v.position.x, v.position.y, v.position.z
        normals[i * 3], normals[i * 3 + 1], normals[i * 3 + 2] = v.normal.x, v.normal.y, v.normal.z
        uvs[i * 2], uvs[i * 2 + 1] = v.uv.x, v.uv.y
        // xyz the tangent, w the side of the bitangent (mirrored uvs)
        tangent: [4]f32
        if frames != nil {
            frame: [2][3]f32 = frames[index]
            bitangent_side: [3]f32 = {v.normal.y * frame[0].z - v.normal.z * frame[0].y, v.normal.z * frame[0].x - v.normal.x * frame[0].z, v.normal.x * frame[0].y - v.normal.y * frame[0].x}
            side: f32 = 1 if bitangent_side.x * frame[1].x + bitangent_side.y * frame[1].y + bitangent_side.z * frame[1].z >= 0 else -1
            tangent = {frame[0].x, frame[0].y, frame[0].z, side}
        }
        tangents[i * 4], tangents[i * 4 + 1], tangents[i * 4 + 2], tangents[i * 4 + 3] = tangent[0], tangent[1], tangent[2], tangent[3]
    }
    mesh.vertices, mesh.normals, mesh.texcoords, mesh.tangents, mesh.indices = positions, normals, uvs, tangents, triangles
    rl.UploadMesh(&mesh, false)
    rl.MemFree(positions)
    rl.MemFree(normals)
    rl.MemFree(uvs)
    rl.MemFree(tangents)
    mesh.vertices, mesh.normals, mesh.texcoords, mesh.tangents = nil, nil, nil, nil
    return mesh
}

// Moves the model to a new pose: `vertices` are the vertices of `ModelUpload` in the same order with new places and normals (an animated glTF
// model through `model_io.GltfPose`); the uv and the rest stay as uploaded. The positions and normals of every chunk are written again on the GPU
// (temporary memory for the copies), the bounds for the shadow map and the blend order follow. A normal map keeps the tangents of the upload.
ModelPose :: proc(model: ^Model, vertices: []rmesh.Vertex) {
    if len(vertices) == 0 { return }
    model.pose_version += 1
    low, high: [3]f32 = {max(f32), max(f32), max(f32)}, {min(f32), min(f32), min(f32)}
    for &chunk in model.chunks {
        count: int = len(chunk.sources)
        positions: [][3]f32 = make([][3]f32, count, context.temp_allocator)
        normals: [][3]f32 = make([][3]f32, count, context.temp_allocator)
        chunk_low, chunk_high: [3]f32 = {max(f32), max(f32), max(f32)}, {min(f32), min(f32), min(f32)}
        for source, i in chunk.sources {
            assert(int(source) < len(vertices))
            v: rmesh.Vertex = vertices[source]
            positions[i], normals[i] = v.position, v.normal
            chunk_low = {min(chunk_low.x, v.position.x), min(chunk_low.y, v.position.y), min(chunk_low.z, v.position.z)}
            chunk_high = {max(chunk_high.x, v.position.x), max(chunk_high.y, v.position.y), max(chunk_high.z, v.position.z)}
        }
        // raylib's mesh buffers: 0 the positions, 2 the normals
        rl.UpdateMeshBuffer(chunk.mesh, 0, raw_data(positions), i32(count * size_of([3]f32)), 0)
        rl.UpdateMeshBuffer(chunk.mesh, 2, raw_data(normals), i32(count * size_of([3]f32)), 0)
        chunk.center = (chunk_low + chunk_high) * 0.5
        low = {min(low.x, chunk_low.x), min(low.y, chunk_low.y), min(low.z, chunk_low.z)}
        high = {max(high.x, chunk_high.x), max(high.y, chunk_high.y), max(high.z, chunk_high.z)}
    }
    model.center = (low + high) * 0.5
    model.radius = 0
    for v in vertices {
        d: [3]f32 = v.position - model.center
        model.radius = max(model.radius, math.sqrt(d.x * d.x + d.y * d.y + d.z * d.z))
    }
}

ModelUnload :: proc(model: ^Model) {
    for chunk in model.chunks { rl.UnloadMesh(chunk.mesh); delete(chunk.sources, model.allocator) }
    for texture in model.textures { if texture.id != 0 { rl.UnloadTexture(texture) } }
    delete(model.chunks, model.allocator)
    delete(model.textures, model.allocator)
    model^ = {}
}

// Draws the model into the framebuffer that is current (the window, or a render texture) from the orbit camera, in the whole of it. The caller clears first.
// `shadows`: how the model casts on itself (`rlight.ShadowQuality`; desktop GL, ignored on the web). `light_direction`: toward the light in world space, a sun that stays where it is while the camera
// turns (zero: the light above the camera on the left, as the software renderer has it; what it lights is what the camera sees, so its shadows are mostly hidden).
// `ambient_occlusion` (desktop GL, with `environment_pixels`): the sky light is darkened where the model hides it from itself, by the ground truth ambient
// occlusion of rendering/lighting (`AmbientOcclusion`, a depth prepass of the opaque and masked parts, `rlight.GtaoModelSettings` of the model's radius).
ModelDraw :: proc(renderer: ^Renderer, model: Model, camera: rcam.Camera, normal_maps: bool = true, material_maps: bool = true, shadows: rlight.ShadowQuality = .Off, light_direction: [3]f32 = {}, environment_pixels: [][4]f32 = nil, ambient_occlusion: bool = false) {
    basis: rcam.Basis = rcam.CameraBasis(camera)
    light: rcam.Vec3 = basis.forward * -1 + basis.up * 0.5 + basis.right * -0.35
    if light_direction != {} { light = light_direction }
    light = light / math.sqrt(light.x * light.x + light.y * light.y + light.z * light.z)
    light_value: [3]f32 = light
    view_value: [3]f32 = basis.forward
    rl.SetShaderValue(renderer.shader, renderer.light_loc, &light_value, .VEC3)
    rl.SetShaderValue(renderer.shader, renderer.view_loc, &view_value, .VEC3)
    shadow_info: [4]f32
    when SHADOWS_AVAILABLE {
        if shadows != .Off && renderer.shadow_map.framebuffer != 0 && model.radius > 0 { shadow_info = drawShadowMap(renderer, model, camera, light, shadows) }
    }
    rl.SetShaderValue(renderer.shader, renderer.shadow_info_loc, &shadow_info, .VEC4)
    eye_value: [3]f32 = basis.eye
    rl.SetShaderValue(renderer.shader, renderer.eye_loc, &eye_value, .VEC3)
    use_environment: f32 = 0
    when SHADOWS_AVAILABLE {
        if environment_pixels != nil {
            rlight.EnvironmentUpdate(&renderer.sky, environment_pixels, light, rlight.SKY_TURBIDITY)
            if renderer.sky_uploaded != renderer.sky.version {
                data: rawptr = raw_data(environment_pixels)
                if renderer.sky_texture == 0 {
                    renderer.sky_texture = rlgl.LoadTexture(data, rlight.ENVIRONMENT_WIDTH, rlight.ENVIRONMENT_HEIGHT, i32(rl.PixelFormat.UNCOMPRESSED_R32G32B32A32), 1)
                    // texelFetch only, but a float texture with a linear filter may be incomplete
                    rlgl.TextureParameters(renderer.sky_texture, rlgl.TEXTURE_MIN_FILTER, rlgl.TEXTURE_FILTER_NEAREST)
                    rlgl.TextureParameters(renderer.sky_texture, rlgl.TEXTURE_MAG_FILTER, rlgl.TEXTURE_FILTER_NEAREST)
                } else {
                    rlgl.UpdateTexture(renderer.sky_texture, 0, 0, rlight.ENVIRONMENT_WIDTH, rlight.ENVIRONMENT_HEIGHT, i32(rl.PixelFormat.UNCOMPRESSED_R32G32B32A32), data)
                }
                renderer.sky_uploaded = renderer.sky.version
                renderer.sky_scale = rlight.EnvironmentAmbientScale(environment_pixels, AMBIENT)
            }
            use_environment = 1
        }
    }
    renderer.material.maps[rl.MaterialMapIndex.BRDF].texture = {id = renderer.sky_texture, width = rlight.ENVIRONMENT_WIDTH, height = rlight.ENVIRONMENT_HEIGHT, mipmaps = 1, format = .UNCOMPRESSED_R32G32B32A32}
    rl.SetShaderValue(renderer.shader, renderer.use_environment_loc, &use_environment, .FLOAT)
    rl.SetShaderValue(renderer.shader, renderer.sky_scale_loc, &renderer.sky_scale, .FLOAT)

    near, far: f64 = rlgl.GetCullDistanceNear(), rlgl.GetCullDistanceFar()
    // the same near distance as the CPU renderer
    rlgl.SetClipPlanes(f64(camera.distance) * 0.01, f64(camera.distance) * 100)
    view: rl.Camera3D = {position = basis.eye, target = camera.target, up = {0, 1, 0}, fovy = camera.fov * 180 / math.PI, projection = .PERSPECTIVE}
    use_ao: f32 = 0
    renderer.material.maps[rl.MaterialMapIndex.ROUGHNESS].texture = {}
    when SHADOWS_AVAILABLE {
        if ambient_occlusion && use_environment > 0 && drawOcclusion(renderer, model, camera, view, basis) {
            use_ao = 1
            renderer.material.maps[rl.MaterialMapIndex.ROUGHNESS].texture = {id = renderer.ao.result, width = i32(renderer.ao.width), height = i32(renderer.ao.height), mipmaps = 1, format = .UNCOMPRESSED_R32}
        }
    }
    rl.SetShaderValue(renderer.shader, renderer.use_ao_loc, &use_ao, .FLOAT)
    renderer.ao_drawn = use_ao > 0
    rl.BeginMode3D(view)
    rlgl.DisableBackfaceCulling()
    default_texture: rl.Texture2D = {id = rlgl.GetTextureIdDefault(), width = 1, height = 1, mipmaps = 1, format = .UNCOMPRESSED_R8G8B8A8}
    // opaque and masked chunks first, with depth; then the blended ones from far to near without writing depth, over what is there
    order: []int = make([]int, len(model.chunks), context.temp_allocator)
    distances: []f32 = make([]f32, len(model.chunks), context.temp_allocator)
    blended: int
    for chunk, i in model.chunks {
        if chunk.alpha_mode == .Blend {
            order[blended] = i
            offset: [3]f32 = chunk.center - basis.eye
            distances[i] = offset.x * offset.x + offset.y * offset.y + offset.z * offset.z
            blended += 1
        } else {
            drawChunk(renderer, model, chunk, default_texture, normal_maps, material_maps)
        }
    }
    if blended > 0 {
        // the alpha of the picture stays as the background has it (a picture that is read back keeps its opacity)
        rlgl.SetBlendFactorsSeparate(rlgl.SRC_ALPHA, rlgl.ONE_MINUS_SRC_ALPHA, rlgl.ZERO, rlgl.ONE, rlgl.FUNC_ADD, rlgl.FUNC_ADD)
        rl.BeginBlendMode(.CUSTOM_SEPARATE)
        rlgl.DisableDepthMask()
        // insertion sort: a model has a handful of blended chunks
        for i in 1 ..< blended {
            held: int = order[i]
            j: int = i
            for j > 0 && distances[order[j - 1]] < distances[held] {
                order[j] = order[j - 1]
                j -= 1
            }
            order[j] = held
        }
        // all back faces far to near, then all front faces far to near (three.js, Filament's twoPassesTwoSides): a far side never blends over a near one
        for side in ([2]f32{1, 2}) {
            pass_side: f32 = side
            rl.SetShaderValue(renderer.shader, renderer.blend_side_loc, &pass_side, .FLOAT)
            for i in order[:blended] {
                if model.chunks[i].depth_first { continue }
                drawChunk(renderer, model, model.chunks[i], default_texture, normal_maps, material_maps)
            }
        }
        every_side: f32 = 0
        // the depth first chunks: the nearest surface of all of them into the depth buffer (no colour), then their colour far to near where the depth is equal
        rl.SetShaderValue(renderer.shader, renderer.blend_side_loc, &every_side, .FLOAT)
        rl.EndBlendMode()
        rlgl.SetBlendFactorsSeparate(rlgl.ZERO, rlgl.ONE, rlgl.ZERO, rlgl.ONE, rlgl.FUNC_ADD, rlgl.FUNC_ADD)
        rl.BeginBlendMode(.CUSTOM_SEPARATE)
        rlgl.EnableDepthMask()
        for i in order[:blended] {
            if !model.chunks[i].depth_first { continue }
            drawChunk(renderer, model, model.chunks[i], default_texture, normal_maps, material_maps)
        }
        rl.EndBlendMode()
        rlgl.SetBlendFactorsSeparate(rlgl.SRC_ALPHA, rlgl.ONE_MINUS_SRC_ALPHA, rlgl.ZERO, rlgl.ONE, rlgl.FUNC_ADD, rlgl.FUNC_ADD)
        rl.BeginBlendMode(.CUSTOM_SEPARATE)
        rlgl.DisableDepthMask()
        for i in order[:blended] {
            if !model.chunks[i].depth_first { continue }
            drawChunk(renderer, model, model.chunks[i], default_texture, normal_maps, material_maps)
        }
        rl.SetShaderValue(renderer.shader, renderer.blend_side_loc, &every_side, .FLOAT)
        rlgl.EnableDepthMask()
        rl.EndBlendMode()
    }
    rlgl.EnableBackfaceCulling()
    rl.EndMode3D()
    rlgl.SetClipPlanes(near, far)
}

// The depth of the model seen from the light into the shadow map, its cascades, and the shadow uniforms of the shader. Hard and Soft: an orthographic view around
// the bounding sphere of the model, from the side of the light. Cascaded: `rlight.ShadowFitCascades` over the view from the near plane to the far side of the model,
// the caster margin the model's diameter (nothing else casts). Gives what the shader reads in `shadowInfo`. The framebuffer, viewport and matrices of the caller are
// put back.
@(private)
drawShadowMap :: proc(renderer: ^Renderer, model: Model, camera: rcam.Camera, light: [3]f32, quality: rlight.ShadowQuality) -> [4]f32 {
    cascaded: bool = quality == .Cascaded
    size: int = SHADOW_CASCADED_SIZE if cascaded else (SHADOW_SOFT_SIZE if quality == .Soft else SHADOW_SIZE)
    if !ShadowMapResize(&renderer.shadow_map, size) { return {} }
    // a new texture when the size changed: the material slot follows
    renderer.material.maps[rl.MaterialMapIndex.HEIGHT].texture = {id = renderer.shadow_map.texture, width = i32(size), height = i32(size), mipmaps = 1}
    if !ShadowMapBegin(&renderer.shadow_map) { return {} }
    saved_projection: rl.Matrix = rlgl.GetMatrixProjection()
    saved_view: rl.Matrix = rlgl.GetMatrixModelview()

    matrices: [rlight.SHADOW_CASCADES_MAX]rl.Matrix
    texels, biases, splits: [4]f32
    count: int = 1
    if cascaded {
        basis: rcam.Basis = rcam.CameraBasis(camera)
        viewport: [4]i32 = renderer.shadow_map.saved_viewport
        view: rlight.ShadowView = {
            eye = basis.eye, look = basis.forward, right = basis.right, up = basis.up,
            tan_half_fov = math.tan(camera.fov * 0.5), aspect = f32(max(viewport[2], 1)) / f32(max(viewport[3], 1)),
        }
        near: f32 = camera.distance * 0.01
        to_center: [3]f32 = model.center - basis.eye
        far: f32 = max(to_center.x * basis.forward.x + to_center.y * basis.forward.y + to_center.z * basis.forward.z + model.radius, near * 4)
        fits: [rlight.SHADOW_CASCADES_MAX]rlight.ShadowFit
        fits, count = rlight.ShadowFitCascades(view, light, {cascades = rlight.SHADOW_CASCADES_MAX, size = size / 2, near = near, far = far, margin = 2 * model.radius})
        for c in 0 ..< count {
            // clip = (rows 0 and 1, 2 * depth - 1): GL's depth range of the window is the light depth again
            r: [3][4]f32 = fits[c].rows
            matrices[c] = {
                r[0].x, r[0].y, r[0].z, r[0].w,
                r[1].x, r[1].y, r[1].z, r[1].w,
                2 * r[2].x, 2 * r[2].y, 2 * r[2].z, 2 * r[2].w - 1,
                0, 0, 0, 1,
            }
            texels[c], biases[c], splits[c] = fits[c].texel_world, fits[c].depth_bias, fits[c].far
        }
    } else {
        // a little larger than the sphere, so its rim does not touch the edge of the map
        radius: f32 = model.radius * 1.02
        up: rl.Vector3 = {0, 0, 1} if abs(light.y) > 0.999 else {0, 1, 0}
        eye: rl.Vector3 = model.center + light * (radius * 2)
        view: rl.Matrix = rl.MatrixLookAt(eye, model.center, up)
        projection: rl.Matrix = rl.MatrixOrtho(-radius, radius, -radius, radius, radius, radius * 3)
        // as the mvp of DrawMesh (the model transform is the identity); raymath matrices act on column vectors
        matrices[0] = projection * view
        texels[0] = 2 * radius / f32(size)
        // the depth of the map runs over 2 * radius of world: half a texel of it
        biases[0] = SHADOW_BIAS_TEXELS * texels[0] / (2 * radius)
        splits[0] = math.F32_MAX
    }

    // both faces cast: an open mesh or a thin part may show the light its back first
    rlgl.DisableBackfaceCulling()
    default_texture: rl.Texture2D = {id = rlgl.GetTextureIdDefault(), width = 1, height = 1, mipmaps = 1, format = .UNCOMPRESSED_R8G8B8A8}
    for c in 0 ..< count {
        ShadowMapCascade(&renderer.shadow_map, c, count)
        rlgl.SetMatrixProjection(matrices[c])
        rlgl.SetMatrixModelview(rl.Matrix(1))
        rl.SetShaderValueMatrix(renderer.shader, renderer.light_matrix_locs[c], matrices[c])
        for chunk in model.chunks {
            if chunk.alpha_mode == .Blend { continue }
            cutoff: f32 = chunk.alpha_cutoff if chunk.alpha_mode == .Mask else 0
            rl.SetShaderValue(renderer.depth_shader, renderer.depth_cutoff_loc, &cutoff, .FLOAT)
            renderer.depth_material.maps[rl.MaterialMapIndex.ALBEDO].color = chunk.color
            renderer.depth_material.maps[rl.MaterialMapIndex.ALBEDO].texture = default_texture if chunk.texture == NO_TEXTURE else model.textures[chunk.texture]
            rl.DrawMesh(chunk.mesh, renderer.depth_material, 1)
        }
    }
    rlgl.EnableBackfaceCulling()
    ShadowMapEnd(&renderer.shadow_map)
    rlgl.SetMatrixProjection(saved_projection)
    rlgl.SetMatrixModelview(saved_view)
    rl.SetShaderValue(renderer.shader, renderer.shadow_texels_loc, &texels, .VEC4)
    rl.SetShaderValue(renderer.shader, renderer.shadow_biases_loc, &biases, .VEC4)
    rl.SetShaderValue(renderer.shader, renderer.shadow_splits_loc, &splits, .VEC4)
    return {f32(count), 1 if quality != .Hard else 0, f32(size / 2 if cascaded else size), f32(size)}
}

when SHADOWS_AVAILABLE {
    // The ambient occlusion of the model for the view that is current: the linear depth of its opaque and masked parts into the prepass target
    // (the size of the caller's viewport, the clip planes and camera of the picture), then the passes; the visibility is `renderer.ao.result`.
    // The passes and the prepass shader are made at the first call. False when they could not be made.
    @(private)
    drawOcclusion :: proc(renderer: ^Renderer, model: Model, camera: rcam.Camera, view: rl.Camera3D, basis: rcam.Basis) -> bool {
        if renderer.ao_state == 0 {
            renderer.ao_state = -1
            if AoLoad(&renderer.ao) {
                renderer.ao_depth_shader = rl.LoadShaderFromMemory(AO_DEPTH_VERTEX_SOURCE, AO_DEPTH_FRAGMENT_SOURCE)
                if rl.IsShaderValid(renderer.ao_depth_shader) {
                    s: ^rl.Shader = &renderer.ao_depth_shader
                    s.locs[rl.ShaderLocationIndex.MATRIX_MVP] = rl.GetShaderLocation(s^, "mvp")
                    s.locs[rl.ShaderLocationIndex.COLOR_DIFFUSE] = rl.GetShaderLocation(s^, "colDiffuse")
                    s.locs[rl.ShaderLocationIndex.MAP_ALBEDO] = rl.GetShaderLocation(s^, "texture0")
                    renderer.ao_depth_cutoff_loc = rl.GetShaderLocation(s^, "alphaCutoff")
                    renderer.ao_depth_eye_loc = rl.GetShaderLocation(s^, "eyePosition")
                    renderer.ao_depth_view_loc = rl.GetShaderLocation(s^, "viewDirection")
                    renderer.ao_depth_material = rl.LoadMaterialDefault()
                    renderer.ao_depth_material.shader = s^
                    renderer.ao_state = 1
                }
            }
        }
        if renderer.ao_state != 1 || model.radius <= 0 { return false }
        _, viewport := currentTarget()
        if !AoFit(&renderer.ao, int(viewport[2]), int(viewport[3])) { return false }
        settings: rlight.GtaoSettings = rlight.GtaoModelSettings(model.radius)
        settings.quality = renderer.ao_quality
        // Auto times the prepass and the passes at full resolution on a few draws, between two waits for the GPU
        time_it: bool = rlight.GtaoResolve(&renderer.ao_auto, renderer.ao_resolution, &settings, renderer.ao.width, renderer.ao.height)
        start: time.Tick
        if time_it {
            rlgl.DrawRenderBatchActive()
            GpuWait()
            start = time.tick_now()
        }
        eye: [3]f32 = basis.eye
        forward: [3]f32 = basis.forward
        rl.SetShaderValue(renderer.ao_depth_shader, renderer.ao_depth_eye_loc, &eye, .VEC3)
        rl.SetShaderValue(renderer.ao_depth_shader, renderer.ao_depth_view_loc, &forward, .VEC3)
        default_texture: rl.Texture2D = {id = rlgl.GetTextureIdDefault(), width = 1, height = 1, mipmaps = 1, format = .UNCOMPRESSED_R8G8B8A8}
        AoDepthBegin(&renderer.ao)
        rl.BeginMode3D(view)
        rlgl.DisableBackfaceCulling()
        for chunk in model.chunks {
            if chunk.alpha_mode == .Blend { continue }
            cutoff: f32 = chunk.alpha_cutoff if chunk.alpha_mode == .Mask else 0
            rl.SetShaderValue(renderer.ao_depth_shader, renderer.ao_depth_cutoff_loc, &cutoff, .FLOAT)
            renderer.ao_depth_material.maps[rl.MaterialMapIndex.ALBEDO].color = chunk.color
            renderer.ao_depth_material.maps[rl.MaterialMapIndex.ALBEDO].texture = default_texture if chunk.texture == NO_TEXTURE else model.textures[chunk.texture]
            rl.DrawMesh(chunk.mesh, renderer.ao_depth_material, 1)
        }
        rlgl.EnableBackfaceCulling()
        rl.EndMode3D()
        AoDepthEnd(&renderer.ao)
        AoRun(&renderer.ao, settings, camera.fov * 180 / math.PI)
        if time_it {
            GpuWait()
            rlight.GtaoAutoAdd(&renderer.ao_auto, f32(time.duration_milliseconds(time.tick_since(start))))
        }
        return renderer.ao.result != 0
    }
}

// The last `ModelDraw` darkened the sky light by the ambient occlusion, and whether it was made at half resolution (`renderer.ao_resolution` Half,
// or Auto that decided so)
ModelOcclusion :: proc(renderer: ^Renderer) -> (drawn: bool, half: bool) {
    return renderer.ao_drawn, renderer.ao_drawn && renderer.ao.result_half
}

// Draws the model into a render texture of this size and copies it to `pixels` (RGBA 8 bits, top row first, width * height * 4) over `background`: a picture for the
// places that want pixels (a texture of the demo kit, a test).
ModelPixels :: proc(renderer: ^Renderer, model: Model, camera: rcam.Camera, width, height: int, background: [4]u8, pixels: []u8, normal_maps: bool = true, material_maps: bool = true, shadows: rlight.ShadowQuality = .Off, light_direction: [3]f32 = {}, environment_pixels: [][4]f32 = nil, ambient_occlusion: bool = false) {
    assert(len(pixels) >= width * height * 4)
    if !TargetFit(&renderer.target, width, height) { return }
    rl.BeginTextureMode(renderer.target.texture)
    rl.ClearBackground({background.r, background.g, background.b, background.a})
    ModelDraw(renderer, model, camera, normal_maps, material_maps, shadows, light_direction, environment_pixels, ambient_occlusion)
    rl.EndTextureMode()
    TargetRead(&renderer.target, pixels)
}

@(private)
drawChunk :: proc(renderer: ^Renderer, model: Model, chunk: Chunk, default_texture: rl.Texture2D, normal_maps: bool, material_maps: bool) {
    renderer.material.maps[rl.MaterialMapIndex.ALBEDO].color = chunk.color
    renderer.material.maps[rl.MaterialMapIndex.ALBEDO].texture = default_texture if chunk.texture == NO_TEXTURE else model.textures[chunk.texture]
    use_map: f32 = 1 if normal_maps && chunk.normal_map != NO_TEXTURE else 0
    scale: f32 = chunk.normal_scale
    mode: f32 = f32(int(chunk.alpha_mode))
    cutoff: f32 = chunk.alpha_cutoff
    rl.SetShaderValue(renderer.shader, renderer.use_normal_loc, &use_map, .FLOAT)
    rl.SetShaderValue(renderer.shader, renderer.normal_scale_loc, &scale, .FLOAT)
    rl.SetShaderValue(renderer.shader, renderer.alpha_mode_loc, &mode, .FLOAT)
    rl.SetShaderValue(renderer.shader, renderer.alpha_cutoff_loc, &cutoff, .FLOAT)
    renderer.material.maps[rl.MaterialMapIndex.NORMAL].texture = default_texture if use_map == 0 else model.textures[chunk.normal_map]
    // the emissive color and the occlusion map of the part, or nothing of them
    emissive: [3]f32 = chunk.emissive if material_maps else {}
    use_emissive: f32 = 1 if material_maps && chunk.emissive_map != NO_TEXTURE else 0
    use_occlusion: f32 = 1 if material_maps && chunk.occlusion_map != NO_TEXTURE else 0
    strength: f32 = chunk.occlusion_strength
    rl.SetShaderValue(renderer.shader, renderer.emissive_loc, &emissive, .VEC3)
    rl.SetShaderValue(renderer.shader, renderer.use_emissive_loc, &use_emissive, .FLOAT)
    rl.SetShaderValue(renderer.shader, renderer.use_occlusion_loc, &use_occlusion, .FLOAT)
    rl.SetShaderValue(renderer.shader, renderer.occlusion_strength_loc, &strength, .FLOAT)
    renderer.material.maps[rl.MaterialMapIndex.EMISSION].texture = default_texture if use_emissive == 0 else model.textures[chunk.emissive_map]
    renderer.material.maps[rl.MaterialMapIndex.OCCLUSION].texture = default_texture if use_occlusion == 0 else model.textures[chunk.occlusion_map]
    // a part without metal factor or map keeps the plain look (the glTF default of 1 is not applied, zero means "not set" here)
    use_metal: f32 = 1 if material_maps && (chunk.metallic > 0 || chunk.metal_map != NO_TEXTURE) else 0
    use_metal_map: f32 = 1 if material_maps && chunk.metal_map != NO_TEXTURE else 0
    factors: [2]f32 = {chunk.metallic, chunk.roughness}
    rl.SetShaderValue(renderer.shader, renderer.use_metal_loc, &use_metal, .FLOAT)
    rl.SetShaderValue(renderer.shader, renderer.use_metal_map_loc, &use_metal_map, .FLOAT)
    rl.SetShaderValue(renderer.shader, renderer.metal_factors_loc, &factors, .VEC2)
    renderer.material.maps[rl.MaterialMapIndex.METALNESS].texture = default_texture if use_metal_map == 0 else model.textures[chunk.metal_map]
    rl.DrawMesh(chunk.mesh, renderer.material, 1)
}

// The model shaders light the sun with Lambert (0.78 n.l) and scale the sky to the flat ambient, so their sky diffuse stays Lambert too:
// rendering/shaders' Burley factor is for the PBR shading of box3d, whose sun term is Burley
MODEL_IBL_LAMBERT :: "#define R_IBL_LAMBERT\n"
