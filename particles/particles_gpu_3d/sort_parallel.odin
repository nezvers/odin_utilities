#+build !js
package gpu_particles

// The threads of ParticleSystemSort: a `thread_lanes.Pool` whose threads stay alive between frames (starting threads per frame costs about
// a millisecond on Windows). The web has none (sort_parallel_js.odin).

import "core:os"
import lanes "../../thread_lanes"

ParticleSortPool :: struct {
    pool: lanes.Pool,
}

// Starts the threads (one per core, at most SORT_LANES_MAX with the caller). Nil when there is one core or a thread could not be made: the
// sort then runs on the caller. The pool is on the heap because its threads hold its address; end it with ParticleSortPoolStop.
ParticleSortPoolStart :: proc(allocator := context.allocator) -> ^ParticleSortPool {
    size: int = min(max(1, os.get_processor_core_count()), SORT_LANES_MAX)
    if size == 1 {
        return nil
    }
    pool: ^ParticleSortPool = new(ParticleSortPool, allocator)
    if !lanes.PoolInit(&pool.pool, size) {
        free(pool, allocator)
        return nil
    }
    return pool
}

ParticleSortPoolStop :: proc(pool: ^ParticleSortPool, allocator := context.allocator) {
    if pool == nil {
        return
    }
    lanes.PoolFinit(&pool.pool)
    free(pool, allocator)
}

// The four steps of the sort, every lane through each of them before any goes on (the barrier); one lane sums the offsets
@(private)
sortRun :: proc(job: ^SortJob, pool: ^ParticleSortPool) {
    if pool == nil || job.s.high_water < SORT_PARALLEL_MIN {
        sortSerial(job)
        return
    }
    job.lanes = pool.pool.size
    lanes.PoolRun(&pool.pool, job.lanes, proc(lane: ^lanes.Lane, user: rawptr) {
        job: ^SortJob = (^SortJob)(user)
        l: int = lanes.LaneIndex(lane)
        sortDepths(job, l)
        lanes.LaneSync(lane)
        sortKeys(job, l)
        lanes.LaneSync(lane)
        if l == 0 { sortOffsets(job) }
        lanes.LaneSync(lane)
        sortScatter(job, l)
    }, rawptr(job))
}
