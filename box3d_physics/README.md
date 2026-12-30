# Box3D Odin

## Build and run

Run from this folder (`cd box3d_physics`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin run box3d/tool/build_lib                        # once, from odin_utilities: clones the Box3D sources into box3d/source (git needed), builds the static library into box3d/lib (clang and llvm-ar on Windows, cc and ar elsewhere)
odin run demo_raylib                                 # the samples browser on raylib
odin run demo_karl2d                                 # the same on Karl2D (needs the Karl2D fork next to the libraries)
odin test box3d -strict-style -vet                   # bindings: struct layout against the C headers, a falling sphere
odin test samples/stacking -strict-style -vet        # one sample package (every samples/<name> has a smoke test)
odin test demo_common -strict-style -vet             # demo script, headless
```

<img src="demo_common/captures/karl2d/box3d_physics_stacking_arch.png" alt="Box3D samples browser: the Arch sample, stone blocks standing on each other (Karl2D)." width="480">

<img src="demo_common/captures/karl2d/box3d_physics_ragdoll_box.png" alt="Box3D samples browser: a ragdoll standing on the ground with shadows and shading (Karl2D)." width="480">

Odin bindings for Box3D (Erin Catto, MIT, <https://github.com/erincatto/box3d>) and all samples of its repository ported to Odin, in a framework agnostic sample browser. The library is not in the repository: until `tool/build_lib` has run, compiling stops with the exact command (like Odin's vendor packages). It fetches the sources itself; `BOX3D_SOURCE=<checkout>` uses sources you already have. The bindings are our own, not `vendor:box3d`: Odin's vendor copy is the Box3D of 29 July 2026 and lacks the mover, pogo and tire joints, motion lock joint, buoyancy, mesh collide functions, `Hull2D` and more that the samples of December 2026 use (and its binding has layout bugs); these bindings follow commit 804557e of 15 December 2026.

## Library
- `box3d/` (package `box3d`): the bindings of `include/box3d/*.h` (`b3CreateWorld` is `b3.CreateWorld`, `b3_dynamicBody` is `.dynamicBody`, `Vec3 :: [3]f32`). `abi_test.odin` compares size, alignment and every field offset with the C compiler. `lib/` holds the static library (`*.lib` and `*.a` are git ignored; `tool/build_lib` makes them). Windows x64, Linux and macOS names are declared, only the one you build exists. The web build (`lib/box3d_js_wasm32.o`, made by the same tool when `wasm-ld` and Odin's `vendor/libc-shim` are there) links Odin's libc shim for the C library calls. Tested on Windows x64, Linux x86_64 (`cc` and `ar`) and in a browser page (`odin run demo_kit/tool/web -- box3d_physics --scripts -o:size` plays every sample in wasm); Linux ARM64 under QEMU passed the bindings, `shared` and the `stacking`, `benchmark`, `character`, `continuous` and `issues` packages (the smoke tests of the big ones run 20 frames without key presses), macOS is only compile checked.
- Package `box3d_odin` (this folder): `camera.odin` (orbit camera), `draw.odin` (the draw list: lines, points, labels, and the solid shapes when no GPU drawer runs, software projected and painter sorted), `scene_gpu.odin` (the solid shapes as GPU instances for a drawer with a depth buffer and the official samples' shading, `rendering/shaders/shapes.glsl`), `debug_draw.odin` (Box3D debug draw into both), `sample.odin` (`Sample` descriptor, registry, `SampleHost`: browser, controls, mouse grab, shooting, camera, pause and step), `ui.odin`, `input.odin`, `random.odin`, `smoke.odin` (the smoke test every sample package calls).
- `glue_raylib/`, `glue_karl2d/`: draw the GPU scene (raylib, the 3D layer of the Karl2D fork with `depth_test = true`; D3D11, GL and WebGL). `kit/`: draws the draw list through `demo_kit` (`b3kit.Draw`). `shared/`: ports of `box3d/shared/*.c` (human, wagon, benchmarks, determinism, ghost collisions ...) and of the movers and mesh loader of `box3d/samples`. `data/`: meshes, hull and trees of the samples.
- `samples/<name>/`: one package per `sample_<name>.cpp`, registers with `@(init)`; `demo_common` imports them all.

## Controls
RMB orbit, MMB (or Shift+RMB) pan, wheel zoom, LMB grab a body, Shift+LMB shoot, `[` `]` previous or next sample, R restart, P pause, `.` single step, F or Home reset the view, Tab hides the panels. With a GPU drawer the "Render settings" checkbox of the controls opens the official Render settings: shadow mode (none, simple, cascaded), image based light on or off, ambient occlusion (GTAO) on or off and its quality, exposure, sun strength, saturation, sun direction and sky turbidity.

## Known limits
- Without a GPU drawer (headless tests) the renderer is software projected: a scene of ten thousand bodies is slow in the debug build, big benchmarks use their debug sizes (`-define:BOX3D_BENCHMARK_FULL=true` for the full ones).
- On the web: replay recordings cannot be opened at run time (embed one with `-define:BOX3D_REPLAY_FILE=<path>` at build time), one thread.
- The Issues "Ghost Collisions" sample uses the sibling library `meshoptimizer` (its Remesh); build that library too (`odin run meshoptimizer/tool/build_lib`).
- Single precision only (`Pos` is `Vec3`): the far world samples use offset 0.
- Not ported (each marked `// not ported:` in the sample): the ground grid material, ImGuizmo (sliders replace it), the replay file dialog and outline, the SAT half of the SAT benchmark (internal API).
- `UiCombo` is a dropdown that opens inline (the widgets below move down), `UiPlot` draws a ring buffer as short bars, sliders show no format strings, logarithmic sliders are linear.
