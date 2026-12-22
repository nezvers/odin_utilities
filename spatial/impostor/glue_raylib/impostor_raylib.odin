package impostor_raylib

// Draws the cards of `impostor` with raylib: one `DrawMeshInstanced` per view of the atlas, each with a quad mesh whose uv is that view's cell, and a small shader that reads the
// atlas and cuts at alpha 0.5. The quads come from `impostor.CardsBucket` (grouped by view). A card reads ONE view (the nearest) and is drawn unlit: the blend of three views and the
// lighting by the stored normals are the next step (a fragment shader that reads the surface atlas, see the TODO). Call `CardsDraw` inside `BeginMode3D`.

import "core:math"
import rl "vendor:raylib"
import "vendor:raylib/rlgl"
import im ".."

MAX_VIEWS :: 64

VERTEX_SOURCE :: `#version 330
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

FRAGMENT_SOURCE :: `#version 330
in vec2 uv;
uniform sampler2D texture0;
out vec4 finalColor;
void main() {
    vec4 c = texture(texture0, uv);
    if (c.a < 0.5) { discard; }
    finalColor = vec4(c.rgb, 1.0);
}
`

// The atlas on the GPU, one quad per view, the shader
Cards :: struct {
    grid:     im.Grid,
    texture:  rl.Texture2D,
    meshes:   [MAX_VIEWS]rl.Mesh,
    material: rl.Material,
    shader:   rl.Shader,
}

// Uploads the color atlas of `Bake` (`AtlasSize(params)` pixels, RGBA8) and makes the quads and the shader. Call after the window is open. False when the grid has more than
// `MAX_VIEWS` views or the atlas is short.
CardsInit :: proc(cards: ^Cards, params: im.BakeParams, color_atlas: []u8) -> bool {
    views: int = im.GridViews(params.grid)
    if views > MAX_VIEWS || len(color_atlas) < im.AtlasBytes(params) { return false }
    size: [2]int = im.AtlasSize(params)
    image: rl.Image = {data = raw_data(color_atlas), width = i32(size.x), height = i32(size.y), mipmaps = 1, format = .UNCOMPRESSED_R8G8B8A8}
    cards^ = {grid = params.grid}
    cards.texture = rl.LoadTextureFromImage(image)
    if cards.texture.id == 0 { return false }
    // no mips: a mip would mix the neighbouring views
    rl.SetTextureFilter(cards.texture, .BILINEAR)
    rl.SetTextureWrap(cards.texture, .CLAMP)
    cards.shader = rl.LoadShaderFromMemory(VERTEX_SOURCE, FRAGMENT_SOURCE)
    cards.shader.locs[rl.ShaderLocationIndex.MATRIX_MVP] = rl.GetShaderLocation(cards.shader, "mvp")
    cards.shader.locs[rl.ShaderLocationIndex.MATRIX_MODEL] = rl.GetShaderLocationAttrib(cards.shader, "instanceTransform")
    cards.shader.locs[rl.ShaderLocationIndex.MAP_ALBEDO] = rl.GetShaderLocation(cards.shader, "texture0")
    cards.material = rl.LoadMaterialDefault()
    cards.material.shader = cards.shader
    cards.material.maps[rl.MaterialMapIndex.ALBEDO].texture = cards.texture
    for frame in 0 ..< views {
        uv: [4]f32 = im.FrameUv(params.grid, frame)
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
        cards.meshes[frame] = mesh
    }
    return true
}

CardsUnload :: proc(cards: ^Cards) {
    for frame in 0 ..< im.GridViews(cards.grid) { rl.UnloadMesh(cards.meshes[frame]) }
    if cards.texture.id != 0 {
        // not UnloadMaterial: it would unload the texture and the shader a second time
        rl.MemFree(cards.material.maps)
        rl.UnloadShader(cards.shader)
        rl.UnloadTexture(cards.texture)
    }
    cards^ = {}
}

// One instanced draw per view that has quads. `scratch` takes the transforms of the biggest run (at least as long as it). Inside `BeginMode3D`.
CardsDraw :: proc(cards: Cards, quads: []im.CardQuad, starts: []int, scratch: []rl.Matrix) {
    rlgl.DisableBackfaceCulling()
    for frame in 0 ..< im.GridViews(cards.grid) {
        run: []im.CardQuad = quads[starts[frame]:starts[frame + 1]]
        if len(run) == 0 { continue }
        assert(len(scratch) >= len(run), "scratch is shorter than a view's run of quads")
        for quad, i in run {
            normal: [3]f32 = {quad.right.y * quad.up.z - quad.right.z * quad.up.y, quad.right.z * quad.up.x - quad.right.x * quad.up.z, quad.right.x * quad.up.y - quad.right.y * quad.up.x}
            length: f32 = math.sqrt(normal.x * normal.x + normal.y * normal.y + normal.z * normal.z)
            if length > 0 { normal = normal / length }
            // the C struct lists m0, m4, m8, m12 first: memory is the rows of the matrix, the position in the last column
            m: [16]f32 = {
                quad.right.x, quad.up.x, normal.x, quad.center.x,
                quad.right.y, quad.up.y, normal.y, quad.center.y,
                quad.right.z, quad.up.z, normal.z, quad.center.z,
                0, 0, 0, 1,
            }
            scratch[i] = transmute(rl.Matrix)m
        }
        rl.DrawMeshInstanced(cards.meshes[frame], cards.material, raw_data(scratch), i32(len(run)))
    }
    rlgl.EnableBackfaceCulling()
}
