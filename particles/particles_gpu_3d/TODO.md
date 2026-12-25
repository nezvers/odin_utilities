# particles_gpu_3d: to do

- [ ] (medium) A sort option for big alpha sprites: order the drawn slots back to front on the CPU (an index list), only for systems that need it.
- [ ] (low) Curves over the life beyond linear (a small gradient row in the atlas for colour, a size curve), still one texture.
- [ ] (low) A web page of the demo (the Karl2D glue builds for `js_wasm32`; the demo hook is desktop only so far).
- [ ] (medium) Karl2D fork: on GL the 3D layer draws into a render texture upside down relative to 2D in the same texture (it flips the projection, the texture is still marked `flip_y`). Decide there whether 3D follows the 2D convention; then `demo_karl2d/particles.odin` drops its GL `flipped` and the readers their special case.
