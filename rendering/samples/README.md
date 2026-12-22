# render_samples

## Build and run

```sh
odin test . -strict-style -vet   # from rendering/samples
```

Test meshes made in code, so a renderer test or a mesh tool script needs no downloaded asset: `SampleMake(kind, allocator)` returns a torus (20 thousand vertices, 40 thousand triangles) with the material of the kind and PNG files for its textures (`Torus` no material, `Checker` a base color texture, `Bumpy` a normal map of stripes, `Leafy` an alpha mask, `Glassy` a blended color, `Glowing` an emissive and an occlusion map). `Part.image` and `Part.maps` count into `Sample.images` like the mesh tools do (1 + the index). `TorusMake` is the torus alone, `SampleDestroy` frees a sample.

The renderers draw them in the [rendering demo](../README.md); `meshoptimizer` saves them as .glb files for its viewer script.

Part of the [rendering](../README.md) collection.
