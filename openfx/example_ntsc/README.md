# ntsc: an analog video effect as an OpenFX plug-in

An image effect that makes a picture look like it went through NTSC composite video, a VHS tape and an old television. The set of effects and controls follows
[ntsc-rs](https://github.com/ntsc-rs/ntsc-rs) (MIT / ISC / Apache-2.0, a local checkout in the git ignored `references/ntsc-rs`); the code here is written again in Odin
with the rules of this repository (no hidden allocations, buffers allocated once, plain data), it is not a translation line by line.

Status: done. The 56 controls (`settings.odin`), the filters (`filter.odin`), YIQ and fields (`yiq.odin`), the NTSC chain (`effect.odin`), the noise (`noise.odin`), the VHS stages (`vhs.odin`)
and the plug-in (`ntsc.odin`) are written and tested; it renders in Natron (`openfx/tool/natron`) and is listed in the effects demo. Bands of rows run on the host threads, filters and noise use SIMD
lanes (`## Speed`).

## How the effect works (what ntsc-rs does, in the order it does it)

The picture is turned from RGB to YIQ (luma and two chroma planes, floats). A frame is split in fields (every second row); each field goes through the chain, with
the frame number deciding the phase of the color carrier and the noise:

1. **Input luma filter** (none, box, notch) against rainbow artifacts, **chroma low-pass in** (none, light, full: I at 1.3 MHz, Q at 0.6 MHz, delayed 2 and 4 samples).
2. **Modulate** the chroma into the luma plane (a carrier of four samples a cycle, phase moves two samples a row and with the frame).
3. **Composite sharpening** (a negative scaled low-pass: high frequencies are boosted), **composite noise** (fractal noise added to the signal), **snow** (random speckles,
   anisotropy decides if they gather in rows), **head switching** (the bottom rows of the field shift sideways, optionally from the middle of a line with a jittering start and static),
   **tracking noise** (a band of waves, snow and noise).
4. **Demodulate**: separate the chroma out of the signal again with a box, a notch, a 1 or 2 line comb, a 2D filter or an adaptive 2D filter. What the filter fails to separate is the
   dot crawl and the rainbows.
5. **Luma smear**, **ringing** (a notch filter on the luma), **luma noise**, **chroma noise** (per plane), **chroma phase error and noise** (hue rotation per line), **chroma delay**
   (horizontal in pixels, vertical in rows).
6. **VHS**: edge wave (rows shift with noise), the tape speed low-pass of luma and chroma (SP, LP, EP, with a chroma delay), chroma loss (lines that lose color), sharpening.
7. **Vertical chroma blend**, **chroma low-pass out**.
8. **Scale** changes the sample rate the filters think in (bandwidth) and can follow the height of the picture (480 rows are 1).

The IIR filters are constant-k low-passes (three in a row, as one polynomial) or second order Butterworth ones, a notch from the same family; a plane is filtered row by row with an
initial condition (zero or the first sample) and an optional delay.

## Controls

56 controls, all in `CONTROLS` (`settings.odin`) with name, label, kind, range and the default of ntsc-rs; the plug-in defines its parameters from that table and `SettingsFromValues`
turns the values the host gives into `Settings`. Sections with a switch (composite noise, head switching, tracking noise, ringing, luma noise, chroma noise, VHS, scale) are a
boolean parameter and the parameters of the section; a host without parameter groups shows them in a flat list (the `group` field names the section).

## Memory plan (the rules of this repository)

- `Settings` and `ControlValues` are plain data on the stack.
- The planes (Y, I, Q, a scratch plane for the modulated signal and the noise rows) are one `Workspace` allocated when the size of the picture is known (create instance or the first
  render), through the host memory suite or the plug-in's allocator, and reused for every frame; a render of another size replaces it, nothing else allocates per frame.
- Filters are structs of coefficients (`Filter` with up to 7 taps), made per render from the settings, on the stack.
- Random numbers are a counter based generator (SplitMix64 of seed, pass and row), so a row can be made without the rows before it and the result does not depend on the number of threads.
- Bands of rows go to the host multi thread suite (`Runner` in `effect.odin`) for the passes that write only their own row: filters, modulation, every demodulation filter (the signal is copied for all rows first, a band reads the copy of the rows around and writes its own), smear, ringing, noise, snow, phase, tape speed, sharpening. The chroma delay and the vertical blend are banded too, in two steps (the moved rows go to the scratch plane, then they are stored). The edge wave is banded too (its noise depends only on the row of the field). Head switching, tracking noise and chroma loss run on the calling thread: they depend on the whole field (a position counted from the bottom, one random sequence over the rows). A test renders with 2, 3, 7 and 64 parts, last part first, and compares with one part: the picture is the same.

## Order of work

1. Controls and defaults (done).
2. (done) YIQ conversion, fields, filters, modulate/demodulate (box, notch, comb), chroma low-pass, luma smear, sharpening, ringing: the plain NTSC look.
3. (done) Noise: simplex fractal noise, composite, luma, chroma, snow, chroma phase. The noise is ours, not bit for bit that of ntsc-rs (another simplex hash).
4. (done; the edge wave is a 1D simplex blended frame to frame, not the 2D noise of ntsc-rs) VHS: tape speed, chroma loss, sharpen, edge wave, head switching, tracking noise, chroma delay, vertical blend.
5. (done) 2D and adaptive 2D demodulation, interlaced fields, scale.
6. The plug-in (`ntsc.odin`): describe, parameters from the table, render for float and byte RGBA, instance workspace; the demo "effects" lists it with its controls; tests against hand worked
   expectations (a flat picture stays flat, the filters' step responses, the same seed gives the same picture, any thread count gives the same picture).

## Limits

Everything of ntsc-rs that is a control is implemented; the demo "effects" lists it: the plug-in defines a group parameter per section (`group_<name>`, at most 16, a control of a later section stays in the flat list) and the demo draws the controls as a scrolling lane of folds (`ui`), a parameter whose parent is no known group goes into a fold "other". ntsc-rs is not run here for comparison: tests check the behavior of each stage, not the pixels of ntsc-rs.

What differs from ntsc-rs or is not done:
- The noise is ours (another simplex hash, 1D), so a picture does not match ntsc-rs pixel for pixel; the edge wave is a 1D noise blended from frame to frame, not the 2D noise of ntsc-rs.
- The plug-in does not support tiles (it needs the whole picture: comb filters, noise rows, head switching read across the frame) and works on a whole frame at a time.
- Pixels: byte, 16 bit (short) and float RGBA / RGB; no alpha-only output, half float and YUVA answer a format error. Pixel aspect ratio and the fielding of the clip (field order, field extraction by the host) are not used: the effect makes its own fields from the rows (`use_field`).
- Parameters are not animatable beyond what the host does with them (the plug-in reads the values at the render time).
- The edge wave, head switching, tracking noise and chroma loss are described by `Settings` of ntsc-rs but their random sequences are ours.

## Speed`).

## How the effect works (what ntsc-rs does, in the order it does it)

The picture is turned from RGB to YIQ (luma and two chroma planes, floats). A frame is split in fields (every second row); each field goes through the chain, with
the frame number deciding the phase of the color carrier and the noise:

1. **Input luma filter** (none, box, notch) against rainbow artifacts, **chroma low-pass in** (none, light, full: I at 1.3 MHz, Q at 0.6 MHz, delayed 2 and 4 samples).
2. **Modulate** the chroma into the luma plane (a carrier of four samples a cycle, phase moves two samples a row and with the frame).
3. **Composite sharpening** (a negative scaled low-pass: high frequencies are boosted), **composite noise** (fractal noise added to the signal), **snow** (random speckles,
   anisotropy decides if they gather in rows), **head switching** (the bottom rows of the field shift sideways, optionally from the middle of a line with a jittering start and static),
   **tracking noise** (a band of waves, snow and noise).
4. **Demodulate**: separate the chroma out of the signal again with a box, a notch, a 1 or 2 line comb, a 2D filter or an adaptive 2D filter. What the filter fails to separate is the
   dot crawl and the rainbows.
5. **Luma smear**, **ringing** (a notch filter on the luma), **luma noise**, **chroma noise** (per plane), **chroma phase error and noise** (hue rotation per line), **chroma delay**
   (horizontal in pixels, vertical in rows).
6. **VHS**: edge wave (rows shift with noise), the tape speed low-pass of luma and chroma (SP, LP, EP, with a chroma delay), chroma loss (lines that lose color), sharpening.
7. **Vertical chroma blend**, **chroma low-pass out**.
8. **Scale** changes the sample rate the filters think in (bandwidth) and can follow the height of the picture (480 rows are 1).

The IIR filters are constant-k low-passes (three in a row, as one polynomial) or second order Butterworth ones, a notch from the same family; a plane is filtered row by row with an
initial condition (zero or the first sample) and an optional delay.

## Controls

56 controls, all in `CONTROLS` (`settings.odin`) with name, label, kind, range and the default of ntsc-rs; the plug-in defines its parameters from that table and `SettingsFromValues`
turns the values the host gives into `Settings`. Sections with a switch (composite noise, head switching, tracking noise, ringing, luma noise, chroma noise, VHS, scale) are a
boolean parameter and the parameters of the section; a host without parameter groups shows them in a flat list (the `group` field names the section).

## Memory plan (the rules of this repository)

- `Settings` and `ControlValues` are plain data on the stack.
- The planes (Y, I, Q, a scratch plane for the modulated signal and the noise rows) are one `Workspace` allocated when the size of the picture is known (create instance or the first
  render), through the host memory suite or the plug-in's allocator, and reused for every frame; a render of another size replaces it, nothing else allocates per frame.
- Filters are structs of coefficients (`Filter` with up to 7 taps), made per render from the settings, on the stack.
- Random numbers are a counter based generator (SplitMix64 of seed, pass and row), so a row can be made without the rows before it and the result does not depend on the number of threads.
- Bands of rows go to the host multi thread suite (`Runner` in `effect.odin`) for the passes that write only their own row: filters, modulation, every demodulation filter (the signal is copied for all rows first, a band reads the copy of the rows around and writes its own), smear, ringing, noise, snow, phase, tape speed, sharpening. The chroma delay and the vertical blend are banded too, in two steps (the moved rows go to the scratch plane, then they are stored). The edge wave is banded too (its noise depends only on the row of the field). Head switching, tracking noise and chroma loss run on the calling thread: they depend on the whole field (a position counted from the bottom, one random sequence over the rows). A test renders with 2, 3, 7 and 64 parts, last part first, and compares with one part: the picture is the same.

## Order of work

1. Controls and defaults (done).
2. (done) YIQ conversion, fields, filters, modulate/demodulate (box, notch, comb), chroma low-pass, luma smear, sharpening, ringing: the plain NTSC look.
3. (done) Noise: simplex fractal noise, composite, luma, chroma, snow, chroma phase. The noise is ours, not bit for bit that of ntsc-rs (another simplex hash).
4. (done; the edge wave is a 1D simplex blended frame to frame, not the 2D noise of ntsc-rs) VHS: tape speed, chroma loss, sharpen, edge wave, head switching, tracking noise, chroma delay, vertical blend.
5. (done) 2D and adaptive 2D demodulation, interlaced fields, scale.
6. The plug-in (`ntsc.odin`): describe, parameters from the table, render for float and byte RGBA, instance workspace; the demo "effects" lists it with its controls; tests against hand worked
   expectations (a flat picture stays flat, the filters' step responses, the same seed gives the same picture, any thread count gives the same picture).

## Limits

Everything of ntsc-rs that is a control is implemented; the demo "effects" lists it: the plug-in defines a group parameter per section (`group_<name>`, at most 16, a control of a later section stays in the flat list) and the demo draws the controls as a scrolling lane of folds (`ui`), a parameter whose parent is no known group goes into a fold "other". ntsc-rs is not run here for comparison: tests check the behavior of each stage, not the pixels of ntsc-rs.

## Speed

`odin run openfx/example_ntsc/tool/bench -o:speed -- [width height frames]` times a frame (load, effect, store) with 1, 2, 4 ... threads for every demodulation filter and checks that the
picture is the same for every number of threads. On a 32 thread machine (2026-12-04), 1920 x 1080, the defaults of ntsc-rs with VHS on: about 143 ms with one thread, 80 ms with two,
51 ms with four, 35 ms with eight and 29 ms with sixteen (x1.8, x2.8, x4.1, x4.9); more threads do not help (the stages that run on the calling thread, head switching, tracking noise, edge
wave and chroma loss, and the cost of making the threads for every banded stage in the bench, are the rest). The plug-in uses the thread suite of the host instead.

Per stage (the bench prints it too, defaults, NOTCH, ms a frame, 1 thread / 8 threads): input filters, modulation, noise 30.7 / 4.4; demodulation, smear, noise 78.0 / 11.7; tape speed 12.2 / 1.9;
output low-pass 6.1 / 1.1; vhs sharpen 3.0 / 0.7; edge wave 4.0 / 1.1 (banded since); tracking noise 0.2, head switching and chroma loss about 0. What stays serial (head switching, tracking noise, chroma loss) costs under 0.2 ms; the demodulation stage is the biggest.

Noise rows keep the gradients of the cell they walk in (`Simplex1dCached`: one hash per cell instead of two per octave and sample, same values, tested against `Fbm1d`): luma and chroma noise
went from 64 to 42 ms single threaded (5.6 ms with 8 threads); a frame is about 110 ms with one thread and 19.5 ms with 8.

`math.floor` is a call without SSE4.1 (the default target): the cached simplex floors with a truncation and a step down, luma and chroma noise 42 to 35 ms, composite noise and snow 15 to 11 ms,
a frame about 101 ms with one thread and 19 ms with 8. The input stage is now split in the bench: input filters 9.5 ms (an IIR is a chain of dependent steps per row), modulation and sharpening 5.5 ms.

Filters run four rows at a time (`FilterRows4`, one row per lane of a `#simd[4]f32`; an IIR is a chain of dependent steps along a row, rows are independent; same operations in the same order, so the
samples are the same bit for bit, tested against `FilterRow`): input filters 9.5 to 2.6 ms, tape speed 12.3 to 3.3 ms, output low-pass 6.1 to 1.6 ms, smear and ringing 6.1 to 1.7 ms; a 1080p frame is
about 69 ms with one thread and 15 ms with 8. Left: the noise (35 ms, per sample hash and simplex) and composite noise and snow (11 ms).

Noise runs four samples at a time (`simplex4`: the cell and gradient lookup stays per lane with the cache, the polynomial is in a vector; same values, the test uses a row length that is not a multiple of four):
luma and chroma noise 35 to 27 ms, a 1080p frame about 61 ms with one thread and 14 ms with 8. Correction after splitting the stage in the bench: composite noise is 10.5 ms (one octave, but the cell changes every second sample, so it hashes a lot) and snow with its default (0.00025) 0.04 ms.
