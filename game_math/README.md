# game_math

## Build and run

Run from this folder (`cd game_math`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_raylib                      # demo on raylib
odin run demo_karl2d                      # the same demos on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet  # demo scripts, headless
```

Math that games keep needing, one package (`import "odin_utilities/game_math"`):

| File | What |
|---|---|
| `cool_math.odin`, `vec2.odin` | lerps, exponential decay, remapping, 2D vector operations |
| `platformer.odin` | jump impulse, gravity, height and time from each other |
| `spring.odin` | springs for secondary motion |
| `fabrik.odin` | inverse kinematics of a chain (FABRIK) |
| `viewport_rect.odin` | a game of a fixed size fitted into a window |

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
