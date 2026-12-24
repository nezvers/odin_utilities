# particles_gpu_3d: to do

- [ ] (medium) Karl2D fork: a premultiplied blend for `R3d_Material` (and a persistent instance buffer that takes dirty runs), so the Karl2D glue mixes added light and alpha in one draw and uploads only what was spawned, as the raylib glue does.
- [ ] (medium) Soft particles: fade where a sprite meets the scene's depth (`gaussian_splats` fades splats at objects the same way).
- [ ] (medium) A sort option for big alpha sprites: order the drawn slots back to front on the CPU (an index list), only for systems that need it.
- [ ] (low) Curves over the life beyond linear (a small gradient row in the atlas for colour, a size curve), still one texture.
- [ ] (low) A web page of the demo (the Karl2D glue builds for `js_wasm32`; the demo hook is desktop only so far).
