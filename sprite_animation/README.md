# Sprite

## Build and run

Run from this folder (`cd sprite_animation`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_raylib                      # demo on raylib
odin run demo_karl2d                      # the same demos on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet  # demo scripts, headless
```

<img src="demo_common/captures/karl2d/sprite_sprite_end.png" alt="Sprite demo: an animated sprite and a flipped copy with transform sliders (Karl2D)." width="480">

- Playing sequential rectangle sections from texture.
- frame rate, origin point, scale, rotation

### Karl2D
Karl2D need to be next to other libraries in this repository.

### Sprites as data (`sheet.odin`)
`Sheet` (frame positions + clips) is a row of a constant table, `Animator` (sheet, clip, frame, time) refers to it by number, `SheetSprite` adds the transform. No pointers, so a sprite can be copied, put in prefab data, overridden by field and saved. `AnimatorUpdate` loops, `AnimatorUpdateOnce` stops on the last frame (effects). Draw with `DrawSheetSprite(sheets, sprite, texture, tint)` from the glue packages. Tests: `odin test .`.

## Demos and tests
`odin run demo_raylib`, `odin run demo_karl2d` (Karl2D needs to be next to the other libraries): the same demos from `demo_common`, written once against the
demo kit (`odin_utilities/demo_kit`). Each demo has a script of simulated input with checks:
`odin test demo_common -strict-style -vet` plays it headless, `odin run demo_raylib -define:DEMO_TEST=true` plays it in the window.
