# render_karl2d

## Build and run

```sh
odin check . -no-entry-point -strict-style -vet   # from rendering/glue_karl2d
```

The GPU renderer of [rendering](../README.md) for Karl2D, with the same calls as [glue_raylib](../glue_raylib/README.md): `RendererInit`, `ModelUpload`, `ModelDraw`, `ModelPixels`. It uses the 3D layer of the Karl2D fork (`karl2d.r3d_*`, branch `render3d`; upstream Karl2D has none), so Karl2D has to start with `depth_test = true` and `karl2d.r3d_init()` has to be called once (a `DEMO_CAPTURE` run of the demo kit does it itself). The toon light of the layer is turned into the lighting of the software renderer with a ramp texture, so the pictures match (the [rendering demo](../README.md) checks it: a mean difference below 6 of 255 per channel; about 1.1 measured).

Render targets (render_target.odin): `RenderTarget` with `TargetFit(target, width, height, format)` (made again only when the size or format changes; the layer's default format is RGBA32F, `.RGBA_8_Norm` is enough for a picture that is shown), `TargetRead(target, pixels, opaque)` (RGBA8, top row first, into the caller's buffer through the fork's `r3d_read_pixels_into`), `TargetUnload`. The same calls as glue_raylib's.

Pose: `ModelPose(&model, vertices)` takes the vertices of `ModelUpload` in the same order with new places and normals (an animated glTF model through `model_io.GltfPose`) and writes them into every chunk on the GPU; the bounds for the shadow map and the blend order follow, uv and textures stay. The rendering demo plays the Adventurer with it.

Normal maps: the layer bends the normal in its pixel shader with a tangent frame from the screen derivatives of the position and the uv, so a part has one frame per triangle (the raylib glue and `software` smooth it across triangles); the pictures still agree within the limit of the demo check. `ModelDraw` and `ModelPixels` take `normal_maps` to switch them off.

Shadows: `ModelDraw(..., shadows = .Hard, light_direction = sun)` (`.Soft` and `.Cascaded` too, through the layer's kernel) as in the raylib glue, through the sun shadow of the layer (`r3d_shadow_begin`/`r3d_shadow_end`: one depth map fitted to the view up to the far side of the model, one hardware compare per pixel on D3D11, GL and WebGL2). Both glues draw the same shadow (the demo's `renderers_shadows` pictures).

Sky light: `ModelDraw(..., light_direction = sun, environment_pixels = atlas[:])` as in the raylib glue, through a custom shader of the layer (`shaders/model_sky.glsl` and `.hlsl` with rendering's `r_ibl`).

Ambient occlusion of the sky light: `ModelDraw(..., environment_pixels = atlas[:], ambient_occlusion = true, target = &my_target)` as in the raylib glue (a prepass with `shaders/model_depth.*`, the passes of `AmbientOcclusion`); the passes draw into targets of their own, so `target` names the render target the model is drawn into (nil: the window), set again after them. `ModelPixels` passes its own. The visibility goes in the layer's user texture (`R3d_Material.user_texture`) and multiplies a part's own occlusion map, as in the raylib glue. Quality and resolution: `renderer.ao_quality` (High from `RendererInit`) and `renderer.ao_resolution` (`rlight.GtaoResolution`: Auto, the default, times the full resolution passes on 9 draws after 30 warm ones between two waits for the GPU (`GpuWait` on `renderer.ao_probe`) and turns to half resolution when they take over 1.5 ms, as box3d does; Full or Half force it); `ModelOcclusion(&renderer)` says whether the last draw had it and at which resolution.

Known limits: shaded only (no triangle colors, normals as colors or edges), the metal look is a GGX highlight (the sun term of the Box3D samples, `r_sun_specular` of rendering/shaders) and no reflections without the sky light, a Blend part is cut into pieces of 128 triangles that are drawn after the others, far to near by their centers, triangles outside every part are not drawn. Emissive, occlusion, metal, blend and double sided parts are material fields of the 3D layer of the fork (`R3d_Material.emissive`, `occlusion_map`, `metal`, `blend`, `double_sided`; the layer flips the normal of a back face), every part is drawn double sided like `software` does. The first texel of the ramp equals the last one because the shader samples it with a repeating sampler.

Ambient occlusion (`ambient_occlusion.odin`, D3D11, GL and WebGL 2): the same steps as the raylib glue (`AoLoad`, `AoFit`, `AoDepthBegin`, your prepass between `r3d_begin_scene` and `r3d_end_scene`, `AoRun(&ao, settings, fov, camera)`, `ao.result`). The targets are RGBA32F (the layer's float format), cleared to 0, which the passes read as the sky; each pass is one instance of a triangle over its target with the GTAO rows in its instance texels, the inputs in the material maps with `nearest` set (a float texture stays complete on WebGL). Read `ao.result` as a nearest material map (box3d_physics: the occlusion map) at the fragment's pixel.

Overlays (`overlay.odin`, D3D11, GL and WebGL 2): the lines and points of the raylib glue's `overlay.odin`, the same arithmetic (`shaders/overlay_karl2d.*` around rendering/shaders' `overlay.glsl` / `.hlsl`): `OverlaysLoad`, `OverlaysUpload(&o, items)` before `r3d_begin_scene`, `OverlaysDraw(&o, items, fov_y_degrees, ao.depth.texture.texture)` inside the scene after it; the depth goes in the user texture, the shader writes the nearest depth so the layer's test always passes.

Highlight (`highlight.odin`, D3D11, GL and WebGL 2): the outline of the raylib glue's `highlight.odin`, the same arithmetic (`shaders/highlight_karl2d.*` around rendering/shaders' `highlight.glsl` / `.hlsl`): `HighlightLoad`, `HighlightFit`, `HighlightDepthBegin(&h)` sets and clears the R32F target, the caller draws the selected shapes with its depth materials in a scene of its own, then `HighlightDraw(&h, color, thickness_px)` inside the main scene; the mask goes in the albedo slot (nearest), the shader writes the nearest depth.

World text (`world_text.odin`, D3D11, GL and WebGL 2): the labels of the raylib glue's `world_text.odin`, the same arithmetic (`shaders/world_text_karl2d.*` around rendering/shaders' `world_text.glsl` / `.hlsl`): `WorldTextLoad`, `WorldTextUpload(&t, glyphs)` before `r3d_begin_scene`, `WorldTextDraw(&t, glyphs)` inside the scene; the atlas is the albedo (linear), the shader writes the nearest depth.

`GpuWait(&probe)` waits until the GPU finished what was sent before (the layer has no finish call: a 1x1 target the caller keeps is cleared and read back), for timing a draw.
