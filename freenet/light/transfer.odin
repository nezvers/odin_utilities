#+build !js
package light

// A file over the public Freenet network, through contracts that are blobs (`chunk_contract`, `LightBlobPut`): the sender cuts the file into
// chunks of 96 kB, each sealed with ChaCha20-Poly1305 and put into the contract of its lane (a lane is a contract of its own, the chunks
// i, i + lanes, i + 2 * lanes... go through it, one at a time); the receiver reads the lanes by polling, writes each chunk where it belongs
// and says how far it is in a small ack contract, which is the only thing that lets the sender go on. Nothing is trusted that is not
// sealed: the public network sees contract names (hashes of the secret) and ciphertext.
//
//     sender:    TransferSend(t, secret, "name.bin", size, contract, source, user)   then TransferUpdate(t, now_ms) every frame
//     receiver:  TransferReceive(t, secret, contract, sink, user)                    the offer (name, size) comes by itself
//
// Contracts: the offer (who sends what: id, size, name, lanes), one per lane, one ack. Each has ONE writer and carries a version in its first
// 8 bytes (a clock that only goes up), so a late or repeated put never replaces newer data. When the file is through, the sender overwrites
// the lanes and the offer with an empty state: the network keeps no chunk of the file afterwards (copies on other peers may live a while).
//
// Memory: a `Transfer` is about 1 MB and each of its Lights (up to 10) about as much: allocate it on the heap. The Lights are made by the
// transfer (`new`) and freed by `TransferClose`.
//
// Limits: one file at a time per secret; at most 8 lanes; a chunk waits for its ack (a round trip of the network, 0.3 to 2 s) so a lane
// carries about 50 to 300 kB/s; no resume after a restart; the receiver learns the size and name from the offer, so a file of any size works
// but `sink` must be able to write at any offset.

import "core:crypto"
import "core:crypto/chacha20poly1305"
import "core:crypto/sha2"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:testing"
import "core:time"

import fn ".."

TRANSFER_LANES_MAX :: 8
TRANSFER_LANES_DEFAULT :: 8
TRANSFER_CHUNK :: 96 * 1024
TRANSFER_NAME_MAX :: 200
TRANSFER_RESEND_MS :: 5000
TRANSFER_STALL_MS :: 120_000
TRANSFER_VERSION :: 8                               // bytes of version in front of every state
TRANSFER_CHUNK_HEADER :: 4 + 8 + 4 + 4 + 8          // magic, transfer id, index, count, file size
TRANSFER_STATE_MAX :: TRANSFER_VERSION + TRANSFER_CHUNK_HEADER + TRANSFER_CHUNK + 16
TRANSFER_OFFER_MAX :: 512

MAGIC_CHUNK :: u32(0x31435446)                      // "FTC1"
MAGIC_OFFER :: u32(0x314F5446)                      // "FTO1"
MAGIC_ACK :: u32(0x31415446)                        // "FTA1"

// Where the sender reads the file: copies up to len(out) bytes from `offset` into `out`, returns how many (less than asked only at the end).
TransferSource :: #type proc(user: rawptr, offset: u64, out: []u8) -> int
// Where the receiver writes: the plain bytes of the chunk at `offset`. False: it cannot (full disk), the transfer fails.
TransferSink :: #type proc(user: rawptr, offset: u64, data: []u8) -> bool

TransferRole :: enum {
    NONE,
    SEND,
    RECEIVE,
}

TransferState :: enum {
    IDLE,
    OPENING,                        // the contracts are being made (a receiver: the offer is awaited)
    RUNNING,
    FINISHING,                      // sender: wiping what was put; receiver: the last ack is on its way, then the wipe
    WIPING,                         // TransferWipe: ended early, the contracts are being emptied
    DONE,
    FAILED,
}

TransferOptions :: struct {
    lanes: int,                     // 1 to 8 (0: 8); a receiver takes the number of the offer
    poll_ms: i64,                   // how often the contracts are read (0: 100)
    start: u64,                     // sender: the first TRANSFER_CHUNK multiple that is still to go (the head arrived by another way), at most the size
    gateways: []Gateway,            // empty: the public ones
}

Transfer :: struct {
    role: TransferRole,
    state: TransferState,
    error: string,
    options: TransferOptions,
    contract: []u8,                 // the contract file of `chunk_contract`, the caller's memory
    base_key: [32]u8,               // from the secret: the offer and the ack
    key: [32]u8,                    // of this transfer (the base key and the id): the chunks
    id: u64,
    size: u64,
    start: u64,                     // bytes before this one are not carried by the contracts
    count: u32,                     // chunks of the file
    lanes: int,
    name: [TRANSFER_NAME_MAX]u8,
    name_length: int,
    source: TransferSource,
    sink: TransferSink,
    user: rawptr,

    offer: ^Light,
    ack: ^Light,
    lane: [TRANSFER_LANES_MAX]^Light,
    lane_done: [TRANSFER_LANES_MAX]u32,             // chunks of the lane that are through (sender: acked, receiver: written)
    lane_busy: [TRANSFER_LANES_MAX]bool,            // sender: a chunk of this lane is in the contract and waits for its ack
    lane_put_ms: [TRANSFER_LANES_MAX]i64,
    lane_version: [TRANSFER_LANES_MAX]u64,
    lane_length: [TRANSFER_LANES_MAX]int,
    lane_changes: [TRANSFER_LANES_MAX]int,          // receiver: the last state of the lane that was looked at
    lane_buffer: [TRANSFER_LANES_MAX][TRANSFER_STATE_MAX]u8,
    offer_version, ack_version: u64,
    offer_state: [TRANSFER_OFFER_MAX]u8,
    offer_put: bool,
    offer_changes, ack_changes: int,
    ack_state: [96]u8,
    ack_dirty: bool,
    wiped: bool,
    active: bool,                   // something may be in the contracts (RUNNING was reached)
    wipe_ms: i64,
    scratch: [TRANSFER_CHUNK]u8,

    bytes_done: u64,
    now_ms: i64,
    progress_ms: i64,
    error_text: [96]u8,
}

// ------------------------------------------------------------------------------------------------------------------ small helpers

@(private = "file")
putLE :: proc(out: []u8, at: ^int, value: u64, bytes: int) {
    for i in 0 ..< bytes {
        out[at^ + i] = u8(value >> (8 * u64(i)))
    }
    at^ += bytes
}

@(private = "file")
getLE :: proc(data: []u8, at: ^int, bytes: int) -> (value: u64, ok: bool) {
    if at^ + bytes > len(data) {
        return 0, false
    }
    for i in 0 ..< bytes {
        value |= u64(data[at^ + i]) << (8 * u64(i))
    }
    at^ += bytes
    return value, true
}

@(private = "file")
sha256 :: proc(parts: ..[]u8) -> (digest: [32]u8) {
    context_: sha2.Context_256
    sha2.init_256(&context_)
    for part in parts {
        sha2.update(&context_, part)
    }
    sha2.final(&context_, digest[:])
    return
}

// The name of a contract (hashed into its parameters by LightOpen): unguessable without the secret.
@(private = "file")
contractName :: proc(base: [32]u8, id: u64, kind: u8, lane: int) -> string {
    base_copy: [32]u8 = base
    meta: [10]u8
    at: int
    putLE(meta[:], &at, id, 8)
    meta[8], meta[9] = kind, u8(lane)
    digest: [32]u8 = sha256(base_copy[:], meta[:])
    return fmt.tprintf("ft-%x", digest)
}

@(private = "file")
fail :: proc(t: ^Transfer, text: string) {
    if t.state != .FAILED {
        t.state = .FAILED
        copy(t.error_text[:], text)
        t.error = string(t.error_text[:min(len(text), len(t.error_text))])
    }
}

// The chunk lane k carries: its index is lane + k * lanes.
@(private = "file")
laneChunks :: proc(t: ^Transfer, lane: int) -> u32 {
    if int(t.count) <= lane {
        return 0
    }
    return u32((int(t.count) - lane + t.lanes - 1) / t.lanes)
}

// The chunks before `start` are done already: the lanes count from there.
@(private = "file")
applyStart :: proc(t: ^Transfer) {
    first: int = int(t.start / TRANSFER_CHUNK)
    for l in 0 ..< t.lanes {
        t.lane_done[l] = u32((first - l + t.lanes - 1) / t.lanes) if first > l else 0
    }
    t.bytes_done = t.start
}

// A version that is above the last one written to the contract and above the clock.
@(private = "file")
nextVersion :: proc(last: ^u64) -> u64 {
    last^ = max(last^ + 1, fn.RoomWallMs())
    return last^
}

@(private = "file")
openBlob :: proc(t: ^Transfer, name: string) -> ^Light {
    light := new(Light)
    options: LightOptions = {poll_ms = t.options.poll_ms if t.options.poll_ms > 0 else 100, gateways = t.options.gateways, blob_contract = t.contract}
    if !LightOpen(light, name, options) {
        free(light)
        return nil
    }
    return light
}

@(private = "file")
openLanes :: proc(t: ^Transfer) -> bool {
    for l in 0 ..< t.lanes {
        t.lane[l] = openBlob(t, contractName(t.base_key, t.id, 'L', l))
        if t.lane[l] == nil {
            return false
        }
    }
    t.ack = openBlob(t, contractName(t.base_key, t.id, 'A', 0))
    return t.ack != nil
}

// ------------------------------------------------------------------------------------------------------------------ sealed states

// A state that holds one sealed message: version, magic, random nonce, ciphertext and tag. Used for the offer and the ack.
@(private = "file")
sealMessage :: proc(key: [32]u8, version: u64, magic: u32, plain: []u8, out: []u8) -> int {
    key_copy: [32]u8 = key
    at: int
    putLE(out, &at, version, 8)
    putLE(out, &at, u64(magic), 4)
    nonce: []u8 = out[at:at + 12]
    crypto.rand_bytes(nonce)
    at += 12
    context_: chacha20poly1305.Context
    chacha20poly1305.init(&context_, key_copy[:])
    tag: [16]u8
    aad: [4]u8 = {u8(magic), u8(magic >> 8), u8(magic >> 16), u8(magic >> 24)}
    chacha20poly1305.seal(&context_, out[at:at + len(plain)], tag[:], nonce, aad[:], plain)
    at += len(plain)
    copy(out[at:], tag[:])
    return at + 16
}

@(private = "file")
openMessage :: proc(key: [32]u8, state: []u8, magic: u32, plain: []u8) -> (length: int, ok: bool) {
    key_copy: [32]u8 = key
    if len(state) < TRANSFER_VERSION + 4 + 12 + 16 {
        return 0, false
    }
    at: int = TRANSFER_VERSION
    found, _ := getLE(state, &at, 4)
    if u32(found) != magic {
        return 0, false
    }
    nonce: []u8 = state[at:at + 12]
    at += 12
    cipher: []u8 = state[at:len(state) - 16]
    if len(cipher) > len(plain) {
        return 0, false
    }
    context_: chacha20poly1305.Context
    chacha20poly1305.init(&context_, key_copy[:])
    aad: [4]u8 = {u8(magic), u8(magic >> 8), u8(magic >> 16), u8(magic >> 24)}
    if !chacha20poly1305.open(&context_, plain[:len(cipher)], nonce, aad[:], cipher, state[len(state) - 16:]) {
        return 0, false
    }
    return len(cipher), true
}

// The state of one chunk: version, header (readable, authenticated), sealed bytes and tag.
@(private = "file")
sealChunk :: proc(t: ^Transfer, index: u32, plain: []u8, out: []u8, version: u64) -> int {
    at: int
    putLE(out, &at, version, 8)
    header_at: int = at
    putLE(out, &at, u64(MAGIC_CHUNK), 4)
    putLE(out, &at, t.id, 8)
    putLE(out, &at, u64(index), 4)
    putLE(out, &at, u64(t.count), 4)
    putLE(out, &at, t.size, 8)
    nonce: [12]u8
    nat: int
    putLE(nonce[:], &nat, u64(index), 4)
    key_copy: [32]u8 = t.key
    context_: chacha20poly1305.Context
    chacha20poly1305.init(&context_, key_copy[:])
    tag: [16]u8
    chacha20poly1305.seal(&context_, out[at:at + len(plain)], tag[:], nonce[:], out[header_at:at], plain)
    at += len(plain)
    copy(out[at:], tag[:])
    return at + 16
}

// The chunk in a lane state: its index and plain length in `scratch`, or ok false (not ours, torn, forged).
@(private = "file")
openChunk :: proc(t: ^Transfer, state: []u8) -> (index: u32, length: int, ok: bool) {
    if len(state) < TRANSFER_VERSION + TRANSFER_CHUNK_HEADER + 16 {
        return
    }
    at: int = TRANSFER_VERSION
    header: []u8 = state[at:at + TRANSFER_CHUNK_HEADER]
    magic, _ := getLE(state, &at, 4)
    id, _ := getLE(state, &at, 8)
    found, _ := getLE(state, &at, 4)
    count, _ := getLE(state, &at, 4)
    size, _ := getLE(state, &at, 8)
    if u32(magic) != MAGIC_CHUNK || id != t.id || u32(count) != t.count || size != t.size || u32(found) >= t.count {
        return
    }
    cipher: []u8 = state[at:len(state) - 16]
    if len(cipher) > TRANSFER_CHUNK {
        return
    }
    nonce: [12]u8
    nat: int
    putLE(nonce[:], &nat, found, 4)
    key_copy: [32]u8 = t.key
    context_: chacha20poly1305.Context
    chacha20poly1305.init(&context_, key_copy[:])
    if !chacha20poly1305.open(&context_, t.scratch[:len(cipher)], nonce[:], header, cipher, state[len(state) - 16:]) {
        return
    }
    return u32(found), len(cipher), true
}

// ------------------------------------------------------------------------------------------------------------------ opening

// Offers `size` bytes read through `source` to whoever knows `secret`. `contract` is the contract file (see freenet/tool/chunk) and must stay
// where it is. The lights open at once; `TransferUpdate` does the rest.
TransferSend :: proc(t: ^Transfer, secret: string, name: string, size: u64, contract: []u8, source: TransferSource, user: rawptr, options: TransferOptions = {}) -> bool {
    mem.zero_item(t)
    t.role, t.state, t.options, t.contract = .SEND, .OPENING, options, contract
    t.lanes = clamp(options.lanes if options.lanes > 0 else TRANSFER_LANES_DEFAULT, 1, TRANSFER_LANES_MAX)
    t.size, t.source, t.user = size, source, user
    t.count = u32((size + TRANSFER_CHUNK - 1) / TRANSFER_CHUNK)
    t.start = options.start - options.start % TRANSFER_CHUNK if options.start < size else 0
    applyStart(t)
    t.name_length = copy(t.name[:], name)
    id_bytes: [8]u8
    crypto.rand_bytes(id_bytes[:])
    at: int
    t.id, _ = getLE(id_bytes[:], &at, 8)
    prefix: string = "freenet-file-v1:"
    t.base_key = sha256(transmute([]u8)prefix, transmute([]u8)secret)
    idle: [8]u8
    at = 0
    putLE(idle[:], &at, t.id, 8)
    t.key = sha256(t.base_key[:], idle[:])
    t.offer = openBlob(t, contractName(t.base_key, 0, 'O', 0))
    if t.offer == nil || !openLanes(t) {
        fail(t, "cannot open the light nodes")
        return false
    }
    return true
}

// Waits for an offer made with `secret` and takes the file it names.
TransferReceive :: proc(t: ^Transfer, secret: string, contract: []u8, sink: TransferSink, user: rawptr, options: TransferOptions = {}) -> bool {
    mem.zero_item(t)
    t.role, t.state, t.options, t.contract = .RECEIVE, .OPENING, options, contract
    t.sink, t.user = sink, user
    prefix: string = "freenet-file-v1:"
    t.base_key = sha256(transmute([]u8)prefix, transmute([]u8)secret)
    t.offer = openBlob(t, contractName(t.base_key, 0, 'O', 0))
    if t.offer == nil {
        fail(t, "cannot open the light node")
        return false
    }
    return true
}

TransferClose :: proc(t: ^Transfer) {
    close :: proc(light: ^Light) {
        if light != nil {
            LightClose(light)
            free(light)
        }
    }
    close(t.offer)
    close(t.ack)
    for l in 0 ..< TRANSFER_LANES_MAX {
        close(t.lane[l])
    }
    t.offer, t.ack, t.lane = nil, nil, {}
}

// How far the file is: bytes through (sent and acknowledged, or written), the size, and whether it is over.
TransferProgress :: proc(t: ^Transfer) -> (done: u64, size: u64, finished: bool) {
    return t.bytes_done, t.size, t.state == .DONE
}

// Receiver: how many bytes from the start are all there (the chunks of the lanes arrive out of order; what lies beyond the first missing
// chunk cannot be trusted as a prefix). A file kept for a later resume is cut to this.
TransferContiguous :: proc(t: ^Transfer) -> u64 {
    first: u64 = max(u64)
    for l in 0 ..< t.lanes {
        first = min(first, u64(l) + u64(t.lane_done[l]) * u64(t.lanes))
    }
    return min(first * TRANSFER_CHUNK, t.size) if t.lanes > 0 else 0
}

// The name from the offer (receiver) or given (sender).
TransferName :: proc(t: ^Transfer) -> string {
    return string(t.name[:t.name_length])
}

// ------------------------------------------------------------------------------------------------------------------ running

@(private = "file")
updateLights :: proc(t: ^Transfer, now_ms: i64) {
    if t.offer != nil {
        LightUpdate(t.offer, now_ms)
    }
    if t.ack != nil {
        LightUpdate(t.ack, now_ms)
    }
    for l in 0 ..< t.lanes {
        if t.lane[l] != nil {
            LightUpdate(t.lane[l], now_ms)
        }
    }
}

@(private = "file")
allReady :: proc(t: ^Transfer) -> bool {
    if !LightReady(t.offer) || t.ack == nil || !LightReady(t.ack) {
        return false
    }
    for l in 0 ..< t.lanes {
        if t.lane[l] == nil || !LightReady(t.lane[l]) {
            return false
        }
    }
    return true
}

// Every frame, with a clock in milliseconds that only goes up.
TransferUpdate :: proc(t: ^Transfer, now_ms: i64) {
    if t.state == .IDLE || t.state == .DONE || t.state == .FAILED {
        return
    }
    t.now_ms = now_ms
    if t.progress_ms == 0 {
        t.progress_ms = now_ms
    }
    updateLights(t, now_ms)
    if t.state == .WIPING {
        if wipeStep(t, now_ms) || now_ms - t.wipe_ms > 8000 {
            t.state = .FAILED
        }
        return
    }
    switch t.role {
    case .SEND:
        sendUpdate(t, now_ms)
    case .RECEIVE:
        receiveUpdate(t, now_ms)
    case .NONE:
    }
    if t.state != .DONE && t.state != .FAILED && now_ms - t.progress_ms > TRANSFER_STALL_MS {
        fail(t, "no progress for two minutes")
    }
}

@(private = "file")
sendUpdate :: proc(t: ^Transfer, now_ms: i64) {
    if t.state == .OPENING {
        if !allReady(t) {
            return
        }
        // the offer: id, size, chunk size, chunks, lanes, name
        plain: [8 + 8 + 4 + 4 + 4 + 8 + 2 + TRANSFER_NAME_MAX]u8
        at: int
        putLE(plain[:], &at, t.id, 8)
        putLE(plain[:], &at, t.size, 8)
        putLE(plain[:], &at, TRANSFER_CHUNK, 4)
        putLE(plain[:], &at, u64(t.count), 4)
        putLE(plain[:], &at, u64(t.lanes), 4)
        putLE(plain[:], &at, t.start, 8)
        putLE(plain[:], &at, u64(t.name_length), 2)
        copy(plain[at:], t.name[:t.name_length])
        at += t.name_length
        length: int = sealMessage(t.base_key, nextVersion(&t.offer_version), MAGIC_OFFER, plain[:at], t.offer_state[:])
        if !LightBlobPut(t.offer, t.offer_state[:length], now_ms) {
            return
        }
        t.state = .RUNNING
        t.active = true
        t.progress_ms = now_ms
    }
    if t.state == .RUNNING || t.state == .FINISHING {
        // what the receiver says: how many chunks of each lane it has written
        if state, changes := LightBlob(t.ack); changes != t.ack_changes {
            t.ack_changes = changes
            plain: [48]u8
            if length, ok := openMessage(t.base_key, state, MAGIC_ACK, plain[:]); ok && length >= 8 + 4 * t.lanes {
                at: int
                id, _ := getLE(plain[:], &at, 8)
                if id == t.id {
                    for l in 0 ..< t.lanes {
                        progress, _ := getLE(plain[:], &at, 4)
                        if u32(progress) > t.lane_done[l] {
                            t.lane_done[l] = min(u32(progress), laneChunks(t, l))
                            t.lane_busy[l] = false
                            t.progress_ms = now_ms
                        }
                    }
                }
            }
        }
    }
    if t.state == .RUNNING {
        finished: bool = true
        t.bytes_done = 0
        for l in 0 ..< t.lanes {
            t.bytes_done += u64(t.lane_done[l]) * TRANSFER_CHUNK
            if t.lane_done[l] >= laneChunks(t, l) {
                continue
            }
            finished = false
            sendLane(t, l, now_ms)
        }
        t.bytes_done = min(t.bytes_done, t.size)
        if finished {
            t.bytes_done = t.size
            t.state = .FINISHING
        }
    }
    if t.state == .FINISHING && wipeStep(t, now_ms) {
        t.state = .DONE
    }
}

// Leaves nothing of the file in the contracts: every lane and the offer get a state of a version only (newer than what is there, by the
// clock; a peer whose clock runs far ahead can keep its last chunk, it is sealed and the network forgets contracts nobody reads). First call
// waits until the lights are ready and idle, then puts; true once the puts are through.
@(private = "file")
wipeStep :: proc(t: ^Transfer, now_ms: i64) -> bool {
    if !t.wiped {
        ready: bool = t.offer != nil && !LightBlobSending(t.offer) && LightReady(t.offer)
        for l in 0 ..< t.lanes {
            ready &&= t.lane[l] != nil && !LightBlobSending(t.lane[l]) && LightReady(t.lane[l])
        }
        if !ready {
            return false
        }
        for l in 0 ..< t.lanes {
            at: int
            putLE(t.lane_buffer[l][:], &at, nextVersion(&t.lane_version[l]), 8)
            LightBlobPut(t.lane[l], t.lane_buffer[l][:TRANSFER_VERSION], now_ms)
        }
        at: int
        putLE(t.offer_state[:], &at, nextVersion(&t.offer_version), 8)
        LightBlobPut(t.offer, t.offer_state[:TRANSFER_VERSION], now_ms)
        t.wiped = true
        return false
    }
    sending: bool = LightBlobSending(t.offer)
    for l in 0 ..< t.lanes {
        sending ||= LightBlobSending(t.lane[l])
    }
    return !sending
}

// A transfer that ends before its end (cancelled, failed, the other side gone) wipes what it put: the state becomes WIPING until the puts are
// through or 8 s passed, then FAILED. Nothing was put before RUNNING, so it ends at once then.
TransferWipe :: proc(t: ^Transfer, now_ms: i64) {
    if !t.active || t.wiped || t.state == .DONE || t.state == .WIPING {
        return
    }
    if t.error == "" {
        fail(t, "stopped")
    }
    t.state = .WIPING
    t.progress_ms = now_ms
    t.wipe_ms = now_ms
}

// Starts or repeats the chunk this lane is waiting to get through.
@(private = "file")
sendLane :: proc(t: ^Transfer, l: int, now_ms: i64) {
    light: ^Light = t.lane[l]
    if LightBlobSending(light) || !LightReady(light) {
        return
    }
    if t.lane_busy[l] {
        if now_ms - t.lane_put_ms[l] < TRANSFER_RESEND_MS {
            return
        }
        // no ack in time: the same sealed bytes again under a newer version
        at: int
        putLE(t.lane_buffer[l][:], &at, nextVersion(&t.lane_version[l]), 8)
        if LightBlobPut(light, t.lane_buffer[l][:t.lane_length[l]], now_ms) {
            t.lane_put_ms[l] = now_ms
        }
        return
    }
    index: u32 = u32(l) + t.lane_done[l] * u32(t.lanes)
    offset: u64 = u64(index) * TRANSFER_CHUNK
    wanted: int = int(min(u64(TRANSFER_CHUNK), t.size - offset))
    if t.source(t.user, offset, t.scratch[:wanted]) != wanted {
        fail(t, "the file could not be read")
        return
    }
    length: int = sealChunk(t, index, t.scratch[:wanted], t.lane_buffer[l][:], nextVersion(&t.lane_version[l]))
    t.lane_length[l] = length
    if LightBlobPut(light, t.lane_buffer[l][:length], now_ms) {
        t.lane_busy[l] = true
        t.lane_put_ms[l] = now_ms
    }
}

@(private = "file")
receiveUpdate :: proc(t: ^Transfer, now_ms: i64) {
    if t.state == .OPENING {
        if t.ack == nil {
            // the offer is awaited
            state, changes := LightBlob(t.offer)
            if changes == t.offer_changes {
                return
            }
            t.offer_changes = changes
            plain: [8 + 8 + 4 + 4 + 4 + 8 + 2 + TRANSFER_NAME_MAX]u8
            length, ok := openMessage(t.base_key, state, MAGIC_OFFER, plain[:])
            if !ok || length < 38 {
                return
            }
            at: int
            id, _ := getLE(plain[:], &at, 8)
            size, _ := getLE(plain[:], &at, 8)
            chunk, _ := getLE(plain[:], &at, 4)
            count, _ := getLE(plain[:], &at, 4)
            lanes, _ := getLE(plain[:], &at, 4)
            start, _ := getLE(plain[:], &at, 8)
            name_length, _ := getLE(plain[:], &at, 2)
            if chunk != TRANSFER_CHUNK || lanes < 1 || lanes > TRANSFER_LANES_MAX || int(name_length) > TRANSFER_NAME_MAX || at + int(name_length) > length ||
               u64(count) != (size + TRANSFER_CHUNK - 1) / TRANSFER_CHUNK || start % TRANSFER_CHUNK != 0 || start > 0 && start >= size {
                return
            }
            t.id, t.size, t.count, t.lanes, t.start = id, size, u32(count), int(lanes), start
            applyStart(t)
            t.name_length = copy(t.name[:], plain[at:at + int(name_length)])
            id_bytes: [8]u8
            nat: int
            putLE(id_bytes[:], &nat, id, 8)
            t.key = sha256(t.base_key[:], id_bytes[:])
            if !openLanes(t) {
                fail(t, "cannot open the light nodes")
                return
            }
            t.progress_ms = now_ms
            if count == 0 {
                t.state = .DONE
            }
            return
        }
        if allReady(t) {
            t.state = .RUNNING
            t.active = true
            t.progress_ms = now_ms
        }
        return
    }
    if t.state == .RUNNING {
        total: u32
        for l in 0 ..< t.lanes {
            state, changes := LightBlob(t.lane[l])
            if changes != t.lane_changes[l] {
                t.lane_changes[l] = changes
                if index, length, ok := openChunk(t, state); ok && int(index) % t.lanes == l && index == u32(l) + t.lane_done[l] * u32(t.lanes) {
                    if !t.sink(t.user, u64(index) * TRANSFER_CHUNK, t.scratch[:length]) {
                        fail(t, "the file could not be written")
                        return
                    }
                    t.lane_done[l] += 1
                    t.bytes_done += u64(length)
                    t.ack_dirty = true
                    t.progress_ms = now_ms
                }
            }
            total += t.lane_done[l]
        }
        if t.ack_dirty && !LightBlobSending(t.ack) && LightReady(t.ack) {
            plain: [8 + 4 * TRANSFER_LANES_MAX]u8
            at: int
            putLE(plain[:], &at, t.id, 8)
            for l in 0 ..< t.lanes {
                putLE(plain[:], &at, u64(t.lane_done[l]), 4)
            }
            length: int = sealMessage(t.base_key, nextVersion(&t.ack_version), MAGIC_ACK, plain[:at], t.ack_state[:])
            if LightBlobPut(t.ack, t.ack_state[:length], now_ms) {
                t.ack_dirty = false
            }
        }
        if total == t.count {
            t.state = .FINISHING
        }
        return
    }
    if t.state == .FINISHING {
        // the last ack has to reach the sender before this side goes away
        if t.ack_dirty && !LightBlobSending(t.ack) {
            plain: [8 + 4 * TRANSFER_LANES_MAX]u8
            at: int
            putLE(plain[:], &at, t.id, 8)
            for l in 0 ..< t.lanes {
                putLE(plain[:], &at, u64(t.lane_done[l]), 4)
            }
            length: int = sealMessage(t.base_key, nextVersion(&t.ack_version), MAGIC_ACK, plain[:at], t.ack_state[:])
            if LightBlobPut(t.ack, t.ack_state[:length], now_ms) {
                t.ack_dirty = false
            }
        } else if !t.ack_dirty && !LightBlobSending(t.ack) && wipeStep(t, now_ms) {
            t.state = .DONE             // the lanes are wiped here too: the sender may be gone
        }
    }
}

// ------------------------------------------------------------------------------------------------------------------ tests

@(test)
TransferSealedMessagesTest :: proc(t: ^testing.T) {
    key: [32]u8
    crypto.rand_bytes(key[:])
    plain: []u8 = transmute([]u8)string("a sealed offer")
    state: [128]u8
    length: int = sealMessage(key, 5, MAGIC_OFFER, plain, state[:])
    out: [64]u8
    got, ok := openMessage(key, state[:length], MAGIC_OFFER, out[:])
    testing.expect(t, ok)
    testing.expect_value(t, string(out[:got]), "a sealed offer")
    _, ok = openMessage(key, state[:length], MAGIC_ACK, out[:])
    testing.expect(t, !ok, "another kind of message is not accepted")
    state[length - 1] ~= 1
    _, ok = openMessage(key, state[:length], MAGIC_OFFER, out[:])
    testing.expect(t, !ok, "a changed tag is refused")
}

@(test)
TransferChunkRoundTripTest :: proc(t: ^testing.T) {
    transfer := new(Transfer)
    defer free(transfer)
    crypto.rand_bytes(transfer.key[:])
    transfer.id, transfer.size, transfer.count, transfer.lanes = 77, TRANSFER_CHUNK + 10, 2, 2
    data: [100]u8
    for i in 0 ..< len(data) {
        data[i] = u8(i)
    }
    state: [TRANSFER_STATE_MAX]u8
    length: int = sealChunk(transfer, 1, data[:], state[:], 9)
    index, plain_length, ok := openChunk(transfer, state[:length])
    testing.expect(t, ok)
    testing.expect_value(t, index, 1)
    testing.expect_value(t, plain_length, 100)
    testing.expect_value(t, transfer.scratch[99], 99)
    state[TRANSFER_VERSION + 5] ~= 1                    // the header is authenticated too: another transfer id
    _, _, ok = openChunk(transfer, state[:length])
    testing.expect(t, !ok)
    transfer.count = 5
    testing.expect_value(t, laneChunks(transfer, 0), 3)
    testing.expect_value(t, laneChunks(transfer, 1), 2)
}

// Memory as the file, for the tests.
@(private = "file")
TestFile :: struct {
    data: []u8,
}

@(private = "file")
testSource :: proc(user: rawptr, offset: u64, out: []u8) -> int {
    file: ^TestFile = cast(^TestFile)user
    return copy(out, file.data[offset:])
}

@(private = "file")
testSink :: proc(user: rawptr, offset: u64, data: []u8) -> bool {
    file: ^TestFile = cast(^TestFile)user
    if int(offset) + len(data) > len(file.data) {
        return false
    }
    copy(file.data[offset:], data)
    return true
}

// A file of 300 kB through two lanes of the fake gateway that runs the blob contract (it also drops the first copy of some packets, so
// resends are part of the run): the bytes arrive equal, the contracts are wiped at the end.
@(test)
TransferFakeGatewayTest :: proc(t: ^testing.T) {
    transferThroughFake(t, 3290, 0)
}

// The head of the file (two chunks) arrived another way: the contracts carry the rest, the receiver's file is whole.
@(test)
TransferFromStartTest :: proc(t: ^testing.T) {
    transferThroughFake(t, 3288, 2 * TRANSFER_CHUNK)
}

@(private = "file")
transferThroughFake :: proc(t: ^testing.T, port: int, start: u64) {
    gateway := new(FakeGateway)
    defer free(gateway)
    if !FakeGatewayStart(gateway, port) {
        testing.fail_now(t, "the fake gateway could not bind")
    }
    defer net.close(gateway.socket)
    contract: []u8 = fn.CHUNK_CONTRACT
    FakeGatewayBlobs(gateway, contract)
    list: [1]Gateway = {{fmt.tprintf("127.0.0.1:%d", port), string(gateway.public_hex[:])}}
    original: []u8 = make([]u8, 300 * 1024 + 123)
    copied: []u8 = make([]u8, len(original))
    defer delete(original)
    defer delete(copied)
    crypto.rand_bytes(original)
    copy(copied[:start], original[:start])
    out, in_: TestFile = {original}, {copied}
    sender, receiver := new(Transfer), new(Transfer)
    defer free(sender)
    defer free(receiver)
    secret: string = "a secret for the test"
    options: TransferOptions = {lanes = 2, poll_ms = 50, gateways = list[:], start = start}
    testing.expect(t, TransferSend(sender, secret, "test.bin", u64(len(original)), contract, testSource, &out, options))
    testing.expect(t, TransferReceive(receiver, secret, contract, testSink, &in_, options))
    started: time.Tick = time.tick_now()
    for (sender.state != .DONE || receiver.state != .DONE) && sender.state != .FAILED && receiver.state != .FAILED {
        now: i64 = i64(time.duration_milliseconds(time.tick_since(started)))
        if now > 90_000 {
            break
        }
        FakeGatewayPump(gateway)
        TransferUpdate(sender, now)
        TransferUpdate(receiver, now)
        time.sleep(time.Millisecond)
    }
    testing.expect_value(t, sender.state, TransferState.DONE)
    testing.expect_value(t, receiver.state, TransferState.DONE)
    testing.expect(t, mem.compare(original, copied) == 0, "the bytes arrive equal")
    testing.expect_value(t, TransferName(receiver), "test.bin")
    wiped: int
    for &blob in gateway.blobs {
        if blob.used && blob.length == TRANSFER_VERSION {
            wiped += 1
        }
    }
    testing.expect_value(t, wiped, 3)               // the two lanes and the offer hold only a version
    TransferClose(sender)
    TransferClose(receiver)
}

// A transfer that is stopped half way empties the contracts it filled: after TransferWipe no lane or offer holds a chunk.
@(test)
TransferWipeTest :: proc(t: ^testing.T) {
    gateway := new(FakeGateway)
    defer free(gateway)
    if !FakeGatewayStart(gateway, 3286) {
        testing.fail_now(t, "the fake gateway could not bind")
    }
    defer net.close(gateway.socket)
    contract: []u8 = fn.CHUNK_CONTRACT
    FakeGatewayBlobs(gateway, contract)
    list: [1]Gateway = {{"127.0.0.1:3286", string(gateway.public_hex[:])}}
    original: []u8 = make([]u8, 900 * 1024)
    copied: []u8 = make([]u8, len(original))
    defer delete(original)
    defer delete(copied)
    crypto.rand_bytes(original)
    out, in_: TestFile = {original}, {copied}
    sender, receiver := new(Transfer), new(Transfer)
    defer free(sender)
    defer free(receiver)
    options: TransferOptions = {lanes = 2, poll_ms = 50, gateways = list[:]}
    testing.expect(t, TransferSend(sender, "wipe secret", "w.bin", u64(len(original)), contract, testSource, &out, options))
    testing.expect(t, TransferReceive(receiver, "wipe secret", contract, testSink, &in_, options))
    started: time.Tick = time.tick_now()
    stopped: bool
    for {
        now: i64 = i64(time.duration_milliseconds(time.tick_since(started)))
        if now > 60_000 {
            break
        }
        FakeGatewayPump(gateway)
        TransferUpdate(sender, now)
        TransferUpdate(receiver, now)
        if !stopped && receiver.bytes_done >= 2 * TRANSFER_CHUNK {
            TransferWipe(sender, now)
            TransferWipe(receiver, now)
            stopped = true
        }
        if stopped && sender.state != .WIPING && receiver.state != .WIPING {
            break
        }
        time.sleep(time.Millisecond)
    }
    testing.expect(t, stopped, "the transfer got going")
    testing.expect_value(t, sender.state, TransferState.FAILED)
    big: int
    for &blob in gateway.blobs {
        if blob.used && blob.length > 100 {
            big += 1
        }
    }
    testing.expect_value(t, big, 0)                 // no chunk is left in any contract
    TransferClose(sender)
    TransferClose(receiver)
}
