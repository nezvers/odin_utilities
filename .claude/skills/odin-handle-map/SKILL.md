---
name: odin-handle-map
description: Use Odin's core:container/handle_map (Static_Handle_Map / Dynamic_Handle_Map) for pools of items that need stable references: devices, tracks, clips, nodes, entities, resources. Use when about to write slot arrays with a free list, index bookkeeping, "find first free slot" loops, or a pointer/index kept to an item that can be removed and reused.
---

# Use the HandleMap before hand rolled slot code

Part of the memory strategy (`odin-memory-management`): a pool with a free list, stable memory and generation checked references is exactly `core:container/handle_map`. Source: `core/container/handle_map/` of the compiler's folder (`odin root` prints it; `doc.odin` has the example).

## API (`import hm "core:container/handle_map"`)
- Handle types: `hm.Handle16 / Handle32 / Handle64` (`idx` + `gen`). The item type needs a field named `handle` of that type, first thing to declare.
- `Static_Handle_Map(N, T, Handle)`: fixed array, no allocation. **Capacity is N-1** (index 0 is the zero sentinel meaning "no handle"); N must be below `max(idx)`. `Dynamic_Handle_Map(T, Handle)` with `hm.dynamic_init(&m, allocator)`: grows, so items can move: only for non audio / non pointer holding data.
- `hm.add(&m, T{})` -> `(handle, ok)` (copies the item in, fills in `handle`; `ok` false when full). `hm.get(&m, h)` -> `^T` (nil + false when stale), `hm.remove(&m, h)`, `hm.is_valid`, `hm.len`, `hm.cap`, `hm.clear`, `hm.iterator_make` + `hm.iterate`.
- Static items never move, so a pointer from `hm.get` stays valid until the item is removed: safe to give to the audio thread.

## Rules that bit before
- Initialise a big item **in place** after `add` (`ptr := hm.get(...)`, then fill), do not build a huge struct on the stack and copy it in (add copies it once anyway).
- `remove` only marks the slot free (`handle.idx = 0`, the item bytes stay, the generation is kept to detect reuse). Do not `item^ = {}` after remove: it resets the generation and an old handle becomes valid again.
- Deferred teardown (something else still uses the item, e.g. the audio thread runs a plan with it): keep the item in the map until the teardown is done, hide it from the ui with your own flag (`kind = .NONE`), call `hm.remove` last. Otherwise `add` can reuse the slot while it is still alive.
- Order is separate from storage: keep a list of handles (not slot numbers) for the order, so reordering moves no item and a stale handle is detected.
- A wire or ui API that needs a plain int can use `idx - 1`; raw lookup `&m.items[slot + 1]` skips the generation check, so keep it to tests and places that already know the slot is live.
- No iteration while adding/removing in the same loop.

## Checklist before writing slot code
1. Does the thing need stable references and removal in the middle? Then HandleMap.
2. Fixed maximum known? `Static_Handle_Map`, else dynamic with a caller allocator.
3. Does anything else hold a reference? Store the `Handle`, never a pointer or raw index.
