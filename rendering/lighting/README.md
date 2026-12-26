# render_lighting

## Build and run

```sh
odin test . -strict-style -vet   # from rendering/lighting
```

Framework agnostic lighting arithmetic for the GPU drawers. Sun shadows: `ShadowFitCascades` (one map or up to four PSSM cascades between two view distances, `ShadowSettings`), `ShadowFitSlice` (one slice of the view), `ShadowSplit`, `ShadowSliceSphere`, `ShadowProject` (a world point into a fit's light space) and `ShadowQuadrant` (where cascade c lies in the map). A `ShadowFit` has the light rows, the snapped centre, one texel in world units and the depth bias. The fit is the one of the official Box3D samples and of the Karl2D 3D layer: slice spheres, centres snapped to whole texels so still edges do not crawl, a caster margin toward the sun.

```odin
view: rlight.ShadowView = {eye = eye, look = look, right = right, up = up, tan_half_fov = math.tan(fov * 0.5), aspect = width / height}
fits, count := rlight.ShadowFitCascades(view, sun_direction, {cascades = 4, size = 2048, near = 10, far = 50})
```

Part of the [rendering](../README.md) collection.
