#+build js
package gpu_particles

// The browser has no threads here: the same calls, the sort on the caller (see sort_parallel.odin)
ParticleSortPool :: struct {}

ParticleSortPoolStart :: proc(allocator := context.allocator) -> ^ParticleSortPool {
    return nil
}

ParticleSortPoolStop :: proc(pool: ^ParticleSortPool, allocator := context.allocator) {}

@(private)
sortRun :: proc(job: ^SortJob, pool: ^ParticleSortPool) {
    sortSerial(job)
}
