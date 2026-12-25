#+build js
package splats

// The browser has no threads here: the same calls, on the calling thread (see parallel.odin)
ParallelPool :: struct {}

ParallelStart :: proc() -> ^ParallelPool {
    return nil
}

ParallelStop :: proc(pool: ^ParallelPool) {}

ParallelRange :: proc(pool: ^ParallelPool, count: int, body: proc(first, last: int, user: rawptr), user: rawptr) {
    body(0, count, user)
}

ParallelRangeMin :: proc(pool: ^ParallelPool, count, minimum: int, body: proc(first, last: int, user: rawptr), user: rawptr) {
    body(0, count, user)
}
