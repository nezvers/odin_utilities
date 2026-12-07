# godot_ntsc: what is left

- [x] GPU versions of the TV stage, the ghost of the aerial and the compression codec (codec: compositor only)
- [ ] (low) Compression left out on the GPU: bitrate limit and fixed bitrate (2 NTSCRT looks use it), bit errors, keyframes; Video 1 costs 0.9 ms at 1280 because every pixel works out its block (share it in the group)
- [ ] (low) Camera and compression in the screen shader and Compatibility renderer (needs passes through viewports)
- [x] The camera stage on the GPU (compositor only)
- [ ] (low) Camera left out on the GPU: the colour mosaic and grain of a one chip sensor (minidv_tape), woven and blended interlaced fields
- [x] Signal stage of the shaders closer to the CPU: filters and noise measured from the CPU chain
- [ ] (low) Signal stage leftovers: snow, tracking noise, head switch and edge wave are hand fits; chroma delay downwards, chroma loss of whole lines and comb filters across rows are not drawn
- [x] GPU cost at 1080p and 4K on an RTX 2070 SUPER (`bench_gpu.tscn`, tables in README)
- [x] The tape table: from 1.8 ms to 0.25..0.3 ms of CPU a frame (skip of a sticky tape that does not grip, rows shared over 4 threads), the same table bit for bit
- [ ] (low) A sticky tape that grips still sums some 75 lines for every row (2.3 ms on one thread, 0.6 on four): make each line's error once
- [ ] (low) CRT with signal or tape runs the source twice a pixel (18 samples each time for the signal): a pass of its own for the source would be cheaper at 4K
- [ ] (low) Measure on a weaker GPU
- [ ] (low) An editor inspector that lists the controls of a look (today: `overrides` by name)
- [ ] (low) `process_image` on a thread, so a photo mode does not stop the frame
- [ ] (low) Build and try on Linux and macOS
- [ ] (later) Web export (the extension would have to be built for wasm)
- [ ] (later) Keyframed looks and datamosh
