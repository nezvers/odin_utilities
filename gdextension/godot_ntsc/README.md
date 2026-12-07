# godot_ntsc

## Build and run

Run from this folder (Godot 4.4 or newer as `godot` in PATH).

```sh
odin run ../tool/build -- . godot_project --name ntsc --release --import   # the extension
godot --path godot_project                                                 # the demo
odin test . -strict-style -vet                                             # the processor, without Godot
odin test godot_test -strict-style -vet                                    # builds and runs it in a headless Godot
godot --path godot_project test_gpu.tscn -- out                            # the shaders against the CPU picture (opens a window)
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
| Signal | `use_signal` | yes | blur, colour bleed and delay, noise, dot crawl, snow, edge wave, head switch, tracking noise |
| Tape | `use_tape` | yes | the NTSCRT deck: damage, shifted rows, grain, dashes. Which rows are hit is computed on the CPU by the same code as the exact effect |
| Resolution | `use_resolution` | yes | square pixels of a small picture |
| CRT | `use_crt` | yes | scanlines, mask, curvature |
| Glow | `use_glow` | yes | four more samples a pixel |
| RF, TV, camera, compression | (the controls of the look) | **no** | only in `process_image` |

Single controls are changed with `look.overrides = {"vcr_wear": 0.4}`; `look.control_list()` names them all. Keyframed animation and datamosh are not applied by any of these ways.

## What it costs

Measured on a Ryzen 9 9950X with an RTX 2070 SUPER.

- GPU, compositor at 640x480: 0.06 to 2 ms a frame, depending on the stages (`effect.gpu_milliseconds` shows yours).
- CPU, for every frame of the compositor or screen shader: about 1.8 ms (the tape table and the numbers of the look).
- Exact CPU effect, 4 threads: 9 to 16 ms at 640x480, 27 to 44 ms at 1280x720, 58 to 105 ms at 1920x1080. It is for stills and baking, not for every frame of a game.

## How close the shaders are

The shaders are written to look like the effect, not to equal it. On a photograph the mean difference to the exact picture (of 255) was 3 for a clean tube, 5 for mild VHS, 12 for medium VHS and the aperture mask look. For the dirty VCR look it was 20: the damage is in the same places, but the grain differs and a pixel by pixel number punishes that. Use `process_image` when it has to be exact.

The looks in `godot_project/looks/` are from NTSCRT (MIT, `looks/LICENSE-NTSCRT.txt`).
