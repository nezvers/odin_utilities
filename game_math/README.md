# game_math

## Build and run

Run from this folder (`cd game_math`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_raylib                      # demo on raylib
odin run demo_karl2d                      # the same demos on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet  # demo scripts, headless
```

<img src="demo_common/captures/karl2d/fractal_panel.png" alt="Fractal demo: a Mandelbrot view with its control panel (Karl2D)." width="480">

Math that games keep needing, one package (`import "odin_utilities/game_math"`):

| File | What |
|---|---|
| `cool_math.odin`, `vec2.odin` | lerps, exponential decay, remapping, 2D vector operations |
| `platformer.odin` | jump impulse, gravity, height and time from each other |
| `spring.odin` | springs for secondary motion |
| `fabrik.odin` | inverse kinematics of a chain (FABRIK) |
| `viewport_rect.odin` | a game of a fixed size fitted into a window |
| `fractal.odin` | escape time fractals (Mandelbrot, Julia, Multibrot, Burning Ship, Tricorn, Celtic) into a pixel buffer |

## Springs

Functions for procedural animations to give secondary motion (boyancy, jiggle, springiness)    
Included also multiple 3rd party solutions (linked to sources), but I need help to make them work as demo showcase.

## Inverse kinematics (Forward And Backward Reaching)

```odin
Fabrik::proc(point_list:[][2]f32, length_buffer:[]f32, target_pos:[2]f32, max_itterations:int, error_treshold:f32)
```

Usable internal algorithms
```odin
total_length:f32 = game_math.FabrikLengths(point_list[:], length_buffer[:])
game_math.FabrikPullBack(point_list[:], length_buffer[:], mouse_position)
```

Influenced by - https://zalo.github.io/blog/constraints/

## Demos and tests
`odin run demo_raylib`, `odin run demo_karl2d` (Karl2D needs to be next to the other libraries): the same demos from `demo_common`, written once against the
demo kit (`odin_utilities/demo_kit`). Each demo has a script of simulated input with checks:
`odin test demo_common -strict-style -vet` plays it headless, `odin run demo_raylib -define:DEMO_TEST=true` plays it in the window.

## Fractals

Escape time fractals on the CPU in f64 (sharp down to a scale of about 1e-13; a float shader stops near 1e-5), written after the controls of the FractalX explorer (MIT, Unity). The caller gives the RGBA buffer; rows can be rendered apart on threads.

```odin
f:game_math.Fractal = game_math.FractalDefaults()           // the plain Mandelbrot set
f.julia, f.seed = true, {-0.79, 0.15}                       // a Julia set
game_math.FractalRender(f, pixels[:], width, height, time)   // 4 bytes a pixel
game_math.FractalZoomAt(&f, mouse_x, mouse_y, width, height, 0.8)   // the point under the mouse stays
```

| Field | What |
|---|---|
| `kind` | `MANDELBROT`, `BURNING_SHIP`, `TRICORN`, `CELTIC` (extra), `NEWTON` (extra: Newton's method on z^p - 1, coloured by the root it settles on) |
| `julia`, `seed` | a Julia set of the seed (FractalX: JuliaMode, SeedX, SeedY) |
| `start` | where a Mandelbrot orbit starts: 0 is the set, elsewhere a sibling of it (extra) |
| `power` | 2 to 16, the exponent of z (FractalX: 2 to 6 as toggles) |
| `relax` | Newton only: the step length, 1 is Newton's method, other values bend the basins; with `julia` the seed is added each step (the Nova fractal) |
| `centre`, `scale`, `angle` | the view: the middle, the width in the complex plane, the turn |
| `iterations`, `escape_radius` | the orbit limit and the circle it must leave |
| `leafs`, `leaf_angle` | FractalX's "leafs": stop when dot(z, turned z of the step before) passes the radius squared |
| `symmetry`, `symmetry_mix` | `X4`, `X8` folds of the view and how far they are applied (FractalX: Symmetry x4, x8) |
| `smoothing` | `LINEAR`, `DOUBLE_EXPONENTIAL` (FractalX's edge darkening), `CONTINUOUS` (the normalised iteration count, no bands; extra) |
| `palette`, `colour_repeat`, `colour_speed`, `colour_shift` | a cosine palette (extra: four presets, `FRACTAL_PALETTE_*`) and how it runs over the escape times; FractalX: ColorRepeat, ColorSpeed, Color |
| `shade_strength`, `shade_phase` | FractalX's shade by the angle of the orbit's end point |
| `interior` | the colour of points that never leave (extra) |
| `outline` | a dark line along the set from the distance estimate, 0 off, else the width in pixels (extra) |

Helpers: `FractalPoint` (one orbit: steps, continuous count, end point, distance), `FractalView` (pixel to complex plane, with symmetry and turn), `FractalColour`, `FractalRenderThreads` (the same picture on several threads, rows dealt out in turn; not for the web), `FractalPan`, `FractalSeedOrbit` (a seed that circles, for an animated Julia set), `FractalIterationsFor` (more iterations as the scale shrinks). The demo "fractal" explores it: a panel of the `immediate_ui` library switches every property (family, Julia seed, power, leafs, view, symmetry, palette, smoothing, outline, interior colour), drag pans and the wheel zooms at the cursor where the pointer is not over the panel.

Limits: the distance estimate (and so the outline) is for the plain Mandelbrot family without leafs; the view has no perturbation theory, so zooms past 1e-13 turn to blocks; a render of 320 x 180 takes about 18 ms single threaded and 4.8, 3.3, 2.6 ms on 4, 6, 8 threads (the demo renders 640 x 360 on 6).
