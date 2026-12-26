# 3D models

## Build and run

Run from this folder (`cd gltf_models`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_raylib                      # demo on raylib
odin run demo_karl2d                      # the same demos on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet  # demo scripts, headless
```

<img src="demo_common/captures/karl2d/3d_models_model_start.png" alt="glTF demo: a skinned character with its animation list (Karl2D)." width="480">

Engine and framework agnostic glTF 2.0 / GLB loading, skeletal animation and skinning, plus raylib and Karl2D glues (they draw through the GPU renderers of [rendering](../rendering/README.md)) and a demo. `gltf.odin` converts the glTF file into plain Odin structs (vertices, indices, nodes, skins, animations, materials), a glue package draws them with your engine.    

`odin run demo_raylib` / `odin test .`    
Demo: Adventurer.glb (skinned character with many animations), left mouse drag orbits, wheel zooms, SPACE pause, LEFT/RIGHT or buttons select the animation.    

```odin
import m3d "gltf_models"
import glue "gltf_models/glue_raylib"

model, ok := m3d.ModelLoadGltf("../assets/gltf/Adventurer.glb", arena_allocator)   // .gltf or .glb (a .gltf reads its .bin and images from its folder; `ModelLoadGltfBytesIn` does the same for bytes you read yourself)
drawer: glue.Drawer
glue.DrawerSet(&drawer, &model)                     // converted and uploaded once (rendering's ModelUpload)

// every frame
m3d.ModelAnimate(&model, animation_index, time)     // poses nodes, updates world matrices
glue.DrawerDraw(&drawer, camera)                    // skinned on the CPU, positions and normals written to the GPU, rendering's ModelDraw (a rendering/camera orbit camera)
glue.DrawerUnload(&drawer)                          // at the end
```

## Parts
- `gltf.odin` (package `models3d`) - `Model` with `Mesh/Primitive/Vertex`, `Material`, `Image`, `Node`, `Skin`, `Animation`. `ModelLoadGltf`, `ModelLoadGltfBytes` (for `#load`), `ModelUpdateNodes`, `ModelAnimate` (linear, step and cubic spline, looping), `ModelSkinMatrices` + `VertexSkinPosition/Normal` for skinning, `ModelComputeBounds`. Missing normals are computed.
- `glTF2/` - glTF2 parser by Pawel82S (MIT, see `glTF2/LICENSE`, copied from `third_party/gltf` and patched for the current `core:os`/`core:encoding/base64`). `vendor:cgltf` can't be used together with raylib on Windows, because raylib already contains the same symbols.
- `glue_raylib/models3d_raylib.odin`, `glue_karl2d/models3d_karl2d.odin` - `Drawer`, `DrawerSet`, `DrawerDraw` (with `shadows` and `light_direction` as rendering takes them), `DrawerUnload`: the model as `rendering/model_io` converts it (`MeshFromGltf`), posed by `GltfPose` and `ModelPose`, drawn by `ModelDraw` of `rendering/glue_raylib` or `rendering/glue_karl2d`, so it has rendering's lighting, materials, normal maps and sun shadows.
- `assets/gltf/` (shared assets folder) - Adventurer.glb by Quaternius (CC0) from poly.pizza, also used by the glTF example.

## Memory
All slices and strings of a `Model` are allocated with the allocator you pass, so a `mem.Arena` per scene works well, `arena_free_all` releases everything (the demo does this). Without an arena call `ModelDestroy`. The parser needs temporary memory from `context.allocator` while loading and frees it before returning. Animation and skinning don't allocate; `DrawerSet` allocates the converted mesh with the allocator it gets, and a draw uses temporary memory for the copies it uploads.    

## Limits
No morph targets (weights channels are ignored), no sparse accessors, only triangle lists/indexed triangles, interleaved buffers are supported (byte stride). Textures are loaded from embedded image bytes (GLB), images referenced by uri are only reported in `Image.uri`.

## Karl2D glue needs the custom fork
`glue_karl2d/models3d_karl2d.odin` and `demo_karl2d` use the 3D layer (`karl2d.r3d_*`) of the Karl2D fork (`karl2d/` is a checkout of `nezvers/karl2d_fork`, branch `render3d`), not upstream Karl2D.
Skinning is on the CPU like in the raylib glue, each posed primitive becomes a mesh for the draw call of that frame. Karl2D has to be started with `depth_test = true`.

## Demos and tests
`odin run demo_raylib`, `odin run demo_karl2d`: the same demo from `demo_common` (animation list, orbit camera, speed slider), the 3D drawing is the only part of each framework (`scene3d.odin`).
`odin test demo_common -strict-style -vet` plays its script headless, `odin run demo_raylib -define:DEMO_TEST=true` plays it in the window.
