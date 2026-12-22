package impostor_raylib

// Draws the cards of `impostor` with raylib and a shader of our own, from the quads of `impostor.CardsBucket`. Two modes, chosen by `CardsInit`:
// - with only the color atlas: one `DrawMeshInstanced` per view of the atlas, each with a quad whose uv is that view's cell; a card reads ONE view (the nearest), unlit, cut out at 0.5.
// - with the surface atlas too: ONE instanced draw for all cards. The shader finds the three views of a card itself (the viewer in the plant's frame, the fold, the barycentric weights:
//   the same math as `BlendAt`, in the vertex stage; the turn of the plant rides in the unused fourth row of the instance matrix), blends their colors in linear light, takes the
//   coverage of one view by interleaved gradient noise (`AlphaPick`), and lights the blended normal of the surface atlas (turned by the plant's turn) with one sun and an ambient.
// `Trees` draws the near plants as their real mesh (one instanced draw a material, vertex colors or the material's texture with its alpha cut out, the same sun and ambient as the cards) with the mesh side of the dither, so a card takes over without a
// jump. A quad with a hand over distance (`CardsBucket`'s `hand_over`) fades in by a dither as the mesh of its plant fades out. Call `CardsDraw` inside `BeginMode3D`. Limits: the fade is
// in the blend mode only, one sun, no shadows.

import "core:math"
import rl "vendor:raylib"
import "vendor:raylib/rlgl"
import geo "../../geometry3d"
import im ".."

MAX_VIEWS :: 64

SINGLE_VERTEX :: `#version 330
in vec3 vertexPosition;
in vec2 vertexTexCoord;
in mat4 instanceTransform;
uniform mat4 mvp;
out vec2 uv;
void main() {
    uv = vertexTexCoord;
    gl_Position = mvp * instanceTransform * vec4(vertexPosition, 1.0);
}
`

SINGLE_FRAGMENT :: `#version 330
in vec2 uv;
uniform sampler2D texture0;
out vec4 finalColor;
void main() {
    vec4 c = texture(texture0, uv);
    if (c.a < 0.5) { discard; }
    finalColor = vec4(c.rgb, 1.0);
}
`

BLEND_VERTEX :: `#version 330
in vec3 vertexPosition;
in vec2 vertexTexCoord;
in mat4 instanceTransform;
uniform mat4 mvp;
uniform vec3 eye;
uniform vec2 grid;
out vec2 uv;
flat out vec2 cellA;
flat out vec2 cellB;
flat out vec2 cellC;
flat out vec3 weights;
flat out vec4 top;
flat out float turn;
flat out float visibility;
flat out int phase;

vec2 viewPlace(vec3 d) {
    float s = abs(d.x) + max(d.y, 0.0) + abs(d.z);
    if (s < 1e-9) { return vec2(0.0); }
    vec2 p = vec2(d.x, d.z) / s;
    return vec2(p.x + p.y, p.x - p.y);
}

void main() {
    vec3 right = instanceTransform[0].xyz;
    vec3 up = instanceTransform[1].xyz;
    vec3 normal = instanceTransform[2].xyz;
    vec3 centre = instanceTransform[3].xyz;
    turn = instanceTransform[0].w;
    float limit = instanceTransform[1].w;
    phase = int(instanceTransform[2].w);
    uv = vertexTexCoord;
    gl_Position = mvp * vec4(right * vertexPosition.x + up * vertexPosition.y + normal * vertexPosition.z + centre, 1.0);
    // the hand over: the mesh is whole to limit / 1.08 and gone at limit, the card starts where the mesh's nearest edge could be seen without it and is whole 8 percent later
    visibility = 1.0;
    if (limit > 0.0) {
        float reach = length(vec2(length(right), length(up)));
        float mesh_start = limit / 1.08;
        float card_start = max(0.0, (mesh_start - reach) / 1.08);
        float card_end = card_start * 1.08;
        float dist = length(eye - centre);
        visibility = card_end <= card_start ? (dist >= card_start ? 1.0 : 0.0) : clamp((dist - card_start) / (card_end - card_start), 0.0, 1.0);
    }
    vec3 d = normalize(eye - centre);
    float c = cos(turn);
    float s = sin(turn);
    vec3 local = vec3(c * d.x - s * d.z, d.y, s * d.x + c * d.z);
    vec2 at = (viewPlace(local) * 0.5 + 0.5) * (grid - 1.0);
    vec2 base = floor(at);
    vec2 f = at - base;
    vec2 a; vec2 b; vec2 k; vec3 w;
    if (f.x + f.y <= 1.0) {
        a = base; b = base + vec2(1.0, 0.0); k = base + vec2(0.0, 1.0);
        w = vec3(1.0 - f.x - f.y, f.x, f.y);
    } else {
        a = base + vec2(1.0, 0.0); b = base + vec2(0.0, 1.0); k = base + vec2(1.0, 1.0);
        w = vec3(1.0 - f.y, 1.0 - f.x, f.x + f.y - 1.0);
    }
    cellA = clamp(a, vec2(0.0), grid - 1.0);
    cellB = clamp(b, vec2(0.0), grid - 1.0);
    cellC = clamp(k, vec2(0.0), grid - 1.0);
    weights = w;
    // the view from straight above has no upright: the card's uv turns about the picture's middle before that view reads it (TopTurn)
    vec3 rn = normalize(right);
    vec3 un = normalize(up);
    vec3 rl = vec3(c * rn.x - s * rn.z, rn.y, s * rn.x + c * rn.z);
    vec3 ul = vec3(c * un.x - s * un.z, un.y, s * un.x + c * un.z);
    float aspect = length(up) / max(length(right), 1e-6);
    top = vec4(rl.z, -ul.z * aspect, -rl.x / aspect, ul.x);
}
`

BLEND_FRAGMENT :: `#version 330
in vec2 uv;
flat in vec2 cellA;
flat in vec2 cellB;
flat in vec2 cellC;
flat in vec3 weights;
flat in vec4 top;
flat in float turn;
flat in float visibility;
flat in int phase;
uniform sampler2D texture0;
uniform sampler2D surfaceMap;
uniform vec2 grid;
uniform vec3 lightDirection;
uniform float ambient;
out vec4 finalColor;

vec3 octDecode(vec2 e) {
    vec3 n = vec3(e.x, e.y, 1.0 - abs(e.x) - abs(e.y));
    if (n.z < 0.0) {
        n.xy = vec2((1.0 - abs(e.y)) * (e.x < 0.0 ? -1.0 : 1.0), (1.0 - abs(e.x)) * (e.y < 0.0 ? -1.0 : 1.0));
    }
    return normalize(n);
}

const int BAYER[16] = int[16](0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5);

void main() {
    // a 4 x 4 ordered dither with a phase of its own per plant: each pixel draws exactly one of the mesh and the card
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    int bayer = BAYER[((pixel.x + phase) & 3) + (((pixel.y + (phase >> 2)) & 3) * 4)];
    if (visibility <= (float(bayer) + 0.5) / 16.0) { discard; }
    vec2 cells[3] = vec2[3](cellA, cellB, cellC);
    float w[3] = float[3](weights.x, weights.y, weights.z);
    // each pixel takes the coverage of one view: blending it and cutting keeps one outline and then jumps
    float t = fract(52.9829189 * fract(dot(floor(gl_FragCoord.xy), vec2(0.06711056, 0.00583715))));
    int pick = t < weights.x ? 0 : (t < weights.x + weights.y ? 1 : 2);
    vec3 linear = vec3(0.0);
    vec3 n = vec3(0.0);
    float alpha = 0.0;
    for (int i = 0; i < 3; i++) {
        vec2 point = uv;
        // the middle cell of an odd grid is the view from straight above
        if (grid.x > 2.5 && grid.y > 2.5 && cells[i] * 2.0 == grid - 1.0) {
            point = clamp(vec2(0.5) + mat2(top.x, top.z, top.y, top.w) * (uv - vec2(0.5)), 0.0, 1.0);
        }
        vec2 st = (cells[i] + point) / grid;
        vec4 c = texture(texture0, st);
        if (i == pick) { alpha = c.a; }
        if (w[i] <= 0.0) { continue; }
        vec4 sf = texture(surfaceMap, st);
        linear += w[i] * pow(c.rgb, vec3(2.2));
        n += w[i] * octDecode(sf.rg * 2.0 - 1.0);
    }
    if (alpha < 0.5) { discard; }
    n = normalize(n);
    float c = cos(turn);
    float s = sin(turn);
    vec3 world = vec3(c * n.x + s * n.z, n.y, -s * n.x + c * n.z);
    float shade = ambient + (1.0 - ambient) * max(dot(world, lightDirection), 0.0);
    finalColor = vec4(pow(linear * shade, vec3(1.0 / 2.2)), 1.0);
}
`

// The atlas on the GPU, one quad per view (or one unit quad), the shader
Cards :: struct {
    grid:     im.Grid,
    blend:    bool,
    texture:  rl.Texture2D,
    surface:  rl.Texture2D,
    meshes:   [MAX_VIEWS]rl.Mesh,
    material: rl.Material,
    shader:   rl.Shader,
    eye_loc, grid_loc, light_loc, ambient_loc: i32,
}

@(private)
textureOf :: proc(params: im.BakeParams, pixels: []u8) -> rl.Texture2D {
    size: [2]int = im.AtlasSize(params)
    image: rl.Image = {data = raw_data(pixels), width = i32(size.x), height = i32(size.y), mipmaps = 1, format = .UNCOMPRESSED_R8G8B8A8}
    texture: rl.Texture2D = rl.LoadTextureFromImage(image)
    if texture.id != 0 {
        // no mips: a mip would mix the neighbouring views
        rl.SetTextureFilter(texture, .BILINEAR)
        rl.SetTextureWrap(texture, .CLAMP)
    }
    return texture
}

@(private)
quadMesh :: proc(uv: [4]f32) -> rl.Mesh {
    mesh: rl.Mesh = {vertexCount = 4, triangleCount = 2}
    mesh.vertices = cast([^]f32)rl.MemAlloc(4 * 3 * size_of(f32))
    mesh.texcoords = cast([^]f32)rl.MemAlloc(4 * 2 * size_of(f32))
    mesh.indices = cast([^]u16)rl.MemAlloc(6 * size_of(u16))
    corners: [4][3]f32 = {{-1, 1, 0}, {1, 1, 0}, {1, -1, 0}, {-1, -1, 0}}
    coords: [4][2]f32 = {{uv[0], uv[1]}, {uv[2], uv[1]}, {uv[2], uv[3]}, {uv[0], uv[3]}}
    for i in 0 ..< 4 {
        for k in 0 ..< 3 { mesh.vertices[i * 3 + k] = corners[i][k] }
        for k in 0 ..< 2 { mesh.texcoords[i * 2 + k] = coords[i][k] }
    }
    triangles: [6]u16 = {0, 1, 2, 0, 2, 3}
    for i in 0 ..< 6 { mesh.indices[i] = triangles[i] }
    rl.UploadMesh(&mesh, false)
    return mesh
}

// Uploads the atlases of `Bake` (`AtlasSize(params)` pixels, RGBA8) and makes the quads and the shader. Call after the window is open. With `surface_atlas` the cards blend three
// views and are lit; without it they read one view, unlit. False when the grid has more than `MAX_VIEWS` views, an atlas is short or the GPU refuses.
CardsInit :: proc(cards: ^Cards, params: im.BakeParams, color_atlas: []u8, surface_atlas: []u8 = nil) -> bool {
    views: int = im.GridViews(params.grid)
    blend: bool = len(surface_atlas) > 0
    if views > MAX_VIEWS || len(color_atlas) < im.AtlasBytes(params) || (blend && len(surface_atlas) < im.AtlasBytes(params)) { return false }
    cards^ = {grid = params.grid, blend = blend}
    cards.texture = textureOf(params, color_atlas)
    if cards.texture.id == 0 { return false }
    if blend { cards.surface = textureOf(params, surface_atlas) }
    cards.shader = rl.LoadShaderFromMemory(BLEND_VERTEX if blend else SINGLE_VERTEX, BLEND_FRAGMENT if blend else SINGLE_FRAGMENT)
    cards.shader.locs[rl.ShaderLocationIndex.MATRIX_MVP] = rl.GetShaderLocation(cards.shader, "mvp")
    cards.shader.locs[rl.ShaderLocationIndex.MATRIX_MODEL] = rl.GetShaderLocationAttrib(cards.shader, "instanceTransform")
    cards.shader.locs[rl.ShaderLocationIndex.MAP_ALBEDO] = rl.GetShaderLocation(cards.shader, "texture0")
    cards.material = rl.LoadMaterialDefault()
    cards.material.shader = cards.shader
    cards.material.maps[rl.MaterialMapIndex.ALBEDO].texture = cards.texture
    if blend {
        cards.shader.locs[rl.ShaderLocationIndex.MAP_NORMAL] = rl.GetShaderLocation(cards.shader, "surfaceMap")
        cards.material.maps[rl.MaterialMapIndex.NORMAL].texture = cards.surface
        cards.eye_loc = rl.GetShaderLocation(cards.shader, "eye")
        cards.grid_loc = rl.GetShaderLocation(cards.shader, "grid")
        cards.light_loc = rl.GetShaderLocation(cards.shader, "lightDirection")
        cards.ambient_loc = rl.GetShaderLocation(cards.shader, "ambient")
        cards.meshes[0] = quadMesh({0, 0, 1, 1})
        return true
    }
    for frame in 0 ..< views { cards.meshes[frame] = quadMesh(im.FrameUv(params.grid, frame)) }
    return true
}

CardsUnload :: proc(cards: ^Cards) {
    count: int = 1 if cards.blend else im.GridViews(cards.grid)
    for frame in 0 ..< count { rl.UnloadMesh(cards.meshes[frame]) }
    if cards.texture.id != 0 {
        // not UnloadMaterial: it would unload the textures and the shader a second time
        rl.MemFree(cards.material.maps)
        rl.UnloadShader(cards.shader)
        rl.UnloadTexture(cards.texture)
        if cards.surface.id != 0 { rl.UnloadTexture(cards.surface) }
    }
    cards^ = {}
}

@(private)
matrixOf :: proc(quad: im.CardQuad) -> rl.Matrix {
    normal: [3]f32 = {quad.right.y * quad.up.z - quad.right.z * quad.up.y, quad.right.z * quad.up.x - quad.right.x * quad.up.z, quad.right.x * quad.up.y - quad.right.y * quad.up.x}
    length: f32 = math.sqrt(normal.x * normal.x + normal.y * normal.y + normal.z * normal.z)
    if length > 0 { normal = normal / length }
    // the C struct lists m0, m4, m8, m12 first: memory is the rows of the matrix, the position in the last column. The last row is free (the shader reads the position itself):
    // it carries the turn of the plant, its hand over distance and its dither phase for the blend shader.
    m: [16]f32 = {
        quad.right.x, quad.up.x, normal.x, quad.center.x,
        quad.right.y, quad.up.y, normal.y, quad.center.y,
        quad.right.z, quad.up.z, normal.z, quad.center.z,
        quad.turn, quad.limit, quad.phase, 1,
    }
    return transmute(rl.Matrix)m
}

// The cards of `quads` (grouped by `CardsBucket`; `starts` is its run table). `scratch` takes the transforms: at least the biggest run in the single view mode, all quads in the
// blend mode. `eye` is the camera position and `light` the direction toward the sun (blend mode only). Inside `BeginMode3D`.
CardsDraw :: proc(cards: Cards, quads: []im.CardQuad, starts: []int, scratch: []rl.Matrix, eye: [3]f32 = {}, light: [3]f32 = {0.4, 0.8, 0.45}, ambient: f32 = 0.45) {
    rlgl.DisableBackfaceCulling()
    defer rlgl.EnableBackfaceCulling()
    views: int = im.GridViews(cards.grid)
    if cards.blend {
        total: int = starts[views]
        if total == 0 { return }
        assert(len(scratch) >= total, "scratch is shorter than the quads")
        for quad, i in quads[:total] { scratch[i] = matrixOf(quad) }
        eye_value: [3]f32 = eye
        grid: [2]f32 = {f32(cards.grid.cols), f32(cards.grid.rows)}
        length: f32 = math.sqrt(light.x * light.x + light.y * light.y + light.z * light.z)
        light_value: [3]f32 = light / length
        ambient_value: f32 = ambient
        rl.SetShaderValue(cards.shader, cards.eye_loc, &eye_value, .VEC3)
        rl.SetShaderValue(cards.shader, cards.grid_loc, &grid, .VEC2)
        rl.SetShaderValue(cards.shader, cards.light_loc, &light_value, .VEC3)
        rl.SetShaderValue(cards.shader, cards.ambient_loc, &ambient_value, .FLOAT)
        rl.DrawMeshInstanced(cards.meshes[0], cards.material, raw_data(scratch), i32(total))
        return
    }
    for frame in 0 ..< views {
        run: []im.CardQuad = quads[starts[frame]:starts[frame + 1]]
        if len(run) == 0 { continue }
        assert(len(scratch) >= len(run), "scratch is shorter than a view's run of quads")
        for quad, i in run { scratch[i] = matrixOf(quad) }
        rl.DrawMeshInstanced(cards.meshes[frame], cards.material, raw_data(scratch), i32(len(run)))
    }
}

TREE_VERTEX :: `#version 330
in vec3 vertexPosition;
in vec3 vertexNormal;
in vec2 vertexTexCoord;
in vec4 vertexColor;
in mat4 instanceTransform;
uniform mat4 mvp;
uniform vec3 eye;
out vec3 normal;
out vec3 color;
out vec2 uv;
out vec3 worldPosition;
flat out float visibility;
flat out int phase;

void main() {
    vec3 right = instanceTransform[0].xyz;
    vec3 up = instanceTransform[1].xyz;
    vec3 back = instanceTransform[2].xyz;
    vec3 origin = instanceTransform[3].xyz;
    float limit = instanceTransform[1].w;
    phase = int(instanceTransform[2].w);
    vec3 world = right * vertexPosition.x + up * vertexPosition.y + back * vertexPosition.z + origin;
    normal = normalize(right * vertexNormal.x + up * vertexNormal.y + back * vertexNormal.z);
    color = vertexColor.rgb;
    uv = vertexTexCoord;
    worldPosition = world;
    // the mesh is whole to limit / 1.08 and gone at limit; the distance is the card's, from its centre
    visibility = 1.0;
    if (limit > 0.0) {
        float dist = length(eye - (origin + vec3(0.0, instanceTransform[0].w, 0.0)));
        visibility = clamp((limit - dist) / (limit - limit / 1.08), 0.0, 1.0);
    }
    gl_Position = mvp * vec4(world, 1.0);
}
`

TREE_FRAGMENT :: `#version 330
in vec3 normal;
in vec3 color;
in vec2 uv;
in vec3 worldPosition;
flat in float visibility;
flat in int phase;
uniform vec3 eye;
uniform sampler2D texture0;
uniform vec4 tint;
uniform float cutoff;
uniform float doubleSided;
uniform vec3 lightDirection;
uniform float ambient;
out vec4 finalColor;

const int BAYER[16] = int[16](0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5);

void main() {
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    int bayer = BAYER[((pixel.x + phase) & 3) + (((pixel.y + (phase >> 2)) & 3) * 4)];
    if (visibility <= (float(bayer) + 0.5) / 16.0) { discard; }
    vec4 base = texture(texture0, uv) * tint;
    if (cutoff > 0.0 && base.a < cutoff) { discard; }
    vec3 n = normalize(normal);
    // turned to the viewer by position, not by winding (the same rule as the Karl2D material)
    if (doubleSided > 0.5 && dot(n, eye - worldPosition) < 0.0) { n = -n; }
    float shade = ambient + (1.0 - ambient) * max(dot(n, lightDirection), 0.0);
    finalColor = vec4(pow(pow(base.rgb * color, vec3(2.2)) * shade, vec3(1.0 / 2.2)), 1.0);
}
`

// most materials a plant mesh is split into (one instanced draw each)
TREE_PARTS :: 8

// The triangles of one material: its mesh, texture (none: the default white one), tint (sRGB), cutoff of the alpha and sidedness
TreePart :: struct {
    mesh:         rl.Mesh,
    material:     rl.Material,
    tint:         [4]f32,
    cutoff:       f32,
    double_sided: bool,
    own_texture:  bool,
}

Trees :: struct {
    parts:   [TREE_PARTS]TreePart,
    count:   int,
    shader:  rl.Shader,
    eye_loc, light_loc, ambient_loc, tint_loc, cutoff_loc, sided_loc: i32,
}

@(private)
treesShader :: proc(trees: ^Trees) {
    trees.shader = rl.LoadShaderFromMemory(TREE_VERTEX, TREE_FRAGMENT)
    trees.shader.locs[rl.ShaderLocationIndex.MATRIX_MVP] = rl.GetShaderLocation(trees.shader, "mvp")
    trees.shader.locs[rl.ShaderLocationIndex.MATRIX_MODEL] = rl.GetShaderLocationAttrib(trees.shader, "instanceTransform")
    trees.eye_loc = rl.GetShaderLocation(trees.shader, "eye")
    trees.light_loc = rl.GetShaderLocation(trees.shader, "lightDirection")
    trees.ambient_loc = rl.GetShaderLocation(trees.shader, "ambient")
    trees.tint_loc = rl.GetShaderLocation(trees.shader, "tint")
    trees.cutoff_loc = rl.GetShaderLocation(trees.shader, "cutoff")
    trees.sided_loc = rl.GetShaderLocation(trees.shader, "doubleSided")
}

// One mesh from `count` triangles given as corners, normals (zero: the face normal), uv and a color each
@(private)
treesPart :: proc(trees: ^Trees, count: int, fill: proc(user: rawptr, i: int) -> (corners: [3][3]f32, normals: [3][3]f32, uv: [3][2]f32, color: [3]u8), user: rawptr) {
    mesh: rl.Mesh = {vertexCount = i32(count * 3), triangleCount = i32(count)}
    mesh.vertices = cast([^]f32)rl.MemAlloc(u32(count * 3 * 3 * size_of(f32)))
    mesh.normals = cast([^]f32)rl.MemAlloc(u32(count * 3 * 3 * size_of(f32)))
    mesh.texcoords = cast([^]f32)rl.MemAlloc(u32(count * 3 * 2 * size_of(f32)))
    mesh.colors = cast([^]u8)rl.MemAlloc(u32(count * 3 * 4))
    for i in 0 ..< count {
        corners, normals, uv, color := fill(user, i)
        n: [3]f32 = {
            (corners[1].y - corners[0].y) * (corners[2].z - corners[0].z) - (corners[1].z - corners[0].z) * (corners[2].y - corners[0].y),
            (corners[1].z - corners[0].z) * (corners[2].x - corners[0].x) - (corners[1].x - corners[0].x) * (corners[2].z - corners[0].z),
            (corners[1].x - corners[0].x) * (corners[2].y - corners[0].y) - (corners[1].y - corners[0].y) * (corners[2].x - corners[0].x),
        }
        length: f32 = math.sqrt(n.x * n.x + n.y * n.y + n.z * n.z)
        if length > 0 { n = n / length }
        for k in 0 ..< 3 {
            v: int = i * 3 + k
            vn: [3]f32 = normals[k] if normals[k] != {} else n
            for a in 0 ..< 3 {
                mesh.vertices[v * 3 + a] = corners[k][a]
                mesh.normals[v * 3 + a] = vn[a]
            }
            mesh.texcoords[v * 2 + 0], mesh.texcoords[v * 2 + 1] = uv[k][0], uv[k][1]
            mesh.colors[v * 4 + 0], mesh.colors[v * 4 + 1], mesh.colors[v * 4 + 2], mesh.colors[v * 4 + 3] = color.r, color.g, color.b, 255
        }
    }
    rl.UploadMesh(&mesh, false)
    part: ^TreePart = &trees.parts[trees.count]
    trees.count += 1
    part.mesh = mesh
    part.tint = {1, 1, 1, 1}
    part.material = rl.LoadMaterialDefault()
    part.material.shader = trees.shader
}

@(private)
FlatSource :: struct {
    triangles: []geo.Triangle,
    colors:    [][3]u8,
}

// Uploads the triangles (one flat color each) as one mesh with flat normals. Call after the window is open.
TreesInit :: proc(trees: ^Trees, triangles: []geo.Triangle, colors: [][3]u8) -> bool {
    count: int = len(triangles)
    if count == 0 || len(colors) < count { return false }
    trees^ = {}
    treesShader(trees)
    source: FlatSource = {triangles, colors}
    treesPart(trees, count, proc(user: rawptr, i: int) -> (corners: [3][3]f32, normals: [3][3]f32, uv: [3][2]f32, color: [3]u8) {
        s: ^FlatSource = cast(^FlatSource)user
        t: geo.Triangle = s.triangles[i]
        return {t.a, t.b, t.c}, {}, {}, s.colors[i]
    }, &source)
    return true
}

@(private)
TexturedSource :: struct {
    triangles: []im.BakeTriangle,
    material:  int,
    last:      bool,
    pick:      []int,
}

// Uploads the triangles of a textured source (`impostor.BakeTriangle`) as one mesh a material (at most TREE_PARTS): smooth normals, the uv, the texture of the material times its tint, the
// alpha cut out and back faces drawn for a double sided one, so a near plant looks like its card. Vertex colors are not read (the bake does not either). Call after the window is open.
TreesInitTextured :: proc(trees: ^Trees, triangles: []im.BakeTriangle, materials: []im.BakeMaterial) -> bool {
    if len(triangles) == 0 || len(materials) == 0 || len(materials) > TREE_PARTS { return false }
    trees^ = {}
    treesShader(trees)
    // the triangles of each material, in the order of the source
    counts: [TREE_PARTS]int
    for t in triangles { counts[clamp(t.material, 0, len(materials) - 1)] += 1 }
    for m in 0 ..< len(materials) {
        if counts[m] == 0 { continue }
        picked: [dynamic]int = make([dynamic]int, 0, counts[m], context.temp_allocator)
        for t, i in triangles { if clamp(t.material, 0, len(materials) - 1) == m { append(&picked, i) } }
        source: TexturedSource = {triangles = triangles, pick = picked[:]}
        treesPart(trees, counts[m], proc(user: rawptr, i: int) -> (corners: [3][3]f32, normals: [3][3]f32, uv: [3][2]f32, color: [3]u8) {
            s: ^TexturedSource = cast(^TexturedSource)user
            t: im.BakeTriangle = s.triangles[s.pick[i]]
            return {t.corners.a, t.corners.b, t.corners.c}, t.normals, t.uv, {255, 255, 255}
        }, &source)
        part: ^TreePart = &trees.parts[trees.count - 1]
        material: im.BakeMaterial = materials[m]
        part.cutoff = material.alpha_cutoff
        part.double_sided = material.double_sided
        for c in 0 ..< 4 { part.tint[c] = math.pow(clamp(material.tint[c], 0, 1), 1.0 / 2.2) }
        part.tint[3] = material.tint[3]
        if len(material.pixels) >= material.width * material.height * 4 && material.width > 0 {
            image: rl.Image = {data = raw_data(material.pixels), width = i32(material.width), height = i32(material.height), mipmaps = 1, format = .UNCOMPRESSED_R8G8B8A8}
            texture: rl.Texture2D = rl.LoadTextureFromImage(image)
            rl.SetTextureWrap(texture, .REPEAT)
            rl.SetMaterialTexture(&part.material, .ALBEDO, texture)
            part.own_texture = true
        }
    }
    return true
}

TreesUnload :: proc(trees: ^Trees) {
    if trees.shader.id == 0 { return }
    for i in 0 ..< trees.count {
        part: ^TreePart = &trees.parts[i]
        rl.UnloadMesh(part.mesh)
        // the default white texture belongs to raylib, a texture of ours does not
        if part.own_texture { rl.UnloadTexture(part.material.maps[rl.MaterialMapIndex.ALBEDO].texture) }
        rl.MemFree(part.material.maps)
    }
    rl.UnloadShader(trees.shader)
    trees^ = {}
}

@(private)
treeMatrix :: proc(instance: im.MeshInstance) -> rl.Matrix {
    r: [12]f32 = instance.rows
    // rows of the matrix in memory (see `matrixOf`); the last row is free: the card's centre height, the hand over distance, the dither phase
    m: [16]f32 = {
        r[0], r[1], r[2], r[3],
        r[4], r[5], r[6], r[7],
        r[8], r[9], r[10], r[11],
        instance.centre, instance.limit, instance.phase, 1,
    }
    return transmute(rl.Matrix)m
}

// Draws the meshes of `instances` (one instanced draw a material); `scratch` is as long as `instances`. Inside `BeginMode3D`.
TreesDraw :: proc(trees: Trees, instances: []im.MeshInstance, scratch: []rl.Matrix, eye: [3]f32, light: [3]f32 = {0.4, 0.8, 0.45}, ambient: f32 = 0.45) {
    if len(instances) == 0 { return }
    assert(len(scratch) >= len(instances), "scratch is shorter than the instances")
    for instance, i in instances { scratch[i] = treeMatrix(instance) }
    eye_value: [3]f32 = eye
    length: f32 = math.sqrt(light.x * light.x + light.y * light.y + light.z * light.z)
    light_value: [3]f32 = light / length
    ambient_value: f32 = ambient
    rl.SetShaderValue(trees.shader, trees.eye_loc, &eye_value, .VEC3)
    rl.SetShaderValue(trees.shader, trees.light_loc, &light_value, .VEC3)
    rl.SetShaderValue(trees.shader, trees.ambient_loc, &ambient_value, .FLOAT)
    for i in 0 ..< trees.count {
        part: TreePart = trees.parts[i]
        tint: [4]f32 = part.tint
        cutoff: f32 = part.cutoff
        sided: f32 = 1 if part.double_sided else 0
        rl.SetShaderValue(trees.shader, trees.tint_loc, &tint, .VEC4)
        rl.SetShaderValue(trees.shader, trees.cutoff_loc, &cutoff, .FLOAT)
        rl.SetShaderValue(trees.shader, trees.sided_loc, &sided, .FLOAT)
        if part.double_sided { rlgl.DisableBackfaceCulling() }
        rl.DrawMeshInstanced(part.mesh, part.material, raw_data(scratch), i32(len(instances)))
        if part.double_sided { rlgl.EnableBackfaceCulling() }
    }
}
