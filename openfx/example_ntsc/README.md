# ntsc: an analog video effect as an OpenFX plug-in

An image effect that makes a picture look like it went through NTSC composite video, a VHS tape and an old television. The set of effects and controls follows
[ntsc-rs](https://github.com/ntsc-rs/ntsc-rs) (MIT / ISC / Apache-2.0, a local checkout in the git ignored `references/ntsc-rs`); the code here is written again in Odin
with the rules of this repository (no hidden allocations, buffers allocated once, plain data), it is not a translation line by line.

Status: done. The 179 controls (`settings.odin`), the filters (`filter.odin`), YIQ and fields (`yiq.odin`), the NTSC chain (`effect.odin`), the noise (`noise.odin`), the VHS stages (`vhs.odin`)
and the plug-in (`ntsc.odin`) are written and tested; it was checked in a real host (Natron) and is listed in the effects demo. Bands of rows run on the host threads, filters and noise use SIMD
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

179 controls, all in `CONTROLS` (`settings.odin`) with name, label, kind, range and the default of ntsc-rs; the plug-in defines its parameters from that table and `SettingsFromValues`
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
3. (done) Noise: simplex fractal noise, composite, luma, chroma, snow, chroma phase. The noise is that of ntsc-rs (hash, gradients, generator).
4. (done) VHS: tape speed, chroma loss, sharpen, edge wave, head switching, tracking noise, chroma delay, vertical blend.
5. (done) 2D and adaptive 2D demodulation, interlaced fields, scale.
6. The plug-in (`ntsc.odin`): describe, parameters from the table, render for float and byte RGBA, instance workspace; the demo "effects" lists it with its controls; tests against hand worked
   expectations (a flat picture stays flat, the filters' step responses, the same seed gives the same picture, any thread count gives the same picture).

## Limits

Everything of ntsc-rs that is a control is implemented; the demo "effects" lists it: the plug-in defines a group parameter per section (`group_<name>`, at most 16, a control of a later section stays in the flat list) and the demo draws the controls as a scrolling lane of folds (`ui`), a parameter whose parent is no known group goes into a fold "other". ntsc-rs is not run here for comparison: tests check the behavior of each stage, not the pixels of ntsc-rs.

What differs from ntsc-rs or is not done:
- During development the effect was compared with the real ntsc-rs on 64 configurations (every demodulation filter, field mode, filter type, scale, noise, snow, head switching, tracking noise, VHS, chroma delay, vertical blend, two picture sizes): the largest difference of a channel was about 4e-5 (a color is 0 .. 1), the rounding of the fused multiply add that ntsc-rs uses. That comparison needed ntsc-rs built by hand and is not kept in the repository.
- The plug-in does not support tiles (it needs the whole picture: comb filters, noise rows, head switching read across the frame) and works on a whole frame at a time.
- Pixels: byte, 16 bit (short), half float and float; RGBA, RGB or alpha only (a matte goes through the effect as a grey picture and comes back as its luma). YUVA is converted to RGB and back (BT.601, U and V centred on 0 for float and half, on one half for integer depths).
- Pixel aspect ratio of the source clip scales the horizontal filters (1 / aspect). When the host renders one field (lower or upper) only the rows of that field are written; the effect still makes its own fields from the rows (`use_field`), the field order of the clip is not read.
- Parameters are not animatable beyond what the host does with them (the plug-in reads the values at the render time).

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

## Without a host

The effect core has no OpenFX in it. `odin run openfx/example_ntsc/tool/ntsc_png -o:speed -- input output.png [options]` runs it on a picture or an image sequence. The input is a PNG file, a folder of PNG files (frames in the order of their names, all the same size) or a PNG strip cut into frames with `--strip N`; a single picture with `--frames N` is repeated. Several frames write `output_0001.png` ... and the noise follows the frame number.

- `--set name=value` changes a control by the name of its parameter, e.g. `--set random_seed=3 --set vhs=off --set chroma_demodulation=4`; `-- --list` prints all names with kind, default and range.
- `--scale-in S` resizes every frame before the effect (the filters work in pixels of a TV line, so a tiny sprite needs enlarging first), `--scale-out S` resizes the result, `--resample nearest|linear` picks the sampling of both (nearest keeps hard pixels).

- `--preset file.json` loads a preset in the format of ntsc-rs (the app, or the NTSC settings of an NTSCRT look); `--save-preset file.json` writes the final settings in that format. The ids of ntsc-rs differ from the control names in a few places (`composite_preemphasis`, `bandwidth_scale`, ...): `PresetId` in `preset.odin` is the table, `PresetRead` / `PresetWrite` the library calls. Ids this plug-in has no control for (the removed scanline phase shift) are ignored; a preset is applied where it stands among the options, so a later `--set` wins.
- `--threads N` sets the threads of the effect (default all cores; the picture is the same for any number).
- Transparency: the effect sees the picture on black and the alpha of the input is kept (the colour is taken back off black), so a sprite sheet stays a sprite sheet. `--background RRGGBB` flattens onto that colour instead and writes opaque pictures.

Try it on the sprite strip of the assets: `... -- assets/textures/player_sheet.png out/player.png --strip 8 --scale-in 20`. It is also the shortest example of feeding rows to `EffectRun` from another front end.

## Control strength

`strength_test.odin` renders every control at its minimum, middle and maximum (its group switched on) and compares the picture with the one of the default settings; the mean differences are kept in `control_strength.txt`. The test fails when a control goes dead, wakes up, or acts more than 1.6 times stronger or weaker than the file says, so a change of one stage cannot weaken the controls of another unseen. After a deliberate change: `odin test openfx/example_ntsc -define:NTSC_STRENGTH_UPDATE=true`, then read the diff of the file (it lists every control the change moved). The idea is from the control-strength sweep of NTSCRT (a local reference, not used by the test). The first sweep found a real bug: a ringing frequency of 0 filled the picture with NaN (a notch at frequency 0 has a double pole on the unit circle; ntsc-rs does the same), it is held at 0.001 now.

## RF input (our own extension)

An "RF input" section (off by default, so the default picture is the one of ntsc-rs) puts the picture through a television's antenna socket: a ghost with its own delay, edge crawl, colour, tuner smear, softness and tuner offset. The idea and the knobs are from the RF input of NTSCRT; NTSCRT builds it as a separate receiver at six samples a carrier cycle, here the knobs act on the modulated signal this effect already has (`rf.odin`: a pass on the signal before the demodulation reads it, a pass on the decoded planes after), so the numbers are our own choices and there is nothing to compare with. The ntsc-rs preset format has no ids for these: `rf_*` are written by `PresetWrite` and ignored by other readers.

## TV sync (our own extension)

A "TV sync" section (off by default) warps the finished picture like a set whose sync circuits fail (`tv.odin`): vertical hold (the picture rolls, a black bar crossing it), horizontal hold (slides sideways, past the lock range it tears into slanted bands with wild colour), flagging (the top leans), hum bars and tearing (a band of rows jumps for a frame). The knobs follow the Glitch stage of NTSCRT. Two models draw them, chosen by "TV model":

- **Approximation** (the default): every warp is drawn directly (a constant shift, a lean that dies out over a set length, a sine of hum). All its numbers are controls ("... (approximation)": lock knobs, speeds, slant, lean, hum bend; the blanking bar and the hum bars, drift and brightness are shared with the simulation).
- **Simulation**: the two circuits of a set. The vertical oscillator is pulled to the sync pulses inside a lock range and slips by the beat sqrt(detune^2 - lock^2) past it (so the roll speed follows from the knob); the horizontal oscillator is a row by row loop with a detector, a proportional and an integral term (the AFC, "AFC response") and a free running offset from the knob. Inside its range the picture slides as far as the loop strains; past it the loop slips and tears into bands, the colour wild. A head switch jump at the end of the field before and the hum pull the detector, so flagging is the loop settling and a slow AFC leans further. The loop of a field starts from a warm up of 64 rows, so a frame depends on nothing before it (any frame renders alone, in bands, on any number of threads); its constants are controls too ("... (simulation)").

The sequence of the roll in the simulation is uniform (NTSCRT's is the continuous Adler beat with a sine lag). Like `rf_*`, `tv_*` are not ids of ntsc-rs; an NTSCRT look's `glitch.values` (`vertical_hold`, `horizontal_hold`, `afc_speed`, `hum`, `rf*`, `ghost_level`, `ghost_delay` in microseconds) are read by `PresetRead` into the same knobs, whichever model is chosen; the model and the constants are written and read as the `tv_*` ids of a preset of this plug-in.

## Low resolution (the Downscale stage of NTSCRT)

A "Low resolution" section (off by default; `resolution.odin`): the picture is resampled down to a width in columns (and the rows that keep its shape) and drawn back at its size with square pixels, after the NTSC chain and before the TV warps, like NTSCRT's pipeline. Six methods as in NTSCRT: Nearest (chunky), Nearest+ (a narrow Gaussian), Bilinear, Bicubic (Mitchell-Netravali), Lanczos-3, Area. The `downscale` section of an NTSCRT look (`enabled`, `width`, `method`) is read by `PresetRead`. The plug-in keeps the size of its output; NTSCRT makes the picture smaller. The rows are resampled per field, so an interlaced picture is taken down per field.

## CRT (the CRT stage of NTSCRT)

A "CRT" section (off by default; `crt.odin`) is the last stage, after the TV warps: linear light (input gamma), glow (a Gaussian bleed, per plane), scanlines (one per line of the picture: the Low resolution rows, or "Scanlines"; the beam is wider where the picture is bright), curved glass with rounded corners, a phosphor mask (aperture grille, slot, dots), boost, screen noise and the display gamma. NTSCRT runs RetroArch shaders (glow_gauss, aperture, royale, ...), which are mostly GPL code: this is a CRT of our own with the same knob names, so the numbers of a look map, the picture is not the shader's. `PresetRead` reads the `shader` section of an NTSCRT look: `enabled` and the parameters of glow_gauss / glow_lanczos (BLOOM_STRENGTH, BOOST, gamma, CURVATURE, warp, corner, shadowMask, maskDark, maskLight, noise_amt) and of aperture (scanline size and shape, mask size and strength, halation, brightness); the rest is ignored. While the stage runs the planes of the workspace hold R, G, B.

## Camera (the capture half of the Digital video stage of NTSCRT)

A "Camera" section (off by default; `camera.odin`) comes first in the chain: sensor noise (new every frame, much stronger in the colour) with low-light noise (up to 8 times in dark parts) and noise reduction, vertical smear (a bright spot leaks into its column), white balance, tint, saturation, CCD response (more gain and a highlight knee) and sharpening with a halo width. The ids and meaning follow NTSCRT, the arithmetic is ours; sharpening and noise reduction work along the rows only. `PresetRead` reads the same knobs from the `digital` section of an NTSCRT look. Not here: the aliasing of NTSCRT (it needs the capture resolution the camera reads the source at; the plug-in keeps the size of its picture). Frame rate, fields and the sensor are, see below.

## Stages alone

Every stage has its own switch, so the plug-in can stand in for a separate one: "NTSC signal" (on by default, with `ntsc_enabled` of an NTSCRT look) is the switch of the whole composite chain: the input filters, the signal and its noise, the VHS section, ringing and the rest; off, the picture is not turned into a signal and the other stages (camera, compression, resolution, VCR deck, TV, CRT) run on their own. The RF input is part of the signal and needs it on. One plug-in keeps the order of the stages fixed; a host that wants another order puts several instances of it in a row, each with its own stages on.

The camera also has a **frame rate**: the picture holds the source frame the camera took last (`FrameHoldTime`). It works through the time the plug-in fetches the source at, and the plug-in answers the frames needed action with that held frame, so it needs no history of its own; the rate of the source is the effect's frame rate (25 when the host has none).

## Compression (the compression half of the Digital video stage of NTSCRT)

A "Compression" section (off by default; `compression.odin`) puts the picture through the block transform of a lossy codec, after the camera and before the signal is made: the colour kept at 4:2:2, 4:2:0 or 4:1:1 and decoded smooth or blocky; blocks of 4, 8 or 16 pixels through the DCT with the quantiser of JPEG (the tables of the standard scaled by the quality as libjpeg does: flat tiles, ringing, lost detail); deblocking (small steps at block edges are smoothed, real edges stay); generations (coded again with the blocks a few samples elsewhere); data loss (runs of blocks, single blocks, rows of blocks, shown as gray, green, or the row above pulled down) and bit errors (striped blocks, level errors that carry on along the row). The bands of rows are cut along the block grid, so the picture does not depend on the number of threads. "Last picture" concealment shows the source frame before (fetched one frame earlier, held in three more planes only while that mode is on, an approximation of the picture the decoder still holds; without an earlier frame the block stays as it is). **Keyframes, datamosh and added motion** (`mosh.odin`): with a keyframe interval above 0 the decoder's errors persist until a keyframe gets through: lost blocks (Last picture), a keyframe thrown away (Datamosh is the chance, the first is never) and motion the decoder was told about that never happened (Pan, Tilt, Zoom, Swirl at a speed). The plug-in finds the error again for every frame from the last keyframe the decoder received (as NTSCRT does): it fetches the source frames from there through the host, finds the motion vectors of the 16 x 16 blocks (a diamond search on the luma) and carries the error along them (`MoshReplay`); the picture shown is the coded one plus that error. It costs twelve more planes while on and the search of every frame since the keyframe (at most 96 frames). Measured (`odin run openfx/example_ntsc/tool/bench_mosh -o:speed`, 1920 x 1080, a pan on every frame, the worst case): about 9 ms a replayed frame on one thread, 3.5 ms on eight, plus loading the frame (a row at a time, 3 ms); a 24 frame interval replays in about 0.2 s on one thread. **Reuse the frame before** (off by default) makes playing forward cost two steps a frame instead: the replay of the frame before is kept and the next frame builds on it, bit for bit the same picture, with one catch: the source of the last frame is checked, a source frame earlier than that that changed while the effect stayed on a later frame is not seen (turn it off, or move off the frame and back, to be exact then). The plug-in tells the host that a frame depends on every frame since the keyframe (frames needed), so a host that caches frames invalidates them correctly. The strength test cannot see these controls (they act through the host), the Natron check proves the datamosh on a scene cut. `PresetRead` reads these knobs from the `digital` section of an NTSCRT look.

## VCR deck and tape (the Deck and Tape knobs of the Glitch stage of NTSCRT)

A "VCR deck" section (off by default; `vcr.odin`, between the signal and the TV): cassette number, recorded speed (SP, LP, EP), generation, wear, oxide flaws (dropouts, filled from the line above by the dropout compensation or black and white streaks), scratches, creases (a band of noise that sweeps up the picture every frame, with a timing jump), edge damage, mold, sticky shed, vaseline, head wear, head dirt (the two heads take turns field by field, so one can fail while the other is clear), dirt buildup, head mismatch, head switching in microseconds, back tension, flutter, tracking and search. NTSCRT follows the tape and heads through time and plays them back as an FM signal; here every defect is drawn directly and decided by the frame number and the cassette alone, so a frame renders without the ones before it and bands give the same picture on any thread count. The ids are NTSCRT's, so its looks load (old ids `head_clog`, `crinkle`, `dropouts`, `tracking`, `timebase_jitter` become the knobs that replaced them).

### Bitrate limit, fixed bitrate, buffer
**Bitrate limit** is a real budget of bits counted from what the coding takes (every quantised coefficient costs a few bits plus two per doubling, the estimate NTSCRT uses, made from a histogram of the coefficients so a trial costs a few hundred bins). 0 is no limit; up the slider the share tightens from about 2 bits a pixel to a hundredth of one. A frame that needs more is quantised coarser until it fits, no further than about quality 46%. **Fixed bitrate** coarsens busy frames (detail) and keeps calm ones fine. With a keyframe interval, **Buffer** (seconds of bits) is a loan: the keyframe may take more than its share and the frames after it pay it back; a frame that does not fit even at the coarsest quantiser while the buffer is in debt is not sent, and the decoder keeps showing the last frame that was sent (the picture freezes, the signal chain still runs on it, so noise moves). The plug-in walks the frames since the keyframe to know this (`rate.odin`, `RateReplay`: the bits of a frame are counted from its difference to the last sent source frame, a little cheaper than the picture after the signal chain; every frame costs a transform of the picture, split over the host threads: 1920 x 1080 measured with `bench_mosh`, 75 ms a frame on one thread and 19 on eight, so a 24 frame interval is about half a second a render; **Reuse the frame before** keeps the state of the walk and makes the next frame one step, with the caveat described there). The errors of the keyframe replay (datamosh, lost blocks that show the last picture) do not know about skipped frames.

### Camera fields
**Fields** (Camera section) is what becomes of an interlaced camera's two fields: *One field* keeps the even lines and shows each twice, *Woven fields* puts the even lines of the frame and the odd lines of the frame before together (what moved between them breaks into comb teeth, which the compression then struggles with), *Blended fields* mixes every line with the two beside it (1-2-1), the cheap deinterlacing. It acts while the picture is read, so it works for RGB and RGBA pictures (not for alpha only or YUVA); the plug-in asks the host for the frame before. Progressive is the default. With *One field* the CRT draws one scanline for each pair of repeated rows, twice as tall (the 240p look), unless its number of lines is set.

### Block colors (Video 1)
**Codec** (Compression section) chooses how the picture is compressed: DCT (the default) or *Block colors*, Microsoft Video 1 (1992, Video for Windows): every 4 x 4 block becomes one, two or eight flat colours of 5 bits a channel, whichever is the cheapest that stays within the error the quality allows (quality 0 is nearly everything one colour, 100% nearly every block exact to 15 bits). It keeps full colour and has no deblocking, so block size, chroma and deblocking are ignored; generations, data loss, bit errors and fixed bitrate (it coarsens the error limit) still apply. **Skipped blocks**: with a keyframe interval a block that did not change (within the error limit) since the frame before is not sent, so it keeps what the encoder had: still parts of a picture freeze between keyframes, the chunky ghosting of the early CD-ROM clips. The plug-in finds the encoder's picture at the frame before by coding the source frames from the last keyframe in turn (`video1.odin`, `Video1Replay`, the same walk as the keyframe replay), and the frame is coded against it. The replay codes the source as it is, without the camera, so with the camera on a block differs more from its reference and fewer are skipped; it shares its planes with the keyframe replay of the decoder's errors (datamosh, added motion, last picture), which wins when both are on. Measured with `bench_mosh` at 1920 x 1080: 17 ms a replayed frame on one thread, 4.4 ms on eight (a 24 frame interval: 0.4 s on one thread, 0.1 s on eight), loading the frames included. **Reuse the frame before** keeps the reference and makes the next frame one step, the same picture bit for bit (with the usual catch about an earlier frame edited). Left out against the real codec: the bitrate limit is not modelled (there is no transform to count bits of). Without a keyframe interval every frame is coded alone.

### Camera sensor
**Sensor** (Camera section; `sensor.odin`) is *Three chips* (the picture as it is), *One chip (webcam)*, a mosaic of red, green and blue filters where every pixel sees one colour and the other two are guessed from the neighbours (false colour and a zipper at edges and fine detail), or *One chip (camcorder)*, the cyan, yellow, magenta and green filters of a 90s camcorder read two rows at a time (the colour has half the detail and lags a line, it smears down at horizontal edges, a sharp vertical edge picks up false colour). The arithmetic is the one of NTSCRT, nothing is added. It runs after the camera pixels, so the sensor noise goes through the same reconstruction and comes out in blotches. It works in bands of lines over the host threads, each band with 16 rows of the scratch plane for its buffers and copies of the neighbour lines made before any band runs (a unit test runs five bands one after the other and compares with one band), so a picture of fewer than 16 rows is left alone. At 1920 x 1080 the camcorder takes about 40 ms on one thread and 6.5 ms on eight (the power curves of its linear light run through tables of 4096 steps, error below 1e-4), the mosaic about 19 ms on one. The mosaic follows the rows of the field, not of the picture (an upper or lower field shifts the pattern). The camcorder reads the two fields as one exposure (NTSCRT keeps separate noise for them).

### Cost of the whole chain
`odin run openfx/example_ntsc/tool/bench -o:speed -- 1920 1080 3` prints every stage with one thread and with eight. The defaults (the ntsc-rs chain) take about 69 ms a frame on one thread and 15 ms on eight. With every section on at its defaults (camera with the camcorder sensor, compression with a generation, VCR deck, RF, TV, low resolution, CRT) a 1920 x 1080 frame takes about 610 ms on one thread and 150 ms on eight, 1850 and 354 ms before the glow, the transform and the resampling were rewritten (2026-12-05). Those three now run along the output in the inner loop (tiles of 256 outputs, one multiply and add per tap) with every output still added up over its taps in the same order, so the numbers are the old ones bit for bit (unit tests compare each with the plain loops); the quantiser steps are made once for a picture. With the sensor split over the threads too the whole chain takes 608 ms on one thread and 114 ms on eight. Left: the CRT glow, the transform of the compression and the mask and gamma are the largest stages (the CRT ones are bound by `pow` and `exp`, which a table would change in the last digits, so they stay exact by default). **Fast curves** (CRT section, off by default) is the optional alternative: the gamma curves and the beam of the scanlines through tables with interpolation (error below 1e-4, a unit test keeps it under a level of 8 bits), 540 ms instead of 609 on one thread at 1080p (the linear light 28 to 11 ms, the scanlines 52 to 12, the mask and gamma 43 to 24).
