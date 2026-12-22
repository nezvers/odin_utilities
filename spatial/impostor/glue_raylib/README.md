# impostor_raylib

## Build and run

```sh
odin check . -no-entry-point -strict-style -vet   # from spatial/impostor/glue_raylib
```

Draws the cards of [impostor](../README.md) with raylib: `CardsInit(&cards, params, color_atlas)` uploads the baked color atlas and one quad per view (its uv is that view's cell), `CardsDraw(cards, quads, starts, scratch)` makes one instanced draw per view from the output of `impostor.CardsBucket` (inside `BeginMode3D`), `CardsUnload`. 25 views are 25 draws for any number of trees.

Two modes: `CardsInit(&cards, params, color_atlas)` draws one view per card (the nearest), unlit, cut out at 0.5, one instanced draw per view. With the surface atlas too (`CardsInit(&cards, params, color_atlas, surface_atlas)`) the shader blends the three views of each card in linear light, takes the coverage of one view per pixel by interleaved gradient noise (the edges are speckled where the outlines differ, as in null3D), and lights the blended normal with one sun (`CardsDraw(..., eye, light, ambient)`), in ONE instanced draw. Known limits: no fade or dither at the hand over, one sun, no shadows, no sorting (cut out cards need none).
