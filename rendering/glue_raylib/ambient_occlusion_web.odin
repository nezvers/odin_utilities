#+build js
package render_raylib

// raylib draws the web with GLSL 100 and WebGL 1: no float targets to draw into, no ambient occlusion there; the calls do nothing.

import rlight "../lighting"

AO_AVAILABLE :: false

Surface :: struct {
    framebuffer: u32,
    texture: u32,
}

AmbientOcclusion :: struct {
    width, height: int,
    depth: Surface,
    result: u32,
    result_half: bool,
}

AoLoad :: proc(ao: ^AmbientOcclusion) -> bool { return false }
AoFit :: proc(ao: ^AmbientOcclusion, width, height: int) -> bool { return false }
AoDepthBegin :: proc(ao: ^AmbientOcclusion) {}
AoDepthEnd :: proc(ao: ^AmbientOcclusion) {}
AoRun :: proc(ao: ^AmbientOcclusion, settings: rlight.GtaoSettings, fov_y_degrees: f32) {}
AoUnload :: proc(ao: ^AmbientOcclusion) { ao^ = {} }
