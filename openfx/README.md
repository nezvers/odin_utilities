# openfx

The [OpenFX](https://openfx.readthedocs.io) plug-in API (image effects for video hosts such as Natron, Nuke, DaVinci Resolve) in Odin. A translation of the C headers: the structs have the layout of the C ones and the callbacks use the C calling convention, so a plug-in made with it is a normal OFX binary.

```odin
import ofx "../openfx"

@(export) OfxGetNumberOfPlugins :: proc "c" () -> c.int { return 1 }
@(export) OfxGetPlugin :: proc "c" (nth: c.int) -> ^ofx.OfxPlugin { return &plugin }

props := ofx.OfxFetchSuite(host, ofx.OfxPropertySuiteV1, ofx.OFX_PROPERTY_SUITE, 1)
ofx.OfxPropSetString(props, effect, ofx.OFX_PROP_LABEL, "My effect")
```

- Names follow the C headers: `OfxHost`, `OfxPlugin`, `OfxImageEffectSuiteV1`; constants are upper case: `kOfxActionDescribe` is `OFX_ACTION_DESCRIBE`.
- Helpers for the plug-in side: `OfxFetchSuite`, `OfxPropGet...`, `OfxPropSet...`, `OfxParamGet...`, `OfxFailed`, `OfxStatusName`.
- Host side: `OfxLibraryLoad`, `OfxLibraryPlugin`, `OfxPluginAction`; `OfxMockHost` is a small host for testing a plug-in. `example_invert/` is a plug-in that builds as a DLL.
- Build a plug-in as a DLL (`-build-mode:dll`) and rename it to `.ofx` inside a `Name.ofx.bundle/Contents/Win64/` folder.

Window demo (raylib or Karl2D): `odin run demo_raylib` or `odin run demo_karl2d` inside this folder; a slider drives the `amount` parameter of the example plug-in and shows the gradient before and after. Console demo: `odin build demo_host -out:demo.exe` inside this folder, then `demo.exe`: a host and a plug-in in Odin. The host builds `example_invert` into `Invert.ofx.bundle` here, finds it by scanning, loads it, lists its parameters and renders a gradient through it. Both binaries stay in this folder.

Tests: `odin test openfx -strict-style -vet`.

## License

The translated headers are derived from OpenFX, Copyright (c) OpenFX and contributors to the OpenFX project, under the BSD 3-Clause License: see [LICENSE-OPENFX.md](LICENSE-OPENFX.md). Keep it with the files when you copy them.
