# Forward rendering: references and findings

Notes collected while choosing how `rendering` draws (forward, decided 2026-12-29) and how it blends transparent parts (two passes,
2026-12-30). Each entry says what the source showed, so a later question starts from here instead of a new search. Grep this file by
engine or technique name.

## Forward or deferred

- Both glues are forward renderers: every shader lights its own pixels (sun, sky light, shadows, AO) into the 4x MSAA half float target.
  The depth prepass (linear depth for AO, overlays, outline) does not make it deferred; Half-Life: Alyx works the same way, forward
  shading plus a depth prepass that feeds screen space effects.
- Why forward suits this repository: MSAA almost for free (deferred has to resolve its G-buffers per sample), one sun plus a sky light
  is cheap per pixel (a deferred light pass pays off with many lights), per material inputs need no G-buffer space, and WebGL 2 and the
  Steam Deck are bandwidth bound, which several full screen G-buffers would cost.
- The cost forward carries is overdraw (hidden pixels shaded in full): the reason for the MSAA depth prepass (`Settings.msaa_prepass`).
- Many small lights, if they ever come: tiled or clustered forward ("Forward+"), which keeps all of the above. Godot's Forward+ is
  clustered forward (`render_forward_clustered.cpp` below).

## Transparency in a forward renderer

No engine checked sorts the triangles inside one mesh. All sort transparent objects far to near, one key per object; the common fix
for one double sided mesh is two draws, back faces first, then front faces.

- **Godot 4 Forward+**: transparent objects sorted back to front by the distance to the node's origin (or AABB centre) minus
  `sorting_offset`, Render Priority above that. Transparent materials write no depth unless `depth_draw_always`. Per material fixes:
  Depth Pre-Pass ("renders the object's fully opaque pixels via the opaque pipeline first, then renders the rest with alpha blending",
  sorting then "mostly" correct), Alpha Scissor and Alpha Hash (no sorting needed). No back / front split in the source read: one
  draw, one cull mode per transparent surface, so a transparent mesh with culling off streaks. Forum fix: two copies of the mesh (cull
  front, cull back) with a small positive `sorting_offset` on the front one.
- **three.js**: double sided transparent materials get two passes by default. `WebGLRenderer.renderObject`: when
  `material.transparent && material.side === DoubleSide && !material.forceSinglePass` it draws `BackSide`, then `FrontSide`. Objects
  sorted by `renderOrder`, then the depth of the bounding sphere centre, far first (`WebGLRenderLists.js`).
- **Filament**: material property `transparency`: `default` (one pass), `twoPassesOneSide` (depth first, then colour: only the nearest
  surface shows), `twoPassesTwoSides` (back faces, then front faces, "reducing or eliminating sorting issues"). None is exact for
  concave shapes. Transparent materials write no depth by default.
- **Babylon.js**: `separateCullingPass`, the same back then front split.
- **Unreal**: per object sorting by bounds origin, Translucency Sort Priority (higher draws on top); no self sorting of a mesh.
- **Unity**: transparent materials write no depth, faces are not sorted; the usual fix forces depth writes (Godot's pre-pass idea).

What `rendering` does since 2026-12-30: Blend parts in pieces of 128 triangles sorted far to near, drawn twice, back faces then front
faces (`ModelDraw` and the scene drawers; raylib tells the side by the vertex normal, Karl2D draws a mirror mesh). Measured with the
renderers demo's `streakPixels`: about 110 streak pixels with one pass, 0 Karl2D and 23 raylib with two.

## Order independent transparency

- **Weighted blended OIT** (McGuire and Bavoil, JCGT 2013): one extra pass into an RGBA16F accumulation target and an R8 revealage
  target, then a full screen composite. Needs blending into several render targets at once (the Karl2D fork: not checked yet).
  Approximate, a depth weight tuned per scene, "fails for surfaces with high opacity" (MJP), stable over time (no popping). Suits
  forward renderers; the candidate if scenes ever have many overlapping transparent objects.
- **Depth peeling, per pixel linked lists**: exact, one geometry pass per layer or much memory. Not worth it here.
- **Stochastic transparency** (NVIDIA 2011): uses the MSAA samples, no sorting, noisy.
- **Phenomenological transparency** (McGuire and Mara, 2016 / 2017): WBOIT extended with refraction, diffusion and coloured
  transmission. Collected, not read in detail.
- **Jacobson, "cheap tricks"**: a five pass scheme nearly right for two sided surfaces; per triangle sorting "won't even guarantee
  correct results".

## Open questions to start from

- Does the Karl2D fork's 3D layer blend into two render targets at once (needed for weighted blended OIT)?
- A depth first option per Blend part (Filament `twoPassesOneSide`, Godot's Depth Pre-Pass): `rendering/TODO.md` has it (medium).
- Per object sort offsets like Godot's `sorting_offset` for scene models: not needed yet.
- Local lights (2026-12-31 on): tiled forward exists, measured against the plain loop. What is open is the per tile data (bitmask or index list) and the depth dimension: see "Many lights in forward: culling and light lists" below.

## Sources

Transparency and sorting:
- Godot: [3D rendering limitations](https://docs.godotengine.org/en/stable/tutorials/3d/3d_rendering_limitations.html),
  [StandardMaterial3D](https://docs.godotengine.org/en/stable/tutorials/3d/standard_material_3d.html),
  [spatial shader render modes](https://docs.godotengine.org/en/stable/tutorials/shaders/shader_reference/spatial_shader.html),
  [render_forward_clustered.cpp](https://github.com/godotengine/godot/blob/master/servers/rendering/renderer_rd/forward_clustered/render_forward_clustered.cpp),
  [scene_shader_forward_clustered.cpp](https://github.com/godotengine/godot/blob/master/servers/rendering/renderer_rd/forward_clustered/scene_shader_forward_clustered.cpp),
  [forum: cull_disabled and transparency](https://forum.godotengine.org/t/visual-artifacts-when-using-cull-disabled-and-transparency/45705)
- three.js: [transparency manual](https://threejs.org/manual/en/transparency.html),
  [Material.forceSinglePass](https://threejs.org/docs/#api/en/materials/Material.forceSinglePass),
  [WebGLRenderer.js](https://github.com/mrdoob/three.js/blob/dev/src/renderers/WebGLRenderer.js),
  [WebGLRenderLists.js](https://github.com/mrdoob/three.js/blob/dev/src/renderers/webgl/WebGLRenderLists.js)
- Filament: [Materials](https://google.github.io/filament/Materials.html) (section on `transparency`)
- Babylon.js: [forum: separateCullingPass](https://forum.babylonjs.com/t/separatecullingpass-knocks-out-twosidedlighting/14615)
- Unreal: [using transparency in materials](https://dev.epicgames.com/documentation/en-us/unreal-engine/using-transparency-in-unreal-engine-materials),
  [translucency](https://dev.epicgames.com/documentation/en-us/unreal-engine/translucency-in-unreal-engine)
- Unity: [forum: transparent objects that write depth](https://discussions.unity.com/t/transparent-objects-that-can-write-to-z-buffer/765944)
- [GameDev.net: transparent meshes hiding parts of themselves](https://www.gamedev.net/forums/topic/579186-d3d9-c-transparent-meshes-hiding-parts-of-themselves/4689615/)
- [Jacobson: cheap tricks for OpenGL transparency](https://www.cs.toronto.edu/~jacobson/weblog/2750.html)
- [rreusser: transparency for 3D surfaces](https://rreusser.github.io/notebooks/transparency-for-3d-surfaces) (collected, not read in detail)

Order independent transparency:
- [McGuire and Bavoil: weighted blended OIT, JCGT 2013](https://www.jcgt.org/published/0002/02/09/paper.pdf)
- [MJP: weighted blended OIT](https://therealmjp.github.io/posts/weighted-blended-oit)
- LearnOpenGL: [OIT introduction](https://learnopengl.com/Guest-Articles/2020/OIT/Introduction),
  [weighted blended](https://learnopengl.com/Guest-Articles/2020/OIT/Weighted-Blended)
- [NVIDIA: stochastic transparency](https://research.nvidia.com/publication/2011-08_stochastic-transparency)
- McGuire and Mara: [phenomenological scattering 2016](https://research.nvidia.com/sites/default/files/pubs/2016-02_A-Phenomenological-Scattering/McGuire2016Transparency.pdf),
  [phenomenological transparency 2017](https://research.nvidia.com/sites/default/files/pubs/2017-03_Phenomenological-Transparency/McGuire2017Transparency.pdf)

Forward renderers in shipped games (collected in earlier sessions, not summarised here; read before citing):
- [Vlachos: Advanced VR Rendering, GDC 2015](https://media.steampowered.com/apps/valve/2015/Alex_Vlachos_Advanced_VR_Rendering_GDC2015.pdf) (Valve's forward renderer for VR)
- [El Mansouri: Rendering Rainbow Six Siege, GDC 2016](https://ubm-twvideo01.s3.amazonaws.com/o1/vault/gdc2016/Presentations/El_Mansouri_Jalal_Rendering_Rainbow_Six.pdf)
- [Aalto: Towards cinematic quality, GDC Europe 2016](https://media.gdcvault.com/gdceurope2016/presentations/Aalto_Tatu_Towards_Cinematic_Quality.pdf)
- [Wicked Engine](https://wickedengine.net/) ([source](https://github.com/turanszkij/WickedEngine)): an open source tiled forward engine

## Many lights in forward: culling and light lists

Collected 2027-01-01 to check the direction of the local light work (tiles of 16 px, a bitmask of 22 lights a float, built on the CPU, read by a fragment shader loop; GL 3.3, WebGL 2 and D3D11, no compute shaders). Search summaries, not read in full: read a source before quoting it.

What the sources say, and what it means for us:
- **Index list per tile is the standard form.** Forward+ (Harada, McKee, Yang) builds a per tile list of light indices and the final shader loops it; Olsson's clustered shading and Arm's forward clustered study do the same with a (offset, count) head per tile or cluster and a big list behind it; the Godot, Filament and three.js clustered lights follow it. Our Deck measurement (64 lights, reach 2.5: the bit decode costs about 1.0 ms a frame) agrees with building the list.
- **A bitmask is the cheap to build form.** The arguments for it: one bit a light per tile, no prefix sum or atomics on the GPU, fixed size (a Blender task calls it the most straightforward way and notes the limit on the light count; a clustered forward write-up names the storage as its reason). Its cost is the decode in the shader (and register use on AMD: Drobot's slides and the write-up suggest making the mask uniform over the wave, which GL 3.3 cannot ask for). We build on the CPU, so the build argument does not apply to us.
- **Measured here (2027-01-01, `rscene.LightsAuditRun`, 64 lights over a ground plane, reach 2.5): the tiles visit 21 lights a pixel, 4.4 reach it; the exact sphere against the tile's pyramid 15; 32 depth bins ANDed with the tile mask 12; a tile with its exact depth range 4.9.** The depth dimension is worth three times what the tile shape is. In lights a pixel; in milliseconds on a Steam Deck it was not: cutting the tiles' lights by 40 % with the exact sphere test gave no GPU gain (the iterations that reject a light cost next to nothing, a wave pays for the lights that reach one of its pixels) and a CPU cost, so count reaching lights, not listed ones, and time before building.
- **Depth matters more than the tile size.** Tiles alone (2D) over-assign lights to pixels at other depths. Fixes in the sources: min/max depth per tile (Harada; needs the depth prepass, which the drawers have), 2.5D culling with a depth mask per tile (Harada, SIGGRAPH Asia 2012), Drobot's "modified HalfZ with AABBs" (Activision, SIGGRAPH 2017: best overall in their measures, clusters cost too much memory at high depth complexity), and clusters or z-bins (Doom 2016: 16 x 8 x 24 logarithmic slices; Unity URP Forward+: tiles plus z-bins of lights). Our tiles are 2D: the depth dimension is the part of the published work we do not have yet.
- **Storage is the practical limit.** A 16-bit index list with an (offset, count) head costs a few bytes a light per tile; Doom and Unity cap the lights per cluster. Our 22 bit floats carry 66 lights a texel; a list area needs a budget (about 25 000 texels at reach 2.5 against the 16 384 of the tile rows) and a rule for a full tile (drop the farthest, like Doom's cap).
- **Tile based mobile GPUs** (Arm Mali and the like) shade a 16 x 16 tile at a time; Arm's 2018 deck lists forward clustered with an on-tile depth prepass as a variant and finds list and mask style lookups about equal in shading cost, so the simpler build wins there. Nothing there says to use compute.
- **Scalar reads:** the idTech work wanted the light data read through scalar registers (uniform per wave). On a 16 px tile the light list is uniform per tile but the compiler cannot know it on GL 3.3; reading a whole tile's data from one texel row keeps the fetches cheap.

Sources:
- Harada, McKee, Yang: [Forward+: Bringing Deferred Lighting to the Next Level, Eurographics 2012 short papers](https://diglib.eg.org/items/1db2c4c6-dcab-42ea-8c0a-6805d781759e/full); [Harada's page](https://takahiroharada.github.io/forward+); [A 2.5D culling for Forward+, SIGGRAPH Asia 2012](https://es.slideshare.net/takahiroharada/a-25d-culling-for-forward-siggraph-asia-2012)
- Olsson, Billeter, Assarsson: [Clustered Deferred and Forward Shading, HPG 2012](https://www.cse.chalmers.se/~uffe/clustered_shading_preprint.pdf); [with shadows, SIGGRAPH talk 2014](https://www.cse.chalmers.se/~uffe/ClusteredWithShadowsSiggraphTalk2014.pdf)
- Persson: [Practical Clustered Shading](https://www.humus.name/Articles/PracticalClusteredShading.pdf)
- Drobot, Activision: [Improved Culling for Tiled and Clustered Rendering, SIGGRAPH 2017](https://www.advances.realtimerendering.com/s2017/2017_Sig_Improved_Culling_final.pdf)
- Wicked Engine: [Optimizing tile-based light culling](https://wickedengine.net/2018/01/optimizing-tile-based-light-culling)
- Sousa, Geffroy: idTech 666 (SIGGRAPH 2016; the slides were not found, summaries: [Courreges: Doom 2016 graphics study](https://www.adriancourreges.com/blog/2016/09/09/doom-2016-graphics-study/), [Doom Eternal, SIGGRAPH 2020](https://advances.realtimerendering.com/s2020/RenderingDoomEternal.pdf))
- Arm: [Mali forward clustered study, SIGGRAPH 2018 deck](https://community.arm.com:443/cfs-file/__key/communityserver-blogs-components-weblogfiles/00-00-00-20-66/5127.siggraph_2D00_2018_2D00_mmg_2D00_3_2D00_rendering_2D00_hanskristian.pdf); [Forward or deferred: lighting performance on mobile](https://developer.arm.com/community/arm-community-blogs/b/mobile-graphics-and-gaming-blog/posts/forward-or-deferred-measuring-real-time-lighting-performance-on-mobile)
- Unity: [URP Forward+ rendering path](https://docs.unity3d.com/Packages/com.unity.render-pipelines.universal@17.0/manual/rendering/forward-plus-rendering-path.html)
- Bitmask or list discussions: [themaister, clustered shading notes](https://themaister.net/blog/2020/01/), [Blender clustered light task](https://developer.blender.org/T68474), [Operation Black Mesa renderer, part 4](https://sears2424.github.io/posts/obm-part4), [kvark froxel gist](https://gist.github.com/kvark/4d400632714011f80ff1)
- Not found yet, worth reading next: the Filament `Froxelizer` source, Bevy's `cluster` module ([docs.rs](https://docs.rs/crate/bevy_light/latest/source/src/cluster/mod.rs)), the Godot clustered forward light code, the idTech 666 slides themselves.
