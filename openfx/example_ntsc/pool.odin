#+build !js
package ntsc

import "core:sync"
import "core:testing"
import "core:thread"

// A pool of threads that stay: the effect is about 25 banded stages a frame and a runner that makes and joins threads for each of them pays that cost 25 times a frame (a few hundred
// microseconds each), which is what keeps the speed up at 8 threads below x3. A program that renders frame after frame (a game, a video job) makes one pool at the start and hands `PoolRunner`
// to every `EffectRun`. The picture is the same as with any other runner.
//   pool: ntsc.Pool
//   ntsc.PoolInit(&pool, 8)             // 8 parts: this thread and 7 that wait for work
//   defer ntsc.PoolDestroy(&pool)
//   ntsc.EffectRun(&workspace, &settings, field, frame, {1, 1}, ntsc.PoolRunner(&pool))
// One caller at a time: the runner of a pool is not for two threads that render together.

POOL_MAX :: 64          // parts, this thread included

PoolWorker :: struct {
    pool: ^Pool,
    index: int,
}

Pool :: struct {
    threads: [POOL_MAX]^thread.Thread,
    workers: [POOL_MAX]PoolWorker,
    starts: [POOL_MAX]sync.Sema,
    done: sync.Sema,
    count: int,                 // parts that are in the pool: threads + this one
    quit: bool,
    job_body: proc(part, parts: int, arg: rawptr),
    job_arg: rawptr,
    job_parts: int,
}

// `parts` bands at the same time (at least 1, at most POOL_MAX): parts - 1 threads are made, once
PoolInit :: proc(pool: ^Pool, parts: int) {
    pool.count = clamp(parts, 1, POOL_MAX)
    pool.quit = false
    for index in 1 ..< pool.count {
        pool.workers[index] = {pool, index}
        pool.threads[index] = thread.create(poolWorkerMain)
        pool.threads[index].data = &pool.workers[index]
        thread.start(pool.threads[index])
    }
}

// The threads stop and are joined
PoolDestroy :: proc(pool: ^Pool) {
    sync.atomic_store(&pool.quit, true)
    for index in 1 ..< pool.count {
        sync.sema_post(&pool.starts[index])
        thread.join(pool.threads[index])
        thread.destroy(pool.threads[index])
        pool.threads[index] = nil
    }
    pool.count = 0
}

PoolRunner :: proc(pool: ^Pool) -> Runner {
    return {user = pool, parts = pool.count, run = poolRun}
}

@(private="file")
poolWorkerMain :: proc(t: ^thread.Thread) {
    worker: ^PoolWorker = cast(^PoolWorker)t.data
    pool: ^Pool = worker.pool
    for {
        sync.sema_wait(&pool.starts[worker.index])
        if sync.atomic_load(&pool.quit) { return }
        pool.job_body(worker.index, pool.job_parts, pool.job_arg)
        sync.sema_post(&pool.done)
    }
}

// Part 0 runs here, the others on the threads of the pool; returns when all are done. More parts than the pool has are cut to what it has (a part is a band: the picture does not depend on how many).
@(private="file")
poolRun :: proc(user: rawptr, parts: int, body: proc(part, parts: int, arg: rawptr), arg: rawptr) {
    pool: ^Pool = cast(^Pool)user
    n: int = clamp(min(parts, pool.count), 1, POOL_MAX)
    pool.job_body, pool.job_arg, pool.job_parts = body, arg, n
    for index in 1 ..< n { sync.sema_post(&pool.starts[index]) }
    body(0, n, arg)
    for _ in 1 ..< n { sync.sema_wait(&pool.done) }
}

// -----------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(test)
test_a_pool_gives_the_picture_of_one_thread_and_serves_many_frames :: proc(t: ^testing.T) {
    width, height :: 40, 19
    settings: Settings = SettingsDefault()
    settings.chroma_demodulation = .TWO_LINE_COMB
    render :: proc(settings: ^Settings, runner: Runner, frame: int) -> (result: [width * height]f32) {
        storage: [4 * width * height]f32
        workspace: Workspace = WorkspaceMake(storage[:], width, height)
        row: [width * 4]f32
        for y in 0 ..< height {
            for x in 0 ..< width { row[4 * x], row[4 * x + 1], row[4 * x + 2], row[4 * x + 3] = f32(x) / width, f32(y) / height, f32((x * y) % 7) / 7, 1 }
            FieldLoadRow(&workspace, .BOTH, y, row[:])
        }
        EffectRun(&workspace, settings, .BOTH, frame, {1, 1}, runner)
        for y in 0 ..< height {
            FieldStoreRow(&workspace, y, row[:])
            for x in 0 ..< width { result[y * width + x] = row[4 * x] + 2 * row[4 * x + 1] + 3 * row[4 * x + 2] }
        }
        return
    }
    for parts in ([?]int{1, 2, 5, 8}) {
        pool: Pool
        PoolInit(&pool, parts)
        for frame in 0 ..< 4 {                                  // the same threads for every frame
            expected: [width * height]f32 = render(&settings, {}, frame)
            got: [width * height]f32 = render(&settings, PoolRunner(&pool), frame)
            testing.expectf(t, got == expected, "a pool of %d parts differs from one thread on frame %d", parts, frame)
        }
        PoolDestroy(&pool)
    }
}
