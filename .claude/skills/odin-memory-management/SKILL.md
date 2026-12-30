---
name: odin-memory-management
description: Memory management strategy for Odin (and C-like) code - fixed capacities, static data, linear allocators, arenas, frame arenas, stack, pool, free list and buddy allocators, virtual memory (reserve and commit), swap-back removal, handle maps, stable references. Use when designing or reviewing a data structure, an allocator choice, per-frame or audio-thread memory, a library API that allocates, or when asked to remove hidden allocations or fix fragmentation, leaks, dangling pointers.
---

# Memory management by knowing your data

Source: Nic Barker, "Memory Management, Explained Simply" parts 1-3 (youtube 3rez2rDYHHA, 7mYWbTgEGb8, VW_NUH-6kv0), applied to Odin and to the libraries of this repository. The method is the same for every program: do not write "manual memory management" piece by piece, write your own small automatic strategy that fits the properties of your data.
Second source: Ginger Bill (author of Odin), "Memory Allocation Strategies" parts 1-8 (https://www.gingerbill.org/series/memory-allocation-strategies/): lifetimes, the allocators one by one, virtual memory. Its details (formulas, headers, each allocator's limits, OS calls) are in `allocation-strategies.md` beside this file: read it when choosing or writing an allocator or using virtual memory directly.

## The model
- Memory is one dimension; packing is trivial (next data at the lowest free address) until data has the two hard properties:
  1. it **changes size** (grows, shrinks, is deleted: holes, or moves);
  2. it needs a **stable reference** (a pointer, an index kept elsewhere: moving it corrupts silently).
  Both together is the general case (malloc, a GC): complex, slow, fragmenting. Almost no real data needs both.
- So the job is to **move data down the complexity ladder** towards static allocation: fixed size, never moves, lives for a known time.
  Ladder: static data -> one fixed block with a known max -> linear allocator (bump) -> stack / frame arena -> arena per lifetime -> pool with free list -> general allocator (last resort).
- Automatic vs manual is a false dichotomy: it is automatic memory management someone else wrote (general, worst case) or one you write for your data (specific, simple).

## Operating system facts that make this cheap
- Addresses are virtual (MMU, per process, ASLR). Page 0 is unmapped so null faults. Touching an unmapped address is a segfault.
- Memory is mapped in pages (4 KB Windows, 16 KB Apple silicon, varies on Linux) and **on demand**: reserving a big range costs no physical memory until a page is written (page fault -> OS maps a page). So on Linux/macOS a large fixed maximum capacity costs nothing until used. On Windows reserve and commit are separate steps (VirtualAlloc MEM_RESERVE then MEM_COMMIT; commit charge counts): use a reserve-then-commit arena, do not commit the maximum up front.
- Fragmentation is what paging cannot fix: sparse data spread over many pages keeps all of them resident. Pack data densely (linear allocator), do not embed worst-case buffers inside every element.
- Commit means different things (Ginger Bill part 7): Windows counts it against RAM + page files and a failed commit is an error you can check; Linux overcommits, so running out shows later as an out of memory kill; macOS has no commit step. Never assume a 4096 byte page (ask the system); Windows reserves in 64 KiB steps. Fresh pages are zero, so a reset that decommits gives zeroed memory without a memset.
- A global (static) array is allocated by the loader, freed at exit, never moves: stable by construction. Memory of a process is returned at exit, so program-lifetime data needs no free.

## Questions to ask about every piece of data
1. Is its size known at compile time? at load time (measure the file first)? never (then pick a sane maximum capacity)?
2. Does it move or change size after creation? Does anything keep a pointer/index to it?
3. **How many and how often** are deletes/modifies? (A rare delete does not deserve compaction.)
4. When does it die? What else dies at the same moment? (Same death = same arena.)
5. Is there more than one copy of the same fact (a number and its string)? That is a bug factory: keep one source of truth, regenerate the derived data.

## Lifetimes and allocators (Ginger Bill)
- Every allocation has a size, a lifetime and a usage. About 95 % have a known size and a known lifetime: those need no general allocator. Unknown size, known lifetime: a growing arena. Unknown lifetime: ownership, reference counts or a GC, rare, avoid.
- Group by lifetime, not by object: **permanent** (until exit), **transient** (one cycle: a frame, an update, a load), **scratch** (allocate and forget). "Memory within these generations usually gets allocated and freed at the same time (born, live, and die together)." Ownership is not lifetime: "You know much more about your program than the compiler could ever know."
- Pick the simplest allocator that fits: **arena** (bump, free all or back to a savepoint) > **stack** (only when LIFO must be enforced; otherwise an arena with temp marks) > **pool** (one size, any order, the free list in the free chunks) > **free list** (any size and order, O(n) or a tree, fragments) / **buddy** (power of two sizes, up to 2x waste, less fragmentation). A general malloc combines these.
- Virtual memory: **reserve far more than you need, commit only what you use** (commit in steps, about 1 MiB, not per allocation). A reserved maximum never moves, so pointers into it stay valid; for chunks that must stay put use `core:container/xar` or handles.
- Make the zero value useful: zeroed memory (fresh pages, a reset) is then ready to use.

## Techniques (and what they give up)
- **Decide a maximum capacity and allocate once.** Replaces a resizable array. Resizing = allocate bigger + copy, which breaks every pointer to elements and stalls at a random moment. Cost: you must choose a sane maximum (do it anyway, memory is finite). Fail (return false / assert) when full, do not grow.
- **Containers carry length and capacity; bounds-check.** Odin slices and `[dynamic; N]` do this. Capacity in the struct is what makes "rename to a longer name" a trap instead of corruption.
- **Linear (bump) allocator**: pointer into a block, `push(size)` bumps the length. Variable-size items packed tightly, never freed individually. Use for strings of unknown length, parsed tables, per-load data. Measure first, then reserve exactly (a parsed CSV's cell text is never longer than the CSV: one block).
- **Stack = linear allocator that may pop the last allocation.** The call stack is exactly this (stack frame = struct of locals, args, return address). Uninitialized locals show old data because pop only winds the length back. Use `mem.Stack` / `runtime.arena temp` for scoped scratch.
- **Arena = one allocation whose contents share a lifetime.** Free everything with one reset. Frame arena: reset at the start of each frame (formatted strings, temp lists). Per-level / per-tab / per-document arena: close the tab = free one block; no per-object frees, no leaks, no double free. Arenas nest (sub-arenas pushed into an arena). Persistent allocations first, temporary section after, then reset to the mark.
- **Delete by marking** (flag deleted, skip when iterating, even show it as deleted with undo). Instant, keeps references. Compaction only when deletes are many and frequent.
- **Modify = delete + add**: write the new value at the end, repoint, leave the old as dead space (orphaned). Fine when edits are rare; never mutate variable-size data in place.
- **Swap-back removal** (`unordered_remove`): remove the last element into the hole. O(1), no compaction. Needs same-size elements and **no need for order or stable references** (particles, draw lists, free lists, handle slots).
- **Linked list over an array + free list** (intrusive, by index): order is separate from storage, so insert/remove move nothing and references (indices) stay stable. Deleted slots form a free list stored *in the holes themselves* (no second array); insert reuses a free slot first, so fragmentation is hard-capped. One reset frees the whole list. This is what `core:container/handle_map` and `Static_Handle_Map` do (index + generation = a reference that detects reuse).
- **Derived data regenerated per frame into a frame arena** instead of cached beside the source (visible rows only: dozens, not the 10 000 stored).
- **Avoid per-node malloc/free** (linked list nodes, tree nodes, one string per cell): it hands the whole fragmentation problem to the general allocator and makes teardown a traversal.
- Data structures differ mainly in how they treat **stable references** and **fragmentation**, not in big-O: choose by that.

## From the RAD Debugger (Epic Games Tools, MIT; a checkout can go in the git ignored `references/raddebugger`)
- **Arena = reserve a big range (64 MB), commit as used (64 KB steps)**, one arena per lifetime, `arena_pop_to(pos)` / `temp_begin..temp_end` marks. Same as `core:mem/virtual` static arenas.
- **Two scratch arenas per thread, with a conflict argument**: `scratch_begin(conflicts)` returns the thread's arena that is not one of the arenas the caller already allocates its *results* in, so a callee's temporaries never land in the caller's output arena and are released by the mark. In Odin that is `context.temp_allocator` for temporaries and an explicit result allocator; a thread local pair of arenas gives the same without passing allocators down.
- **Two build arenas that alternate** (ui): what was built in frame N stays valid while frame N+1 is built (events, strings, last layout), then the older one is cleared.
- **Cache entries are pruned by `last_touched_build_index + 2`**, not at once: a widget or an animation that is absent for one frame keeps its state.
- **Access scopes**: a reader opens a scope, touches the artifacts it uses (refcount + last-touch time + update index), closes the scope; the eviction pass only frees an entry that no scope holds and that has not been touched for a time and a number of updates. Generations make a stale entry usable while the fresh one is computed (stale-while-revalidate).
- **Lock striping**: a hash table is N slots with M stripes, each stripe an RW mutex + a condition variable + an arena (a free list of nodes in it), instead of one lock.
- **Lanes (SPMD)**: all worker threads run the same tick function, `lane_sync()` is a barrier, `lane_range(count)` splits work by index, `lane_sync_u64(&x, src)` broadcasts a value; no task queue.

## Odin mapping
- Static: package-level arrays, `Static_Handle_Map($N,...)`, `[dynamic; N]T` (fixed capacity, bounds checked, `append` fails when full), `small_array`, `[N]T` in a struct owned by the caller (`Storage($E,$C,...)` pattern).
- The series' allocators in `core`: `mem.Small_Stack` (loose stack) and `mem.Stack` (enforced LIFO), `mem.Rollback_Stack`, `mem.Buddy_Allocator`, `core:mem/tlsf` (free list in O(1)), `core:container/pool` (intrusive pool, stable pointers), `core:container/xar` (exponential array: element pointers stay valid as it grows), `core:mem/virtual` `reserve` / `commit` / `decommit` / `release` / `protect` / `map_file`.
- Allocators: `mem.Arena` over a caller buffer (`mem.arena_init`, `mem.arena_allocator`, `begin_arena_temp_memory`/`end_arena_temp_memory` marks), `mem.Stack`, `mem.Scratch`, `mem.Dynamic_Arena` (growing, resets), `core:mem/virtual` `Arena` (`arena_init_static(&a, reserved, commit)` reserve a large range and commit as used: the right tool for "big maximum, pay when used"; `arena_init_growing`, `arena_static_reset_to`, `arena_free_all`), `context.temp_allocator` as the frame arena (`free_all(context.temp_allocator)` once per frame/iteration).
- Pass allocators explicitly (`allocator := context.allocator` last parameter, `loc := #caller_location`); never use `context.allocator` inside hot or real-time paths. Take buffers/slices from the caller for libraries (no hidden allocations).
- An OS-level allocation can be skipped entirely for program-lifetime data (no `delete` at exit).
- Do not `delete` field by field when everything shares a lifetime: allocate from one arena and reset it.

## Review checklist (use when writing or reviewing code)
- [ ] Every allocation has a named lifetime and an owner arena/buffer; same lifetime shares an arena.
- [ ] No growth in hot paths / audio thread / per frame: fixed capacity, fail when full.
- [ ] No pointer into something that can move (resizable array, compacted array). Use index/handle with generation, or make it not move.
- [ ] No `malloc` per small object; no per-element `delete` loops where an arena reset would do.
- [ ] Deletes are marks, swap-backs or free-list pushes, not compaction, unless proven needed.
- [ ] No duplicated state that can drift (value + formatted string): derive on demand into a frame arena.
- [ ] Worst-case buffers are not embedded in each element (sparse pages stay resident): pack into a linear allocator.
- [ ] Sizes come from measurement at runtime when possible (file size, count pass) so allocations are exact.
- [ ] Each allocation is in one of the lifetime groups (permanent, transient, scratch) and its allocator is the simplest that fits that group.
- [ ] Big maximums are reserved, not committed; nothing assumes a 4096 byte page or that a failed commit is reported at once (Linux overcommits).

## Where this repository does it
Read one of these before writing something of the same kind: `immediate_ui` (caller `Storage`, handle map for widget state, `UiFormat` frame text arena), `scene_prefabs` (per scene arena, handle maps), `grid_collision_map` (`[dynamic; N]` + `unordered_remove`), `atlas_packer` (arena over a static buffer with temp marks), `binary_serialization` (caller buffers), `localization` (one count pass, one exact array, one packed character block).
