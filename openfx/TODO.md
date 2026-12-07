# openfx TODO

Tick an item when it is done and verified (tests pass, committed). Measurements and what was tried: `example_ntsc/CRT_REFERENCE.md` (newest at the bottom). Read the NTSCRT source
(`references/NTSCRT`) and render with `ntscrt-cli` before changing a stage.

## NTSC plug-in against NTSCRT
- [x] (high) Head switch band and dropout shape on the tape.
- [x] (medium) Colour through the tape: NTSCRT keeps it, ours loses chroma with the grain.
- [x] (medium) Compare the noisy stages (signal, tape) by their statistics instead of pixel position: the random generators differ. The signal matches; the tape findings are the next three items.
- [x] (high) Tape wear: grain over the whole picture and dashed dropouts, ours only dots.
- [x] (medium) Head wear (ours a black band, NTSCRT a modest grain) and tracking offset (noise over the whole picture, ours only the edges).
- [x] (medium) Creases and scratches: NTSCRT's placement on the tape ported (`vcr_tape.odin`), same rows at the same moments.
- [x] (medium) Edge damage, mold, vaseline and sticky shed: ported the same way (`vcr_tape.odin`).
- [ ] (low) The servo: high edge damage cuts the control track and a held sticky patch slips the capstan, both give mistracking in NTSCRT (edge damage 1: 162 rows hit there, 35 here); a stateful model.
- [ ] (medium) Run the 46 look comparison on a large photo at several output sizes: the tape blur (`VCR_BANDWIDTH_SIGMA`) was fitted at 135 to 540 wide.
- [ ] (low) The aperture shader's glow after the beam (`saturate(blur - scanlined colour)^2 * halation`, needs a saved copy of the blurred picture). A design decision of the user first.
- [ ] (low) Tracking past 0.8: NTSCRT tears the picture apart (lines shifted far, black bars, no sync); ours only grain without colour. No look goes past 0.11.

## Later
- [ ] (later) Game mode: every stage as a cheap approximation (shader or buffer texture).
