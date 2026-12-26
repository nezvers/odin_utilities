# render_software

## Build and run

```sh
odin test . -strict-style -vet   # from rendering/software
```

`RenderParts` draws triangles into a pixel buffer the caller owns (`Target`, sized with `TargetBytes`), with a depth buffer, `Style` (shaded, a color per triangle, normals as colors; edges; smooth normals; normal maps; emissive and occlusion), the base color factor and texture of each part, the normal map of each part, and optional per vertex tangent frames. `Render` is the same without parts.

Sun and shadow: `Style.light` (toward the light; zero keeps the light above the camera) and `RenderParts(..., shadow = &map)` with a `ShadowMap` (`size`, a `depth` buffer of `ShadowMapBytes(size)` from the caller) filled by `ShadowMapRender(&map, light, vertices, indices, parts)`: the Hard shadow of the GPU glues on the CPU (one map of `SHADOW_MAP_SIZE` around the bounding sphere, both faces cast, Blend parts do not, one filtered 2x2 compare, the same bias and normal offset), so a shadowed GPU picture has a reference. `ShadowLight` answers the lit share of one point.

Part of the [rendering](../README.md) collection.
