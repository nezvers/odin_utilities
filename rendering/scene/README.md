# render_scene

## Build and run

```sh
odin test . -strict-style -vet   # from rendering/scene
```

A scene for the GPU drawers, framework agnostic: cubes, spheres, capsules and world space triangles as 96 byte instances (six vec4, the layout of the official Box3D samples' instance structs), the settings of the look (sun, exposure, tone curve saturation, sky light, ambient occlusion, float target with MSAA, dither, depth prepass) and the values a drawer takes per frame. The glues of `rendering` draw it with a depth buffer, the sun, the sky light, sun shadows, ambient occlusion and the tone map.

- `Scene` on the caller's arrays (`SceneInit`): `SceneAppend` puts an opaque instance at the front of its kind's array and a transparent one (alpha under 0.99) at the back, and counts what does not fit in `dropped`; a `highlight` flag copies it for an outline (`SceneHighlight`). `SceneFinish` sorts the opaque cubes, spheres and capsules near to far (a radix sort, for early depth rejection) and the transparent ones far to near; triangles keep their order.
- Instances: `InstanceBox`, `InstanceSphere`, `InstanceCapsule` from the shape's local axes, `InstanceTriangle` from its corners; `ColorLinear` / `SrgbToLinear`, `InstanceMaterial` (metallic, roughness, procedural ground grid).
- `Settings` (`SETTINGS_DEFAULT`), `View` (the camera's basis) and `FrameMake`, which also bakes the sky light into a `Sky` when the sun or the turbidity moved (`SkyInit` on the caller's `SKY_WIDTH * SKY_HEIGHT` pixels: rendering/lighting's atlas plus a row of shadow values).
- Sun shadows: `ShadowMode` (OFF, SIMPLE, CASCADED), `ShadowFit`, `ShadowTexels` (the row `SHADOW_ROW` the shaders read).
- `Measure` (`MeasureBegin`, `MeasureEnd`, `MeasureReport`): what a drawer's render costs per setting, twelve cases (AO off to Ultra, half resolution, without MSAA, float target or prepass) in turns of 30 frames, four rounds, medians printed as `[MEASURE]` lines; the caller waits for the GPU around each timed render.
- `AoResolve` / `AoTimed` let a drawer choose the AO resolution with rendering/lighting's `GtaoAuto`; `SkyCorners`, `CUBE_CORNERS`, `CUBE_INDICES`, `TRIANGLE_CORNERS` for the draws.

```odin
scene: rscene.Scene
rscene.SceneInit(&scene, storage, highlight, {pairs = {pairs[0][:], pairs[1][:]}, scratch = scratch[:], keys = keys[:]})
rscene.SceneClear(&scene)
rscene.SceneAppend(&scene, .CUBE, rscene.InstanceBox(axes, center, rscene.ColorLinear(color), rscene.InstanceMaterial(0, 0.5)))
rscene.SceneFinish(&scene, eye)
frame: rscene.Frame = rscene.FrameMake(view, settings, &sky)
```

Imports `rendering/lighting` and `rendering/shaders`. `box3d_physics` records its shapes into it.

Part of the [rendering](../README.md) collection.
