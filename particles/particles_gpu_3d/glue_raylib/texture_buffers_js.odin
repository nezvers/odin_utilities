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

// WebGL 2 has no timer queries without an extension: no GPU time on the web
GpuTimer :: struct {}

@(private)
gpuTimerMake :: proc(t: ^GpuTimer) -> bool { return false }

@(private)
gpuTimerDelete :: proc(t: ^GpuTimer) {}

@(private)
gpuTimerBegin :: proc(t: ^GpuTimer) -> bool { return false }

@(private)
gpuTimerEnd :: proc(t: ^GpuTimer) {}

@(private)
gpuTimerPoll :: proc(t: ^GpuTimer) -> (ms: f32, ok: bool) { return 0, false }
