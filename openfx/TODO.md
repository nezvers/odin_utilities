# openfx TODO

Tick an item when it is done and verified (tests pass, committed). Measurements and what was tried: `example_ntsc/CRT_REFERENCE.md` (newest at the bottom). Read the NTSCRT source
(`references/NTSCRT`) and render with `ntscrt-cli` before changing a stage.

## NTSC plug-in against NTSCRT
- [ ] (high) Head switch band and dropout shape on the tape: the band at the bottom is larger in NTSCRT (`head_switch` 5.5 on the cat photo), its dirt dropouts are dashes where ours are bars.
- [ ] (medium) Colour through the tape: NTSCRT keeps it, ours loses chroma with the grain.
- [ ] (medium) Compare the noisy stages (signal, tape) by their statistics instead of pixel position: the random generators differ.
- [ ] (medium) Run the 46 look comparison on a large photo at several output sizes: the tape blur (`VCR_BANDWIDTH_SIGMA`) was fitted at 135 to 540 wide.
- [ ] (low) The aperture shader's glow after the beam (`saturate(blur - scanlined colour)^2 * halation`, needs a saved copy of the blurred picture). A design decision of the user first.

## Later
- [ ] (later) Game mode: every stage as a cheap approximation (shader or buffer texture).
