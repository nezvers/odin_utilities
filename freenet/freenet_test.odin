#+build !js
package freenet

import "core:encoding/hex"
import blake3 "../openid_connect/blake3_hash"
import "core:testing"

// The expected bytes are what freenet-stdlib 0.8 (Rust, bincode 1) writes for the same requests: the contract of room_contract.wasm,
// the parameters 32 times 0x11.
GOLDEN_ID :: "5b664c0bff2f1944dd269f5c70eb983cd7dc6e143628057a5132b96e71e903f9"
GOLDEN_GET :: "01000000020000005b664c0bff2f1944dd269f5c70eb983cd7dc6e143628057a5132b96e71e903f9000000"
GOLDEN_SUBSCRIBE :: "01000000030000005b664c0bff2f1944dd269f5c70eb983cd7dc6e143628057a5132b96e71e903f900"
GOLDEN_UPDATE :: "01000000010000005b664c0bff2f1944dd269f5c70eb983cd7dc6e143628057a5132b96e71e903f99b707df993cd9e457d2b043300f2bdb6379bd6c94b9284e82578bd7447d048df000000000300000000000000010203"
GOLDEN_PUT_HEAD :: "010000000000000000000000000000001167010000000000"
GOLDEN_PUT_TAIL :: "9b707df993cd9e457d2b043300f2bdb6379bd6c94b9284e82578bd7447d048df200000000000000011111111111111111111111111111111111111111111111111111111111111115b664c0bff2f1944dd269f5c70eb983cd7dc6e143628057a5132b96e71e903f99b707df993cd9e457d2b043300f2bdb6379bd6c94b9284e82578bd7447d048df0200000000000000000000000000000000000100"
GOLDEN_PUT_LENGTH :: 92101

@(private = "file")
hexOf :: proc(bytes: []u8) -> string {
    return string(hex.encode(bytes, context.temp_allocator))
}

@(private = "file")
testKey :: proc() -> (key: ContractKey, contract: ContractFile, parameters: [32]u8) {
    ok: bool
    contract, ok = ContractFileParse(ROOM_CONTRACT)
    assert(ok)
    for i in 0 ..< 32 {
        parameters[i] = 0x11
    }
    key = ContractKeyOf(contract.code_hash, parameters[:])
    return
}

@(test)
KeyFromCodeHashAndParametersTest :: proc(t: ^testing.T) {
    key, _, _ := testKey()
    testing.expect_value(t, hexOf(key.id[:]), GOLDEN_ID)
    text: [64]u8
    testing.expect_value(t, Base58Id(key.id, text[:]), "79naD14RZufC8dccsqhudp1iqbvuxzkU1Gw5tkQMvnGQ")
}

@(test)
RequestsMatchTheRustLibraryTest :: proc(t: ^testing.T) {
    key, contract, parameters := testKey()
    buffer: [100 * 1024]u8
    testing.expect_value(t, hexOf(RequestGet(buffer[:], key)), GOLDEN_GET)
    testing.expect_value(t, hexOf(RequestSubscribe(buffer[:], key)), GOLDEN_SUBSCRIBE)
    state: [3]u8 = {1, 2, 3}
    testing.expect_value(t, hexOf(RequestUpdate(buffer[:], key, state[:])), GOLDEN_UPDATE)
    testing.expect_value(t, hexOf(RequestClose(buffer[:])), "05000000")

    params: [32]u8 = parameters
    empty: [2]u8
    put: []u8 = RequestPut(buffer[:], contract, params[:], empty[:], true)
    testing.expect_value(t, len(put), GOLDEN_PUT_LENGTH)
    testing.expect_value(t, hexOf(put[:24]), GOLDEN_PUT_HEAD)
    testing.expect_value(t, hexOf(put[len(put) - len(GOLDEN_PUT_TAIL) / 2:]), GOLDEN_PUT_TAIL)

    // a buffer that is too small gives nothing, never a cut message
    small: [40]u8
    testing.expect(t, RequestUpdate(small[:], key, state[:]) == nil)
}

@(test)
ResponsesAreReadTest :: proc(t: ^testing.T) {
    key, _, _ := testKey()
    // Ok(ContractResponse::UpdateNotification { key, UpdateData::State([7, 8]) })
    message: [200]u8
    out: Out = {data = message[:]}
    outU32(&out, 0)
    outU32(&out, 0)
    outU32(&out, 2)
    outKey(&out, key)
    outU32(&out, 0)
    outBlob(&out, {7, 8})
    response: Response = ResponseParse(message[:out.length])
    testing.expect_value(t, response.kind, ResponseKind.NOTIFICATION)
    testing.expect(t, response.key == key)
    testing.expect_value(t, len(response.state), 2)
    testing.expect(t, !response.is_delta)

    // Ok(Subscribe { key, true })
    out = {data = message[:]}
    outU32(&out, 0)
    outU32(&out, 0)
    outU32(&out, 4)
    outKey(&out, key)
    outBool(&out, true)
    response = ResponseParse(message[:out.length])
    testing.expect_value(t, response.kind, ResponseKind.SUBSCRIBED)
    testing.expect(t, response.flag)

    // Err(OperationError { "boom" })
    out = {data = message[:]}
    outU32(&out, 1)
    outU32(&out, 9)
    outBlob(&out, transmute([]u8)string("boom"))
    response = ResponseParse(message[:out.length])
    testing.expect_value(t, response.kind, ResponseKind.FAILED)
    testing.expect_value(t, response.message, "boom")

    // a cut message is invalid, not read past its end
    out = {data = message[:]}
    outU32(&out, 0)
    outU32(&out, 0)
    outU32(&out, 2)
    outKey(&out, key)
    testing.expect_value(t, ResponseParse(message[:out.length]).kind, ResponseKind.INVALID)
    for length in 0 ..< out.length {
        ResponseParse(message[:length])
    }
}

@(test)
ContractFileHashIsTheCodeHashTest :: proc(t: ^testing.T) {
    contract, ok := ContractFileParse(ROOM_CONTRACT)
    testing.expect(t, ok)
    hash: [HASH_SIZE]u8
    blake3.Blake3Hash(contract.wasm, hash[:])
    testing.expect(t, hash == contract.code_hash)
}

// A note whose writer replaced it while we watched is from a writer that is there; a note that was only found may be a leftover.
@(test)
RoomNotesLiveTest :: proc(t: ^testing.T) {
    notes := new(RoomNotes)
    defer free(notes)
    now: u64 = RoomWallMs()
    data: [3]u8 = {1, 2, 3}
    RoomNotesPut(notes, 5, now, data[:])
    testing.expect(t, !RoomNotesLive(notes, 0), "found, never renewed")
    RoomNotesPut(notes, 5, now, data[:])
    testing.expect(t, !RoomNotesLive(notes, 0), "the same stamp again is not a renewal")
    RoomNotesPut(notes, 5, now + 1000, data[:])
    testing.expect(t, RoomNotesLive(notes, 0), "renewed with a newer stamp")
    testing.expect(t, !RoomNotesLive(notes, 1), "past the last note")
}
