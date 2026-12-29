# render_lighting

## Build and run

```sh
odin test . -strict-style -vet   # from rendering/lighting
```

Framework agnostic lighting arithmetic for the GPU drawers. Sun shadows: `ShadowFitCascades` (one map or up to four PSSM cascades between two view distances, `ShadowSettings`), `ShadowFitSlice` (one slice of the view), `ShadowSplit`, `ShadowSliceSphere`, `ShadowProject` (a world point into a fit's light space) and `ShadowQuadrant` (where cascade c lies in the map). A `ShadowFit` has the light rows, the snapped centre, one texel in world units and the depth bias. The fit is the one of the official Box3D samples and of the Karl2D 3D layer: slice spheres, centres snapped to whole texels so still edges do not crawl, a caster margin toward the sun.


Image based light of a sky: `EnvironmentBake` (the Preetham sky of the official Box3D samples) or `EnvironmentBakeWith` (any radiance) writes one RGBA32F atlas of the caller, `ENVIRONMENT_WIDTH` x `ENVIRONMENT_HEIGHT` (256 x 161): the sky as octahedral maps prefiltered with GGX for seven roughness levels, nine SH coefficients of its irradiance and the split sum BRDF table, for shaders that read it with texel fetches; `EnvironmentUpdate` bakes again only when the sun or the turbidity moved (`Environment.version` tells an uploader). The pieces: `PreethamSkyScaled`, `SkyFade`, `OctaEncode` / `OctaDecode`, `EnvironmentLevelSample`, `ShProject` / `ShIrradiance`, `BrdfIntegrate`. About 70 ms optimized: bake once, not per frame.

The sun's highlight on the CPU: `SunSpecular(n, v, l, f0, roughness)` is `r_sun_specular` of rendering/shaders (GGX, height correlated Smith visibility, Schlick Fresnel, times n.l, for a sun of radiance 1); the software renderer draws its metal look with it.

Ambient occlusion: the constants of XeGTAO as the official Box3D samples use it (`GtaoSettings`, `GTAO_DEFAULT` with their values, `GtaoQuality` Medium 2x2, High 3x3, Ultra 9x3 slices and steps). `GtaoConstants(settings, fov_y_degrees, width, height)` gives the five rows the passes of `rendering/shaders` read (`GtaoUniforms`), `GtaoLevelSize` the size of a depth level (five, halved each), `GtaoDenoisePasses` how many denoise passes run. The visibility multiplies only the ambient (image based) light.

```odin
view: rlight.ShadowView = {eye = eye, look = look, right = right, up = up, tan_half_fov = math.tan(fov * 0.5), aspect = width / height}
fits, count := rlight.ShadowFitCascades(view, sun_direction, {cascades = 4, size = 2048, near = 10, far = 50})
```

Part of the [rendering](../README.md) collection.
