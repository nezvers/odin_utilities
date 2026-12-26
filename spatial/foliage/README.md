# Foliage

## Build and run

Run from this folder (`cd spatial/foliage`); the commands for checking the whole repository are in the root [README](../../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_raylib                      # demo on raylib
odin run demo_karl2d                      # the same demo on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet  # demo script, headless
odin run tool/bench -o:speed              # what it costs
```

<img src="demo_common/captures/karl2d/meadow_end.png" alt="Foliage demo: a meadow with plants and trees in three detail levels (Karl2D)." width="480">

Millions of grass blades, bushes and trees that cost no memory until they are near. Nothing is stored per plant: a cell of the world makes its plants from a hash of its own coordinates, so a cell always gives the same plants, a painted density only changes the cells under the brush, and the ground may change below a cell without the cell moving. You give the memory: the output slices, the cache slots, the density mask. Imports `../geometry3d` for the frustum.

It is not a renderer. It tells you which cells to draw and hands you their plants, as `Instance` records or as the 3x4 transforms an instanced draw takes (`PackTransforms`).

```odin
import fl "foliage"

layer := fl.Layer{seed = 1, cell = 16, per_cell = 300, scale_min = 0.7, scale_max = 1.3, slope_max = 0.45,
                  height_min = 2, height_max = 40, align = 0.6, variants = 3, height_pad = 2, fade = 30}
fl.LayerLods(&layer, {60, 130, 240})                    // end distance of each level of detail

ground := fl.Ground{user = &terrain, height = myHeight, normal = myNormal, range = myRange}   // three procs: a heightmap, a mesh, noise
mask: fl.Mask;  fl.MaskInit(&mask, mask_bytes[:], 65, 65, 8)         // one byte of density per 8 m, 255 = full
cache: fl.Cache; fl.CacheInit(&cache, slots[:], instances[:], layer.per_cell)

view := fl.View{eye = eye, frustum = geometry3d.FrustumFromCamera(eye, forward, up, fov, aspect, 0.1, 240), use_frustum = true}
n := fl.Select(&layer, ground, view, 200_000, cells[:])  // nearest first, cells[:] at least SelectCapacity(&layer)
for cell in cells[:n] {
    plants := fl.CacheGet(&cache, &layer, ground, &mask, cell.cx, cell.cz, int(cell.lod))
    // draw plants with the mesh of its `variant`, alpha or scale times fl.LayerFade(&layer, cell.distance)
}

low, high := fl.MaskPaint(&mask, brush_point, 24, 0, 0.6)       // erase (255 plants); returns the changed rectangle
fl.CacheInvalidate(&cache, &layer, low, high)                    // only those cells are made again
```

## What it does

- **Stateless placement.** Candidate i of cell (cx, cz) is a function of `(seed, cx, cz, i)` (splitmix64), so there is no random state to keep or replay and neighbouring cells never change when one is edited. `Scatter` drops a candidate that the mask refuses, that has no ground (a hole, the pond), that stands on ground steeper than `slope_max` or outside `height_min .. height_max`; the rest get position on the ground, a growth direction (the normal mixed with up by `align`), a yaw, a scale, a variant and a shade.
- **Levels of detail.** Level l keeps one candidate in 2^l, always the same ones (a plant that is there far away is there when you come close, nothing is reshuffled) and grows what is kept by sqrt(2^l), so a far field covers as much ground. Level i is drawn from `lod_ranges[i-1]` to `lod_ranges[i]`; nothing beyond the last. `LayerFade` is 1 until `fade` metres before the last range, then falls to 0.
- **Budgeted culling.** `Select` takes the cells within the last range whose box (the ground's range over the cell plus `height_pad`) meets the frustum, sorts them nearest first and keeps them until their estimates (`per_cell >> lod`) add up to the budget: a crowded view loses the far cells, never the near ones, so the draw time is bounded.
- **Minimum distance** (`Layer.min_distance`, at most one cell): a candidate gives way to a neighbour within that distance that has a lower random priority (Matern type II thinning). Every candidate counts as a neighbour, kept or not, so a brush stroke, the ground under a neighbour or the level never changes which plants stand; far levels are still subsets of the near level. About `(1 - e^-x) / x` of the candidates survive, where x is the candidates in a circle of that radius: set `per_cell` a few times the plants you want. The test costs `per_cell` squared a cell, so it is for trees and bushes (tens of candidates a cell), not for grass.
- **Painting.** A round brush on a byte mask moves samples toward a target (erase or plant), bilinear sampling in `Scatter` makes the edge smooth. The brush returns the rectangle to invalidate in the cache.
- **Direct mapped cache.** A cell that stays in view is made once; a slot is a function of the cell's coordinates, so lookups are one hash and a compare.

Measured (`odin run tool/bench -o:speed`, flat ground, 300 candidates a cell): one cell at level 0 takes 2.3 µs; choosing the 240 cells of a view out of 1 089 in range takes 6.7 µs; a frame of 27 500 plants takes 0.72 ms with an empty cache and 0.022 ms from the cache.

The demo `meadow` (a heightmap hill land with a pond, grass and a second layer of trees at least 7 m apart): a top down map, the camera's view cone, level colors from near to far, the fade at the far edge; W/S move, A/D turn, the left button erases, the right button plants, B/N change the budget.

## Known limits

- One layer is one kind of foliage (a game keeps one `Layer`, `Cache` and `Mask` per kind); a cell holds at most `per_cell` candidates.
- The cache is direct mapped: two cells that share a slot evict each other (only the work is lost); a slice from `CacheGet` is valid until the next call that may use the same slot.
- Instances follow the ground at the moment the cell is made: after the ground changes call `CacheInvalidate` for the changed rectangle.
- The density mask is a byte per sample with bilinear lookup; it does not paint by plant, only by area.
- The minimum distance is only between plants of one layer (a tree layer and a bush layer overlap each other), and the distance is on the ground plane.
