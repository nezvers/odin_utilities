package demo_common

import b3_odin ".."

// The GPU drawer of a framework (demo_raylib/scene.odin, demo_karl2d/scene.odin): it draws the GPU scene of the library (scene_gpu.odin)
// with a depth buffer and the official shape shaders. Without one (headless, a framework without it) the samples draw through the
// software list as before.
SceneDrawer :: struct {
    name:   string,
    // after the window opened; false when a shader did not compile
    init:   proc() -> bool,
    unload: proc(),
    // draws the recorded scene into a render target of `width` x `height` over `background` and answers its colour texture for
    // `kit.TextureWrap` (valid until the next call)
    render: proc(frame: b3_odin.GpuFrame, width, height: int, background: [4]u8) -> (native: rawptr, flipped: bool),
    // the last render made the ambient occlusion (GTAO); nil for a drawer without it
    occlusion: proc() -> bool,
    occlusion_half: proc() -> bool,     // the last one was made at half resolution
    // the last render drew the scene into a float target and tone mapped it once (the official order); nil for a drawer without it
    tone_mapped: proc() -> bool,
    // the float target of the last render was multisampled (`gpu_render.msaa`); nil for a drawer without it
    multisampled: proc() -> bool,
    // the opaque shapes of the last render went depth only into the multisampled target first (`gpu_render.msaa_prepass`); nil for a
    // drawer without it
    prepassed: proc() -> bool,
    // waits until the GPU finished what was sent before (for timing); nil when the drawer cannot
    wait: proc(),
}

scene_drawer: SceneDrawer
