package demo_common

import geo "../../geometry3d"
import im ".."
import rlight "../../../rendering/lighting"
import rscene "../../../rendering/scene"

// The scene demo (demo_scene.odin) draws its plants inside rendering's scene drawer: the shapes lit by the sun and the sky, shadowed and
// tone mapped, and the plants (near ones as their mesh, far ones as cards, both in the band of the hand over) in the drawer's OPAQUE stage
// through its hook (`SceneInputs.hook` of rendering's glues): depth tested and written among the shapes in the same multisampled float
// target, lit by the frame's sun and sky in linear light (`LightOfHook` of the glues) and tone mapped with them.

SCENE_SHAPES :: 16   // the boxes and spheres of the scene, each kind; the framework drawers are made for it

// What a frame hands the framework: the fields of rendering's `SceneInputs` that the demo uses, and the plants of its hook
ImpostorSceneInputs :: struct {
    scene:   ^rscene.Scene,
    frame:   rscene.Frame,
    sky:     ^rscene.Sky,
    shadow:  rscene.ShadowMode,
    ao_auto: ^rlight.GtaoAuto,
    quads:   []im.CardQuad,         // grouped by `CardsBucket`, `starts` its run table; empty: no cards
    starts:  []int,
    meshes:  []im.MeshInstance,
    eye:     [3]f32,
    sunlit:  bool,                  // false: the sun's part of the plants' light left out (the comparison of the script)
    takes:   bool,                  // the plants take the sun's shadow
    casts:   bool,                  // the plants cast shadows and enter the occlusion's depth (the hook's SHADOW and DEPTH stages)
}

// What the framework's hook was handed in the last frame
ImpostorSceneSeen :: struct {
    opaque: bool,   // it was called in the opaque stage
    linear: bool,   // into the float target
    cards:  int,    // cards and meshes it drew
    meshes: int,
    shadow_casts: int,   // calls of the SHADOW stage (one a cascade) and of the DEPTH stage that drew the plants
    depth_casts:  int,
    light_casts:  int,   // calls of the LIGHT_SHADOW stage (one a view of a local light)
}

impostor_scene_seen: ImpostorSceneSeen

// The scene drawer of a framework (demo_raylib/scene.odin, demo_karl2d/scene.odin): rendering's `SceneDrawer`, a card and a mesh drawer
// of the baked plant. Left nil without one (the headless test of the scripts).
ImpostorSceneDrawer :: struct {
    name:   string,
    receives: bool,   // the plants take the sun's shadow (not every framework's glue does yet)
    // the atlases and the plant as `cards_drawer.init` takes them; false when a shader did not compile
    init:   proc(params: im.BakeParams, color_atlas, surface_atlas: []u8, triangles: []geo.Triangle, colors: [][3]u8, textured: []im.BakeTriangle, materials: []im.BakeMaterial) -> bool,
    unload: proc(),
    // draws into a render target and answers its colour texture for `kit.TextureWrap` (valid until the next call)
    render: proc(inputs: ImpostorSceneInputs, width, height: int, background: [4]u8) -> (native: rawptr, flipped: bool),
    // the picture of the last render, RGBA8, top row first
    read:   proc(pixels: []u8) -> bool,
}

impostor_scene_drawer: ImpostorSceneDrawer
