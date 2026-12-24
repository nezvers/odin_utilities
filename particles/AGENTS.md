# particles: notes for agents

A folder of particle libraries, each piece a package with its own `AGENTS.md` (where it has notes), `README.md`, demos and tests, like `spatial/`. Rules for every library and the map: [../AGENTS.md](../AGENTS.md). Open the notes of the piece you touch.

- Pieces: `particles_cpu_2d` (package `particles`, the original library, moved here 2026-12-24: CPU update, frame strip, sprite draw), `particles_gpu_3d` (package `gpu_particles`, 2026-12-24: spawn once, the vertex shader moves them; imports nothing of the other), `particles_gpu_2d` (package `gpu_particles_2d`, 2026-12-24: the cpu_2d features in screen space on the GPU, ring and bursts copied from gpu_3d: keep them the same).
- Relative imports reach `demo_kit` and `karl2d` as `../../../demo_kit` / `../../../karl2d` from a piece's demo and glue folders; assets as `../../../assets/`.
- Window captures of a piece run as `odin run demo_kit/tool/captures -- --karl2d particles/<piece>`; the picture names start with the piece name.
- A new piece: copy the structure of `particles_gpu_3d` (README starting with `## Build and run`, `.vscode`, `demo_common` with scripts and captures, thin `demo_raylib`/`demo_karl2d`), update the table in README.md and the list in the root `AGENTS.md`; web capable packages are added with `odin run tool/test -- --update-web`.
