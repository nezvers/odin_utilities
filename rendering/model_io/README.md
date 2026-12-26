# render_model_io

## Build and run

```sh
odin test . -strict-style -vet   # from rendering/model_io (reads assets/gltf/Adventurer.glb)
```

Reads and writes triangle meshes as bytes, so it builds for the web (the files of the operating system are in `model_io_file.odin`): `MeshLoad(bytes, format)` for Wavefront OBJ, `.gltf` (with `directory` set, its `.bin` and image files are read from there) and `.glb`; `MeshLoadParts` and `MeshLoadModel` also give the materials as `render_mesh` parts and the image files they point to; `MeshSaveObj`, `MeshSaveGlb`, `MeshSaveGlbParts` and `MeshSaveGlbModel` write them again; `MeshLoadFile` and `MeshSaveFile` take paths. Results are allocated with the allocator given. A glTF is merged into one mesh (node transforms applied, skins and animation ignored) with one part per primitive. `GltfPose(model, out)` gives the vertices of an animated `gltf_models` Model in its current pose (skinned by the joints) in that same order, for `ModelPose` of a GPU glue; `MeshFromGltf(model, allocator)` converts a Model that is loaded already (what the gltf_models glues upload).

Part of the [rendering](../README.md) collection. Used by the [rendering demo](../README.md) and by [meshoptimizer](../../meshoptimizer/README.md).
