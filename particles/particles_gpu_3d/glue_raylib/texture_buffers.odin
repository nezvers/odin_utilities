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

// GPU time of the particle draws: GL_TIME_ELAPSED queries (core since 3.3) in a ring of GPU_TIMER_QUERIES, each read when the driver says
// its result is there (a few frames later) so the CPU never waits on the GPU. One query is active at a time (GL allows no nesting of
// TIME_ELAPSED): a draw is not timed while the oldest query of the ring is still unread.
GPU_TIMER_QUERIES :: 4

GpuTimer :: struct {
    queries: [GPU_TIMER_QUERIES]u32,
    pending: [GPU_TIMER_QUERIES]bool, // ended, result not read yet
    next:    int,                     // the query the next draw uses
    oldest:  int,                     // the first pending one, in the order they were ended
    last_ms: f32,
    ready:   bool,                    // last_ms holds a measured draw
}

@(private)
gpuTimerMake :: proc(t: ^GpuTimer) -> bool {
    t^ = {}
    gl.GenQueries(GPU_TIMER_QUERIES, &t.queries[0])
    return t.queries[0] != 0
}

@(private)
gpuTimerDelete :: proc(t: ^GpuTimer) {
    if t.queries[0] != 0 { gl.DeleteQueries(GPU_TIMER_QUERIES, &t.queries[0]) }
    t^ = {}
}

// False when the draw is not timed (the ring is full of unread queries)
@(private)
gpuTimerBegin :: proc(t: ^GpuTimer) -> bool {
    if t.queries[0] == 0 || t.pending[t.next] { return false }
    gl.BeginQuery(gl.TIME_ELAPSED, t.queries[t.next])
    return true
}

@(private)
gpuTimerEnd :: proc(t: ^GpuTimer) {
    gl.EndQuery(gl.TIME_ELAPSED)
    t.pending[t.next] = true
    t.next = (t.next + 1) % GPU_TIMER_QUERIES
}

// Reads every finished query in order; answers the newest measured time
@(private)
gpuTimerPoll :: proc(t: ^GpuTimer) -> (ms: f32, ok: bool) {
    for t.pending[t.oldest] {
        available: i32
        gl.GetQueryObjectiv(t.queries[t.oldest], gl.QUERY_RESULT_AVAILABLE, &available)
        if available == 0 { break }
        nanoseconds: u64
        gl.GetQueryObjectui64v(t.queries[t.oldest], gl.QUERY_RESULT, &nanoseconds)
        t.last_ms, t.ready = f32(f64(nanoseconds) / 1e6), true
        t.pending[t.oldest] = false
        t.oldest = (t.oldest + 1) % GPU_TIMER_QUERIES
    }
    return t.last_ms, t.ready
}
