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
foot2, hit4 := hm.HeightmapCapsuleSlide(&terrain, foot, 0.4, 1.8, delta)         // the same for a vertical capsule (feet point, radius, height); also HeightmapCapsuleSweep / Resolve
hm.HeightmapErode(&terrain, scratch[:], 10, 0.9)        // thermal erosion, scratch holds as many floats as the map
```

`HeightmapView` makes a map over heights that already hold values (`HeightmapInit` clears them), `HeightmapRange` stretches the heights between two values, `HeightmapSet` / `HeightmapAt` read and write one sample.

The ray cast walks the cells the ray crosses (Amanatides and Woo) and tests a cell's two triangles only when the ray's height range over the cell meets the cell's, so its cost grows with the cells crossed, not with the size of the map.

Demo `biomes` (needs the `noise` library): elevation, temperature and moisture are three noise fields, the biome of each sample comes from them (water, beach, tundra, taiga, grassland, forest, desert, savanna, rainforest, rock on steep or high ground, snow at the top), the picture is lit with `HeightmapNormal`. Drag over the map to lay a line: the profile is `HeightmapHeight` along it and every point is tested with `HeightmapLineOfSight` from an eye at the start (green seen, red hidden). Sliders: seed, sea level, height, warmth, wetness, eye height; Erode runs `HeightmapErode`; Drop ball lets a ball fall on the map and WASD or the arrows roll it with `HeightmapSphereSlide` (up slopes, along cliffs).

Demo `fly` (the world of `biomes`, an open world: 512 x 512 cells of 8 m, about 4 km a side, 513 x 513 samples): a camera in 3D, drawn with the kit's coloured triangles (the points are projected in the demo, three levels of detail around the camera, far to near, triangles clipped at the near plane, so it needs no 3D backend and runs in the web page too). C, Tab or the Mode button switch between two ways to be in it. Fly: the camera is a sphere moved with `HeightmapSphereSlide`, it slides along hills and cannot enter the ground; WASD, Space/E up, Ctrl/Q down, Shift fast. Walk: a third person capsule of 1.8 m moved with `HeightmapCapsuleSlide`: it walks up and down the terrain, jumps (Space), runs (Shift), cannot climb slopes steeper than about 53 degrees and slides down them, and the camera behind it is pulled in with `HeightmapSphereSweep` when a hill is in the way. A drag with the left button or the arrows turn the view; the biome and distance of the point under the mouse come from `HeightmapRaycast` through that pixel. New world takes the next seed.

Limits: one resolution and one cell size for the whole map (no levels of detail of its own, no holes), the surface is the triangles, not smoothed; a ray outside the map's footprint misses; heights written straight into `heights` need `HeightmapRefresh` before a ray cast; `HeightmapResolveSphere` is a push out of the nearest triangles (a ball in a crevice narrower than itself ends on top of it); only spheres sweep, no capsules or boxes.
