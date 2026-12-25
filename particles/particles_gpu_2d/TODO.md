# particles_gpu_2d: to do

- [ ] (low) A web page of the demo (both glues build for `js_wasm32` except raylib's desktop GL). `odin run demo_kit/tool/web -- particles/particles_gpu_2d --scripts` does not build the page yet (2026-12-25): the tool writes `web_demos/particles_particles_gpu_2d` with the imports of a library one folder deep (`../../../karl2d`, `../../particles/particles_gpu_2d/../particles/particles_gpu_2d`), so the tool has to learn nested libraries first.

