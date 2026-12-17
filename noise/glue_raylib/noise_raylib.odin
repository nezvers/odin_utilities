package noise_raylib

// Glue for raylib: runs the GLSL of `NoiseGlsl` on the graphics card and reads the values back (`NoiseGpuRender`), so a picture of a tree is made without the CPU evaluating it. The core does not
// know this package.

import "core:c"
import rl "vendor:raylib"
import noise ".."

// A shader of the generated source; the window of raylib has to exist
NoiseGpuLoad :: proc(source: string) -> rl.Shader {
    text: cstring = cstring(raw_data(source))    // NoiseGlsl text is written into a buffer that is longer than the text: make sure of the terminator
    return rl.LoadShaderFromMemory(nil, text)
}

// Renders `width` x `height` samples of the shader into `out` (row y at out[y * width]): pixel (x, y) is at offset + (x, y) * step. The shader is of a tree for 2, 3 (z = 0) or 4 axes.
NoiseGpuRender :: proc(shader: rl.Shader, out: []f32, width, height: int, offset, step: [2]f32, seed: i32, zw: [2]f32 = {}) {
    assert(len(out) >= width * height)
    target: rl.RenderTexture2D = rl.LoadRenderTexture(c.int(width), c.int(height))
    defer rl.UnloadRenderTexture(target)
    offset_value, step_value, seed_value, zw_value := offset, step, seed, zw
    rl.SetShaderValue(shader, rl.GetShaderLocation(shader, "u_zw"), &zw_value, .VEC2)
    rl.SetShaderValue(shader, rl.GetShaderLocation(shader, "u_offset"), &offset_value, .VEC2)
    rl.SetShaderValue(shader, rl.GetShaderLocation(shader, "u_step"), &step_value, .VEC2)
    rl.SetShaderValue(shader, rl.GetShaderLocation(shader, "u_seed"), &seed_value, .INT)
    rl.BeginTextureMode(target)
    rl.ClearBackground(rl.BLACK)
    rl.BeginShaderMode(shader)
    rl.DrawRectangle(0, 0, c.int(width), c.int(height), rl.WHITE)
    rl.EndShaderMode()
    rl.EndTextureMode()
    // the readback has the bottom row of the framebuffer first, which is the row y = 0 of the shader
    image: rl.Image = rl.LoadImageFromTexture(target.texture)
    defer rl.UnloadImage(image)
    bytes: [^]u8 = cast([^]u8)image.data
    for i in 0 ..< width * height {
        out[i] = noise.NoiseUnpack(bytes[i * 4], bytes[i * 4 + 1], bytes[i * 4 + 2])
    }
}

@(private="file")
cache_source: [65536]u8
@(private="file")
cache_length: int
@(private="file")
cache_shader: rl.Shader

// What a demo of the library asks for the GPU: the shader of `source` (made again only when the text changes) rendered into `out`. False when the source does not compile.
NoiseGpuRenderSource :: proc(source: string, width, height: int, offset, step: [2]f32, seed: i32, out: []f32, zw: [2]f32) -> bool {
    if len(source) >= len(cache_source) { return false }
    if cache_length == 0 || string(cache_source[:cache_length]) != source {
        if cache_length != 0 { rl.UnloadShader(cache_shader) }
        copy(cache_source[:], source)
        cache_source[len(source)] = 0
        cache_length = len(source)
        cache_shader = NoiseGpuLoad(string(cache_source[:len(source)]))
    }
    if !rl.IsShaderValid(cache_shader) { return false }
    NoiseGpuRender(cache_shader, out, width, height, offset, step, seed, zw)
    return true
}

// Like `NoiseGpuRender` for a shader of `GlslFlavor.FLOAT_TARGET`: the value is a 32 bit float of a float render target, not packed (no limit of -8 .. 8, no rounding to 24 bits).
NoiseGpuRenderFloat :: proc(shader: rl.Shader, out: []f32, width, height: int, offset, step: [2]f32, seed: i32, zw: [2]f32) {
    assert(len(out) >= width * height)
    target: rl.RenderTexture2D = rl.LoadRenderTextureEx(c.int(width), c.int(height), .UNCOMPRESSED_R32G32B32A32)
    defer rl.UnloadRenderTexture(target)
    offset_value, step_value, seed_value, zw_value := offset, step, seed, zw
    rl.SetShaderValue(shader, rl.GetShaderLocation(shader, "u_zw"), &zw_value, .VEC2)
    rl.SetShaderValue(shader, rl.GetShaderLocation(shader, "u_offset"), &offset_value, .VEC2)
    rl.SetShaderValue(shader, rl.GetShaderLocation(shader, "u_step"), &step_value, .VEC2)
    rl.SetShaderValue(shader, rl.GetShaderLocation(shader, "u_seed"), &seed_value, .INT)
    rl.BeginTextureMode(target)
    rl.ClearBackground(rl.BLACK)
    rl.BeginShaderMode(shader)
    rl.DrawRectangle(0, 0, c.int(width), c.int(height), rl.WHITE)
    rl.EndShaderMode()
    rl.EndTextureMode()
    image: rl.Image = rl.LoadImageFromTexture(target.texture)
    defer rl.UnloadImage(image)
    assert(image.format == .UNCOMPRESSED_R32G32B32A32)
    values: [^]f32 = cast([^]f32)image.data
    for i in 0 ..< width * height { out[i] = values[i * 4] }
}

// `NoiseGpuRenderSource` for the float target
NoiseGpuRenderFloatSource :: proc(source: string, width, height: int, offset, step: [2]f32, seed: i32, out: []f32, zw: [2]f32) -> bool {
    if len(source) >= len(cache_source) { return false }
    if cache_length == 0 || string(cache_source[:cache_length]) != source {
        if cache_length != 0 { rl.UnloadShader(cache_shader) }
        copy(cache_source[:], source)
        cache_source[len(source)] = 0
        cache_length = len(source)
        cache_shader = NoiseGpuLoad(string(cache_source[:len(source)]))
    }
    if !rl.IsShaderValid(cache_shader) { return false }
    NoiseGpuRenderFloat(cache_shader, out, width, height, offset, step, seed, zw)
    return true
}
