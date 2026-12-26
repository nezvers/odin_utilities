package render_raylib

// A render texture that a drawer keeps and draws into: made again only when the size changes, read back into the caller's buffer top row first
// (GL keeps a render texture upside down). The same calls as glue_karl2d's `RenderTarget`. On the desktop the read goes straight from the
// framebuffer into the caller's buffer and the rows are turned in place; on the web raylib's `LoadImageFromTexture` reads (it allocates).
//
//     target: RenderTarget
//     if TargetFit(&target, width, height) {
//         rl.BeginTextureMode(target.texture) ; ... ; rl.EndTextureMode()
//         TargetRead(&target, pixels)
//     }

import rl "vendor:raylib"

RenderTarget :: struct {
    texture: rl.RenderTexture2D,
    size:    [2]int,
}

// Makes the render texture when there is none or its size is not `width` x `height`. False when GL gave none.
TargetFit :: proc(t: ^RenderTarget, width, height: int) -> bool {
    assert(width > 0 && height > 0)
    if t.texture.id != 0 && t.size == {width, height} { return true }
    TargetUnload(t)
    t.texture = rl.LoadRenderTexture(i32(width), i32(height))
    if t.texture.id == 0 { return false }
    t.size = {width, height}
    return true
}

TargetUnload :: proc(t: ^RenderTarget) {
    if t.texture.id != 0 { rl.UnloadRenderTexture(t.texture) }
    t^ = {}
}

// Copies the picture (RGBA 8 bits, top row first, width * height * 4) into `pixels`; `opaque` sets every alpha to 255 (a blend that kept the
// target's alpha as it came out). Call outside BeginTextureMode. False without a texture or with a short buffer.
TargetRead :: proc(t: ^RenderTarget, pixels: []u8, opaque: bool = false) -> bool {
    width, height: int = t.size.x, t.size.y
    if t.texture.id == 0 || len(pixels) < width * height * 4 { return false }
    row: int = width * 4
    if framebufferRead(t.texture.id, 0, 0, width, height, pixels) {
        // bottom row first from GL: swap the rows in place, through a small piece of the stack
        piece: [1024]u8
        for y in 0 ..< height / 2 {
            top: []u8 = pixels[y * row:][:row]
            bottom: []u8 = pixels[(height - 1 - y) * row:][:row]
            for at := 0; at < row; at += len(piece) {
                n: int = min(len(piece), row - at)
                copy(piece[:n], top[at:][:n])
                copy(top[at:][:n], bottom[at:][:n])
                copy(bottom[at:][:n], piece[:n])
            }
        }
    } else {
        image: rl.Image = rl.LoadImageFromTexture(t.texture.texture)
        defer rl.UnloadImage(image)
        if image.data == nil { return false }
        source: [^]u8 = cast([^]u8)image.data
        for y in 0 ..< height { copy(pixels[y * row:][:row], source[(height - 1 - y) * row:][:row]) }
    }
    if opaque {
        for i in 0 ..< width * height { pixels[i * 4 + 3] = 255 }
    }
    return true
}

// The pixel at `x`, `y` (row 0 on top) of the picture, for a probe such as a depth at the mouse. False without a texture or outside it.
TargetReadPixel :: proc(t: ^RenderTarget, x, y: int) -> (pixel: [4]u8, ok: bool) {
    if t.texture.id == 0 || x < 0 || y < 0 || x >= t.size.x || y >= t.size.y { return }
    if framebufferRead(t.texture.id, x, t.size.y - 1 - y, 1, 1, pixel[:]) { return pixel, true }
    image: rl.Image = rl.LoadImageFromTexture(t.texture.texture)
    defer rl.UnloadImage(image)
    if image.data == nil { return }
    source: [^]u8 = cast([^]u8)image.data
    at: int = ((t.size.y - 1 - y) * t.size.x + x) * 4
    return {source[at], source[at + 1], source[at + 2], source[at + 3]}, true
}
