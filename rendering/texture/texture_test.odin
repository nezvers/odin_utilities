#+build !js
package render_texture

import "core:encoding/base64"
import "core:testing"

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
TextureSampleTest :: proc(t: ^testing.T) {
    // 2 x 1: black then white; between the two centres the value is mixed, outside it wraps
    pixels: [8]u8 = {0, 0, 0, 255, 255, 255, 255, 255}
    texture: Texture = {width = 2, height = 1, pixels = pixels[:]}
    testing.expect_value(t, TextureSample(texture, {0.25, 0.5}), [3]f32{0, 0, 0})
    testing.expect_value(t, TextureSample(texture, {0.75, 0.5}), [3]f32{255, 255, 255})
    middle := TextureSample(texture, {0.5, 0.5})
    testing.expect(t, abs(middle.r - 127.5) < 0.01)
    wrapped := TextureSample(texture, {1.25, 0.5})
    testing.expect_value(t, wrapped, [3]f32{0, 0, 0})
    negative := TextureSample(texture, {-0.25, 0.5})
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
    sharp := TextureSampleLod(texture, {0.125, 0.125}, 0)
    testing.expect_value(t, sharp.r, 255)
    grey := TextureSampleLod(texture, {0.125, 0.125}, 1)
    testing.expect(t, abs(grey.r - 128) < 1)
    // between two levels it blends, beyond the last it stays on it
    half := TextureSampleLod(texture, {0.125, 0.125}, 0.5)
    testing.expect(t, half.r > 128 && half.r < 255)
    testing.expect(t, abs(TextureSampleLod(texture, {0.3, 0.7}, 9).r - 128) < 1)
    // a texture made by hand without levels ignores the level of detail
    plain: Texture = {width = 4, height = 4, pixels = pixels[:]}
    testing.expect_value(t, TextureSampleLod(plain, {0.125, 0.125}, 3).r, 255)
}

@(test)
FootprintLodTest :: proc(t: ^testing.T) {
    texture: Texture = {width = 256, height = 256}
    // one pixel step that covers one texel is level 0, four texels two levels up
    testing.expect(t, abs(TextureFootprintLod(texture, {1.0 / 256, 0}, {0, 1.0 / 256})) < 0.01)
    testing.expect(t, abs(TextureFootprintLod(texture, {4.0 / 256, 0}, {0, 1.0 / 256}) - 2) < 0.01)
    // the longer side counts (a steep surface), and a step that is smaller than a texel is level 0
    testing.expect(t, abs(TextureFootprintLod(texture, {1.0 / 256, 0}, {0, 8.0 / 256}) - 3) < 0.01)
    testing.expect_value(t, TextureFootprintLod(texture, {0, 0}, {0, 0}), 0)
}

@(test)
TextureNearestTest :: proc(t: ^testing.T) {
    pixels: [8]u8 = {0, 0, 0, 255, 255, 255, 255, 255}
    texture: Texture = {width = 2, height = 1, pixels = pixels[:]}
    smooth: [3]f32 = TextureSample(texture, {0.5, 0.5})
    testing.expect(t, smooth.x > 100 && smooth.x < 160, "smooth mixes the two texels at the edge between them")
    texture.filter = .Nearest
    testing.expect_value(t, TextureSample(texture, {0.49, 0.5}), [3]f32{0, 0, 0})
    testing.expect_value(t, TextureSample(texture, {0.51, 0.5}), [3]f32{255, 255, 255})
    testing.expect_value(t, TextureSample(texture, {1.25, 0.5}), [3]f32{0, 0, 0})
    testing.expect_value(t, TextureSample(texture, {-0.25, 0.5}), [3]f32{255, 255, 255})
    testing.expect_value(t, TextureSampleLod(texture, {0.51, 0.5}, 3), [3]f32{255, 255, 255})
}
