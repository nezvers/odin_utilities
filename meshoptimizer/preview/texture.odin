package meshopt_preview

// Textures for the preview: PNG and JPEG bytes decoded once into RGBA 8 bit, sampled with the uvs of the mesh (nearest, repeating).

import "base:runtime"
import "core:image"
import "core:image/jpeg"
import "core:image/png"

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

// The color at a uv (repeating, v down as in glTF)
textureSample :: proc(texture: Texture, uv: [2]f32) -> [3]f32 {
    u: f32 = uv.x - f32(int(uv.x)) if uv.x >= 0 else 1 - (-uv.x - f32(int(-uv.x)))
    v: f32 = uv.y - f32(int(uv.y)) if uv.y >= 0 else 1 - (-uv.y - f32(int(-uv.y)))
    x: int = min(int(u * f32(texture.width)), texture.width - 1)
    y: int = min(int(v * f32(texture.height)), texture.height - 1)
    i: int = (y * texture.width + x) * 4
    return {f32(texture.pixels[i]), f32(texture.pixels[i + 1]), f32(texture.pixels[i + 2])}
}
