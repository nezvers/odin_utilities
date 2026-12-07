# godot_ntsc: what is left

- [ ] (medium) GPU versions of the TV stage (hold, ghosting) and compression; today they are CPU only
- [ ] (medium) Signal stage of the shaders closer to the CPU: chroma noise of the medium and heavy looks is weaker, colour fringes are softer
- [ ] (medium) Measure the cost at 1080p and 4K on the GPU, and on a weaker one
- [ ] (low) An editor inspector that lists the controls of a look (today: `overrides` by name)
- [ ] (low) `process_image` on a thread, so a photo mode does not stop the frame
- [ ] (low) Build and try on Linux and macOS
- [ ] (later) Web export (the extension would have to be built for wasm)
- [ ] (later) Keyframed looks and datamosh
