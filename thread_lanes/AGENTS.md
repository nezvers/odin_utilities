# lanes: notes for agents

What is not obvious from the code of this library. The rules that hold for every library, the commands and the map of the libraries are in [../AGENTS.md](../AGENTS.md); the user facing description is in README.md.

- `scratch_memory/scratch.odin`: two thread local `core:mem/virtual` arenas per thread (64 MB reserve), `ScratchBegin(conflicts..)` / `ScratchEnd` / `ScratchAllocator` / `ScratchRelease`: a function that writes its result into an arena names it as the conflict and gets the other arena for temporaries. For tools and loaders, not realtime.
- `thread_lanes/thread_lanes.odin`: SPMD fan out, `Run(count, work, user)` runs the same proc on every lane, `LaneRange` / `LaneSync` / `LaneBroadcast`. `Pool` (`PoolInit` / `PoolRun` / `PoolFinit`) is the same call on threads that stay alive between runs (workers sleep on a semaphore; one caller at a time; the pool must not move, the threads hold its address; a run may use fewer lanes than the pool has; a per frame job uses it, `gaussian_splats/parallel.odin`). Not realtime. Both are `#+build !js`, tests inside, `odin test scratch_memory`, `odin test thread_lanes`.
- `TODO.md` (this folder) is the list of improvements under way: tick items when verified and committed.
