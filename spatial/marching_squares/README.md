# Marching squares

## Build and run

Run from this folder (`cd spatial/marching_squares`); the commands for checking the whole repository are in the root [README](../../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_raylib                      # demos on raylib
odin run demo_karl2d                      # the same demos on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet  # demo scripts, headless
```

The outline (isoline) and the filled area of a scalar field on a grid: terrain contours, metaballs and liquids, painted or destroyable
terrain, cave and fog shapes. The field is your slice with one sample per grid point; a sample is inside when it is >= the level. Every result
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

## Known limits
- 2D only, one level per call (call again for more levels). A NaN sample counts as outside.
- No simplification of chains and no merging of chunks: a chunk's loops that reach its border are lines there.
- A level exactly equal to a sample counts that sample as inside, so a plateau at the level fills.

## Demos and tests
`metaballs` (three moving balls and one under the mouse, filled and outlined) and `paint` (left button paints, right erases, the samples are drawn as dots).
Each demo has a script of simulated input with checks (`odin test demo_common -strict-style -vet`). The tests compare against hand derived cases: the
orientation of all 14 plain cases, both readings of the saddles, a half plane and a circle (outline radius, area), chains that hold exactly the
segments of random fields, and too small buffers.
