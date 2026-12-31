package demo_common

import splats ".."
import rlight "../../rendering/lighting"
import rscene "../../rendering/scene"

// The scene demo (demo_scene.odin) draws the garden inside rendering's scene drawer: the shapes lit by the sun and the sky, shadowed and
// tone mapped, and the splats in the drawer's TRANSPARENT stage through its hook (`SceneInputs.hook` of rendering's glues), so they fade
// against the shapes by the drawer's linear depth, blend in its float target as linear light and are tone mapped with the shapes.

SCENE_SHAPES :: 16   // the boxes and spheres of the scene, each kind; the framework drawers are made for it

// What a frame hands the framework: the fields of rendering's `SceneInputs` that the demo uses, and the sorted splats of its hook
SplatsSceneInputs :: struct {
    scene:     ^rscene.Scene,
    frame:     rscene.Frame,
    sky:       ^rscene.Sky,
    shadow:    rscene.ShadowMode,
    ao_auto:   ^rlight.GtaoAuto,
    all:       []splats.Splat,
    projected: []splats.Projected,
    order:     []u32,          // empty: no splats drawn (the comparison of the script)
    view:      splats.View,    // the scene's camera at the picture's size
    softness:  f32,            // the soft fade against the scene's depth; 0 the cut at the shapes
    casts:     bool,           // the splats cast into the sun's cascades (the hook's SHADOW stage)
    half:      bool,           // the splats go into the half size pass of the hook (drawers with `halves`)
    cull:      bool,           // the cast set is the splats whose shadow can fall into the view (`splats.CastSelect`), else the whole cloud
}

// What the framework's hook was handed in the last frame
SplatsSceneSeen :: struct {
    transparent: bool,   // it was called in the transparent stage
    linear:      bool,   // into the float target
    depth:       bool,   // with the scene's linear depth
    drawn:       int,    // splats it drew
    shadow_casts: int,   // calls of the SHADOW stage that drew the splats
    half:         bool,  // the last frame drew the splats in the half pass
    light_casts:  int,   // calls of the LIGHT_SHADOW stage that drew the splats (one a view of a local light)
    cast_splats:  int,   // splats the last of them drew: the ones whose shadow can fall into the view, out of the camera's view too
}

// `-define:HALF_EMPTY=true` (with `CAST_MEASURE` and `MEASURE_HALF`, Karl2D demo): no splats are drawn in either case, so the difference is what the half
// size pass costs by itself: the downsample, the second shadow pass, the half scene and target, the composite
HALF_EMPTY :: #config(HALF_EMPTY, false)
// with `HALF_EMPTY`: `-define:HALF_PARTS=<bits>` leaves parts of the half size pass out: 1 the half scene (target set, cleared), 2 the composite; the downsample and the second
// shadow pass of the drawer stay (0 times them alone)
HALF_PARTS :: #config(HALF_PARTS, 3)

splats_scene_seen: SplatsSceneSeen

cast_buffer: [dynamic]splats.Splat
cast_set:    []splats.Splat

// The splats that cast this frame: the ones whose light ray can reach the camera's frustum (`splats.CastSelect`; the rest shade nothing the
// camera sees). Chosen with `refresh` (the first cascade), the later cascades reuse the set.
SplatsSceneCastSet :: proc(f: SplatsSceneInputs, width, height: int, refresh: bool) -> []splats.Splat {
    if refresh && !f.cull {
        cast_set = f.all
    } else if refresh {
        resize(&cast_buffer, len(f.all))
        cast_set = splats.CastSelect(f.all, f.frame.view, f.frame.tan_half_fov, f32(width) / f32(max(height, 1)), f.frame.near, min(f.frame.far, rscene.SHADOW_SPLIT_FAR), f.frame.sun_dir, rscene.SHADOW_SPLIT_FAR, cast_buffer[:], 0)
    }
    return cast_set
}

// The scene drawer of a framework (demo_raylib/scene.odin, demo_karl2d/scene.odin): rendering's `SceneDrawer` and a splat drawer. Left nil
// without one (the headless test of the scripts).
SplatsSceneDrawer :: struct {
    name:   string,
    casts:  bool,             // the splats cast into the sun's cascades (not every framework's glue does yet)
    halves: bool,             // the splats can go into the half pass of the hook (the web has no depth for it)
    init:   proc() -> bool,   // false when a shader did not compile
    unload: proc(),
    // draws into a render target and answers its colour texture for `kit.TextureWrap` (valid until the next call)
    render: proc(inputs: SplatsSceneInputs, width, height: int, background: [4]u8) -> (native: rawptr, flipped: bool),
    // the picture of the last render, RGBA8, top row first
    read:   proc(pixels: []u8) -> bool,
    // waits until the GPU finished what was sent before (timing; nil: no measure)
    wait:   proc(),
}

splats_scene_drawer: SplatsSceneDrawer
