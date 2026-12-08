package spacetimedb

// Gzip frames. The server compresses a frame only when the client asked (`compression=Gzip` in the URL, which the connection does when `ConnectionConfig.inflate` has memory) and only when it is big, so
// most frames still arrive with the byte 0. Brotli is not in the Odin core: it is never asked for.

import "core:compress/deflate"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:testing"

// Inflates a frame whose compression byte is gzip into the memory of `arena` (made with `mem.arena_init` over the caller's buffer, `free_all(mem.arena_allocator(arena))` before every frame): the result
// lives until the arena is cleared. `ok` is false when the frame is not gzip, the data are damaged (the CRC is checked) or the arena is too small for the message: give it room for the biggest one.
ServerFrameInflate :: proc(frame: []u8, arena: ^mem.Arena) -> (body: []u8, ok: bool) {
    if len(frame) < 1 + 4 || frame[0] != COMPRESSION_GZIP { return nil, false }
    data: []u8 = frame[1:]
    // the last four bytes of a gzip member are the size of what it holds: it lets the output be made once. It is only a hint from the network: the arena bounds it.
    size: int = int(u32(data[len(data) - 4]) | u32(data[len(data) - 3]) << 8 | u32(data[len(data) - 2]) << 16 | u32(data[len(data) - 1]) << 24)
    if size > len(arena.data) { return nil, false }
    allocator: mem.Allocator = mem.arena_allocator(arena)
    output: [dynamic]u8
    output.allocator = allocator
    if deflate.decompress_gzip_from_bytes(&output, data, size, allocator = allocator) != nil { return nil, false }
    return output[:], true
}

// ============================================================ tests

@(test)
test_gzip_frames_are_inflated_into_the_given_memory :: proc(t: ^testing.T) {
    // a message that repeats itself, so that gzip makes it much smaller
    message: [4096]u8
    writer: Writer = WriterMake(message[:])
    WriteTag(&writer, 0)
    identity: Identity
    identity[5] = 7
    WriteIdentity(&writer, identity)
    connection_id: ConnectionId
    WriteConnectionId(&writer, connection_id)
    WriteString(&writer, strings.repeat("token", 400, context.temp_allocator))
    body: []u8 = WriterBytes(&writer)

    packed: [dynamic]u8
    packed.allocator = context.temp_allocator
    append(&packed, COMPRESSION_GZIP)
    gzipped: [dynamic]u8
    gzipped.allocator = context.temp_allocator
    testing.expect(t, deflate.compress_gzip_to_dynamic(&gzipped, body, allocator = context.temp_allocator) == nil)
    append(&packed, ..gzipped[:])
    testing.expectf(t, len(packed) < len(body) / 4, "the frame is smaller: %d of %d", len(packed), len(body))

    memory: [16384]u8
    arena: mem.Arena
    mem.arena_init(&arena, memory[:])
    inflated, ok := ServerFrameInflate(packed[:], &arena)
    testing.expect(t, ok)
    testing.expect(t, slice.equal(inflated, body))
    decoded, decoded_ok := ServerMessageDecode(inflated, context.temp_allocator)
    initial, is_initial := decoded.(InitialConnection)
    testing.expect(t, decoded_ok && is_initial && initial.identity == identity && len(initial.token) == 2000)

    // the arena is cleared per frame: the same memory serves the next frame
    free_all(mem.arena_allocator(&arena))
    again, again_ok := ServerFrameInflate(packed[:], &arena)
    testing.expect(t, again_ok && slice.equal(again, body))

    // a memory that is too small, damaged data, a frame that is not gzip: refused, never a crash
    small: [256]u8
    small_arena: mem.Arena
    mem.arena_init(&small_arena, small[:])
    _, small_ok := ServerFrameInflate(packed[:], &small_arena)
    testing.expect(t, !small_ok)
    free_all(mem.arena_allocator(&arena))
    damaged: [dynamic]u8
    damaged.allocator = context.temp_allocator
    append(&damaged, ..packed[:])
    damaged[len(damaged) / 2] ~= 0x55
    _, damaged_ok := ServerFrameInflate(damaged[:], &arena)
    testing.expect(t, !damaged_ok)
    free_all(mem.arena_allocator(&arena))
    _, truncated_ok := ServerFrameInflate(packed[:len(packed) - 6], &arena)
    testing.expect(t, !truncated_ok)
    plain: [8]u8 = {COMPRESSION_NONE, 1, 2, 3, 4, 5, 6, 7}
    _, plain_ok := ServerFrameInflate(plain[:], &arena)
    testing.expect(t, !plain_ok)
}
