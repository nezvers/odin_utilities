package freenet

// A client of a local Freenet node (https://freenet.org), written from its wire format: the node listens for a WebSocket on
// 127.0.0.1:7509 at /v1/contract/command?encodingProtocol=native and speaks bincode 1.x (fixed width little endian integers, u64
// lengths, u32 enum variant numbers). Only what an application needs for a shared state is here: put a contract, get, subscribe,
// update, and the answers to them. No allocation: requests are written into the caller's buffer, answers are read in place.
//
// The encoding was checked against the bytes the Rust library (freenet-stdlib 0.8) produces for the same requests, see freenet_test.odin.

import blake3 "../openid_connect/blake3_hash"

HASH_SIZE :: 32
KEY_SIZE :: 2 * HASH_SIZE

// What names a contract: the instance id, blake3(code hash, parameters), and the hash of its code. Base58 is how people write the id.
ContractKey :: struct {
    id: [HASH_SIZE]u8,
    code_hash: [HASH_SIZE]u8,
}

// A contract file as `fdev build` writes it: 8 bytes (version), the 32 byte code hash, then the Wasm module.
CONTRACT_FILE_HEADER :: 8 + HASH_SIZE

ContractFile :: struct {
    code_hash: [HASH_SIZE]u8,
    wasm: []u8,
}

ContractFileParse :: proc(file: []u8) -> (contract: ContractFile, ok: bool) {
    if len(file) <= CONTRACT_FILE_HEADER {
        return
    }
    copy(contract.code_hash[:], file[8:CONTRACT_FILE_HEADER])
    contract.wasm = file[CONTRACT_FILE_HEADER:]
    return contract, true
}

// The key of a contract file with these parameters. The parameters tell contracts of one code apart (a room has its name's hash).
ContractKeyOf :: proc(code_hash: [HASH_SIZE]u8, parameters: []u8) -> (key: ContractKey) {
    hasher: blake3.Blake3Hasher
    blake3.Blake3Init(&hasher)
    code_copy: [HASH_SIZE]u8 = code_hash
    blake3.Blake3Update(&hasher, code_copy[:])
    blake3.Blake3Update(&hasher, parameters)
    blake3.Blake3Final(&hasher, key.id[:])
    key.code_hash = code_hash
    return
}

// ---------------------------------------------------------------------------------------------------------------- writing

Out :: struct {
    data: []u8,
    length: int,
    failed: bool,
}

@(private)
outBytes :: proc(out: ^Out, bytes: []u8) {
    if out.failed || out.length + len(bytes) > len(out.data) {
        out.failed = true
        return
    }
    copy(out.data[out.length:], bytes)
    out.length += len(bytes)
}

@(private)
outU32 :: proc(out: ^Out, value: u32) {
    bytes: [4]u8 = {u8(value), u8(value >> 8), u8(value >> 16), u8(value >> 24)}
    outBytes(out, bytes[:])
}

@(private)
outU64 :: proc(out: ^Out, value: u64) {
    bytes: [8]u8
    for i in 0 ..< 8 {
        bytes[i] = u8(value >> uint(8 * i))
    }
    outBytes(out, bytes[:])
}

@(private)
outBool :: proc(out: ^Out, value: bool) {
    outBytes(out, {1 if value else 0})
}

// A byte string: u64 length, then the bytes.
@(private)
outBlob :: proc(out: ^Out, bytes: []u8) {
    outU64(out, u64(len(bytes)))
    outBytes(out, bytes)
}

@(private)
outKey :: proc(out: ^Out, key: ContractKey) {
    key_copy: ContractKey = key
    outBytes(out, key_copy.id[:])
    outBytes(out, key_copy.code_hash[:])
}

// The numbers of the variants, in the order of freenet-stdlib's enums.
@(private)
REQUEST_CONTRACT :: 1
@(private)
REQUEST_CLOSE :: 5
@(private)
CONTRACT_PUT :: 0
@(private)
CONTRACT_UPDATE :: 1
@(private)
CONTRACT_GET :: 2
@(private)
CONTRACT_SUBSCRIBE :: 3

// Each Request* writes a whole message into `buffer` and returns its bytes (empty when the buffer is too small).

// Stores a contract (the Wasm of `contract`, with `parameters`) and its first state; with `subscribe` the node also tells about changes.
RequestPut :: proc(buffer: []u8, contract: ContractFile, parameters: []u8, state: []u8, subscribe: bool) -> []u8 {
    out: Out = {data = buffer}
    key: ContractKey = ContractKeyOf(contract.code_hash, parameters)
    code_hash: [HASH_SIZE]u8 = contract.code_hash
    outU32(&out, REQUEST_CONTRACT)
    outU32(&out, CONTRACT_PUT)
    outU32(&out, 0)                                 // ContractContainer::Wasm
    outU32(&out, 0)                                 // its API version, V1
    outBlob(&out, contract.wasm)
    outBytes(&out, code_hash[:])
    outBlob(&out, parameters)
    outKey(&out, key)
    outBlob(&out, state)
    outU64(&out, 0)                                 // related contracts: none
    outBool(&out, subscribe)
    outBool(&out, false)                            // blocking subscribe
    return out.data[:out.length] if !out.failed else nil
}

RequestGet :: proc(buffer: []u8, key: ContractKey) -> []u8 {
    out: Out = {data = buffer}
    key_copy: ContractKey = key
    outU32(&out, REQUEST_CONTRACT)
    outU32(&out, CONTRACT_GET)
    outBytes(&out, key_copy.id[:])
    outBool(&out, false)                            // return the code too
    outBool(&out, false)                            // subscribe
    outBool(&out, false)                            // blocking subscribe
    return out.data[:out.length] if !out.failed else nil
}

RequestSubscribe :: proc(buffer: []u8, key: ContractKey) -> []u8 {
    out: Out = {data = buffer}
    key_copy: ContractKey = key
    outU32(&out, REQUEST_CONTRACT)
    outU32(&out, CONTRACT_SUBSCRIBE)
    outBytes(&out, key_copy.id[:])
    outBool(&out, false)                            // no summary: the whole state comes first
    return out.data[:out.length] if !out.failed else nil
}

// Offers a state (or a delta: the contract decides what it makes of it) to be merged into the contract's.
RequestUpdate :: proc(buffer: []u8, key: ContractKey, state: []u8) -> []u8 {
    out: Out = {data = buffer}
    outU32(&out, REQUEST_CONTRACT)
    outU32(&out, CONTRACT_UPDATE)
    outKey(&out, key)
    outU32(&out, 0)                                 // UpdateData::State
    outBlob(&out, state)
    return out.data[:out.length] if !out.failed else nil
}

RequestClose :: proc(buffer: []u8) -> []u8 {
    out: Out = {data = buffer}
    outU32(&out, REQUEST_CLOSE)
    return out.data[:out.length] if !out.failed else nil
}

// ---------------------------------------------------------------------------------------------------------------- reading

ResponseKind :: enum {
    INVALID,                // not a message this client understands (a streamed answer, a delegate answer, a truncated message)
    OK,                     // something without an answer worked
    FAILED,                 // the node says no: `message` has the reason
    GET,                    // `state` is the state of `key`
    PUT,                    // the contract is stored
    NOTIFICATION,           // a subscribed contract changed: `state` is the new state, or the delta when `is_delta`
    UPDATED,                // an update request was accepted: `state` is the summary
    SUBSCRIBED,             // `flag` says whether the subscription is on
    NOT_FOUND,              // no node has the contract (`key.id` only)
    UNSUBSCRIBED,
}

Response :: struct {
    kind: ResponseKind,
    key: ContractKey,
    state: []u8,            // points into the message that was parsed
    is_delta: bool,
    flag: bool,
    message: string,        // the reason of a failure: for the errors that carry one
}

@(private)
In :: struct {
    data: []u8,
    at: int,
    failed: bool,
}

@(private)
inU32 :: proc(in_: ^In) -> u32 {
    if in_.failed || in_.at + 4 > len(in_.data) {
        in_.failed = true
        return 0
    }
    d: []u8 = in_.data[in_.at:]
    in_.at += 4
    return u32(d[0]) | u32(d[1]) << 8 | u32(d[2]) << 16 | u32(d[3]) << 24
}

@(private)
inU64 :: proc(in_: ^In) -> u64 {
    if in_.failed || in_.at + 8 > len(in_.data) {
        in_.failed = true
        return 0
    }
    value: u64
    for i in 0 ..< 8 {
        value |= u64(in_.data[in_.at + i]) << uint(8 * i)
    }
    in_.at += 8
    return value
}

@(private)
inBytes :: proc(in_: ^In, count: int) -> []u8 {
    if in_.failed || count < 0 || in_.at + count > len(in_.data) {
        in_.failed = true
        return nil
    }
    bytes: []u8 = in_.data[in_.at:in_.at + count]
    in_.at += count
    return bytes
}

@(private)
inBool :: proc(in_: ^In) -> bool {
    byte: []u8 = inBytes(in_, 1)
    return len(byte) == 1 && byte[0] != 0
}

@(private)
inBlob :: proc(in_: ^In) -> []u8 {
    length: u64 = inU64(in_)
    if length > u64(len(in_.data)) {
        in_.failed = true
        return nil
    }
    return inBytes(in_, int(length))
}

@(private)
inKey :: proc(in_: ^In) -> (key: ContractKey) {
    copy(key.id[:], inBytes(in_, HASH_SIZE))
    copy(key.code_hash[:], inBytes(in_, HASH_SIZE))
    return
}

// Reads one message of the node. Everything in the result points into `message`.
ResponseParse :: proc(message: []u8) -> (response: Response) {
    in_: In = {data = message}
    result: u32 = inU32(&in_)                       // Result<HostResponse, ClientError>
    if result == 1 {
        response.kind = .FAILED
        kind: u32 = inU32(&in_)                     // ErrorKind
        if kind == 1 || kind == 6 || kind == 9 {    // the variants that carry a text
            response.message = string(inBlob(&in_))
        } else {
            response.message = errorKindName(kind)
        }
        if in_.failed {
            response.message = "an error the client could not read"
        }
        return
    }
    if result != 0 {
        return
    }
    switch inU32(&in_) {                            // HostResponse
    case 3:
        response.kind = .OK
    case 0:                                         // ContractResponse
        switch inU32(&in_) {
        case 0:                                     // Get: key, Option<container>, state
            response.kind = .GET
            response.key = inKey(&in_)
            if inBool(&in_) {           // a container: not asked for, not read
                return {}
            }
            response.state = inBlob(&in_)
        case 1:
            response.kind = .PUT
            response.key = inKey(&in_)
        case 2:                                     // UpdateNotification: key, UpdateData
            response.kind = .NOTIFICATION
            response.key = inKey(&in_)
            switch inU32(&in_) {
            case 0:
                response.state = inBlob(&in_)
            case 1:
                response.state = inBlob(&in_)
                response.is_delta = true
            case 2:                                 // state and delta: the delta is the news
                inBlob(&in_)
                response.state = inBlob(&in_)
                response.is_delta = true
            case:
                return {}
            }
        case 3:
            response.kind = .UPDATED
            response.key = inKey(&in_)
            response.state = inBlob(&in_)
        case 4:
            response.kind = .SUBSCRIBED
            response.key = inKey(&in_)
            response.flag = inBool(&in_)
        case 5:
            response.kind = .NOT_FOUND
            copy(response.key.id[:], inBytes(&in_, HASH_SIZE))
        case 6:
            response.kind = .UNSUBSCRIBED
            copy(response.key.id[:], inBytes(&in_, HASH_SIZE))
            response.flag = inBool(&in_)
        case:
            return {}
        }
    case:
        return {}
    }
    if in_.failed {
        return {}
    }
    return
}

@(private)
errorKindName :: proc(kind: u32) -> string {
    switch kind {
    case 0: return "the channel to the node closed"
    case 2: return "disconnected"
    case 3: return "the state does not fit the contract"
    case 4: return "the node is not available"
    case 5: return "the node lost its transport"
    case 7: return "unknown client"
    case 8: return "the contract refused the request"
    case 10: return "the operation failed or timed out"
    case 11: return "the node is shutting down"
    case 12: return "the node has no connections yet"
    case 13: return "the node has not joined the network yet"
    }
    return "an error of the node"
}

// ---------------------------------------------------------------------------------------------------------------- base58

BASE58 :: "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"

// The text of a 32 byte id (what the Freenet tools print).
Base58Id :: proc(id: [HASH_SIZE]u8, out: []u8) -> string {
    digits: [64]u8
    count: int
    for byte in id {
        carry: int = int(byte)
        for i in 0 ..< count {
            carry += int(digits[i]) << 8
            digits[i] = u8(carry % 58)
            carry /= 58
        }
        for carry > 0 {
            digits[count] = u8(carry % 58)
            count += 1
            carry /= 58
        }
    }
    alphabet: string = BASE58
    leading: int
    for leading < HASH_SIZE && id[leading] == 0 {
        leading += 1
    }
    length: int = leading + count
    if length > len(out) {
        return ""
    }
    for i in 0 ..< leading {
        out[i] = '1'
    }
    for i in 0 ..< count {
        out[leading + i] = alphabet[digits[count - 1 - i]]
    }
    return string(out[:length])
}
