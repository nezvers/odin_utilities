// Brings a stale copy of a byte buffer up to date by sending only the blocks that differ (the "needs" exchange of the Cheetah engine, peer_to_peer/SIMULATION_SYNC.md): the sender
// tells the hash of every block, the receiver answers which ones it lacks, the sender sends those and nothing else; a hash of the whole buffer ends it. Used for a world that
// desynced or a late joiner who holds an old checkpoint, and for the resume of an interrupted file (the part that was written is the stale copy).
// The two sides are state machines over messages and no transport: feed what `...Next` returns to the other side's `...Read`. The transport must be reliable and ordered
// (a `Link` reliable lane, a file channel); a message that does not parse makes the call say false and the caller gives up and falls back to a full transfer.
// Memory: nothing is allocated; the caller gives the buffers and a scratch of one byte per block (`ResyncBlocks`).
// Messages, all little endian: 1 HEADER u32 length, u16 block, u64 hash of everything | 2 HASHES u32 first, u8 count, count * u64 | 3 NEEDS u32 first, u8 count, bitmap |
// 4 BLOCK u32 index, bytes. At most BLOCK_MAX bytes per block, HASH_CHUNK hashes per message, so every message fits a Link message (1000 bytes).
// A buffer in memory or, with the `...Access` procs, a file or anything read and written at an offset (a sender or receiver made by `...Init` points into itself: do not copy it).
// Limits: lengths up to 4 GiB (u32 in the header); a block is hashed with FNV-1a 64 (fast, not a security hash: the final hash only catches accidents, a hostile peer needs its own authentication); a buffer of
// equal length on both sides (a growing file is the caller's business: send the new length first and resize).
package block_sync

import "core:encoding/endian"
import "core:hash"

BLOCK_MAX  :: 512
HASH_CHUNK :: 100       // hashes per message
WINDOW     :: 4         // hash messages sent before the answers are in

@(private) MSG_HEADER :: 1
@(private) MSG_HASHES :: 2
@(private) MSG_NEEDS  :: 3
@(private) MSG_BLOCK  :: 4

// Where the bytes are: a buffer in memory (the `...Init` procs) or anything that reads and writes at an offset, such as a file (the `...InitAccess` procs): a file of any size is
// walked block by block, nothing is loaded whole. `read` fills `out` from `offset` (all of it, false on an error), `write` stores `data` at `offset`.
Access :: struct {
    user:   rawptr,
    length: int,
    read:   proc(user: rawptr, offset: int, out: []byte) -> bool,
    write:  proc(user: rawptr, offset: int, data: []byte) -> bool,
}

@(private)
MemoryRead :: proc(user: rawptr, offset: int, out: []byte) -> bool {
    data := (cast(^[]byte)user)^
    if offset < 0 || offset + len(out) > len(data) { return false }
    copy(out, data[offset:])
    return true
}

@(private)
MemoryWrite :: proc(user: rawptr, offset: int, bytes: []byte) -> bool {
    data := (cast(^[]byte)user)^
    if offset < 0 || offset + len(bytes) > len(data) { return false }
    copy(data[offset:], bytes)
    return true
}

// The number of blocks of a buffer of `length` bytes (the scratch of both sides is that many bytes)
ResyncBlocks :: proc(length: int, block: int) -> int {
    return (length + block - 1) / block
}

// The hash of one block; 0 and `failed` when it cannot be read
@(private)
ResyncBlockHash :: proc(access: Access, index: int, block: int, failed: ^bool) -> u64 {
    bytes: [BLOCK_MAX]byte
    from := index * block
    count := min(access.length - from, block)
    if !access.read(access.user, from, bytes[:count]) { failed^ = true; return 0 }
    return hash.fnv64a(bytes[:count])
}

// The hash of everything, block by block (FNV-1a runs on from the hash of the part before)
@(private)
ResyncWholeHash :: proc(access: Access, failed: ^bool) -> u64 {
    bytes: [BLOCK_MAX]byte
    result: u64 = 0xcbf29ce484222325
    for from := 0; from < access.length; from += BLOCK_MAX {
        count := min(access.length - from, BLOCK_MAX)
        if !access.read(access.user, from, bytes[:count]) { failed^ = true; return 0 }
        result = hash.fnv64a(bytes[:count], result)
    }
    return result
}

// Sender: holds the current data.
ResyncSender :: struct {
    access:      Access,
    memory:      []byte,        // the buffer of `ResyncSendInit`, `access.user` points here
    block:       int,
    pending:     []byte,        // scratch, one flag per block: 1 = the receiver needs it and it was not sent yet
    header_sent: bool,
    chunk:       int,           // next hash message
    replies:     int,           // NEEDS read
    sent_blocks: int,           // blocks sent
    cursor:      int,           // where to look for the next pending block
    failed:      bool,
}

ResyncSendInit :: proc(sender: ^ResyncSender, data: []byte, block: int, pending: []byte) {
    ResyncSendInitAccess(sender, {length = len(data), read = MemoryRead, write = MemoryWrite}, block, pending)
    sender.memory = data
    sender.access.user = &sender.memory
}

// The same over anything that reads (a file); `access.write` is not used by a sender. A read that fails ends the transfer (`sender.failed`).
ResyncSendInitAccess :: proc(sender: ^ResyncSender, access: Access, block: int, pending: []byte) {
    assert(block > 0 && block <= BLOCK_MAX && len(pending) >= ResyncBlocks(access.length, block))
    sender^ = {access = access, block = block, pending = pending[:ResyncBlocks(access.length, block)]}
    for &flag in sender.pending { flag = 0 }
}

@(private)
ResyncChunks :: proc(blocks: int) -> int {
    return (blocks + HASH_CHUNK - 1) / HASH_CHUNK
}

// Is this message one that the receiver writes (a NEEDS answer)? A transport that carries both directions in one kind of frame routes by it.
ResyncFromReceiver :: proc(message: []byte) -> bool {
    return len(message) > 0 && message[0] == MSG_NEEDS
}

// The next message to send into `out` (at least 1 + 4 + 1 + HASH_CHUNK * 8, or 5 + BLOCK_MAX bytes), its length; 0: nothing to send until the receiver's answers come.
ResyncSendNext :: proc(sender: ^ResyncSender, out: []byte) -> int {
    assert(len(out) >= 6 + HASH_CHUNK * 8 && len(out) >= 5 + BLOCK_MAX)
    if sender.failed { return 0 }
    blocks := len(sender.pending)
    if !sender.header_sent {
        sender.header_sent = true
        out[0] = MSG_HEADER
        endian.unchecked_put_u32le(out[1:], u32(sender.access.length))
        endian.unchecked_put_u16le(out[5:], u16(sender.block))
        endian.unchecked_put_u64le(out[7:], ResyncWholeHash(sender.access, &sender.failed))
        return 15
    }
    // blocks the receiver asked for first: the answers come while more hashes go out
    for sender.cursor < blocks {
        index := sender.cursor
        if sender.pending[index] == 0 { sender.cursor += 1; continue }
        sender.pending[index] = 0
        out[0] = MSG_BLOCK
        endian.unchecked_put_u32le(out[1:], u32(index))
        from := index * sender.block
        count := min(sender.access.length - from, sender.block)
        if !sender.access.read(sender.access.user, from, out[5:5 + count]) { sender.failed = true; return 0 }
        sender.sent_blocks += 1
        return 5 + count
    }
    if sender.chunk < ResyncChunks(blocks) && sender.chunk - sender.replies < WINDOW {
        first := sender.chunk * HASH_CHUNK
        count := min(HASH_CHUNK, blocks - first)
        out[0] = MSG_HASHES
        endian.unchecked_put_u32le(out[1:], u32(first))
        out[5] = u8(count)
        for i in 0 ..< count {
            endian.unchecked_put_u64le(out[6 + i * 8:], ResyncBlockHash(sender.access, first + i, sender.block, &sender.failed))
        }
        sender.chunk += 1
        return 6 + count * 8
    }
    return 0
}

// A message of the receiver. false: damaged or not for this state.
ResyncSendRead :: proc(sender: ^ResyncSender, message: []byte) -> bool {
    if len(message) < 6 || message[0] != MSG_NEEDS { sender.failed = true; return false }
    first := int(endian.unchecked_get_u32le(message[1:]))
    count := int(message[5])
    if count == 0 || count > HASH_CHUNK || first + count > len(sender.pending) || len(message) != 6 + (count + 7) / 8 {
        sender.failed = true
        return false
    }
    for i in 0 ..< count {
        if message[6 + i / 8] & (1 << uint(i % 8)) != 0 { sender.pending[first + i] = 1 }
    }
    sender.cursor = min(sender.cursor, first)
    sender.replies += 1
    return true
}

// Everything the receiver needs has been sent
ResyncSendDone :: proc(sender: ^ResyncSender) -> bool {
    if sender.failed || !sender.header_sent || sender.replies < ResyncChunks(len(sender.pending)) { return false }
    for flag in sender.pending { if flag != 0 { return false } }
    return true
}

// Receiver: holds the stale copy and updates it in place.
ResyncReceiver :: struct {
    access:     Access,
    memory:     []byte,
    block:      int,
    have:       []byte,         // scratch, one flag per block: 1 = needed and still missing
    header:     bool,
    total_hash: u64,
    chunks:     int,            // hash messages read
    needed:     int,            // blocks that were asked for
    arrived:    int,
    failed:     bool,
    verified:   bool,
}

ResyncRecvInit :: proc(receiver: ^ResyncReceiver, data: []byte, block: int, scratch: []byte) {
    ResyncRecvInitAccess(receiver, {length = len(data), read = MemoryRead, write = MemoryWrite}, block, scratch)
    receiver.memory = data
    receiver.access.user = &receiver.memory
}

// The same over a stale copy that can be read and written at an offset (a file of the length the sender announces, made that long first)
ResyncRecvInitAccess :: proc(receiver: ^ResyncReceiver, access: Access, block: int, scratch: []byte) {
    assert(block > 0 && block <= BLOCK_MAX && len(scratch) >= ResyncBlocks(access.length, block))
    receiver^ = {access = access, block = block, have = scratch[:ResyncBlocks(access.length, block)]}
    for &flag in receiver.have { flag = 0 }
}

// A message of the sender; an answer (NEEDS) is written to `reply` (at least 6 + 13 bytes) and its length returned, 0 when there is none. false: damaged, not for this state, or
// the buffers differ in length or block size (the caller falls back to a full transfer).
ResyncRecvRead :: proc(receiver: ^ResyncReceiver, message: []byte, reply: []byte) -> (reply_length: int, ok: bool) {
    fail :: proc(receiver: ^ResyncReceiver) -> (int, bool) {
        receiver.failed = true
        return 0, false
    }
    if len(message) == 0 || receiver.failed { return fail(receiver) }
    switch message[0] {
    case MSG_HEADER:
        if receiver.header || len(message) != 15 { return fail(receiver) }
        if int(endian.unchecked_get_u32le(message[1:])) != receiver.access.length || int(endian.unchecked_get_u16le(message[5:])) != receiver.block { return fail(receiver) }
        receiver.header = true
        receiver.total_hash = endian.unchecked_get_u64le(message[7:])
        return 0, true
    case MSG_HASHES:
        if !receiver.header || len(message) < 6 { return fail(receiver) }
        first := int(endian.unchecked_get_u32le(message[1:]))
        count := int(message[5])
        if count == 0 || count > HASH_CHUNK || first + count > len(receiver.have) || len(message) != 6 + count * 8 || len(reply) < 6 + (count + 7) / 8 { return fail(receiver) }
        reply[0] = MSG_NEEDS
        endian.unchecked_put_u32le(reply[1:], u32(first))
        reply[5] = u8(count)
        for i in 0 ..< (count + 7) / 8 { reply[6 + i] = 0 }
        for i in 0 ..< count {
            theirs := endian.unchecked_get_u64le(message[6 + i * 8:])
            if ResyncBlockHash(receiver.access, first + i, receiver.block, &receiver.failed) != theirs {
                reply[6 + i / 8] |= 1 << uint(i % 8)
                receiver.have[first + i] = 1
                receiver.needed += 1
            }
        }
        receiver.chunks += 1
        return 6 + (count + 7) / 8, true
    case MSG_BLOCK:
        if !receiver.header || len(message) < 5 { return fail(receiver) }
        index := int(endian.unchecked_get_u32le(message[1:]))
        from := index * receiver.block
        if index >= len(receiver.have) || receiver.have[index] != 1 || len(message) != 5 + min(receiver.block, receiver.access.length - from) { return fail(receiver) }
        if !receiver.access.write(receiver.access.user, from, message[5:]) { return fail(receiver) }
        receiver.have[index] = 0
        receiver.arrived += 1
        return 0, true
    }
    return fail(receiver)
}

// All hash messages were read and every block asked for has arrived: the data is verified against the hash of the sender's whole buffer. `ok` false: they differ (a block
// changed on the sender meanwhile, or a collision): the caller falls back to a full transfer.
ResyncRecvDone :: proc(receiver: ^ResyncReceiver) -> (done: bool, ok: bool) {
    if receiver.failed { return true, false }
    if !receiver.header || receiver.chunks < ResyncChunks(len(receiver.have)) || receiver.arrived < receiver.needed { return false, false }
    receiver.verified = ResyncWholeHash(receiver.access, &receiver.failed) == receiver.total_hash && !receiver.failed
    return true, receiver.verified
}
