# TODO

Tick an item when it is done and verified (tests pass, committed). The ui items are in `immediate_ui/TODO.md`, the p2p items in `peer_to_peer/TODO.md`.

## Libraries
- [x] `scratch_memory`: two thread local scratch arenas with the conflict rule (`ScratchBegin(conflict)` / `ScratchEnd`), for non realtime tools
- [x] `scene_prefabs` assets: cancellation tokens for superseded requests, a generation so a reloaded asset is served stale until the new one is ready,
      a per frame "held" guard against eviction, priority levels, eviction by time
- [x] `thread_lanes`: barrier, broadcast and index range for fan out of non realtime work

## Tools
- [ ] (medium) `tool/test --browser`: two runs at once (agents in one checkout, the push hook beside a run by hand) still share two things, the only ones left since runs build and log in a temp folder of their own (`tool/test/work.odin`): the page servers of `simd_dispatch/web_check/build_web` and `file_browser/demo_web/build_web` listen on port 8000 by default, and the probe profile of `browser_automation` (`driver.odin`, `odin_utilities_browser_drive_probe`) has one name for every run. The debugging port and the profile of a driven browser are already free per run (`freePort`). Fix: a free port when none is given, a probe profile per process, on every platform.
