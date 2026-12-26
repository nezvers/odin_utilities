# MicroUI

## Build and run

Run from this folder (`cd microui_glue`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_raylib                      # demo on raylib
odin run demo_karl2d                      # the same demos on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet  # demo scripts, headless
```

<img src="demo_common/captures/karl2d/microui_microui_end.png" alt="MicroUI demo: a demo window, a log window and a style window (Karl2D)." width="480">

Glue code for `vendor:microui` (immediate mode UI) with raylib and karl2d. The library doesn't allocate: everything lives in a `MuiState` struct that you place in a global or your own struct.    

`odin run demo_raylib` / `odin run demo_karl2d`    
Demo shows the default microui windows: widgets, log panel with text input, style editor and background color sliders.    

```odin
import mu "vendor:microui"
import mui_rl "microui_glue/glue_raylib"     // or mui_k2 "microui_glue/glue_karl2d"

mui_state: mui_rl.MuiState
ctx: ^mu.Context

ctx = mui_rl.Init(&mui_state)       // after the window is created
// every frame
mui_rl.Update(&mui_state)           // feed input
mu.begin(ctx)
// ... mu.window(...), buttons, sliders ...
mu.end(ctx)
// while drawing
mui_rl.Render(&mui_state)
// on exit
mui_rl.Cleanup(&mui_state)
```

## Parts
- `microui.odin` (package `microui_utils`) - framework agnostic helpers: `MuiLog` text log (`LogWrite`, `LogRead`, `LogIsUpdated`, `LogReset`), `U8Slider` for colors, `AtlasToRGBA`.
- `glue_raylib/microui_raylib.odin` - `Init`, `Update` (text, mouse, wheel, shift/ctrl/alt, enter, backspace), `Render` (rects, atlas text and icons, scissor clipping), `Cleanup`.
- `glue_karl2d/microui_karl2d.odin` - same API for Karl2D. It expects the Karl2D repository next to other libraries, like this library. Holding backspace repeats.

## Demos and tests
`odin run demo_raylib`, `odin run demo_karl2d` (Karl2D needs to be next to the other libraries): the same demos from `demo_common`, written once against the
demo kit (`odin_utilities/demo_kit`). Each demo has a script of simulated input with checks:
`odin test demo_common -strict-style -vet` plays it headless, `odin run demo_raylib -define:DEMO_TEST=true` plays it in the window.
