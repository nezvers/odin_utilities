# particles_gpu_2d: to do

- [ ] (medium) Karl2D glue: a persistent instance buffer in the fork's 3D layer that takes dirty runs (shared with the particles_gpu_3d task), so Karl2D uploads only what was spawned as raylib does.
- [ ] (medium) Additive and premultiplied blending per system on Karl2D (the layer blends alpha over only).
- [ ] (medium) `Camera.flip_y` in the Karl2D glue (y up worlds).
- [ ] (low) A web page of the demo (both glues build for `js_wasm32` except raylib's desktop GL).
