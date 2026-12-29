package demo_common

import gp ".."

// What a framework gives the demo to draw with its glue (`glue_raylib`, `glue_karl2d` of this library), installed by `demo_raylib` /
// `demo_karl2d` before the kit starts. Left nil where a framework has none (the headless test of the scripts: the particles still live).
ParticlesView :: struct {
    eye, target: [3]f32,
    fov_degrees: f32,
    near, far:   f32,
}

// The opaque scene of the demo: a ground, a crate by the fire and a plank the smoke rises through (where a hard edge shows most). Each drawer draws it before the particles, and for soft particles a second
// time into its depth texture with the glue's depth shader. Flat colours (unlit) so both frameworks show the same.
SceneBox :: struct {
    center, size: [3]f32,
    color:        [3]u8,
}

SCENE_BOXES :: [3]SceneBox{
    {center = {0, -0.05, 0}, size = {30, 0.1, 30}, color = {34, 38, 48}},
    {center = {2.75, 0.45, 0.45}, size = {0.8, 0.9, 0.8}, color = {120, 84, 52}},
    {center = {3.9, 2.5, 0}, size = {1.6, 0.2, 1.8}, color = {96, 70, 46}},
}

// A second system with its own drawer (the demo's smoke), drawn under the main one (a spark in front of soft smoke stays bright; one behind
// thin smoke shows little of the wrong order): in the glue's half resolution pass when `half`, else at full size; `sorted` / `order` its
// own sort answer, as for the main system
ParticlesLayer :: struct {
    system: ^gp.ParticleSystem,
    sorted: []gp.GpuParticle,
    order:  []f32,
    half:   bool,
}

ParticlesDrawer :: struct {
    name:   string,
    // the atlas (RGBA, row 0 on top), the ring length and that of a layer's ring (0: no layer); false when the shader did not compile
    init:   proc(atlas: []u8, atlas_width, atlas_height: int, capacity: int, layer_capacity: int = 0) -> bool,
    unload: proc(),
    // draws the scene and the system into a render target of the framework and answers its colour texture for `kit.TextureWrap` (valid
    // until the next call); `softness` > 0: soft particles against the scene's depth texture, 0: the hard edge of the depth test; `thickness`
    // the depth of a sprite's puff (share of its width); `sorted` (ParticleSystemSort's answer) or `order` (ParticleSystemSortOrder's, as
    // `sort_output` asks) is drawn back to front instead of the ring when it is not nil
    // `layer`: a second system drawn under this one (see ParticlesLayer)
    render: proc(s: ^gp.ParticleSystem, view: ParticlesView, width, height: int, background: [3]u8, softness, thickness: f32, sorted: []gp.GpuParticle = nil, order: []f32 = nil, layer: ParticlesLayer = {}) -> (native: rawptr, flipped: bool),
    // what the glue's sorted draw takes: the slots (both glues of this library read the ring through them) or whole particles (a drawer that draws a copy)
    sort_output: gp.ParticleSortOutput,
    // the view depth that the last render packed into its depth texture at pixel (x, y) of the picture (row 0 on top), for the checks
    depth:  proc(x, y: int) -> f32,
    // the last picture as RGBA, row 0 on top, for the checks of the script
    pixels: proc(width, height: int, out: []u8),
    // bytes the last render copied to the GPU for the main system (a layer's copy is not counted: the checks compare with the main system's spawns)
    uploaded: proc() -> int,
    // waits until the GPU has done everything sent so far (a read of a 1 x 1 render texture), for the measurement
    sync:     proc(),
    // the GPU time of a recent particle draw alone (main and layer where the framework times each, the main one on Karl2D's single timer) (timer queries, read a few frames late, no wait), for the budget; nil where the
    // framework has none: the budget then times sync + render + sync
    gpu_ms:   proc() -> (ms: f32, ok: bool),
}

particles_drawer: ParticlesDrawer

// The drawers draw the MAIN system in the glue's half resolution pass while this is true (the HALF row of the measurement): a quarter of
// the fill, laid over the picture with a depth aware upsample. The effects demo puts only its smoke there, as a layer.
particles_half: bool
