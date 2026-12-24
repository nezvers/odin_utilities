# particles_cpu_2d: notes for agents

Rules for every library: [../../AGENTS.md](../../AGENTS.md); the collection: [../AGENTS.md](../AGENTS.md). Package `particles` (the name it had before it moved into the collection, so importers only changed their path).

- The caller owns and updates every particle (`UpdateFrames` advances the frame strip over the life); drawing is the glue's (`DrawParticle`) or the demo's own (`demo_common/demo_dust.odin`, through the demo kit).
- For many particles or 3D use `particles_gpu_3d`: the same frame strip idea, written once at spawn and evaluated by the GPU.
