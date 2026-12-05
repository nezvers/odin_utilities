// Memory and multi thread suites for the mock host (mock_host.odin). The host here is single threaded by default on purpose: `multiThread` calls
// the function once per thread index one after the other, which the standard allows (the function must work with any order and any
// number of real threads), is deterministic for tests and needs no allocation. `OfxMockThreadsParallel(true)` makes it run the indices on real
// threads (one is the caller), for a host that shows the speed of a plug-in (an editor): a plug-in must not depend on the other. The memory comes
// from a fixed arena: no hidden allocation. The suites have no host handle in their calls, so the state is per thread (`@(thread_local)`): tests of
// a package run side by side. The mutexes are the exception: a mutex made by one thread is locked by the threads it started, so the table is shared.
package openfx

import "base:runtime"
import "core:c"
import "core:mem"
import "core:sync"
import "core:testing"
import "core:thread"

OFX_MOCK_ARENA :: 64 * 1024
OFX_MOCK_MUTEXES :: 64                      // shared by all threads of the process
@(private="file") ARENA_ALIGN :: 16
@(private="file") HEAP_HEADER :: 64
@(private="file") HEAP_MARK :: 0x4F46_5848_4541_5021

OfxMockMutex :: struct {
    used: bool,                 // claimed (atomically: two threads may create at once)
    count: c.int,               // locks held, changed only while the lock is held
    lock: sync.Recursive_Mutex,
}

// What the plug-ins did with the suites, for a test or a demo to show.
OfxMockThreadStats :: struct {
    cpus:          c.uint,        // what multiThreadNumCPUs answers, 4 at the start
    multi_calls:   int,           // calls of multiThread
    last_threads:  c.uint,        // the thread count of the last call
    mutex_locks:   int,
    mutexes:       int,           // alive now
    allocations:   int,           // memoryAlloc calls
    live:          int,           // allocations not freed yet
    peak:          int,           // most bytes of the arena in use at once
}

@(private="file") mock_multi_thread: OfxMultiThreadSuiteV1
@(private="file") mock_memory: OfxMemorySuiteV1
@(private="file") mock_threads_ready: bool
@(private="file", thread_local) mock_stats: OfxMockThreadStats
@(private="file", thread_local) mock_stats_ready: bool
@(private="file", thread_local) mock_arena: [OFX_MOCK_ARENA]u8
@(private="file", thread_local) mock_arena_used: int
@(private="file", thread_local) mock_heap: bool
@(private="file") mock_mutexes: [OFX_MOCK_MUTEXES]OfxMockMutex
@(private="file", thread_local) mock_thread_index: c.uint
@(private="file", thread_local) mock_in_threads: bool
@(private="file", thread_local) mock_parallel: bool

// A host that has to give a plug-in real pictures (an editor) cannot work with an arena of 64 KB: with this on (per thread: a thread that renders turns it on too) every block comes from the
// heap and goes back to it by memoryFree, from any thread (a block has a header with a mark, so a free that is not ours is still told). Off at the start and after `OfxMockThreadsReset`,
// so the tests keep their "fail, never grow".
OfxMockMemoryUseHeap :: proc "contextless" (on: bool) {
    mock_heap = on
}

// The numbers of this thread's host: how many CPUs it offers. Back to the start: `OfxMockThreadsReset`.
OfxMockThreadsStats :: proc "contextless" () -> ^OfxMockThreadStats {
    mockThreadsInit()
    return &mock_stats
}

// `multiThread` runs its indices on real threads (the caller runs index 0) instead of one after the other. Per thread, off at the start and after `OfxMockThreadsReset`.
OfxMockThreadsParallel :: proc "contextless" (on: bool) {
    mock_parallel = on
}

OfxMockThreadsReset :: proc "contextless" () {
    mock_stats = {cpus = 4}
    mock_stats_ready = true
    mock_arena_used = 0
    mock_thread_index = 0
    mock_in_threads = false
    mock_heap = false
    mock_parallel = false
}

@(private="file")
mockThreadsInit :: proc "contextless" () {
    if !mock_stats_ready { OfxMockThreadsReset() }
}

mockThreadsFetch :: proc "contextless" (suiteName: cstring) -> rawptr {
    if !mock_threads_ready {
        mock_multi_thread.multiThread = mockMultiThread
        mock_multi_thread.multiThreadNumCPUs = mockNumCPUs
        mock_multi_thread.multiThreadIndex = mockThreadIndex
        mock_multi_thread.multiThreadIsSpawnedThread = mockIsSpawned
        mock_multi_thread.mutexCreate = mockMutexCreate
        mock_multi_thread.mutexDestroy = mockMutexDestroy
        mock_multi_thread.mutexLock = mockMutexLock
        mock_multi_thread.mutexUnLock = mockMutexUnlock
        mock_multi_thread.mutexTryLock = mockMutexTryLock
        mock_memory.memoryAlloc = mockMemoryAlloc
        mock_memory.memoryFree = mockMemoryFree
        mock_threads_ready = true
    }
    if suiteName == OFX_MULTI_THREAD_SUITE { return &mock_multi_thread }
    if suiteName == OFX_MEMORY_SUITE { return &mock_memory }
    return nil
}

OFX_MOCK_MAX_PARALLEL :: 64

@(private="file")
ParallelJob :: struct { func: OfxThreadFunctionV1, index, count: c.uint, arg: rawptr, heap: bool }

@(private="file")
parallelThread :: proc(t: ^thread.Thread) {
    job: ^ParallelJob = cast(^ParallelJob)t.data
    mock_in_threads = true
    mock_thread_index = job.index
    mock_heap = job.heap                                    // memory the function asks for is of the same kind as the caller's
    job.func(job.index, job.count, job.arg)
}

@(private="file")
mockMultiThread :: proc "c" (func: OfxThreadFunctionV1, nThreads: c.uint, customArg: rawptr) -> OfxStatus {
    mockThreadsInit()
    if mock_in_threads { return OFX_STAT_ERR_EXISTS }         // multiThread called from a function it started
    if func == nil || nThreads == 0 { return OFX_STAT_FAILED }
    mock_stats.multi_calls += 1
    mock_stats.last_threads = nThreads
    mock_in_threads = true
    if mock_parallel && nThreads > 1 && nThreads <= OFX_MOCK_MAX_PARALLEL {
        context = runtime.default_context()
        jobs: [OFX_MOCK_MAX_PARALLEL]ParallelJob
        workers: [OFX_MOCK_MAX_PARALLEL]^thread.Thread
        for i in 1 ..< nThreads {
            jobs[i] = {func = func, index = i, count = nThreads, arg = customArg, heap = mock_heap}
            workers[i] = thread.create(parallelThread)
            workers[i].data = &jobs[i]
            thread.start(workers[i])
        }
        mock_thread_index = 0
        func(0, nThreads, customArg)
        for i in 1 ..< nThreads {
            thread.join(workers[i])
            thread.destroy(workers[i])
        }
    } else {
        for i in 0 ..< nThreads {
            mock_thread_index = i
            func(i, nThreads, customArg)
        }
    }
    mock_thread_index = 0
    mock_in_threads = false
    return OFX_STAT_OK
}

@(private="file")
mockNumCPUs :: proc "c" (nCPUs: ^c.uint) -> OfxStatus {
    mockThreadsInit()
    nCPUs^ = mock_stats.cpus
    return OFX_STAT_OK
}

@(private="file")
mockThreadIndex :: proc "c" (threadIndex: ^c.uint) -> OfxStatus {
    threadIndex^ = mock_thread_index
    return OFX_STAT_OK
}

@(private="file")
mockIsSpawned :: proc "c" () -> c.int {
    return 1 if mock_in_threads else 0
}

@(private="file")
mockMutexCreate :: proc "c" (mutex: ^OfxMutexHandle, lockCount: c.int) -> OfxStatus {
    mockThreadsInit()
    for &m in mock_mutexes {
        if _, claimed := sync.atomic_compare_exchange_strong(&m.used, false, true); !claimed { continue }
        m.count = 0
        for _ in 0 ..< lockCount {
            sync.recursive_mutex_lock(&m.lock)
            m.count += 1
        }
        mutex^ = OfxMutexHandle(&m)
        mock_stats.mutexes += 1
        return OFX_STAT_OK
    }
    return OFX_STAT_ERR_MEMORY
}

@(private="file")
mockMutexOf :: proc "contextless" (handle: OfxMutexHandle) -> ^OfxMockMutex {
    for &m in mock_mutexes {
        if sync.atomic_load(&m.used) && rawptr(&m) == rawptr(handle) { return &m }
    }
    return nil
}

@(private="file")
mockMutexDestroy :: proc "c" (mutex: OfxMutexHandle) -> OfxStatus {
    m: ^OfxMockMutex = mockMutexOf(mutex)
    if m == nil { return OFX_STAT_ERR_BAD_HANDLE }
    for m.count > 0 {                                       // a mutex that is destroyed while held is let go
        m.count -= 1
        sync.recursive_mutex_unlock(&m.lock)
    }
    sync.atomic_store(&m.used, false)
    mock_stats.mutexes -= 1
    return OFX_STAT_OK
}

// A lock waits for the thread that holds the mutex; the same thread can lock again (the count says how often).
@(private="file")
mockMutexLock :: proc "c" (mutex: OfxMutexHandle) -> OfxStatus {
    m: ^OfxMockMutex = mockMutexOf(mutex)
    if m == nil { return OFX_STAT_ERR_BAD_HANDLE }
    sync.recursive_mutex_lock(&m.lock)
    m.count += 1
    mock_stats.mutex_locks += 1
    return OFX_STAT_OK
}

@(private="file")
mockMutexUnlock :: proc "c" (mutex: OfxMutexHandle) -> OfxStatus {
    m: ^OfxMockMutex = mockMutexOf(mutex)
    if m == nil { return OFX_STAT_ERR_BAD_HANDLE }
    if m.count <= 0 { return OFX_STAT_FAILED }               // not locked: the real mutex would be damaged
    m.count -= 1
    sync.recursive_mutex_unlock(&m.lock)
    return OFX_STAT_OK
}

// A try lock fails while somebody holds the mutex, the caller too (the count is above 0), like the single threaded host always did.
@(private="file")
mockMutexTryLock :: proc "c" (mutex: OfxMutexHandle) -> OfxStatus {
    m: ^OfxMockMutex = mockMutexOf(mutex)
    if m == nil { return OFX_STAT_ERR_BAD_HANDLE }
    if !sync.recursive_mutex_try_lock(&m.lock) { return OFX_STAT_FAILED }
    if m.count > 0 {
        sync.recursive_mutex_unlock(&m.lock)
        return OFX_STAT_FAILED
    }
    m.count += 1
    mock_stats.mutex_locks += 1
    return OFX_STAT_OK
}

// A bump allocator: it fails when the arena is full, and starts again at the beginning when everything was freed.
@(private="file")
mockMemoryAlloc :: proc "c" (handle: rawptr, nBytes: c.size_t, allocatedData: ^rawptr) -> OfxStatus {
    mockThreadsInit()
    if mock_heap {
        context = runtime.default_context()
        block, error := mem.alloc(int(nBytes) + HEAP_HEADER, HEAP_HEADER)
        if error != nil || block == nil { return OFX_STAT_ERR_MEMORY }
        (^u64)(block)^ = HEAP_MARK
        allocatedData^ = rawptr(uintptr(block) + HEAP_HEADER)
        mock_stats.allocations += 1
        return OFX_STAT_OK
    }
    base: uintptr = uintptr(&mock_arena[0])        // aligned by address: the array itself is not
    start: int = int(((base + uintptr(mock_arena_used) + ARENA_ALIGN - 1) &~ (ARENA_ALIGN - 1)) - base)
    if nBytes > OFX_MOCK_ARENA || start + int(nBytes) > OFX_MOCK_ARENA { return OFX_STAT_ERR_MEMORY }
    mock_arena_used = start + int(nBytes)
    allocatedData^ = &mock_arena[start]
    mock_stats.allocations += 1
    mock_stats.live += 1
    mock_stats.peak = max(mock_stats.peak, mock_arena_used)
    return OFX_STAT_OK
}

@(private="file")
mockMemoryFree :: proc "c" (allocatedData: rawptr) -> OfxStatus {
    if allocatedData == nil { return OFX_STAT_OK }
    low, high: uintptr = uintptr(&mock_arena[0]), uintptr(&mock_arena[OFX_MOCK_ARENA - 1])
    if (uintptr(allocatedData) < low || uintptr(allocatedData) > high) && mock_heap {
        block: rawptr = rawptr(uintptr(allocatedData) - HEAP_HEADER)
        if (^u64)(block)^ != HEAP_MARK { return OFX_STAT_ERR_BAD_HANDLE }
        context = runtime.default_context()
        (^u64)(block)^ = 0
        mem.free(block)
        return OFX_STAT_OK
    }
    if uintptr(allocatedData) < low || uintptr(allocatedData) > high || mock_stats.live == 0 { return OFX_STAT_ERR_BAD_HANDLE }
    mock_stats.live -= 1
    if mock_stats.live == 0 { mock_arena_used = 0 }
    return OFX_STAT_OK
}

// ---- tests

@(private="file")
SumJob :: struct { sums: [4]int, seen: [4]bool, mutex: OfxMutexHandle, suite: ^OfxMultiThreadSuiteV1 }

@(private="file")
sumThread :: proc "c" (index: c.uint, max: c.uint, arg: rawptr) {
    job: ^SumJob = cast(^SumJob)arg
    job.sums[index] = int(index) * 10
    job.seen[index] = true
    job.suite.mutexLock(job.mutex)
    job.suite.mutexUnLock(job.mutex)
}

@(test)
test_the_mock_memory_and_thread_suites_work_the_way_the_standard_says :: proc(t: ^testing.T) {
    OfxMockThreadsReset()
    memory: ^OfxMemorySuiteV1 = cast(^OfxMemorySuiteV1)mockThreadsFetch(OFX_MEMORY_SUITE)
    threads: ^OfxMultiThreadSuiteV1 = cast(^OfxMultiThreadSuiteV1)mockThreadsFetch(OFX_MULTI_THREAD_SUITE)
    testing.expect(t, memory != nil && threads != nil)
    if memory == nil || threads == nil { return }
    stats: ^OfxMockThreadStats = OfxMockThreadsStats()

    first, second: rawptr
    testing.expect_value(t, memory.memoryAlloc(nil, 100, &first), OFX_STAT_OK)
    testing.expect_value(t, memory.memoryAlloc(nil, 1, &second), OFX_STAT_OK)
    testing.expect(t, uintptr(first) % ARENA_ALIGN == 0 && uintptr(second) % ARENA_ALIGN == 0)
    testing.expect(t, uintptr(second) >= uintptr(first) + 100)
    testing.expect_value(t, stats.live, 2)
    big: rawptr
    testing.expect_value(t, memory.memoryAlloc(nil, OFX_MOCK_ARENA, &big), OFX_STAT_ERR_MEMORY)       // fail, never grow
    testing.expect_value(t, memory.memoryFree(&stats), OFX_STAT_ERR_BAD_HANDLE)                       // not ours
    testing.expect_value(t, memory.memoryFree(first), OFX_STAT_OK)
    testing.expect_value(t, memory.memoryFree(second), OFX_STAT_OK)
    testing.expect_value(t, stats.live, 0)
    again: rawptr
    testing.expect_value(t, memory.memoryAlloc(nil, 8, &again), OFX_STAT_OK)
    testing.expect(t, again == first)                      // everything was freed: the arena starts over
    testing.expect_value(t, memory.memoryFree(again), OFX_STAT_OK)

    cpus: c.uint
    testing.expect_value(t, threads.multiThreadNumCPUs(&cpus), OFX_STAT_OK)
    testing.expect_value(t, cpus, 4)
    job: SumJob = {suite = threads}
    testing.expect_value(t, threads.mutexCreate(&job.mutex, 0), OFX_STAT_OK)
    testing.expect_value(t, threads.multiThread(sumThread, 4, &job), OFX_STAT_OK)
    testing.expect_value(t, job.sums, [4]int{0, 10, 20, 30})
    testing.expect_value(t, job.seen, [4]bool{true, true, true, true})
    testing.expect_value(t, stats.mutex_locks, 4)
    testing.expect_value(t, stats.last_threads, 4)
    testing.expect_value(t, threads.multiThread(sumThread, 0, &job), OFX_STAT_FAILED)
    testing.expect_value(t, threads.multiThreadIsSpawnedThread(), 0)
    index: c.uint = 9
    testing.expect_value(t, threads.multiThreadIndex(&index), OFX_STAT_OK)
    testing.expect_value(t, index, 0)                      // not in a spawned thread
    testing.expect_value(t, threads.mutexTryLock(job.mutex), OFX_STAT_OK)
    testing.expect_value(t, threads.mutexTryLock(job.mutex), OFX_STAT_FAILED)         // somebody holds it
    testing.expect_value(t, threads.mutexUnLock(job.mutex), OFX_STAT_OK)
    testing.expect_value(t, threads.mutexDestroy(job.mutex), OFX_STAT_OK)
    testing.expect_value(t, threads.mutexDestroy(job.mutex), OFX_STAT_ERR_BAD_HANDLE)
    testing.expect_value(t, stats.mutexes, 0)
}

@(private="file")
HeapJob :: struct { memory: ^OfxMemorySuiteV1, block: rawptr, status: OfxStatus }

@(private="file")
heapFreeThread :: proc(t: ^thread.Thread) {
    job: ^HeapJob = cast(^HeapJob)t.data
    OfxMockMemoryUseHeap(true)                              // the setting is per thread
    job.status = job.memory.memoryFree(job.block)
}

@(test)
test_the_heap_mode_gives_blocks_of_any_size_that_any_thread_can_free :: proc(t: ^testing.T) {
    OfxMockThreadsReset()
    memory: ^OfxMemorySuiteV1 = cast(^OfxMemorySuiteV1)mockThreadsFetch(OFX_MEMORY_SUITE)
    testing.expect(t, memory != nil)
    if memory == nil { return }
    OfxMockMemoryUseHeap(true)
    big: rawptr
    testing.expect_value(t, memory.memoryAlloc(nil, 4 * OFX_MOCK_ARENA, &big), OFX_STAT_OK)          // more than the arena has
    testing.expect(t, big != nil && uintptr(big) % 64 == 0)
    (cast([^]u8)big)[4 * OFX_MOCK_ARENA - 1] = 7
    stack_value: int
    testing.expect_value(t, memory.memoryFree(&stack_value), OFX_STAT_ERR_BAD_HANDLE)               // not ours, still told
    job: HeapJob = {memory = memory, block = big}
    worker: ^thread.Thread = thread.create(heapFreeThread)
    worker.data = &job
    thread.start(worker)
    thread.join(worker)
    thread.destroy(worker)
    testing.expect_value(t, job.status, OFX_STAT_OK)                                                  // another thread gave it back
    OfxMockThreadsReset()
    testing.expect_value(t, memory.memoryAlloc(nil, 4 * OFX_MOCK_ARENA, &big), OFX_STAT_ERR_MEMORY)   // off again: fail, never grow
}

@(private="file")
ParallelProbe :: struct { suite: ^OfxMultiThreadSuiteV1, mutex: OfxMutexHandle, total: int, seen: [8]bool, ids: [8]int, spawned: [8]bool, indices: [8]c.uint }

@(private="file")
parallelProbe :: proc "c" (index: c.uint, count: c.uint, arg: rawptr) {
    probe: ^ParallelProbe = cast(^ParallelProbe)arg
    probe.seen[index] = true
    probe.ids[index] = sync.current_thread_id()
    probe.suite.multiThreadIndex(&probe.indices[index])
    probe.spawned[index] = probe.suite.multiThreadIsSpawnedThread() != 0
    for _ in 0 ..< 1000 {                                   // a counter that is only right when the mutex holds the others out
        probe.suite.mutexLock(probe.mutex)
        probe.total += 1
        probe.suite.mutexUnLock(probe.mutex)
    }
}

@(test)
test_the_parallel_mode_runs_the_indices_on_real_threads_and_the_mutex_holds_them_out :: proc(t: ^testing.T) {
    OfxMockThreadsReset()
    suite: ^OfxMultiThreadSuiteV1 = cast(^OfxMultiThreadSuiteV1)mockThreadsFetch(OFX_MULTI_THREAD_SUITE)
    testing.expect(t, suite != nil)
    if suite == nil { return }
    probe: ParallelProbe = {suite = suite}
    testing.expect_value(t, suite.mutexCreate(&probe.mutex, 0), OFX_STAT_OK)
    OfxMockThreadsParallel(true)
    testing.expect_value(t, suite.multiThread(parallelProbe, 8, &probe), OFX_STAT_OK)
    OfxMockThreadsParallel(false)
    testing.expect_value(t, probe.total, 8000)
    threads_seen: int
    for i in 0 ..< 8 {
        testing.expect(t, probe.seen[i] && probe.spawned[i] && probe.indices[i] == c.uint(i), "every index ran, spawned, with its own number")
        same: bool
        for j in 0 ..< i { if probe.ids[j] == probe.ids[i] { same = true } }
        if !same { threads_seen += 1 }
    }
    testing.expect_value(t, threads_seen, 8)                    // eight threads (the caller is one of them)
    testing.expect_value(t, suite.mutexDestroy(probe.mutex), OFX_STAT_OK)
    testing.expect_value(t, suite.mutexUnLock(probe.mutex), OFX_STAT_ERR_BAD_HANDLE)
}
