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
