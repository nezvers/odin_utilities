package demo_common

import rlight "../lighting"
import rmesh "../mesh"
import rp "../projected"
import rscene "../scene"
import rtex "../texture"

// The capacities of the Scene demo (demo_scene.odin); the framework drawers are made for them
SCENE_SHAPES :: 256             // cubes, spheres and capsules, each
SCENE_TRIANGLES :: 4096         // the triangles of the mesh
SCENE_HIGHLIGHT :: 16           // highlighted instances of a kind
SCENE_OVERLAYS :: 512           // lines and points
SCENE_EDGES :: 16               // the demo sends no edges; the Karl2D drawer wants a buffer
SCENE_GLYPHS :: 1024            // glyphs of the labels
SCENE_MODELS :: 2               // uploaded models (slots of the drawer)

// An uploaded model in the scene: its slot of `SceneDrawer.model_upload` and where it stands (world = transform * local)
SceneModelPlace :: struct {
    slot:      int,
    transform: matrix[4, 4]f32,
}

// What a frame hands the drawer: the fields of the glues' `SceneInputs`, which demo_common cannot import (it is framework agnostic)
SceneInputs :: struct {
    scene:    ^rscene.Scene,
    frame:    rscene.Frame,
    sky:      ^rscene.Sky,
    shadow:   rscene.ShadowMode,
    ao_auto:  ^rlight.GtaoAuto,
    overlays: []rp.Overlay,
    labels:   ^rp.List,
    outline:  bool,
    models:   []SceneModelPlace,
}

// What a framework loaded besides the shapes: the demo sends overlays, labels and the outline only when it did, else the kit draws them
SceneExtras :: struct {
    overlays, outline, text: bool,
}

// The scene drawer of a framework (demo_raylib/scene.odin, demo_karl2d/scene.odin): rendering's `SceneDrawer` of its glue. Without one
// (headless) the demo shows the background and the lines and labels of the kit.
SceneDrawer :: struct {
    name:   string,
    // after the window opened; ok false when a shader did not compile
    init:   proc() -> (ok: bool, extras: SceneExtras),
    unload: proc(),
    // a mesh with its parts and decoded images into model slot `slot` (0 ..< SCENE_MODELS), and a new pose of its vertices (same order)
    model_upload: proc(slot: int, vertices: []rmesh.Vertex, indices: []u32, parts: []rmesh.Part, images: []rtex.Texture) -> bool,
    model_pose:   proc(slot: int, vertices: []rmesh.Vertex),
    // draws into a render target of `width` x `height` over `background` and answers its colour texture for `kit.TextureWrap` (valid until
    // the next call)
    render: proc(inputs: SceneInputs, width, height: int, background: [4]u8) -> (native: rawptr, flipped: bool),
    // what the last render did; nil where the drawer of a build has no such pass (the raylib web stub)
    occlusion:      proc() -> bool,
    occlusion_half: proc() -> bool,
    tone_mapped:    proc() -> bool,
    multisampled:   proc() -> bool,
    prepassed:      proc() -> bool,
    // waits until the GPU finished what was sent before (timing)
    wait:           proc(),
}

scene_drawer: SceneDrawer
