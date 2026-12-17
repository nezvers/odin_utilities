package noise_karl2d

// Glue for Karl2D: draws the picture of a generated shader (`GlslFlavor.IMAGE_KARL2D`) straight onto the screen. Karl2D can not read a picture back, so there is no comparison with the CPU here
// (raylib has it, see `glue_raylib`); the picture is the proof by eye. The core does not know this package.

import "../../karl2d"
import "core:fmt"

@(private="file")
cache_source: [65536]u8
@(private="file")
cache_length: int
@(private="file")
cache_shader: karl2d.Shader
@(private="file")
cache_ok: bool
@(private="file")
white: karl2d.Texture
@(private="file")
white_made: bool

// Draws `rect` (x, y, width, height) with the shader of `source`: pixel (x, y) of the rectangle is at offset + (x, y) * step, shown grey between range[0] and range[1]. The shader is made again only
// when the text changes. False when it does not compile (the reasons are logged by Karl2D).
NoiseGpuDraw :: proc(source: string, rect: [4]f32, offset, step: [2]f32, seed: i32, zw, range: [2]f32) -> bool {
    if len(source) >= len(cache_source) { return false }
    if cache_length == 0 || string(cache_source[:cache_length]) != source {
        if cache_ok { karl2d.destroy_shader(cache_shader) }
        copy(cache_source[:], source)
        cache_length = len(source)
        compiled, errors, ok := karl2d.compile_shader_from_bytes(karl2d.DEFAULT_VERTEX_SHADER, transmute([]u8)source, context.temp_allocator)
        cache_ok = false
        if ok {
            shader, _, loaded := karl2d.load_shader(compiled)
            cache_shader, cache_ok = shader, loaded
        } else {
            fmt.eprintln(karl2d.format_shader_compile_errors(errors, "noise shader"))
        }
    }
    if !cache_ok { return false }
    if !white_made {
        white_made = true
        pixels: [4 * 4]u8 = 255
        white = karl2d.load_texture_from_bytes_raw(pixels[:], 2, 2, .RGBA_8_Norm)
    }
    size: [2]f32 = {rect[2], rect[3]}
    seed_value: f32 = f32(seed)
    karl2d.set_shader_constant(cache_shader, cache_shader.constant_lookup["u_offset"], offset)
    karl2d.set_shader_constant(cache_shader, cache_shader.constant_lookup["u_step"], step)
    karl2d.set_shader_constant(cache_shader, cache_shader.constant_lookup["u_zw"], zw)
    karl2d.set_shader_constant(cache_shader, cache_shader.constant_lookup["u_size"], size)
    karl2d.set_shader_constant(cache_shader, cache_shader.constant_lookup["u_range"], range)
    karl2d.set_shader_constant(cache_shader, cache_shader.constant_lookup["u_seed"], seed_value)
    karl2d.set_shader(cache_shader)
    karl2d.draw_texture_fit(white, {0, 0, 2, 2}, {rect[0], rect[1], rect[2], rect[3]})
    karl2d.set_shader(nil)
    return true
}

// Called when the window is going away
NoiseGpuFree :: proc() {
    if cache_ok { karl2d.destroy_shader(cache_shader) }
    cache_ok, cache_length = false, 0
}
