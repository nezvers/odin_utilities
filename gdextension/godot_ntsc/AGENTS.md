# godot_ntsc: notes for agents

A sub library of `gdextension` (see ../AGENTS.md); the effect itself is `openfx/example_ntsc`. README.md is the user facing description.

## Files
- `response.odin`: the filters of the signal measured on the CPU effect (a spike in, `ResponseTaps` makes 12 luma and 6 colour samples of what comes out). A new linear filter of the effect is followed by itself; anything random or across rows must be switched off in the probe.
- `processor.odin`: everything that is not Godot (tests at the bottom). `entry.odin`: the class `NtscProcessor` over it. `openfx/example_ntsc/gpu_rows.odin`: the tape rows for the shaders.
- `godot_project/addons/ntsc/`: `ntsc_look.gd` (look + stage switches), `ntsc_screen.gd`, `ntsc_compositor_effect.gd`, `shaders/ntsc_core.gdshaderinc` (all picture math, shared by both).
- The shader side is GDScript and GLSL because `gdextension` has no virtuals with arguments and no RID kind, which a `CompositorEffect` in Odin would need.

## The parameter block `p[23]`
Written by `ProcessorGpuParameters`, read by the include; the include's header lists it. `p[3].y` (scanline shape) is written by `NtscLook.gpu_data`. A new number means: `GPU_PARAMETER_FLOATS`, the size in the include comment, the compositor's UBO, `ntsc_screen.gd` (declaration and loop), `test_cpu.gd`.

## Gotchas
- A stage is a `#define`; both front ends build their shader at run time from `NtscLook.stage_defines()`. `test_gpu.gd` goes through all 32 sets: run it after touching the include.
- The filters and noise levels of the signal come from `response.odin`; the sizes of the colour noise, the tracking noise and the row shifts are fits against the CPU picture. To compare a property, render signal only (`use_tape/use_resolution/use_crt` off, `"tv": 0`) both ways on a chart and measure; a whole picture difference hides which part is wrong.
- The CPU makes the low resolution picture OUT of the signal: the shader reads the signal's samples without the grid (`ntsc_read`) around the centre of a low resolution pixel.
- The compositor encodes the 3D picture once in a pass of its own: encoding in `NTSC_FETCH` cost about half as much again. Compare with `test_gpu.tscn -- out [picture.png]` (it prints the mean difference and saves the pictures); for noisy looks look at the pictures, the number punishes any grain.
- The CRT beam must not clamp the distance to its scanline: with one line to each pixel row the picture got a third too bright.
- `test_gpu.tscn` needs a window. Run it passive and on the second display: write `godot_project/override.cfg` with `[display]` / `window/size/no_focus=true`, pass `--position X,Y`, delete the file after. `--rendering-method gl_compatibility` tests the screen shader there.
- `bench_gpu.tscn` gives the costs in README (run it the same passive way; it draws into a SubViewport, so the window and display size do not matter). Run it after touching the include and update the tables when they move.
- A script error in a `--script` run leaves Godot running: always give `--quit-after`.
