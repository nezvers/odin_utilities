#+build js
package gpu_particles_raylib

// WebGL has no texture buffers (and the particle shader is GLSL 3.30): the drawer does not start on the web (see texture_buffers.odin)

@(private)
textureBuffersMake :: proc(ring, order: u32, slots: int) -> (ring_view, order_view: u32, ok: bool) {
    return 0, 0, false
}

@(private)
textureBuffersDelete :: proc(ring_view, order_view: u32) {}

@(private)
textureBuffersBind :: proc(ring_view, order_view: u32) {}
