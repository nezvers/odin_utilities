#+build !js
package block_sync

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
