#+build !js
package gpu_particles_raylib

// The sorted draw reads the ring's vertex buffer as a GL texture buffer; rlgl does not wrap those, so the GL entry points come through
// raylib's loader (vendor:OpenGL, which imports core:os: the web build has texture_buffers_js.odin, and GLSL 3.30 does not run there anyway).

import rlgl "vendor:raylib/rlgl"
import gl "vendor:OpenGL"

// Loaded once; the functions are the same for every context. gl.TexBuffer itself is a wrapper and never nil (checking it crashed on the
// first call): the pointer behind it is what gets loaded.
@(private = "file")
gl_loaded: bool

// Views of `ring` (eight RGBA32F texels a particle) and `order` (R32F) for texelFetch. False when the driver's texture buffers are too
// small for `slots` particles.
@(private)
textureBuffersMake :: proc(ring, order: u32, slots: int) -> (ring_view, order_view: u32, ok: bool) {
    if !gl_loaded {
        gl.load_up_to(3, 3, proc(p: rawptr, name: cstring) { (^rawptr)(p)^ = rlgl.GetProcAddress(name) })
        gl_loaded = true
    }
    largest: i32
    gl.GetIntegerv(gl.MAX_TEXTURE_BUFFER_SIZE, &largest)
    if int(largest) < slots * 8 {
        return 0, 0, false
    }
    views: [2]u32
    gl.GenTextures(2, &views[0])
    gl.BindTexture(gl.TEXTURE_BUFFER, views[0])
    gl.TexBuffer(gl.TEXTURE_BUFFER, gl.RGBA32F, ring)
    gl.BindTexture(gl.TEXTURE_BUFFER, views[1])
    gl.TexBuffer(gl.TEXTURE_BUFFER, gl.R32F, order)
    gl.BindTexture(gl.TEXTURE_BUFFER, 0)
    return views[0], views[1], true
}

@(private)
textureBuffersDelete :: proc(ring_view, order_view: u32) {
    views: [2]u32 = {ring_view, order_view}
    gl.DeleteTextures(2, &views[0])
}

// Binds the views to units 2 and 3 (0, 0 unbinds them) and leaves unit 0 active, as rlgl expects
@(private)
textureBuffersBind :: proc(ring_view, order_view: u32) {
    gl.ActiveTexture(gl.TEXTURE2)
    gl.BindTexture(gl.TEXTURE_BUFFER, ring_view)
    gl.ActiveTexture(gl.TEXTURE3)
    gl.BindTexture(gl.TEXTURE_BUFFER, order_view)
    gl.ActiveTexture(gl.TEXTURE0)
}
