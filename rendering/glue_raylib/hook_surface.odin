#+build !js
package render_raylib

// Targets a hook of the scene drawer can draw into besides the scene's own (`SceneHook`): a float texture and the framebuffer of it, a bind
// that remembers the scene's framebuffer (`SceneHookView.framebuffer`), and the full screen triangle of the drawer's passes. The half
// resolution particle pass uses them (particles_gpu_3d half_pass.odin): the particles into a target of a quarter of the pixels, then one
// pass over the scene's target. Not for the SHADOW stage, which draws into the cascades.

import rl "vendor:raylib"
import "vendor:raylib/rlgl"

// What the target holds
HookSurfaceKind :: enum {
    COLOUR, // RGBA16F: premultiplied light, linear
    DEPTH,  // R32F: a view depth
}

// The vertex text of a pass over a whole target: one triangle from gl_VertexID (draw it with `HookTriangleDraw`)
HOOK_PASS_VERTEX :: PASS_VERTEX

@(private)
hook_triangle: u32

// A target of `width` x `height`, nearest filtered, clamped. False when the framebuffer is not complete.
HookSurfaceMake :: proc(s: ^Surface, width, height: int, kind: HookSurfaceKind) -> bool {
    switch kind {
    case .COLOUR: surfaceMake(s, width, height, TONE_GL_RGBA16F, GL_RGBA)
    case .DEPTH: surfaceMake(s, width, height, GL_R32F, GL_RED)
    }
    return rlgl.FramebufferComplete(s.framebuffer)
}

HookSurfaceFree :: proc(s: ^Surface) {
    surfaceFree(s)
}

// Binds `s` of `width` x `height` and clears it to 0, blending and the depth test off (`HookSurfaceEnd` puts the scene's back)
HookSurfaceBegin :: proc(s: Surface, width, height: int) {
    rlgl.DrawRenderBatchActive()
    rlgl.EnableFramebuffer(s.framebuffer)
    rlgl.Viewport(0, 0, i32(width), i32(height))
    rlgl.ClearColor(0, 0, 0, 0)
    rlgl.ClearScreenBuffers()
    rlgl.DisableColorBlend()
    rlgl.DisableDepthTest()
}

// Back to the scene's framebuffer and viewport: the state of a hook's draw (blending, depth test on)
HookSurfaceEnd :: proc(view: SceneHookView) {
    rlgl.DrawRenderBatchActive()
    rlgl.EnableFramebuffer(view.framebuffer)
    rlgl.Viewport(0, 0, i32(view.width), i32(view.height))
    rlgl.EnableColorBlend()
    rlgl.EnableDepthTest()
}

// One triangle over the bound target with the bound shader (`HOOK_PASS_VERTEX`): the caller sets its samplers and uniforms
HookTriangleDraw :: proc() {
    if hook_triangle == 0 { hook_triangle = rlgl.LoadVertexArray() }
    _ = rlgl.EnableVertexArray(hook_triangle)
    rlgl.DrawVertexArray(0, 3)
    rlgl.DisableVertexArray()
}

// Compiles a pass: HOOK_PASS_VERTEX and the fragment text. False when it did not compile.
HookPassLoad :: proc(fragment: cstring) -> (shader: rl.Shader, ok: bool) {
    shader = rl.LoadShaderFromMemory(HOOK_PASS_VERTEX, fragment)
    return shader, shader.id != 0 && shader.id != rlgl.GetShaderIdDefault()
}
