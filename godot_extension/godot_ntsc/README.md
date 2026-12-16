# godot_ntsc

## Build and run

Run from this folder (Godot 4.4 or newer as `godot` in PATH). The two GPU scenes open a window and run only through `window_test`, which puts it on the display named in `demo_kit/test_settings.txt` (or `--monitor <name>`) without taking the focus.

```sh
odin run ../tool/build -- . godot_project --name ntsc --release --import   # the extension
godot --path godot_project                                                 # the demo (keys on screen; T: TV faults, C: video codec, L: next look, 1..8: stages)
odin test . -strict-style -vet                                             # the processor, without Godot
odin test godot_test -strict-style -vet                                    # builds and runs it in a headless Godot
odin run ../tool/window_test -- godot_project test_gpu.tscn -- ../out/     # the shaders against the CPU picture (`-- ../out/ quick`: 18 sets of stages, not 256, for a slow GPU) (also --renderer mobile or gl_compatibility before the --)
odin run ../tool/window_test -- godot_project bench_gpu.tscn --viewport 480x270     # GPU cost at 1080p and 4K
```

The NTSC / VHS / CRT effect of `openfx/example_ntsc` (our Odin translation of ntsc-rs and NTSCRT) for Godot. It reads the same JSON presets and looks.

## Ways to use it

| Way | Node or resource | Treats | Renderers | Picture |
|---|---|---|---|---|
| Compositor | `NtscCompositorEffect` in a `Compositor` | the 3D scene before tonemapping; UI stays clean | Forward+, Mobile | approximation |
| Screen shader | `NtscScreen` over everything | whatever is behind it, 2D and UI included | all, Compatibility too | approximation |
| Texture shader | `NtscScreen` with `source` | a video, a `SubViewport`, a television in the world | all | approximation |
| CPU | `NtscLook.process_image(image, frame)`, `process_image_async` | any `Image`: photo mode, baking textures, screenshots | all, headless | the exact effect |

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

# or exact, on a picture: it takes tens of milliseconds and more, so on a thread
var done: Image = await look.process_image_async(get_viewport().get_texture().get_image()).done
```

`process_image` keeps the pictures it is given, for what in the effect needs the frames before: keyframes and datamosh, lost blocks that show the last picture, the buffer of the bitrate limit, interlaced camera fields and a slow camera. Give the frames of a clip in order, with their numbers and at `frames_per_second`, and they come out as in the video plug-in; `forget_frames()` starts another clip. A clip may start between two keyframes: its first picture stands for the ones before. It keeps at most the frames since the last keyframe (about a hundred, 4 bytes a pixel each), none when every frame is coded on its own.

`process_image_async` returns a job: `await job.done` gives the picture (`job.image` holds it afterwards). The look and the image are taken as they are at the call, pictures are made one after the other in the order asked for, and the shaders go on drawing meanwhile. `finish_images()` waits for all of them; the look does that by itself when a running game quits (a `--script` that quits before its first frame has to call it).

All of them can also be set up in the inspector. In your own project copy `addons/ntsc/`, the built library into `bin/` and `ntsc.gdextension` (or build straight into it with the first command, naming your project instead of `godot_project`).

## Paying only for what you use

`NtscLook` has a switch for every stage. A stage runs when the look has it and its switch is on. A stage that is off is not compiled into the shader, so it costs nothing.

| Stage | Switch | GPU | What it does there |
|---|---|---|---|
| Signal | `use_signal` | yes | the filters of the signal (blur, ringing, colour strength, bleed and delay: measured from the exact effect), noise, snow, edge wave, head switch, tracking noise |
| Tape | `use_tape` | yes | the NTSCRT deck: blur, damage, shifted rows, its grain (per pixel, ripple, colour streaks), dashes. Which rows are hit is computed on the CPU by the same code as the exact effect |
| TV | `use_tv` | yes | vertical and horizontal hold (both models), flagging, hum bars, tearing: the rows are computed on the CPU by the same code as the exact effect |
| Compression | `use_compression` | compositor; the screen shader (Compatibility too) draws a fast approximation of the block codec: the quantiser steps of the look on the low frequencies of each block and the DC of the colour, subsampled colour (no ringing, deblocking, generations, rate control (such looks are not drawn), loss, datamosh, bit errors or block colours; a source texture needs mipmaps); `NtscScreen.codec_tier` Accurate (source texture only) does the codec's own transform in five small passes of its own (at 640 x 480: 4.4 ms a frame on a desktop GPU, 2.1 ms on a handheld; the fast tier 0.5 and 0.75), for blocks up to 16 and up to three generations, with smoothed colour, deblocking, lost blocks (not the stretched kind) and bit errors; the fixed bitrate and the bitrate limit are found from samples of the coefficients (a few percent off the exact steps); the bitrate buffer, keyframes, datamosh and added motion are drawn by the fast tier | the block codec (DCT blocks of 4, 8 or 16, or the block colours of Video 1), subsampled colour, deblocking, generations, lost blocks, bit errors, fixed bitrate and bitrate limit, keyframes with datamosh, added motion and lost blocks that stay (the decoder's error is carried from the rendered frame before, not replayed from the keyframe: no cap on the interval, and it starts over after a jump in the frame number) and the Buffer of the bitrate limit with the frames a starved stream skips (counted on the difference from the last source sent, a source frame at a time) |
| Resolution | `use_resolution` | yes | square pixels of a small picture |
| CRT | `use_crt` | yes | scanlines, mask, curvature |
| Glow | `use_glow` | yes | four more samples a pixel |
| RF aerial | (part of the signal) | partly | the ghost, the colour knob, smear, softness and edge crawl. Mistuning only in `process_image` |
| Camera | `use_camera` | compositor; the screen shader (Compatibility too) draws its colour part, the grain, the sharpening and the smear: exposure, flare, white balance, tint, saturation | auto exposure and CCD response, white balance, flare, vertical smear, sensor grain, noise reduction, sharpening, aliasing of the downscale, a slow frame rate, the colour mosaic of the one chip sensors and their grain, woven and blended interlaced fields (of the rendered frame before) |

`NtscLook.sharp_capture` (off by default, compositor only) chooses how the picture is shrunk for the camera and the codec. Off: an average of what each pixel covers. On: the Lanczos filter of the exact effect, crisper detail in a downscaled picture at about 0.2 ms more at 1080p and 0.7 ms at 4K for a camera that takes every frame (cheap_camcorder).

## Changing controls

Select an `NtscLook` in the inspector: **Controls** lists every control of the effect, a section for each part, as a slider, checkbox or list of choices. A row has the name and the tooltip the effect gives the control (the plug-in `addons/ntsc/plugin.cfg` draws them: enable it under Project Settings, Plugins; the demo project has it on). A row shows what the look says. A change is kept in `overrides` (only that is saved with the resource), the revert arrow of a row takes it out again, and **Reset controls** takes out all. A part the look does not have is switched on with its own checkbox (the first of its section); a stage switch that is off still wins.

Datamosh by hand: `look.hold_datamosh()` freezes the picture of the current frame (or of `from_frame`) as the smear buffer, the source then drags it along with its motion and no keyframe cleans it, until `look.release_datamosh()` lets a whole picture arrive (`await look.hold_datamosh_from_screen(viewport, frames)` waits for `RenderingServer.frame_post_draw`, reads the viewport and makes that finished picture the smear buffer (the exact effect starts from it too; the 3D scene in a SubViewport keeps text and UI out of it); `release_datamosh(at_frame)` schedules the end, `hold_datamosh(from, frames)` holds for a number of frames) (`is_datamosh_held()`, `clear_datamosh()`). The scene `demo_mosh.tscn` shows it: a turning cube crosses a small scene and the hold starts while it is on the screen (Space holds, R releases, H turns the automatic hold off; with textured surfaces: a flat colour gives the motion search nothing to follow and no smear). The compression stage must be on; the compositor (Forward+ and Mobile), `process_image` and a `NtscScreen` with a `source` texture (any renderer, Compatibility too) draw it; a screen shader over the screen itself (no `source`) cannot (it cannot keep a frame).

From code: `look.overrides = {"vcr_wear": 0.4}`, or one at a time `look.set("controls/vcr/vcr_wear", 0.4)`. `look.control_list()` names them all. Keyframed animation is not applied by any of these ways; keyframes and datamosh of the compression by the compositor and by `process_image`.

## What it costs

Measured on a Ryzen 9 9950X with an RTX 2070 SUPER (GPU at 1.7 to 2.0 GHz), median of 160 frames, `bench_gpu.tscn`. Milliseconds the effect adds to a frame; a frame at 60 fps has 16.7.

| Look | Compositor 1080p | Compositor 4K | Screen shader 1080p | Screen shader 4K |
|---|---|---|---|---|
| clean_crt | 0.25 | 1.1 | 0.23 | 1.0 |
| crt_aperture_mask | 0.29 | 1.1 | 0.44 | 2.1 |
| mild_vhs | 0.28 | 1.2 | 0.57 | 2.5 |
| medium_vhs | 0.28 | 1.2 | 0.61 | 2.7 |
| dirty_vcr | 0.57 | 2.9 | 0.82 | 3.9 |
| cheap_camcorder | 0.32 | 0.80 | not drawn | not drawn |
| webcam_glitchy_dataloss | 0.25 | 0.65 | not drawn | not drawn |
| glitchy_block_video | 0.24 | 0.64 | not drawn | not drawn |

| One stage (controls of dirty_vcr), compositor | 1080p | 4K |
|---|---|---|
| resolution | 0.09 | 0.35 |
| tape | 0.21 | 0.85 |
| crt | 0.19 | 0.80 |
| crt + glow | 0.23 | 1.0 |
| signal | 0.30 | 1.2 |
| signal + tape | 0.35 | 1.8 |
| tv | 0.13 | 0.55 |
| compression, downscaled to 320 | 0.21 | 0.79 |
| cheap_camcorder with `sharp_capture` | 0.52 | 1.45 |
| compression, no downscale (works at 1280 across) | 0.50 | 0.95 |
| compression with a fixed bitrate, no downscale | 0.52 | 1.0 |
| compression with a bitrate limit, no downscale | 0.95 | 1.5 |
| compression with keyframes and datamosh, no downscale | 0.74 | 1.28 |
| compression with a bitrate limit and its buffer (keyframes), no downscale | 1.3 | 1.8 |
| compression, block colours, no downscale | 0.21 | 0.65 |
| camera, downscaled to 320 | 0.20 | 0.58 |
| camera, no downscale (works at 1280 across) | 0.90 | 1.3 |
| everything but camera and compression | 0.37 | 1.5 |

On a handheld (an AMD APU, Forward+, Linux) the same stages cost roughly 3 to 8 times as much at 1080p: signal 2.2 ms, tape 2.4, CRT 2.2 (2.2 with glow), TV 0.8, resolution 0.7, signal + tape 3.3, compression 2.5 (1.0 when it works at 320 across), datamosh 4.1, the bitrate buffer 5.4 (6.2 when every macroblock is counted: `count_stride` 1; the rate finding counts every second one of a picture with 2500 or more), camera 2.3 (0.8 at 320 across). At 4K the signal stage alone takes 8.6 ms, so only the cheap stages (resolution, TV, a downscaled codec) fit there. The bitrate buffer is the dearest stage there.

With the CRT on, the compositor works out the signal and the tape once for each scanline (at the full width) and not for every pixel it lights: about half the cost of the VHS looks, the same picture without the glow (within 0.04 of 255 on a flat tube, about 1.5 on a curved one). The glow is taken from those finished scanlines, closer to the exact effect than the screen shader, which takes it from the untreated picture. So the CRT with them can cost less than they do alone. The screen shader cannot do that and pays for every pixel twice.

- A GPU that has little else to do runs at a lower clock and then shows larger milliseconds (this one idles at 300 MHz).
- CPU, every frame of the compositor or screen shader: **0.25 to 0.3 ms with the tape stage on** (its table of damaged rows, made on 4 threads; 0.8 to 0.9 ms on one), 0.005 ms with it off (the TV's rows and the numbers of camera and codec cost microseconds). A tape that often sticks (`vcr_sticky` high) takes about 0.6 ms. A lower `NtscLook.tape_rows` makes the table cheaper.
- The signal stage also measures its filters on the CPU, once for each picture size after the look or a control changed: 0.6 to 1.2 ms. A control animated every frame pays it every frame.
- Exact CPU effect, 4 threads: 9 to 16 ms at 640x480, 27 to 44 ms at 1280x720, 58 to 105 ms at 1920x1080. It is for stills and baking, not for every frame of a game.

## How close the shaders are

The TV and the codec use the arithmetic of the exact effect: alone, they were within 1.1 (of 255) of the exact picture on a test chart and a photograph (fixed bitrate and bitrate limit within 0.6), the TV within 0.25. Two things differ for the codec: a downscaled picture is made with a simple average unless `sharp_capture` is on (at a fine quality 320 wide was 2.8 from the exact picture on the chart and 1.1 on a photograph, with it 0.35 and 0.43), and without a downscale an interlaced look (`use_field` 4 or 5, the default) codes each field alone there but the whole picture here. The ghost is one sample, so it is sharper than the real one.

The camera alone was within 0.35 of the exact picture (without grain; its grain is a different pattern of the same strength, within 1%). The three looks made of camera, codec and downscale (cheap_camcorder, webcam_glitchy_dataloss, glitchy_block_video) were 2.4 to 5.6 from the exact picture on both test pictures.

The rest of the shaders is written to look like the effect, not to equal it. On a photograph the mean difference to the exact picture (of 255) was 2 for a clean tube, 3 for mild VHS, 8 for the aperture mask look and 13 for medium VHS. For the dirty VCR look it was 21, and that is nearly all noise falling on other pixels: the exact effect against itself with another `random_seed` gives 19 on the same photograph. Blurred a little (9 pixels) the numbers were 5.8 for the shaders and 4.1 for the two exact pictures. The tube alone (scanlines, mask, glow) is within 2.5 of the exact one, and within 1 after the blur. On a test chart of saturated bars, signal and tube together were 3.4 to 5.0 from the exact picture after the blur, the exact effect against itself 1.5 to 3.6. Use `process_image` when it has to be exact.

The filters of the signal are not tuned by hand: the processor sends a spike through the CPU filters of the look and gives the shaders what comes out, so any preset's blur, ringing, colour strength and delays are followed. Noise strength is measured the same way.

The looks in `godot_project/looks/` are from NTSCRT (MIT, `looks/LICENSE-NTSCRT.txt`).
