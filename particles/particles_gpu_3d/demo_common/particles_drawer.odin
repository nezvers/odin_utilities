package demo_common

import gp ".."

// What a framework gives the demo to draw with its glue (`glue_raylib`, `glue_karl2d` of this library), installed by `demo_raylib` /
// `demo_karl2d` before the kit starts. Left nil where a framework has none (the headless test of the scripts: the particles still live).
ParticlesView :: struct {
    eye, target: [3]f32,
    fov_degrees: f32,
    near, far:   f32,
}

ParticlesDrawer :: struct {
    name:   string,
    // the atlas (RGBA, row 0 on top) and the ring length; false when the shader did not compile
    init:   proc(atlas: []u8, atlas_width, atlas_height: int, capacity: int) -> bool,
    unload: proc(),
    // draws the system into a render target of the framework and answers its colour texture for `kit.TextureWrap` (valid until the next call)
    render: proc(s: ^gp.ParticleSystem, view: ParticlesView, width, height: int, background: [3]u8) -> (native: rawptr, flipped: bool),
    // the last picture as RGBA, row 0 on top, for the checks of the script
    pixels: proc(width, height: int, out: []u8),
    // bytes the last render copied to the GPU
    uploaded: proc() -> int,
}

particles_drawer: ParticlesDrawer
