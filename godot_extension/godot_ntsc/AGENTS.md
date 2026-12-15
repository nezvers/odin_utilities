# godot_ntsc: notes for agents

A sub library of `godot_extension` (see ../AGENTS.md); the effect itself is `openfx/example_ntsc`. README.md is the user facing description.

## Files
- `response.odin`: the filters of the signal measured on the CPU effect (a spike in, `ResponseTaps` makes 12 luma and 6 colour samples of what comes out). A new linear filter of the effect is followed by itself; anything random or across rows must be switched off in the probe.
- `processor.odin`: everything that is not Godot (tests at the bottom). `history.odin`: the pictures `ProcessorProcess` keeps for the frames after them and what loads them into the replays; `ProcessorProcess` follows the render of `openfx/example_ntsc/ntsc.odin` (change both), and `test_gpu.gd` compares the compositor with it frame by frame for keyframes. `entry.odin`: the class `NtscProcessor` over it. `openfx/example_ntsc/gpu_rows.odin`: the tape rows for the shaders.
- `godot_project/addons/ntsc/`: `ntsc_look.gd` (look + stage switches), `ntsc_screen.gd`, `ntsc_compositor_effect.gd`, `shaders/ntsc_core.gdshaderinc` (all picture math, shared by both).
- The shader side is GDScript and GLSL because `godot_extension` has no virtuals with arguments and no RID kind, which a `CompositorEffect` in Odin would need.

## Inspector
- `NtscLook` makes the rows itself (`_get_property_list` from `control_list()`, whose line format is `ControlLine`): `controls/<group>/<name>`, usage EDITOR only, so `overrides` stays the one saved thing. A row set back to the look's value erases the override.
- Names and tooltips: an inspector shows a row by its property name, so `addons/ntsc/ntsc_editor_plugin.gd` (EditorInspectorPlugin) draws each `controls/` row itself with the label and hint of the control line (ten parts, the hint last). The inspector sets label and tooltip text after the plugin made the row: the label is set again in `_ready`, the tooltip is `_make_custom_tooltip`.
- `notify_property_list_changed` only on a new look or reset: calling it while a value is set would rebuild the inspector under a dragged slider.
- To test the editor itself: a temporary `EditorPlugin` in a headless editor (`--headless --editor`), enabled in `project.godot` for the run: it can `inspect_object`, walk to the `EditorProperty` rows and use the editor's undo. `test_cpu.gd` covers the rest.

## Against the plug-in
- `plugin_test.odin` renders `openfx/example_ntsc` in process through the mock host (every source frame is the image of its own time, `OfxMockSetClipImageAt`; heap memory, `OfxMockThreadsStats()` first because the first call of a thread resets the heap switch) with the control values of a `Processor` and compares each frame with `ProcessorProcess` (floor 0.25 of 255: the plug-in is float, we are 8 bit). Add a case to `cases` to compare another look (the plug-in's floats leave 0 .. 1: they are clamped before the comparison). Cases so far cover the camera, the compression with its frame dependent parts, signal, tape and television.

## Pictures on a thread
- The exact effect has a processor of its own in `NtscLook` (`_exact`): sharing the shaders' one would make the render thread wait on its lock. It holds the kept frames.
- A job takes a snapshot of the look on the calling thread; the worker reads no property of the resource.
- Godot crashes (signal 11) when it quits while the task runs: `tree_exiting` of the root waits for it. It cannot help a script that quits before the tree runs.

## Mobile renderer
- Its colour buffer has no storage usage (compute cannot write it) and is 10 bit holding HALF the light: the effect writes a `result` texture and a triangle draws it (`_draw_into`), the multiplier of 2 undone in the encode pass. It did nothing on Mobile until 2026-12-07 because only Forward+ and Compatibility were tested.
- After touching the compositor run `test_gpu.tscn` all three ways: default, `--rendering-method mobile`, `--rendering-method gl_compatibility`.

## Scanlines once
- With `NTSC_CRT` and signal or tape the compositor runs `ntsc_source` in a pass of its own over (picture width) x (scanlines + 2) and the CRT reads it (`NTSC_LINES`, `ntsc_scanline`). The CRT must reach the picture only through `ntsc_scanline` (the glow reads `ntsc_lines` itself); row `k + 1` is line `k`, offset by the one line beam's phase.
- `NtscCompositorEffect.share_scanlines` off is the old way: `test_gpu.gd` compares the two, `bench_gpu.gd` times them. The screen shader (one fragment pass) has no such pass.

## Snow, edge wave, tracking noise
- The snow is `ntsc_snow`: the bursts of `rowSpeckles` (start, length 8 to 64, fading ripple, the row chance with the anisotropy) found per sample by asking the 16 slots of 4 samples before it. Starts are as dense as the CPU's, not at the same places, and the burst is added after the filters (the CPU filters it afterwards), which is why it is scaled by 0.8. `test_gpu.gd` compares what each of these parts does to the picture (difference from the picture without it) on the exact and the drawn one and checks a ratio of 0.6 to 1.4; head switch is under the 0.3 floor of that check (0.27 against 0.24; it was 0.17 while the shader let the shift grow toward the bottom, the exact one is strongest at the top of its rows and falls to the bottom, `p[103]` is the off screen share).
- Fitted factors: edge wave 0.83 of the intensity, the tracking wave a quarter of it, its grain grows with the square of the way down times 2.26, its snow 1.25.

## How to judge noisy looks
- A per pixel difference cannot go under the effect's own noise: render the exact picture twice with another `random_seed` and compare with that floor (dirty_vcr on the test photo: shaders 20.7, floor 19.3). Judge strength on flat patches and structure after a blur.
- Noise made of cells needs a phase of its own on every row, or the cells stand over each other and show as columns (60 % modulation at the ripple's period without it).
- The tape's grain follows `passVcrRows` part by part (row table: [1] ripple, [10] per pixel; `p[1].x` colour streaks, `ntsc.VcrColorGrain`); its blur is `ntsc.VcrLumaSpread` (the three box passes spread twice as far as the nominal Gaussian).
- The signal chain turns the hue (dirty_vcr about 8 degrees): `SignalResponse` returns what leaks between I and Q, `p[2].y` and `p[2].w`.

## Block colours
- A group is 2 x 2 blocks; each block's invocations share the work (one does the fill and two colours, four the quarters). Its output was bit identical to the one-invocation-does-all version it replaced.

## Camera and capture
- `ntsc_camera.gdshaderinc` is compute only: the shrink to the capture picture (with the aliasing point samples, also used by the codec alone), the meter (atomics into a storage buffer), one group that solves exposure, flare, noise and smear, then pixels, reduction and detail circuit. The numbers come from `ntsc.CaptureGpuData` (`openfx/example_ntsc/gpu_rows.odin`); the shader repeats the constants of `camera.odin`: change both.
- Order as the exact effect: shrink, camera, codec, all on the capture picture, then the full size shader.
- A camera slower than the source keeps its capture picture (`shrunk`, allocated even at full size then) until `[7]` changes.
- A one chip sensor and interlaced fields are two passes before the meter (`CAMERA_SENSOR`, `CAMERA_WEAVE`; the history of sensed pictures is `field_a`/`field_b`). Their grain is the noise of each photosite through the same reconstruction. Indexed writes into a `vec3` in the mosaic (`v[channel] = ...`) gave wrong values on every other row: it is written with swizzles.
- A pass declares only the bindings it uses: Godot refuses a uniform set that does not cover every declared one.
- The screen shader draws a fast approximation of the block codec (`ntsc_codec_screen.gdshaderinc`, `cdc[4]` from `NtscScreen._update`): block means read at coarse mip levels (the four quadrants of a luma block, the macroblock for the colour), and only what the real quantiser steps take from DC and the first three cosines is added to the pixel, so a fine quality leaves the picture alone. Nearer to the exact picture than none on every case of `test_gpu.gd` it draws (blocks 5.1 against 7.8, dv_blocky 4.0 against 8.9, generations 10.5 against 12.5, downscaled 11.0 against 15.7, downscaled_fine 3.3 against 4.1); the pixel itself is read for the luma, not the capture pixel's mean (that was 8.2 on downscaled_fine). A look with a rate control (fixed bitrate, bitrate limit) is not drawn at all: its steps are searched for, and fixed steps were worse than no codec. An exact one in Compatibility needs SubViewport passes with a per pixel DCT (about 3000 multiply adds a pixel), possible only for a source texture, not for the screen: the next step.
- The screen shader draws the colour part of the camera (`ntsc_camera_screen.gdshaderinc`, `NTSC_FETCH` goes through `ntsc_cam_apply`): a shader has no globals and the vertex stage cannot read the screen, so every fetch meters again from 3 x 3 points (the median is the mean brightness). `cam[6]` is the first 24 numbers of `capture_data`. Only exposure/colour looks are compared (`camera_exposure` in `test_gpu.gd` on Compatibility).

## TV and codec
- Both are computed from the CPU code (`ntsc.TvGpuRows`, `ntsc.CompGpuData` in `openfx/example_ntsc/gpu_rows.odin`, each tested against the exact pass): change the effect and these follow. The row table is `TABLE_ROW_FLOATS`: 3 texels of the tape, 1 of the TV.
- Everything that samples the picture has to go through `ntsc_tv` (the glow forgot once: a second, unrolled picture).
- `ntsc_codec.gdshaderinc` is compute only (one macroblock a group, 12 KB of shared memory). It works on the capture picture (`ntsc.CaptureSize`: the downscale's, else at most 1280 across), like the exact effect. "Last picture" loss is a block that is not written, so the texture keeps the frame before (not on the first frame of a texture: `push.axis`; a look that lost many blocks read as 16 off the exact picture until then).
- Keyframes and datamosh: the exact effect replays from the last keyframe, the compositor keeps the decoder's error and the source of the last step (`mosh_a/b`, `kept_a/b`) and takes one step for each new source frame (`MOSH_SEARCH`, `MOSH_CARRY`, `CODEC_MOSH`). `c[64..66]` say what this frame is; the search starts from zero only (the exact one also from the left neighbour). A lost block that shows the last picture is written from the kept source plus the error, not left over in a texture.
- The bitrate buffer is `rate.odin` a step at a time: the debt lives at the end of the rate buffer (`WALK_WORDS`, not cleared with the counts), `sent` is the source last sent and replaces the camera's and codec's input. A jump over a received keyframe starts again from the current frame, not from that keyframe.
- `test_gpu.tscn` compares each of these alone with the exact picture (limits near zero): a failure there is a real difference, not grain. Its rounding is sensitive: the codec rounds its input to 8 bits as the CPU's input is.
- Bit errors: the CPU draws them with a 64 bit generator, so `CompGpuData` lists the changes of every row of macroblocks (`out[15]`, `compErrorsEach` feeds both) and `CODEC_ERRORS` walks a pixel's list backwards (a moved row moves where the pixel is read). The list size depends on the frame.
- Rate control: `CompGpuData` [60..63] and unrounded steps; `CODEC_DETAIL` (compDetail), `CODEC_COUNT` (compCount), `CODEC_SOLVE` (compSqueeze + compFit) leave the factor in the rate buffer, which every coding and the deblocking read (1 without rate control). The shader repeats the constants of `compression.odin` (typical detail 14, bins, level bits): change both. The test chart reaches the coarsest from a limit of 0.5, so the case at 0.4 is the one that tests the search.
- Counting for the rate (`CODEC_COUNT`, in the walk of the buffer too) looks at every second macroblock of a checkerboard (`CODEC_STRIDE`, `count_stride`: 0 chooses, 2 from 2500 macroblocks up, 1 is all, as the exact effect counts) and doubles what it found; the skipping groups leave before any barrier. The histogram has thousands of samples, so the step hardly moves: `test_gpu.tscn -- out/ quick stride` forces it and the bitrate cases stay within their limits (both_limits 0.19 to 0.33); `bench_gpu.tscn -- all_blocks` counts them all to compare.
- The shrink is `CAPTURE_SHRINK` (average) or, with `sharp_capture`, `CAPTURE_ROWS` + `CAPTURE_COLUMNS` (captureTaps of capture.odin). The sharp one is memory bound: reading taps in pairs with the linear sampler and 8x8 groups with shared weights were both slower than 64x1 / 1x64 groups with plain reads. A coarse codec hides the shrink: test it at a fine quality (`downscaled_fine` / `downscaled_sharp`).
- The ghost is one sample, measured by `SignalGhost` at the PEAK of what arrives (the centre of the absolute response was 2 samples late). Colour knob, smear, softness and crawl of the aerial are in the filter taps.

## The parameter block `p[26]`
Written by `ProcessorGpuParameters`, read by the include; the include's header lists it. The last vec4 (`p[25]`) is the snow: its anisotropy and the snow of the tracking noise with its anisotropy, and the off screen share of the head switch. A new number means: `GPU_PARAMETER_FLOATS`, the size in the include comment, the compositor's UBO, `ntsc_screen.gd` (declaration and loop), `test_cpu.gd`.

## Gotchas
- A stage is a `#define`; both front ends build their shader at run time from `NtscLook.stage_defines()`. `test_gpu.gd` goes through all 256 sets: run it after touching the include (a handheld GPU needs 25 minutes for it after a shader change, `-- out/ quick` tries 18 sets and took 13 minutes there: the exact CPU pictures and shader compiles are the rest; give `window_test` a `--timeout` of 1000 or more).
- The filters and noise levels of the signal come from `response.odin`; the sizes of the colour noise, the tracking noise and the row shifts are fits against the CPU picture. To compare a property, render signal only (`use_tape/use_resolution/use_crt` off, `"tv": 0`) both ways on a chart and measure; a whole picture difference hides which part is wrong.
- The CPU makes the low resolution picture OUT of the signal: the shader reads the signal's samples without the grid (`ntsc_read`) around the centre of a low resolution pixel.
- The compositor encodes the 3D picture once in a pass of its own: encoding in `NTSC_FETCH` cost about half as much again. Compare with `test_gpu.tscn -- out [picture.png]` (it prints the mean difference and saves the pictures); for noisy looks look at the pictures, the number punishes any grain.
- The tube is compared alone in `test_gpu.gd` (limits 4 and 5; 8 and 10 before 2026-12-07). A late glow (`glow_late`, the glow_gauss looks) is added after beam and mask, scaled by what they let through (`p[1].y` is the mask's mean, 0 for an early glow). The two line beam wraps a place past its two lines to the next one, or its light is lost (6 levels darker).
- With `NTSC_LINES` the glow reads `ntsc_lines`, else the untreated source: the two ways agree only without glow.
- The CRT beam must not clamp the distance to its scanline: with one line to each pixel row the picture got a third too bright.
- `test_gpu.tscn` and `bench_gpu.tscn` need a window and run ONLY through `godot_extension/tool/window_test` (from odin_utilities): visual testing happens on the chosen display (`demo_kit/monitor.txt`). `test_display.gd` makes a scene refuse otherwise; a new windowed scene calls it first. `--renderer gl_compatibility` tests the screen shader there.
- `bench_gpu.tscn` gives the costs in README (`--viewport 480x270`; it draws into a SubViewport, so the window and display size do not matter). Run it after touching the include and update the tables when they move.
- A script error in a `--script` run leaves Godot running: always give `--quit-after`.
