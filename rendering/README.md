# Rendering

## Build and run

Each piece is a package of its own with its own tests. From this folder (`cd rendering`):

```sh
odin test mesh -strict-style -vet
odin test samples -strict-style -vet
odin test model_io -strict-style -vet
odin test texture -strict-style -vet
odin test camera -strict-style -vet
odin test software -strict-style -vet
odin test projected -strict-style -vet
odin check glue_raylib -no-entry-point -strict-style -vet
odin check glue_karl2d -no-entry-point -strict-style -vet
odin run demo_raylib          # the renderers side by side, then the GPU scene
odin run demo_karl2d          # needs the Karl2D fork
odin run demo_karl2d -define:DEMO_TEST=true -define:DEMO_VSYNC=false -define:R_MEASURE=true -o:speed   # what the scene drawer's passes cost
```

<img src="demo_common/captures/karl2d/renderers_model.png" alt="Software and GPU renderers drawing the same glTF model (Karl2D)." width="480">
<img src="demo_common/captures/karl2d/scene_default.png" alt="The GPU scene drawer: procedural shapes, a torus of triangles, sky light, shadows, ambient occlusion, overlays and labels (Karl2D)." width="480">

The pieces for drawing meshes (Gaussian splats are not meshes: they live in [../gaussian_splats](../gaussian_splats/README.md) with their own GPU draw, the glTF demo and drawing glues in [../gltf_models](../gltf_models/README.MD)). Import only what you need; they build for the web (`js_wasm32`) and take no allocator of their own: the caller gives the buffers.

| Piece | What it is | State |
|---|---|---|
| [mesh](mesh/README.md) | the shared types: `Vertex` and `Part` (a range of indices with its material) | done |
| [texture](texture/README.md) | decode PNG and JPEG into RGBA, the chain of smaller levels, bilinear and trilinear sampling or nearest texels (retro look), the level of detail of a pixel | done |
| [model_io](model_io/README.md) | read OBJ, glTF and GLB into vertices, indices, parts and images, and write them again | done |
| [gltf](gltf/README.md) | glTF 2.0 / GLB loading into plain structs, skeletal animation and skinning (what `model_io` reads glTF with) | done |
| [samples](samples/README.md) | test meshes made in code: a torus with a plain, textured, normal mapped, masked, blended or glowing material | done |
| [lighting](lighting/README.md) | framework agnostic lighting: the sun shadow fit (one map or four PSSM cascades, texel snapped), shared by the GPU drawers | started |
| [scene](scene/README.md) | the GPU scene: instances of cubes, spheres, capsules and triangles on the caller's storage, sorted for drawing, the settings of the look and the per frame values (sun, sky light, shadows, AO, tone map); what `box3d_physics` records into | started |
| [shaders](shaders/README.md) | the shader text the GPU drawers share (GLSL and HLSL): PBR sun term, AgX, Preetham sky, the 16 tap shadow kernel | started |
| [camera](camera/README.md) | orbit camera: frame a box, orbit, zoom, pan, the screen directions | done |
| [projected](projected/README.md) | a draw list of flat lit screen space triangles, lines, points and labels, sorted far to near, with a `demo_kit` glue (`projected/kit`); what `box3d_physics` draws with | done |
| [glue_raylib](glue_raylib/README.md) | the GPU renderer for raylib: a mesh uploaded once, one lit shader with normal maps, drawn from the orbit camera or read back as pixels | done |
| [glue_karl2d](glue_karl2d/README.md) | the same for Karl2D (normal maps, alpha, emissive, occlusion, metal), through the 3D layer of the fork | done |
| [software](software/README.md) | CPU rasterizer into a pixel buffer: depth buffer, flat or smooth shading, textures with mipmaps, normal maps, per part materials, edges | done |

The demo (`demo_raylib`, `demo_karl2d`, written once in `demo_common`) shows a sample mesh drawn by the software renderer and by the GPU renderer of the framework side by side from the same camera, and its script checks what each material does and that the two pictures agree. A .obj, .gltf or .glb file dropped on the window is drawn too. The second demo, `scene`, draws a `scene` of procedural boxes, spheres and capsules on a ground with the grid, a torus of `samples` as triangles, transparent shapes, an outlined capsule, overlay lines and labels with the framework's scene drawer (`SceneDrawer` of `glue_raylib` / `glue_karl2d`); its panel switches the sky light, ambient occlusion, shadows, the AO resolution, the float target, multisampling, overlays, labels and the outline. The meshoptimizer viewer uses the software renderer for its own pictures.