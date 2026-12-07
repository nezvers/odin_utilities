# godot_ntsc

## Build and run

Run from this folder (Godot 4.4 or newer as `godot` in PATH).

```sh
odin run ../tool/build -- . godot_project --name ntsc --release --import   # the extension
godot --path godot_project                                                 # the demo
odin test . -strict-style -vet                                             # the processor, without Godot
odin test godot_test -strict-style -vet                                    # builds and runs it in a headless Godot
godot --path godot_project test_gpu.tscn -- out                            # the shaders against the CPU picture (opens a window)
godot --path godot_project bench_gpu.tscn                                  # GPU cost at 1080p and 4K (opens a window)
```

The NTSC / VHS / CRT effect of `openfx/example_ntsc` (our Odin translation of ntsc-rs and NTSCRT) for Godot. It reads the same JSON presets and looks.

## Ways to use it

| Way | Node or resource | Treats | Renderers | Picture |
|---|---|---|---|---|
| Compositor | `NtscCompositorEffect` in a `Compositor` | the 3D scene before tonemapping; UI stays clean | Forward+, Mobile | approximation |
| Screen shader | `NtscScreen` over everything | whatever is behind it, 2D and UI included | all, Compatibility too | approximation |
| Texture shader | `NtscScreen` with `source` | a video, a `SubViewport`, a television in the world | all | approximation |
| CPU | `NtscLook.process_image(image, frame)` | any `Image`: photo mode, baking textures, screenshots | all, headless | the exact effect |

```gdscript
var look := NtscLook.new()
look.look_path = "res://looks/mild_vhs.json"

# 3D, through the compositor
var effect := NtscCompositorEffect.new()
effect.look = look
var compositor := Compositor.new()
compositor.compositor_effects = [effect]
$WorldEnvironment.compositor = compositor

# or over the whole screen: a ColorRect in a CanvasLayer on top
var screen := NtscScreen.new()
screen.look = look
screen.set_anchors_preset(Control.PRESET_FULL_RECT)
$CanvasLayer.add_child(screen)

# or exact, on a picture
var done := look.process_image(get_viewport().get_texture().get_image())
```

All of them can also be set up in the inspector. In your own project copy `addons/ntsc/`, the built library into `bin/` and `ntsc.gdextension` (or build straight into it with the first command, naming your project instead of `godot_project`).

## Paying only for what you use

`NtscLook` has a switch for every stage. A stage runs when the look has it and its switch is on. A stage that is off is not compiled into the shader, so it costs nothing.

| Stage | Switch | GPU | What it does there |
|---|---|---|---|
| Signal | `use_signal` | yes | the filters of the signal (blur, ringing, colour strength, bleed and delay: measured from the exact effect), noise, snow, edge wave, head switch, tracking noise |
| Tape | `use_tape` | yes | the NTSCRT deck: damage, shifted rows, grain, dashes. Which rows are hit is computed on the CPU by the same code as the exact effect |
| Resolution | `use_resolution` | yes | square pixels of a small picture |
| CRT | `use_crt` | yes | scanlines, mask, curvature |
| Glow | `use_glow` | yes | four more samples a pixel |
| RF, TV, camera, compression | (the controls of the look) | **no** | only in `process_image` |

Single controls are changed with `look.overrides = {"vcr_wear": 0.4}`; `look.control_list()` names them all. Keyframed animation and datamosh are not applied by any of these ways.

## What it costs

Measured on a Ryzen 9 9950X with an RTX 2070 SUPER (GPU at 1.7 to 2.0 GHz), median of 160 frames, `bench_gpu.tscn`. Milliseconds the effect adds to a frame; a frame at 60 fps has 16.7.

| Look | Compositor 1080p | Compositor 4K | Screen shader 1080p | Screen shader 4K |
|---|---|---|---|---|
| clean_crt | 0.25 | 1.1 | 0.24 | 1.1 |
| crt_aperture_mask | 0.38 | 1.7 | 0.33 | 1.6 |
| mild_vhs | 0.48 | 2.2 | 0.44 | 2.0 |
| medium_vhs | 0.52 | 2.3 | 0.47 | 2.3 |
| dirty_vcr | 0.69 | 3.5 | 0.56 | 2.8 |

| One stage (controls of dirty_vcr), compositor | 1080p | 4K |
|---|---|---|
| resolution | 0.09 | 0.35 |
| tape | 0.16 | 0.62 |
| crt | 0.19 | 0.76 |
| crt + glow | 0.23 | 0.93 |
| signal | 0.33 | 1.2 |
| signal + tape | 0.34 | 1.6 |
| everything | 0.67 | 2.8 |

Signal and tape get dearer when the CRT stage is on: its beam takes the picture of two scanlines, so their work runs twice for every pixel.

- A GPU that has little else to do runs at a lower clock and then shows larger milliseconds (this one idles at 300 MHz).
- CPU, every frame of the compositor or screen shader: **0.25 to 0.3 ms with the tape stage on** (its table of damaged rows, made on 4 threads; 0.8 to 0.9 ms on one), 0.003 ms with it off. A tape that often sticks (`vcr_sticky` high) takes about 0.6 ms. A lower `NtscLook.tape_rows` makes the table cheaper.
- The signal stage also measures its filters on the CPU, once for each picture size after the look or a control changed: 0.6 to 1.2 ms. A control animated every frame pays it every frame.
- Exact CPU effect, 4 threads: 9 to 16 ms at 640x480, 27 to 44 ms at 1280x720, 58 to 105 ms at 1920x1080. It is for stills and baking, not for every frame of a game.

## How close the shaders are

The shaders are written to look like the effect, not to equal it. On a photograph the mean difference to the exact picture (of 255) was 3 for a clean tube, 4 for mild VHS, 10 for the aperture mask look and 12 for medium VHS. For the dirty VCR look it was 20: the damage is in the same places, but the grain differs (a pixel by pixel number punishes that) and its TV stage is missing. Use `process_image` when it has to be exact.

The filters of the signal are not tuned by hand: the processor sends a spike through the CPU filters of the look and gives the shaders what comes out, so any preset's blur, ringing, colour strength and delays are followed. Noise strength is measured the same way.

The looks in `godot_project/looks/` are from NTSCRT (MIT, `looks/LICENSE-NTSCRT.txt`).
