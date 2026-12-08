# openfx TODO

Tick an item when it is done and verified (tests pass, committed). Measurements and what was tried: `example_ntsc/CRT_REFERENCE.md` (newest at the bottom). Read the NTSCRT source
(`references/NTSCRT`) and render with `ntscrt-cli` before changing a stage.

## NTSC plug-in against NTSCRT
- [ ] (medium) `example_ntsc/tool/ntsc_png` fails on the Linux and macOS runners of GitHub (`test_a_strip_becomes_a_sequence_of_scaled_pictures`: `png.save_to_file` of the input is not nil; 2026-12-07 and 2026-12-08). It keeps the weekly run red.
- [x] (high) Head switch band and dropout shape on the tape.
- [x] (medium) Colour through the tape: NTSCRT keeps it, ours loses chroma with the grain.
- [x] (medium) Compare the noisy stages (signal, tape) by their statistics instead of pixel position: the random generators differ. The signal matches; the tape findings are the next three items.
- [x] (high) Tape wear: grain over the whole picture and dashed dropouts, ours only dots.
- [x] (medium) Head wear (ours a black band, NTSCRT a modest grain) and tracking offset (noise over the whole picture, ours only the edges).
- [x] (medium) Creases and scratches: NTSCRT's placement on the tape ported (`vcr_tape.odin`), same rows at the same moments.
- [x] (medium) Edge damage, mold, vaseline and sticky shed: ported the same way (`vcr_tape.odin`).
- [ ] (low) The servo: high edge damage cuts the control track and a held sticky patch slips the capstan, both give mistracking in NTSCRT (edge damage 1: 162 rows hit there, 35 here); a stateful model.
- [x] (medium) The 46 looks on a large photo at 320, 640, 1280, 1920 wide (2026-12-07): even scanline count, tall pictures too bright without a Downscale, dirt on the heads multiplies with wear.
- [x] (medium) Dirty VCR: dashes of a weak signal and broad blobs in damaged bands.
- [ ] (low) Dirty VCR, what is left: half as many dashes as NTSCRT in the whole look, ragged left edge and a black bar at the bottom at some moments (lost sync, mistracking), blacks less deep.
- [ ] (low) The aperture shader's glow after the beam (`saturate(blur - scanlined colour)^2 * halation`, needs a saved copy of the blurred picture). A design decision of the user first.
- [ ] (low) Tracking past 0.8: NTSCRT tears the picture apart (lines shifted far, black bars, no sync); ours only grain without colour. No look goes past 0.11.

## Later
- [ ] (later) Game mode: every stage as a cheap approximation (shader or buffer texture).
