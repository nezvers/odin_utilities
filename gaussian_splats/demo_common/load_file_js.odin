#+build js
package demo_common

import "base:runtime"

// A page has no files (a file dropped on it is not seen either); a file of the server is read in ranges through splat_stream.js, which answers
// "not yet" until the pages it needs have arrived (a fetch cannot be waited for inside a frame).
foreign import splat_stream_js "splat_stream"

@(default_calling_convention = "contextless")
foreign splat_stream_js {
    splat_stream_open :: proc(url: string) -> i32 ---
    splat_stream_read :: proc(handle: i32, offset: f64, out: []u8) -> i32 --- // 1 copied, 0 not yet, -1 failed
    splat_stream_close :: proc(handle: i32) ---
    splat_stream_autostart :: proc() -> i32 --- // 1 once after the page asked for the streamed file
    splat_stream_settled :: proc() ---
    splat_stream_first_picture :: proc() ---    // the demo drew its first picture of the streamed file (a page check times it)
}

readFile :: proc(path: string, allocator: runtime.Allocator) -> (bytes: []u8, ok: bool) {
    return nil, false
}

// Nothing is asked of the server here: a file that is not there shows as a failed first read.
openRange :: proc(path: string) -> (handle: rawptr, ok: bool) {
    return rawptr(uintptr(splat_stream_open(path))), true
}

range_pending: bool

readRange :: proc(handle: rawptr, offset: u64, out: []u8) -> bool {
    status: i32 = splat_stream_read(i32(uintptr(handle)), f64(offset), out)
    range_pending = status == 0
    return status == 1
}

// True when the last readRange failed only because the data is not there yet
rangePending :: proc() -> bool {
    return range_pending
}

// True once when the page that hosts the demo asked for the streamed file (the scene list needs a pointer, a check of the page does not)
streamRequested :: proc() -> bool {
    return splat_stream_autostart() == 1
}

// The first picture of the streamed file is ready: a page check reads when (nothing on a window program)
streamFirstPicture :: proc() {
    splat_stream_first_picture()
}

// Every chunk of the view is resident in full
streamSettled :: proc() {
    splat_stream_settled()
}

closeRange :: proc(handle: rawptr) {
    splat_stream_close(i32(uintptr(handle)))
}
