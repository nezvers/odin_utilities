# openfx

## Build and run

Run from this folder (`cd openfx`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_raylib                      # demo on raylib
odin run demo_karl2d                      # the same demos on Karl2D (needs the Karl2D fork next to the libraries)
odin build demo_host -out:demo.exe
odin run example_ntsc/tool/bench
odin run example_ntsc/tool/bench_mosh
odin run example_ntsc/tool/compare
odin run example_ntsc/tool/ntsc_png
odin run tool/natron
odin test demo_common -strict-style -vet  # demo scripts, headless
```

<img src="demo_common/captures/karl2d/ntsc_editor_royale.png" alt="OpenFX demo: the NTSC plug-in with its controls applied to a test card (Karl2D)." width="480">

The [OpenFX](https://openfx.readthedocs.io) plug-in API (image effects for video hosts such as Natron, Nuke, DaVinci Resolve) in Odin. A translation of the C headers: the structs have the layout of the C ones and the callbacks use the C calling convention, so a plug-in made with it is a normal OFX binary.

```odin
import ofx "../openfx"

@(export) OfxGetNumberOfPlugins :: proc "c" () -> c.int { return 1 }
@(export) OfxGetPlugin :: proc "c" (nth: c.int) -> ^ofx.OfxPlugin { return &plugin }

props := ofx.OfxFetchSuite(host, ofx.OfxPropertySuiteV1, ofx.OFX_PROPERTY_SUITE, 1)
ofx.OfxPropSetString(props, effect, ofx.OFX_PROP_LABEL, "My effect")
```

## What is in it

- **The API:** every suite of the headers (property, memory, multi thread, message, progress, timeline, dialog, image effect, parameter, parametric parameter, interact, draw, OpenGL, OpenCL), all names and the key codes. Names follow the C headers: `OfxHost`, `OfxPlugin`, `OfxImageEffectSuiteV1`; constants are upper case: `kOfxActionDescribe` is `OFX_ACTION_DESCRIBE`.
- **For a plug-in:** `OfxFetchSuite`, `OfxPropGet...`, `OfxPropSet...`, `OfxParamGet...`, `OfxFailed`, `OfxStatusName`; for pictures `OfxImageFetch`, `OfxImageRelease` and `OfxImageGet`/`OfxImageSet`, which read and write a channel as a number whatever the depth (8 bit, 16 bit, float) and components (RGBA, RGB, alpha); `OfxFieldToRender` and `OfxFieldHasRow` for field rendering.
- **For a host:** `OfxLibraryLoad`, `OfxLibraryPlugin`, `OfxPluginAction`, `OfxFindBundles` (scan folders such as `OFX_PLUGIN_PATH`), `OfxBuildPluginBundle` (runs the Odin compiler for a plug-in package), `OfxRenderSequence` (begin, a render per frame, end, also after a failure).
- **A host to test with:** `OfxMockHost`, with fixed storage and no allocation: the property, image effect, parameter (keyframes, derivative, integral, copy, strings), parametric (curves), interact, draw, message, progress, memory, multi thread, timeline and dialog suites. `mock_*.odin` says what each one does and what it leaves out.
- **Two example plug-ins** that build as DLLs: `example_invert/` (amount, tint, mode; region of definition, regions of interest, frames needed, time domain, an overlay with a draggable handle and a timeline strip, messages, progress with cancel) and `example_brightness/` (gain, lift, smooth over a time window with the integral of the host, a tone curve, string parameters, a render split over the threads of the host, a help dialog). Both keep their state per instance (up to four) and honour depth, components, fields and sequence renders.

## Demos

Window demo (raylib or Karl2D): `odin run demo_raylib` or `odin run demo_karl2d` inside this folder. It builds the two example plug-ins, loads them with a mock host each and shows a source picture and the output of the plug-in. Parameters become sliders and button rows; the controls on the right ask the host to do the rest: animate the doubles, move the time, limit the render region, cancel, offer 1 to 8 threads, change the clip depth, components and field, render a whole sequence, recreate the instance. A tone curve editor and a second instance of Brightness show that parameters and state stay apart. The stored pictures in `demo_common/captures/` are a tour of all of it (one picture per feature, `effects_*.png`), and the demo script checks the same things headless.

The same window program has a second demo, **ntsc editor**, in the shape of the ntsc-rs program: the picture with the effect on the left (a test card, or a PNG, JPG or BMP you open; "Show original", zoom, Play for the noise of each frame, "Save picture" as PNG), on the right the plug-ins and the controls of the one you edit. It is a small plug-in host: plug-ins are loaded and unloaded while it runs (the four examples, built on the first load, the `*.ofx.bundle` of the OFX plug-in folders, or any binary with "Add..."), up to four at once as a chain (switch, Up, Down, Unload, the time of each) that can be saved and opened as a JSON file. Presets are JSON files (the 7 CRT looks and the 46 looks of NTSCRT are listed for the NTSC plug-in, files in the formats of ntsc-rs and NTSCRT open too; "Open preset" / "Save preset" for any plug-in). Rendering runs on a worker thread, and the host runs the bands of a plug-in on real threads (`OfxMockThreadsParallel`). Its script clicks the buttons of the panel, and its stored pictures are `ntsc_editor_royale.png`.

Console demo: `odin build demo_host -out:demo.exe` inside this folder, then `demo.exe`: a host and a plug-in in Odin. The host builds `example_invert` into `Invert.ofx.bundle` here, finds it by scanning, loads it, lists its parameters and renders a gradient through it. Both binaries stay in this folder.

## Limits

- The parameter suite and the message suite take C varargs. A plug-in can call them. The mock host answers them with fixed-argument procs cast to the vararg type (Windows x64, System V) or, on macOS arm64 where variadic arguments go on the stack, with a few lines of assembly that the Odin compiler builds itself (`mock_va_darwin_arm64.s`). The assembly is written to the standard but passes the tests in the macOS arm64 GitHub workflow of this repository (`.github/workflows/openfx_other_platforms.yml`), not on the development machine; Linux x64 and arm64 pass the tests in the same workflow; other platforms have no parameter and message suite in the mock. A production host would use the same ideas.
- The mock runs `multiThread` one index after the other on the calling thread; it is a test host, not a renderer.
- Half float, YUVA and other components, pixel aspect, field order and extraction on the clips, animated curve points, and the OpenGL and OpenCL render suites are not covered by the mock.

Tests: `odin test . -strict-style -vet`, the demo script: `odin test demo_common`, the pictures: `odin run ../demo_kit/tool/captures -- [--karl2d] openfx` (window tests, on the display of `demo_kit/test_settings.txt`).

## License

The translated headers are derived from OpenFX, Copyright (c) OpenFX and contributors to the OpenFX project, under the BSD 3-Clause License: see [LICENSE-OPENFX.md](LICENSE-OPENFX.md). Keep it with the files when you copy them.

`example_scanlines/` is the smallest threaded effect (about 170 lines): darkness, period and softness, no instance data and no allocation, the rows split in bands for `OfxBandRun`. Read it first to see what a plug-in needs to run on the threads of the host; `example_ntsc/` is the large one.
