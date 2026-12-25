# TODO

Tick an item when it is done and verified (tests pass, committed). The ui items are in `immediate_ui/TODO.md`, the p2p items in `peer_to_peer/TODO.md`.

## Libraries
- [x] `scratch_memory`: two thread local scratch arenas with the conflict rule (`ScratchBegin(conflict)` / `ScratchEnd`), for non realtime tools
- [x] `scene_prefabs` assets: cancellation tokens for superseded requests, a generation so a reloaded asset is served stale until the new one is ready,
      a per frame "held" guard against eviction, priority levels, eviction by time
- [x] `thread_lanes`: barrier, broadcast and index range for fan out of non realtime work

## Tools
- [ ] (medium) `tool/test --browser`: two runs at once still build a web page into the same folder, `<source>/bin/web` of `web_build.WebBuild` (the page checks of `file_browser`, `sound_effects`, `simd_dispatch`, the demo pages): one run can serve a half written `.wasm` of the other. Ports, temp folders and the probe profile are per run since 2026-12-25. Fix: an output folder per run when the caller asks for one (the tools take it from `tool/test`), on every platform.
