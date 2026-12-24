# Particles

## Build and run

Each piece is a package of its own with its own tests and demos. From this folder (`cd particles`) or inside the piece's own folder:

```sh
odin test particles_gpu_3d -strict-style -vet
odin run particles_gpu_3d/demo_raylib
odin test particles_gpu_2d -strict-style -vet
odin run particles_gpu_2d/demo_raylib
odin run particles_cpu_2d/demo_raylib
```

Particles and small visual effects. Import only the piece you need.

| Piece | What it is | When |
|---|---|---|
| [particles_cpu_2d](particles_cpu_2d/README.md) | a particle struct updated by your code every frame, a frame strip over its life, drawn as sprites by the framework (package `particles`) | 2D, few particles, behaviour you write yourself (collisions, homing, game logic) |
| [particles_gpu_3d](particles_gpu_3d/README.md) | particles written once at spawn and moved by the vertex shader (closed form motion); a ring buffer of bursts with their own properties, one instanced draw call per system, glue for raylib and the Karl2D 3D layer (package `gpu_particles`) | 3D, thousands of particles, many effects in one draw call, nothing per particle on the CPU |
| [particles_gpu_2d](particles_gpu_2d/README.md) | what particles_cpu_2d does (frame strips, rotation, flips, origin, rounded positions) written once at spawn and moved by the vertex shader; bursts with their own properties in one instanced draw call per atlas, glue for raylib and Karl2D (package `gpu_particles_2d`) | 2D, thousands to 100 000 particles, many effects in one draw call, nothing per particle on the CPU |
