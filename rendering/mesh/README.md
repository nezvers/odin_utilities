# render_mesh

## Build and run

```sh
odin test . -strict-style -vet   # from rendering/mesh
```

the types that renderers and mesh tools share: `Vertex` (position, normal, uv) and `Part` (a range of the index buffer with one material: base color factor, base color image, metallic, roughness, emissive, alpha mode, double sided, and the normal, metallic roughness, emissive and occlusion textures). Images are referred to by a slot number (1 + an index into the images the caller keeps, 0 for none). `meshoptimizer` aliases these types. `TriangleFrame` and `VertexFrames` make the tangent frames of the vertices from the uvs (what a normal map needs; used by `software` and `glue_raylib`). `MeshIndexChunk` cuts a triangle list into chunks for 16 bit index buffers by vertex reuse (raylib's meshes).

Part of the [rendering](../README.md) collection.
