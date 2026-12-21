# marching_squares: notes for agents

What is not obvious from the code. Rules for every library and the map: [../../AGENTS.md](../../AGENTS.md); user facing description: README.md. Added 2026-12-21; imports nothing.

- `marching_squares.odin` has the case tables (`CASE_SEGMENTS`, built once by an `@(init)` proc), the walk over cells shared by `...Segments`, `...Count`, `...Chains`, and `...Fill`. Tests in `marching_squares_test.odin` (`#+build !js`, the package builds for the web).
- Orientation is the contract that makes chains possible: every segment is walked with the inside on the positive cross side. Then the segment that ends on an edge in one cell is the one that starts on that edge in the neighbouring cell, and `MarchingSquaresChains` only needs two tables indexed by edge (`next`, `previous`, in the caller's scratch) and no segment storage. The complement cases (14, 13, 11, 7) are the one corner cases walked the other way. Do not "fix" the direction of a case without the orientation test.
- Edge numbering: horizontal edges (x, y)-(x+1, y) first, then vertical (x, y)-(x, y+1). Both the chain tables and the crossing point (`edgePoint`) use it, so a crossing is computed from the two samples of the edge, identical from both cells.
- Chains: pass 0 walks the lines (edges with nothing leading in), pass 1 the loops; a walked edge gets `next = -2`. A loop ends when the following edge is already walked (the first point is in already, it is not repeated). A bug of the first version: the first point was written twice, found by the random test that compares the points of the chains with `MarchingSquaresCount`.
- Saddles: the average of the four samples against the level picks the reading; Fill splits a separated saddle into two corner polygons (`cellPolygon` with a one corner mask).
- Fill walks the cell perimeter (corners that are inside, crossings where the neighbours differ) and fans the polygon (at most 6 points, 4 triangles).
- `...Max` and `Scratch` are procs and so not array lengths: tests and demos write the formulas.
- Demo files: `field_view.odin` is the shared field storage and drawing (fixed arrays in package globals), `demo_blobs.odin` (a field of metaballs rebuilt every frame), `demo_paint.odin` (brush). Capture names start with `marching_squares_`.
