#+build !js
package meshopt_preview

import "core:encoding/base64"
import "core:testing"
import mo ".."

@(test)
RenderQuadTest :: proc(t: ^testing.T) {
    vertices: [4]mo.Vertex = {
        {position = {-1, -1, 0}, normal = {0, 0, 1}},
        {position = {1, -1, 0}, normal = {0, 0, 1}},
        {position = {1, 1, 0}, normal = {0, 0, 1}},
        {position = {-1, 1, 0}, normal = {0, 0, 1}},
    }
    indices: [6]u32 = {0, 1, 2, 0, 2, 3}
    pixels: [64 * 64 * 4]u8
    depth: [64 * 64]f32
    target: Target = {width = 64, height = 64, pixels = pixels[:], depth = depth[:]}
    camera: Camera = CAMERA_DEFAULT
    camera.yaw, camera.pitch = 0, 0
    lo, hi := mo.MeshBounds(vertices[:])
    CameraFrame(&camera, lo, hi)
    scratch: [4]Projected
    Render(&target, camera, {smooth = true}, vertices[:], indices[:], scratch[:])
    // the centre is the quad (not the background), the corner is the background
    centre: int = (32 * 64 + 32) * 4
    testing.expect(t, pixels[centre] != BACKGROUND.r || pixels[centre + 1] != BACKGROUND.g, "the quad covers the centre")
    testing.expect_value(t, [4]u8{pixels[0], pixels[1], pixels[2], pixels[3]}, BACKGROUND)
    testing.expect(t, depth[32 * 64 + 32] > 0 && depth[32 * 64 + 32] < max(f32))

    // a camera that looks from behind shows the same quad lit from the other side (two sided)
    camera.yaw = 3.14159
    Render(&target, camera, {smooth = false, wireframe = true}, vertices[:], indices[:], scratch[:])
    testing.expect(t, pixels[centre] != BACKGROUND.r || pixels[centre + 1] != BACKGROUND.g, "visible from behind")
}

@(test)
CameraTest :: proc(t: ^testing.T) {
    camera: Camera = CAMERA_DEFAULT
    CameraFrame(&camera, {-1, -1, -1}, {1, 1, 1})
    testing.expect(t, camera.distance > 1.7)
    before: Vec3 = camera.target
    CameraPan(&camera, 0.1, 0)
    testing.expect(t, camera.target != before)
    CameraOrbit(&camera, 0, 10)
    testing.expect(t, camera.pitch <= 1.5)
}

@(test)
RenderPartsTest :: proc(t: ^testing.T) {
    // two triangles side by side, one red and one blue
    vertices: [6]mo.Vertex = {
        {position = {-2, -1, 0}, normal = {0, 0, 1}}, {position = {-0.2, -1, 0}, normal = {0, 0, 1}}, {position = {-0.2, 1, 0}, normal = {0, 0, 1}},
        {position = {0.2, -1, 0}, normal = {0, 0, 1}}, {position = {2, -1, 0}, normal = {0, 0, 1}}, {position = {2, 1, 0}, normal = {0, 0, 1}},
    }
    indices: [6]u32 = {0, 1, 2, 3, 4, 5}
    parts: [2]mo.Part = {{index_offset = 0, index_count = 3, color = {1, 0, 0, 1}}, {index_offset = 3, index_count = 3, color = {0, 0, 1, 1}}}
    pixels: [64 * 64 * 4]u8
    depth: [64 * 64]f32
    target: Target = {width = 64, height = 64, pixels = pixels[:], depth = depth[:]}
    camera: Camera = CAMERA_DEFAULT
    camera.yaw, camera.pitch = 0, 0
    lo, hi := mo.MeshBounds(vertices[:])
    CameraFrame(&camera, lo, hi)
    scratch: [6]Projected
    RenderParts(&target, camera, {smooth = true}, vertices[:], indices[:], parts[:], scratch[:])
    // a pixel inside each triangle: the left one is red, the right one blue
    left: int = (44 * 64 + 12) * 4
    right: int = (44 * 64 + 52) * 4
    testing.expect(t, pixels[left] > pixels[left + 2], "the first part is red")
    testing.expect(t, pixels[right + 2] > pixels[right], "the second part is blue")
}

@(test)
TextureDecodeTest :: proc(t: ^testing.T) {
    png, err := base64.decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==", allocator = context.allocator)
    testing.expect(t, err == nil)
    defer delete(png)
    texture, ok := TextureDecode(png, context.allocator)
    defer TextureDestroy(&texture, context.allocator)
    testing.expect(t, ok)
    testing.expect_value(t, texture.width, 1)
    testing.expect_value(t, texture.height, 1)
    testing.expect_value(t, len(texture.pixels), 4)
    _, not_an_image := TextureDecode({1, 2, 3, 4, 5, 6, 7, 8, 9}, context.allocator)
    testing.expect(t, !not_an_image, "garbage is refused")
}

@(test)
TexturedRenderTest :: proc(t: ^testing.T) {
    // a quad whose texture is red on the left half and blue on the right half
    vertices: [4]mo.Vertex = {
        {position = {-1, -1, 0}, normal = {0, 0, 1}, uv = {0, 1}}, {position = {1, -1, 0}, normal = {0, 0, 1}, uv = {1, 1}},
        {position = {1, 1, 0}, normal = {0, 0, 1}, uv = {1, 0}}, {position = {-1, 1, 0}, normal = {0, 0, 1}, uv = {0, 0}},
    }
    indices: [6]u32 = {0, 1, 2, 0, 2, 3}
    parts: [1]mo.Part = {{index_offset = 0, index_count = 6, color = {1, 1, 1, 1}, image = 1}}
    texels: [8 * 4]u8
    for i in 0 ..< 8 { texels[i * 4], texels[i * 4 + 2], texels[i * 4 + 3] = (255 if i < 4 else 0), (0 if i < 4 else 255), 255 }
    textures: [1]Texture = {{width = 8, height = 1, pixels = texels[:]}}
    pixels: [64 * 64 * 4]u8
    depth: [64 * 64]f32
    target: Target = {width = 64, height = 64, pixels = pixels[:], depth = depth[:]}
    camera: Camera = CAMERA_DEFAULT
    camera.yaw, camera.pitch = 0, 0
    lo, hi := mo.MeshBounds(vertices[:])
    CameraFrame(&camera, lo, hi)
    scratch: [4]Projected
    RenderParts(&target, camera, {}, vertices[:], indices[:], parts[:], scratch[:], textures[:])
    left: int = (32 * 64 + 24) * 4
    right: int = (32 * 64 + 40) * 4
    testing.expect(t, pixels[left] > 60 && pixels[left + 2] == 0, "the left half is red")
    testing.expect(t, pixels[right + 2] > 60 && pixels[right] == 0, "the right half is blue")
}

@(test)
TextureSampleTest :: proc(t: ^testing.T) {
    // 2 x 1: black then white; between the two centres the value is mixed, outside it wraps
    pixels: [8]u8 = {0, 0, 0, 255, 255, 255, 255, 255}
    texture: Texture = {width = 2, height = 1, pixels = pixels[:]}
    testing.expect_value(t, textureSample(texture, {0.25, 0.5}), [3]f32{0, 0, 0})
    testing.expect_value(t, textureSample(texture, {0.75, 0.5}), [3]f32{255, 255, 255})
    middle := textureSample(texture, {0.5, 0.5})
    testing.expect(t, abs(middle.r - 127.5) < 0.01)
    wrapped := textureSample(texture, {1.25, 0.5})
    testing.expect_value(t, wrapped, [3]f32{0, 0, 0})
    negative := textureSample(texture, {-0.25, 0.5})
    testing.expect_value(t, negative, [3]f32{255, 255, 255})
}
@(test)
TextureLevelsTest :: proc(t: ^testing.T) {
    // 4 x 4 with every other texel white: the smaller levels are the grey average
    pixels: [4 * 4 * 4]u8
    for i in 0 ..< 16 {
        v: u8 = 255 if (i % 4 + i / 4) % 2 == 0 else 0
        pixels[i * 4], pixels[i * 4 + 1], pixels[i * 4 + 2], pixels[i * 4 + 3] = v, v, v, 255
    }
    texture: Texture = {width = 4, height = 4, pixels = pixels[:]}
    TextureBuildLevels(&texture, context.allocator)
    defer { delete(texture.levels); delete(texture.level_data) }
    testing.expect_value(t, len(texture.levels), 2)
    testing.expect_value(t, texture.levels[0].width, 2)
    testing.expect_value(t, texture.levels[1].width, 1)
    testing.expect_value(t, texture.levels[1].pixels[0], 128)
    // level 0 keeps the checker, level 1 and above are grey
    sharp := textureSampleLod(texture, {0.125, 0.125}, 0)
    testing.expect_value(t, sharp.r, 255)
    grey := textureSampleLod(texture, {0.125, 0.125}, 1)
    testing.expect(t, abs(grey.r - 128) < 1)
    // between two levels it blends, beyond the last it stays on it
    half := textureSampleLod(texture, {0.125, 0.125}, 0.5)
    testing.expect(t, half.r > 128 && half.r < 255)
    testing.expect(t, abs(textureSampleLod(texture, {0.3, 0.7}, 9).r - 128) < 1)
    // a texture made by hand without levels ignores the level of detail
    plain: Texture = {width = 4, height = 4, pixels = pixels[:]}
    testing.expect_value(t, textureSampleLod(plain, {0.125, 0.125}, 3).r, 255)
}

@(test)
TriangleLodTest :: proc(t: ^testing.T) {
    texture: Texture = {width = 256, height = 256}
    // the whole texture on 256 x 256 pixels is level 0, on 64 x 64 pixels it is two levels smaller
    full := triangleLod(texture, {0, 0}, {1, 0}, {0, 1}, 256 * 256)
    testing.expect(t, abs(full) < 0.01)
    small := triangleLod(texture, {0, 0}, {1, 0}, {0, 1}, 64 * 64)
    testing.expect(t, abs(small - 2) < 0.01)
    testing.expect_value(t, triangleLod(texture, {0, 0}, {0, 0}, {0, 0}, 100), 0)
}
@(test)
NormalMapTest :: proc(t: ^testing.T) {
    // a flat quad facing the camera; its normal map tilts the normal toward the light (the light comes from the left) on the left half and away on the right half
    vertices: [4]mo.Vertex = {
        {position = {-1, -1, 0}, normal = {0, 0, 1}, uv = {0, 1}}, {position = {1, -1, 0}, normal = {0, 0, 1}, uv = {1, 1}},
        {position = {1, 1, 0}, normal = {0, 0, 1}, uv = {1, 0}}, {position = {-1, 1, 0}, normal = {0, 0, 1}, uv = {0, 0}},
    }
    indices: [6]u32 = {0, 1, 2, 0, 2, 3}
    texels: [8 * 4]u8
    for i in 0 ..< 8 {
        // x = -0.7 on the left (r = 38), +0.7 on the right (r = 217), y = 0, z = 0.71 (b = 218)
        texels[i * 4], texels[i * 4 + 1], texels[i * 4 + 2], texels[i * 4 + 3] = (38 if i < 4 else 217), 128, 218, 255
    }
    textures: [1]Texture = {{width = 8, height = 1, pixels = texels[:]}}
    parts: [1]mo.Part = {{index_offset = 0, index_count = 6, color = {1, 1, 1, 1}}}
    parts[0].maps[.Normal] = 1
    pixels: [64 * 64 * 4]u8
    depth: [64 * 64]f32
    target: Target = {width = 64, height = 64, pixels = pixels[:], depth = depth[:]}
    camera: Camera = CAMERA_DEFAULT
    camera.yaw, camera.pitch = 0, 0
    lo, hi := mo.MeshBounds(vertices[:])
    CameraFrame(&camera, lo, hi)
    scratch: [4]Projected
    left: int = (32 * 64 + 24) * 4
    right: int = (32 * 64 + 40) * 4

    RenderParts(&target, camera, {smooth = true}, vertices[:], indices[:], parts[:], scratch[:], textures[:])
    flat_left, flat_right := pixels[left], pixels[right]
    testing.expect_value(t, flat_left, flat_right)

    RenderParts(&target, camera, {smooth = true, normal_map = true}, vertices[:], indices[:], parts[:], scratch[:], textures[:])
    testing.expect(t, pixels[left] > pixels[right] + 20, "the half tilted toward the light is brighter")

    // the same with the frames of the vertices added up
    tangents: [4][2]Vec3
    RenderParts(&target, camera, {smooth = true, normal_map = true}, vertices[:], indices[:], parts[:], scratch[:], textures[:], tangents[:])
    testing.expect(t, pixels[left] > pixels[right] + 20, "also with the frames of the vertices")
    testing.expect(t, tangents[0][0].x > 0 && abs(tangents[0][1].y) > 0, "a frame was made for the vertex")
}

@(test)
BendNormalTest :: proc(t: ^testing.T) {
    n: Vec3 = {0, 0, 1}
    // a flat texel (0.5, 0.5, 1) leaves the normal as it is
    flat := bendNormal(n, {1, 0, 0}, {0, 1, 0}, {127.5, 127.5, 255}, 1)
    testing.expect(t, abs(flat.z - 1) < 1e-3)
    // green up bends toward the bitangent, red toward the tangent
    up := bendNormal(n, {1, 0, 0}, {0, 1, 0}, {127.5, 255, 127.5}, 1)
    testing.expect(t, up.y > 0.9)
    right := bendNormal(n, {1, 0, 0}, {0, 1, 0}, {255, 127.5, 127.5}, 1)
    testing.expect(t, right.x > 0.9)
    // a mirrored bitangent keeps the side that the uvs give
    mirrored := bendNormal(n, {1, 0, 0}, {0, -1, 0}, {127.5, 255, 127.5}, 1)
    testing.expect(t, mirrored.y < -0.9)
}