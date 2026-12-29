# particles_gpu_2d

## Build and run

```sh
odin test . -strict-style -vet
odin test demo_common -strict-style -vet
odin run demo_raylib
odin run demo_karl2d
odin run demo_karl2d -o:speed -define:PARTICLES_GLINT_MEASURE=true -define:DEMO_TEST=true -define:DEMO_VSYNC=false   # 8 000 glints trimmed against whole frames (also demo_raylib)
```

<img src="demo_common/captures/karl2d/particles_gpu_2d_dust.png" alt="Dust and a burst of orange particles drawn in one draw call on the GPU (Karl2D)." width="480">

What [particles_cpu_2d](../particles_cpu_2d/README.md) does (a frame strip over each particle's life, position, velocity, rotation, a scale that flips, an origin, a tint, positions rounded to the pixel art grid) with the work moved to the graphics card. A particle is written **once**, when it is spawned; the vertex shader works out where it is, how it is turned and which frame it shows from its age. A frame costs nothing per particle on the CPU, only what was spawned is copied to the GPU, and every particle of a system is **one draw call**, however different the effects in it are.

Package `gpu_particles_2d`. Coordinates are pixels of the 2D world, y down, as the 2D drawing of raylib and Karl2D. A world with y up (Karl2D's `Camera.flip_y`, a physics world) works too: the Karl2D glue follows the camera's `flip_y`, the raylib glue takes `y_up = true` under a matrix that turns y up (`rlPushMatrix` / `rlScalef(1, -1, 1)` is followed). Frames stay upright, the origin is then measured from the frame's bottom left and rotation turns counter clockwise, as Karl2D draws textures under such a camera.

## How it works

- **One record per particle** (`GpuParticle`, 96 bytes): where and when it started, its velocity, acceleration and drag, lifetime, rotation and spin, scale (negative flips), the scale at death, the origin, the frame strip in the atlas, the tints at birth and death. All floats (the strip and the tints as whole numbers packed below 2^24), so every framework reads the same bytes. Every particle carries its whole look, so bursts with different properties are drawn in the same call: this is the "vertex buffer with variety".
- **Motion in closed form**: with constant acceleration and drag the position at any age is a formula, so the shader needs nothing from the frame before.
- **A ring buffer** that you give (`ParticleSystemInit(&s, buffer[:])`): its length is the most particles alive at once. A spawn steps over slots that still live (or replaces them with `.REPLACE_OLDEST`); nothing allocates.
- **Bursts**: a spawn call answers a `ParticleBurst` that you can move (`ParticleBurstMove`) or end (`ParticleBurstKill`) as one thing, which is how a chunk of particles follows a moving object.
- **Uploads**: the system keeps the slots written since the last draw as one or two runs; the glue copies only those.

```odin
import gp "particles/particles_gpu_2d"
import gr "particles/particles_gpu_2d/glue_raylib"

ring: [20000]gp.GpuParticle
system: gp.ParticleSystem
drawer: gr.Drawer

gp.ParticleSystemInit(&system, ring[:])
gr.DrawerInit(&drawer, len(ring))

dust: gp.SpawnParams = {
    position = {640, 360}, shape = .RECT, extent = {600, 300}, speed = {0, 28}, lifetime = {0.5, 3.5},
    color_start = {{255, 255, 255, 255}, {255, 255, 255, 255}}, color_end = {{255, 255, 255, 255}, {255, 255, 255, 255}},
    fade = true, scale = {4, 4}, rotation_steps = 4,
    sprite = {rect = {0, 0, 2, 2}, frame_count = 4},     // a 4 frame strip of 2x2 pixels at the atlas' top left
}
carry: f32

// every frame
gp.ParticleSystemUpdate(&system, dt)
gp.ParticleSystemEmit(&system, dust, 50, dt, &carry)  // a stream of 50 a second
hit: gp.ParticleBurst = gp.ParticleSystemSpawn(&system, sparks, 40)  // a burst with other properties, same draw

rl.BeginMode2D(camera)
gr.DrawerDraw(&drawer, &system, atlas, snap = 4)      // snap: positions rounded to the 4 pixel grid (scaled pixel art)
rl.EndMode2D()
```

The Karl2D glue is the same with the `Camera` as an argument (`gk.DrawerInit(&drawer, len(ring))` makes an instance buffer of the 3D layer that keeps the ring): `gk.DrawerDraw(&drawer, &system, atlas, camera, target_size)` between `r3d_begin_scene` and `r3d_end_scene`.

## SpawnParams

| Field | Meaning |
|---|---|
| `position`, `shape`, `extent` | where they start: `POINT`, `CIRCLE` (radius `extent.x`), `RING`, `RECT` (half sizes) |
| `direction`, `spread`, `speed` | the start velocity: a turn of `direction` by up to `spread` radians either way (zero direction: any), `speed` picked per particle |
| `velocity_add` | added to every start velocity (the emitter's own movement) |
| `acceleration`, `drag` | gravity or wind; drag pulls the velocity towards acceleration / drag |
| `lifetime` | seconds, picked per particle |
| `color_start`, `color_end` | the tints at birth and death, each picked between two colours (with the same share for both) |
| `fade` | alpha 0 at both ends and the tint's alpha in the middle (the CPU dust demo's curve) |
| `scale`, `scale_end` | the frame size on the screen times `scale`; at death times `scale_end` too |
| `flip_x`, `flip_y`, `random_flip` | mirror the frame, always or half of the particles at random |
| `rotation`, `rotation_steps`, `spin` | radians at birth (or one of N even steps of a turn: 4 keeps pixel art square), and per second |
| `origin` | the pivot in the frame, pixels from its top left (rotation is about it) |
| `sprite` | the frame strip in the atlas (pixels): frame 0's rect, frame count, frames per row, frame rate (0: spread over the life, as the CPU library), `random_frame` (each particle shows one frame), `trim` (the trim id of frame 0, below) |
| `color_curve`, `size_curve` | 0 linear, else a row of `ParticleSystem.curves` (below) |

### Curves over the life

Tint and scale go linearly from start to end unless a spawn names a curve, as in `particles_gpu_3d`. A curve is a row of `CURVE_WIDTH` (32) pixels in the system's atlas (no second texture, no second draw): bake it from keys with `ParticleCurveBake`, copy the row into the atlas, set `system.curves = {origin = <pixel of curve 1's row>, rows = rows[:]}`. A colour curve multiplies the tint (before `fade`); a size curve's red channel is the share from `scale` to `scale * scale_end`, in place of the life. Curve `k` is row `k - 1` below `origin`, up to 15 of each kind. The vertex shader reads the two pixels around the life with `texelFetch` and mixes them itself, so filtering never changes a curve and the CPU gets the same numbers. Leave clear rows between the sprites and the curves. The demo's warm burst cools and darkens as it ends and keeps its size until it burns out.

### Trimmed quads

A sprite's empty texels still cost the GPU their fill. `ParticleTrimBake` writes one box per frame of a sprite (the texels with alpha, half a texel wider), the boxes go into one pixel row of the atlas, and a sprite with `trim` set has its quad drawn over its frame's box only: the same picture, fewer pixels. A flipped particle draws over the mirrored box.

```odin
trims: [4][4]u8
gp.ParticleTrimBake(atlas_pixels[:], atlas_w, {rect = {0, 0, 2, 2}, frame_count = 4}, trims[:])  // ids 1..4
// copy trims[k] to pixel (k, 6) of the atlas, then:
system.curves.trim_origin, system.curves.trims = {0, 6}, trims[:]
dust.sprite = {rect = {0, 0, 2, 2}, frame_count = 4, trim = 1}
```

The demo's dust strip has its trim row under the curves; only its last frame (one texel) is smaller than its quad. Big round or sparse sprites gain the most: the demo's glint (G spawns 40) is a 32 x 32 frame whose box covers 12 % of it, so each one fills about an eighth of the pixels, and its check draws a still glint trimmed and untrimmed and finds the same picture. `-define:PARTICLES_GLINT_MEASURE=true` times 8 000 of them: on a desktop GPU 2.1 to 2.5 ms over whole frames, 0.4 ms trimmed; on a Steam Deck 20.1 ms against 4.0 (raylib and Karl2D alike). Draw into an 8 bit target: blending into a float target (`RGBA_32_Float`, the default of the rendering library's Karl2D targets) cost 3 ms for the same glints trimmed or not.

## Making it fast

- **One atlas per system.** A draw call has one texture: put every sprite and strip the effects of a system use in one atlas (`atlas_packer` builds one), and many different effects stay one draw call.
- **Few systems.** A system per atlas and blend is enough; a system per effect would be a draw call per effect again. Use bursts, not systems, to keep effects apart.
- **Variety as data.** A different colour, size, strip or spin is a different `SpawnParams`, not a different shader or texture.
- **Strips for animation.** Frames over the life (or at a rate) cost a few instructions in the shader; use them instead of spawning new particles to change the look.
- **Spawn spread over the frame.** `ParticleSystemEmit` places a stream's particles evenly between two frames, so a stream has no clumps at the frame rate.
- **Dead slots cost nothing after a peak.** The ring is cut into 256 blocks, each remembers the latest death of what was written into it, and a draw covers only the blocks that can still hold a living particle (`ParticleSystemDrawRanges`: up to 4 draws, dead stretches under 8 192 slots drawn through). An explosion of 500 000 that has died out leaves nothing to draw (it cost 0.3 to 0.5 ms of GPU a frame before, measured row DEAD), and a long lived particle keeps only its own block. A system with nothing alive skips its draw.
- **Nothing per particle on the CPU.** Do not read particles back or touch them per frame; when you need game logic per particle (collisions, homing), that is what `particles_cpu_2d` is for.
- **The ring length is your budget.** Too short and spawns are refused (`refused` counts them) or replace living ones. Every slot up to `high_water` is drawn (dead ones as nothing), so do not make it far longer than needed.
- **Uploads follow spawns.** A frame uploads the slots it wrote. In a ring that is mostly full the spawns step over living slots and the run gets longer (the demo at 100 000 dust particles: about 3 times what it spawned), still a few percent of the ring.
- **Fill rate is the limit.** Many big, overlapping sprites cost pixels, not vertices: keep sprites small and the alpha part of the atlas tight.

## Limits

- Motion is closed form: constant acceleration and drag, no collisions, no forces that change over time.
- The Karl2D glue goes through the fork's 3D layer (the ring lives in an instance buffer of the layer that takes the dirty runs, as raylib's; `blend` takes `.Alpha`, `.Premultiplied` or `.Additive`).
- Particles are drawn in slot order, not sorted.
- Frame rects are whole pixels in an atlas of at most 4096 x 4096 (`ATLAS_LIMIT`), strips of at most 65 535 frames and 255 per row.
