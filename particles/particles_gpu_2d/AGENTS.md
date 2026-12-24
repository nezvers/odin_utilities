# particles_gpu_2d: notes for agents

Rules for every library: [../../AGENTS.md](../../AGENTS.md); the collection: [../AGENTS.md](../AGENTS.md). Package `gpu_particles_2d`.

- The ring, bursts, dirty runs and rebase are a copy of `particles_gpu_3d` (same names): a fix in one belongs in the other. The pieces import nothing of each other.
- The vertex arithmetic exists three times and must stay the same: `ParticleEvaluate` + `ParticleCorner` (gpu_particles_2d.odin, tested), `shaders/particle_2d.glsl` (`particle_vertex_2d`, used by the raylib glue and spliced into `glue_karl2d/shaders/particle_2d_karl2d.glsl` at `//PARTICLE_VERTEX_2D`), and `glue_karl2d/shaders/particle_2d_karl2d.hlsl`. The captures of both frameworks are the check that the shaders agree.
- Placement follows raylib's `DrawTexturePro` as the CPU library uses it: corner 0..1 times the frame size, minus the origin, times |scale|, rotated (clockwise, y down), plus the position; a negative scale flips the sampled texels, not the place. `snap` rounds the position before that (the CPU demo's rounded position).
- `GpuParticle` is 96 bytes (colours as bytes). raylib reads it as is (ubyte attributes: frame info not normalized, colours normalized). Karl2D's layer needs 128 byte `R3d_Instance`s: the glue keeps a mirror the caller gives and widens only the dirty slots (`InstanceOf`); the layer still copies the drawn instances every draw.
- Karl2D: the shader ignores the layer's 3D camera and maps pixels to clip space with the 2D `Camera` view rows passed in `material.user` (z 0.99, in front of everything drawn before). `Camera.flip_y` not followed.
- Demo: `demo_common/demo_dust.odin` is the CPU dust demo on the GPU (same asset, `#load` + `core:image/png` for the atlas pixels) plus a burst of other properties; `ParticlesDrawer` adapter as in gpu_3d. Its upload check is a share of the ring: at 100 000 alive in 131 072 slots the spawns walk about 3 times what they write.
- Captures: `odin run demo_kit/tool/captures -- --karl2d particles/particles_gpu_2d` from odin_utilities.
