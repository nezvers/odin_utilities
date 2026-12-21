# Box3D Odin

## Build and run

Run from this folder (`cd box3d_physics`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin test samples/stacking -strict-style -vet        # one sample package (every samples/<name> has a smoke test)
odin run demo_raylib                                 # the samples browser on raylib
odin run demo_karl2d                                 # the same on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet             # demo script, headless
```

The samples of Box3D (Erin Catto, MIT, <https://github.com/erincatto/box3d>) ported to Odin on `vendor:box3d`, in a framework agnostic sample browser. No library to build: Odin ships Box3D (Windows x64, Linux x64, macOS; `vendor/box3d/src/build.sh` builds it for other targets, e.g. Linux ARM64). The browser has the samples that the Box3D of Odin's vendor folder (29 July 2026) can run: what the newer repository has and the vendor version lacks is in [NEEDS_NEWER_BOX3D.md](NEEDS_NEWER_BOX3D.md).

## Library
- Package `box3d_odin` (this folder): `camera.odin` (orbit camera), `draw.odin` (software projected, flat lit, painter sorted draw list: the same picture on every backend), `debug_draw.odin` (Box3D debug draw into that list), `sample.odin` (`Sample` descriptor, registry, `SampleHost`: browser, controls, mouse grab, shooting, camera, pause and step), `ui.odin`, `input.odin`, `random.odin`, `smoke.odin` (the smoke test every sample package calls), `compat.odin` and `ext_*.odin` (small wrappers where vendor:box3d differs: world transforms, `#by_ptr` procs that need a pointer, the manifold layout).
- `kit/`: draws the draw list through `demo_kit` (`b3kit.Draw`). `shared/`: ports of `box3d/shared/*.c` (human, wagon, benchmarks, determinism, ghost collisions ...) and of the movers and mesh loader of `box3d/samples`. `data/`: meshes, hull and trees of the samples.
- `samples/<name>/`: one package per `sample_<name>.cpp`, registers with `@(init)`; `demo_common` imports them all.

## Controls
RMB orbit, MMB (or Shift+RMB) pan, wheel zoom, LMB grab a body, Shift+LMB shoot, `[` `]` previous or next sample, R restart, P pause, `.` single step, F or Home reset the view, Tab hides the panels.

## Known limits
- The renderer is software projected: a scene of ten thousand bodies is slow in the debug build, big benchmarks use their debug sizes (`-define:BOX3D_BENCHMARK_FULL=true` for the full ones).
- Single precision only: the far world samples use offset 0. No web build yet (vendor:box3d ships a wasm object, not tried).
- Where vendor:box3d lacks a setting a sample used (restitution iterations, per body safety factor, spring torque limit, ghost triangle features ...) the control stays and has no effect, marked `// not ported:` or `// vendor:`.
- Not ported (each marked `// not ported:` in the sample): selection highlight, plot widgets, profile and solver panels, ImGuizmo (sliders replace it), the replay file dialog and outline, the SAT half of the SAT benchmark (internal API), the meshoptimizer remesh of one Issues sample (exact vertex weld only).
- `UiCombo` cycles on a click, sliders show no format strings, logarithmic sliders are linear.
