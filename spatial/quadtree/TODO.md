# quadtree: to do

Next steps, most valuable first. A task starts with `(high)`, `(medium)` or `(low)`.

- [x] Thread-safe queries: first with a `QuerySession`, now no query writes into a tree at all (ownership for rectangles, circles and segments), so the session and the stamps are gone
- [x] Circle and segment queries and `SegmentFirst` (ray cast) on the immediate, retained and chunked trees
- [x] Demo `ray cast and nearest` (demo_rays.odin) with a scripted brute force check
- [x] Faster build and queries: loop descent, no marks for rectangle queries, rect copy in links, on the immediate and the retained tree (build 5.9 to 2.1 ms at 50k, grid 1.1; rectangle pass 17.9 to 13.3, grid 10.5)
- [x] Circle queries without marks (ownership of the nearest point, descent like a rectangle): 34 to 24 ms at 50k; segments test the rectangle copy in the link first. Circle iterators on the immediate and retained tree
- [x] Segment queries without marks (owner = entry point rounded and clamped into the element, padded descent), session API removed
- [x] `SegmentFirst` walks the children in the order along the segment (5 to 19% on long rays, scene dependent)
- [x] Segment slice queries follow their padded bounding box (1.2 to 2.5 times faster, 1.1 to 1.2 times a rectangle pass at 50k). A segment iterator is possible on that descent
- [x] Nearest and k-nearest on the three trees (`QuadtreeNearest`, `QuadtreeRetainedNearest`, `QuadtreeChunksNearest`)
- [x] Benchmarks against a uniform grid, `grid_collision2d` and brute force (`tool/bench`, findings in README): leaf 8 and depth 8 confirmed as the default
- [x] Iterator queries without a result slice for rectangles and points on the three trees (`QueryIterator`, `QuadtreeChunksIterator`)
- [x] Iterators for segments on the three trees, and for circles on the chunked one
- [x] Retained `Move` fast path (same leaves: only the rect copies change), 26% faster for small steps; the rest is cache misses in the link lists (bench: update alone, 165 ns a move against 20 for grid_collision2d)
- [x] Contiguous leaves as an optional compaction step (`QuadtreeCompact` and the retained and chunked versions): queries 10 to 20% faster for 0.7 ms at 50k; a leaf storage redesign (buckets) was not needed
- [x] Compaction inside a split or a Move: measured, not worth it (the bench prints the query pass of a retained tree after 300 frames of moves before and after one compaction: 5 to 7% slower, a compaction costs 10% of a query pass). Call `QuadtreeRetainedCompact` now and then if wanted
- [x] Chunked tree: items bigger than `max_item_size` go into an oversize list (`QuadtreeChunksOversize`, quadtree_oversize.odin)
- [x] Chunked tree: a query of many chunks with a limit (`QuadtreeChunksQueryNear`, `QuadtreeChunksQueryCircleNear`: nearest chunks first; `QuadtreeChunksQuerySegmentNear`: from the start of the segment on)
- [x] One shared debug draw (`quadtree/kit`) for all demos
- [x] Build from a whole array: tried (top down partition), not faster than insert + compaction, dropped (see AGENTS.md)
- [x] A build by Morton code sort for static scenes: measured and dropped (the sort is 0.13 ms at 50k but the links per leaf still cost a descent per element; at best about 1.3 times, see AGENTS.md)
