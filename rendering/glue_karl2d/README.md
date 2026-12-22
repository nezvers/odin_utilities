# render_karl2d

## Build and run

```sh
odin check . -no-entry-point -strict-style -vet   # from rendering/glue_karl2d
```

The GPU renderer of [rendering](../README.md) for Karl2D, with the same calls as [glue_raylib](../glue_raylib/README.md): `RendererInit`, `ModelUpload`, `ModelDraw`, `ModelPixels`. It uses the 3D layer of the Karl2D fork (`karl2d.r3d_*`, branch `render3d`; upstream Karl2D has none), so Karl2D has to start with `depth_test = true` and `karl2d.r3d_init()` has to be called once (a `DEMO_CAPTURE` run of the demo kit does it itself). The toon light of the layer is turned into the lighting of the software renderer with a ramp texture, so the pictures match (the [rendering demo](../README.md) checks it: a mean difference below 6 of 255 per channel; about 1.1 measured).

Normal maps: the layer bends the normal in its pixel shader with a tangent frame from the screen derivatives of the position and the uv, so a part has one frame per triangle (the raylib glue and `software` smooth it across triangles); the pictures still agree within the limit of the demo check. `ModelDraw` and `ModelPixels` take `normal_maps` to switch them off.

Known limits: shaded only (no triangle colors, normals as colors or edges), no metallic roughness, emissive or occlusion (the layer has none of them), a Mask part is cut out by the layer (`cutout`) but a Blend part is not blended (the layer has no blend state: cut out at 0.5 when textured, else opaque), triangles outside every part are not drawn. The layer culls back faces, so each part is wound to face its vertex normals when it is uploaded (a part that mixes windings shows holes; the software renderer and the raylib glue draw both sides). The first texel of the ramp equals the last one because the shader samples it with a repeating sampler.
