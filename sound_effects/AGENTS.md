# sound_effects

Effects as data: `SoundSettings` (constant tuning) and `SoundState` (pitch, last trigger time) in a `SoundBank`; see README for the API.

- Tests: `odin test sound_effects -strict-style -vet` and `odin test sound_effects/demo_common` (plays the demo script headless).
- The demo is written once in `demo_common/demo_sfx.odin` against demo_kit; `demo_raylib`, `demo_karl2d` and `demo_web` only start it.
- `demo_web/` is a web_build package (`game/host.odin`) with its build tool (`build_web`) and a browser click-through (`drive`): `odin run sound_effects/demo_web/build_web -- --drive chrome|edge|firefox [--no-build] [--update-golden]`, `-- --check` for the page start. `tool/test --browser` runs both.
- A kit Slider draws only a fill bar, and canvas pixels cannot be read back, so the program reports the damage volume to the page every frame (`game/sfx_report.js` sets `window.sfxDamageVolume`, `demo_common.DamageVolume()` is the source). The drag check reads that value.
- A kit Slider follows the mouse position while the button is down, so the END point of a drag decides the value (past the bar: maximum, left of it: minimum). The drive relies on the label being short: the bar starts a few dozen pixels from the left, so a press at x=250 is inside it. `demo_web/golden/dragged.png` is the page after the drags (Chrome, Edge and Firefox match it within 1% of the pixels, `GOLDEN_DIFFERENT_SHARE`); after an intended look change `tool/test -- --update-goldens` writes it, look at it, commit it. 1% of the pixels is more than a slider fill moving by a tenth, so the value check above is what catches a wrong drag and the picture what catches a changed look. A change of the demo layout needs the coordinates in `demo_web/drive/drive.odin` checked.
