package render_texture

// Textures for renderers: PNG and JPEG bytes decoded once into RGBA 8 bit, sampled with the uvs of the mesh (trilinear over a chain of smaller levels by default, or the nearest texel of the full size texture for a retro look, repeating).

import "base:runtime"
import "core:image"
import "core:image/jpeg"
import "core:image/png"
import "core:math"

// How a texture is read: Smooth is bilinear inside a level and trilinear between levels, Nearest takes the one texel under the uv of the full size texture (square pixels, no blur, no smaller levels)
Filter :: enum {
    Smooth,
    Nearest,
}

Texture :: struct {
    filter:        Filter,
    width, height: int,
    pixels:        []u8,     // RGBA, width * height * 4
    // the smaller levels (each half the size down to 1 x 1), what a far away or small triangle samples; empty: only the level above (a texture made by hand)
    levels:        []Level,
    level_data:    []u8,     // the pixels of all levels in one allocation
}

Level :: struct {
    width, height: int,
    pixels:        []u8,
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
    texture = {width = img.width, height = img.height, pixels = pixels}
    TextureBuildLevels(&texture, allocator)
    return texture, true
}

// Makes the chain of smaller levels by averaging 2 x 2 texels (an odd size rounds down, the last row or column is counted twice).
TextureBuildLevels :: proc(texture: ^Texture, allocator: runtime.Allocator) {
    count: int
    total: int
    for w, h := texture.width, texture.height; w > 1 || h > 1; {
        w, h = max(w / 2, 1), max(h / 2, 1)
        count += 1
        total += w * h * 4
    }
    if count == 0 { return }
    texture.levels = make([]Level, count, allocator)
    texture.level_data = make([]u8, total, allocator)
    previous: Level = {width = texture.width, height = texture.height, pixels = texture.pixels}
    at: int
    for i in 0 ..< count {
        w, h: int = max(previous.width / 2, 1), max(previous.height / 2, 1)
        level: Level = {width = w, height = h, pixels = texture.level_data[at:][:w * h * 4]}
        at += w * h * 4
        for y in 0 ..< h {
            for x in 0 ..< w {
                x0, y0: int = min(x * 2, previous.width - 1), min(y * 2, previous.height - 1)
                x1, y1: int = min(x0 + 1, previous.width - 1), min(y0 + 1, previous.height - 1)
                for c in 0 ..< 4 {
                    sum: int = int(previous.pixels[(y0 * previous.width + x0) * 4 + c]) + int(previous.pixels[(y0 * previous.width + x1) * 4 + c])
                    sum += int(previous.pixels[(y1 * previous.width + x0) * 4 + c]) + int(previous.pixels[(y1 * previous.width + x1) * 4 + c])
                    level.pixels[(y * w + x) * 4 + c] = u8((sum + 2) / 4)
                }
            }
        }
        texture.levels[i] = level
        previous = level
    }
}

TextureDestroy :: proc(texture: ^Texture, allocator: runtime.Allocator) {
    delete(texture.pixels, allocator)
    delete(texture.levels, allocator)
    delete(texture.level_data, allocator)
    texture^ = {}
}

// The color at a uv from one level: bilinear between the four nearest texels, repeating (v down as in glTF)
levelSample :: proc(pixels: []u8, width, height: int, uv: [2]f32) -> [3]f32 {
    fx: f32 = uv.x * f32(width) - 0.5
    fy: f32 = uv.y * f32(height) - 0.5
    x0f, y0f: f32 = math.floor(fx), math.floor(fy)
    tx, ty: f32 = fx - x0f, fy - y0f
    wrap :: proc(i: int, size: int) -> int { return ((i % size) + size) % size }
    x0, y0: int = wrap(int(x0f), width), wrap(int(y0f), height)
    x1, y1: int = wrap(x0 + 1, width), wrap(y0 + 1, height)
    texel :: proc(pixels: []u8, width, x, y, channel: int) -> f32 { return f32(pixels[(y * width + x) * 4 + channel]) }
    result: [3]f32
    for c in 0 ..< 3 {
        top: f32 = texel(pixels, width, x0, y0, c) * (1 - tx) + texel(pixels, width, x1, y0, c) * tx
        bottom: f32 = texel(pixels, width, x0, y1, c) * (1 - tx) + texel(pixels, width, x1, y1, c) * tx
        result[c] = top * (1 - ty) + bottom * ty
    }
    return result
}

// The texel under a uv, repeating (v down as in glTF)
levelNearest :: proc(pixels: []u8, width, height: int, uv: [2]f32) -> [3]f32 {
    wrap :: proc(i: int, size: int) -> int { return ((i % size) + size) % size }
    x: int = wrap(int(math.floor(uv.x * f32(width))), width)
    y: int = wrap(int(math.floor(uv.y * f32(height))), height)
    at: int = (y * width + x) * 4
    return {f32(pixels[at]), f32(pixels[at + 1]), f32(pixels[at + 2])}
}

// The color at a uv, level of detail 0 (the full size texture)
TextureSample :: proc(texture: Texture, uv: [2]f32) -> [3]f32 {
    if texture.filter == .Nearest { return levelNearest(texture.pixels, texture.width, texture.height, uv) }
    return levelSample(texture.pixels, texture.width, texture.height, uv)
}

// The color at a uv with a level of detail: 0 is the full size texture, 1 the next smaller and so on, fractions blend two levels (trilinear). A texture without levels has only level 0.
TextureSampleLod :: proc(texture: Texture, uv: [2]f32, lod: f32) -> [3]f32 {
    if lod <= 0 || len(texture.levels) == 0 || texture.filter == .Nearest { return TextureSample(texture, uv) }
    top: f32 = f32(len(texture.levels))
    clamped: f32 = min(lod, top)
    lower: int = int(clamped)
    blend: f32 = clamped - f32(lower)
    near: [3]f32 = TextureSample(texture, uv) if lower == 0 else levelSample(texture.levels[lower - 1].pixels, texture.levels[lower - 1].width, texture.levels[lower - 1].height, uv)
    if blend == 0 || lower >= len(texture.levels) { return near }
    level: Level = texture.levels[lower]
    far: [3]f32 = levelSample(level.pixels, level.width, level.height, uv)
    return near * (1 - blend) + far * blend
}

// The level of detail of a pixel: the log2 of how many texels one pixel step covers, from how far the uv moves for a step right and a step down (the bigger of the two,
// so a surface seen at a steep angle is blurred along its long side rather than aliased)
TextureFootprintLod :: proc(texture: Texture, uv_dx, uv_dy: [2]f32) -> f32 {
    size: [2]f32 = {f32(texture.width), f32(texture.height)}
    along_x: [2]f32 = uv_dx * size
    along_y: [2]f32 = uv_dy * size
    texels: f32 = max(math.sqrt(along_x.x * along_x.x + along_x.y * along_x.y), math.sqrt(along_y.x * along_y.x + along_y.y * along_y.y))
    if texels <= 1 { return 0 }
    return math.log2(texels)
}
