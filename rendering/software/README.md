# render_software

## Build and run

```sh
odin test . -strict-style -vet   # from rendering/software
```

`RenderParts` draws triangles into a pixel buffer the caller owns (`Target`, sized with `TargetBytes`), with a depth buffer, `Style` (shaded, a color per triangle, normals as colors; edges; smooth normals; normal maps; emissive and occlusion), the base color factor and texture of each part, the normal map of each part, and optional per vertex tangent frames. `Render` is the same without parts.

Part of the [rendering](../README.md) collection.
