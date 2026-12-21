# chunk_store: notes for agents

What is not obvious from the code. Rules for every library and the map: [../../AGENTS.md](../../AGENTS.md); user facing description: README.md. Added 2026-12-21 for the scrolling windows of `marching_squares` and `isosurface3d` (world chunks behind per sample callbacks); imports nothing.

- Why scan and not a hash: windows read whole chunks one after the other, the `last` slot catches almost every Get, and a scan needs no second table in caller memory. If a world needs thousands of slots, add an open addressing table in caller memory.
- `edited` is set by `Get(edit = true)`, never by the store itself: the windows write a sample back only when it differs from the stored one (`worldUnload`), so chunks that were only read are dropped without a save.
- The window adapters live in the terrain pieces (`isosurface3d_world.odin`, `marching_squares_world.odin`), not here: the store knows nothing about fields. `load` in a scroll gets the index in the NEW position, so the adapters add `world.shift` while a scroll is running.
- `glue_files` reads and writes straight from the slot memory (no copy, no allocation) and replaces a chunk file through a `.tmp` file; the header carries the sample count and the materials flag so a store with another chunk size ignores old files instead of reading garbage. The test deletes its own folder.
- Tests use a core map as the "disk"; the package itself allocates nothing.
