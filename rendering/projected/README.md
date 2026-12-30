# render_projected

## Build and run

```sh
odin test . -strict-style -vet   # from rendering/projected
```

A draw list of screen space shapes: `Begin` takes a `View` (eye, directions, lens; `ViewFromCamera` makes one from the orbit camera of `rendering/camera`), then `TriangleSolid`, `QuadSolid` (flat lit, back faces dropped, big faces cut near the eye, clipped against the near plane), `Line`, `Point`, `Text3D`, `Arrow`, `Cross`, `Aabb` and `Grid` fill storage the caller gave to `ListInit`; `Sort` orders the triangles far to near. `projected/kit` draws the list through `demo_kit` (`Draw(ctx, &list)`), so a demo written once shows on raylib, Karl2D and headless.

Known limits: painter's algorithm only (a long triangle that pierces another is drawn wrong), flat shading with one sun, no transparency sorting.

Labels on the GPU (`world_text.odin`): `ListText(&list, true)` leaves the labels to a GPU drawer (the kit skips them); `TextAtlasBake(&atlas, font_bytes, TEXT_PIXEL_HEIGHT, pixels)` rasterizes printable ASCII from the outlines of a TrueType font (glyf outlines; read by `font.odin`, no other library) into an RGBA8 atlas of coverage and distance, `TextGlyphs(&list, &atlas, out)` lays the labels out into glyph quads at their world anchors for rendering/shaders `world_text.glsl` (the glues' `WorldText`).

Part of the [rendering](../README.md) collection.
