# render_raylib

## Build and run

```sh
odin check . -no-entry-point -strict-style -vet   # from rendering/glue_raylib
```

The GPU renderer of [rendering](../README.md) for raylib. `ModelUpload` puts a mesh of `render_mesh` (vertices, indices, parts) and its decoded textures on the GPU once, `ModelDraw` draws it from a `render_camera` orbit camera into the framebuffer that is current, `ModelPixels` draws it into a render texture and copies RGBA pixels (for a `demo_kit` texture or a test). One shader lights it like the software renderer: a light above the camera on the left, 0.22 ambient, two sided, the base color factor times the base color texture. The [rendering demo](../README.md) shows the two side by side and checks that their pictures match (a mean difference below 6 of 255 per channel; about 1 measured).

Raylib meshes take 16 bit indices, so a part is uploaded as chunks of triangles without an index buffer (the GPU holds three vertices per triangle).

Transparency: a Mask part discards the pixels under its alpha cutoff; a Blend part is drawn after the others, far chunk to near chunk, without writing depth (the triangles inside of one chunk are not sorted: use Mask where the order matters).

Pose: `ModelPose(&model, vertices)` takes the vertices of `ModelUpload` in the same order with new places and normals (an animated glTF model through `model_io.GltfPose`) and writes them into every chunk on the GPU; the bounds for the shadow map and the blend order follow, uv and textures stay. The rendering demo plays the Adventurer with it.

Normal maps: the shader bends the normal with the tangent frames of the vertices (`render_mesh` `VertexFrames`), the same way as `software`; `ModelDraw` and `ModelPixels` take `normal_maps` to switch them off.

Shadows: `ModelDraw(..., shadows = .Hard, light_direction = sun)` (`.Soft`: the 16 tap kernel; `.Cascaded`: four cascades fitted to the view, for a model larger than the view) lets the model cast on itself (desktop GL; the web build of raylib is WebGL 1 without a depth compare, there the switch does nothing). One depth map of 2048 texels around the bounding sphere of the model, read with one hardware compare per pixel (a 2x2 filter); half a texel of depth bias and a normal offset. `light_direction` (toward the light, world space) gives a sun that stays while the camera turns: the default light sits above the camera, so what it shadows is hidden behind the model. The few GL calls rlgl lacks (a depth texture with a compare mode, a framebuffer without color, the caller's framebuffer) come from the system GL library (`shadow_gl.odin`).

Sky light (desktop GL): `ModelDraw(..., light_direction = sun, environment_pixels = atlas[:])` with `atlas: [rlight.ENVIRONMENT_WIDTH * rlight.ENVIRONMENT_HEIGHT][4]f32` of the caller lights the model by the image based light of a Preetham sky (`rlight.EnvironmentBake`, baked when the light moved: give a fixed sun) in place of the flat ambient, scaled to its brightness for a surface that faces up.

Ambient occlusion of the sky light (desktop GL): `ModelDraw(..., environment_pixels = atlas[:], ambient_occlusion = true)` draws the opaque and masked parts once more into a depth prepass, runs the passes of `AmbientOcclusion` (`ambient_occlusion.odin`, rendering/lighting's settings with the radius of the model's bounding sphere, `rlight.GtaoModelSettings`) and darkens the sky light by the visibility at each pixel (kept under 1); a part's own occlusion map darkens it too, blended parts keep their light. Quality and resolution: `renderer.ao_quality` (High from `RendererInit`) and `renderer.ao_resolution` (`rlight.GtaoResolution`: Auto, the default, times the full resolution passes on 9 draws after 30 warm ones between two waits for the GPU and turns to half resolution when they take over 1.5 ms, as box3d does; Full or Half force it); `ModelOcclusion(&renderer)` says whether the last draw had it and at which resolution.

Render targets (render_target.odin): `RenderTarget` with `TargetFit(target, width, height)` (made again only when the size changes), `TargetRead(target, pixels, opaque)` (RGBA8, top row first, straight from the framebuffer with `glReadPixels` on the desktop, no allocation; raylib's allocating read on the web), `TargetReadPixel` (a probe), `TargetUnload`. The same calls as glue_karl2d's.

Instanced drawing (instances.odin), shared by box3d_physics, the GPU particles, gaussian_splats and spatial/impostor: `InstanceBufferLoad` (capacity slots of a stride, made once), `InstanceBufferUpdate` (a run of slots), `InstanceShapeLoad` (corners and optional u16 indices) or `InstanceShapeLoadVertices` (interleaved attributes), the rows of the buffer at a location with divisor 1, `InstanceShapeDraw(shape, first, count)` with the caller's shader enabled (any first slot: the rows are pointed there, GL ES and WebGL have no base instance), `InstanceShapeAttach` moves a shape onto a bigger buffer, `InstanceMvp` is the `mvp` raylib's DrawMesh would give. Unlike `DrawMeshInstanced` nothing is made or freed per draw; an instance mat4 goes in as its columns (DrawMeshInstanced transposed a `rl.Matrix`).

`ShadowMap` (shadow_map.odin) is the map on its own, for a drawer with casters of its own: `ShadowMapResize`, `ShadowMapBegin` (keeps the current framebuffer and viewport), `ShadowMapCascade(c, count)` (up to four cascades in the quadrants, a viewport each), `ShadowMapEnd`; bind `.texture` to a `sampler2DShadow`. box3d_physics draws its cascades with it.

Known limits: shaded only (no triangle colors, normals as colors or edges), the metallic roughness look is a Blinn Phong highlight from the camera direction (no reflections; a part with no metal factor and no map keeps the plain look), triangles outside every part are not drawn. Builds for the web (the shader has a GLSL ES 1.00 version), not tried in a browser.

Ambient occlusion (`ambient_occlusion.odin`, desktop; `AO_AVAILABLE` is false on the web): `AoLoad`, then every frame `AoFit(&ao, width, height)`, `AoDepthBegin`, your opaque draws with a shader that writes the positive linear view depth to its red channel, `AoDepthEnd`, `AoRun(&ao, settings, fov_y_degrees)`; the visibility is `ao.result` (an R32F texture), read with `texelFetch` at `gl_FragCoord` and multiplied into the ambient light. The passes are rendering/shaders' XeGTAO in full screen triangles; the caller's framebuffer and viewport are put back. box3d_physics uses it.

Overlays (`overlay.odin`, desktop, as the ambient occlusion): lines and points of a `projected` list that keeps them in world space (`rp.ListOverlays`), drawn after the scene with rendering/shaders' `overlay.glsl` against the linear view depth of the occlusion's prepass: `OverlaysLoad(&o, capacity)`, then into the scene's framebuffer `OverlaysDraw(&o, items, view_proj, view, fov_y_degrees, width, height, ao.depth.texture)`. Thickness in pixels or world units, hidden, dimmed to a quarter or dashed behind the scene (`rp.LineEx`, `rp.PointEx`), anti-aliased, premultiplied blend. On the web the load fails and the caller keeps the screen list.

`GpuWait()` waits until the GPU finished what was sent before (glFinish; nothing on the web), for timing a draw.
