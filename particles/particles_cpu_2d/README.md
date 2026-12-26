# particles_cpu_2d

## Build and run

Run from this folder (`cd particles/particles_cpu_2d`); the commands for checking the whole repository are in the root [README](../../README.md). The other piece of the collection is [particles_gpu_3d](../particles_gpu_3d/README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_raylib                      # demo on raylib
odin run demo_karl2d                      # the same demos on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet  # demo scripts, headless
```

<img src="demo_common/captures/karl2d/particles_dust_end.png" alt="Dust demo: 100 animated particles (Karl2D)." width="480">

Simple CPU particle/ VFX example    
    
Provides example of customizable behaviour for spawning/ update/ drawing.    
Provides Raylib drawing implementation example, that can be translated to other frameworks.

## Demos and tests
`odin run demo_raylib`, `odin run demo_karl2d` (Karl2D needs to be next to the other libraries): the same demos from `demo_common`, written once against the
demo kit (`odin_utilities/demo_kit`). Each demo has a script of simulated input with checks:
`odin test demo_common -strict-style -vet` plays it headless, `odin run demo_raylib -define:DEMO_TEST=true` plays it in the window.
