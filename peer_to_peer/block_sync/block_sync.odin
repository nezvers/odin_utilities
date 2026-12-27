// Brings a stale copy of a byte buffer up to date by sending only the blocks that differ (the "needs" exchange of the Cheetah engine, peer_to_peer/SIMULATION_SYNC.md): the sender
// tells the hash of every block, the receiver answers which ones it lacks, the sender sends those and nothing else; a hash of the whole buffer ends it. Used for a world that
// desynced or a late joiner who holds an old checkpoint, and for the resume of an interrupted file (the part that was written is the stale copy).
// The two sides are state machines over messages and no transport: feed what `...Next` returns to the other side's `...Read`. The transport must be reliable and ordered
// (a `Link` reliable lane, a file channel); a message that does not parse makes the call say false and the caller gives up and falls back to a full transfer.
// Memory: nothing is allocated; the caller gives the buffers and a scratch of one byte per block (`ResyncBlocks`).
// Messages, all little endian: 1 HEADER u32 length, u16 block, u64 hash of everything | 2 HASHES u32 first, u8 count, count * u64 | 3 NEEDS u32 first, u8 count, bitmap |
// 4 BLOCK u32 index, bytes. At most BLOCK_MAX bytes per block, HASH_CHUNK hashes per message, so every message fits a Link message (1000 bytes).
// A buffer in memory or, with the `...Access` procs, a file or anything read and written at an offset (a sender or receiver made by `...Init` points into itself: do not copy it).
// Seek mode (`ResyncRecvInitSeek`): the receiver may hold a copy whose content moved (bytes inserted or removed in the middle). The hash of a block is the rolling checksum of rsync in its low
// 32 bits and an FNV-1a 32 of the bytes in the high 32: the receiver reads all hashes first (answering each hash message with an ACK), then slides a window of one block over its old copy, one
// byte at a time, finds the blocks it has anywhere in it and writes them into the new buffer, and only then answers with the NEEDS of what it did not find (so the sender sends those and
// nothing else). The old copy is read only, the new buffer is separate; `ResyncRecvStep` does the search in slices of a budget of bytes so a pump is never blocked. Messages 5 ACK u32 first,
// 6 BUSY (the receiver searches: a sign of life). The last block, when it is shorter than a block, is looked for at its own place and at the end of the old copy only.
// Limits: lengths up to 4 GiB (u32 in the header); a block is hashed with FNV-1a 64 (fast, not a security hash: the final hash only catches accidents, a hostile peer needs its own authentication); a buffer of
// equal length on both sides (a growing file is the caller's business: send the new length first and resize).
package block_sync

import "core:encoding/endian"
import "base:intrinsics"
import "core:hash"

BLOCK_MAX  :: 512
HASH_CHUNK :: 100       // hashes per message
WINDOW     :: 128       // hash messages sent before the answers are in (about 100 KB: with 4 a 64 MB file took 8 s of hashes on a link of 25 ms, the transport has its own window)

@(private) MSG_HEADER :: 1
@(private) MSG_HASHES :: 2
@(private) MSG_NEEDS  :: 3
@(private) MSG_BLOCK  :: 4
@(private) MSG_ACK    :: 5
@(private) MSG_BUSY   :: 6

SEEK_WINDOW :: 64 * 1024   // bytes of the old copy read at once while searching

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
    return ResyncSignature(bytes[:count])
}

// The rolling checksum of rsync over `bytes`: a is their sum, b the sum weighted by the distance to the end, both modulo 65536
@(private)
weakSum :: proc(bytes: []byte) -> (a: u32, b: u32) {
    n := u32(len(bytes))
    for value, i in bytes {
        a += u32(value)
        b += (n - u32(i)) * u32(value)
    }
    return a & 0xFFFF, b & 0xFFFF
}

// What the sender tells of a block: the rolling checksum below, a strong hash above
ResyncSignature :: proc(bytes: []byte) -> u64 {
    a, b := weakSum(bytes)
    return u64(a | b << 16) | u64(hash.fnv32a(bytes)) << 32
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
    acks:        int,           // ACKs read (a receiver in seek mode: it answers the hashes with those and the needs when it searched)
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
    return len(message) > 0 && (message[0] == MSG_NEEDS || message[0] == MSG_ACK || message[0] == MSG_BUSY)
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
    if sender.chunk < ResyncChunks(blocks) && sender.chunk - sender.replies - sender.acks < WINDOW {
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
    if len(message) == 5 && message[0] == MSG_ACK {
        sender.acks += 1
        return true
    }
    if len(message) == 1 && message[0] == MSG_BUSY { return true }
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
    seek:       ^Seek,          // seek mode: the search over the old copy (nil: blocks are compared by position)
}

// Seek mode: the buffers it needs, from the caller (`ResyncSeekBuffers`): about 22 bytes per block and `SEEK_WINDOW`
SeekBuffers :: struct {
    hashes: []u64,              // what the sender said of each block
    table:  []u32,              // rolling checksum -> first block (index + 1) with it, a power of two long
    next:   []u32,              // the next block (index + 1) with the same slot
    have:   []byte,             // as the positional mode: 1 = asked for and not here yet
    window: []byte,
    output: []byte,             // found blocks that follow each other are written in one call (a write per block took half of the time on a slow disk)
    filter: []u64,              // a bit per hashed checksum (16 bits per block): most positions of an unrelated old copy end here, without a look at the table
}

ResyncSeekBuffers :: proc(blocks: int, allocator := context.allocator) -> SeekBuffers {
    slots := 16
    for slots < blocks * 2 { slots *= 2 }
    bits := 1024
    for bits < blocks * 16 { bits *= 2 }
    return {hashes = make([]u64, blocks, allocator), table = make([]u32, slots, allocator), next = make([]u32, blocks, allocator), have = make([]byte, blocks, allocator), window = make([]byte, SEEK_WINDOW, allocator), output = make([]byte, SEEK_WINDOW, allocator), filter = make([]u64, bits / 64, allocator)}
}

ResyncSeekBuffersFree :: proc(buffers: ^SeekBuffers) {
    delete(buffers.hashes); delete(buffers.table); delete(buffers.next); delete(buffers.have); delete(buffers.window); delete(buffers.output); delete(buffers.filter)
    buffers^ = {}
}

Seek :: struct {
    old:         Access,        // the old copy, read only, any length
    buffers:     SeekBuffers,
    hashes_read: int,           // blocks whose hash arrived
    scanning:    bool,          // the table is built and the window slides
    scan_done:   bool,
    pos:         int,           // offset in the old copy of the window
    weak_valid:  bool,
    weak_a:      u32,
    weak_b:      u32,
    start:       int,           // offset of window[0] in the old copy
    filled:      int,           // bytes of `window` that hold the old copy
    found:       int,           // blocks taken from the old copy
    out_first:   int,           // the first block of the run waiting in `buffers.output`
    out_count:   int,           // blocks in it
    found_full:  int,           // of those, blocks of the full size (found by the window)
    needs_sent:  int,           // NEEDS messages made
    full_blocks: int,           // blocks of exactly one block size (the last one may be short)
}

ResyncRecvInit :: proc(receiver: ^ResyncReceiver, data: []byte, block: int, scratch: []byte) {
    ResyncRecvInitAccess(receiver, {length = len(data), read = MemoryRead, write = MemoryWrite}, block, scratch)
    receiver.memory = data
    receiver.access.user = &receiver.memory
}

// The same over a stale copy that can be read and written at an offset (a file of the length the sender announces, made that long first)
// Seek mode: `access` is the NEW buffer (read and written, of the length the sender announces), `old` the stale copy of any length that is only read. `seek` and `buffers` live as long as the receiver.
ResyncRecvInitSeek :: proc(receiver: ^ResyncReceiver, seek: ^Seek, access: Access, old: Access, block: int, buffers: SeekBuffers) {
    count := ResyncBlocks(access.length, block)
    assert(block > 0 && block <= BLOCK_MAX && len(buffers.hashes) >= count && len(buffers.next) >= count && len(buffers.have) >= count && len(buffers.window) >= block * 2 && len(buffers.output) >= block && len(buffers.table) >= 16 && len(buffers.filter) >= 16)
    seek^ = {old = old, buffers = buffers, full_blocks = access.length / block}
    receiver^ = {access = access, block = block, have = buffers.have[:count], seek = seek}
    for &flag in receiver.have { flag = 0 }
    for &slot in buffers.table { slot = 0 }
    for &word in buffers.filter { word = 0 }
}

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
        if receiver.seek != nil {
            if first != receiver.seek.hashes_read || len(reply) < 5 { return fail(receiver) }
            for i in 0 ..< count { receiver.seek.buffers.hashes[first + i] = endian.unchecked_get_u64le(message[6 + i * 8:]) }
            receiver.seek.hashes_read += count
            receiver.chunks += 1
            reply[0] = MSG_ACK
            endian.unchecked_put_u32le(reply[1:], u32(first))
            return 5, true
        }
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
    if receiver.seek != nil && (!receiver.seek.scan_done || receiver.seek.needs_sent < receiver.chunks) { return false, false }
    receiver.verified = ResyncWholeHash(receiver.access, &receiver.failed) == receiver.total_hash && !receiver.failed
    return true, receiver.verified
}

// ------------------------------------------------------------------------------------------------------------------------
// Seek mode: the search over the old copy

// A sign of life while the search runs (a long old copy takes seconds): the sender ignores it but its timeout is fed
ResyncRecvBusy :: proc(out: []byte) -> int {
    out[0] = MSG_BUSY
    return 1
}

// Is the receiver still searching (hashes are in, the NEEDS are not made yet)?
ResyncRecvSearching :: proc(receiver: ^ResyncReceiver) -> bool {
    return receiver.seek != nil && !receiver.failed && !receiver.seek.scan_done && receiver.header && receiver.chunks >= ResyncChunks(len(receiver.have))
}

// Blocks that were found in the old copy and written into the new buffer
ResyncRecvFound :: proc(receiver: ^ResyncReceiver) -> int {
    return receiver.seek.found if receiver.seek != nil else 0
}

// The bit of a checksum in the filter: a multiplicative hash, so it does not repeat the low bits that the table slot uses
@(private)
seekBit :: proc(seek: ^Seek, weak: u32) -> u32 {
    bits := u32(len(seek.buffers.filter) * 64)
    return (weak * 0x9E3779B1) >> (32 - u32(intrinsics.count_trailing_zeros(bits)))
}

@(private)
seekSlot :: proc(seek: ^Seek, weak: u32) -> int {
    return int(weak) & (len(seek.buffers.table) - 1)
}

// Writes the run of found blocks that waits in the output buffer
@(private)
seekFlush :: proc(receiver: ^ResyncReceiver) {
    seek := receiver.seek
    if seek.out_count == 0 { return }
    if !receiver.access.write(receiver.access.user, seek.out_first * receiver.block, seek.buffers.output[:seek.out_count * receiver.block]) { receiver.failed = true }
    seek.out_count = 0
}

// Takes the block `index` out of `bytes` (a match): it goes into the new buffer, a block after the one before it joins the run that is written together
@(private)
seekTake :: proc(receiver: ^ResyncReceiver, index: int, bytes: []byte) {
    seek := receiver.seek
    seek.found += 1
    if len(bytes) != receiver.block {              // the short last block
        if !receiver.access.write(receiver.access.user, index * receiver.block, bytes) { receiver.failed = true }
        return
    }
    if seek.out_count > 0 && (index != seek.out_first + seek.out_count || (seek.out_count + 1) * receiver.block > len(seek.buffers.output)) {
        seekFlush(receiver)
    }
    if seek.out_count == 0 { seek.out_first = index }
    copy(seek.buffers.output[seek.out_count * receiver.block:], bytes)
    seek.out_count += 1
}

// The old copy from `offset` into `out`; false: cannot be read
@(private)
seekRead :: proc(receiver: ^ResyncReceiver, offset: int, out: []byte) -> bool {
    return receiver.seek.old.read(receiver.seek.old.user, offset, out)
}

// All hashes are in: the table is built, the short last block is looked for at two places
@(private)
seekBegin :: proc(receiver: ^ResyncReceiver) {
    seek := receiver.seek
    full := seek.full_blocks
    for j in 0 ..< full {
        slot := seekSlot(seek, u32(seek.buffers.hashes[j]))
        seek.buffers.next[j] = seek.buffers.table[slot]
        seek.buffers.table[slot] = u32(j + 1)
        bit := seekBit(seek, u32(seek.buffers.hashes[j]))
        seek.buffers.filter[bit >> 6] |= 1 << (bit & 63)
    }
    for &flag in receiver.have { flag = 1 }
    if full < len(receiver.have) {
        last := full
        length := receiver.access.length - last * receiver.block
        bytes: [BLOCK_MAX]byte
        old_length := seek.old.length
        for candidate in ([2]int{last * receiver.block, old_length - length}) {
            if candidate < 0 || candidate + length > old_length { continue }
            if !seekRead(receiver, candidate, bytes[:length]) { receiver.failed = true; return }
            if ResyncSignature(bytes[:length]) == seek.buffers.hashes[last] {
                seekTake(receiver, last, bytes[:length])
                receiver.have[last] = 0
                break
            }
        }
    }
    seek.scanning = true
}

// The window must hold old[pos ..< pos + need]: slide what is left to the front and read on
@(private)
seekFill :: proc(receiver: ^ResyncReceiver, need: int) -> bool {
    seek := receiver.seek
    window := seek.buffers.window
    if seek.pos >= seek.start && seek.pos + need <= seek.start + seek.filled { return true }
    keep := 0
    if seek.pos >= seek.start && seek.pos < seek.start + seek.filled {
        keep = seek.start + seek.filled - seek.pos
        copy(window[:keep], window[seek.pos - seek.start:seek.filled])
    }
    seek.start = seek.pos
    seek.filled = keep
    count := min(len(window) - keep, seek.old.length - (seek.start + keep))
    if count > 0 && !seekRead(receiver, seek.start + keep, window[keep:keep + count]) { return false }
    seek.filled = keep + count
    return seek.pos + need <= seek.start + seek.filled
}

// Search up to `budget` bytes of the old copy. When the old copy is read to the end, the blocks that were not found are marked as needed (`ResyncRecvNext` then makes the NEEDS).
// Call it until `ResyncRecvSearching` says false; it reads and writes files, so a pump gives it a budget of a few MB.
ResyncRecvStep :: proc(receiver: ^ResyncReceiver, budget: int) {
    seek := receiver.seek
    if seek == nil || receiver.failed || seek.scan_done || !ResyncRecvSearching(receiver) { return }
    if !seek.scanning {
        seekBegin(receiver)
        if receiver.failed { return }
    }
    block := receiver.block
    left := budget
    for left > 0 && seek.pos + block <= seek.old.length && seek.found_full < seek.full_blocks {
        // the window of the old copy must hold this position and the byte that comes in when it moves: a check that is nearly always true, the call is the exception
        need := block + 1 if seek.pos + block < seek.old.length else block
        if seek.pos < seek.start || seek.pos + need > seek.start + seek.filled {
            if !seekFill(receiver, need) { receiver.failed = true; return }
        }
        window := seek.buffers.window[seek.pos - seek.start:]
        if !seek.weak_valid {
            seek.weak_a, seek.weak_b = weakSum(window[:block])
            seek.weak_valid = true
        }
        // the fast path: roll along the window while the filter says that no block has this checksum; the state is in locals so that it stays in registers
        {
            filter := seek.buffers.filter
            shift := 32 - u32(intrinsics.count_trailing_zeros(u32(len(filter) * 64)))
            all := seek.buffers.window
            pos := seek.pos - seek.start
            last := min(seek.filled - block - 1, seek.old.length - block - 1 - seek.start)       // the last window position that can still roll on inside of the buffer
            a, b := seek.weak_a, seek.weak_b
            rolled := 0
            for pos <= last && rolled < left {
                bit := ((a | b << 16) * 0x9E3779B1) >> shift
                if filter[bit >> 6] & (1 << (bit & 63)) != 0 { break }
                gone := u32(all[pos])
                a = (a - gone + u32(all[pos + block])) & 0xFFFF
                b = (b - u32(block) * gone + a) & 0xFFFF
                pos += 1
                rolled += 1
            }
            seek.weak_a, seek.weak_b = a, b
            seek.pos += rolled
            left -= rolled
            if rolled > 0 { continue }          // the window may need a refill for the new place: from the top
        }
        weak := seek.weak_a | seek.weak_b << 16
        bit := seekBit(seek, weak)
        if seek.buffers.filter[bit >> 6] & (1 << (bit & 63)) != 0 {
            slot := seekSlot(seek, weak)
            matched := false
            previous: u32 = 0
            for index := seek.buffers.table[slot]; index != 0; {
                j := int(index - 1)
                theirs := seek.buffers.hashes[j]
                if u32(theirs) == weak && u32(theirs >> 32) == hash.fnv32a(window[:block]) {
                    seekTake(receiver, j, window[:block])
                    if receiver.failed { return }
                    receiver.have[j] = 0
                    seek.found_full += 1
                    if previous == 0 { seek.buffers.table[slot] = seek.buffers.next[j] } else { seek.buffers.next[int(previous - 1)] = seek.buffers.next[j] }
                    matched = true
                    break
                }
                previous = index
                index = seek.buffers.next[j]
            }
            if matched {
                seek.pos += block
                seek.weak_valid = false
                left -= block
                continue
            }
        }
        if seek.pos + block < seek.old.length {
            gone := u32(window[0])
            came := u32(window[block])
            seek.weak_a = (seek.weak_a - gone + came) & 0xFFFF
            seek.weak_b = (seek.weak_b - u32(block) * gone + seek.weak_a) & 0xFFFF
        } else {
            seek.weak_valid = false
        }
        seek.pos += 1
        left -= 1
    }
    seekFlush(receiver)                         // whatever happens next (blocks that arrive, the check of the whole) sees every found block in the file
    if receiver.failed { return }
    if seek.pos + block > seek.old.length || seek.found_full >= seek.full_blocks {
        seek.scan_done = true
        receiver.needed = 0
        for flag in receiver.have { if flag == 1 { receiver.needed += 1 } }
    }
}

// The next NEEDS message once the search is over (one per hash message, the bits set for the blocks not found; a message with no bit tells the sender that range is complete), its
// length; 0: none now. Mark the blocks asked for like the positional mode does.
ResyncRecvNext :: proc(receiver: ^ResyncReceiver, out: []byte) -> int {
    seek := receiver.seek
    if seek == nil || receiver.failed || !seek.scan_done || seek.needs_sent >= ResyncChunks(len(receiver.have)) { return 0 }
    first := seek.needs_sent * HASH_CHUNK
    count := min(HASH_CHUNK, len(receiver.have) - first)
    assert(len(out) >= 6 + (count + 7) / 8)
    out[0] = MSG_NEEDS
    endian.unchecked_put_u32le(out[1:], u32(first))
    out[5] = u8(count)
    for i in 0 ..< (count + 7) / 8 { out[6 + i] = 0 }
    for i in 0 ..< count {
        if receiver.have[first + i] == 1 { out[6 + i / 8] |= 1 << uint(i % 8) }
    }
    seek.needs_sent += 1
    return 6 + (count + 7) / 8
}
