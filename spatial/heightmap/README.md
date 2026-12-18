# Heightmap

## Build and run

Run from this folder (`cd spatial/heightmap`); the commands for checking the whole repository are in the root [README](../../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_raylib                      # demo on raylib
odin run demo_karl2d                      # the same demo on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet  # demo script, headless
```

A height field for terrain: a grid of heights over the x/z plane (y is up) that answers height, normal, slope, ray casts, line of sight, sphere contact and region bounds, and can be eroded. No allocations: you give the heights. Imports `../geometry3d` for rays and triangles.

Every grid cell is two triangles split along the diagonal from its (0, 0) to its (1, 1) corner, and every query answers for exactly those triangles, so a body standing on `HeightmapHeight` and a ray cast agree.

```odin
import hm "heightmap"

store: [128 * 128]f32
terrain: hm.Heightmap
hm.HeightmapInit(&terrain, store[:], 128, 128, 1)       // 128 x 128 samples, one unit apart
// ... write store[iz * 128 + ix] = height (a noise grid works as it is), then
hm.HeightmapRefresh(&terrain)                           // the lowest and highest sample, which the ray cast uses

h, inside := hm.HeightmapHeight(&terrain, x, z)         // bilinear on the triangles; off the map the border height
n := hm.HeightmapNormal(&terrain, x, z)                 // unit, up
angle := hm.HeightmapSlope(&terrain, x, z)              // radians from flat
hit, ok := hm.HeightmapRaycast(&terrain, ray, 200)      // geometry3d.Ray, geometry3d.Hit (t, point, up normal)
seen := hm.HeightmapLineOfSight(&terrain, eye, target)
moved := hm.HeightmapResolveSphere(&terrain, &centre, 0.5)   // pushes a ball that dips into the ground out
low, high := hm.HeightmapRegionBounds(&terrain, {0, 0}, {10, 10})
hit2, touched := hm.HeightmapSphereSweep(&terrain, centre, 0.5, delta)   // first touch of a moving sphere: t is a fraction of delta
position, hit3 := hm.HeightmapSphereSlide(&terrain, centre, 0.5, delta)    // moves and slides along the ground; never ends inside it
moved, hit4 := hm.HeightmapCapsuleSlide(&terrain, a, b, 0.4, delta)         // the same for a capsule (end centres a, b, radius): exact, `moved` is the offset of both ends
movedb, hit5 := hm.HeightmapBoxSlide(&terrain, geo.ObbFromBox(box), delta)       // and for a box that does not turn
hm.HeightmapErode(&terrain, scratch[:], 10, 0.9)        // thermal erosion, scratch holds as many floats as the map
```

`HeightmapView` makes a map over heights that already hold values (`HeightmapInit` clears them), `HeightmapRange` stretches the heights between two values, `HeightmapSet` / `HeightmapAt` read and write one sample.

The ray cast walks the cells the ray crosses (Amanatides and Woo) and tests a cell's two triangles only when the ray's height range over the cell meets the cell's, so its cost grows with the cells crossed, not with the size of the map.

## For a physics layer and an open world

The queries are the ones `bsp3d` has, with the same names and answers, so a simplified physics layer asks every collider the same way and keeps the smallest `t` (`geometry3d.SweepHit`: `t` a fraction of `delta`, `point` on the surface, `normal` away from the ground, a zero normal when the shape starts inside):

| | sphere | capsule | box |
|---|---|---|---|
| sweep | `HeightmapSphereSweep` | `HeightmapCapsuleSweep` | `HeightmapBoxSweep` (`geometry3d.Obb`) |
| slide | `HeightmapSphereSlide` | `HeightmapCapsuleSlide` | `HeightmapBoxSlide` |
| blocked | `HeightmapSphereBlocked` | `HeightmapCapsuleBlocked` | `HeightmapBoxBlocked` (axis aligned) |
| contact (normal, depth) | `HeightmapSphereContact` | `HeightmapCapsuleContact` | `HeightmapBoxContact` |
| manifold (`HeightmapContact`: point, normal, depth) | `HeightmapSphereManifold` | `HeightmapCapsuleManifold` | `HeightmapBoxManifold` |
| push out | `HeightmapResolveSphere` | `HeightmapCapsuleResolve` | `HeightmapBoxResolve` |

Erosion: `HeightmapErode(&map, scratch, rounds, talus)` is thermal (slopes slide down), `HeightmapErodeHydraulic(&map, droplets, seed)` is droplet based: valleys, rivers and silt below them, deterministic from the seed, the total height kept (`HeightmapHydraulic` has the settings; heights count in cells, so a map of 0 .. 1 over a cell of `cell / height` behaves like a world of that height). The `biomes` demo has both: Erode and Rain.

Water: `HeightmapFlow(&map, flow, drain, scratch_ints, scratch_floats, outlet)` finds where water runs by priority flood: every sample drains to a neighbour and reaches an outlet (the border and every sample at or below `outlet`, the sea level), a hollow fills to its lowest rim and leaves over it, so rivers do not stop in noise pits. `flow` is the catchment of each sample (its own cell plus everything draining through it, in area units), `drain` the sample it drains to. `HeightmapFlowAt(&map, flow, x, z)` is the catchment at a point (a river is where it is big), `HeightmapFlowDirection(&map, drain, x, z)` the unit direction of the current there, `HeightmapFlowScratch` the scratch sizes. The demo paints rivers where 60 samples or more drain and shows the catchment under the mouse as "water".

Coarse level: `HeightmapSetBlocks(&map, storage, block_cells = 8)` (`HeightmapBlocksSize` floats, caller storage) keeps the lowest and highest sample of every block of cells; `HeightmapRaycast` and `HeightmapLineOfSight` then pass a block the ray flies over or under in one step. The answers are identical to the bit (tests compare thousands of rays for block sizes 2 to 50), only the cost changes: 4 000 rays of 1 km over a 513 x 513 map of hills take 8 ms with blocks and 31 ms without (blocks of 8). `HeightmapRefresh` keeps it true, `HeightmapSet` widens it, `HeightmapInit`/`View` start without one. The sphere, capsule and box sweeps (so the slides) use it too: they go block by block and pass a block the swept shape cannot reach (a bounding sphere of the shape along its move against the block's box), which turns a long diagonal flight from a scan of the whole box of cells into the blocks along the path: 300 sweeps of 400 to 1 000 m take 80 ms with blocks and 1 830 ms without (sphere, hills). Short moves near the ground cost the same as before. The answers are the same (one tie: a shape that already overlaps two triangles may report either at `t` 0).

Holes and caves: `HeightmapSetHoles(&map, flags)` (one `u8` per cell, like the materials) makes cells without ground; `HeightmapCutHole(&map, low, high, hole = true)` sets the cells whose centre lies in a world rectangle (returns how many changed), `HeightmapHole(&map, x, z)` asks. Every query that meets the ground skips a hole cell: rays pass, spheres, capsules and boxes fall through, nothing is solid there; the cells around it keep their triangles and no wall is added (the cave's own geometry meets the rim). `HeightmapHeight` and `HeightmapNormal` still give the surface that would be there, for placing things. A cave under the map needs `HeightmapSetThickness(&map, t)`: the ground is solid only `t` below the surface (0, the start, is solid all the way down), else every point of the cave counts as inside the ground and is lifted out of it; the surface still blocks from underneath. Pick `t` bigger than the radius of your shapes and smaller than the roof of any cave. `HeightmapSetRim(&map, depth)` gives every hole a wall of that depth under its edge where the ground goes on (facing into the hole; none on the map's border), so a shape inside a hole is stopped sideways and a cave mouth needs no shaft of its own; 0, the start, leaves the edge open. Rays, sweeps, blocked tests, contacts and manifolds all see the walls. Tiles take the flags in `HeightmapTilesAttach(world, tx, tz, heights, materials, holes)`, and the thickness and rim of every tile attached later from `HeightmapTilesSetGround(world, thickness, rim_depth)` (a seam between two tiles' holes gets no wall). The `cave` demo walks a capsule off the ground, through a hole, into a room of three boxes and back: the sweeps of the heightmap and the boxes, the smallest `t`, one slide.

Drawn rivers: the artist owns the path. `HeightmapRiver{points, tension}` is a spline (cubic Hermite, `tension` 0.5 = Catmull-Rom, 0 = straight) through `HeightmapRiverPoint{position, width, depth, level, bank}`; width, depth, level and bank are eased between neighbouring points, so a number never swings past its points. Points are the caller's slice and nothing in the map ever moves them. `HeightmapRiverAt(&river, t)` gives position, downstream tangent and the numbers at `t` (0 .. len-1), `HeightmapRiverLength` the path length, `HeightmapRiverFitLevels(&map, &river, sink)` sets the levels from the ground (never rising downstream; set `level` by hand where you want a particular height, two points with a drop make a waterfall). `HeightmapCarveRiver(&map, &river)` cuts a rounded bed (`level - depth` in the middle, the level at the water's edge) and a smooth bank over `bank` into the heights; it only lowers, so ground already under the bed is left alone. `HeightmapRiverMask(&map, &river, mask, id)` marks the samples under the water (for a colour or material). For a game: `HeightmapRiverNearest` (closest place on the path) and `HeightmapRiverWater(&map, &river, x, z)` (in the water or not, water depth over the carved ground, surface level, unit current direction). `HeightmapFlowTrace` follows the computed drains downstream from a point and writes every n-th sample: a starting set of points to move by hand, so the generated water is a suggestion and the drawn river wins. The `river` demo does exactly that: it drafts a river from the generated flow, then you drag points, click beside the river to add one, and change width, depth and bank of the selected point; every edit refits the levels, carves the bed and repaints the masked water.

Materials: `HeightmapSetMaterials(&map, ids)` gives every cell an id (`u8`, the game's own meaning: grass, sand, snow ...), `HeightmapMaterial(&map, x, z)` answers for a point (ask at `hit.point` after a ray or a sweep; `ok` is false outside or without materials), `HeightmapTilesMaterial` for tiles (`HeightmapTilesAttach` takes the ids of a tile's cells). In the `fly` demo the ids are the biomes: the walker is slower in sand, snow and water.

Also `HeightmapRaycast`, `HeightmapLineOfSight`, `HeightmapBounds` (the box a broadphase stores) and `HeightmapTriangles(map, box, out)` (the triangles under a box, for a narrowphase of your own). Sweeps, contacts and push outs are exact (`geometry3d` does the triangle work: `PenetrationCapsuleTriangle`, `PenetrationObbTriangle`, with the up side preferred for a plate a shape sank through); a contact is the deepest triangle. A manifold is the set a solver rests a body on: a box gets every corner under the surface (four for a box lying on the ground), a capsule the contacts of its two end spheres and the middle of its axis (plus a deeper ridge), a sphere one; the tiles versions fill one list from every tile. The map has no wall at its border: nothing is solid past the footprint, so a shape half over the edge is pushed only by the triangles. Slides end with the push out.

An open world is a grid of tiles: `HeightmapTiles` (heightmap_tiles.odin) over storage you give it (`HeightmapTilesInit(&world, storage, count_x, count_z, tile_cells, cell, origin)`). A tile of `tile_cells` cells has `tile_cells + 1` samples a side, so neighbours share an edge column and no cell is missing; `HeightmapTilesAttach(&world, tx, tz, heights)` loads a tile (the map keeps your slice: fill it from noise or a file, the same function of world x and z on the shared edge makes tiles agree) and `HeightmapTilesDetach` unloads it. Every query above has a `HeightmapTiles...` twin (`HeightmapTilesRaycast`, `LineOfSight`, `SphereSweep`, `CapsuleSweep`, `BoxSweep`, `SphereBlocked`, `SphereSlide`, `CapsuleSlide`, `BoxSlide`, `ResolveSphere`, `ResolveCapsule`, `Height`) that looks only at the tiles under the shape's swept box and keeps the smallest `t`; an unloaded tile is not there (nothing solid, nothing hit), and outside a tile's footprint nothing is solid. The test compares 4 x 2 tiles with one map of the same surface: the same heights, rays, sight, blocked tests and sweeps. Terrain and boxes together: sweep every collider, take the smallest `t`, slide once (`test_terrain_and_boxes_stop_a_capsule_together` is the 12 line loop).

Demo `biomes` (needs the `noise` library): elevation, temperature and moisture are three noise fields, the biome of each sample comes from them (water, beach, tundra, taiga, grassland, forest, desert, savanna, rainforest, rock on steep or high ground, snow at the top), the picture is lit with `HeightmapNormal`. Drag over the map to lay a line: the profile is `HeightmapHeight` along it and every point is tested with `HeightmapLineOfSight` from an eye at the start (green seen, red hidden). Sliders: seed, sea level, height, warmth, wetness, eye height; Erode runs `HeightmapErode`; Drop ball lets a ball fall on the map and WASD or the arrows roll it with `HeightmapSphereSlide` (up slopes, along cliffs).

Demo `fly` (the world of `biomes`, an open world: 512 x 512 cells of 8 m, about 4 km a side, 513 x 513 samples): a camera in 3D, drawn with the kit's coloured triangles (the points are projected in the demo, three levels of detail around the camera, far to near, triangles clipped at the near plane, so it needs no 3D backend and runs in the web page too). C, Tab or the Mode button switch between two ways to be in it. Fly: the camera is a sphere moved with `HeightmapSphereSlide`, it slides along hills and cannot enter the ground; WASD, Space/E up, Ctrl/Q down, Shift fast. Walk: a third person capsule of 1.8 m moved with `HeightmapCapsuleSlide`: it walks up and down the terrain, jumps (Space), runs (Shift), cannot climb slopes steeper than about 53 degrees and slides down them, and the camera behind it is pulled in with `HeightmapSphereSweep` when a hill is in the way. A drag with the left button or the arrows turn the view; the biome and distance of the point under the mouse come from `HeightmapRaycast` through that pixel. New world takes the next seed.

Limits: one resolution and one cell size for the whole map (no levels of detail of its own, no holes), the surface is the triangles, not smoothed; a ray outside the map's footprint misses; heights written straight into `heights` need `HeightmapRefresh` before a ray cast; `HeightmapResolveSphere` is a push out of the nearest triangles (a ball in a crevice narrower than itself ends on top of it); only spheres sweep, no capsules or boxes.
