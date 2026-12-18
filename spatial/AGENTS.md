# spatial: notes for agents

A folder of libraries (geometry, trees, grid collision, space partitioning), each piece a package with its own `AGENTS.md`, `README.md`, demos and tests, like `godot_extension/` holds several. Rules for every library and the map: [../AGENTS.md](../AGENTS.md). Open the `AGENTS.md` of the piece you touch.

- Pieces: `geometry2d`, `quadtree` (imports nothing of the others; its `tool/bench` compares against `grid_collision2d`), `grid_collision2d` (was `grid_collision_map`, 2026-12-17). `geometry3d`, `octree` and `grid_collision3d` (both import `geometry3d`), `bsp2d`, `bsp3d` (imports `geometry3d`; 2026-12-17), `csg3d` (imports `geometry3d`; 2026-12-17), `heightmap` (imports `geometry3d`; its demo imports `noise`; 2026-12-18). `navmesh` (imports `geometry3d`; started 2026-12-18, a port of Godot's navigation: see its TODO).
- Relative imports reach `demo_kit` as `../../../demo_kit` from a piece's demo folders; a piece imports a sibling as `../geometry2d`.
- A piece's `TODO.md` is its own category for `odin run tool/todo`; `spatial` itself is one category with the neighbours in `tool/todo/neighbours.txt`.
- New piece: copy the structure of `quadtree` (README starting with `## Build and run`, `.vscode`, `demo_common` with scripts and captures, thin `demo_raylib`/`demo_karl2d`), tests next to the tested file, update the table in README.md and the list in the root `AGENTS.md` and `README.md`; web capable packages are added with `odin run tool/test -- --update-web`.
- Window captures of a piece run as `odin run demo_kit/tool/captures -- spatial/<piece>`; the picture names start with the piece name.
