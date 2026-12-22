# impostor_karl2d

## Build and run

```sh
odin check . -no-entry-point -strict-style -vet   # from spatial/impostor/glue_karl2d
```

Draws the cards of [impostor](../README.md) with karl2d: `CardsInit(&cards, params, color_atlas)` uploads the baked color atlas and one quad per view (its uv is that view's cell), `CardsDraw(cards, quads, starts, scratch)` makes one instanced draw per view from the output of `impostor.CardsBucket` (between `r3d_begin_scene` and `r3d_end_scene`; Karl2D needs `depth_test = true` and `r3d_init()`), `CardsUnload`. 25 views are 25 draws for any number of trees.

Known limits: a card reads one view (the nearest), unlit, cut out at alpha 0.5 (the blend of three views and the lighting by the stored normals need a shader of their own; karl2d has no hook for one in this glue yet), no fade or dither at the hand over, no sorting (cut out cards need none).
