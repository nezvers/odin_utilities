package meshopt_preview

// Textures for the preview: PNG and JPEG bytes decoded once into RGBA 8 bit, sampled with the uvs of the mesh (bilinear, repeating).

import "base:runtime"
import "core:image"
import "core:image/jpeg"
import "core:image/png"
import "core:math"

Texture :: struct {
    width, height: int,
    pixels:        []u8,     // RGBA, width * height * 4
}

// Decodes a PNG or JPEG file. False for other formats or more than 8 bits per channel (the part is then painted with its color factor). `allocator` holds the pixels.
TextureDecode :: proc(data: []u8, allocator: runtime.Allocator) -> (texture: Texture, ok: bool) {
    img: ^image.Image
    err: image.Error
    if len(data) > 8 && data[0] == 0x89 && data[1] == 'P' {
        img, err = png.load_from_bytes(data, {.alpha_add_if_missing}, context.temp_allocator)
    } else {
        img, err = jpeg.load_from_bytes(data, {.alpha_add_if_missing}, context.temp_allocator)
    }
    if err != nil || img == nil || img.depth != 8 || img.width <= 0 || img.height <= 0 || img.channels < 1 || img.channels > 4 { return }
    source: []u8 = img.pixels[:]
    count: int = img.width * img.height
    if len(source) < count * img.channels { return }
    pixels, make_err := make([]u8, count * 4, allocator)
    if make_err != nil { return }
    for i in 0 ..< count {
        p: []u8 = source[i * img.channels:][:img.channels]
        switch img.channels {
        case 1: pixels[i * 4], pixels[i * 4 + 1], pixels[i * 4 + 2], pixels[i * 4 + 3] = p[0], p[0], p[0], 255
        case 2: pixels[i * 4], pixels[i * 4 + 1], pixels[i * 4 + 2], pixels[i * 4 + 3] = p[0], p[0], p[0], p[1]
        case 3: pixels[i * 4], pixels[i * 4 + 1], pixels[i * 4 + 2], pixels[i * 4 + 3] = p[0], p[1], p[2], 255
        case: pixels[i * 4], pixels[i * 4 + 1], pixels[i * 4 + 2], pixels[i * 4 + 3] = p[0], p[1], p[2], p[3]
        }
    }
    return {width = img.width, height = img.height, pixels = pixels}, true
}

TextureDestroy :: proc(texture: ^Texture, allocator: runtime.Allocator) {
    delete(texture.pixels, allocator)
    texture^ = {}
}

// The color at a uv: bilinear between the four nearest texels, repeating (v down as in glTF). Without mipmaps a far away texture still shimmers, but no longer shows blocks.
textureSample :: proc(texture: Texture, uv: [2]f32) -> [3]f32 {
    fx: f32 = uv.x * f32(texture.width) - 0.5
    fy: f32 = uv.y * f32(texture.height) - 0.5
    x0f, y0f: f32 = math.floor(fx), math.floor(fy)
    tx, ty: f32 = fx - x0f, fy - y0f
    wrap :: proc(i: int, size: int) -> int { return ((i % size) + size) % size }
    x0, y0: int = wrap(int(x0f), texture.width), wrap(int(y0f), texture.height)
    x1, y1: int = wrap(x0 + 1, texture.width), wrap(y0 + 1, texture.height)
    texel :: proc(texture: Texture, x, y, channel: int) -> f32 { return f32(texture.pixels[(y * texture.width + x) * 4 + channel]) }
    result: [3]f32
    for c in 0 ..< 3 {
        top: f32 = texel(texture, x0, y0, c) * (1 - tx) + texel(texture, x1, y0, c) * tx
        bottom: f32 = texel(texture, x0, y1, c) * (1 - tx) + texel(texture, x1, y1, c) * tx
        result[c] = top * (1 - ty) + bottom * ty
    }
    return result
}