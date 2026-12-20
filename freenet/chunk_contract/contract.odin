package chunk_contract

// A Freenet contract written in Odin (WASM, `freestanding_wasm32`): the state is ONE blob of bytes, an update with a newer version replaces it. It exists to
// measure how fast the network moves a big state in one streamed update (the room contract takes 500 byte notes, one UPDATE each, about 7
// a second); it is no finished storage. Build: `odin run freenet/tool/chunk -- build` (see freenet/AGENTS.md).
//
// The host talks to a contract through a small ABI (freenet-stdlib, `memory/buf.rs` and `contract_interface/wasm_interface.rs`, read as
// behaviour): the host asks `__frnt__initiate_buffer` for a buffer and fills it with `[total u32 LE][bytes...]`, the contract reads it and,
// when the buffer runs dry, calls the import `__frnt__fill_buffer(id, buffer)` until `total` bytes are in. The answer of each exported
// function is a pointer to `{ptr i64, kind i32, size u32}`, the bytes at `ptr` being the bincode of a Result.
//
// Memory: bump arenas over two static regions. The buffers of the host live in one, in two halves that take turns (see rotateBuffers), the
// data of one call in the other, reset when the call starts.

import "base:intrinsics"

BUFFER_REGION :: 4 * 1024 * 1024
SCRATCH_REGION :: 6 * 1024 * 1024

buffer_region: [BUFFER_REGION]u8
buffer_used: int
buffer_limit: int = BUFFER_REGION / 2         // the buffers of the next call go to the half that this call is not in
scratch_region: [SCRATCH_REGION]u8
scratch_used: int
instance_id: i64

foreign import io "freenet_contract_io"

@(default_calling_convention = "c")
foreign io {
    @(link_name = "__frnt__fill_buffer")
    fill_buffer :: proc(id: i64, buffer: i64) -> u32 ---
}

// A buffer as the host sees it: pointers (wasm32 addresses, widened to i64) to its bytes and to its read and write counters.
BufferBuilder :: struct #packed {
    start: i64,
    capacity: u32,
    _pad: u32,
    last_read: i64,
    last_write: i64,
}

#assert(size_of(BufferBuilder) == 32)

// Result of every exported function.
Result :: struct {
    ptr: i64,
    kind: i32,
    size: u32,
}

KIND_VALIDATE_STATE :: 0
KIND_UPDATE_STATE :: 2
KIND_SUMMARIZE_STATE :: 3
KIND_STATE_DELTA :: 4

bufferAlloc :: proc "contextless" (size: int) -> rawptr {
    at: int = (buffer_used + 15) &~ 15
    if at + size > buffer_limit {
        return nil
    }
    buffer_used = at + size
    return &buffer_region[at]
}

scratchAlloc :: proc "contextless" (size: int) -> rawptr {
    at: int = (scratch_used + 15) &~ 15
    if at + size > len(scratch_region) {
        return nil
    }
    scratch_used = at + size
    return &scratch_region[at]
}

// The host asks for new buffers before every call and never gives them back. An instance may live for several calls, so the region is
// two halves: a call finds its own buffers (`argument` points into one) and the next call's go to the other half, which is free again.
rotateBuffers :: proc "contextless" (argument: i64) {
    half: int = BUFFER_REGION / 2
    base: uintptr = uintptr(&buffer_region[0])
    if uintptr(argument) < base + uintptr(half) {
        buffer_used, buffer_limit = half, BUFFER_REGION
    } else {
        buffer_used, buffer_limit = 0, half
    }
}

@(export, link_name = "__frnt_set_id")
set_id :: proc "c" (id: i64) {
    instance_id = id
}

@(export, link_name = "__frnt__initiate_buffer")
initiate_buffer :: proc "c" (capacity: u32) -> i64 {
    data: rawptr = bufferAlloc(int(capacity))
    reads: ^u32 = cast(^u32)bufferAlloc(4)
    writes: ^u32 = cast(^u32)bufferAlloc(4)
    builder: ^BufferBuilder = cast(^BufferBuilder)bufferAlloc(size_of(BufferBuilder))
    if data == nil || reads == nil || writes == nil || builder == nil {
        return 0
    }
    reads^, writes^ = 0, 0
    builder^ = {start = i64(uintptr(data)), capacity = capacity, last_read = i64(uintptr(reads)), last_write = i64(uintptr(writes))}
    return i64(uintptr(builder))
}

// Reads a whole streamed argument into the scratch region. Returns nil when the host sends less than it promised or nothing fits.
readAll :: proc "contextless" (pointer: i64) -> []u8 {
    builder: ^BufferBuilder = cast(^BufferBuilder)uintptr(pointer)
    start: [^]u8 = cast([^]u8)uintptr(builder.start)
    total: int = int(start[0]) | int(start[1]) << 8 | int(start[2]) << 16 | int(start[3]) << 24
    reads: ^u32 = cast(^u32)uintptr(builder.last_read)
    writes: ^u32 = cast(^u32)uintptr(builder.last_write)
    reads^ = 4
    out: [^]u8 = cast([^]u8)scratchAlloc(max(total, 1))
    if out == nil {
        return nil
    }
    got: int
    for got < total {
        available: int = int(writes^) - int(reads^)
        if available <= 0 {
            filled: u32 = fill_buffer(instance_id, pointer)
            if filled == 0 {
                return nil
            }
            available = int(filled)
        }
        count: int = min(available, total - got)
        for i in 0 ..< count {
            out[got + i] = start[int(reads^) + i]
        }
        reads^ += u32(count)
        got += count
    }
    return out[:total]
}

putU32 :: proc "contextless" (out: [^]u8, at: ^int, value: u32) {
    for i in 0 ..< 4 {
        out[at^ + i] = u8(value >> (8 * u32(i)))
    }
    at^ += 4
}

putU64 :: proc "contextless" (out: [^]u8, at: ^int, value: u64) {
    putU32(out, at, u32(value))
    putU32(out, at, u32(value >> 32))
}

getU32 :: proc "contextless" (data: []u8, at: ^int) -> (value: u32, ok: bool) {
    if at^ + 4 > len(data) {
        return 0, false
    }
    value = u32(data[at^]) | u32(data[at^ + 1]) << 8 | u32(data[at^ + 2]) << 16 | u32(data[at^ + 3]) << 24
    at^ += 4
    return value, true
}

getU64 :: proc "contextless" (data: []u8, at: ^int) -> (value: u64, ok: bool) {
    low, low_ok := getU32(data, at)
    high, high_ok := getU32(data, at)
    return u64(low) | u64(high) << 32, low_ok && high_ok
}

// `Result<_, ContractError>` as the host reads it: the bincode in the scratch region, described by a Result record. `Ok` is tag 0.
finish :: proc "contextless" (kind: i32, body: []u8) -> i64 {
    result: ^Result = cast(^Result)scratchAlloc(size_of(Result))
    if result == nil {
        return 0
    }
    result^ = {ptr = i64(uintptr(raw_data(body))), kind = kind, size = u32(len(body))}
    return i64(uintptr(result))
}

// An answer that is `Ok(bytes)`: [u32 0][u64 length][bytes] (StateSummary, StateDelta).
answerBytes :: proc "contextless" (kind: i32, bytes: []u8) -> i64 {
    out: [^]u8 = cast([^]u8)scratchAlloc(12 + len(bytes))
    if out == nil {
        return 0
    }
    at: int
    putU32(out, &at, 0)
    putU64(out, &at, u64(len(bytes)))
    for i in 0 ..< len(bytes) {
        out[at + i] = bytes[i]
    }
    return finish(kind, out[:12 + len(bytes)])
}

@(export, link_name = "validate_state")
validate_state :: proc "c" (parameters: i64, state: i64, related: i64) -> i64 {
    scratch_used = 0
    rotateBuffers(parameters)
    // read what the host streams even though a blob needs none of it: the host keeps the rest of a long input until it is asked for
    _ = readAll(parameters)
    _ = readAll(state)
    _ = readAll(related)
    out: [^]u8 = cast([^]u8)scratchAlloc(8)
    if out == nil {
        return 0
    }
    at: int
    putU32(out, &at, 0)                 // Ok
    putU32(out, &at, 0)                 // ValidateResult::Valid
    return finish(KIND_VALIDATE_STATE, out[:8])
}

// The first 8 bytes of a state are its version (little endian, a wall clock in milliseconds by convention); a state shorter than that has
// version 0. The newest version wins and a tie keeps the state that is there, so an old or repeated update (a peer creating the contract
// with an empty state, a late retransmission) can never replace newer data.
versionOf :: proc "contextless" (state: []u8) -> u64 {
    if len(state) < 8 {
        return 0
    }
    at: int
    value, _ := getU64(state, &at)
    return value
}

// The update takes the newest of the states and deltas it carries (`Vec<UpdateData>`: State 0, Delta 1, StateAndDelta 2) when it is newer than the current one.
@(export, link_name = "update_state")
update_state :: proc "c" (parameters: i64, state: i64, updates: i64) -> i64 {
    scratch_used = 0
    rotateBuffers(parameters)
    current: []u8 = readAll(state)
    _ = readAll(parameters)
    data: []u8 = readAll(updates)
    if data == nil {
        return 0
    }
    at: int
    count, _ := getU64(data, &at)
    chosen: []u8 = current
    for _ in 0 ..< count {
        tag, ok := getU32(data, &at)
        if !ok {
            return 0
        }
        switch tag {
        case 0, 1:                      // State(bytes) / Delta(bytes)
        case 2:                         // StateAndDelta { state, delta }: both are the new state for a blob, the delta is the newer
            length, _ := getU64(data, &at)
            at += int(length)
        case:
            return 0                    // related contracts: none
        }
        length, length_ok := getU64(data, &at)
        if !length_ok || at + int(length) > len(data) {
            return 0
        }
        if candidate := data[at:at + int(length)]; versionOf(candidate) > versionOf(chosen) {
            chosen = candidate
        }
        at += int(length)
    }
    // Ok(UpdateModification { new_state: Some(bytes), related: [] })
    out: [^]u8 = cast([^]u8)scratchAlloc(4 + 1 + 8 + len(chosen) + 8)
    if out == nil {
        return 0
    }
    w: int
    putU32(out, &w, 0)
    out[w] = 1
    w += 1
    putU64(out, &w, u64(len(chosen)))
    for i in 0 ..< len(chosen) {
        out[w + i] = chosen[i]
    }
    w += len(chosen)
    putU64(out, &w, 0)
    return finish(KIND_UPDATE_STATE, out[:w])
}

// The summary of a state: its length and a 64 bit FNV-1a of it (16 bytes), enough for two peers to see that they hold the same blob.
@(export, link_name = "summarize_state")
summarize_state :: proc "c" (parameters: i64, state: i64) -> i64 {
    scratch_used = 0
    rotateBuffers(parameters)
    _ = readAll(parameters)
    bytes: []u8 = readAll(state)
    hash: u64 = 0xcbf29ce484222325
    for value in bytes {
        hash = (hash ~ u64(value)) * 0x100000001b3
    }
    summary: [^]u8 = cast([^]u8)scratchAlloc(16)
    if summary == nil {
        return 0
    }
    at: int
    putU64(summary, &at, u64(len(bytes)))
    putU64(summary, &at, hash)
    return answerBytes(KIND_SUMMARIZE_STATE, summary[:16])
}

// The delta against a summary is the whole state (a blob has no parts).
@(export, link_name = "get_state_delta")
get_state_delta :: proc "c" (parameters: i64, state: i64, summary: i64) -> i64 {
    scratch_used = 0
    rotateBuffers(parameters)
    _ = readAll(parameters)
    bytes: []u8 = readAll(state)
    _ = readAll(summary)
    return answerBytes(KIND_STATE_DELTA, bytes)
}
