package render_karl2d

// A render texture that a drawer keeps and draws into: made again only when the size changes, read back into the caller's buffer top row first
// on every backend (the fork's `r3d_read_pixels_into`, no allocation). The same calls as glue_raylib's `RenderTarget`.
//
//     target: RenderTarget
//     if TargetFit(&target, width, height) {
//         k2.set_render_texture(target.texture) ; ... ; k2.set_render_texture(nil)
//         TargetRead(&target, pixels)
//     }

import k2 "../../karl2d"

RenderTarget :: struct {
    texture: k2.Render_Texture,
    size:    [2]int,
    format:  k2.Pixel_Format,
    samples: int,                   // 1, or multisampled: draws go into the samples and `TargetResolve` writes `texture.texture`
    cleared: bool,                  // cleared once since it was made: for a pass that writes every pixel at the same depth each frame
}

// Makes the render texture when there is none or its size, format or samples differ. The default is 8 bits a channel, as raylib's render
// textures: enough for a picture that is shown, and what blending is fast into. Karl2D's own default is RGBA32F, four times the bytes,
// and blending into it cost 8 times as much (particles_gpu_2d, 2026-12-29: 8 000 trimmed glints 2.99 ms against 0.37); name a float
// format for values outside 0..1 or for precision (depth, the AO terms). `samples` (1, 2, 4 or 8) over 1 makes it multisampled: resolve
// it with `TargetResolve` before its texture is read. False when the layer gave none.
TargetFit :: proc(t: ^RenderTarget, width, height: int, format: k2.Pixel_Format = .RGBA_8_Norm, samples: int = 1) -> bool {
    assert(width > 0 && height > 0)
    if t.texture.render_target != k2.RENDER_TARGET_NONE && t.size == {width, height} && t.format == format && t.samples == samples { return true }
    TargetUnload(t)
    texture, ok := k2.create_render_texture(width, height, format = format, samples = samples)
    if !ok || texture.render_target == k2.RENDER_TARGET_NONE { return false }
    t^ = {texture = texture, size = {width, height}, format = format, samples = samples}
    return true
}

// Writes the average of the samples of a multisampled target into its texture (nothing for a single sampled one); after its draws. The
// target of `k2.set_render_texture` stays bound (the fork since 42314a3; before it a GL or WebGL resolve inside an r3d scene sent the rest of
// the scene to the window)
TargetResolve :: proc(t: ^RenderTarget) {
    if t.samples > 1 && t.texture.render_target != k2.RENDER_TARGET_NONE { k2.resolve_render_texture(t.texture) }
}

TargetUnload :: proc(t: ^RenderTarget) {
    if t.texture.render_target != k2.RENDER_TARGET_NONE { k2.destroy_render_texture(t.texture) }
    t^ = {}
}

// Copies the picture (RGBA 8 bits, top row first, width * height * 4) into `pixels`; `opaque` sets every alpha to 255. Call after
// `k2.set_render_texture(nil)` or before it, the layer draws what is batched first. False without a texture or with a short buffer.
TargetRead :: proc(t: ^RenderTarget, pixels: []u8, opaque: bool = false) -> bool {
    if t.texture.render_target == k2.RENDER_TARGET_NONE || len(pixels) < t.size.x * t.size.y * 4 { return false }
    _, _, ok := k2.r3d_read_pixels_into(t.texture, pixels)
    if ok && opaque {
        for i in 0 ..< t.size.x * t.size.y { pixels[i * 4 + 3] = 255 }
    }
    return ok
}

// Waits until the GPU finished the work sent before: the layer has no finish call, so `probe` (a 1x1 target the caller keeps) is cleared and
// read back, which waits for everything queued ahead of it. For timing a draw, never in a frame that ships; leaves no render texture set.
GpuWait :: proc(probe: ^RenderTarget) -> bool {
    if !TargetFit(probe, 1, 1, .RGBA_8_Norm) { return false }
    k2.set_render_texture(probe.texture)
    k2.clear({0, 0, 0, 0})
    pixel: [4]u8
    ok: bool = TargetRead(probe, pixel[:])
    k2.set_render_texture(nil)
    return ok
}

// `GpuWait` for a tile based GPU: it defers the work of a target until something reads it, so a 1x1 target that is only cleared waits for
// nothing of the frame. Here the probe is drawn from `source` (the picture the frame ended in), so reading the probe waits for all of it.
GpuWaitFor :: proc(probe: ^RenderTarget, source: ^RenderTarget) -> bool {
    if source.texture.render_target == k2.RENDER_TARGET_NONE { return GpuWait(probe) }
    if !TargetFit(probe, 1, 1, .RGBA_8_Norm) { return false }
    k2.set_render_texture(probe.texture)
    k2.clear({0, 0, 0, 0})
    k2.draw_texture_fit(source.texture.texture, {0, 0, f32(source.size.x), f32(source.size.y)}, {0, 0, 1, 1})
    pixel: [4]u8
    ok: bool = TargetRead(probe, pixel[:])
    k2.set_render_texture(nil)
    return ok
}
