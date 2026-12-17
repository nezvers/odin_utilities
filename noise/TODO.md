# noise TODO

- (medium) GLSL for Simplex, SuperSimplex, Cellular and the domain warps (the CPU ports are the source; `tool/gpu_check` proves them).
- (medium) A GPU adapter for Karl2D (`demo_common.GpuRender`) so the `gpu` demo shows both sides there.
- (medium) A heightmap / terrain demo with the 3D grids, and a node graph view (a real node editor like FastNoise2's) beyond the chain demo.
- (medium) A compute shader path (GLSL 430) that fills a buffer, to avoid the 24 bit read back through a framebuffer.
- (medium) A GLSL ES 300 variant of the generator for the web builds.
