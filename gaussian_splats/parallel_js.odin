#+build js
package splats

// The browser has no threads here: the same call, on the calling thread (see parallel.odin)
ParallelRange :: proc(count: int, body: proc(first, last: int, user: rawptr), user: rawptr) {
    body(0, count, user)
}
