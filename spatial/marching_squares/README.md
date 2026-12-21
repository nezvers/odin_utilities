# Marching squares

## Build and run

Run from this folder (`cd spatial/marching_squares`); the commands for checking the whole repository are in the root [README](../../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_raylib                      # demos on raylib
odin run demo_karl2d                      # the same demos on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet  # demo scripts, headless
```

Editable terrain: the ground is a scalar field on a grid, a brush builds and digs it, and the outline and the fill are made again for the chunks the brush touched.
The same pieces do metaballs, liquids, cave and fog shapes. The field is your slice with one sample per grid point; a sample is inside when it is >= the level. Every result
goes into a slice of yours and nothing is allocated; a buffer that is too small makes the call return `ok = false` with the count it needed.

```odin
import ms "spatial/marching_squares"

W :: 64
H :: 48
field: [W * H]f32                                          // index x + y * W
segments: [(W - 1) * (H - 1) * 2]ms.Segment                // the most any field can give
count, ok := ms.MarchingSquaresSegments(field[:], {W, H}, 0.5, segments[:])      // segments[:count]

points: [4096]ms.Vec2
chains: [256]ms.Chain
scratch: [2 * ((W - 1) * H + W * (H - 1))]i32              // ms.MarchingSquaresScratch({W, H}) entries
point_count, chain_count, chains_ok := ms.MarchingSquaresChains(field[:], {W, H}, 0.5, points[:], chains[:], scratch[:])
// chains[i]: points[first : first + count], closed says the last point joins the first

triangles: [(W - 1) * (H - 1) * 4]ms.Triangle
triangle_count, fill_ok := ms.MarchingSquaresFill(field[:], {W, H}, 0.5, triangles[:])
```

- Positions are in sample units (the sample at x, y is at x, y): scale and offset them into your world. `smooth = false` puts every crossing at the middle of its edge.
- Every output has one orientation: walking along a segment or a chain the inside is on the side where `cross(direction, toInside)` is positive (on a screen with y down the inside is on the right hand). Triangles are wound the same way.
- `MarchingSquaresChains` joins the segments into lines (they end at the border of the field, listed first) and loops. Chunked worlds: run it per chunk with one sample of overlap, the crossings on the shared edge are identical.
- A saddle cell (two opposite corners inside) is joined or split by the average of its four samples, so the picture does not depend on which corner comes first.
- `MarchingSquaresCount` gives the exact number of segments, `MarchingSquaresSegmentsMax`, `MarchingSquaresTrianglesMax` and `MarchingSquaresScratch` the sizes for a buffer (they are not constants: write the formula above for an array).

## Terrain editing

```odin
CHUNK :: 8                                                   // cells per side of a chunk
chunks: ms.Vec2i = ms.MarchingSquaresChunks({W, H}, CHUNK)
dirty: [CHUNKS_X * CHUNKS_Y]bool                             // one flag per chunk, x + y * chunks.x

// every frame the mouse is down: a stroke from last frame's position to this frame's (no gaps), a soft round brush, strength < 0 digs
region := ms.MarchingSquaresBrush(field[:], {W, H}, {from = last, to = now, radius = 3, strength = -0.35, hardness = 0.4, low = 0, high = 1})
ms.MarchingSquaresMarkDirty(dirty[:], {W, H}, CHUNK, region)

// then make again only what changed, into the storage the chunk keeps
for each dirty chunk (cx, cy):
    cells := ms.MarchingSquaresChunkCells({W, H}, CHUNK, {cx, cy})
    n, _ := ms.MarchingSquaresFillIn(field[:], {W, H}, 0.5, cells, chunk_triangles[chunk][:])
    _, k, _ := ms.MarchingSquaresChainsIn(field[:], {W, H}, 0.5, cells, chunk_points[chunk][:], chunk_chains[chunk][:], scratch[:])
```

- `...In` procs (`SegmentsIn`, `ChainsIn`, `FillIn`, and `Count` with a rectangle) work on a rectangle of cells. Neighbouring chunks share the samples on their border, so the crossings there are identical and the pieces join without a seam. A chain ends at the border of its chunk (join them yourself, or build the collider per chunk).
- `Chains` touches only the edges of its rectangle in `scratch`, so a chunk costs in proportion to its size. One scratch serves every chunk (a chunk at a time).
- Colliders: `MarchingSquaresSimplify(points, chain, tolerance, out, scratch)` (Douglas-Peucker, `MarchingSquaresSimplifyScratch(count)` entries) keeps the points that matter within `tolerance` sample units: a smooth blob loses most of its points. The ends of a line are kept and they are the crossings on the chunk border, so the lines of neighbouring chunks meet at the same point: one physics chain per chunk has no gap. Make the collider of a chunk when it is rebuilt, and scale the points into world units.
- `MarchingSquaresValue(field, size, point)` (bilinear), `MarchingSquaresSolid` and `MarchingSquaresNormal` (the way out of the ground) answer for a point without any outline: a ball, a bullet, a character standing on the terrain.
- The brush clamps to `low .. high`, so the field never grows beyond what a sample can hold, and `hardness` sets how much of the radius is pushed fully; the interpolated outline moves smoothly while a stroke goes on.
- The most points one chunk can need is twice its segments: `4 * CHUNK * CHUNK`; its chains at most `CHUNK * CHUNK`; its triangles `4 * CHUNK * CHUNK`.

## Known limits
- 2D only, one level per call (call again for more levels). A NaN sample counts as outside.
- No simplification of chains and no merging of chunks: a chain ends at the border of its chunk. No ray cast against the field yet.
- A brush edit marks the chunks around the samples it changed; an edit made without it (writing `field` yourself) must be marked with `MarchingSquaresMarkDirty` too.
- A level exactly equal to a sample counts that sample as inside, so a plateau at the level fills.

## Demos and tests
`metaballs` (three moving balls and one under the mouse, filled and outlined) and `terrain editing` (left button builds, right digs, B drops a ball that rolls on the field; the chunks that were rebuilt are tinted for a moment and counted).
Each demo has a script of simulated input with checks (`odin test demo_common -strict-style -vet`). The tests compare against hand derived cases and the editing path: the chunks add up to the whole field, a brush stroke leaves no gaps, the dirty marks reach the neighbour of a border sample, an edit rebuilds a few chunks and what is kept plus what is new equals a full rebuild, the point queries. The outline tests: the
orientation of all 14 plain cases, both readings of the saddles, a half plane and a circle (outline radius, area), chains that hold exactly the
segments of random fields, and too small buffers.
