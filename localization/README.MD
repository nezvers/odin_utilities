# Localization

## Build and run

Run from this folder (`cd localization`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_raylib                      # demo on raylib
odin run demo_karl2d                      # the same demos on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet  # demo scripts, headless
```

<img src="demo_common/captures/karl2d/localization_localization_end.png" alt="Localization demo: the same game texts in another language (Karl2D)." width="480">

- Translation CSV with most used game texts
- Load CSV with translation data    

`odin run demo_raylib` / `odin run demo_karl2d`

Karl2D demo uses a dynamic font, so characters of every language in the CSV are added to the font atlas when they are drawn.

## Demos and tests
`odin run demo_raylib`, `odin run demo_karl2d` (Karl2D needs to be next to the other libraries): the same demos from `demo_common`, written once against the
demo kit (`odin_utilities/demo_kit`). Each demo has a script of simulated input with checks:
`odin test demo_common -strict-style -vet` plays it headless, `odin run demo_raylib -define:DEMO_TEST=true` plays it in the window.
