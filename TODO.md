# TODO

Tick an item when it is done and verified (tests pass, committed). The ui items are in `immediate_ui/TODO.md`, the p2p items in `peer_to_peer/TODO.md`.

## Libraries
- [x] `scratch_memory`: two thread local scratch arenas with the conflict rule (`ScratchBegin(conflict)` / `ScratchEnd`), for non realtime tools
- [x] `scene_prefabs` assets: cancellation tokens for superseded requests, a generation so a reloaded asset is served stale until the new one is ready,
      a per frame "held" guard against eviction, priority levels, eviction by time
- [x] `thread_lanes`: barrier, broadcast and index range for fan out of non realtime work

## Tools
- [ ] (medium) `tool/test --browser`: each browser check serves its page on a fixed port, so two runs at once (agents in one checkout, the push hook beside a run by hand) can still clash there, the only thing they share since runs build and log in a temp folder of their own (`tool/test/work.odin`). A free port per run, on every platform.
