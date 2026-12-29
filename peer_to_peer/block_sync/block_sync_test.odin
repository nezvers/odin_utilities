#+build !js
package block_sync

import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"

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

// Seek mode: `old` is read only and may be any length, the new buffer is made here and has to become `source`
@(private)
TestSeekRun :: proc(t: ^testing.T, source, old: []byte, block: int) -> (blocks_sent: int, found: int, ok: bool) {
    count := ResyncBlocks(len(source), block)
    sender_scratch := make([]byte, count)
    defer delete(sender_scratch)
    target := make([]byte, len(source))
    defer delete(target)
    old_view := old
    target_view := target
    buffers := ResyncSeekBuffers(count)
    defer ResyncSeekBuffersFree(&buffers)
    sender: ResyncSender
    receiver: ResyncReceiver
    seek: Seek
    ResyncSendInit(&sender, source, block, sender_scratch)
    ResyncRecvInitSeek(&receiver, &seek, {user = &target_view, length = len(target), read = MemoryRead, write = MemoryWrite}, {user = &old_view, length = len(old), read = MemoryRead}, block, buffers)
    out: [1000]byte
    reply: [64]byte
    for _ in 0 ..< 1000000 {
        length := ResyncSendNext(&sender, out[:])
        if length > 0 {
            answer, read_ok := ResyncRecvRead(&receiver, out[:length], reply[:])
            if !read_ok { return sender.sent_blocks, 0, false }
            if answer > 0 && !ResyncSendRead(&sender, reply[:answer]) { return sender.sent_blocks, 0, false }
            continue
        }
        // the sender waits: the receiver searches, then answers with its needs
        for ResyncRecvSearching(&receiver) { ResyncRecvStep(&receiver, 1000) }
        needs := ResyncRecvNext(&receiver, reply[:])
        if needs > 0 {
            if !ResyncSendRead(&sender, reply[:needs]) { return sender.sent_blocks, 0, false }
            continue
        }
        done, good := ResyncRecvDone(&receiver)
        testing.expect(t, done && ResyncSendDone(&sender))
        testing.expect(t, string(target) == string(source), "the new buffer is the source")
        return sender.sent_blocks, ResyncRecvFound(&receiver), good
    }
    testing.expect(t, false, "the exchange did not end")
    return
}

@(test)
ResyncSeekFindsBlocksAfterAnInsertionTest :: proc(t: ^testing.T) {
    old := make([]byte, 100003)
    defer delete(old)
    TestFill(old, 21)
    extra := make([]byte, 1000)
    defer delete(extra)
    TestFill(extra, 99)
    source: [dynamic]byte = make([dynamic]byte, 0, len(old) + len(extra))
    defer delete(source)
    append(&source, ..old[:40000])
    append(&source, ..extra)
    append(&source, ..old[40000:])
    sent, found, ok := TestSeekRun(t, source[:], old, 256)
    testing.expect(t, ok)
    // the inserted bytes cover 4 blocks and the two around the cut: everything else moved and is found in the old copy
    testing.expect(t, sent <= 7, "only the blocks around the insertion are sent")
    testing.expect(t, found >= ResyncBlocks(len(source), 256) - 8)
}

@(test)
ResyncSeekFindsBlocksAfterARemovalTest :: proc(t: ^testing.T) {
    old := make([]byte, 90001)
    defer delete(old)
    TestFill(old, 5)
    source: [dynamic]byte = make([dynamic]byte, 0, len(old))
    defer delete(source)
    append(&source, ..old[:20000])
    append(&source, ..old[20700:])
    sent, _, ok := TestSeekRun(t, source[:], old, 512)
    testing.expect(t, ok)
    testing.expect(t, sent <= 2, "a cut between two blocks costs at most the block it lands in")
}

@(test)
ResyncSeekEqualDifferentLengthAndUnrelatedTest :: proc(t: ^testing.T) {
    source := make([]byte, 5000)
    defer delete(source)
    TestFill(source, 3)
    copy_of := make([]byte, 5000)
    defer delete(copy_of)
    copy(copy_of, source)
    sent, found, ok := TestSeekRun(t, source, copy_of, 128)       // 5000 is not a multiple of 128: the short last block is found at its place
    testing.expect(t, ok)
    testing.expect_value(t, sent, 0)
    testing.expect_value(t, found, ResyncBlocks(5000, 128))
    // an old copy that lacks the end (the file grew by appending), and one that is longer
    sent, _, ok = TestSeekRun(t, source, copy_of[:3000], 128)
    testing.expect(t, ok)
    testing.expect(t, sent <= ResyncBlocks(5000 - 3000, 128) + 1)
    sent, _, ok = TestSeekRun(t, source[:3000], copy_of, 128)
    testing.expect(t, ok)
    testing.expect_value(t, sent, 0)
    // nothing in common, and an old copy shorter than a block
    unrelated := make([]byte, 7000)
    defer delete(unrelated)
    TestFill(unrelated, 1234)
    sent, _, ok = TestSeekRun(t, source, unrelated, 128)
    testing.expect(t, ok)
    testing.expect_value(t, sent, ResyncBlocks(5000, 128))
    sent, _, ok = TestSeekRun(t, source, copy_of[:50], 128)
    testing.expect(t, ok)
    testing.expect_value(t, sent, ResyncBlocks(5000, 128))
}

// An old copy of several windows (SEEK_WINDOW): the window is refilled many times, a block may straddle a refill, and the insertion is far from the start
@(test)
ResyncSeekOverManyWindowsTest :: proc(t: ^testing.T) {
    old := make([]byte, 5 * SEEK_WINDOW + 777)
    defer delete(old)
    TestFill(old, 77)
    extra := make([]byte, 333)
    defer delete(extra)
    TestFill(extra, 4)
    source: [dynamic]byte = make([dynamic]byte, 0, len(old) + len(extra))
    defer delete(source)
    append(&source, ..old[:3 * SEEK_WINDOW + 100])
    append(&source, ..extra)
    append(&source, ..old[3 * SEEK_WINDOW + 100:])
    sent, _, ok := TestSeekRun(t, source[:], old, 512)
    testing.expect(t, ok)
    testing.expect(t, sent <= 3, "only the blocks around the insertion are sent")
}

// The search over an old copy that has nothing in common with the new file (every byte is a lookup that misses): the table of a 512 MiB file (1M blocks) with a 64 MiB old copy.
// It prints the speed; the claim is only a floor that holds in a test build (no optimization) on a 2009 laptop CPU and on a 2017 phone (17 and 4 MB/s there; 53 MB/s optimized, 295 MB/s on a 2024 desktop).
@(test)
ResyncSeekSpeedTest :: proc(t: ^testing.T) {
    BLOCKS :: 1 << 20
    OLD :: 64 * 1024 * 1024
    old := make([]byte, OLD)
    defer delete(old)
    TestFill(old, 31337)
    buffers := ResyncSeekBuffers(BLOCKS)
    defer ResyncSeekBuffersFree(&buffers)
    state: u64 = 88172645463325252
    for &value in buffers.hashes {
        state ~= state << 13; state ~= state >> 7; state ~= state << 17
        value = state
    }
    target_length := BLOCKS * 512
    old_view := old
    receiver: ResyncReceiver
    seek: Seek
    ResyncRecvInitSeek(&receiver, &seek, {length = target_length, read = MemoryRead, write = MemoryWrite}, {user = &old_view, length = OLD, read = MemoryRead}, 512, buffers)
    receiver.header = true
    receiver.chunks = ResyncChunks(BLOCKS)
    seek.hashes_read = BLOCKS
    started := time.tick_now()
    for ResyncRecvSearching(&receiver) { ResyncRecvStep(&receiver, 4 * 1024 * 1024) }
    seconds := time.duration_seconds(time.tick_since(started))
    testing.expect(t, !receiver.failed && seek.found == 0)
    fmt.printfln("seek speed: %.0f MB/s (%d MiB of old copy, %d hashes)", f64(OLD) / 1e6 / seconds, OLD >> 20, BLOCKS)
    testing.expect(t, f64(OLD) / 1e6 / seconds > 2, "the search does not crawl")
}
