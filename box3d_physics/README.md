# Box3D Odin

## Build and run

Run from this folder (`cd box3d_physics`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin run box3d/tool/build_lib                        # once: builds the Box3D static library into box3d/lib (needs clang and llvm-ar or ar, source in ../references/box3d)
odin test box3d -strict-style -vet                   # bindings: struct layout against the C headers, a falling sphere
odin test samples/stacking -strict-style -vet        # one sample package (every samples/<name> has a smoke test)
odin run demo_raylib                                 # the samples browser on raylib
odin run demo_karl2d                                 # the same on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet             # demo script, headless
```

Odin bindings for Box3D (Erin Catto, MIT, <https://github.com/erincatto/box3d>) and all samples of its repository ported to Odin, in a framework agnostic sample browser. Clone Box3D into `references/box3d` (git ignored) before building the library.

## Library
- `box3d/` (package `box3d`): the bindings of `include/box3d/*.h` (`b3CreateWorld` is `b3.CreateWorld`, `b3_dynamicBody` is `.dynamicBody`, `Vec3 :: [3]f32`). `abi_test.odin` compares size, alignment and every field offset with the C compiler. `lib/` holds the static library (`*.lib` and `*.a` are git ignored; `tool/build_lib` makes them). Windows x64, Linux and macOS names are declared, only the one you build exists; there is no web build. Tested on Windows x64 and Linux x86_64 (`cc` and `ar`); ARM64 Linux and macOS are only compile checked.
- Package `box3d_odin` (this folder): `camera.odin` (orbit camera), `draw.odin` (software projected, flat lit, painter sorted draw list: the same picture on every backend), `debug_draw.odin` (Box3D debug draw into that list), `sample.odin` (`Sample` descriptor, registry, `SampleHost`: browser, controls, mouse grab, shooting, camera, pause and step), `ui.odin`, `input.odin`, `random.odin`, `smoke.odin` (the smoke test every sample package calls).
- `kit/`: draws the draw list through `demo_kit` (`b3kit.Draw`). `shared/`: ports of `box3d/shared/*.c` (human, wagon, benchmarks, determinism, ghost collisions ...) and of the movers and mesh loader of `box3d/samples`. `data/`: meshes, hull and trees of the samples.
- `samples/<name>/`: one package per `sample_<name>.cpp`, registers with `@(init)`; `demo_common` imports them all.

## Controls
RMB orbit, MMB (or Shift+RMB) pan, wheel zoom, LMB grab a body, Shift+LMB shoot, `[` `]` previous or next sample, R restart, P pause, `.` single step, F or Home reset the view, Tab hides the panels.

## Known limits
- The renderer is software projected: a scene of ten thousand bodies is slow in the debug build, big benchmarks use their debug sizes (`-define:BOX3D_BENCHMARK_FULL=true` for the full ones).
- Single precision only (`Pos` is `Vec3`): the far world samples use offset 0.
- Not ported (each marked `// not ported:` in the sample): selection highlight, plot widgets, profile and solver panels, ImGuizmo (sliders replace it), the replay file dialog and outline, the SAT half of the SAT benchmark (internal API), the meshoptimizer remesh of one Issues sample (exact vertex weld only).
- `UiCombo` cycles on a click, sliders show no format strings, logarithmic sliders are linear.
