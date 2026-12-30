# Impostors

## Build and run

Run from this folder (`cd spatial/impostor`); the commands for checking the whole repository are in the root [README](../../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_raylib                      # demo on raylib
odin run demo_karl2d                      # the same demo on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet  # demo script, headless
odin run tool/bench -o:speed              # what the CPU side of a forest costs (add -- --quick for a short run)
```

<img src="demo_common/captures/karl2d/forest_cards.png" alt="Forest demo: thousands of trees drawn as impostor cards that hand over to meshes near the camera (Karl2D)." width="480">

A far tree drawn as one picture (a card) instead of thousands of triangles. The picture is chosen from a grid of views baked ahead of time: the views fill a square atlas by a hemi octahedral fold of the upper hemisphere, the three nearest views are blended, and the card faces the camera. No engine, no allocation: the bake runs on your triangles and your buffers, and the draw side is pure functions that a shader or a software renderer can copy. Imports `../geometry3d` for the triangle type only.

```odin
import im "impostor"

params := im.BakeParams{grid = im.GridMake(25), texels = 32, samples = 4}       // 5 x 5 views of 32 x 32 texels, drawn at 128 x 128
samples := make([]im.BakeSample, im.BakeSampleCount(params))                    // your scratch, once
valid   := make([]u8, im.BakeTexelCount(params))
color   := make([]u8, im.AtlasBytes(params));  surface := make([]u8, im.AtlasBytes(params))
card, ok := im.Bake(params, triangles, colors, {samples, valid}, color, surface)   // colors: one sRGB color per triangle

// every frame, per far plant
p := im.Placement{}
p = im.Place(card, params.grid, position, scale, im.TurnOfFoliageYaw(instance.yaw), camera)
// p.corners: the quad (bottom left, bottom right, top right, top left); p.blend.frames / .weights: the three views to read
t := im.AtlasReadBlend(params, color, surface, p.blend, u, v, pixel_x, pixel_y)    // the CPU reference of the card's pixel

switch_at := im.HandOverSwitch(im.HandOverDistance(height, 40, fov, screen_height), cell_hash)
mesh_visible, card_visible := im.HandOverFade(distance, switch_at, card.reach)     // 0..1 each, dither them with im.DitherKeep
```

## What it does

- **View grid.** `GridMake(views)` is the squarest grid; `FrameDirection` is where a view is baked from, `FrameOf` the nearest view of a direction, `ViewPlace` the fold (straight up is the centre, the horizon the outer diamond). The grid lines span the whole square, so cells sit on lines: on 5 x 5 there are 16 level views 18 to 27 degrees apart, 8 views 45 to 55 degrees up and one from above. Only the upper hemisphere is baked: a far plant is never seen from below.
- **Blend.** `BlendAt` returns the corners of the grid triangle that holds the direction and barycentric weights (continuous across edges). Coverage is not blended (blending and cutting keeps one outline and then jumps): `AlphaPick` gives each pixel the alpha of one of the three views by interleaved gradient noise.
- **Bake.** `Bake` draws every view with an orthographic z buffer, folds the samples down (color averaged in linear light, normals renormalized, depth averaged), makes the coverage binary with an ordered threshold so sparse crowns keep their share, and spreads the color two texels past the outline so filtering has no dark halo. Color atlas: sRGB and coverage. Surface atlas: octahedral normal in the plant's own frame (R, G; a turned copy still lights right), depth (B, 0.5 = card plane), coverage (A).
- **Textured bake.** `BakeTextured(params, []BakeTriangle, []BakeMaterial, ...)` bakes triangles with uv, smooth corner normals and materials: a base color texture (RGBA8 sRGB, repeat, bilinear) times a tint, and an alpha cutoff that leaves holes where leaves are transparent. `glue_gltf` (`impostor_gltf.TriangleCount`, `Triangles`, `Materials`) turns a loaded `rendering/gltf` model into those slices; `odin run tool/bake -- model.gltf prefix` writes the atlases as PNG. Limits: no normal maps, emissive or vertex colors; blended materials are cut at 0.5.
- **Straight above.** The view from straight above has no upright (laid with the plant's +x up), so a card turns its uv about the picture's middle before it reads that view: `TopTurn` (in `Placement.top`), `TopUv`, `TopFrame`; both glues' shaders repeat it and `AtlasReadBlend` takes `placement.top`. A test checks the matrix against the bake's own projection at several turns.
- **Card.** `Place` turns the viewer into the plant's frame (`Turned`), picks the views and lays the quad facing the viewer around the vertical axis, `2 * reach` wide and `2 * radius` high, centred on `offset`. `TurnOfFoliageYaw` converts the yaw of a `spatial/foliage` instance (a test checks it against `InstanceTransform`).
- **Hand over.** `HandOverDistance` (screen size to metres), `HandOverSwitch` (four groups straddle the distance by 6 percent so a frame does not swap every plant), `HandOverFade` (fades over 8 percent bands that do not overlap, so with a dither each pixel draws exactly one of mesh and card), `DitherKeep` (4 x 4 ordered, with a per plant phase).
- **Instanced cards.** `CardsBucket(card, grid, instances, eye, out, starts)` lays out the quad of every `CardInstance` and groups them by the view each one reads, so a glue draws the whole forest in one instanced draw per view (25 draws): `glue_raylib` (`DrawMeshInstanced` and a small shader) and `glue_karl2d` (the 3D layer of the fork with custom shaders of ours, `glue_karl2d/shaders`). `glue_raylib` with the surface atlas draws ALL cards in one instanced draw: its shader finds the three views of a card itself (the turn rides in the free fourth row of the instance matrix, with the plant's hand over distance and dither phase: the card fades in by a dither when `CardsBucket` is given `hand_over`), blends them in linear light, picks the coverage of one view per pixel and lights the blended normals; without the surface atlas, a card reads one view (the nearest), unlit. On Karl2D the blend mode is the same shader written twice (GLSL and HLSL) as a custom shader of the fork's 3D layer, so a look change is a commit here only.
- `OctEncode` / `OctDecode` for normals: the sign of zero counts as plus (a sign that gives 0 for 0 puts the back pole on the front pole's cell).

- **Near meshes.** `MeshInstance` plus `Trees` (`TreesInit` flat colors, `TreesInitTextured` for a `BakeTriangle` source, `TreesDraw`) in both glues draw the plants nearer than the hand over as their real mesh in one instanced draw, fading out by the mesh side of the dither while the card fades in. The forest demo picks cells with `foliage.Select`, plants with `foliage.CacheGet`, and splits each plant by its own switch distance.

- **What the CPU side costs** (`tool/bench`, one thread of a desktop CPU, a flat forest of about 4 plants a 16 m cell, a 60 degree view, microseconds a frame, median of 15; the GPU is not measured):

  | range | cells in view | plants | `Select` | plants cold (`Scatter`) | plants warm (`CacheGet`) | whole frame |
  |---|---|---|---|---|---|---|
  | 300 m | 330 | 349 | 11 | 391 | 6 | 40 |
  | 600 m | 1 220 | 1 260 | 46 | 1 514 | 47 | 202 |
  | 1 200 m | 4 622 | 4 709 | 190 | 5 765 | 1 459 | 2 209 |
  | 2 400 m | 17 994 | 18 297 | 825 | 22 431 | 14 948 | 18 098 |

  The whole frame is select, the plants of the cells, the split into meshes and cards, and `CardsBucket`. The cache of these runs had 16 384 slots: the 2 400 m row thrashes it (warm is not much below cold), so give a cache about twice the cells in view. `CardsBucket` costs about 78 ns a plant (1 000 plants 74 us, 10 000 766 us, 40 000 3.1 ms, 100 000 7.9 ms), a little over twice one `Place` a plant (34 us, 356 us, 1.4 ms, 3.7 ms), the least any renderer does; the hand over fields add nothing measurable. So the grouping is not the limit: a 600 m forest of 1 260 plants is 0.2 ms of CPU before the GPU draws 25 instanced card draws and the near meshes, instead of 1 260 draws or a mesh each.

- **What the GPU side costs** (the `forest` demo, key H cycles the modes: hand over, every tree a card, every tree its mesh; the demo script times the drawer's call, the render and the read back that waits for the GPU, over 112 frames per mode at one camera after a warm up pass; 4 711 trees in view, 640 x 360, a desktop GPU, `-o:speed`; `-define:TREE_SEGMENTS=32` makes the tree finer; milliseconds a frame):

  | tree | framework | hand over | cards only | meshes only |
  |---|---|---|---|---|
  | 212 triangles | raylib | 1.1 to 3.6 | 1.1 to 2.1 | 3.2 to 3.5 |
  | 212 triangles | Karl2D | 3.2 to 3.6 | 4.3 to 4.5 | 4.7 to 5.1 |
  | 2 912 triangles | raylib | 1.2 to 1.4 | 1.8 to 3.2 | 6.7 to 7.3 |
  | 2 912 triangles | Karl2D | 1.9 | 3.0 to 3.1 | 7.0 to 7.2 |
  | 6 265 triangles (`CommonTree_1`, textured) | raylib | 1.1 to 2.0 | 1.6 to 2.7 | 11.7 to 12.5 |

  Read it as an order of magnitude, not a benchmark: the two runs of a row differ (the raylib rows by a factor of two or three, the Karl2D rows with the heavy tree by 0.1 ms), and the read back and the instance upload are a fixed cost of a few tenths of a millisecond to a few milliseconds that hides the difference for a light tree. With a tree of 2 912 triangles (6 x the demo's) drawing all 4 711 trees as meshes costs 7 ms, 2 to 4 times the cards (13.7 million triangles against 4 711 quads) and the hand over, with meshes only where they are near, 1.2 to 1.9 ms, 4 to 6 times less than all meshes. A tree of 212 triangles is cheap enough for the GPU that the cards save little (on raylib about 2 times, on Karl2D 10 percent), and the real gain is for trees with thousands of triangles and for the draw calls.

### In rendering's scene

[rendering](../../rendering/README.md)'s scene drawers (`SceneDraw` of its glues) draw lit, shadowed and tone mapped shapes and models into a multisampled float target and call a hook of yours in it. Draw the near meshes and the cards there, in the `.OPAQUE` stage, with `LightOfHook(view, &sky)`: they are depth tested and written among the shapes and lit by the frame's sun and sky in linear light (`rscene.FrameLambertLight`), tone mapped once with everything else. `Light` (`LIGHT_DEFAULT` is the plain look of the other demos) is the light argument of `CardsDraw` and `TreesDraw` in both glues; the cards need the surface atlas (the blend mode) there, since the single view mode is unlit.

```odin
// raylib; Karl2D the same with the Karl2D glue and rk (the hook runs inside the drawer's scene, no eye argument)
hook :: proc(data: rawptr, view: rr.SceneHookView) {
    if view.stage != .OPAQUE { return }
    light := ir.LightOfHook(view, &sky)
    ir.TreesDraw(&trees, meshes, trees_scratch[:], eye, light)
    ir.CardsDraw(&cards, quads, starts, cards_scratch[:], eye, light)
}
rr.SceneDraw(&scene_drawer, {scene = &scene, frame = frame, sky = &sky, hook = {draw = hook}}, width, height, background)
```

The third demo, **scene**, does that with a grove around a clearing of shapes: **P** leaves the plants out, **L** their sun, **LEFT** / **RIGHT** turn the camera. **K** their shadows: the plants cast into the sun's cascades and the occlusion's depth; **T** the shadows on them (raylib only); their sky light is the average over every direction.

<img src="demo_common/captures/karl2d/impostor_scene.png" alt="a grove of near meshes and far impostor cards drawn through the scene drawer's hook around lit and shadowed shapes (Karl2D)" width="480">

Known limits: the generated tree is flat colored with a flat normal per triangle; a baked model has its textures and cut out leaves and `TreesInitTextured` draws the near meshes the same way (a mesh and a draw a material, at most 8, smooth normals, back faces turned to the viewer), no normal maps; no ambient occlusion or roughness in the bake; no parallax from the stored depth; no wind (a baked view is still); no merged middle band of cell meshes.

The demos bake `assets/gltf/folliage/CommonTree_1.gltf` through `glue_gltf` (`-define:TREE_MODEL=` an empty string, or a browser build, keeps the generated tree). `forest` scatters about 1 600 trees with `spatial/foliage` and draws each as a card through the glue of the framework (the numbers show the CPU cost of the grouping); `card`: a tree of a trunk and three blobs baked into 25 views; the mouse is the camera around it, the three blended views are outlined in the atlas and the card they give is drawn lit; W/S move the tree away and show the mesh and card visibility.
