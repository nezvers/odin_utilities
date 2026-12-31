package demo_common

import gp ".."
import rlight "../../../rendering/lighting"
import rscene "../../../rendering/scene"

// The scene demo (demo_scene.odin) draws its particles inside rendering's scene drawer: the shapes lit by the sun and the sky, shadowed and
// tone mapped, and the particles in the drawer's TRANSPARENT stage through its hook (`SceneInputs.hook` of rendering's glues), so they are
// tested against the shapes' depth in the same multisampled float target, fade by its linear depth and are tone mapped with them.

// The capacities of the scene demo; the framework drawers are made for them
SCENE_SHAPES :: 16              // the boxes and spheres of the scene, each kind
SCENE_SYSTEMS :: 2              // the smoke and the fire with its fountain, drawn in this order

// What a frame hands the framework: the fields of rendering's `SceneInputs` that the demo uses, and the particles of its hook
ParticlesSceneInputs :: struct {
    scene:     ^rscene.Scene,
    frame:     rscene.Frame,
    sky:       ^rscene.Sky,
    shadow:    rscene.ShadowMode,
    ao_auto:   ^rlight.GtaoAuto,
    systems:   [SCENE_SYSTEMS]^gp.ParticleSystem,   // nil: no particles drawn (the comparison of the script)
    softness:  f32,                                 // the soft fade against the scene's linear depth; 0 the hard cut of the depth test
    thickness: f32,
    light:     [3]f32,                              // the blended particles' light (`rscene.FrameDiffuseLight`); zero: unlit
    casts:     bool,                                // the smoke casts into the sun's cascades (the hook's SHADOW stage)
    lamp_casts: bool,                               // and into the views of a lamp's shadow (the LIGHT_SHADOW stage)
    sun:       [3]f32,                              // the sun's part of `light`, which the sun's shadow takes away (`rscene.FrameSunDiffuse`); zero: no shadow
    half:      bool,                                // the smoke (system 0) in the half resolution pass, the fire at full size
}

// What the framework's hook was handed in the last frame
ParticlesSceneSeen :: struct {
    transparent: bool,   // it was called in the transparent stage
    linear:      bool,   // into the float target
    depth:       bool,   // with the scene's linear depth
    drawn:       int,    // systems it drew
    shadow_casts: int,   // calls of the SHADOW stage that drew the systems
    light_casts:  int,   // calls of the LIGHT_SHADOW stage that drew them (a view of a light's shadow)
    half:        bool,   // the first system was drawn in the half resolution pass
}

particles_scene_seen: ParticlesSceneSeen

// The scene drawer of a framework (demo_raylib/scene.odin, demo_karl2d/scene.odin): rendering's `SceneDrawer` and a particle drawer per
// system. Left nil without one (the headless test of the scripts).
ParticlesSceneDrawer :: struct {
    name:   string,
    receives: bool,
    casts:    bool,   // the particles cast into the sun's cascades (not every framework's glue does yet)
    lamp_casts: bool, // and into the views of a light's shadow
    halves:   bool,   // the glue has the half resolution pass in the hook
   // the particles take the sun's shadow (not every framework's glue does yet)
    // the atlas (RGBA, row 0 on top) and the ring length of each system; false when a shader did not compile
    init:   proc(atlas: []u8, atlas_width, atlas_height: int, capacities: [SCENE_SYSTEMS]int) -> bool,
    unload: proc(),
    // draws into a render target and answers its colour texture for `kit.TextureWrap` (valid until the next call)
    render: proc(inputs: ParticlesSceneInputs, width, height: int, background: [4]u8) -> (native: rawptr, flipped: bool),
    // the picture of the last render, RGBA8, top row first
    read:   proc(pixels: []u8) -> bool,
    // waits until the GPU finished what was sent before (timing; nil: no measure)
    wait:   proc(),
}

particles_scene_drawer: ParticlesSceneDrawer
