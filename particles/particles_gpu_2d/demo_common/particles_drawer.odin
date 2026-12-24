package demo_common

import gp ".."

// What a framework gives the demo to draw with its glue (`glue_raylib`, `glue_karl2d` of this library), installed by `demo_raylib` /
// `demo_karl2d` before the kit starts. Left nil where a framework has none (the headless test of the scripts: the particles still live).
ParticlesDrawer :: struct {
    name:   string,
    // the atlas (RGBA, row 0 on top) and the ring length; false when the shader did not compile
    init:   proc(atlas: []u8, atlas_width, atlas_height: int, capacity: int) -> bool,
    unload: proc(),
    // draws the system (pixels of the picture, y down) into a render target of the framework and answers its colour texture for
    // `kit.TextureWrap` (valid until the next call); `snap` > 0 rounds positions to that grid
    render: proc(s: ^gp.ParticleSystem, width, height: int, snap: f32, background: [3]u8) -> (native: rawptr, flipped: bool),
    // the last picture as RGBA, row 0 on top, for the checks of the script
    pixels: proc(width, height: int, out: []u8),
    // bytes the last render copied to the GPU, and the CPU side work in bytes (Karl2D: the slots widened into its instances)
    uploaded: proc() -> int,
}

particles_drawer: ParticlesDrawer

// the length of the demo's ring (the Karl2D drawer keeps a copy of it as instances)
CAPACITY :: 131072
