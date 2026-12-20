#+build !js
package light

// The NetMessages of a client of a gateway: builders for what we send (Connect as a joiner, Get, Subscribe, Put by code hash, Put as a
// stream, Update) and one parser for the answers. Layouts are the wire facts of FINDINGS.md (bincode; NetMessage = u32 0 "V1" then the
// operation tag u32: Connect 0, Put 1, Get 2, Subscribe 3, Update 4, Aborted 5, NeighborHosting 6, InterestSync 7, ReadyState 8).

import "core:crypto"

import fn ".."

NET_CONNECT :: 0
NET_PUT :: 1
NET_GET :: 2
NET_SUBSCRIBE :: 3
NET_UPDATE :: 4

HTL :: 6                                // hops a request may travel: what the gateway took, its answers said hop_count 4 to 10
STREAM_NAMED_BIT :: u32(0x8000_0000)    // an operation stream (announced by a message) has the top bit set, a transport stream has not

// The id of an operation: a ULID (48 bit unix milliseconds, 80 bits random) in which the last byte names the operation.
Transaction :: [16]u8

TransactionNew :: proc(operation: u8, unix_ms: u64) -> (tx: Transaction) {
    for i in 0 ..< 6 {
        tx[i] = u8(unix_ms >> uint(8 * (5 - i)))
    }
    crypto.rand_bytes(tx[6:])
    tx[15] = operation                  // the receiver rejects a transaction whose type byte is unknown
    return
}

ULID_ALPHABET :: "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

// A Transaction goes over the wire as the 26 character Crockford text of its 128 bits (the first character holds the top 3 bits).
outTransaction :: proc(out: ^Out, tx_in: Transaction) {
    tx: Transaction = tx_in
    text: [26]u8
    alphabet: string = ULID_ALPHABET
    for ci in 0 ..< 26 {
        value: u32
        for bit in 0 ..< 5 {
            position: int = 125 - 5 * ci + bit
            if position > 127 {
                continue
            }
            if (tx[15 - position / 8] >> uint(position % 8)) & 1 == 1 {
                value |= 1 << uint(bit)
            }
        }
        text[ci] = alphabet[value]
    }
    outBlob(out, text[:])
    outU8(out, 0)                       // no parent transaction
}

inTransaction :: proc(in_: ^In) {
    _ = inBlob(in_)
    if inU8(in_) == 1 {
        _ = inBlob(in_)
    }
}

outHeader :: proc(out: ^Out, operation: u32, variant: u32) {
    outU32(out, 0)
    outU32(out, operation)
    outU32(out, variant)
}

outKey :: proc(out: ^Out, key: fn.ContractKey) {
    key_copy: fn.ContractKey = key
    outBytes(out, key_copy.id[:])
    outBytes(out, key_copy.code_hash[:])
}

// ConnectMsg::Request of a joiner. The gateway answers with ObservedAddress and a ring peer to connect to (we do not dial it).
MessageConnect :: proc(buffer: []u8, tx: Transaction, identity: [32]u8, location: f64, ttl: u8) -> []u8 {
    out: Out
    OutInit(&out, buffer)
    key: [32]u8 = identity
    bits: f64 = location
    outHeader(&out, NET_CONNECT, 0)
    outTransaction(&out, tx)
    outU64(&out, (cast(^u64)&bits)^)
    outBlob(&out, key[:])               // the joiner's identity key
    outU32(&out, 0)                     // its address is unknown: the gateway fills it in
    outU8(&out, ttl)
    zeros: [64]u8                       // the bloom filter of visited peers, empty
    outBytes(&out, zeros[:])
    outU8(&out, 8)                      // uphill budget
    return OutResult(&out)
}

// GetMsg::Request {id, instance id, fetch contract, htl, visited, subscribe}
MessageGet :: proc(buffer: []u8, tx: Transaction, id: [32]u8, fetch_contract: bool) -> []u8 {
    out: Out
    OutInit(&out, buffer)
    instance: [32]u8 = id
    outHeader(&out, NET_GET, 0)
    outTransaction(&out, tx)
    outBytes(&out, instance[:])
    outU8(&out, 1 if fetch_contract else 0)
    outU64(&out, HTL)
    zeros: [64]u8
    outBytes(&out, zeros[:])
    outU8(&out, 0)
    return OutResult(&out)
}

// SubscribeMsg::Request {id, instance id, htl, visited, is_renewal}
MessageSubscribe :: proc(buffer: []u8, tx: Transaction, id: [32]u8) -> []u8 {
    out: Out
    OutInit(&out, buffer)
    instance: [32]u8 = id
    outHeader(&out, NET_SUBSCRIBE, 0)
    outTransaction(&out, tx)
    outBytes(&out, instance[:])
    outU64(&out, HTL)
    zeros: [64]u8
    outBytes(&out, zeros[:])
    outU8(&out, 0)
    return OutResult(&out)
}

// PutMsg::RequestCodeHash {id, key, params, related contracts, value, htl, skip list}: the code is named by its hash, the gateway
// says NeedCode when it does not hold it.
MessagePutCodeHash :: proc(buffer: []u8, tx: Transaction, key: fn.ContractKey, parameters: []u8, state: []u8) -> []u8 {
    out: Out
    OutInit(&out, buffer)
    outHeader(&out, NET_PUT, 9)
    outTransaction(&out, tx)
    outKey(&out, key)
    outBlob(&out, parameters)
    outU64(&out, 0)
    outBlob(&out, state)
    outU64(&out, HTL)
    outU64(&out, 0)
    return OutResult(&out)
}

// PutMsg::RequestStreaming: announces the stream (its id has STREAM_NAMED_BIT) that carries the body of MessagePutBody.
MessagePutAnnounce :: proc(buffer: []u8, tx: Transaction, stream_id: u32, key: fn.ContractKey, total: int) -> []u8 {
    out: Out
    OutInit(&out, buffer)
    outHeader(&out, NET_PUT, 2)
    outTransaction(&out, tx)
    outU32(&out, stream_id)
    outKey(&out, key)
    outU64(&out, u64(total))
    outU64(&out, HTL)
    outU64(&out, 0)
    outU8(&out, 0)
    return OutResult(&out)
}

// The stream body of a Put: ContractContainer (Wasm, V1: code, its hash, parameters, key), related contracts, the state.
MessagePutBody :: proc(buffer: []u8, wasm: []u8, key: fn.ContractKey, parameters: []u8, state: []u8) -> []u8 {
    out: Out
    OutInit(&out, buffer)
    code_hash: [32]u8 = key.code_hash
    outU32(&out, 0)
    outU32(&out, 0)
    outBlob(&out, wasm)
    outBytes(&out, code_hash[:])
    outBlob(&out, parameters)
    outKey(&out, key)
    outU64(&out, 0)
    outBlob(&out, state)
    return OutResult(&out)
}

// UpdateMsg::RequestUpdate {id, key, related contracts, value}: the contract merges the state into its own; there is no answer.
MessageUpdate :: proc(buffer: []u8, tx: Transaction, key: fn.ContractKey, state: []u8) -> []u8 {
    out: Out
    OutInit(&out, buffer)
    outHeader(&out, NET_UPDATE, 0)
    outTransaction(&out, tx)
    outKey(&out, key)
    outU64(&out, 0)
    outBlob(&out, state)
    return OutResult(&out)
}

AnswerKind :: enum {
    OTHER,                  // a message that is not an answer to us (hosting announcements, interest sync, a ring Response)
    OBSERVED_ADDRESS,
    CONNECT_REJECTED,
    GET_NOT_FOUND,
    GET_FOUND,
    SUBSCRIBED,
    SUBSCRIBE_NOT_FOUND,
    PUT_STORED,
    PUT_NEED_CODE,
    PUT_ERROR,
    INVALID,
}

Answer :: struct {
    kind: AnswerKind,
    state: []u8,            // GET_FOUND: the state, a slice of the parsed message
    text: []u8,             // PUT_ERROR: the node's reason
    port: u16,              // OBSERVED_ADDRESS
}

// Reads one NetMessage that came from the gateway.
// The payload of a stream that answers a GET (GetStreamingPayload, bincode: key, StoreResponse): the state when the bytes are exactly that.
MessageParseStreamedState :: proc(data: []u8) -> (state: []u8, ok: bool) {
    in_: In = {data = data}
    _ = inBytes(&in_, 64)
    if inU8(&in_) != 1 {                // StoreResponse { state: Option, contract: Option }: the state is there, the contract is not
        return nil, false
    }
    state = inBlob(&in_)
    if inU8(&in_) != 0 || in_.failed || in_.at != len(data) {
        return nil, false
    }
    return state, true
}

MessageParse :: proc(data: []u8) -> (answer: Answer) {
    in_: In = {data = data}
    if inU32(&in_) != 0 {
        return {kind = .INVALID}        // 1 would be a zstd frame: we announce a version that is never sent one
    }
    operation: u32 = inU32(&in_)
    variant: u32 = inU32(&in_)
    if in_.failed {
        return {kind = .INVALID}
    }
    switch operation {
    case NET_CONNECT:
        inTransaction(&in_)
        switch variant {
        case 2:
            _ = inU32(&in_)
            _ = inBytes(&in_, 4)
            answer.port = inU16(&in_)
            answer.kind = .OBSERVED_ADDRESS
        case 3:
            answer.kind = .CONNECT_REJECTED
        }
    case NET_GET:
        inTransaction(&in_)
        _ = inBytes(&in_, 32)
        switch variant {
        case 1:                             // Response: NotFound, or Found with a StoreResponse {state: Option, contract: Option}
            if inU32(&in_) == 1 {
                answer.kind = .GET_NOT_FOUND
            } else {
                _ = inBytes(&in_, 64)
                if inU8(&in_) == 1 {
                    answer.state = inBlob(&in_)
                }
                answer.kind = .GET_FOUND
            }
        case 5:                             // ResponseCodeHash: the node holds the code, we get key, state and parameters
            _ = inBytes(&in_, 64)
            answer.state = inBlob(&in_)
            answer.kind = .GET_FOUND
        }
    case NET_SUBSCRIBE:
        inTransaction(&in_)
        if variant == 1 {
            _ = inBytes(&in_, 32)
            answer.kind = .SUBSCRIBED if inU32(&in_) == 0 else .SUBSCRIBE_NOT_FOUND
        }
    case NET_PUT:
        inTransaction(&in_)
        switch variant {
        case 1:
            answer.kind = .PUT_STORED
        case 5:
            answer.text = inBlob(&in_)
            answer.kind = .PUT_ERROR
        case 10:
            answer.kind = .PUT_NEED_CODE
        }
    }
    if in_.failed {
        return {kind = .INVALID}
    }
    return
}
