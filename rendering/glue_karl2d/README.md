# render_karl2d

## Build and run

```sh
odin check . -no-entry-point -strict-style -vet   # from rendering/glue_karl2d
```

The GPU renderer of [rendering](../README.md) for Karl2D, with the same calls as [glue_raylib](../glue_raylib/README.md): `RendererInit`, `ModelUpload`, `ModelDraw`, `ModelPixels`. It uses the 3D layer of the Karl2D fork (`karl2d.r3d_*`, branch `render3d`; upstream Karl2D has none), so Karl2D has to start with `depth_test = true` and `karl2d.r3d_init()` has to be called once (a `DEMO_CAPTURE` run of the demo kit does it itself). The toon light of the layer is turned into the lighting of the software renderer with a ramp texture, so the pictures match (the viewer of [meshoptimizer](../../meshoptimizer/README.md) checks it: a mean difference below 6 of 255 per channel; about 1.4 measured).

Known limits: shaded only (no triangle colors, normals as colors or edges), no normal (the layer has none), metallic, emissive or occlusion maps, no transparency, triangles outside every part are not drawn. The layer culls back faces, so each part is wound to face its vertex normals when it is uploaded (a part that mixes windings shows holes; the software renderer and the raylib glue draw both sides). The first texel of the ramp equals the last one because the shader samples it with a repeating sampler.
