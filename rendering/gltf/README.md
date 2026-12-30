# render_gltf

## Build and run

```sh
odin test . -strict-style -vet   # from rendering/gltf (reads assets/gltf/Adventurer.glb)
```

Engine and framework agnostic glTF 2.0 / GLB loading, skeletal animation and skinning: `gltf.odin` converts a glTF file into plain Odin structs (vertices, indices, nodes, skins, animations, materials, images), which `rendering/model_io` (`MeshFromGltf`, `GltfPose`) turns into a rendering mesh. The drawing glues and the demo are in [gltf_models](../../gltf_models/README.MD).

```odin
import rgltf "rendering/gltf"

model, ok := rgltf.ModelLoadGltf("model.glb", arena_allocator)   // .gltf or .glb (a .gltf reads its .bin and images from its folder; `ModelLoadGltfBytesIn` does the same for bytes you read yourself)
rgltf.ModelAnimate(&model, animation_index, time)                 // poses the nodes, updates the world matrices
```

- `gltf.odin` - `Model` with `Mesh/Primitive/Vertex`, `Material`, `Image`, `Node`, `Skin`, `Animation`. `ModelLoadGltf`, `ModelLoadGltfBytes` (for `#load`), `ModelUpdateNodes`, `ModelAnimate` (linear, step and cubic spline, looping), `ModelSkinMatrices` + `VertexSkinPosition/Normal` for skinning, `ModelComputeBounds`. Missing normals are computed. Everything a `Model` holds is allocated with the allocator given (an arena freed with the scene); nothing allocates per frame.
- `gltf_file.odin` - loading from a path (`#+build !js`: the rest builds for the web).
- `glTF2/` - glTF2 parser by Pawel82S (MIT, see `glTF2/LICENSE`, patched for the current `core:os`/`core:encoding/base64`). `vendor:cgltf` can't be used together with raylib on Windows, because raylib already contains the same symbols.
