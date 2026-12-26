# Synchronised simulation: what to take from Cheetah, and whether it needs an ECS

Notes from reading PurrNet Cheetah (MIT; a C engine that runs one deterministic simulation on every machine, with server authority, client prediction and rollback, written for Unity, Godot, Unreal and the web). Read 2026-12-26 by headers, docs and the key functions of `session.c`, `net.c`, `delta.c`, `page.h`, `entity.h`, `table.h`, `heap.h`, `jobs.h`, `random.h`, `session_consensus.h`; about 15% of the 13 500 line `session.c` and none of its relay server (closed source). Numbers and names below are Cheetah's, they are not measured here.

## What it does, in short
- Server authoritative: the server owns the world and runs a fixed tick. Every client holds the whole world, runs the same simulation, guesses the other players' inputs as "same as last" and corrects when the server's frame disagrees (rollback). It is not lockstep. A "consensus" mode replaces the server by a relay that closes each tick with one agreed input set.
- The per tick message holds only inputs (delta coded against the slot's previous input) and a 64 bit hash of the world after the tick. The world itself travels only for a join, a reconnect or a desync.
- Inputs are sampled a few ticks early (input delay), each client packet repeats the last 3 inputs, and nothing is "reliable": every side says which ticks it holds (a 64 bit mask) and the other sends the gaps again; the server sends each tick in 2..8 copies chosen from the measured loss (aim: 1 in 100 000 lost).

## Is an ECS needed? No
What the simulation needs to be identical on every machine (all of it works on plain arrays of structs):
1. Numbers: strict IEEE rules (no FMA contraction, no fast math) with the library functions rewritten from `+ - * / sqrt`, or fixed point. Cheetah pins its own sin, cos, exp, log, pow against 398 high precision reference values on every target. NaN is turned into one bit pattern before hashing.
2. Random numbers stored in the state (PCG, 8 bytes), seeded from (match seed, tick, entity key, field), so a re-run tick draws the same numbers.
3. A fixed order: arrays and index loops, no pointer or hash order, a map that iterates in insertion order.
4. No clock, no pointers, no address in the state.
5. Cheap snapshot and restore for rollback, and a hash of the whole state for the desync check.

Only the last point looks like an ECS feature, and Cheetah solves it with copy on write pages: a snapshot is a table of page pointers with reference counts, a write copies one page, each page caches its hash. That pays for a world of many megabytes that mostly stays still, and it forces an entity to row indirection, holes instead of swap back, and a refcount on every write path. What the ECS buys in Cheetah is separate from determinism: dependency analysis to run systems on several threads with bit identical results (each task logs its structural changes, the logs are merged in one order), generic replication and per recipient deltas of any component type, run time type information for inspection, and scripts in C#/GDScript/C++ compiled to one runtime.

For this repository (fixed capacities, caller owned memory, 2 to 8 players, a game written once in Odin) none of that is needed:
- One `World` struct of fixed pools: arrays plus counts, no pointers, entities addressed by index + generation (`core:container/handle_map` `Static_Handle_Map`, skill `odin-handle-map`), free lists as indices, freeing at the tick boundary only.
- Snapshot ring: `N` copies of the struct in one preallocated block, `copy` is the snapshot, `copy` back is the restore. A 1 MB world and a ring of 16 ticks cost 16 MB and about 50 to 100 microseconds a tick for the copy. If a world outgrows that (about 4 MB and up), copy only dirty fixed size blocks (a dirty bit per block, block hash cached per block): the same win as copy on write pages, without reference counts, entity indirection or holes.
- Hash: per block hash, combined; the same blocks are the unit of the resync below.
- Systems are plain procs called in a fixed order; threads only if a measurement asks for them, then with Cheetah's rule (per task command logs, merged in one order).
- A debug mode that runs every tick twice from the same snapshot and compares the hashes finds non deterministic code at once; this replaces Cheetah's compiler, which refuses unsupported constructs before play.
Verdict: build a `World`, a `Snapshot` ring and a `StepWorld` rule, not an entity component system. Pool kinds that exist in the game (players, bullets, ...) are enough; the generic part (replication of any type) is a serialisation proc per pool, written once with `binary_serialization`.

Measured (`odin run peer_to_peer/tool/float_check`, hashes of the result bits; Windows x64 PC, Linux x86_64 on a Steam Deck and in WSL, `-o:none` to `-o:aggressive`, microarch native/nehalem/haswell/x86-64-v3): `f32` and `f64` `+ - * /`, `a*b+c` (no contraction happens), conversions, rounding, min/max and a vector step (normalise, dot, cross) are bit identical everywhere. `sqrt`, `tan`, `atan`, `asin`, `atan2`, `ln`, f32 `exp`, `mod` and f64 `atan2`/`ln` came out identical too, but they call the platform libm and nothing promises it. `sin`, `cos`, `pow` (f32 and f64) and f64 `exp` DIFFER between Windows and Linux. Odin's `core:math` is two kinds: `sin`, `cos`, `pow`, `exp` are LLVM intrinsics that call the platform libm (they differ), while `sincos`, `atan2`, `atan`, `ln` are written in Odin with only + - * / (Cephes, FreeBSD) and agree. So the simulation uses `math.sincos`, `math.atan2`, `math.ln`, `math.sqrt` and never `math.sin/cos/pow/exp`; the one missing piece, `exp` and `pow`, is `det_math/` (`DetExp`, `DetPow`), whose golden hash test covers all of them: equal on Windows, WSL Linux and the Deck at -o:none to -o:aggressive. `core:math/fixed` exists (+ - * / only, no trig, exp or ln) and is not needed while f32 arithmetic is bit identical. Not run yet: ARM64 (the QEMU tools are not installed here), wasm, the old ThinkPad; run `float_check` there when they exist and compare.

## Ideas worth taking, by value
Netcode (new library on top of `Link`, see TODO "Deterministic sync"):
1. Per tick: inputs plus world hash, repeated last inputs in every packet, a received-ticks bit mask in both directions, copies chosen from measured loss (our sample game already repeats inputs; the mask and the loss driven copy count are new). No sequence numbers or resend timers for this lane.
2. Input wait feedback instead of a clock exchange: the host tells each client how many 1/960 s early or late its input arrived, the client nudges its clock to keep about one frame of margin. Input delay grows by one tick when rollbacks get too expensive and shrinks after 2 s of quiet.
3. Rollback budget: measure the cost of replaying one tick; spend at most a fixed number of milliseconds per frame; a correct guess skips the re-simulation (compare hashes only); on a streak of misses replay the middle ticks on one scratch world.
4. Hash mismatch: the client asks for the world; the sender lists block hashes, the receiver answers which blocks it lacks, only those are sent (XOR against the base with a stride chosen by sampling, then zero run length coding). The same "needs" exchange also resumes a stale copy for a returning player.
5. Late join without trust in the donor: a checkpoint every 300 ticks, a rolling 32 byte hash chain over the closed ticks, the joiner checks each chunk against the agreed hash and replays the ticks since the checkpoint; a returning player that still holds a verified checkpoint claims it and replays from there.
6. A host's hello with fixed offsets for protocol version and game hash, so a mismatch gets a one line refusal, not a timeout (our `INVITE_VERSION` refuses, but without a reason sent back).

Other libraries:
7. `ai_messaging` files and bundles: the block hash "needs" exchange (idea 4) resumes an interrupted or stale transfer; hash per 16 KB block, send only what is missing.
8. `peer_to_peer` Link: forward error correction on the reliable channel (repair packets as GF(256) sums of earlier packets, sent in proportion to the loss the peer reports): a lost packet then costs no round trip on a lossy radio link. Medium work, measure with `tool/bench` first.
9. Host migration for a star group (`amsg` and the sample game): a room key that only the members know (from the pairing exchange), the first member that claims it becomes host, the old host is pinged for 3 s first, a finished room answers "ended" for a while. Our guests already search again after a lost host; the key makes the choice of the new host certain.
10. `binary_serialization`: a byte delta helper (same as base token, XOR with stride, zero run varints) for any snapshot, usable by 4.

Not taken: shards, chunks, ghost regions and interest management (for worlds of thousands of entities), ranked passes (they need a server), the scripting compilers, Cheetah's relay (we have DERP, Freenet and the mailbox).

## Where the two meet
Cheetah's "consensus" (a relay that orders inputs, every client holds the whole world, a late joiner gets a verified checkpoint) is the closest to a group of 2 to 8 members without a trusted host. In our star the host can play the relay: it orders the inputs of a tick, signs the hash chain, and any member can become the host (idea 9).
