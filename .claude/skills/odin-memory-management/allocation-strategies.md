# Allocation strategies: the allocators and virtual memory in detail

Source: Ginger Bill (author of Odin), "Memory Allocation Strategies", 8 parts, https://www.gingerbill.org/series/memory-allocation-strategies/
(parts 1-4 2019, 5-6 2021, 7-8 2026-12-11). The articles' code is C; the Odin column says what `core` has for each one.
Read this when choosing or writing an allocator, when an alignment or header formula matters, or when using virtual memory directly.

| Part | Allocator | Frees | Odin |
|---|---|---|---|
| 2 | linear / arena | nothing one by one: all at once, or back to a savepoint | `mem.Arena` + `mem.begin_arena_temp_memory` / `end_arena_temp_memory`; `virtual.Arena` + `arena_temp_begin` / `arena_temp_end` |
| 3 | stack (LIFO) | the last block (and in the loose form everything after a block) | `mem.Small_Stack` (loose, padding header), `mem.Stack` (enforced LIFO), `mem.Rollback_Stack` |
| 4 | pool | any chunk of the one size, any order | `core:container/pool` (intrusive link, stable pointers, virtual arena), `handle_map` for handles |
| 5 | free list | any block, any order, coalesced | `core:mem/tlsf` (two level segregated fit: O(1) instead of a list walk) |
| 6 | buddy | any block, power of two sizes | `mem.Buddy_Allocator` |
| 7, 8 | virtual memory | pages: reserve, commit, decommit, release | `core:mem/virtual` (`reserve`, `commit`, `decommit`, `release`, `protect`, `map_file`), `core:container/xar` |

## Part 1: thinking about memory
- No stack versus heap: a process has one linear virtual address space that you split into regions as you like.
- Every allocation has three properties: **size, lifetime, usage**. His rough share (varies by domain): size and lifetime known ~95 %, size unknown + lifetime known ~4 % (realloc style growth), size known + lifetime unknown ~1 % (reference counting or ownership), both unknown <1 % (garbage collection: "ought to try and avoid these situations").
- **Lifetime generations**: permanent (until exit), transient (a cycle: a frame, an update), scratch / temporary (allocate and forget: building a log line). "Memory within these generations usually gets allocated and freed at the same time (born, live, and die together)." The hierarchy is loose: pseudo permanent data may live in a transient allocator; what counts is usage against lifetime.
- "You know much more about your program than the compiler could ever know." Ownership semantics look at single objects instead of systems and tie ownership to lifetime, "which are not necessarily linked".

## Alignment (every allocator below)
- Power of two test: `(x & (x - 1)) == 0`.
- Align forward: `modulo = p & (a - 1); if modulo != 0 { p += a - modulo }` (same as `(p + a - 1) & ~(a - 1)`).
- Default alignment `2 * size_of(rawptr)`.
- Padding with a header in front of the block: `padding = (a - modulo) if modulo != 0 else 0`; when `padding < header_size`: `needed = header_size - padding; padding += a * ceil(needed / a)`. The header sits right before the returned pointer, `padding` bytes after the old offset.

## Part 2: linear / arena
- State `{buf, buf_len, prev_offset, curr_offset}`; the caller gives the backing memory (a static array, or one OS allocation).
- Alloc: align `buf + curr_offset`, turn it back into an offset, check `offset + size <= buf_len`, set `prev_offset = offset`, `curr_offset = offset + size`, zero the block. O(1).
- Free: nothing. Resize: in place when the block is the last one (`ptr == buf + prev_offset`), else allocate anew and copy (the old block stays dead space).
- Free all: both offsets to 0, "very useful for when you want to reset on a per cycle/frame basis".
- Savepoint `{arena, prev_offset, curr_offset}`: begin copies the offsets, end puts them back: scoped scratch without a second allocator.

## Part 3: stack
- "Stack" means LIFO order, not the call stack. Three header kinds: padding to the previous offset (loose / small stack), the previous offset (enforced LIFO), the size (rarely needed).
- Loose stack: a one byte `padding` header caps the alignment at 128 (`2^(8 * size_of(padding) - 1)`; widen the type for more). Free of a block winds the offset back to before it, so it frees everything allocated after it too, and a pointer past the offset (a double free) is ignored.
- Enforced LIFO: header `{prev_offset, padding}`, the stack keeps `prev_offset`; a free whose block is not the last asserts ("Out of order stack allocator free").
- His advice: unless LIFO must be enforced, "I would personally recommend using an arena allocator with the Temp_Arena_Memory construct instead." A stack fits RAII style construct / destruct pairs.
- Double ended stack: one end grows up, the other down, in one buffer (two lifetimes, no fragmentation while they do not meet).

## Part 4: pool
- State `{buf, buf_len, chunk_size, head}`. The free list lives in the free chunks themselves (`next` at the start of each), no second array.
- Init: align `buf` forward to the chunk alignment once (every chunk then shares it), round `chunk_size` up to it, require `chunk_size >= size_of(node)`, push every chunk. Alloc pops and zeroes, free pushes: both O(1); free all rebuilds the list (O(chunks)).
- No double free or misaligned pointer check in the plain form: add them in debug builds.
- "Pool allocators are usually used to allocate groups of 'things' at once which share the same lifetime." (entities, particles, nodes)

## Part 5: free list
- General purpose (any size, any order), slower than the ones above. Header `{block_size, padding}` before the data; a free node `{next, block_size}` in the free memory; minimum size `size_of(node)`, minimum alignment 8, sizes rounded to 8.
- Alloc: find first or best fit for `size + padding` (O(n) in free blocks), split when the rest can hold a node, write the header at `node + padding - size_of(header)`.
- Free: read the header first (the node overwrites it), insert in address order (O(n)), coalesce with the next and the previous block when they touch.
- Better: a red-black tree (O(log n) best fit) plus an address sorted doubly linked list (O(1) coalescing). Real mallocs combine several strategies.

## Part 6: buddy
- Blocks of power of two sizes, header `{size, is_free}` inline at the block start, next block = block + size, a tail sentinel. Size and alignment are powers of two, one alignment for every block (at least the header's size).
- Size needed: the smallest power of two `>= size + alignment` (the header takes the first `alignment` bytes). Alloc: the smallest free block that fits, split in halves until it fits; if none, coalesce everything and search again (O(n)).
- Buddy test: `((block - head) & block.size) == 0` means the left buddy; merge two free buddies of the same size, repeat.
- Free: mark free (O(1)); coalescing can wait. Less external fragmentation than a free list, but "an allocation can take up to twice the memory it needs".

## Part 7: virtual memory
- Each process has its own address space (about 128 TiB usable on AMD64); the MMU maps pages to frames through page tables (four levels of 9 bits on AMD64, permissions at each level), the TLB caches the walks, a miss or a forbidden access is a page fault. Huge pages: 2 MiB or 1 GiB.
- **Never assume a 4096 byte page**: AMD64 4 KiB, Apple silicon 16 KiB, ARM64 Linux chosen by the kernel. Ask the system (`GetSystemInfo`, `sysconf(_SC_PAGESIZE)`); Windows reserves in 64 KiB granularity.
- A page goes reserved (addresses only) -> committed (promised) -> resident (on first touch, zeroed: a minor fault; a page read back from disk is a major fault). Working set / resident set size = the pages in RAM.
- "The biggest difference between operating systems is what commit actually means." Windows: commit counts against RAM + page files, no overcommit, a failed commit is an error you can check. Linux: overcommits by default; failure comes later as an out of memory kill, maybe of another process. macOS: no commit step.
- Calls: Windows `VirtualAlloc(MEM_RESERVE, PAGE_NOACCESS)`, `VirtualAlloc(MEM_COMMIT, PAGE_READWRITE)`, `VirtualFree(MEM_DECOMMIT)`, `VirtualFree(0, MEM_RELEASE)` (all or nothing, unless placeholders, `VirtualAlloc2`). Linux `mmap(PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE)`, commit `mprotect(READ | WRITE)`, decommit `mmap(MAP_FIXED)` over it (`mprotect(PROT_NONE)` keeps the pages; `madvise(MADV_DONTNEED)` gives them back but still counts under strict overcommit), release `munmap` (any part).

## Part 8: virtual memory in practice
- On Odin: `core:mem/virtual` has the same five operations with the rounding built in, "not necessarily the best wrappers I would actually recommend using". Wrap them as `reserve`, `commit`, `decommit`, `release`, `protect` plus the page size and granularity; round with `(size + page - 1) & ~(page - 1)`.
- **Growing arena**: reserve the upper bound once, commit in steps (he takes 1 MiB: a commit per allocation is too many system calls, committing all wastes commit charge on Windows), no memset (fresh pages are zero). Reset = decommit everything and set the offsets to 0 (only a real decommit guarantees zeros: `MEM_RESET` on Windows and `MADV_DONTNEED` on macOS do not).
- "Try to make the zero value useful" (a goal, not a rule): zeroed pages then are ready to use data.
- **Stable addresses**: a dynamic array that reserves its maximum and commits as it grows never moves; pools hand out index + generation handles; the exponential array (`xar`: chunks that double, a bit operation finds the chunk) keeps element pointers valid.
- **Sparse tables**: reserve a slot for every 32 bit id and let the first write commit the page (Linux and macOS; Windows needs a page bitmap checked before reads, an untouched read faults there). Good for clustered ids, bad for hashed ones.
- **Guard pages**: reserve data + one page, commit the data, return the block so it ends at the page boundary: an overrun faults at once (a debug allocator).
- **Fixed address** (debug builds only): the whole program state in one block at the same address, so saving is a write and loading a read (`MAP_FIXED_NOREPLACE`, check the address; fights ASLR).
- **Memory mapped files** (`virtual.map_file`): no read calls, the first touch faults a page in; store offsets, not pointers, in the file; an I/O error arrives as SIGBUS / EXCEPTION_IN_PAGE_ERROR at the access. Shared memory between processes the same way, offsets and atomics.
- **Double mapped ring buffer**: map the same memory twice side by side (`memfd_create` / `shm_open`, Windows placeholders + `MapViewOfFile3`); a write past the end lands at the start, so no wrap code (size a page multiple; 64 KiB on Windows).
- **Growing without copying**: `mremap(MREMAP_MAYMOVE)` moves pages, not bytes (the address changes, unlike a reserved arena).
- Costs: the first touch of a page traps to the kernel (pre-fault with `MAP_POPULATE` or a touch loop when latency matters); a big working set means TLB misses (huge pages help); the real limits are commit charge and page tables.
- The point of all of it: reserve far more than you need, commit only what you use.
