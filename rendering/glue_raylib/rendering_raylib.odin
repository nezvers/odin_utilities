package render_raylib

// The GPU renderer of `rendering` for raylib: a mesh of `render_mesh` (vertices, indices, parts) uploaded once, drawn with one shader that lights it the way
// `render_software` does (a light above the camera on the left, 0.22 ambient, two sided, the base color factor times the base color texture), seen from a
// `render_camera` orbit camera. The same mesh, textures and camera as the CPU renderer, so a viewer can switch between them.
//
// Raylib meshes take 16 bit indices, so a part is uploaded as chunks of triangles without an index buffer (a chunk is at most 65535 vertices). The GPU holds three
// vertices per triangle: fine for looking at a model, not for a game level.
// Limits: Shaded only (no triangle colors, no normals as colors, no edges), no normal, metallic, emissive or occlusion maps, no transparency (alpha mode is ignored),
// triangles outside of every part are not drawn.

import "base:runtime"
import "core:math"
import rl "vendor:raylib"
import "vendor:raylib/rlgl"
import rcam "../camera"
import rmesh "../mesh"
import rtex "../texture"

CHUNK_TRIANGLES :: 21845          // 3 * 21845 = 65535 vertices
NO_TEXTURE :: -1

// A piece of a part that is on the GPU
Chunk :: struct {
    mesh:    rl.Mesh,
    color:   rl.Color,            // the factor of a textured part (linear, as the file has it), else the part color as it shows
    texture: int,                 // the index in Model.textures or NO_TEXTURE
}

// A mesh on the GPU, made by `ModelUpload`
Model :: struct {
    chunks:    []Chunk,
    textures:  []rl.Texture2D,    // one per image, an empty one (id 0) where the image could not be read
    allocator: runtime.Allocator,
}

// The shader, a material and the picture the model is drawn into when it is read back
Renderer :: struct {
    shader:    rl.Shader,
    material:  rl.Material,
    light_loc: i32,
    view_loc:  i32,
    target:    rl.RenderTexture2D,
}

when ODIN_OS == .JS {
    VERTEX_SOURCE :: `#version 100
attribute vec3 vertexPosition;
attribute vec2 vertexTexCoord;
attribute vec3 vertexNormal;
uniform mat4 mvp;
varying vec2 uv;
varying vec3 normal;
void main() {
    uv = vertexTexCoord;
    normal = vertexNormal;
    gl_Position = mvp * vec4(vertexPosition, 1.0);
}
`
    FRAGMENT_SOURCE :: `#version 100
precision mediump float;
varying vec2 uv;
varying vec3 normal;
uniform sampler2D texture0;
uniform vec4 colDiffuse;
uniform vec3 lightDirection;
uniform vec3 viewDirection;
void main() {
    vec3 n = normalize(normal);
    if (dot(n, viewDirection) > 0.0) { n = -n; }
    float shade = 0.22 + 0.78 * max(dot(n, lightDirection), 0.0);
    vec4 base = texture2D(texture0, uv) * colDiffuse;
    gl_FragColor = vec4(base.rgb * shade, 1.0);
}
`
} else {
    VERTEX_SOURCE :: `#version 330
in vec3 vertexPosition;
in vec2 vertexTexCoord;
in vec3 vertexNormal;
uniform mat4 mvp;
out vec2 uv;
out vec3 normal;
void main() {
    uv = vertexTexCoord;
    normal = vertexNormal;
    gl_Position = mvp * vec4(vertexPosition, 1.0);
}
`
    FRAGMENT_SOURCE :: `#version 330
in vec2 uv;
in vec3 normal;
uniform sampler2D texture0;
uniform vec4 colDiffuse;
uniform vec3 lightDirection;
uniform vec3 viewDirection;
out vec4 finalColor;
void main() {
    vec3 n = normalize(normal);
    if (dot(n, viewDirection) > 0.0) { n = -n; }
    float shade = 0.22 + 0.78 * max(dot(n, lightDirection), 0.0);
    vec4 base = texture(texture0, uv) * colDiffuse;
    finalColor = vec4(base.rgb * shade, 1.0);
}
`
}

// The shader and the material. Call once after the window is open.
RendererInit :: proc(renderer: ^Renderer) {
    renderer.shader = rl.LoadShaderFromMemory(VERTEX_SOURCE, FRAGMENT_SOURCE)
    renderer.shader.locs[rl.ShaderLocationIndex.MATRIX_MVP] = rl.GetShaderLocation(renderer.shader, "mvp")
    renderer.shader.locs[rl.ShaderLocationIndex.COLOR_DIFFUSE] = rl.GetShaderLocation(renderer.shader, "colDiffuse")
    renderer.shader.locs[rl.ShaderLocationIndex.MAP_ALBEDO] = rl.GetShaderLocation(renderer.shader, "texture0")
    renderer.light_loc = rl.GetShaderLocation(renderer.shader, "lightDirection")
    renderer.view_loc = rl.GetShaderLocation(renderer.shader, "viewDirection")
    renderer.material = rl.LoadMaterialDefault()
    renderer.material.shader = renderer.shader
}

RendererUnload :: proc(renderer: ^Renderer) {
    if renderer.target.id != 0 { rl.UnloadRenderTexture(renderer.target) }
    // not UnloadMaterial: it would unload the textures of the model and the shader a second time
    rl.MemFree(renderer.material.maps)
    rl.UnloadShader(renderer.shader)
    renderer^ = {}
}

// Puts the part ranges of a mesh on the GPU. `images` are the decoded textures of the parts (an empty one for an image that could not be read). `allocator` holds the
// chunk list. False when nothing could be uploaded.
ModelUpload :: proc(model: ^Model, vertices: []rmesh.Vertex, indices: []u32, parts: []rmesh.Part, images: []rtex.Texture, allocator: runtime.Allocator) -> bool {
    model.allocator = allocator
    if len(vertices) == 0 || len(indices) < 3 { return false }
    default_part: [1]rmesh.Part = {{index_offset = 0, index_count = len(indices), color = {1, 1, 1, 1}}}
    ranges: []rmesh.Part = parts if len(parts) > 0 else default_part[:]

    count: int
    for part in ranges { count += (part.index_count / 3 + CHUNK_TRIANGLES - 1) / CHUNK_TRIANGLES }
    chunks, chunk_err := make([]Chunk, count, allocator)
    textures, texture_err := make([]rl.Texture2D, len(images), allocator)
    if chunk_err != nil || texture_err != nil { return false }
    model.chunks, model.textures = chunks, textures
    for image, i in images {
        if image.width <= 0 { continue }
        source: rl.Image = {data = raw_data(image.pixels), width = i32(image.width), height = i32(image.height), mipmaps = 1, format = .UNCOMPRESSED_R8G8B8A8}
        model.textures[i] = rl.LoadTextureFromImage(source)
        rl.GenTextureMipmaps(&model.textures[i])
        rl.SetTextureFilter(model.textures[i], .TRILINEAR)
        rl.SetTextureWrap(model.textures[i], .REPEAT)
    }

    made: int
    for part in ranges {
        texture: int = NO_TEXTURE
        color: rl.Color = {u8(clamp(part.color.r, 0, 1) * 255), u8(clamp(part.color.g, 0, 1) * 255), u8(clamp(part.color.b, 0, 1) * 255), 255}
        if image := part.image; image > 0 && image <= len(images) && model.textures[image - 1].id != 0 {
            texture = image - 1
        } else if len(parts) > 0 {
            // the color the CPU renderer shows for a part without a texture (the linear factor as an sRGB color)
            color = {srgb(part.color.r), srgb(part.color.g), srgb(part.color.b), 255}
        } else {
            color = {190, 198, 210, 255}
        }
        first: int = part.index_offset / 3
        triangles: int = min(part.index_count, len(indices) - part.index_offset) / 3
        for start := 0; start < triangles; start += CHUNK_TRIANGLES {
            n: int = min(CHUNK_TRIANGLES, triangles - start)
            model.chunks[made] = {mesh = chunkMesh(vertices, indices[(first + start) * 3:][:n * 3]), color = color, texture = texture}
            made += 1
        }
    }
    model.chunks = model.chunks[:made]
    return made > 0
}

@(private)
srgb :: proc(value: f32) -> u8 {
    return u8(math.pow(clamp(value, 0, 1), 1.0 / 2.2) * 255)
}

// The triangles as vertices without an index buffer, on the GPU; the copies in memory are freed again
@(private)
chunkMesh :: proc(vertices: []rmesh.Vertex, indices: []u32) -> rl.Mesh {
    mesh: rl.Mesh
    count: int = len(indices)
    mesh.vertexCount = i32(count)
    mesh.triangleCount = i32(count / 3)
    positions: [^]f32 = cast([^]f32)rl.MemAlloc(u32(count * 3 * size_of(f32)))
    normals: [^]f32 = cast([^]f32)rl.MemAlloc(u32(count * 3 * size_of(f32)))
    uvs: [^]f32 = cast([^]f32)rl.MemAlloc(u32(count * 2 * size_of(f32)))
    for index, i in indices {
        v: rmesh.Vertex = vertices[index]
        positions[i * 3], positions[i * 3 + 1], positions[i * 3 + 2] = v.position.x, v.position.y, v.position.z
        normals[i * 3], normals[i * 3 + 1], normals[i * 3 + 2] = v.normal.x, v.normal.y, v.normal.z
        uvs[i * 2], uvs[i * 2 + 1] = v.uv.x, v.uv.y
    }
    mesh.vertices, mesh.normals, mesh.texcoords = positions, normals, uvs
    rl.UploadMesh(&mesh, false)
    rl.MemFree(positions)
    rl.MemFree(normals)
    rl.MemFree(uvs)
    mesh.vertices, mesh.normals, mesh.texcoords = nil, nil, nil
    return mesh
}

ModelUnload :: proc(model: ^Model) {
    for chunk in model.chunks { rl.UnloadMesh(chunk.mesh) }
    for texture in model.textures { if texture.id != 0 { rl.UnloadTexture(texture) } }
    delete(model.chunks, model.allocator)
    delete(model.textures, model.allocator)
    model^ = {}
}

// Draws the model into the framebuffer that is current (the window, or a render texture) from the orbit camera, in the whole of it. The caller clears first.
ModelDraw :: proc(renderer: ^Renderer, model: Model, camera: rcam.Camera) {
    basis: rcam.Basis = rcam.CameraBasis(camera)
    light: rcam.Vec3 = basis.forward * -1 + basis.up * 0.5 + basis.right * -0.35
    light = light / math.sqrt(light.x * light.x + light.y * light.y + light.z * light.z)
    light_value: [3]f32 = light
    view_value: [3]f32 = basis.forward
    rl.SetShaderValue(renderer.shader, renderer.light_loc, &light_value, .VEC3)
    rl.SetShaderValue(renderer.shader, renderer.view_loc, &view_value, .VEC3)

    near, far: f64 = rlgl.GetCullDistanceNear(), rlgl.GetCullDistanceFar()
    // the same near distance as the CPU renderer
    rlgl.SetClipPlanes(f64(camera.distance) * 0.01, f64(camera.distance) * 100)
    view: rl.Camera3D = {position = basis.eye, target = camera.target, up = {0, 1, 0}, fovy = camera.fov * 180 / math.PI, projection = .PERSPECTIVE}
    rl.BeginMode3D(view)
    rlgl.DisableBackfaceCulling()
    default_texture: rl.Texture2D = {id = rlgl.GetTextureIdDefault(), width = 1, height = 1, mipmaps = 1, format = .UNCOMPRESSED_R8G8B8A8}
    for chunk in model.chunks {
        renderer.material.maps[rl.MaterialMapIndex.ALBEDO].color = chunk.color
        renderer.material.maps[rl.MaterialMapIndex.ALBEDO].texture = default_texture if chunk.texture == NO_TEXTURE else model.textures[chunk.texture]
        rl.DrawMesh(chunk.mesh, renderer.material, 1)
    }
    rlgl.EnableBackfaceCulling()
    rl.EndMode3D()
    rlgl.SetClipPlanes(near, far)
}

// Draws the model into a render texture of this size and copies it to `pixels` (RGBA 8 bits, top row first, width * height * 4) over `background`: a picture for the
// places that want pixels (a texture of the demo kit, a test).
ModelPixels :: proc(renderer: ^Renderer, model: Model, camera: rcam.Camera, width, height: int, background: [4]u8, pixels: []u8) {
    assert(len(pixels) >= width * height * 4)
    if renderer.target.id == 0 || int(renderer.target.texture.width) != width || int(renderer.target.texture.height) != height {
        if renderer.target.id != 0 { rl.UnloadRenderTexture(renderer.target) }
        renderer.target = rl.LoadRenderTexture(i32(width), i32(height))
    }
    rl.BeginTextureMode(renderer.target)
    rl.ClearBackground({background.r, background.g, background.b, background.a})
    ModelDraw(renderer, model, camera)
    rl.EndTextureMode()
    image: rl.Image = rl.LoadImageFromTexture(renderer.target.texture)
    defer rl.UnloadImage(image)
    source: [^]u8 = cast([^]u8)image.data
    row: int = width * 4
    // a render texture is upside down
    for y in 0 ..< height { copy(pixels[y * row:][:row], source[(height - 1 - y) * row:][:row]) }
}
