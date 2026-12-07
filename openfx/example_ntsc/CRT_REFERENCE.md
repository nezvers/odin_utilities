# Our CRT against NTSCRT's CRT shaders (a measurement, not a port)

NTSCRT draws its CRT with RetroArch shaders (`references/NTSCRT/Vendor/slang-shaders/crt`, mostly GPL: not ported, see README "Beam model"). The checkout holds
their renders of one picture (`port/spike/ref-mac/crt-*-plain.png`: `TestAssets/testpattern.png`, area downscaled to 320 x 240, shader output 1280 x 960).
This is how close our CRT stage gets to each of them, by fitting our own controls to the picture. Nothing of a shader's code is used; the fit is a black box.

Method (local only, nothing in the tests): the 320 x 240 picture is enlarged 4x with nearest (1280 x 960), then
`ntsc_png --set ntsc_signal=0 --set crt=1 --set crt_lines=240 --set use_field=3 ...`; the mean absolute difference per channel (0 .. 255) is taken without an 8 pixel border.
The search tries the mask kinds, the beam model and a few glow amounts, then moves each knob up and down with halving steps. `start` is our defaults with the mask on.

| shader | start | fitted | mask | beam | glow | in / out gamma | boost | mask dark / lit | beam dark / bright / shape |
|---|---|---|---|---|---|---|---|---|---|
| crtglow_lanczos | 50.4 | 8.8 | none | two lines | 0.32 | 1.95 / 1.95 | 1.36 | | 0.55 / 1.55 / 1 |
| crtglow_gauss | 48.4 | 9.3 | none | two lines | 0.33 | 1.88 / 2.03 | 1.30 | | 0.54 / 1.5 / 1 |
| crt-easymode | 23.1 | 7.9 (rows beam, no glow) or 9.4 (two lines, glow 0.21) | grille | rows | 0 | 1.95 / 2.05 | 1.30 | 0.80 / 1.18 | 0.68 / 1.85 / 0.65 |
| crtsim | 36.9 | 12.9 | none | two lines | 0.21 | 1.73 / 1.53 | 1.11 | | 0.69 / 1.45 / 0.8 |
| crt-royale | 34.3 | 15.2 | grille | two lines | 0.23 | 2.18 / 1.83 | 1.28 | 0.56 / 1.19 | 0.53 / 1.78 / 1 |
| crt-aperture | 25.9 | 19.0 | none | two lines | 0.01 | 1.73 / 1.73 | 1.05 | | 0.64 / 1.5 / 1 |
| crt-hyllian | 34.1 | 25.4 | none | two lines | 0.08 | 1.75 / 2.08 | 1.05 | | 0.49 / 1.5 / 1 |

What it says: the glow shaders and easymode are within about 9 of 255 of our stage (the scanline profile, gamma and boost are close: at a flat column our rows go 70 / 85 where the shader's go 70 / 83),
royale and crtsim are loosely matched, aperture and hyllian are not (their horizontal filtering and their own masks have no counterpart in our controls). The fit is one picture, so it
shows the order of magnitude, not a preset. The reference pictures are not in this repository's tests and must not be (external pictures stay a local development tool).

## With the shaders themselves (the built `ntscrt-spike`)

`references/NTSCRT/port/target/release/ntscrt-spike.exe` (built locally with `cargo build --release -p ntscrt-spike` after `port/fetch-librashader.sh`) runs the real shaders: on `testpattern.png` it
reproduces `ref-mac` (mean difference 0.14 of 255), so it can render pictures made for the purpose. The probe (320 x 240 in, 1280 x 960 out, `... crt-easymode.slangp out.png 1280 960 320 240 area`):
sixteen grey columns (0 .. 255 in steps of 17), seven colour patches (red, green, blue, cyan, magenta, yellow, white), a one pixel white line each way, a single pixel and a 2 x 2 square on black.
The same fit on the probe (mean difference of 255, our defaults with the mask on -> fitted; per area: grey patches / colour patches / lines):

| shader | start | fitted | grey | colour | lines | what the numbers say |
|---|---|---|---|---|---|---|
| crtglow_lanczos | 34.4 | 4.2 | | | | our two-line beam, glow 0.36, gammas 1.8 / 1.9, boost 1.3: a close match |
| crtglow_gauss | 33.1 | 4.2 | | | | the same with glow 0.31 |
| crt-easymode | 17.8 | 4.2 | 3.2 | 4.7 | 4.4 | grille mask, input gamma 1.93, output 1.8, boost 1.19, mask dark 0.7, beam 0.61 / 1.53 |
| crtsim | 29.8 | 6.7 | | | | no mask visible, glow 0.21, beam 0.69 / 1.45 / shape 0.8 |
| crt-royale | 23.6 | 10.5 | 17.7 | 4.7 | 3.1 | its mask is our grille in the same phase (red, green, blue by the pixel column), but soft: at grey 153 a lit phosphor reads 252 and its neighbours 93 and 77 on a red pixel, 130 and 128 on a green one (the middle phosphor gets light from both sides), and the contrast falls as the picture brightens (86 against 24 at grey 51, 255 against 251 at 255). I tried a mask softness (a share of each neighbouring phosphor's light, a three tap blur of the mask) on top of a grid of dark, lit and softness values: the best fit with softness (8.8) is the same as without (8.8), so the bleed is not the missing piece and the control was not kept. The grey patches stay the worst (14.0 against 4.8 on the colour ones), so what royale does to grey differs from a mask that multiplies the light (its mask contrast falls with brightness, which a boost with clipping does not reproduce) |
| crt-aperture | 19.5 | 10.4 with Beam position 0.125 (14.3 without) | 20.4 | 14.0 | 1.4 | its beam is not centred between two rows (rows 70 / 140 / 172 / 140 at grey 153): the control Beam position (`crt_scan_phase`) moves the middle of the beam; 0.125 with four rows a line is the shader's. The rest is its own mask and filtering |
| crt-hyllian | 25.1 | 19.0 | 24.2 | 25.1 | 1.4 | the scanline profile matches (rows 100 / 171 / 169 / 96 against ours 94 / 163 / 163 / 94) but its first pass is a colour look-up table (Sony Wega), which changes every colour: no control of ours does that |

Reading the probe also gave the shapes to expect: easymode's mask is a 3 pixel RGB grille at 0.7 strength, its rows go 30 / 44 / 44 / 30 at grey 51 and 225 / 250 / 250 / 225 at 255 (the beam widens with brightness); the glow shaders lose their
scanlines at full white (255 on every row) because the glow fills the gaps; crtsim has no scanlines on flat grey at all (its bloom and mask only).

(A first reading of royale's mask suggested a shifted pattern; that was a mistake of mine: the columns were counted from the patch, not from the picture. With absolute columns the phase is ours, so no mask offset control was added.)

## crt-royale, measured with grey fields (nothing of its code read)

Reading the 16 grey columns of the probe on a bright row, per pixel column phase (red, green, blue phosphor) and channel, in output values:
- the lit channel of a pixel rises about 1.5 to 1.8 times the input (input 17 -> 26, 51 -> 86, 102 -> 188, 136 -> 243) and clips at 255 from input 153 on: a gain above 1 in the display's encoding, not a darkening mask;
- the other channels are not a flat "dark" level: the red channel under a green phosphor is 0.73 to 0.85 of the input, under a blue phosphor 0.26 to 0.36, although both neighbour the red phosphor at the same distance, so the light spread is not symmetric
  (at input 153 a red pixel reads 252 / 93 / 77, a green one 130 / 253 / 128, a blue one 76 / 97 / 252 in R / G / B);
- the dark row of a scanline rises faster than the bright one (lit red 12 -> 137 -> 255 over the dark row from input 51 to 153 to 221 against 86 -> 252 -> 254), the beam widens strongly with brightness.

A grid over dark, lit and boost with the gammas at 2.2 fitted worse (13.8) than the descent from the earlier fit (10.5), so the two-value mask (lit gain, dark gain) and the boost cannot give this. What would: a 3 x 3 table of gains (phosphor column x channel) in place of "lit" and "dark", with the asymmetry above;
that is a new mask kind with nine numbers, to be added only if a royale look is wanted. No royale look was added.

### The royale look (coupled triad)

The mask kind *Coupled triad* (`crt_mask` 4) takes nine gains (`crt_triad_rr` ... `crt_triad_bb`: the pixel column of the red, green or blue phosphor, then the channel). Fitting them, the gammas, boost, beam and glow to the probe gives royale's render 7.5 instead of 10.5
(grey patches 11.9, colour patches 4.0, lines 3.4): gains 1.36 / 0.44 / 0.43 on the red column, 0.53 / 1.44 / 0.53 on the green, 0.40 / 0.45 / 1.36 on the blue, boost 1.74, gammas 2.13 / 1.57. It is the sixth *Look* (`presets/crt_royale.json`).
The grey patches stay the worst part: royale's mask contrast falls with brightness in a way a fixed gain does not follow.

### The hyllian look (colour matrix)

The Sony Wega look-up table of crt-hyllian mixes a little of the other colours into each primary (its red patch reads 252 / 46 / 46, its blue 0 / 59 / 230). A 3 x 3 colour matrix in linear light (`crt_matrix_rr` ... `crt_matrix_bb`, identity by default) fitted
with the gammas and beam takes the probe difference from 19.0 to 16.6; the rest is the horizontal filtering and the look-up table's nonlinearity, which a matrix cannot do. It is the seventh *Look* (`presets/crt_hyllian.json`).

Tried and not kept: a *triad softness* (each column's gain mixed with its two neighbours', to smooth the checkered fringe our Royale look shows on blue next to green, where the real render is smooth). Fitted together with the nine gains and the rest it stayed at 0 (probe difference 7.51 -> 7.36 with softness 0,
the optimiser rejected every positive step), so the fringe is not what the probe difference is made of; it stays a known visual difference of the Royale look (crop on a green / blue edge: mean difference 4.1, the pattern is stronger than the real one).

### The two pixel mask of aperture and hyllian

Their renders alternate every output pixel (aperture: red and blue 176, green 136 on one pixel, green 176 and red and blue 136 on the next; hyllian 194 / 115), which the earlier fits missed because they averaged over it: both shaders carry a magenta / green
pair mask at the output resolution. The mask kind *Magenta / green pair* (`crt_mask` 5, lit and dark gains, size as the others) reproduces it. Refitted with it, aperture goes from 10.4 to 3.9 and hyllian from 16.6 to 6.3 (probe difference), so the horizontal filtering
that I had suspected was this mask. Both looks use it now (`presets/crt_aperture.json`, `crt_hyllian.json`; 4.0 and 6.3 were still falling at the fifth round).

### Royale refitted for the mask pattern

Comparing the period 3 column pattern of a bright row (what the mean difference hides): the real render has the lit channel at 202 and its neighbours at 53 to 99, ours had 169 and 81 to 96, a pattern difference of 21.6.
The fit with that pattern in the objective (mean difference plus 0.15 times the pattern difference) lifts the diagonal gains to about 2.2 and lowers the output gamma to 1.36: mean difference 7.8 (was 7.5), pattern difference 7.0. The look uses it.
The same check for the other looks (mean difference / pattern difference): easymode 4.2 / 4.3, glow_gauss 4.2 / 1.8, glow_lanczos 4.2 / 2.9, sim 6.7 / 4.2, aperture 3.9 / 0.9, hyllian 6.3 / 5.5.

Superseded: a *triad bloom* tried before (the dark columns of a channel catch up as the channel gets brighter) was judged at the gains of the fit without it, and its refit ran with a control that had been removed (the renders failed and the
script read a stale picture), so its "no gain" is not a result. The real mechanism, read in the bright pass of crt-royale, is the *Bloom* below.

### Bloom (the bright pass of crt-royale), 2026-12-05

Read in crt-royale: the mask and the amplification (it divides by the mask's average, hence our gains above 1) push lit phosphors past white. Its bright pass takes, per pixel, the share of the light that would clip, `ratio = clamp(((1 - spill) / (u * light) - 1) / (centre - 1), 0, 1)`
(`spill` = u times what a gaussian blur says the neighbours put on the pixel, `centre` the centre weight of the gaussian, `u` = 0.8), blurs that share with a gaussian whose sigma blurs a triad, and adds it back; the diffusion is a plain 7.5 % crossfade to a blurry copy.
We implement the bright pass in this form (`crt_bloom` = u, `crt_bloom_sigma`; our own code from the idea): pixels that stay below white are untouched, those that would clip give a growing share to their neighbours, energy is kept (a test). A first version that spread only light past white
(excess over 1) fitted worse (probe 7.9, pattern 4.6); this one, refitted from a start with a lower boost, ends on bloom 0.82 (crt-royale's own 0.8) and sigma 1.0: probe difference 7.36, column pattern 3.5, blue-edge crop 4.5.
The fit has two basins: the first start (boost 1.3) stayed at bloom 0.34 and 7.9. The fringe on saturated blue is fainter but still visible near the edge; the real picture also carries the halation blur of the earlier passes (a smooth blue gradient next to the green), not modelled.
The look's glow (0.21) plays the part of the diffusion.

### What crt-easymode does (read 2026-12-05)

Its picture, in order: a sharpened horizontal Lanczos of the source; the colour raised to the input gamma (with an optional dilation that squares bright colours); one brightness for the whole pixel, `(brightest channel + luma) / 2`; a beam width that grows with that brightness;
the scanline weight `1 - cos(...)^width * strength`; the scanline *fades with brightness* (`mix(col * scan, col, clamp(brightness, min, max))`, bright pixels have no scanline at all); the mask (1 on the lit phosphor, `1 - strength` on the others, period 3, applied after the scanlines); the output gamma; the boost.
Our look matches it within 1 to 4 levels over the grey ramp. The one visible difference left is that its beam follows the brightness of the whole pixel: for pure blue (brightness 0.54) the dark row of a scanline is 209, ours 223 (red 219 / 223, green 225 / 224).
Following it exactly needs the three colour planes unchanged while each plane is scanlined; the planes are scanlined one after the other in place (plane 0 is stored before plane 1 is read), so it needs a fifth plane of the workspace or a three plane scanline stage. Tried to the point of implementing a `crt_beam_shared`
control, not kept: the memory cost is out of proportion to one colour's second row.

### What crtsim does (CC0, read 2026-12-05) and the Sim look redone

crtsim has no scanlines: its mask picture (64 x 32, tiled once per source pixel) is uniform down the rows and holds a faint red / green / blue phosphor pattern (lit 255, dark 79; the mask opacity 0.3 and brightness 0.5 turn that into gains of about 0.94 to 1.15),
and the picture gets an additive wide bloom (a seven sample Poisson blur of about 19 pixels, times 0.1), then barrel distortion. The probe render shows exactly that: constant rows (139 down a grey patch), and along a row red up by 9 % on even pixels, blue up by 10 % on odd pixels, green flat.
The earlier Sim look had scanlines (fitted as if the beam were needed); without them the same controls reach 3.6 instead of 6.7, with the new mask kind *Red / blue alternate* (`crt_mask` 6: red lit on even pixel columns, blue on odd, green never) 3.12.
The look sets `flat` (more lines than rows: no scanline gaps) and the alternate mask; gammas 1.59 / 1.60, boost 0.99, mask gains 1.10 / 0.99. Its bloom does not reach what the fit could see on the probe (glow 0.001), so it is not modelled.
Lesson: look at the vertical profile of a real render before fitting a beam; a fit will find parameters that approximate a structure that is not there.

### Structure check of all seven renders (rows down a grey patch, horizontal autocorrelation of a row), 2026-12-05

| render | rows (4 of one patch) | horizontal period | our look |
|---|---|---|---|
| easymode | 90 131 131 90 | 3 (grille) | two lines, grille: matches |
| glow gauss / lanczos | 99 168 168 99 / 102 172 172 102 | none (smooth) | two lines, no mask: matches |
| aperture | 56 123 156 123 | 2 (magenta / green) | two lines at phase 0.125, pair mask: matches |
| hyllian | 83 155 154 81 | 2 (magenta / green) | two lines, pair mask: matches |
| royale | 65 130 129 65 | 3 | two lines, coupled triad: matches |
| sim | 139 139 139 139 | 2 (red / blue) | flat, alternate mask: matches (was wrong before) |

No other look assumes a structure the real render lacks.

### Halation (crt-royale's diffusion) as a late glow, 2026-12-05

A second probe (`halo`: small and large white squares, a red and a blue square and a line on black, rendered by crt-royale) shows what the grey and colour patches cannot: around a bright square the real picture has a smooth skirt about 16 pixels wide
with no scanline gaps and no mask pattern (right of the edge: 145, 43, 30, 18, 9, 0 over 20 pixels). In crt-royale the diffusion is a 7.5 % crossfade to a blurry copy of the picture, applied after the mask; our glow ran before the scanlines and the mask,
so its skirt was cut into scanlines and coloured by the mask and mostly lost. The control *Glow after the mask* (`crt_glow_late`) runs the mask stage first and the glow after it (the glow blurs the masked picture, whose mean gain is about 1).
A crossfade of weight w is the same as an additive glow of g = w / (1 - w) with the gain divided by 1 + g, which the boost and gamma of the fit absorb, so no separate crossfade control is needed. Royale refitted with it (probe + the area around the shapes of the halo probe, 97 pixel margin):
probe difference 7.4 -> 5.8, halo area 4.05 -> 2.26, grey patches 11.2 -> 9.5, the skirt right of the white square 255 255 134 48 30 16 8 3 against 255 236 145 43 30 18 9 0. Glow 0.16, radius 0.006, bloom 0.87 / sigma 1.9.
Our skirt is a gaussian, the real one is flatter and has square corners (a box-like blur); not modelled.

### The halo probe for the other looks (probe difference + the area around the halo shapes, early / late glow), 2026-12-05

| look | before | early glow, refitted | late glow, refitted |
|---|---|---|---|
| glow gauss | 4.2 + 7.4 | 2.8 + 3.6 | 2.3 + 2.4 (kept) |
| glow lanczos | 4.2 + 7.2 | 2.7 + 3.3 | 2.3 + 1.9 (kept) |
| easymode | 4.2 + 6.4 | 2.0 + 1.6 (kept) | 2.1 + 1.5 |

The patches alone could not tell these apart; the halo shapes show the skirt, and fitting both lowers the patch difference as well (the glow gets a share of the light instead of the gammas compensating). The glow looks use *Glow after the mask* (their glow is applied after the beam in the shaders), easymode keeps the early glow
(the difference is within noise there). Aperture (1.8), hyllian (2.4) and sim (3.1) were already close on the halo area.

### The hyllian colour table, 2026-12-05

crt-hyllian's first pass sends the encoded picture through a 32 x 32 x 32 look-up table (a Sony Wega look) and then raises it to 2.4. A 216 colour cube (6 levels a channel, 16 pixel patches) rendered through the whole look showed what the matrix could not do:
(0, 153, 255) leaks 44 into red in the render (ours 8), (255, 255, 102) darkens blue to 72 (ours 94); the colour cube error was 7.5 with the matrix, 4.8 after refitting the matrix on the cube, and 1.7 with the table.
The table image is not copied: the licence of the images in the slang-shaders repository is not stated (the shader itself is MIT, and the images are distributed as part of it, which suggests the same terms, but it is not said). What is in `crt_lut.odin` is a measurement of the pass's behaviour:
a slang preset with only that first pass was rendered (`ntscrt-spike`, 320 x 240, flat 8 x 8 patches of a 9 x 9 x 9 grid of colours) and each patch read back (the output is the colour raised to 2.4, so the table value is the patch to the power 1 / 2.4): 2187 numbers, trilinear between the nodes, 2 % of the data of the image.
If a table derived this way is not wanted, delete `crt_lut.odin` and the control `crt_lut`; the matrix of the look comes back from the git history (cube error 4.8, probe 6.6).
Hyllian look refitted with it: colour cube 7.5 -> 1.7, probe difference 6.3 -> 5.7. The matrix controls stay (identity by default).

### The colour cube for every look (216 colours, mean error of the patch means / leak into a channel whose input is 0, ref and ours), 2026-12-05

easymode 3.0 / 0.0 and 0.7; glow gauss 1.2 / 3.4 and 4.0; glow lanczos 1.3 / 3.6 and 3.9; sim 1.6 / 2.5 and 1.5; aperture 3.0 / 0.0 and 0.7; royale 3.9 / 3.9 and 4.0; hyllian 1.7 / 22.1 and 20.8 (mean leak; only hyllian's table gives large crosstalk, up to 52 levels).
No other look needs a colour table; royale has the largest cube error left, which comes from its brightness dependent mask and bloom, not from its colours.

### Aperture with the grey ramp in the objective (tried, not kept), 2026-12-05

Fitting boost and mask levels of crt-aperture on the colour cube patch means plus the probe (boost 1.014 -> 1.094, mask 0.823 / 1.29 -> 0.743 / 1.37) took the patch mean error from 3.0 to 1.4 and removed the grey offset, but the probe difference rose from 3.9 to 4.4 and the whole cube picture difference from 4.0 to 4.4 (halo 0.69 either way). The patch centres gain what the scanline and mask edges lose; the look stays as fitted on the probe.


## The shaders as the NTSCRT app draws them

The seven looks above are fitted to the Mac renders in `spike/ref-mac` (the shaders at the defaults of their `.slangp` files; `ntscrt-spike` reproduces them to 0.4). The app and `ntscrt-cli` draw glow_gauss, glow_lanczos and aperture with parameters of their own (BLOOM_STRENGTH 0.1, BOOST 1.1, GLOW_ROLLOFF 2.4 ... in every look file), which is a different picture: the CLI differs from the spike by about 14.5 on the same input. Looks 8 to 10 ("NTSCRT Glow Gaussian", "NTSCRT Glow Lanczos", "NTSCRT Aperture") are fitted to the CLI: `ntscrt-cli render <320 x 240 picture> --ntsc off --glitch off --vcr off --digital off --downscale off --long-edge 1280 --look <a look that names the shader>`, ours on the picture enlarged 4 times with nearest, `crt_lines=240`, noise off, a coordinate descent over the gammas, boost, beam, glow and mask (local script, nothing in the tests). Mean absolute difference per channel (0 .. 255) on testpattern: glow_gauss 15.8 to 5.1, glow_lanczos 5.3, aperture 9.2 (the coupled triad stays at its defaults); on game-frame (not used by the fit) glow_gauss 9.7 to 5.8. A look file that names one of these shaders chooses its Look on loading, so the parameters it lists (they are the shader's own knobs) do not count then.

An interleaved frame is drawn by the CRT as a whole: the fields run through the signal stages one after the other, and the CRT works on the picture in order afterwards (before, each field got scanlines of its own, which left no gaps at 240 lines on a 960 row picture).

## Aperture look: the mask is read off the shader, the source filtering is still missing (2026-12-06)

`crt-aperture.slang` (EasyMode) with the NTSCRT parameters (MASK_COLORS 3, MASK_STRENGTH 0.35, BRIGHTNESS 1.5) mixes the picture with `picture * mask * MASK_COLORS` by the strength, with a mask of one output pixel per colour: the gain of the lit channel is 0.65 + 0.35 * 3 = 1.7 and of the others 0.65. The coupled triad of the look is now that (it was fitted to 1.5 / 0.5 before): game-frame 12.4 to 11.9, test pattern 36.6 to 31.9 (mean abs difference of 255 at 1280, CRT alone, `crt_lines=240`). A fit of the triad on both pictures goes to no mask at all (the numbers do not improve with a mask) because of what is missing:
the shader samples a 320 x 240 texture at 1280 pixels (a Gaussian glow and two Lanczos filters at the source resolution, SHARPNESS_IMAGE 1 and EDGES 1), so one source pixel is a soft spot of about 8 output pixels with the mask ripple inside; our CRT works on the picture at the output size (4 x nearest of the source in the tests), so a pixel is a hard 4 pixel block and the mask shows as coloured speckle. A horizontal filter at the source resolution (the columns the picture had before it was enlarged, as `crt_lines` is for the rows) is the next step for every CRT look, not the mask.

**Source columns (same day).** `crt_columns` (`Crt.columns`, `passCrtColumns`) is that horizontal step: the picture is read as that many samples (the pixel in the middle of each block of the enlarged picture) and interpolated again at the output width with the two lobe Lanczos kernel of the EasyMode shaders, in linear light, before the glow and the beam. 0 means the width of the Low resolution picture when it is on (the Downscale of NTSCRT hands the shader its small picture), else all columns (no step). Against NTSCRT at 1280 with the source enlarged four times and `crt_columns=320`: clean_crt 5.84 to 4.57 (game frame) and 5.14 to 4.03 (test pattern), the aperture look 11.95 to 11.41 and 31.9 to 31.5 (its beam and glow model is not the shader's: that is what is left there). Over the 46 looks at 320 pixels the mean difference went from 9.18 to 8.90; the aperture looks with a Downscale got worse at 320 pixels because of the mask change of the same day (they are better at 1280).

**Smoothstep beam (same day).** `CrtBeam.SMOOTH` (`crt_beam` 2) is the scanline weight of crt-aperture: `smoothstep(1 - 2 d / size) / size` per channel, `size` mixed from the dark and bright size by `value^(1/shape)`, no light from the neighbour scanlines. The aperture look uses it (`CrtLook.smooth`), refitted with source columns on (coordinate descent against the CLI at 1280, both test pictures): game frame 11.4 to 9.1, test pattern 31.5 to 22.8. The fit moved away from the shader's own numbers (gamma 2.6, mask almost flat), so something else differs still (the shader's Lanczos plus Gaussian glow at the source resolution is only approximated by the source columns step and our glow).

**What the engine really draws for the aperture mask (same day).** A flat grey picture through `ntscrt-cli` with the aperture look shows period two columns, not the shader's period three: red and blue swap (about 1.14 / 0.86 of the flat grey) and green stays. `CrtMask.COUPLED_PAIR` (`crt_mask` 7, the first six gains of the triad table) draws that; the aperture look uses it with the smoothstep beam, and the beam now also weighs a picture with a line to every row (the weight at the middle of a line is not 1). Fitted jointly at 320 (a line per row) and 1280 (source enlarged 4 times). The fit cannot make both sizes match (joint mean difference about 19 of 255 against 14.8 at 1280 alone): the engine's result depends on the output size in a way our model does not yet explain, and the glow costs about 2.6 more of those points than the same look without glow (a refit of the glow as the shader's: saturate(blur - scanlined colour)^2 * halation after the beam, which needs a saved copy of the blurred picture, is the open item). Over the 46 looks at 320 px: 8.82 to 8.71 (the looks with a Downscale gain, `crt_aperture_mask` at native size loses 1.4).

**Size dependence explained (same day).** `ntscrt-cli` on a flat grey (128) with the aperture look gives a mean of 78 at every output size from 320 to 1920 (at 320, a line per row, there are no scanlines and no mask at all; at 640 a constant; the stripes appear from 960). So the engine renders the shader finer than the output and averages: the smoothstep weight integrates to half a line for any beam size up to a line, and the brightness stays the same. `CrtBeam.SMOOTH` now averages the weight over the extent of each row (16 samples, one table over the colour per row) instead of reading it at the middle of the row; the native size no longer comes out 20% too dark (our grey was 110 at 320 against 78). Refit at 320 and 1280: joint mean difference 19 to 17.8; over the 46 looks 8.71 to 8.67.

**Stripes averaged over the pixel, and a flaw in my fits (same day).** From the flat grey at five sizes the engine's internal width is 1920: an output pixel is the mean of the stripes (red, green, blue, one internal pixel each) it covers (R pattern 220/148/148 at 1920, alternating at 1280 because two output pixels hold three internal ones, constant at 640). `CrtMask.SUPER` (`crt_mask` 8; `CRT_INTERNAL_WIDTH`, `crtStripeShare`, `CrtMaskRow.steps`) computes that for any width through a 48 entry table over the phase; mask dark / light are the gains of the other / the lit channel (the shader: 0.65 / 1.7, fitted 0.63 / 1.21). The fits of the earlier notes of this day ran with the preset's VCR deck switched on (my comparison switched the signal, TV, RF, camera and compression off but not `vcr_deck`), so the tape noise sat in every error: with it off the same model went from 17.5 to 5.7 (1280 and 320, two pictures) and the fitted values are close to the shader's own (output gamma 2.4, boost 1.5, halation 0.14, input gamma 2.6 against 2.4). The final fit also holds two cases with a Downscale (7.6 joint over six cases). The 46 look metric rises 8.67 to 8.76 because `crt_rf_edge_crawl` and `glitchy_title_screen` get brighter with the right CRT (CRT alone on `crt_rf_edge_crawl`: 7.85 against the CLI; the rest of that look, the RF and tape stages, is brighter than the CLI's by itself: the full look is 36.0 against 26.3 mean grey); that is the next stage to compare, with the same stagewise method.

**Stagewise brightness (same day).** The two looks that got brighter were not the CRT: a look file keeps the Aliasing value of its digital stage even when that stage is off (`crt_rf_edge_crawl`: stage off, aliasing 0.82) and the engine draws none then, while the preset reader applied it (the colour fringes and +2.6 grey of the Downscale). The reader now zeroes it with the stage off (test added). The CRT also clamps its input to 0 .. 1 (the shader reads an 8 bit texture; ringing and noise overshoot had brightened the picture). With the Resolution stage alone against the CLI: 1.8 (game frame), 5.3 (test pattern). Looks over 46: 8.66. Comparing stages one at a time needs every switch of that stage off in both programs, the aliasing lives in the Resolution section but belongs to the digital stage.

**Two lines beam averaged over the row (same day).** The looks of glow_gauss and glow_lanczos (27 of the 46 presets) were fitted at 1280 only: at 640 their error against the CLI is 1.3 to 2 times larger and at 320 (a line to every row) 3 to 6 times, our picture 15% too bright (the beam returned early with a line to every row; the engine averages the beam over the internal rows of each output row). The two lines beam now averages 1 to 8 samples a row (`1920 * 0.75 / rows`: the internal rows a row covers) and no longer skips period one: looks over 46: 8.66 to 7.40. A joint refit of the NTSCRT glow_gauss and glow_lanczos looks at 320, 640 and 1280 (CRT alone, two pictures) lowers their CRT-only error (9.1 and 7.9 to about 7 and 6.2 over six cases: input gamma 2.28 and 2.25, glow 0.175 and 0.418) but raises the full pipeline metric from 7.40 to 7.52, because the rest of the pipeline carries its own brightness biases the CRT then compensates; the old values stay until those stages are compared too.

**Stage by stage at 320 (same day, `stg4`: one stage on in both programs, game frame).** Deterministic stages: Downscale 0.6 to 3.5 (area / nearest), CRT alone 6.1 to 6.5 on the glow looks; the glitch (TV, RF) and VCR deck stages with noise off or at their seeds show 0.0 here because the CLI switches them off together with its own flags, and the noisy ones (ntsc signal 3 to 12, tape 4.5 on `2_second_glitch`) cannot match positionally (different random generators). The refit of the glow looks lowers the CRT-only error to 5.0 but leaves the picture 14% too bright at 320 for glow_lanczos (mean 37.0 against 32.5): a fit of absolute differences trades brightness for structure, so it needs a term for the mean (the engine keeps the mean of a grey constant at every size), and the model of those two looks does not yet conserve it. Left as is.

**Glow looks refitted with a mean term (same day).** The fit (`fit7`: six cases at 320, 640 and 1280, mean absolute difference plus the difference of the means) now keeps the brightness of the engine at every size: NTSCRT glow_gauss input gamma 2.30, glow 0.213, radius 0.00275; glow_lanczos input gamma 2.25, output gamma 2.16, boost 1.35, glow 0.40. `glitch_1` CRT alone: means 30.6 / 34.8 / 33.9 against 32.5 at 320 / 640 / 1280 (it was 37.0 at 320). The 46 look metric stays at 7.42 (7.40 before).

**The looks of the other shaders at three sizes (same day).** Easymode already agreed at all sizes (game frame 3.4 to 3.9, test pattern 10 to 11). Sim (27 to 29 on the test pattern), royale (25 to 28) and hyllian (13 to 19) were fitted at 1280 only and by an older method; refitted with `fit7` / `fit8` (six cases at 320, 640 and 1280, mean absolute difference plus the difference of the means; royale with the nine triad gains and the bloom as free values): sim 9 to 10 test pattern / 5 to 6 game frame, royale 13 to 17 / 4.5 to 6.4, hyllian 13.5 to 8.1 (the fit score). The look files in `presets/` follow.

**Final scaling of the Downscale picture (same day).** With only the Downscale stage on, the engine's picture at 320 from a 256 wide Downscale differed from ours by 5.3 (test pattern, checker area): it draws the small picture over the output by the area each output pixel takes from it (1.25 texels a pixel: the two overlapped texels by their shares; a whole ratio gives crisp blocks, as the 20 pixel blocks of a 64 wide picture at 1280), ours drew nearest blocks of uneven 1 and 2 pixels. `texelSpan` and the two passes of `resolution.odin` now draw by area: 0.03 against the CLI on the test pattern and 0.01 on the game frame (area and nearest Downscale). Looks over 46: 7.42 to 7.38. `glitchy_title_screen` is not comparable in this setup: its timeline keeps effects on in the CLI whatever the stage flags say.

## Head dirt on a real photo (2026-12-06)

A real photo (a cat, 135 x 240) showed what the game frame hid: with `90s_vhs_bootleg` the tape alone was far darker and grainier than NTSCRT (mean 101 against 125, grain 16 against 5.6 for the source). Head dirt (0.66) with dirt buildup (1) clogged a whole head in our deck (every other field at noise 0.3 and a third of the colour), while NTSCRT answers 0.66 with a trace (grain 2.8 against 2.2 clean, 4.3 to 7.3 at 1.0 growing over the loop). Head dirt is now a grain that grows as the cube of the knob, grows with the frames (the tape drags over it) and differs per head; dirt buildup is a slight film on a tape that sheds plus a rare clog. The tape alone on that look: 30.5 -> 15.9 against the CLI, the 46 looks on the photo 9.05 -> 8.75. Still different: NTSCRT keeps colour through the tape (ours loses chroma with the grain), the head switch band at the bottom is larger there (head_switch 5.5), and the dirt dropouts are bars in ours, dashes there.

The tape's bandwidth (same photo): a deck that is on softens the picture even with a new tape. Fitted with a horizontal Gaussian at 135, 270 and 540 wide, NTSCRT blurs by a share of the width: about 0.0015 (generation 0), 0.0056, 0.0066, 0.0075 (generations 1 to 3); ours was a fixed 0.5 pixel at any size and nothing at generation 0 (`VCR_BANDWIDTH_SIGMA`, three running means, a three tap kernel under about a pixel). Differences to the CLI after it (mean abs, 135 / 270 / 540 wide, generation 0): 6.1 / 4.2 / 5.0 -> 6.0 / 3.7 / 3.7. What stays: the grain of the tape (random) and a width of 134 for a 135 wide picture in the CLI (it drops a column).

Back tension (found on the three photos; the earlier check with a game frame and a look without a `digital` key had read the look as version 2): in NTSCRT a tight tape does not only hook the top, it shifts the whole picture sideways by 0.0078 of the width for each unit of tension above half (measured per row at 320 wide: knob 0.75 gives 5 pixels, 1.0 gives 9, -1 gives -8) with a hook of 3 to 5 pixels over the top rows. The knob of a version 4 look goes four times as far above half (`top_end`, gain 3: tension 4 at the end); looks before version 4 held the tension itself, so the reader turns them into the knob that gives the same ((tension + 3) / 7 above half). Means over the 46 looks on three photos: 8.73 / 5.90 / 6.63 -> 8.13 / 5.10 / 5.95; `crt_rf_edge_crawl` tape alone 22.9 -> 9.5.

## Head switch and dropouts (2026-12-07)

Measured with the tape alone on a photo at 640 and 320 wide. Head switching: NTSCRT moves the last 1.4% of the rows to the LEFT (ours moved 2.5% of them to the right) by about 0.93 of the knob's microseconds (mean of six fields, 15% spread), falling as exp(-rows / 0.031 of the height) while the TV's AFC pulls it back; what is left bends the top of the picture to the right (0.0047 of the width at 5.5). Per row shifts at the bottom now match. Dropouts: with the compensator on NTSCRT shows the spark at the start of each filled dropout (ours showed nothing at all, the copy of the line above is invisible), off it shows long dashed streaks (ours solid black bars with a white start). Number of flaws now grows with the square of the knob; share of strong pixels at knob 0.2 / 0.43 / 0.8 is close to the engine's, on and off. Still different: without compensation the engine marks about twice as many rows faintly and jogs lines that lose their sync pulse. 46 looks on one photo: 5.10 -> 5.05.

## Colour through the tape (2026-12-07)

The tape alone, knob by knob, on a photo: NTSCRT keeps the colour with a dirty or worn head (its colour gain control), ours cut it (head dirt 1: mean chroma 2.8 against 6.6), so head dirt no longer touches the colour and head wear and edge damage take little. A flat grey showed what the deck adds even to a new tape, which ours did not: a fine luma grain (standard deviation 1.0 of 255) and colour streaks (Cb 2.7, Cr 1.9, i.e. equal on I and Q; correlated over about 2% of the width and by half with the line above, at 320, 640 and 960 wide). Both are drawn now (`vcrGrain`, `VCR_*_GRAIN`); standard deviation and correlations match to a few percent. The other noise puts less on the colour (0.2 of the luma, was 0.5). 46 looks on one photo: 5.04 -> 5.03 (the mean difference of small pictures hardly sees grain).

## Noisy stages by their statistics (2026-12-07)

Flat grey (or one flat colour), one stage on, many seeds; compared are standard deviation, correlation 2 and 8 pixels along a row and one row down, and the share of strong pixels, not pixel positions.

**Signal stage: matches** at 320, 640 and 960 wide: composite, luma and chroma noise, chroma phase noise, both output low-passes with both filter types, tracking noise, and snow (eight to 128 seeds; one frame of snow at a low setting says nothing, it is about one speckle). A flat colour with nothing on comes out one level low in one channel in NTSCRT and exact in ours; ours stays.

**A pitfall of this method:** a hand written look that leaves keys out is not the same in both programs. NTSCRT takes ntsc-rs's defaults (vertical chroma blend on, Butterworth filter), ours the plug-in's (blend off, constant K): a first pass showed colour noise 1.4 times too strong and a weak output low-pass that were only that. Compare with a full look (every key of one of `presets/ntscrt`); the 46 looks are all full.

**Tape: several controls differ** (knob 0.6, tape only, 640 wide; standard deviation of luma / chroma, NTSCRT against ours):
- `tape_wear` 16.6 / 2.1 against 4.0 / 2.7: NTSCRT lays grain over the whole picture and a few dashed dropouts, ours only draws dots.
- `head_wear` 4.8 / 3.4 against 19.0 / 3.1: NTSCRT a modest grain, ours a black band.
- `tracking_offset` 10.7 / 16.5 against 3.1 / 2.7: NTSCRT covers the whole picture with colour and luma noise, ours only the edges.
- `tape_vaseline`, `tape_creases`, `tape_sticky`, `tape_scratches`, `tape_edge_damage` differ too, but their events move with the tape and `ntsc_png` has no way to choose the time of one still, so their numbers need sequences before a fit. Seen in stills: vaseline breaks a band into bars of noise in NTSCRT, ours only adds grain.
- `tape_mold` is close (13.3 against 14.0); a new tape matches.
Used by the 46 looks: scratches and creases 10, wear and edge damage 9, head wear 8 (up to 0.28), mold 7, tracking 3 (up to 0.11), sticky and vaseline 2.

## Tape wear (2026-12-07)

NTSCRT weakens the FM carrier with wear (the knob follows a curve to -18.5 dB) and the head noise comes through the demodulator. Measured on a flat grey and fitted instead of simulated (`VcrWearGrainFor`):
a band pass ripple along each row, none from row to row, 1.15% of the width long (a two pole resonator, radius 0.82 per sample at 640, matches the correlations at 320 to 1920 wide); standard deviation by the knob
0.9 / 2.4 / 4.9 / 8.4 / 12.3 / 16.4 / 23.2 / 29.3 at 0.1 to 0.6, 0.8, 1; x1.22 at LP and x1.38 at EP; the same at any generation. Ours is within 0.05 of it. Wear does not soften the picture (an edge is unchanged),
takes a little off the colour grain, and flakes the coating: dropouts as of about 0.34 x wear on the flaws knob (rows per frame at 0.2 / 0.4 / 0.6: 0.3 / 2.1 / 5.5 there, 1 / 3 / 5 ours).
The grain of copied tapes (generation 1 to 3) was about twice NTSCRT's and is now fitted too, and the colour grain rises at the slow speeds.

**Old looks:** before look version 3 Wear, Oxide flaws, Scratches and Edge damage ran on straight lines; NTSCRT moves such values onto its curves when it reads them (`GlitchSettings::upgraded`) and so does `PresetRead`
now. A look with a `glitch` block and no `digital` one also has its version read now (it counted as version 2 before). `dirty_vcr`'s wear of 0.57 is 0.22 today.
The looks that use wear came closer on three photos (`90s_vhs_bootleg` 25.2 -> 23.1, 23.3 -> 21.0, 25.0 -> 22.7), none further.

## Head wear and tracking offset (2026-12-07)

Both weaken the signal and give the ripple of tape wear (same correlations), with more colour noise (`vcrSignalLoss`, tables in vcr.odin; the variances add). Neither has bands or streaks: ours drew a black band for head wear
and noise at the edges for tracking, both gone. Head wear: added luma grain 1 / 2.2 / 4.4 / 8.1 / 13.7 (of 255) at 0.2 to 1, 0.72 to 1.3 of it from frame to frame, colour grain up to 1.75 times, x1.22 / x1.38 at LP / EP.
Tracking, the same to both sides: 1.2 / 3 / 9.5 / 23 / 41 at 0.2, 0.4, 0.6, 0.7, 0.8 and colour grain up to 8.7 times; the colour killer takes the colour from 0.8 to 1; LP behaves as 1.28 times the offset, EP as 0.9.
Against the CLI (mean of eight frames, luma and Cb) within a few percent to 0.7; head wear from 0.7 on has now and then a frame in NTSCRT that drowns (about one in fourteen), which ours does not draw.
The 46 look average does not move: the looks use head wear up to 0.28 and tracking up to 0.11, a change of grain of under one level.

## Creases and scratches (2026-12-07)

Ported rather than fitted: where the damage sits on the tape is NTSCRT's arithmetic (`vcr_tape.odin`: the hash `uni`, the folds a field's track crosses, the scratch lanes, four places across the head's width).
NTSCRT shows field `time * 59.94 + 118` for a still at `time`; our frame is two fields. A row is `(row + blanking) / (rows + blanking)` of the track, blanking = rows * 20 / 242.5. Checked with
`ntsc_png --start FRAME` (new) against `ntscrt-cli --time`: the bands of crease and scratch 0.5 are on the same rows, mostly exactly, at 240 and 480 rows and at SP and EP.
What a loss in dB looks like is fitted: the ripple of the wear measurements at that loss, black and white specks past 28 dB, less than the dB says past 34, colour gone from 28 to 48 dB; a fold shortens the track and
what follows jumps left. Standard deviation on a flat grey, NTSCRT against ours: creases 3.7 / 3.8 at 0.5 and 10.0 / 9.6 at 1, scratches 5.9 / 6.1 and 12.7 / 13.2 (24 stills each).
Still different: the engine changes hue and brightness in the rows after a deep fold (its colour phase is thrown), and scratches hit a few more rows faintly in ours (26 against 21 at 0.5).
The 46 looks on three photos: 20.07 / 15.04 / 18.13 -> 20.02 / 14.99 / 18.10.

## Edge damage, mold, vaseline and sticky shed (2026-12-07)

Ported into the same track loss: edge damage and mold from `tape_at`, vaseline as its film plus the grease the head carries (`deck.rs`: up a fifth of the difference each turn of the head, down 0.003; found again from the last
300 turns so a frame stands alone), sticky shed as the strain of `transport::sticky` turned into a sideways shift with the lag of the television. Against the CLI at the same moments (24 stills): mold is on the same rows,
standard deviation 4.2 / 9.3 / 17.1 there and 4.4 / 9.9 / 17.4 here at 0.2, 0.5, 1; vaseline 1.4 / 12.8 / 52.8 and 1.6 / 11.2 / 44.1; edge damage up to 0.5 shows nearly nothing in both.
Still different: the servo is not modelled (edge damage at 1 and sticky at 1 mistrack in NTSCRT). Cost: under 1 ms a frame of 720 x 480 with all of them on.
The 46 looks on three photos: 20.02 / 14.99 / 18.10 -> 19.97 / 14.95 / 18.01.

## A large photo at several sizes, head dirt (2026-12-07)

The 46 looks on `DSC_1529.JPG` at 320, 640, 1280 and 1920 wide. Three faults, none of them the tape blur:
- The low resolution picture must have an even number of rows (`DownscaleSpec::for_width`): at 1920 x 1280 we drew 171 scanlines against 170, which put the two patterns out of step down the picture.
- Without a Downscale a picture of 1280 rows or more got one sample a row of the two line beam, always its peak: 164 against 124 on a grey of 128. Lines under two rows now take four samples.
- Head dirt is a gap of up to 0.5 um between head and tape (`baseline_dirt_at`), and its loss adds to the wear's in dB before it becomes grain: wear 0.4 with dirt 0.4 has a standard deviation of 35 there, 8.5 and 3.2
  alone. Ported (1.1 x the dB, fitted): 34 here. Creases, scratches and the rest add to that same base.

Mean difference at 320 / 640 / 1280 / 1920: 15.0 / 13.8 / 13.4 / 19.6 before the first two, 14.5 / 12.2 / 10.8 / 10.8 after. The dirty VCR looks measure worse pixel by pixel with the grain on (two independent noises) though they look much closer.

## Dashes and blobs of a weak signal (2026-12-07)

A look file of version 2 has its tape knobs converted by both programs (wear 0.57 becomes 0.21): measure single controls with `"version": 4`.
- Short black and white dashes (about 1.6 % of the width) follow the loss in dB: 0.9 x wear's + the dirt gap's + 2.5 x build-up x shedding, plus the row's own loss (a film, a fold) as far as the signal is already weak.
  Counts of dashes on a flat grey at 640, NTSCRT / ours: wear 0.4 + dirt 0.4: 284 / 267; 0.4 + 0.6: 3178 / 2759; 0.6 + 0.4: 3035 / 2588; wear 1 + build-up 0.5: 148 / 192; + 1: 746 / 614. Dirt 1 alone is the outlier: 19 / 218.
- Damaged bands on a weak signal have broad blobs of black and white, one smooth pattern over the rows. Without wear or dirt creases and scratches measure as before.
- The dirty VCR look: 348 dashes there, 155 here. Not modelled: the ragged left edge and the black bar at the bottom (sync and tracking, the deck's state).

