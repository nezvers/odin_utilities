# godot_ntsc: what is left

- [ ] (medium) GPU versions of the TV stage (hold, ghosting) and compression; today they are CPU only
- [ ] (medium) Signal stage of the shaders closer to the CPU: chroma noise of the medium and heavy looks is weaker, colour fringes are softer
- [x] GPU cost at 1080p and 4K on an RTX 2070 SUPER (`bench_gpu.tscn`, tables in README)
- [ ] (medium) The tape table costs 1.8 ms of CPU a frame (480 rows), more than the GPU at 1080p: threads, fewer rows by default, or computing it every other frame
- [ ] (low) CRT with signal or tape runs the source twice a pixel: a pass of its own for the source would be cheaper at 4K
- [ ] (low) Measure on a weaker GPU
- [ ] (low) An editor inspector that lists the controls of a look (today: `overrides` by name)
- [ ] (low) `process_image` on a thread, so a photo mode does not stop the frame
- [ ] (low) Build and try on Linux and macOS
- [ ] (later) Web export (the extension would have to be built for wasm)
- [ ] (later) Keyframed looks and datamosh
