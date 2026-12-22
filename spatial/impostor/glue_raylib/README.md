# impostor_raylib

## Build and run

```sh
odin check . -no-entry-point -strict-style -vet   # from spatial/impostor/glue_raylib
```

Draws the cards of [impostor](../README.md) with raylib: `CardsInit(&cards, params, color_atlas)` uploads the baked color atlas and one quad per view (its uv is that view's cell), `CardsDraw(cards, quads, starts, scratch)` makes one instanced draw per view from the output of `impostor.CardsBucket` (inside `BeginMode3D`), `CardsUnload`. 25 views are 25 draws for any number of trees.

Two modes: `CardsInit(&cards, params, color_atlas)` draws one view per card (the nearest), unlit, cut out at 0.5, one instanced draw per view. With the surface atlas too (`CardsInit(&cards, params, color_atlas, surface_atlas)`) the shader blends the three views of each card in linear light, takes the coverage of one view per pixel by interleaved gradient noise (the edges are speckled where the outlines differ, as in null3D), and lights the blended normal with one sun (`CardsDraw(..., eye, light, ambient)`), in ONE instanced draw. With `hand_over` given to `CardsBucket` each quad carries its plant's switch distance and dither phase, and the blend shader fades the card in with a 4 x 4 ordered dither over the 8 percent band before the mesh's distance, so each pixel draws the mesh or the card, never both (the caller fades its mesh out by the same `HandOverFade` and `DitherKeep`). `TreesInit` / `TreesDraw` draw the near plants as their mesh in one instanced draw with the mesh side of the dither and the same lighting. Known limits: the fade is in the blend mode only, one sun, no shadows, no sorting (cut out cards need none).
