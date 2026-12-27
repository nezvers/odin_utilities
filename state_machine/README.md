# App State

## Build and run

Run from this folder (`cd state_machine`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_raylib                      # demo on raylib
odin run demo_karl2d                      # the same demos on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet  # demo scripts, headless
```

<img src="demo_common/captures/karl2d/app_state_game_states_title.png" alt="The title state: the title has fallen into place and the colors have changed" width="480">
<img src="demo_common/captures/karl2d/app_state_game_states_play.png" alt="The gameplay state: the player waits for the obstacle, SPACE jumps" width="480">

A state machine of procs: `AppState{enter, exit, update, draw, name}` and `AppStateChange(&current, &new_state)`, which exits the state being left and enters the new one. Any proc may be nil. Plain data, no allocations.
Tests: `odin test . -strict-style -vet`.

## Demos and tests
`odin run demo_raylib`, `odin run demo_karl2d` (Karl2D needs to be next to the other libraries): the same demos from `demo_common`, written once against the
demo kit (`odin_utilities/demo_kit`). Each demo has a script of simulated input with checks:
`odin test demo_common -strict-style -vet` plays it headless, `odin run demo_raylib -define:DEMO_TEST=true` plays it in the window.
