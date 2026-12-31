# rendering TODO

The splat work lives in `gaussian_splats/TODO.md`.

- [x] Sun shadows in the Karl2D 3D layer (2026-12-26, fork commit "RENDER3D: sun shadows"): `R3d_Environment.shadow` (Off, Simple), `r3d_shadow_begin/end` around the caster draws, a depth texture with a compare sampler on D3D11, GL and WebGL2 (one hardware tap), `r3d_sun_shadow` for custom shaders; the fork's RENDER3D.md "Sun shadows" has the details.
- [x] Sun shadows for the raylib renderer (2026-12-26): `glue_raylib` and `glue_karl2d` take `shadows` and `light_direction` (a fixed sun) in `ModelDraw`; one depth map with a hardware compare in both; the demo has a "Sun and shadows" switch, a check and the `renderers_shadows` pictures.
- [x] (done 2026-12-26, `software/shadow.odin`, the demo compares with shadows on) Shadows in the `software` renderer (a depth map from the light with its own rasterizer, one bilinear compare per pixel), so the demo can compare the shadowed pictures too; today they are GPU only and the comparison runs with them off.
- (later: waits for a raylib web build; raylib in a browser needs emscripten, which nothing in the repository builds, so no page draws with raylib and the code could not be run) Shadows of the raylib glue on the web: raylib draws WebGL 1 there (GLSL 100, no depth compare); a depth packed into RGBA8 as box3d_physics does, with four fetches, would bring them.
- Cascaded mode in the Karl2D layer done (2026-12-26): `R3d_Shadow_Mode.Cascaded` (PSSM, up to four quadrants of one map, a viewport per cascade, `r3d_shadow_cascades/cascade`, a 10 % blend band), see RENDER3D.md "Sun shadows"; box3d_physics CASCADED uses it. The rendering glue keeps `.Simple` (one model).
- [x] (done 2026-12-26: `rlight.ShadowQuality` Hard, Soft, Cascaded in both glues) Shadow quality choice in `ModelDraw` for both glues: today one map fitted to the model's bounding sphere and one 2x2 hardware compare per pixel. Add a softer option with the 16 tap 7x7 kernel that box3d_physics uses (`b3_shadow_pcf`), and a cascaded option (the layer's `.Cascaded` on Karl2D, quadrants and a viewport per cascade on raylib) for a model larger than the view (a level or a terrain), where one sphere-fitted map is too coarse near the camera.

## Rendering as the base (decided 2026-12-26)

Every general 3D feature lives here; `box3d_physics` and the other drawing libraries import it and keep only their own parts (shape kinds, impostor tracing, instance layouts) as hooks or overrides. Today box3d_physics holds the most complete copy (its phases 2 and 3), so it is moved here step by step; each step keeps the box3d captures as stored.

- [x] Step 1, raylib shadow map (2026-12-26): `ShadowMap` in `glue_raylib/shadow_map.odin` (resize, begin with the caller's framebuffer and viewport kept, a viewport per cascade, end); `ModelDraw` and box3d_physics' casters use it, box3d's copy of the GL calls is gone. No stored picture changed.
- [x] Step 2, framework agnostic lighting piece (2026-12-26): `rendering/lighting` (`render_lighting`) with the sun shadow fit of box3d_physics (`ShadowFitCascades`, `ShadowFitSlice`, `ShadowSplit`, `ShadowProject`, `ShadowQuadrant`); box3d keeps its mode constants and atlas row (`GpuShadowSettings`, `GpuShadowTexels`); `glue_karl2d/shadow_fit_test.odin` holds it equal to the layer's fit. No stored picture changed.
- [x] Step 3a, shared shader library (2026-12-26): `rendering/shaders` (`LIGHTING_GLSL`, `LIGHTING_HLSL`): the PBR sun term, AgX (`r_tonemap`), the Preetham sky and the 16 tap kernel (`r_shadow_pcf` with the drawer's `R_SHADOW_TAP`) moved out of box3d_physics' shaders; box3d keeps its shapes, IBL reads and cascade choice. No stored picture changed (raylib, Karl2D D3D11; Karl2D GL and the web page ran their scripts).
- [x] Step 3b, shadow quality in `ModelDraw` (2026-12-26): `shadows: rlight.ShadowQuality` (Off, Hard, Soft, Cascaded) on both glues. raylib: Hard one 2048 map around the model with one 2x2 compare (as before), Soft a 1024 map read with the 16 tap kernel of `rendering/shaders`, Cascaded four 2048 cascades in a 4096 map fitted to the view by `rendering/lighting` with the kernel and a 10 % blend band. Karl2D: through the layer's modes (Soft since the item below). The demo's "Shadows:" button cycles them; its script checks each darkens where the torus hides the sun and that Soft softens the edge (raylib), pictures `renderers_shadows_soft`, `renderers_shadows_cascaded`. Found on the way: `ShadowMapResize` unbound the caller's render texture (it keeps it now).
- [x] Soft shadows on Karl2D (2026-12-26): the fork's `R3d_Shadow.soft` (the 16 tap kernel in `r3d_sun_shadow_lookup`, GLSL and D3D11, `sun_shadow_kernel` in the globals; d3d11, gl and WebGL2 agree in `toon_scene`); `ModelDraw(.Soft)` asks for it on a 1024 map, `.Cascaded` with it too, so both glues draw the three alike.
- [x] Step 4a (2026-12-26): the bake (Preetham sky, octahedral prefilter, SH, BRDF table) is `rendering/lighting/environment.odin` with the caller's buffer (`EnvironmentBake`, `EnvironmentUpdate`), its tests moved along; box3d keeps an atlas of one more row for its shadow values.
- [x] Step 4b (2026-12-26): the shader reads of the atlas are rendering's `r_ibl_*` (`LIGHTING_GLSL` / `LIGHTING_HLSL` under `#ifdef R_IBL_TEXEL`); box3d defines the texel fetch, its pictures did not change (raylib, Karl2D D3D11, GL, web).
- [x] Step 4c (2026-12-26): `ModelDraw(..., environment_pixels)` lights the model by the sky on raylib (desktop) and Karl2D (custom layer shader `glue_karl2d/shaders/model_sky.*`), scaled to the flat ambient (`rlight.EnvironmentAmbientScale`); demo switch "Sky light (GPU)", check and pictures `renderers_sky`.
- [x] Sky light on the web, Karl2D: works on WebGL (checked 2026-12-26 by the page script: blue shift 2.7 of 255, brightness 1.30, as on the desktop).
- (later: waits for a raylib web build, as the shadows above) Sky light of the raylib glue on the web: its GLSL 100 shader (no texelFetch: a texture2D read at texel centres).
- [x] Step 5, instanced drawing on raylib (2026-12-26): `glue_raylib/instances.odin` (`InstanceBuffer` made once and updated by runs, `InstanceShape` with corners or interleaved vertices, rows at a location with divisor 1, a draw from any slot, `InstanceShapeAttach` to a bigger buffer, `InstanceMvp`). box3d_physics, particles_gpu_3d, particles_gpu_2d, gaussian_splats and spatial/impostor (cards and near meshes) draw with it; splats and impostor no longer make and free a buffer every draw (`DrawMeshInstanced`). Karl2D already has the layer's instance buffer. No stored picture changed.
- [x] Step 6a, render targets (2026-12-26): `RenderTarget` in both glues (`render_target.odin`: `TargetFit` made again only on a new size or format, `TargetRead` top row first into the caller's buffer, `opaque`; raylib `TargetReadPixel`). raylib reads with `glReadPixels` straight into the buffer and turns the rows in place (raylib's `LoadImageFromTexture` allocated a picture every read; still used on the web); Karl2D through the fork's new `r3d_read_pixels_into`. The rendering glues, box3d_physics, and the demos of gaussian_splats, both GPU particle pieces and spatial/impostor use it.
- [x] Step 6b, skinned draw lit by the shared shaders (2026-12-26): `model_io.GltfPose` poses the vertices of a `gltf_models` Model (skinned by its joints, else its node's world matrix) in the order `MeshLoadModel` gives them; `ModelPose` of both glues writes positions and normals of every chunk again (raylib `UpdateMeshBuffer`, Karl2D the fork's new `r3d_mesh_update_vertices`), so `ModelDraw` with sun, shadows and sky light draws an animated character. The rendering demo plays the Adventurer's first animation ("Play animation", picture `renderers_walk`, both views agree within 0.95 of 255).
- [x] Step 6c (2026-12-26), done as below: both gltf_models glues are a `Drawer` over `model_io.MeshFromGltf`, `GltfPose`, `ModelPose` and `ModelDraw`; pictures `3d_models_model_start` stored again (rendering's look). The plan was: `glue_raylib/models3d_raylib.odin` (CPU skinning and Lambert shading in rlgl immediate mode) and `glue_karl2d/models3d_karl2d.odin` (a Karl2D mesh made and destroyed per primitive every frame, dynamic arrays) become thin wrappers over `ModelUpload` + `GltfPose` + `ModelPose` + `ModelDraw`, or go and their demos call rendering; the posing then costs one upload of positions and normals a frame instead of a mesh per primitive.
- [x] Step 7, ambient occlusion (2026-12-27): XeGTAO of the official samples in `lighting` (constants), `shaders` (the passes, GLSL and HLSL) and both glues (`AmbientOcclusion`: prepass target, depth levels, main pass, denoise), fragment passes since no target has compute shaders; box3d_physics phase 4 uses it (on by default, as official). See AGENTS.md "Ambient occlusion".
- [x] (done 2026-12-27 on Windows) Cost of the ambient occlusion passes: `-define:B3_MEASURE` of the box3d demo (box3d_physics/AGENTS.md "Measuring the GPU scene"); High costs 0.60 ms raylib, 0.71 Karl2D GL, 0.66 D3D11 (2.00 before the passes got instance buffers of their own) at 1280 x 720.
- [x] (done 2026-12-27) The same measurement on a Steam Deck: AO High costs 4.1 ms on raylib and 5.6 on Karl2D GL (Medium 3.1 / 4.4, Ultra 8.5 / 10.2), the scene itself 2.2 ms: too big a share of a 60 Hz frame.
- [x] (done 2026-12-27) The AO term and the packed edges in 8 bits (work and denoise targets RGBA8 on Karl2D, RG8 / R8 on raylib; the last denoise pass keeps a float target, it scales up to 1.5). Steam Deck, box3d Large Pyramid, AO High over off: Karl2D GL +5.62 to +4.52 ms, raylib +4.12 to +3.91 (Medium +4.43 to +3.36 and +3.15 to +2.76); the goldens did not change.
- [x] (done 2026-12-27) The AO depth targets R32F on Karl2D (the fork takes R and RG render textures since then; GL gives the format its own internal format). Steam Deck, Karl2D GL, AO over off: High +4.55 to +4.29 ms, Medium +3.39 to +3.12, Ultra +9.18 to +8.96; the pictures are the same on D3D11 and GL. Karl2D GL still costs about 0.4 ms more than raylib (+3.91) at High: not the targets any more.
- [x] (done 2026-12-27) The rows of the main AO pass baked as literal constants, measured on the Deck: the gap of the Karl2D GL main pass over raylib's is not the way the parameters arrive (numbers and variants in AGENTS.md, Ambient occlusion), so per draw uniforms in the fork would not close it.
- [x] (done 2026-12-28: plain uniforms, 0.08 ms left) The 0.25 ms left of the Karl2D GL main AO pass over raylib's on the Deck (2.77 / 2.52 ms with the settings baked). Found 2026-12-27 in the compiled code (`AMD_DEBUG=ps,asm,stats MESA_SHADER_CACHE_DISABLE=true`, see AGENTS.md): radeonsi copies the values of plain uniforms into the program (`InlineUniforms: 2` in raylib's stats), so raylib's loop counts are constants to the driver; the layer's varyings and uniform block get none of that, and baking the counts or reading them from `material.user` made the Karl2D pass slower. Next try: plain (default block) uniforms for a custom shader of the layer (fork, `R3d_Shader`: a setter by name), the rows of the AO passes through them, as raylib has them.
- [x] (done 2026-12-27) The settings of the main AO pass as constants in its text, one program per setting (rows 2, 3 and 4.xy without the two loop counts; the view rows 0, 1 and 4.zw stay dynamic): 0.19 ms less in both glues on the Deck at full resolution (main pass 2.94 to 2.75 Karl2D GL, 2.68 to 2.50 raylib), less at half, which Auto picks there. A compile per new setting: `ModelDraw` scales the radius per model, box3d keeps one.
- [x] (done 2026-12-27) `GtaoSettings.half_resolution`: the main and denoise passes on depth level 1 and `r_gtao_upsample` (a pass of its own: bilinear weights times depth closeness) back to the view; off by default, box3d's `gpu_render.ao_half`. Steam Deck, AO over off: High Karl2D GL +4.26 to +1.58 ms, raylib +3.95 to +1.44 (Medium +3.09 to +1.33, +2.81 to +1.18); Windows desktop High about half (0.52 to 0.28 GL, 0.47 to 0.23 D3D11, 0.55 to 0.32 raylib); box3d pictures with it on differ from full in at most 1 340 pixels, no visible halo.
- [x] (done 2026-12-27) Half resolution AO where it pays: `GtaoAuto` (lighting) times the full resolution passes and chooses half over 1.5 ms; box3d's default `ao_resolution` AUTO. Steam Deck: half (Karl2D GL 4.5 ms, raylib 4.1 at full); a Windows desktop: full (0.68 ms); the headless browser's CPU WebGL decides too (the page script checks it).
- [x] (done 2026-12-27) Ambient occlusion in `ModelDraw` of both glues: `ambient_occlusion = true` with the sky light, a prepass of the opaque and masked chunks, the passes with `rlight.GtaoModelSettings` (the radius of the bounding sphere), the sky light times the visibility kept under 1. Demo switch "Ambient occlusion" over the GPU view (with the sky light), its check `occlusionShows` and pictures `renderers_ambient_occlusion`: raylib 6 206 pixels darker, Karl2D D3D11 6 095, GL 6 198, none lighter; the WebGL page passes. Quality and resolution (2026-12-27): `renderer.ao_quality`, `renderer.ao_resolution` (`rlight.GtaoResolution` Auto by `GtaoAuto` as box3d, Full, Half; `rlight.GtaoResolve`), `ModelOcclusion`; demo switch "Half resolution", picture `renderers_ambient_occlusion_half`: raylib 6 171, Karl2D D3D11 6 025, GL 6 161 pixels darker at half. Auto decided on a Steam Deck (2026-12-27, step `occlusionAutoDecides`): half at 1280 x 720 (raylib 4.2 ms, Karl2D GL 4.7) and at the 490 x 540 view (1.6, 2.0); a desktop GPU keeps full (0.79, 0.99).
- [x] (done 2026-12-28: `R3d_Material.user_texture`) A texture slot of the Karl2D layer for custom shaders (fork, `R3d_Material`): the model's ambient occlusion takes the occlusion slot, so on Karl2D a part's own occlusion map is not read while it is on (raylib reads both).
- [x] (done 2026-12-28: fork `.RGBA_16_Float`, Karl2D GL on the Deck AO off 2.69 -> 2.40 ms, the target now +0.05 / +0.10 ms; Karl2D WebGL tone maps from it too) A half float render texture format in the Karl2D fork (RGBA16F, GL and D3D11; WebGL 2 renders into it with EXT_color_buffer_float and blends into it without EXT_float_blend), and `ToneMap` of glue_karl2d on it: the RGBA32F scene target costs 0.34 to 0.39 ms on a Steam Deck (box3d Large Pyramid, Karl2D GL, AO off, the measure cases without a float target), raylib's RGBA16F nothing measurable (2026-12-28); in a browser it would also lift the float32 blend limit that keeps the web on per fragment tone mapping.

## Finishing rendering (2026-12-30)

A review of what a game needs from rendering that it does not give yet. Two frame paths exist side by side: `SceneDraw` (the shapes
of `rscene`: casters, MSAA prepass, AO, float target with MSAA, tone map, sky, overlays, outline, labels, Burley + GGX) and `ModelDraw`
(a textured mesh lit to match the `software` renderer: Lambert sun, flat or sky ambient, no tone map, unindexed chunks on raylib, "not for
a game level"). A game scene has both, plus the drawing libraries' own passes, in one frame. Order: the first two are the frame, the rest
build on it.
- [x] (done 2026-12-30: `scene_models.odin` in both glues, AGENTS.md "Scene drawers"; pictures `scene_*` on raylib, Karl2D, Karl2D GL) Models in the scene: `SceneInputs` takes uploaded models with a transform each (a `Model` of `ModelUpload`, posed by `ModelPose`),
  drawn by `SceneDraw` with everything the shapes get: into the shadow casters (Mask parts with their holes), the AO and MSAA prepass,
  the multisampled float target lit by `brdf_evaluate` (Burley diffuse, GGX sun, the sky's Burley term: no `R_IBL_LAMBERT`) and tone
  mapped once, Blend parts sorted in with the transparent shapes. Normal, occlusion, emissive and metallic roughness maps as `ModelDraw`
  has them. The Scene demo shows a textured model (the Adventurer walking, the torus of `samples`) among the shapes, with checks (casts
  and takes shadow, darkened by AO, tone mapped) and pictures on raylib, Karl2D, Karl2D GL and the web page. `ModelDraw` stays the viewer
  that matches `software`.
- [x] (done 2026-12-30: `rmesh.MeshIndexChunk`, glue_raylib `ModelUpload`; Blend parts in chunks of 128 triangles as on Karl2D, picture `renderers_glassy` of raylib) Indexed meshes on raylib: a part as chunks of at most 65 535 vertices with a 16 bit index buffer each (split in rendering by vertex reuse: it imports no
  meshoptimizer), instead of three vertices per triangle; a level mesh then costs its vertex count, not three times its triangles. Needed
  by the item above for anything bigger than a character.
- [x] (done 2026-12-30: picture `renderers_glassy` of raylib and Karl2D, check `streakPixels`: 106 / 113 thin streak pixels with one pass, 0 / 23 with two) Blend parts in two passes, back faces then front faces, in `ModelDraw` and the scene drawers of both glues (three.js, Filament `twoPassesTwoSides`, Babylon `separateCullingPass`; Godot and Unreal sort per object only).
- [x] (done 2026-12-31) A depth first option per Blend part: `rmesh.Part.depth_first` (not stored in a file). The depth of every depth first chunk of the model goes in first (raylib: blend factors zero and one with the depth mask on, Karl2D: `depth_only` material), then their colour far to near where the depth is equal, so only the nearest layer shows (Glassy torus: no streaks, one layer; picture `renderers_glassy_one_surface`). Also in the scene drawers' models. The depth is per model, not per part: depth first parts of one model show only the nearest of them. The default stays two passes.
- [x] (done 2026-12-30: `SceneInputs.hook` / `SceneHookView` in both glues, the Scene demo's markers and picture `scene_hook`; particles_gpu_3d, gaussian_splats and spatial/impostor draw through it since, below) The caller's own draws inside the scene: a hook in `SceneInputs` (a procedure and its data) called in the opaque stage (after
  the shapes, into the same multisampled float target and depth) and in the transparent stage (after the transparent shapes, depth test
  on, no depth writes), with the view, projection and the scene's linear depth (the AO prepass) for soft edges. Then particles_gpu_3d,
  gaussian_splats and spatial/impostor draw lit and tone mapped in one frame with the shapes and models; the Scene demo checks the hook
  with a procedural draw of its own (rendering imports none of them).
- [x] (done 2026-12-30: particles_gpu_3d `SceneDepthFromHook` in both glues, its `scene` demo and picture `particles_gpu_3d_scene`; `rscene.FrameDiffuseLight` lights the blended share) Draw particles_gpu_3d through `SceneInputs.hook` in a scene of its demos.
- [x] (done 2026-12-30: gaussian_splats `HookScene` / `HookSceneOf` in both glues, its `scene` demo and picture `splats_scene`) Draw
  gaussian_splats through `SceneInputs.hook` in a scene of its demos (transparent stage, linear light, the fade by `SceneHookView.depth`).
- [x] (done 2026-12-30: spatial/impostor `Light` / `LightOfHook` in both glues, `rscene.FrameLambertLight`, its `scene` demo and picture
  `impostor_scene`) Draw spatial/impostor through `SceneInputs.hook` (the cards and near meshes in the opaque stage lit by the frame's sun and sky).
- [x] (done 2026-12-30) Hook draws take the sun's shadow on Karl2D: the layer's own `r3d_sun_shadow` in custom shaders, no fork change (a hook shader needs no
  receiving side of ours there, only that call): the impostor plants and the particles (raylib: `SCENE_HOOK_SHADOW_GLSL`). Splats take no shadow (they are not lit); particles and splats cast on raylib (`.SHADOW` stage), not in `.DEPTH` (by design: the `.DEPTH` texture is also what they fade against (`SceneHookView.depth`), so a particle or splat that wrote itself into it would fade against itself, and soft puffs are no occluders for the AO).
- [x] (done 2026-12-30) The particles and splats in the scene drawer cast into the sun's cascades on both frameworks (raylib: `SceneCastFromHook`, `DrawerCast`; Karl2D: the same names in its glues; the layer drops blended materials from its shadow pass, so a cast is an opaque draw that the shader cuts out; they take the sun's shadow on both).
- [x] (done 2026-12-31: `splats.CastSelect` in `gaussian_splats/cast_cull.odin`, used by both scene demos through `SplatsSceneCastSet`; the demo's cloud is in view whole, so it drops 182 of 11 400 and its cost stays: the gain comes with a camera that sees a part of a big cloud: on a Steam Deck looking away from the garden it saves 1.0 ms on raylib and 1.2 ms on Karl2D, gaussian_splats/AGENTS.md) Splat casting costs +1.9 ms on raylib and +2.1 ms on Karl2D for 11 400 splats in 4 cascades (Steam Deck, 2026-12-30; the Karl2D instances are filled once per frame since then, it was +3.0 ms): cast only the splats in the light's footprint for big clouds.
- [x] (done on raylib 2026-12-30) The half resolution pass of particles_gpu_3d in the scene drawer's hook: `HookHalf` (`glue_raylib/half_pass.odin`) makes the
  nearest depth of each 2 x 2 block from `SceneHookView.depth`, the particles go into a half size float target, one pass lays it over the scene's
  target in the TRANSPARENT stage. rendering gives it `SceneHookView.framebuffer` and `HookSurface*` / `HookTriangleDraw` / `HookPassLoad`
  (`glue_raylib/hook_surface.odin`: targets a hook draws into besides the scene's, the web has none). Key R of the scene demo: the smoke at half
  size changes under 1 100 of 22 000 pixels. The effects demo keeps its own half pass and its pictures.
- [x] (done 2026-12-30) The half resolution pass in the Karl2D scene drawer's hook: the layer cannot start another scene inside a hook, so the drawer calls the
  hook in two more stages outside any scene (`SceneHook.half`, `.HALF_DEPTH` before the shadows, `.HALF` after them); the hook sets its own render texture and runs
  its own scene (`gk.HookHalfDepth`, `gk.HookHalfBegin`, composite in `.TRANSPARENT`). A scene consumes the layer's shadow map, so with half on the shadows are made
  twice (once for the half scene, once for the drawer's): measure it before using half where many shapes cast.
- [x] (done 2026-12-31) Measured the half pass of the hook on the Steam Deck: +0.13 ms raylib, +0.58 ms Karl2D for the scene demo's small smoke (particles_gpu_3d/AGENTS.md); it pays for big fills only.
- [x] (done 2026-12-31: `HookSceneHalf` and `splats.ViewHalf` in both splat glues, premultiplied output (`sceneInfo.w`, Karl2D `emissive.z` + 2) and `Premultiplied_Coverage`; the shared half math and both `HookHalf` live in rendering; scene demos key H, check "the splats at half size stay close to the full size picture" (2 200 of 388 000 pixels differ), picture `splats_scene_half`) Splats into the half pass of the hook; the fade reads the half depth with the same shader code, since the half `View` halves focal and size.
- [x] (done 2026-12-31: kept on for both frameworks) MSAA depth prepass default measured on a Steam Deck with the Scene demo (`R_MEASURE`, 1280 x 720, AO off): raylib 6.12 ms with it, 5.81 without (it costs 0.32); Karl2D GL 5.05 / 5.00 and 4.99 / 4.91 (costs 0.05 to 0.08). It pays only where opaque shapes overlap a lot (box3d Large Pyramid: raylib 6.37 -> 6.02, Karl2D 6.61 -> 6.27), so a scene with few overlaps can set `msaa_prepass = false`.
- [x] (done 2026-12-31: `rscene.Light`, `FrameLightAdd`, `LightTexels` in `scene/lights.odin`, `r_local_lights` in `shaders/shapes.glsl` and the HLSL twin, both drawers write the row; Scene demo key L, check and picture `scene_lamp`) A few local lights (point and spot) in the forward shaders: up to 8 in the frame, one loop after the sun's `brdf_evaluate`, range falloff as glTF's KHR_lights_punctual; no shadows from them. More lights would go tiled or clustered forward
  (decided 2026-12-29, no deferred).

- [x] (done 2026-12-31: `LightTilesMake` in `scene/lights.odin`, tile rows in the sky atlas, `r_local_lights` in `shapes.glsl` and the HLSL twin; check `light tiles` against the plain loop, exact on raylib, Karl2D D3D11 and GL, web) Cull the local lights per screen tile. Steam Deck, Scene demo 1280 x 720, AO off, 64 lights: reach 1.0 plain loop 12.8 ms raylib / 11.8 Karl2D, tiles 7.2 / 6.6 (6.0 / 5.2 with no light); reach 2.5 (about 13 lights over each ground pixel) 14.0 -> 11.0 / 12.7 -> 10.2. The cost left is the lights that really overlap a pixel, about +0.075 ms each.
- [ ] (high) Lighting is to be as fast as it can be (user, 2026-12-31): every item below is measured on the Steam Deck with `LIGHTS_STRESS` (64 lights, reach 1.0 and 2.5, `LIGHTS_TILES_OFF` for the plain loop) and kept only if it wins; the numbers to beat are in the done item "Cull the local lights per screen tile".
- [ ] (high) Cheaper work per overlapping light, first part done 2026-12-31 (early out beyond the range or behind the surface, `r_pow5` for the Burley scatter, the loop visiting only the set bits of the mask): Steam Deck, 64 lights, reach 1.0 / 2.5: raylib 7.24 / 10.95 -> 6.87 / 10.48 ms, Karl2D 6.57 / 10.20 -> 6.24 / 9.70 (6.0 / 5.2 with no light). Measured what is left of the 4.5 ms of reach 2.5 (raylib): the loop with one texel fetch per light and nothing else costs 2.3 ms, the other two fetches nothing measurable, the brdf about 0.8 ms (Burley against Lambert 0.35). So the floor is the loop and the position fetch, not the maths. Ideas left: the position and range of the tile's lights in a texel run of the tile itself (no index, no second lookup), fewer lights per pixel by a depth split (next item), half size accumulation. Share `n_dot_v` and the Fresnel base between the lights only if a measure shows it pays.
- [x] (decided 2026-12-31: not taken; the 2D tiles stay) Cluster the lights in depth as well (tiles are 2D only now). Measured on the PC by counting, for each ground pixel of the Scene demo's view with the 64 stress lights, the lights its tile lists (2D tile) and the lights a depth slice would keep (a temporary test, not kept): reach 2.5: 21.2 lights a pixel in the tile, 14.0 with 16 exponential slices, 12.0 with 32, 10.8 with 64, while 4.4 are really in range; reach 1.0: 3.8, 2.9, 2.2, 1.8 against 0.3. Slices cannot get below about 2.5 times the lights in range (a light within the reach in depth and in the narrow column is up to 1.4 reach from the pixel), and 16 slices need 16 times the tile rows (225 rows, 0.9 MB uploaded a frame). With about 0.1 ms an iteration (the loop floor in the item above) 16 slices save about 0.8 ms of 10.5 at reach 2.5 and 0.1 ms at reach 1.0, so it is not worth it for a ground scene. The street of lamps (64 lamps along the view direction, one every 1.5 units, counted the same way): reach 2.5: 4.6 lights a pixel in the tile, 2.8 with 16 slices, 2.2 with 32, 1.7 with 64 (0.6 in range); reach 5: 12.6, 7.1, 6.0, 5.4 (2.6 in range). The saving there is 2 to 5 iterations a pixel, about 0.2 to 0.55 ms at 0.1 ms an iteration, for 16 times the tile rows: not worth it either. Take it up again only if a scene shows more than about 30 lights a pixel in the tile.
- [x] (done 2026-12-31) A tighter tile bound for spots: the smallest sphere through the apex and the rim of the cone (radius range / (2 cos outer), for outers under 60 degrees) instead of the sphere of the range, tested by projecting points inside a cone (`lightTilesSpotTest`); the CPU cull of 64 lights at 3840 x 2160 takes 0.07 ms optimized (`lightTilesTimeTest`), so nothing to skip when the lights stand still. Lights whose range the ground or walls cut stay in the tiles (no scene geometry on the CPU side).
- [ ] (medium) Shadows from a few point and spot lights (not all of them): a depth cube or a spot's depth map for the nearest or strongest ones, chosen per frame, in the same atlas style as the sun's cascades; measured by the cost per shadowed light and the casters it draws.
- [ ] (medium) Half-resolution light accumulation for soft, many-light scenes (the lit result of the lights at half size, upsampled with the depth aware composite of the half pass) when the tiled loop still costs more than the budget; only if the cheaper loop above falls short.
- [x] (decided 2026-12-31: option (c), the half pass stays a key and no default on either framework; no demo or default turns it on) The Karl2D half pass default. Steam Deck, scene demo with the 11 400 splats at 1280 x 720, `-define:SCENE_FOV=<degrees>` makes a bigger fill (a smaller field), full -> half in ms: raylib 47: 15.2 -> 11.4, 25: 19.3 -> 14.2, 15: 22.0 -> 15.0, 8: 22.7 -> 15.6 (saves 3.8 to 7.0 ms); Karl2D 47: 14.7 -> 14.9, 25: 18.8 -> 19.8, 15: 21.9 -> 21.8, 8: 23.2 -> 21.6 (costs 0.2 and 1.0 ms, then saves 0 and 1.5 ms). The particles' small smoke: +0.58 ms on Karl2D. So raylib: the half pass pays from a modest fill on; Karl2D: it never pays much, even at 22 ms of fill, because it keeps about 5 ms of overhead that the raylib one does not have.
- [x] (done 2026-12-31: found, decided limit below) Find the extra cost of the Karl2D half pass. Steam Deck, scene demo with no splat drawn (`CAST_MEASURE`, `MEASURE_HALF`, `HALF_EMPTY`), full against half size: +3.3 ms at 47 degrees, +5.5 ms at 15 degrees. Leaving out the half scene and the composite (`HALF_PARTS`) changes nothing (+3.25 to +3.34 ms), so the cost is the `.HALF_DEPTH` downsample and the second shadow pass, and it grows with the visible scene.
The notes below are decided limits, kept so nobody picks them up as tasks.
- The Karl2D half pass makes the sun's shadows twice (2026-12-31, measured +0.58 ms on a Steam Deck): the layer's scene of the half pass consumes the shadow map, and the half colour must be made outside the main scene, so the drawer makes the map again for its own. No way around it without a fork change (a scene that keeps the map); the raylib half pass has no such cost (+0.13 ms).
- The fixed cost of the Karl2D half pass is +3.3 ms at 47 degrees and +5.5 ms at 15 degrees on a Steam Deck (2026-12-31, no splat drawn): the downsample and the second shadow pass; the half scene and the composite cost nothing measurable. It eats the fill the half pass saves, so on Karl2D it pays only for a very large fill; fixing it needs the fork change above.

## Rendering's own demos (decided 2026-12-30)

Rendering's features are tested, pictured and measured in rendering's demos, not in box3d_physics: rendering covers the features with
procedural shapes and meshes (a few demo assets if needed) and imports nothing but raylib and Karl2D; box3d keeps only what its samples
need to look right. Each step keeps the box3d pictures as stored.
- [x] Step 1 (2026-12-30): `rendering/scene` (`render_scene`): instances, kinds, the opaque and transparent lists on caller storage, the
  sorts, settings, frame, AO resolution choice, sky corners, shadow modes and row, the sky atlas. box3d's `scene_gpu.odin`,
  `scene_shadow.odin` and `scene_ibl.odin` are a layer over it (its `Gpu*` names alias rscene's; `GpuRenderSettings` is `rscene.Settings`
  plus the edge overlay).
- [x] (done 2026-12-30: `rshaders.SHAPES_GLSL`, `rk.SHAPES_KARL2D_GLSL` / `_HLSL`, names `r_` / `R_`) Step 2: the shape shaders (box3d `shaders/shapes.glsl`, `glue_karl2d/shaders/shapes_karl2d.glsl` and `.hlsl`) move to
  `rendering/shaders`; box3d keeps its edge colours.
- [x] (done 2026-12-30: `SceneDrawer`, `SceneDraw` with `SceneInputs` in `glue_raylib/scene_drawer.odin` and `glue_karl2d/scene_drawer.odin`; box3d's glues are thin wrappers) Step 3: the scene drawers move into rendering's glues (`box3d_physics/glue_raylib/box3d_raylib.odin`,
  `glue_karl2d/box3d_karl2d.odin`): casters, prepass, AO, tone map with MSAA, sky, overlays, outline, labels; box3d's glues keep its edges
  and hooks.
- [x] (done 2026-12-30: `demo_common/demo_scene.odin`, the framework drawers in `demo_raylib/scene.odin` and `demo_karl2d/scene.odin`, pictures `scene_default`, `scene_flat`, `scene_turned`) Step 4: a "Scene" demo of rendering with procedural shapes (boxes, spheres, capsules, a ground with the grid, a mesh from
  `samples`), a settings panel, a script with checks (drawer started, tone mapped, multisampled, occlusion, overlays, outline, labels) and
  pictures for raylib, Karl2D, Karl2D GL and the web page.
- [x] (done 2026-12-30: `rscene.Measure` in `scene/measure.odin`, the Scene demo's `R_MEASURE`, box3d's `B3_MEASURE` over it) Step 5: the measure mode (box3d `demo_common/measure.odin`) moves to rendering's demo; box3d keeps a sample to measure with it.
- [x] (done 2026-12-30: box3d's code was already a layer since steps 1 to 3; its script and page script keep only what box3d feeds the drawer, the AO resolution checks moved to the Scene script) Step 6: box3d keeps only feeding the scene plus its sample needs (edge classification, ground naming, hull edges, edge convexity, edge
  alpha); the rendering checks leave its script where rendering's script covers them.
- [x] (done 2026-12-30: `projected/font.odin` reads the TrueType tables of a label bake and rasterizes with the exact sweep, curves cut where
  they turn (a few edge texels moved by 1 of 255); the model_io test makes its folder with `os.make_directory_all`) Step 7: `projected` and
  `model_io` stop importing `vector_font` and `make_directories`; demos keep `demo_kit`.
- [x] (done 2026-12-30: `rendering/gltf`, package `render_gltf`; importers keep their aliases) Step 8: `model_io` and the renderers demo still import `gltf_models` (the glTF reading, about 1 000 lines plus the glTF2 parser
  it wraps; ten packages import it): the reading moves into a rendering piece (`rendering/gltf`), `gltf_models` keeps its demos and glues and
  imports it, and rendering then imports nothing but raylib and Karl2D.

## Review of the frame (2026-12-29)

From a review of forward pipelines and effects (Half-Life: Alyx with 4x MSAA, Fox Engine effects, a deferred
optimization tutorial), checked against the code; each task starts with a measurement on the Steam Deck. box3d's own
parts (prepass into the MSAA depth, impostor conservative depth) are in `box3d_physics/TODO.md`.
- [x] (done 2026-12-30: opaque cubes culled to their front faces as on raylib, no MSAA 4.89 -> 3.80 ms, no float target 5.17 -> 3.89,
  no prepass 5.22 -> 4.11, default unchanged; pictures unchanged) Karl2D GL is slower with a feature off: the Scene demo's measure on the Steam Deck (2026-12-30, AO off 4.20 ms)
  gives +0.74 ms without MSAA, +1.00 without the float target and +1.05 without the MSAA prepass, where raylib gains 0.60, 0.35 and
  0.15 (a desktop GPU showed the same sign, +0.09 / +0.07 ms). Find which pass the scene drawer adds or keeps on those paths
  (GL timer queries per pass, as for the AO) and make the cheaper path the cheaper one.
- [x] (done 2026-12-29) No clear of targets a pass then writes whole: the Karl2D AO passes clear a target only once after it is made
  (`RenderTarget.cleared`; the triangle writes z = 0, so GEQUAL passes against what the last frame left). Steam Deck, Karl2D GL, Large
  Pyramid: AO Medium 5.58 -> 5.27 ms, AO High 6.59 -> 6.32 ms, half resolution 0.05 ms less. The display clear before `ToneMapDraw`
  stays: 0.02 ms, and the overlays and labels drawn after it test against its depth.
- [x] (done 2026-12-29) A 4x4 Bayer dither in the tone map pass (`r_dither` of rendering/shaders, under one 8 bit step):
  `box3d_physics_render_settings` had grey bands up to 80 pixels tall at EV -3. box3d pictures stored again. The per fragment
  fallback (no float target: raylib on the web) is not dithered. The stored pictures are taken without it (`ToneMapDraw(..., dither = false)`,
  box3d's `gpu_render.dither`): dithered, box3d's 52 pictures grew from 29 to 101 MB.
- [x] (done 2026-12-29) Overdraw of the particle and splat quads, measured (throwaway counts) and the quad part built:
  - particles_gpu_3d: a trim box per sprite frame (`ParticleTrimBake`, one quad over the texels with alpha; its AGENTS.md has the shares and
    times: big smoke 3 to 5 % less GPU time, the mostly empty sprites far more pixels saved). An octagon would double the vertex runs.
  - gaussian_splats, not built: the quads draw 72 to 77 % of their pixels (garden, the five procedural scenes, the Lego at three distances);
    the rest is the circle in the square (78.5 %), and a quad shrunk to each splat's opacity (alpha under 1/255 beyond
    `r^2 = -ln(EDGE + (1 - EDGE) / (255 a)) / 2`) saves only 4 to 8 % of the fragments. An octagon would double the vertex work of a vertex
    stage that evaluates the harmonics, and the splat GPU draw is not the limit there (0 to 1.8 ms at 200 000, the instance fill on the CPU is).
- [x] (done 2026-12-29) particles_gpu_2d trim boxes as particles_gpu_3d has them (`Sprite.trim`, the id in `GpuParticle.curves`; a flipped
  particle draws over the mirrored box).
- [x] (done 2026-12-29) A half resolution pass for big soft particles: particles_gpu_3d `HalfPass` in both glues (nearest depth of each 2 x 2
  block, the depth test in the shader, a composite that mixes the half pixels of the nearest surface; one layer, not the Fox Engine's two).
  SMOKE against HALF, 1280 x 720, desktop GPU: raylib 0.53-0.66 -> 0.22-0.27 ms at 10 000, 1.08 -> 0.68 at 500 000; Karl2D D3D11 0.65 ->
  0.27 and 1.47 -> 0.72; GL 0.47-0.61 -> 0.16-0.22 and 1.09 -> 0.78-0.83. Mean difference against the full picture 0.6 of 255. Fork:
  `R3d_Blend_Mode.Premultiplied_Coverage`.
- [x] (measured 2026-12-29) The half pass on a Steam Deck (1280 x 720, two launches each, within 0.1 ms), SMOKE -> HALF: raylib 5.1 ->
  2.2 ms at 10 000, 6.1-6.2 -> 2.9 at 100 000, 9.6 -> 5.8 at 500 000; Karl2D GL 5.1 -> 2.2, 6.3 -> 3.0, 10.9 -> 6.2. About 3 ms of a
  16.7 ms frame back for a screen of smoke.
- [x] (done 2026-12-29) The demo's smoke in a system of its own, drawn in the half pass by default (sparks, fire and rings stay at full size;
  the drawer hook's `ParticlesLayer`, drawn under the main system; H: full size, 0.99 of 255 apart).
  Decided 2026-12-29 after the Deck numbers: the split goes by system, not by particle. One ring with a flag per spawn, or a split by
  screen size in the vertex shader, both need two draws of the whole ring, and the vertex work is what the Deck pays most for at high
  counts (DRAW row at 500 000: 5.9 ms on Karl2D GL there, 0.6 on a desktop GPU); a second system costs only its own particles. Needs the
  drawer hook to take two systems (or the half system as a field) and the captures again.
  Steam Deck (2026-12-29, `-define:PARTICLES_SMOKE_MEASURE=true`: sixteen fires, 4 068 particles of which 1 242 smoke, 1280 x 720,
  render + GPU between two syncs, medians of 140 frames each way in alternating blocks, two launches): smoke at full size -> in the half
  pass raylib 4.22 / 4.24 -> 2.15 / 2.25 ms, Karl2D GL 4.34 / 4.38 -> 2.67 / 2.69 ms: 1.7 to 2.1 ms saved, half the render. A desktop
  GPU: raylib 0.59 -> 0.37 ms.
- [x] (tried 2026-12-29, not kept) Specular anti-aliasing for models with normal maps. Built: `r_specular_aa` (GLSL and HLSL) in the
  model shaders of both glues, the geometric term of Tokuyoshi and Kaplanyan with Filament's constants (variance 0.15, at most 0.2) plus
  Toksvig (vMF, alpha^2 += 2 / kappa) from a normal map chain whose alpha is the length of the average of the unit normals under a texel,
  worked out in floats (the length of 8 bit texels carries their rounding: up to 0.5 % short, a roughness floor of about 0.3). Judged on
  a smooth gold torus (roughness 0.15) at 6, 12 and 20 times its framing distance, 8 frames turning, raylib, sun and sky light, against
  the same view drawn at 4 x 4 the size and box filtered (the truth). Mean error of 255, hammered normal map (every texel tilted up to
  20 degrees), off / full / Toksvig only / geometric only: x6 8.4 / 10.7 / 10.6 / 8.4, x12 7.8 / 11.5 / 10.6 / 8.7, x20 8.6 / 12.2 /
  9.3 / 9.6; flicker beyond the truth's own under 1 of 255 in every form (0.97 / 0.97 at x6). A map of stripes tilted 45 degrees both
  ways: off 36.1 / 37.0 / 24.3, full 44.4 / 50.0 / 39.7 (one wide lobe stands badly for two sharp ones). These shaders have no
  sparkle to remove (Blinn Phong highlight, split sum sky light that darkens a rougher metal), so the widened roughness only moves
  pixels away from the truth. Measured again 2026-12-29 with the GGX sun highlight (same build, same truth, hammered map), error of 255
  off / full / sun term only (sky light on the plain roughness) / Toksvig only / geometric only: x6 8.5 / 22.1 / 20.1 / 20.8 / 12.0,
  x12 7.9 / 24.9 / 23.1 / 21.9 / 17.0, x20 8.6 / 26.2 / 26.2 / 21.0 / 22.5; flicker beyond the truth at most 1.1 of 255 in every form.
  Every form brightens the metal (105 to 113 against the truth's 88 to 97): with no tone map in these model shaders the GGX core
  clips at 255, in each sample of the truth too, and a widened lobe moves that clipped energy below the clip. The near view's
  `agrees` (GPU against software, under 6 of 255) fails with the geometric term on. Not kept again; a case for it would be a tone
  mapped view of a smooth normal mapped surface (box3d's shapes are 0.30 rough and up, without normal maps).
- [x] (measured 2026-12-29, not built) Shadow casters per cascade. Steam Deck, Karl2D GL, box3d Large Pyramid, AO off / High:
  every shape into the 4 cascades 2.72 / 6.55 ms, only into cascade 0 2.38 / 6.25 ms, no casters 2.34 / 6.18 ms. Cascade 0 takes
  every instance too and costs 0.05 ms, so the vertex work that culling removes is under 0.05 ms a cascade; the 0.3 ms of
  cascades 1 to 3 is rasterizing casters that are inside them.
- [x] (tried 2026-12-29, not kept) Far cascades redrawn on alternate frames. Built on both frameworks (fork `R3d_Shadow.alternate_far`,
  rendering `ShadowAlternate`: kept fits, a clear of the redrawn quadrant only) and measured on a Steam Deck (Large Pyramid, Karl2D GL /
  raylib, AO off): 2.73 / 2.78 ms drawing every cascade, 4.44 / 4.33 alternating, 3.34 / 3.36 alternating with no quadrant clear at all.
  A shadow map that is not cleared whole every frame costs this driver more than the far casters do (likely the depth compression:
  a partial clear or kept content leave the fast clear path), so it can only work with a map per cascade, each cleared whole when it is
  redrawn. The first estimate (0.13 ms saved) skipped the casters but still cleared the whole map. Moving shapes' far shadows lagged a
  frame (thin outlines in about 12 of the stored pictures).
- [x] (tried 2026-12-30, not kept) A depth texture per cascade instead of the quadrants of one map, with the far cascades on alternate
  frames (raylib prototype, commit f1dc9741 in the history: `ShadowMapResizeLayers`, a framebuffer per layer, `B3_SHADOW_LAYERS` /
  `B3_SHADOW_ALTERNATE`). Steam Deck, box3d Large Pyramid, raylib, AO off / High, two launches each, quadrants 2.51 / 6.03 ms:
  a depth texture array (layer per cascade) 4.60 / 8.07, slower by 2.1 ms in both (also with a framebuffer per layer, so not the attachment
  change: an array texture samples slowly there); four 2D depth textures with a branch per tap of the kernel 2.73 / 6.27 (the branch: always
  reading texture 0 gave 2.54 / 6.06); the branch once per cascade (the 16 taps on one sampler) 2.58 / 6.08, and with alternation
  2.47 / 6.00. So untouched separate textures do sample at full speed, but the saving is 0.04 ms, under 2 %, for a frame of lag on moving
  shapes' far shadows; the quadrants stay. Worth again only if the casters get much heavier (meshes in the thousands of triangles).
- [x] (done 2026-12-29) Burley diffuse as the default in `brdf_evaluate` (Frostbite's renormalized form; GLSL and HLSL), Lambert by
  `-define:R_DIFFUSE=lambert`. box3d pictures stored again (mean change 2 to 5 of 255, the same on raylib and Karl2D).
- [x] (done 2026-12-29) The sky light's diffuse in `r_ibl` with the matching Burley term: Frostbite's DFG factor (the Burley diffuse over
  the hemisphere, `rlight.BurleyIntegrate`) in the blue channel of the BRDF table. Sides lit only by the sky are a little darker (Burley is
  0.8 to 0.88 of Lambert head on at roughness 0.3 to 0.5); box3d pictures stored again (mean change up to 2 of 255). The rendering
  glues' model shaders keep Lambert (`R_IBL_LAMBERT`: their sun term is Lambert). The table is made once (it was 16 ms of every bake,
  33 ms with the new channel).
- [x] (done 2026-12-29) The GT (Uchimura) tone curve is the default of `r_tonemap` (then sRGB encoding), AgX by
  `-define:R_TONE_CURVE=agx`: the video notes' choice (AgX desaturates). box3d's saturation follows (1.0 with GT, 1.4 with AgX).

The rule for these (2026-12-29): the best technique is the default; what is already made may stay as an option.

## Out of scope (decided 2026-12-22)
- (out of scope) Triangle-pierces-triangle ordering in `projected`: exact depth means splitting triangles at their intersections (pairwise tests or a BSP per frame), which costs what the list exists to avoid; a scene that needs it draws with `software` (per pixel depth).
- (out of scope) Exact order of blended triangles on the GPU renderers (per triangle sorting, depth peeling, order independent transparency): two passes of 128 triangle pieces show no streaks on the samples; a shape that overlaps itself more than twice along a ray may still blend in the wrong order.
- (out of scope) Triangle colors, normals as colors and edges on the GPU renderers (they stay with `software`), reflections and image based light for the metal look without the sky light (a GGX highlight of the sun).
- (out of scope) `projected` for the `spatial` demos: the `csg3d` mesh demo is an orthographic top view in the painter order of its own BSP tree, the `heightmap` fly demo has per vertex fog colors and three levels of detail of ground. Revisit only when a `spatial` demo wants perspective and flat lit shapes.
