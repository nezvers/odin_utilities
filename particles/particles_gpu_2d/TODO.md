# particles_gpu_2d: to do

- [ ] (medium) Curves over the life as in `particles_gpu_3d` (2026-12-25): colour and size rows of 32 pixels in the atlas, read with two texel fetches in the vertex shader and mixed by hand (`ParticleCurveBake`, `ParticleCurveSample`, the ids in the flags), so the screen space effects get a fire that fades in at once and smoke that grows fast at first, still one texture and one draw.
