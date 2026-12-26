#+build !js
package block_sync

import "core:fmt"
import "core:os"
import "core:testing"

// Tests

@(private)
TestRun :: proc(t: ^testing.T, source, copy_of: []byte, block: int) -> (blocks_sent: int, ok: bool) {
    count := ResyncBlocks(len(source), block)
    sender_scratch := make([]byte, count)
    receiver_scratch := make([]byte, count)
    defer { delete(sender_scratch); delete(receiver_scratch) }
    sender: ResyncSender
    receiver: ResyncReceiver
    ResyncSendInit(&sender, source, block, sender_scratch)
    ResyncRecvInit(&receiver, copy_of, block, receiver_scratch)
    out: [1000]byte
    reply: [64]byte
    for _ in 0 ..< 100000 {
        length := ResyncSendNext(&sender, out[:])
        if length == 0 {
            // nothing more to send: the answers were all delivered the moment they were made, so we are finished
            done, good := ResyncRecvDone(&receiver)
            testing.expect(t, done && ResyncSendDone(&sender), "both sides finished when the sender has nothing to say")
            return sender.sent_blocks, good
        }
        answer, read_ok := ResyncRecvRead(&receiver, out[:length], reply[:])
        if !read_ok { return sender.sent_blocks, false }
        if answer > 0 && !ResyncSendRead(&sender, reply[:answer]) { return sender.sent_blocks, false }
    }
    testing.expect(t, false, "the exchange did not end")
    return
}

@(private)
TestFill :: proc(buffer: []byte, seed: u32) {
    state := seed
    for &b in buffer {
        state = state * 1664525 + 1013904223
        b = u8(state >> 24)
    }
}

@(test)
ResyncSendsOnlyTheDifferentBlocksTest :: proc(t: ^testing.T) {
    SIZE :: 100003      // not a multiple of the block, many hash messages
    source := make([]byte, SIZE)
    stale := make([]byte, SIZE)
    defer { delete(source); delete(stale) }
    TestFill(source, 7)
    copy(stale, source)
    // change a few places: three blocks of 256, one of them the short last block
    stale[10] ~= 0xFF
    stale[50000] ~= 1
    stale[50001] ~= 1
    stale[SIZE - 1] ~= 0x55
    sent, ok := TestRun(t, source, stale, 256)
    testing.expect(t, ok, "the stale copy is the source now")
    testing.expect_value(t, sent, 3)
    for i in 0 ..< SIZE { if stale[i] != source[i] { testing.expectf(t, false, "byte %d differs", i); break } }
}

@(test)
ResyncEqualBuffersSendNothingTest :: proc(t: ^testing.T) {
    source := make([]byte, 5000)
    stale := make([]byte, 5000)
    defer { delete(source); delete(stale) }
    TestFill(source, 3)
    copy(stale, source)
    sent, ok := TestRun(t, source, stale, 128)
    testing.expect(t, ok)
    testing.expect_value(t, sent, 0)
}

@(test)
ResyncCompletelyDifferentTest :: proc(t: ^testing.T) {
    source := make([]byte, 3000)
    stale := make([]byte, 3000)
    defer { delete(source); delete(stale) }
    TestFill(source, 1)
    TestFill(stale, 2)
    sent, ok := TestRun(t, source, stale, 100)
    testing.expect(t, ok)
    testing.expect_value(t, sent, 30)
    testing.expect_value(t, string(source), string(stale))
}

@(test)
ResyncRefusesOtherLengthsAndDamageTest :: proc(t: ^testing.T) {
    source := make([]byte, 1000)
    stale := make([]byte, 999)
    defer { delete(source); delete(stale) }
    _, ok := TestRun(t, source, stale, 64)
    testing.expect(t, !ok, "another length is refused")

    // garbage never crashes a receiver or a sender
    scratch := make([]byte, 64)
    defer delete(scratch)
    receiver: ResyncReceiver
    garbage: [40]byte
    reply: [64]byte
    for seed in 0 ..< 2000 {
        TestFill(garbage[:], u32(seed))
        garbage[0] = u8(seed % 6)
        ResyncRecvInit(&receiver, stale[:1000 - 999 + 998], 16, scratch)
        for length in 0 ..< len(garbage) { ResyncRecvRead(&receiver, garbage[:length], reply[:]) }
        sender: ResyncSender
        ResyncSendInit(&sender, source, 16, scratch)
        for length in 0 ..< len(garbage) { ResyncSendRead(&sender, garbage[:length]) }
    }
}

@(private)
FileRead :: proc(user: rawptr, offset: int, out: []byte) -> bool {
    n, error := os.read_at((cast(^os.File)user), out, i64(offset))
    return error == nil && n == len(out)
}

@(private)
FileWrite :: proc(user: rawptr, offset: int, data: []byte) -> bool {
    n, error := os.write_at((cast(^os.File)user), data, i64(offset))
    return error == nil && n == len(data)
}

// The same exchange over two files: nothing is held in memory but one block, and the stale file is changed in place
@(test)
ResyncUpdatesAFileInPlaceTest :: proc(t: ^testing.T) {
    SIZE :: 300007
    source := make([]byte, SIZE)
    stale := make([]byte, SIZE)
    defer { delete(source); delete(stale) }
    TestFill(source, 11)
    copy(stale, source)
    stale[1] ~= 1
    stale[150000] ~= 1
    stale[SIZE - 2] ~= 1
    folder, _ := os.temp_dir(context.temp_allocator)
    pid := os.get_pid()
    source_path := fmt.tprintf("%s/block_sync_source_%d.bin", folder, pid)
    stale_path := fmt.tprintf("%s/block_sync_stale_%d.bin", folder, pid)
    defer { os.remove(source_path); os.remove(stale_path) }
    testing.expect(t, os.write_entire_file(source_path, source) == nil)
    testing.expect(t, os.write_entire_file(stale_path, stale) == nil)
    source_file, source_error := os.open(source_path, {.Read})
    stale_file, stale_error := os.open(stale_path, {.Read, .Write})
    if !testing.expect(t, source_error == nil && stale_error == nil) { return }
    defer { os.close(source_file); os.close(stale_file) }
    BLOCK :: 512
    count := ResyncBlocks(SIZE, BLOCK)
    sender_scratch := make([]byte, count)
    receiver_scratch := make([]byte, count)
    defer { delete(sender_scratch); delete(receiver_scratch) }
    sender: ResyncSender
    receiver: ResyncReceiver
    ResyncSendInitAccess(&sender, {user = source_file, length = SIZE, read = FileRead}, BLOCK, sender_scratch)
    ResyncRecvInitAccess(&receiver, {user = stale_file, length = SIZE, read = FileRead, write = FileWrite}, BLOCK, receiver_scratch)
    out: [1000]byte
    reply: [64]byte
    for _ in 0 ..< 100000 {
        length := ResyncSendNext(&sender, out[:])
        if length == 0 { break }
        answer, ok := ResyncRecvRead(&receiver, out[:length], reply[:])
        testing.expect(t, ok)
        if answer > 0 { testing.expect(t, ResyncSendRead(&sender, reply[:answer])) }
    }
    done, good := ResyncRecvDone(&receiver)
    testing.expect(t, done && good, "the stale file is the source file now")
    testing.expect_value(t, sender.sent_blocks, 3)
    after, error := os.read_entire_file(stale_path, context.temp_allocator)
    testing.expect(t, error == nil && string(after) == string(source))
}
