# Sound Effects

## Build and run

Run from this folder (`cd sound_effects`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_raylib                      # demo on raylib
odin run demo_karl2d                      # the same demos on Karl2D (needs the Karl2D fork next to the libraries)
odin run demo_web/build_web
odin test demo_common -strict-style -vet  # demo scripts, headless
```

- Handle retrigger timing. No overlapping sounds at the same time making sound louder.    
- Randomize pitch to make same sound non-robotic    
- Pitch go up on repeated trigger    

###### Karl2D

###### Effects as data
`SoundSettings` (constant tuning) and `SoundState` (pitch, last trigger time) are separate. A `SoundBank` holds a settings slice and a states slice (yours, e.g. in game memory) and an effect is a `SoundId` index, so prefabs hold ids and not pointers. `SoundBankRebind` after a hot reload keeps the states. Glue: `PlayBank`. Tests: `odin test .`.

## Demos and tests
`odin run demo_raylib`, `odin run demo_karl2d` (Karl2D needs to be next to the other libraries): the same demos from `demo_common`, written once against the
demo kit (`odin_utilities/demo_kit`). Each demo has a script of simulated input with checks:
`odin test demo_common -strict-style -vet` plays it headless, `odin run demo_raylib -define:DEMO_TEST=true` plays it in the window.

###### Web
`odin run demo_web/build_web` builds the demo for the browser (`js_wasm32`). `-- --drive chrome|edge|firefox` drags the damage volume slider with the mouse (`browser_drive.DriverDrag`) and reads the volume the program reports to the page (`sfx_report.js`); `-- --check` loads the page and wants no console errors.
