# particles_gpu_3d

## Build and run

Run from this folder (`cd particles/particles_gpu_3d`); the commands for checking the whole repository are in the root [README](../../README.md).

```sh
odin test . -strict-style -vet            # tests of the core (ring, motion, frames, bursts)
odin run demo_raylib                      # the effects demo, then the particles in rendering's scene, on raylib
odin run demo_karl2d                      # the same on the 3D layer of the Karl2D fork (needs the fork next to the libraries)
odin test demo_common -strict-style -vet  # demo script, headless (particles live, nothing is drawn)
odin run demo_karl2d -o:speed -define:PARTICLES_MEASURE=true -define:DEMO_TEST=true -define:DEMO_VSYNC=false   # the cost of a frame at 10 000 to 500 000 particles (also demo_raylib)
odin run demo_karl2d -o:speed -define:PARTICLES_SMOKE_MEASURE=true -define:DEMO_TEST=true -define:DEMO_VSYNC=false   # the effects with sixteen fires: the smoke in the half pass against full size (also demo_raylib)
```

<img src="demo_common/captures/karl2d/particles_gpu_3d_effects.png" alt="GPU particles demo: fountain, fire, ripples and fireworks in one draw call, the smoke in a second system at half resolution (Karl2D)." width="480">

3D particles that live on the graphics card, package `gpu_particles`. The same idea as [particles_cpu_2d](../particles_cpu_2d/README.md) (a particle has a lifetime, a sprite strip and a look), but the CPU writes a particle **once**, when it is spawned, and never again: the vertex shader works out where it is and how it looks from its age alone. A frame costs no CPU per particle, uploads only what was spawned since the last frame, and draws **one draw call per system** however many effects are in it.

<img src="demo_common/captures/raylib/particles_gpu_3d_effects.png" alt="effects demo" width="480">

## How it works

- A `GpuParticle` is 128 bytes (eight RGBA float texels): start position and spawn time, start velocity and lifetime, acceleration and drag, birth and death colours, birth and death sizes, rotation and spin, the sprite's first frame in the atlas, frame count, columns, frame rate, facing and additive share. That is everything the shader needs, so **every particle carries its own look**, the way a vertex carries its own colour and UV in a vertex buffer: one buffer, one draw, any variety.
- The motion is closed form (constant acceleration with exponential drag): `position(age)` is exact for any frame rate, paused or not, and `ParticleEvaluate` computes the same on the CPU (tests, picking, a CPU fallback).
- `ParticleSystem` is a ring over your buffer: a spawn takes the next slots. Its length is the most particles alive at once; nothing grows. A slot that still holds a living particle is stepped over, so a particle that lives long (a glow, a decal) never stops the ring; only when no slot in the whole ring is free is a spawn refused (`refused` counts it). With `WhenFull.REPLACE_OLDEST` the next slot is taken whatever lives there (give long lived particles a system of their own then).
- A **burst** (`ParticleBurst`, what a spawn answers: `first` slot, `count` particles, `span` slots they lie in) is a chunk: the particles of one spawn call, with the properties of that call. Move it (`ParticleBurstMove`: an effect carried by a moving thing) or end it (`ParticleBurstKill`); a slot a later spawn took is left alone.
- `ParticleSystemDirty` gives the slots written since the last upload (one or two runs of the ring): the raylib glue copies only those into a GPU buffer that lives as long as the drawer.

```odin
import gp "particles/particles_gpu_3d"
import gpr "particles/particles_gpu_3d/glue_raylib"

ring: [16384]gp.GpuParticle            // yours: static, arena, wherever
system: gp.ParticleSystem
drawer: gpr.Drawer

gp.ParticleSystemInit(&system, ring[:], {256, 64})      // atlas size in pixels
gpr.DrawerInit(&drawer, len(ring))

SPARKS :: gp.SpawnParams{
    shape = .SHELL, extent = {0.1, 0, 0}, speed = {4, 6}, acceleration = {0, -3, 0}, drag = 1.2, lifetime = {1.2, 1.8},
    color_start = {{1, 0.4, 0.3, 1}, {1, 1, 1, 1}}, color_end = {{1, 0.4, 0.3, 0}, {1, 1, 1, 0}},
    size_start = {0.2, 0.2}, size_end = {0.05, 0.05}, additive = 1, sprite = {rect = {128, 32, 32, 32}},
}

// every frame
gp.ParticleSystemUpdate(&system, dt)
_ = gp.ParticleSystemEmit(&system, FOUNTAIN, 450, dt, &fountain_carry)    // a stream: rate per second, spread over the frame
if exploded {
    params: gp.SpawnParams = SPARKS
    params.position = where                                                // delegate what differs to this spawn
    burst := gp.ParticleSystemSpawn(&system, params, 260)
}
rl.BeginMode3D(camera)
gpr.DrawerDraw(&drawer, &system, atlas)                                    // uploads the dirty runs, one instanced draw
rl.EndMode3D()
```

Karl2D: `glue_karl2d` (`DrawerInit(&drawer, len(ring))`, `DrawerDraw(&drawer, &system, atlas)` between `r3d_begin_scene` and `r3d_end_scene`; `Init_Options.depth_test = true` and `r3d_init` as for any use of the 3D layer).

### Soft particles

Without them a sprite that crosses a wall or the ground is cut along a hard line. With them it fades out over `softness` world units in front of the scene. The glue needs the scene's depth for that: draw the opaque scene a second time, before the particles, into a render texture of the picture's size, cleared with `DEPTH_CLEAR`, with the glue's depth shader; then hand that texture to `DrawerDraw`. The depth goes through the colour of an ordinary RGBA8 texture (24 bits of the distance along the view, packed in `[0, far]`), so it reads the same on GL, WebGL and D3D11.

```odin
// raylib: once
depth_shader, _ := gpr.DepthShaderLoad()
depth_target := rl.LoadRenderTexture(width, height)
// every frame, before the picture
rl.BeginTextureMode(depth_target)
rl.ClearBackground(gpr.DEPTH_CLEAR)
rl.BeginMode3D(camera)
gpr.DepthShaderBegin(depth_shader, FAR)                                     // raylib's shapes; a model: depth_shader.shader on its materials
draw_opaque_scene()
rl.EndShaderMode()
rl.EndMode3D()
rl.EndTextureMode()
// the picture
gpr.DrawerDraw(&drawer, &system, atlas, {texture = depth_target.texture, far = FAR, softness = 0.3, thickness = 1})
```

Karl2D: `gpk.DepthShaderCreate()` once, the scene drawn into a `create_render_texture` cleared with `gpk.DEPTH_CLEAR` with the materials of `gpk.DepthMaterial(shader, FAR, float = true)`, then `gpk.DrawerDraw(&drawer, &system, atlas, scene = {texture = depth_target.texture, far = FAR, softness = 0.3, thickness = 1, float = true})`. With `float` the target is a float render texture (the fork's default format, `.RGBA_32_Float`) and holds the distance in r unpacked; without it the target is `.RGBA_8_Norm` and the depth is packed as on raylib. Both cost the same. GROUND facing particles are left out of the fade: a decal lies on the surface and would vanish. The demo's **S** key switches it (a ground, a crate by the fire and a plank in the smoke).

`thickness` makes a sprite a puff, not a flat card: a ball `thickness` times half the sprite's size deep, thickest at the middle of the quad (`ParticleSoftReach`). The fade then starts at the puff's near face and runs over its depth plus `softness` (`ParticleSoftFade`), and the vertex shader moves the quad toward the eye, to the near face, along each corner's own ray, so it covers the same pixels and the depth test cuts where the fade is 0 (`ParticleSoftPush`). A big smoke puff is then cut by the part of it that is in front of a wall, its front still shows when its centre is behind the wall, and a small spark fades only by `softness`. 0 is the flat card that fades by its centre. The demo's **T** key switches it.

### In rendering's scene

[rendering](../../rendering/README.md)'s scene drawers (`SceneDraw` of its glues) draw lit, shadowed and tone mapped shapes and models into a multisampled float target, and call a hook of yours in it. Draw the particles there, in the `.TRANSPARENT` stage, and they are tested against the shapes' depth, fade by the drawer's own linear depth (no second draw of the scene) and are tone mapped once with everything else. `SceneDepthFromHook` turns the hook's view into the `SceneDepth` for that: the linear depth, linear light, and the light of the frame on the blended part of each particle (`rscene.FrameDiffuseLight`: the sun and the sky on a puff; the additive part shines by itself).

```odin
// raylib; Karl2D the same with gpk and rk (the hook runs inside the drawer's scene)
light: [3]f32 = rscene.FrameDiffuseLight(frame, &sky)                     // once a frame
hook :: proc(data: rawptr, view: rr.SceneHookView) {
    if view.stage != .TRANSPARENT { return }
    gpr.DrawerDraw(&drawer, &system, atlas, gpr.SceneDepthFromHook(view, 0.3, 1, light, rscene.FrameSunDiffuse(frame)))   // raylib: the last argument lets the sun's shadow fall on the puffs
}
rr.SceneDraw(&scene_drawer, {scene = &scene, frame = frame, sky = &sky, hook = {draw = hook, depth = true}}, width, height, background)
```

The second demo, **scene**, does that with the fire, its smoke and the fountain among a crate, a plank and two balls: **P** leaves the particles out, **S** switches the soft fade, **L** the light, **SPACE** stops their time. The half resolution pass (`HalfPass`) still needs the depth texture of the glue: inside the scene drawer the particles are drawn at full size.

<img src="demo_common/captures/karl2d/particles_gpu_3d_scene.png" alt="the fire, its smoke and a fountain drawn through the scene drawer's hook among lit and shadowed shapes (Karl2D)" width="480">

### Back to front

Big alpha sprites in front of each other (smoke, dust) show the order they are drawn in. `ParticleSystemSortOrder` writes the slots of the living particles, farthest first, into buffers you give, and the glue's `DrawerDrawSorted` draws the ring through them: only the slots are uploaded (4 bytes a particle), the ring keeps uploading only its spawns, and switching between sorted and unsorted costs nothing:

```odin
sort_pool := gp.ParticleSortPoolStart()                                   // once: threads for the sort (nil on the web or one core)
forward := linalg.normalize(target - eye)                                 // the view direction, unit length

sort_buffers := gp.ParticleSortBuffersMake(capacity, .ORDER)
count := gp.ParticleSystemSortOrder(&system, eye, forward, &sort_buffers, sort_pool)
gpr.DrawerDrawSorted(&drawer, &system, sort_buffers.order[:count], atlas, scene)          // raylib
gpk.DrawerDrawSorted(&drawer, &system, sort_buffers.order[:count], atlas, scene = scene)  // Karl2D
```

Measured (`PARTICLES_MEASURE`, 8 threads, one desktop PC), 500 000 living particles: 0.6 to 0.7 ms of sort, 0.1 ms of CPU draw, 1.9 MB uploaded, and 0.72 ms of GPU on raylib, 1.7 ms on Karl2D (unsorted: 0.5 to 0.7 ms; the reads through the list are scattered). 100 000: 0.13 ms of sort, 0.2 to 0.35 ms of GPU. `ParticleSystemSort` (`ParticleSortBuffersMake(capacity)`) gives whole particles in that order instead, for a draw of your own (4 ms at 500 000: 61 MB to move). The pool gives the same order as one thread, byte for byte; a ring under `SORT_PARALLEL_MIN` (20 000) slots sorts on the caller. End the pool with `ParticleSortPoolStop`. The demo's **O** key sorts its whole system.

### Frame time budget

A scene of many fires can outgrow its frame time. `ParticleBudget` turns a measured time into a scale for the spawn rates: multiply every `rate` of `ParticleSystemEmit` (and burst counts) by it.

```odin
budget := gp.ParticleBudgetMake(target_ms = 2, interval = 0.8)          // once; interval about the life of what costs the most
scale := gp.ParticleBudgetUpdate(&budget, measured_ms, delta_time)       // every frame, with the time you measured
_ = gp.ParticleSystemEmit(&system, FIRE, 140 * scale, delta_time, &fire_carry)
```

A particle costs for its whole life, so the time follows a change only after that life: the budget averages the time over `interval` and corrects once per interval (by the square root of target / measured, at most +25 % and -50 %, nothing within 4 % of the target). Corrected every frame, a simulated scene swung between the minimum and 1 (`BudgetTest`). What goes in is your choice; a fixed part of it that is over the target (the scene, a sync) sends the scale to its minimum. What to measure: both glues time their own draw on the GPU, `DrawerGpuMs(&drawer)` (timer queries read a few frames late, so nothing waits; Karl2D through the fork's `r3d_timer_begin/end/read`; false on the web), which is the number to give the budget; read it every frame. Without such a time, measure the frame. Even the draw alone has a part that the scale does not lower: whatever is spawned outside the scaled emitters (the demo's ground glow, ripples and fireworks), and a dead slot up to the ring's high water mark costs as much as a living sprite under a pixel (it is skipped in the vertex shader, but its 128 bytes are still read: 0.46 ms on raylib and 0.31 on Karl2D for 500 000 slots with one alive, the DEAD row of the measurement). A target under that part sends the scale to its minimum. The demo: **F** doubles the fires (up to 16), **B** switches the budget with a target of 60 % of what the draw costs at that moment, the slider changes the target. Sixteen fires cost 0.3 to 0.6 ms of GPU time on raylib and 0.3 to 0.5 ms on Karl2D with an RGBA8 render texture (the demo asks for one: with the fork's default RGBA32F they cost 1.8 to 2.7 ms, blending writes four times the bytes).

### Curves over the life

Colour and size go linearly from start to end unless a spawn names a curve. A curve is a row of `CURVE_WIDTH` (32) pixels in the system's atlas, so it costs no second texture and no second draw: bake it from keys, copy the row into the atlas, and give the same rows to the system (for `ParticleEvaluate`) and their place to the glues.

```odin
rows: [2][gp.CURVE_WIDTH][4]u8
gp.ParticleCurveBake(&rows[0], {{0, {1, 1, 1, 0}}, {0.08, {1, 0.95, 0.8, 1}}, {0.6, {1, 0.4, 0.15, 0.45}}, {1, {0.5, 0.1, 0.05, 0}}})
gp.ParticleCurveBake(&rows[1], {{0, {0, 0, 0, 1}}, {0.25, {0.65, 0, 0, 1}}, {1, {1, 0, 0, 1}}})
// copy rows[0] and rows[1] into the atlas pixels at (0, 66) and (0, 67), then:
system.curves = {origin = {0, 66}, rows = rows[:]}
FIRE.color_curve = 1   // the row multiplies the tint over the life (colour and alpha)
SMOKE.size_curve = 2   // red is the share from size_start to size_end, in place of the life
```

Curve `k` is the row `k - 1` below `origin` (up to `CURVES_MAX - 1` = 15 of each kind). The vertex shader reads the two pixels around the life with `texelFetch` and mixes them itself, so no filtering or mip level changes a curve, and the CPU gets the same numbers from the same bytes. Leave a clear pixel row between the sprites and the curves: a sprite's bottom edge is sampled half a texel into the row under it. The demo's fire fades in at once and turns from white hot to a dark red, and its smoke fades in and grows fast at first.

### Trimmed quads

A sprite's empty texels still cost the GPU their fill. `ParticleTrimBake` writes one box per frame of a sprite (the texels with alpha, half a texel wider), the boxes go into one pixel row of the atlas, and a sprite with `trim` set has its quad drawn over its frame's box only: the same picture, fewer pixels.

```odin
trims: [16][4]u8
gp.ParticleTrimBake(atlas_pixels[:], ATLAS_W, {rect = FLAME_RECT, frame_count = 8, columns = 8}, trims[0:])  // ids 1..8
gp.ParticleTrimBake(atlas_pixels[:], ATLAS_W, {rect = SMOKE_RECT}, trims[8:])                               // id 9
// copy trims[k] to pixel (k, 69) of the atlas, then:
system.curves.trim_origin, system.curves.trims = {0, 69}, trims[:]
smoke.sprite = {rect = SMOKE_RECT, trim = 9}
```

### Half resolution

Big soft sprites cost their area in fill, so both glues can draw a system into a target of half the width and height (a quarter of the pixels) and lay it over the picture: `HalfPass` (`glue_raylib/half_pass.odin`, `glue_karl2d/half_pass.odin`). The pass takes the nearest depth of each 2 x 2 block of the scene's depth texture, draws the particles against it (soft fade as usual, a depth test in the shader where the fade does not hide: decals and softness 0), and the composite mixes the four half pixels around each pixel, at an edge only those of the surface nearest to the pixel (the smoke behind the crate stays off the crate). Big blended smoke (the measurement's HALF row against SMOKE, 1280 x 720, a desktop GPU): raylib 0.53-0.66 to 0.22-0.27 ms at 10 000 and 1.08 to 0.68 at 500 000, Karl2D D3D11 0.65 to 0.27 and 1.47 to 0.72, GL 0.47-0.61 to 0.16-0.22 and 1.09 to 0.78-0.83; on a Steam Deck raylib 5.1 to 2.2 ms at 10 000 and 9.6 to 5.8 at 500 000, Karl2D GL 5.1 to 2.2 and 10.9 to 6.2. The picture differs from the full one by 0.6 of 255 on average; thin sparks lose their sharpness, so give the pass a system of big soft particles and draw the sparks at full size (a system per kind: a split inside one ring would draw the whole ring twice, and the vertex work is what a weak GPU pays most for at high counts). The demo does that: its smoke is a second system with the same atlas, laid over the picture before the main system is drawn (sparks in front of the smoke stay bright; one behind thin smoke shows little of the wrong order), and H draws it at full size instead.

```odin
// raylib, after the depth texture of the scene (see Soft particles)
if gr.HalfPassBegin(&half, depth_texture, width, height, far) {
    rl.BeginMode3D(camera)
    gr.DrawerDraw(&drawer, &smoke, atlas, gr.HalfPassScene(&half, scene))
    rl.EndMode3D()
    gr.HalfPassEnd()
}
// ... the picture's texture mode and scene, then outside BeginMode3D:
gr.HalfPassComposite(&half, depth_texture)
```

Karl2D: `gk.HalfPassBegin(&half, &drawer, scene, width, height)` outside a scene, the draw with `gk.HalfPassScene` in a scene of its own, `gk.HalfPassComposite(&half, &drawer)` in the picture's scene after its opaque draws. It needs the fork's `R3d_Blend_Mode.Premultiplied_Coverage` (the half target keeps what it covers in alpha).

## Spawn properties

`SpawnParams` is what one spawn hands to its particles; each particle picks its own value from every `Range` (`{min, max}`):

| Field | What |
|---|---|
| `position`, `shape`, `extent` | where they start: `POINT`, `SPHERE` (inside), `SHELL` (on the surface: fireworks), `BOX`, `DISC` (flat on the ground: rain, fog) |
| `direction`, `spread`, `speed` | the start velocity: a cone of half angle `spread` around `direction` (zero direction: every way) |
| `velocity_add` | added to every particle: the emitter's own velocity, so sparks of a moving car trail behind it |
| `acceleration`, `drag` | gravity, wind, buoyancy; drag pulls the velocity towards `acceleration / drag` |
| `lifetime` | seconds |
| `color_start`, `color_end` | two colours each: a particle picks one share between the two and uses it for both ends, so its colour stays in the family |
| `size_start`, `size_end` | world units, linear over the life (`size_end` left zero: no change) |
| `rotation`, `spin` | radians, radians per second (CAMERA and GROUND facing) |
| `facing` | `CAMERA` billboard, `VELOCITY` (stretched along the motion by `stretch` seconds: sparks, rain), `GROUND` (flat: ripples, shock rings, decals) |
| `additive` | 0 alpha over, 1 added light; both glues blend premultiplied, so both live in the same draw |
| `sprite` | pixel rect of frame 0 in the atlas, `frame_count`, `columns`, `frame_rate` (0: the frames over the life, else looping), `random_frame`, `trim` (the trim id of frame 0, above) |
| `color_curve`, `size_curve` | 0 linear, else a row of `ParticleSystem.curves` (above) |

## Making it fast

- **One atlas for everything a system draws.** The texture is the one thing a particle cannot choose for itself: a system draws with one atlas in one call. Put every sprite of your effects (flames, smoke, sparks, debris, rings) into one sheet, with `atlas_packer` or by hand, and the whole set of effects is one draw call. A second texture means a second system and a second draw call.
- **Few systems.** One system per atlas: glow (additive) and smoke (alpha) mix in one draw on both frameworks. A second system for the big soft sprites pays for itself with the half resolution pass (above). Size each ring for what lives at once: the sum over effects of rate times the longest lifetime, plus bursts. `refused` says when it is too small.
- **Variety is data, not draw calls.** Colours between two picks, size and spin ranges, `random_frame` (each piece of debris a different shard, no animation cost), different `SpawnParams` per spawn: all in the same draw. Make a table of `SpawnParams` constants and change the few fields that differ per spawn (`position`, a colour).
- **Flipbooks instead of many particles.** An 8 frame flame puff animated over each particle's life reads as fire with a few dozen particles. `frame_rate` loops at a speed instead (a flickering sprite).
- **Streams spread over the frame.** `ParticleSystemEmit` gives each particle of a frame its own birth time, so a stream has no clumps at low frame rates, and `carry` keeps the fraction between frames: keep one per emitter.
- **Nothing per particle per frame on the CPU.** Do not loop over the ring in a game (`ParticleSystemAlive` is for a HUD or a test). Anything that should follow a particle's path can call `ParticleEvaluate` for that one.
- **Uploads.** Both glues keep the ring on the GPU and copy only the dirty runs (in the demo about 1.4 KB a frame against 366 KB for the whole drawn ring; Karl2D through an instance buffer of its 3D layer). `ParticleBurstMove`/`Kill` and `ParticleSystemClear` write slots and so upload them; moving a long lived burst every frame costs its size every frame.
- **Dead slots cost nothing after a peak.** The ring is cut into 256 blocks, each remembers the latest death of what was written into it, and a draw covers only the blocks that can still hold a living particle (`ParticleSystemDrawRanges`: up to 4 draws, dead stretches under 8 192 slots drawn through). An explosion of 500 000 that has died out leaves nothing to draw (it cost 0.3 to 0.5 ms of GPU a frame before, measured row DEAD), and a long lived particle keeps only its own block. A system with nothing alive skips its draw.
- **Fill rate is the real limit.** Big soft sprites over each other (smoke) cost pixels, not vertices: fewer, larger smoke particles with a good sprite beat many small ones; keep additive sprites small and their alpha low.

## Limits

- Drawn in ring order unless sorted (above). The sort's key is the depth along the view in 4 096 steps over the frame's own range: two particles closer than that may swap. Nothing is culled by it.
- No collisions, no forces that depend on the scene (the motion is closed form). A particle that must bounce or follow a field belongs in a CPU system.
- What a frame costs (`PARTICLES_MEASURE` above, 1280 x 720, a cloud of spark sized sprites): 500 000 living particles take 0.02 ms of the CPU and about 0.5 ms of the GPU on raylib, 0.6 ms on Karl2D D3D11 and 0.8 on GL (with RGBA8 render textures; the fork's default RGBA32F costs more where sprites are big: see the budget), 100 000 under 0.15 ms; a spawn costs 36 ns a particle. Uploading the whole ring every frame (what a sorted draw would do, 61 MB at 500 000) costs about 2.5 ms of CPU and 3.4 (raylib) to 4.8 ms (Karl2D) of GPU; the Karl2D sorted draw avoids it (above).
- Depth is tested against the scene, not written. Soft particles cost a second draw of the opaque scene (depth only, no textures) and one texel read per fragment; the depth texture has to be the size of the picture (it is read by pixel, not filtered).
- Times are moved back every 4096 s (`REBASE_TIME`): that frame uploads every living slot.
- raylib glue: desktop OpenGL 3.3 (`#version 330`). Karl2D glue: GL, WebGL2 and D3D11 (`shaders/particle_karl2d.hlsl` repeats the arithmetic in HLSL).
