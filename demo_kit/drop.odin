package demo_kit

// Files dropped on the window from the file manager of the operating system. A backend that can receive them (raylib, Karl2D on Windows) pushes the path of each into the
// queue of the backend; a demo takes them out with `DropTake`. A backend that cannot (the web page, Linux in Karl2D) never pushes, a script (or a test) can with `DropPush`.
// Fixed storage: when the queue is full the newest path is lost.

DROP_CAPACITY :: 8
DROP_PATH_MAX :: 1024

DropQueue :: struct {
    paths: [DROP_CAPACITY][DROP_PATH_MAX]u8,
    lengths: [DROP_CAPACITY]u16,
    first: u8,
    count: u8,
}

// Says if the backend takes files that are dropped on its window (what a demo may tell the user)
DropSupported :: proc(backend: ^Backend) -> bool {
    return backend.drop_supported
}

// A file arrived. False when the queue is full or the path is too long
DropPush :: proc(backend: ^Backend, path: string) -> bool {
    queue: ^DropQueue = &backend.drops
    if int(queue.count) >= DROP_CAPACITY || len(path) == 0 || len(path) > DROP_PATH_MAX { return false }
    slot: int = (int(queue.first) + int(queue.count)) % DROP_CAPACITY
    copy(queue.paths[slot][:], path)
    queue.lengths[slot] = u16(len(path))
    queue.count += 1
    return true
}

// The oldest dropped path, copied into `buffer` (the result points into it); "" when nothing was dropped
DropTake :: proc(ctx: ^Context, buffer: []u8) -> string {
    queue: ^DropQueue = &ctx.backend.drops
    if queue.count == 0 { return "" }
    slot: int = int(queue.first)
    length: int = min(int(queue.lengths[slot]), len(buffer))
    copy(buffer[:length], queue.paths[slot][:length])
    queue.first = u8((slot + 1) % DROP_CAPACITY)
    queue.count -= 1
    return string(buffer[:length])
}
