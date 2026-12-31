package splats_raylib

// Draws splats with raylib the way null3D does (`packages/splats/src/splats.wgsl`): ONE instanced draw of a quad, the sorted splats are the
// instances (centre and the three axes of the factored covariance as the instance matrix, colour in its last row), and the vertex shader
// repeats `SplatProject` (EWA: camera rotation, perspective Jacobian, 0.3 low pass, closed form ellipse) to span the quad along the screen
// ellipse; the pixel shader is the falloff of `ProjectedAlpha`. The CPU only projects for the depth sort (SplatsProject + SplatsSort) and
// culling, then hands over `Splat`s in order. The picture goes into the current target in pixels of the `View` (y down), no raylib camera.
//
// Limits: one blend (alpha over, no depth test), the picture must be drawn into a target of the View's size; instance data is uploaded
// every frame (64 bytes a splat) into one buffer of rendering's instanced drawing (`rr.InstanceBuffer`, made at the first draw for the length of
// the caller's `scratch`, so nothing is made or freed per frame, as raylib's `DrawMeshInstanced` did).

import "core:fmt"
import "core:strings"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"
import splats "../"
import rr "../../rendering/glue_raylib"

VERTEX :: `#version 330
in vec2 vertexPosition;
in mat4 instanceTransform;
uniform vec3 rot0;
uniform vec3 rot1;
uniform vec3 rot2;
uniform vec3 shift;
uniform vec4 lens;   // focal x, focal y (negative: screen y is down), width, height
uniform sampler2D texture0; // the spherical harmonics (DrawerSetSh), 12 RGBA half float texels a splat
uniform vec3 shRow0;        // the frame of the file (ShFrame), rows
uniform vec3 shRow1;
uniform vec3 shRow2;
uniform vec3 shEye;
out vec2 corner;
flat out vec4 colour;
flat out float depthZ;
flat out float depthExtent;
flat out vec2 depthSlope;

float shChannel(float c[48], int o, vec3 d) {
    float x = d.x;
    float y = d.y;
    float z = d.z;
    float xx = x * x;
    float yy = y * y;
    float zz = z * z;
    float xy = x * y;
    float yz = y * z;
    float xz = x * z;
    float v = -0.4886025119029199 * y * c[o] + 0.4886025119029199 * z * c[o + 1] - 0.4886025119029199 * x * c[o + 2];
    v += 1.0925484305920792 * xy * c[o + 3] - 1.0925484305920792 * yz * c[o + 4] + 0.31539156525252005 * (2.0 * zz - xx - yy) * c[o + 5] - 1.0925484305920792 * xz * c[o + 6] + 0.5462742152960396 * (xx - yy) * c[o + 7];
    v += -0.5900435899266435 * y * (3.0 * xx - yy) * c[o + 8] + 2.890611442640554 * xy * z * c[o + 9] - 0.4570457994644658 * y * (4.0 * zz - xx - yy) * c[o + 10];
    v += 0.3731763325901154 * z * (2.0 * zz - 3.0 * xx - 3.0 * yy) * c[o + 11] - 0.4570457994644658 * x * (4.0 * zz - xx - yy) * c[o + 12] + 1.445305721320277 * z * (xx - yy) * c[o + 13] - 0.5900435899266435 * x * (xx - 3.0 * yy) * c[o + 14];
    return v;
}

vec3 shOffset(vec3 d, int id) {
    ivec2 at = ivec2((id & 255) * 12, id >> 8);
    float c[48];
    for (int k = 0; k < 12; k++) {
        vec4 texel = texelFetch(texture0, at + ivec2(k, 0), 0);
        c[4 * k] = texel.x;
        c[4 * k + 1] = texel.y;
        c[4 * k + 2] = texel.z;
        c[4 * k + 3] = texel.w;
    }
    return vec3(shChannel(c, 0, d), shChannel(c, 15, d), shChannel(c, 30, d));
}

void main() {
    vec3 axis0 = instanceTransform[0].xyz;
    vec3 axis1 = instanceTransform[1].xyz;
    vec3 axis2 = instanceTransform[2].xyz;
    vec3 centre = instanceTransform[3].xyz;
    // the last column: red, green and blue as one number (r * 65536 + g * 256 + b, exact in a float), alpha, the splat id (negative: no harmonics)
    float bundle = instanceTransform[0].w;
    float red = floor(bundle / 65536.0);
    float green = floor((bundle - red * 65536.0) / 256.0);
    float blue = bundle - red * 65536.0 - green * 256.0;
    colour = vec4(red, green, blue, 255.0 * instanceTransform[1].w) / 255.0;
    float id = instanceTransform[2].w;
    if (id >= 0.0) {
        vec3 direction = centre - shEye;
        vec3 toFile = vec3(dot(shRow0, direction), dot(shRow1, direction), dot(shRow2, direction));
        colour.rgb = clamp(colour.rgb + shOffset(normalize(toFile), int(id + 0.5)), 0.0, 1.0);
    }
    corner = vertexPosition.xy;
    vec3 t = vec3(dot(rot0, centre), dot(rot1, centre), dot(rot2, centre)) + shift;
    depthZ = t.z;
    if (t.z < 1e-4) {
        gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
        return;
    }
    vec2 focal = lens.xy;
    vec2 size = lens.zw;
    vec2 limit = 1.3 * size * 0.5 / abs(focal);
    float x = clamp(t.x / t.z, -limit.x, limit.x) * t.z;
    float y = clamp(t.y / t.z, -limit.y, limit.y) * t.z;
    float iz = 1.0 / t.z;
    vec3 row0 = vec3(focal.x * iz, 0.0, -focal.x * x * iz * iz);
    vec3 row1 = vec3(0.0, focal.y * iz, -focal.y * y * iz * iz);
    vec3 m0 = vec3(dot(rot0, axis0), dot(rot1, axis0), dot(rot2, axis0));
    vec3 m1 = vec3(dot(rot0, axis1), dot(rot1, axis1), dot(rot2, axis1));
    vec3 m2 = vec3(dot(rot0, axis2), dot(rot1, axis2), dot(rot2, axis2));
    vec3 u = vec3(dot(row0, m0), dot(row0, m1), dot(row0, m2));
    vec3 v = vec3(dot(row1, m0), dot(row1, m1), dot(row1, m2));
    float a = dot(u, u) + 0.3;
    float b = dot(u, v);
    float c = dot(v, v) + 0.3;
    float mid = 0.5 * (a + c);
    float radius = sqrt(0.25 * (a - c) * (a - c) + b * b);
    float l1 = mid + radius;
    float l2 = max(mid - radius, 1e-6);
    vec2 dir = abs(b) > 1e-12 ? normalize(vec2(b, l1 - a)) : (a >= c ? vec2(1.0, 0.0) : vec2(0.0, 1.0));
    vec2 major = dir * 2.0 * sqrt(l1);
    vec2 minor = vec2(-dir.y, dir.x) * 2.0 * sqrt(l2);
    // the depth given the pixel (project.odin): its mean moves along the quad by the slope, its spread is what the screen position leaves of the thickness
    vec3 zAxes = vec3(dot(rot2, axis0), dot(rot2, axis1), dot(rot2, axis2));
    vec2 sz = vec2(dot(zAxes, u), dot(zAxes, v));
    float det = max(a * c - b * b, 1e-12);
    vec2 slope = vec2(c * sz.x - b * sz.y, a * sz.y - b * sz.x) / det;
    depthExtent = 2.0 * sqrt(max(dot(zAxes, zAxes) - dot(sz, slope), 0.0));
    depthSlope = vec2(dot(slope, major), dot(slope, minor));
    vec2 px = size * 0.5 + focal * t.xy * iz + corner.x * major + corner.y * minor;
    gl_Position = vec4(px.x / size.x * 2.0 - 1.0, 1.0 - px.y / size.y * 2.0, 0.0, 1.0);
}
`

// The falloff of ProjectedAlpha: 1 at the centre, exactly 0 at the quad's edge (EXTENT_SIGMAS 2: exp(-2 r2), edge exp(-2)).
FRAGMENT :: `#version 330
in vec2 corner;
flat in vec4 colour;
flat in float depthZ;
flat in float depthExtent;
flat in vec2 depthSlope;
uniform vec4 lens;          // as in the vertex shader: the width and height of the picture are z and w
uniform vec4 sceneInfo;     // x = the softness of the fade at the objects (0 = no objects), see objects.odin; y = 1: the depth is rendering's (HookScene); z = 1: write linear light; w = 1: premultiplied (the half pass)
uniform sampler2D sceneDepth; // the distance of the objects along the view direction, one float a pixel, row 0 on top (rendering's: rows as the target's)
out vec4 finalColor;
const float EDGE = 0.1353352832366127;
vec3 srgbDecode(vec3 c) {
    return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c));
}
void main() {
    float r2 = dot(corner, corner);
    if (r2 >= 1.0) discard;
    float alpha = colour.a * (exp(-2.0 * r2) - EDGE) / (1.0 - EDGE);
    bool drawn = sceneInfo.y > 0.5;
    if (sceneInfo.x > 0.0 || drawn) {
        // the render target is upside down: row 0 of the buffer is the top of the picture, the last row of the target; a depth drawn by the
        // graphics card into a target of its own has its rows as this one
        ivec2 size = textureSize(sceneDepth, 0);
        int px = int(gl_FragCoord.x);
        int py = drawn ? int(gl_FragCoord.y) : int(lens.w) - 1 - int(gl_FragCoord.y);
        ivec2 at = ivec2(min(px * size.x / int(lens.z), size.x - 1), min(py * size.y / int(lens.w), size.y - 1));
        // the chord of the ellipsoid along this pixel's ray: its half length falls to 0 at the quad's edge
        float reach = depthExtent * sqrt(1.0 - r2);
        float middle = depthZ + dot(depthSlope, corner);
        float objects = texelFetch(sceneDepth, at, 0).r;
        // nothing drawn there: rendering's raylib depth says far (1e9), a cleared one 0
        objects = objects > 0.0 ? objects : 1e9;
        // the softness may be 0 with rendering's depth: the splats are not depth tested, so the fade is the cut at the objects
        float fade = clamp((objects - (middle - reach)) / max(sceneInfo.x + 2.0 * reach, 1e-6), 0.0, 1.0);
        alpha *= fade * fade * (3.0 - 2.0 * fade);
    }
    if (alpha < 1.0 / 255.0) discard;
    vec3 rgb = sceneInfo.z > 0.5 ? srgbDecode(colour.rgb) : colour.rgb;
    finalColor = vec4(sceneInfo.w > 0.5 ? rgb * alpha : rgb, alpha);
}
`

// The splats in a shadow cascade of rendering's scene drawer (`DrawerCast`): the same quads, placed by the cascade's rows (an orthographic
// view, so the covariance projects with no perspective term), depth only; a pixel of the quad casts where the splat is at least `castCut` opaque.
// INSTANCE_AT is replaced by the location of the instance matrix, the main shader's, so that both read the one buffer.
CAST_VERTEX :: `#version 330
layout(location = 0) in vec2 vertexPosition;
layout(location = INSTANCE_AT) in mat4 instanceTransform;
uniform vec4 light0;   // the cascade's rows: clip x, clip y and (before 2 z - 1) depth, as the shapes' casters take them
uniform vec4 light1;
uniform vec4 light2;
uniform mat4 lightClip;     // a local light's view: the world to clip matrix of its perspective camera (lightPersp = 1)
uniform float lightPersp;
out vec2 corner;
flat out float opacity;
void main() {
    vec3 axis0 = instanceTransform[0].xyz;
    vec3 axis1 = instanceTransform[1].xyz;
    vec3 axis2 = instanceTransform[2].xyz;
    vec4 centre = vec4(instanceTransform[3].xyz, 1.0);
    opacity = instanceTransform[1].w;
    corner = vertexPosition.xy;
    vec4 lx = light0;
    vec4 ly = light1;
    vec4 lw = vec4(0.0);
    float cw = 1.0;
    vec2 ndc = vec2(0.0);
    if (lightPersp > 0.5) {
        // perspective: the axes project through the derivative of x / w at the centre
        lx = vec4(lightClip[0][0], lightClip[1][0], lightClip[2][0], lightClip[3][0]);
        ly = vec4(lightClip[0][1], lightClip[1][1], lightClip[2][1], lightClip[3][1]);
        lw = vec4(lightClip[0][3], lightClip[1][3], lightClip[2][3], lightClip[3][3]);
        cw = max(dot(lw, centre), 1e-4);
        ndc = vec2(dot(lx, centre), dot(ly, centre)) / cw;
    }
    vec3 wa = vec3(dot(lw.xyz, axis0), dot(lw.xyz, axis1), dot(lw.xyz, axis2));
    vec3 u = (vec3(dot(lx.xyz, axis0), dot(lx.xyz, axis1), dot(lx.xyz, axis2)) - ndc.x * wa) / cw;
    vec3 v = (vec3(dot(ly.xyz, axis0), dot(ly.xyz, axis1), dot(ly.xyz, axis2)) - ndc.y * wa) / cw;
    // the least size keeps a thin splat from vanishing between the map's texels
    float a = dot(u, u) + 1e-6;
    float b = dot(u, v);
    float c = dot(v, v) + 1e-6;
    float mid = 0.5 * (a + c);
    float radius = sqrt(0.25 * (a - c) * (a - c) + b * b);
    float l1 = mid + radius;
    float l2 = max(mid - radius, 1e-9);
    vec2 dir = abs(b) > 1e-12 ? normalize(vec2(b, l1 - a)) : (a >= c ? vec2(1.0, 0.0) : vec2(0.0, 1.0));
    vec2 major = dir * 2.0 * sqrt(l1);
    vec2 minor = vec2(-dir.y, dir.x) * 2.0 * sqrt(l2);
    if (lightPersp > 0.5) {
        vec2 pxy = ndc + corner.x * major + corner.y * minor;
        gl_Position = vec4(pxy, dot(vec4(lightClip[0][2], lightClip[1][2], lightClip[2][2], lightClip[3][2]), centre) / cw, 1.0);
        return;
    }
    vec2 xy = vec2(dot(light0, centre), dot(light1, centre)) + corner.x * major + corner.y * minor;
    gl_Position = vec4(xy, 2.0 * dot(light2, centre) - 1.0, 1.0);
}
`

CAST_FRAGMENT :: `#version 330
in vec2 corner;
flat in float opacity;
uniform float castCut;
out vec4 finalColor;
const float EDGE = 0.1353352832366127;
void main() {
    float r2 = dot(corner, corner);
    if (r2 >= 1.0) discard;
    if (opacity * (exp(-2.0 * r2) - EDGE) / (1.0 - EDGE) < castCut) discard;
    finalColor = vec4(0.0);
}
`

Drawer :: struct {
    cast_shader: rl.Shader,
    cast_light:  [3]i32,
    cast_cut:    i32,
    cast_clip:   i32,
    cast_persp:  i32,
    shader:   rl.Shader,
    material: rl.Material,
    quad:     rr.InstanceShape,    // the corners -1..1, the instance matrix as four rows at the location of `instanceTransform`
    instances: rr.InstanceBuffer,
    instance_at: u32,              // that location
    texture0: i32,                 // sampler uniforms: the harmonics (unit 0), the depth of the objects (unit 1)
    scene_sampler: i32,
    rot:      [3]i32,
    sh_rows:  [3]i32,
    sh_eye:   i32,
    sh_texture: rl.Texture2D,
    shift:    i32,
    lens:     i32,
    scene_info: i32,          // uniform: the softness of the fade at the objects
    scene_texture: rl.Texture2D, // the depth of the objects (DrawerSetScene), a float a pixel
    pool:     ^splats.ParallelPool, // the threads of the instance fill, nil = on the caller
}

// Call after the window is open. False when the GPU refuses the shader.
DrawerInit :: proc(d: ^Drawer) -> bool {
    d^ = {}
    d.shader = rl.LoadShaderFromMemory(VERTEX, FRAGMENT)
    if d.shader.id == 0 {
        return false
    }
    d.shader.locs[rl.ShaderLocationIndex.MATRIX_MVP] = rl.GetShaderLocation(d.shader, "mvp")
    d.shader.locs[rl.ShaderLocationIndex.MATRIX_MODEL] = rl.GetShaderLocationAttrib(d.shader, "instanceTransform")
    d.rot = {rl.GetShaderLocation(d.shader, "rot0"), rl.GetShaderLocation(d.shader, "rot1"), rl.GetShaderLocation(d.shader, "rot2")}
    d.shift = rl.GetShaderLocation(d.shader, "shift")
    d.lens = rl.GetShaderLocation(d.shader, "lens")
    d.scene_info = rl.GetShaderLocation(d.shader, "sceneInfo")
    // the depth of the objects is the second map of the material (raylib binds every map that has a texture and tells the sampler its unit)
    d.shader.locs[rl.ShaderLocationIndex.MAP_METALNESS] = rl.GetShaderLocation(d.shader, "sceneDepth")
    d.sh_rows = {rl.GetShaderLocation(d.shader, "shRow0"), rl.GetShaderLocation(d.shader, "shRow1"), rl.GetShaderLocation(d.shader, "shRow2")}
    d.sh_eye = rl.GetShaderLocation(d.shader, "shEye")
    d.material = rl.LoadMaterialDefault()
    d.material.shader = d.shader
    d.instance_at = u32(rl.GetShaderLocationAttrib(d.shader, "instanceTransform"))
    d.texture0 = rl.GetShaderLocation(d.shader, "texture0")
    d.scene_sampler = rl.GetShaderLocation(d.shader, "sceneDepth")
    d.pool = splats.ParallelStart()
    cast_text, _ := strings.replace_all(CAST_VERTEX, "INSTANCE_AT", fmt.tprintf("%d", d.instance_at), context.temp_allocator)
    cast_source, _ := strings.clone_to_cstring(cast_text, context.temp_allocator)
    d.cast_shader = rl.LoadShaderFromMemory(cast_source, CAST_FRAGMENT)
    if d.cast_shader.id == 0 || d.cast_shader.id == rlgl.GetShaderIdDefault() {
        // the splats still draw; only their shadow is missing
        d.cast_shader = {}
    } else {
        d.cast_light = {rl.GetShaderLocation(d.cast_shader, "light0"), rl.GetShaderLocation(d.cast_shader, "light1"), rl.GetShaderLocation(d.cast_shader, "light2")}
        d.cast_cut = rl.GetShaderLocation(d.cast_shader, "castCut")
        d.cast_clip = rl.GetShaderLocation(d.cast_shader, "lightClip")
        d.cast_persp = rl.GetShaderLocation(d.cast_shader, "lightPersp")
    }
    return true
}

DrawerUnload :: proc(d: ^Drawer) {
    DrawerClearSh(d)
    DrawerClearScene(d)
    splats.ParallelStop(d.pool)
    rr.InstanceShapeUnload(&d.quad)
    rr.InstanceBufferUnload(&d.instances)
    if d.cast_shader.id != 0 { rl.UnloadShader(d.cast_shader) }
    if d.shader.id != 0 {
        // not UnloadMaterial: it would unload the shader a second time
        rl.MemFree(d.material.maps)
        rl.UnloadShader(d.shader)
    }
    d^ = {}
}

// The instance of a splat as the shader reads it, four vec4 one after the other (column j of `instanceTransform`): the three axes (grown by `grow`)
// with the packed colour, the opacity and the id in w, then the centre. raylib's DrawMeshInstanced turned its matrices (rows in memory) into
// these columns on the way; the shared buffer takes the bytes as they are.
// Makes the harmonics texture for `splat_count` splats, empty (96 bytes a splat on the GPU, half floats; a streamed pool fills it block by block
// with DrawerUpdateSh). False when the texture could not be made.
DrawerAllocSh :: proc(d: ^Drawer, splat_count: int) -> bool {
    DrawerClearSh(d)
    if splat_count <= 0 {
        return false
    }
    height: int = splats.ShTextureHeight(splat_count)
    id: u32 = rlgl.LoadTexture(nil, i32(splats.SH_TEXTURE_WIDTH), i32(height), i32(rl.PixelFormat.UNCOMPRESSED_R16G16B16A16), 1)
    if id == 0 {
        return false
    }
    texture: rl.Texture2D = {id = id, width = i32(splats.SH_TEXTURE_WIDTH), height = i32(height), mipmaps = 1, format = .UNCOMPRESSED_R16G16B16A16}
    rl.SetTextureFilter(texture, .POINT)
    d.sh_texture = texture
    d.material.maps[rl.MaterialMapIndex.ALBEDO].texture = texture
    return true
}

// Copies the harmonics of splats `first` .. `first + count` (`sh` holds them from splat 0 on, `splats.ShPerSplat(degree)` half floats each) into
// the texture. A block of the stream is STREAM_BLOCK = 16 rows of the texture, so a block is whole rows.
DrawerUpdateSh :: proc(d: ^Drawer, sh: []f16, degree: int, first, count: int) {
    packed: [splats.SH_ROW_SPLATS * splats.SH_TEXELS * 4]f16
    done: int = 0
    for done < count {
        at: int = first + done
        row: int = at / splats.SH_ROW_SPLATS
        in_row: int = min(splats.SH_ROW_SPLATS - at % splats.SH_ROW_SPLATS, count - done)
        splats.ShPackRow(sh, degree, at, in_row, packed[:])
        rl.UpdateTextureRec(d.sh_texture, {f32(at % splats.SH_ROW_SPLATS * splats.SH_TEXELS), f32(row), f32(in_row * splats.SH_TEXELS), 1}, raw_data(packed[:]))
        done += in_row
    }
}

// Uploads the spherical harmonics of a cloud (file order, `splats.ShPerSplat(degree)` half floats a splat) as a half float texture the shader
// reads by `Splat.id`. False when the texture could not be made. `DrawerDraw` shades with it when given an `ShView`.
DrawerSetSh :: proc(d: ^Drawer, sh: []f16, degree: int, splat_count: int) -> bool {
    if degree <= 0 || !DrawerAllocSh(d, splat_count) {
        return false
    }
    for first := 0; first < splat_count; first += splats.SH_ROW_SPLATS {
        DrawerUpdateSh(d, sh, degree, first, min(splats.SH_ROW_SPLATS, splat_count - first))
    }
    return true
}

// The depth of the opaque objects for the fade (objects.odin: `SceneDepth`), `width` x `height` floats, row 0 on top. Made again when the size
// changes, updated in place otherwise. False when the texture could not be made. `DrawerDraw` fades with it when it is given a softness.
DrawerSetScene :: proc(d: ^Drawer, depth: []f32, width, height: int) -> bool {
    assert(len(depth) >= width * height)
    if d.scene_texture.id != 0 && (int(d.scene_texture.width) != width || int(d.scene_texture.height) != height) {
        DrawerClearScene(d)
    }
    if d.scene_texture.id == 0 {
        image: rl.Image = {data = raw_data(depth), width = i32(width), height = i32(height), mipmaps = 1, format = .UNCOMPRESSED_R32}
        d.scene_texture = rl.LoadTextureFromImage(image)
        if d.scene_texture.id == 0 {
            return false
        }
        rl.SetTextureFilter(d.scene_texture, .POINT)
        return true
    }
    rl.UpdateTexture(d.scene_texture, raw_data(depth))
    return true
}

DrawerClearScene :: proc(d: ^Drawer) {
    if d.scene_texture.id != 0 {
        rl.UnloadTexture(d.scene_texture)
    }
    d.scene_texture = {}
    if d.material.maps != nil {
        d.material.maps[rl.MaterialMapIndex.METALNESS].texture = {}
    }
}

DrawerClearSh :: proc(d: ^Drawer) {
    if d.sh_texture.id != 0 {
        rl.UnloadTexture(d.sh_texture)
        if d.material.maps != nil {
            d.material.maps[rl.MaterialMapIndex.ALBEDO].texture = {id = rlgl.GetTextureIdDefault(), width = 1, height = 1, mipmaps = 1, format = .UNCOMPRESSED_R8G8B8A8}
        }
    }
    d.sh_texture = {}
}

@(private)
instanceOf :: proc(s: splats.Splat, color: [4]u8, grow: f32, shaded: bool, id: u32) -> rl.Matrix {
    m: [16]f32 = {
        s.axes[0].x * grow, s.axes[0].y * grow, s.axes[0].z * grow, f32(u32(color.r) << 16 | u32(color.g) << 8 | u32(color.b)),
        s.axes[1].x * grow, s.axes[1].y * grow, s.axes[1].z * grow, f32(color.a) / 255,
        s.axes[2].x * grow, s.axes[2].y * grow, s.axes[2].z * grow, f32(id) if shaded else -1,
        s.position.x, s.position.y, s.position.z, 0,
    }
    return transmute(rl.Matrix)m
}

// Draws `order` (indices into `projected`, back to front, from SplatsSort) with the splats they point at (`projected[i].source`) into the
// current render target, which is `view.size` pixels. `scratch` takes one matrix a splat.
// The objects of rendering's scene drawer for a draw in its hook (`rr.SceneInputs.hook`, TRANSPARENT stage, with `depth` asked for): the
// splats fade against its linear view depth (R32F, the distance along the view, as `SceneDepth`) instead of the depth of DrawerSetScene,
// and write linear light into its float target. The `View` of the draw has to be the scene's camera at the target's size.
HookScene :: struct {
    depth:  u32,   // the texture id; 0: no fade (the frame made no depth)
    linear: bool,  // the target is linear light: the colours (display colours) are decoded
    half:   bool,  // the draw goes into the half pass's target (`HookSceneHalf`): premultiplied, the alpha is the coverage; the `View` is `splats.ViewHalf`
}

HookSceneOf :: proc(view: rr.SceneHookView) -> HookScene {
    return {depth = view.depth, linear = view.linear}
}

// The draw between `rr.HookHalfBegin` and `HookHalfEnd`: the fade reads the half depth, the half target takes the splats premultiplied with their coverage
HookSceneHalf :: proc(h: ^rr.HookHalf, view: rr.SceneHookView) -> HookScene {
    return {depth = h.depth.texture, linear = view.linear, half = true}
}

// The instance buffer is made at the first draw for the length of `scratch`, and again only when a longer one comes
@(private)
instanceBufferEnsure :: proc(d: ^Drawer, length: int) -> bool {
    if d.instances.capacity >= length { return true }
    rr.InstanceShapeUnload(&d.quad)
    rr.InstanceBufferUnload(&d.instances)
    corners: [8]f32 = {-1, -1, 1, -1, 1, 1, -1, 1}
    indices: [6]u16 = {0, 1, 2, 0, 2, 3}
    if !rr.InstanceBufferLoad(&d.instances, length, size_of(rl.Matrix), 4) || !rr.InstanceShapeLoad(&d.quad, &d.instances, corners[:], 2, indices[:], d.instance_at) {
        rr.InstanceShapeUnload(&d.quad)
        rr.InstanceBufferUnload(&d.instances)
        return false
    }
    return true
}

// Makes the instance buffer when it is missing or short, fills `scratch` with the instances of `order` and uploads them. False when the buffer
// could not be made. `shaded`: the harmonics are used.
@(private)
instancesPrepare :: proc(d: ^Drawer, all: []splats.Splat, projected: []splats.Projected, order: []u32, scratch: []rl.Matrix, sh: ^splats.ShView) -> (shaded: bool, ok: bool) {
    assert(len(scratch) >= len(order))
    if !instanceBufferEnsure(d, len(scratch)) { return false, false }
    shaded = sh != nil && d.sh_texture.id != 0
    // the gather from the cloud in sorted order is the biggest CPU cost of a frame at 200 000 splats: every record is independent
    FillJob :: struct {
        all: []splats.Splat,
        projected: []splats.Projected,
        order: []u32,
        scratch: []rl.Matrix,
        shaded, by_source: bool,
    }
    job: FillJob = {all, projected, order, scratch, shaded, sh != nil && sh.by_source}
    splats.ParallelRange(d.pool, len(order), proc(first, last: int, user: rawptr) {
        job: ^FillJob = (^FillJob)(user)
        for k in first ..< last {
            p: splats.Projected = job.projected[job.order[k]]
            job.scratch[k] = instanceOf(job.all[p.source], p.color, p.grow, job.shaded, p.source if job.by_source else job.all[p.source].id)
        }
    }, &job)
    rr.InstanceBufferUpdate(&d.instances, raw_data(scratch), 0, len(order))
    return shaded, true
}

// Draws `casters` into the shadow cascade of `view` (the `.SHADOW` stage (or a local light's view in the `.LIGHT_SHADOW` stage: its perspective matrix) of rendering's scene drawer, `rr.SceneInputs.hook`): depth only, each splat
// where it is at least `cutoff` opaque (0.5 casts the solid core of a cloud), placed by the cascade's own rows. The caller chooses the set: the whole
// cloud casts onto what the camera sees even from behind it or out of its view (the sort and projection of the colour pass cull those). `refill`
// makes the instances: the first cascade of a frame does, the others take the buffer as it is (nothing draws splats between them). `scratch` takes
// one matrix a splat.
DrawerCast :: proc(d: ^Drawer, casters: []splats.Splat, scratch: []rl.Matrix, view: rr.SceneHookView, cutoff: f32, refill: bool) {
    if len(casters) == 0 || d.cast_shader.id == 0 || (view.stage != .SHADOW && view.stage != .LIGHT_SHADOW) { return }
    assert(len(scratch) >= len(casters))
    if refill || d.instances.capacity == 0 {
        if !instanceBufferEnsure(d, len(scratch)) { return }
        CastJob :: struct {
            casters: []splats.Splat,
            scratch: []rl.Matrix,
        }
        job: CastJob = {casters, scratch}
        splats.ParallelRange(d.pool, len(casters), proc(first, last: int, user: rawptr) {
            job: ^CastJob = (^CastJob)(user)
            for k in first ..< last { job.scratch[k] = instanceOf(job.casters[k], job.casters[k].color, 1, false, 0) }
        }, &job)
        rr.InstanceBufferUpdate(&d.instances, raw_data(scratch), 0, len(casters))
    }
    rows: [3][4]f32 = {view.light[0], view.light[1], view.light[2]}
    for i in 0 ..< 3 {
        rl.SetShaderValue(d.cast_shader, d.cast_light[i], &rows[i], .VEC4)
    }
    cut: f32 = cutoff
    rl.SetShaderValue(d.cast_shader, d.cast_cut, &cut, .FLOAT)
    persp: f32 = 1 if view.stage == .LIGHT_SHADOW else 0
    rl.SetShaderValue(d.cast_shader, d.cast_persp, &persp, .FLOAT)
    if view.stage == .LIGHT_SHADOW { rl.SetShaderValueMatrix(d.cast_shader, d.cast_clip, rl.Matrix(view.light_clip)) }
    rlgl.EnableDepthTest()
    rlgl.EnableDepthMask()
    rlgl.EnableShader(d.cast_shader.id)
    rr.InstanceShapeDraw(&d.quad, 0, len(casters))
    rlgl.DisableShader()
}

DrawerDraw :: proc(d: ^Drawer, all: []splats.Splat, projected: []splats.Projected, order: []u32, view: splats.View, scratch: []rl.Matrix, sh: ^splats.ShView = nil, softness: f32 = 0, hook: HookScene = {}) {
    if len(order) == 0 {
        return
    }
    shaded, prepared := instancesPrepare(d, all, projected, order, scratch, sh)
    if !prepared { return }
    r: matrix[3, 3]f32 = view.rotation
    rows: [3][3]f32 = {{r[0, 0], r[0, 1], r[0, 2]}, {r[1, 0], r[1, 1], r[1, 2]}, {r[2, 0], r[2, 1], r[2, 2]}}
    shift: [3]f32 = -(view.rotation * view.eye)
    lens: [4]f32 = {view.focal.x, view.focal.y, view.size.x, view.size.y}
    for i in 0 ..< 3 {
        rl.SetShaderValue(d.shader, d.rot[i], &rows[i], .VEC3)
    }
    rl.SetShaderValue(d.shader, d.shift, &shift, .VEC3)
    rl.SetShaderValue(d.shader, d.lens, &lens, .VEC4)
    // the fade at the objects: on only with a depth texture and a softness (DrawerSetScene), or with rendering's depth (any softness)
    drawn_depth: bool = hook.depth != 0
    scene_on: bool = drawn_depth || (softness > 0 && d.scene_texture.id != 0)
    scene_id: u32 = hook.depth if drawn_depth else d.scene_texture.id
    scene_info: [4]f32 = {softness if scene_on else 0, 1 if drawn_depth else 0, 1 if hook.linear else 0, 1 if hook.half else 0}
    rl.SetShaderValue(d.shader, d.scene_info, &scene_info, .VEC4)
    if shaded {
        frame: splats.ShFrame = sh.frame
        eye: [3]f32 = sh.eye
        for i in 0 ..< 3 {
            row: [3]f32 = {frame[i, 0], frame[i, 1], frame[i, 2]}
            rl.SetShaderValue(d.shader, d.sh_rows[i], &row, .VEC3)
        }
        rl.SetShaderValue(d.shader, d.sh_eye, &eye, .VEC3)
    }
    rlgl.DisableBackfaceCulling()
    rlgl.DisableDepthTest()
    // alpha over for the colour, the alpha of the target stays as it was (opaque): the target can be shown as it is, without a read of its pixels
    if hook.half {
        rlgl.SetBlendFactorsSeparate(1, 0x0303, 1, 0x0303, 0x8006, 0x8006) // ONE, ONE_MINUS_SRC_ALPHA both: premultiplied, the alpha accumulates the coverage
    } else {
        rlgl.SetBlendFactorsSeparate(0x0302, 0x0303, 0, 1, 0x8006, 0x8006) // SRC_ALPHA, ONE_MINUS_SRC_ALPHA, ZERO, ONE, FUNC_ADD
    }
    rl.BeginBlendMode(.CUSTOM_SEPARATE)
    rlgl.EnableShader(d.shader.id)
    // the units by hand, as DrawMeshInstanced bound the material's maps: the harmonics (or white) at 0, the depth of the objects at 1
    units: [2]i32 = {0, 1}
    rlgl.SetUniform(d.texture0, &units[0], i32(rl.ShaderUniformDataType.INT), 1)
    rlgl.SetUniform(d.scene_sampler, &units[1], i32(rl.ShaderUniformDataType.INT), 1)
    if scene_on {
        rlgl.ActiveTextureSlot(1)
        rlgl.EnableTexture(scene_id)
    }
    rlgl.ActiveTextureSlot(0)
    rlgl.EnableTexture(d.material.maps[rl.MaterialMapIndex.ALBEDO].texture.id)
    rr.InstanceShapeDraw(&d.quad, 0, len(order))
    rlgl.DisableTexture()
    if scene_on {
        rlgl.ActiveTextureSlot(1)
        rlgl.DisableTexture()
        rlgl.ActiveTextureSlot(0)
    }
    rlgl.DisableShader()
    rl.EndBlendMode()
    rlgl.EnableDepthTest()
    rlgl.EnableBackfaceCulling()
}
