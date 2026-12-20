#+build !js
package light

// Messages as they went over the wire to and from a public gateway (captured 2026-12-20 with references/freenet/spike_gateway). The
// address bytes of ObservedAddress are replaced by 127.0.0.1:1000 (the capture held the address of the machine that took it).

import "core:testing"

import fn ".."

@(private = "file")
fromHex :: proc(text: string, out: []u8) -> []u8 {
    lightHexDecode(text, out[:len(text) / 2])
    return out[:len(text) / 2]
}

@(private = "file")
GOLDEN_CONNECT_REQUEST :: "0000000000000000000000001a0000000000000030314d4138364d3447305753474d50474b5846363352534b523000000000" +
    "0054df9b3f20000000000000002e9c80e76e9f7cedc8ed4ba6b84aafce65a59442e6b874b6c58989d43ac0387a0000000006" +
    "0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000" +
    "000000000000000000000000000008"

@(private = "file")
GOLDEN_OBSERVED_ADDRESS :: "0000000000000000020000001a0000000000000030314d41394546435135443147585847445353353242544a383000000000" +
    "007f000001e803"

@(private = "file")
GOLDEN_GET_NOT_FOUND :: "0000000002000000010000001a0000000000000030314d41383650323644564439534457475731595a363536303200f3cea9" +
    "5aee6f18f1cd961841a08da91349cfbfb6e3a130e0bef6485498d0817b010000000400000000000000"

@(private = "file")
GOLDEN_GET_CODE_HASH :: "0000000002000000050000001a0000000000000030314d41394546484b504a314b584d464b5642343939385a303200e38d2e" +
    "ebb2f00755f63cc1c3b36c90949f17781291eecd57e5ef6b341bc14a4ee38d2eebb2f00755f63cc1c3b36c90949f17781291" +
    "eecd57e5ef6b341bc14a4e1ce24babacd359abdb97f27377cdd370ddf9a2b5bc8799ef54f888f0f7c34bbe68020000000000" +
    "0001004909a62c4a7238752c358418245fc8413c801b65753720329b8e8a840c5a3f5599bdf657e823861e58f5b0ee86546d" +
    "7c1b9e255c48b6f5d692002299902b5fabde7bfbc3c526f6542fdfaf8359d66d443007b82d99ef38608ee6f5e439d9c77608" +
    "f2071efbc9f92223fa5e8207c51d63dc2c1257aeaa7c3ae2a15de82a012e9bec0a1590c959e131a3d8ec2d89250323137494" +
    "307b1f867718e9879764aff6fca2f4cf636d3c251b507a72d01750dd9d577dff48f47a702307b8c3cad342f87fe992f20c0d" +
    "181144441a60a32fb207a9cf7e684884b9e3729d4886c7ee318224cec8e5dedb821fd38a58cd6ba3f3160a76b3a34ca62561" +
    "b2b9607a0ab042d3d9ddd57ed517bb8493ff409ba4512e4d9ba9aadb8f6f4c229e3e80a97135c639b5bc49fbbf53c88e673d" +
    "d0fbc44d452683cd0d2b50c487da7f253e3c4b9f5bf4c9406e89ffb8669d0a394fb1eecb1851d8514ff87681c274363113a8" +
    "c67e93c0b7ab79afacdd7420311af08c001a1a692a9764324fd25652760c11574e09aaf98f388e5b94ec5d153cac775f1736" +
    "a76c329295e24cdd08acebb039c8c2a8bac885634d8620286f67a24051982a7cc432784a888e89a7f3ab1e17ab2b11f2072f" +
    "fbfe54a70c7408a4e60311a28db9639ff0d38da3514cf8c744afed4909d2853e815ed75c9a03c7de207928abc81675711c1e" +
    "f51abace10fe003a89e6a8618cec10179b62ca75ee739cb1dd56dbb7d53c53b2cba7ffc1e4687470dec7157454cea940c204" +
    "4c197537b9994a6e887e2e1e28a215b726221f29882271364df2cd9f216563e685b95efe57ed827623573d369b279861cb8c" +
    "93e55314ed9fd29b88c0a66c2bf1b939b7200000000000000090f54ca5b0cf88d5adf765cec31f79aaa26625e914cd4103af" +
    "3ac6bc75bdd0180400000000000000"

@(private = "file")
GOLDEN_GET_FOUND :: "0000000002000000010000001a0000000000000030314d413945464e4753524a505044365846425a5151455038320042c9ee" +
    "8eae1fa0895ada54c2fa57c97716ed980768a3f178322a15f98be6b2220000000042c9ee8eae1fa0895ada54c2fa57c97716" +
    "ed980768a3f178322a15f98be6b2229b707df993cd9e457d2b043300f2bdb6379bd6c94b9284e82578bd7447d048df012a00" +
    "000000000000020001000000ec667e90a2010000060068656c6c6f3202000000997e8690a2010000060068656c6c6f320004" +
    "00000000000000"

@(private = "file")
GOLDEN_SUBSCRIBED :: "0000000003000000010000001a0000000000000030314d4139454653445934464e4e395a563754484e54563247330042c9ee" +
    "8eae1fa0895ada54c2fa57c97716ed980768a3f178322a15f98be6b2220000000042c9ee8eae1fa0895ada54c2fa57c97716" +
    "ed980768a3f178322a15f98be6b2229b707df993cd9e457d2b043300f2bdb6379bd6c94b9284e82578bd7447d048df040000" +
    "0000000000"

@(private = "file")
GOLDEN_SUBSCRIBE_NOT_FOUND :: "0000000003000000010000001a0000000000000030314d413836504459533933454e5a473158384653345158303300f3cea9" +
    "5aee6f18f1cd961841a08da91349cfbfb6e3a130e0bef6485498d0817b010000000a00000000000000"

@(private = "file")
GOLDEN_PUT_STORED :: "0000000001000000010000001a0000000000000030314d413945465842323952503856315a4447343144523630310042c9ee" +
    "8eae1fa0895ada54c2fa57c97716ed980768a3f178322a15f98be6b2229b707df993cd9e457d2b043300f2bdb6379bd6c94b" +
    "9284e82578bd7447d048df0a00000000000000"

// ULID of the captured Connect request, 01MA86M4G0WSGMPGKXF63RSKR0, as 128 bits (the last byte, 0, is the operation Connect).
@(private = "file")
GOLDEN_TX :: Transaction{0x01, 0xa2, 0x90, 0x6a, 0x12, 0x00, 0xe6, 0x61, 0x4b, 0x42, 0x7d, 0x79, 0x87, 0x8c, 0xcf, 0x00}

@(test)
ConnectRequestIsTheCapturedOneTest :: proc(t: ^testing.T) {
    expected: [200]u8
    identity: [32]u8
    lightHexDecode("2e9c80e76e9f7cedc8ed4ba6b84aafce65a59442e6b874b6c58989d43ac0387a", identity[:])
    buffer: [256]u8
    // The captured location 0.0267...: the f64 whose little endian bytes are 00 00 00 00 54 df 9b 3f.
    message: []u8 = MessageConnect(buffer[:], GOLDEN_TX, identity, transmute(f64)u64(0x3f9bdf5400000000), 6)
    want: []u8 = fromHex(GOLDEN_CONNECT_REQUEST, expected[:])
    testing.expect_value(t, len(message), 165)
    testing.expect(t, string(message) == string(want), "the Connect request differs from the bytes the gateway accepted")
}

@(test)
TransactionIsTheUlidTextTest :: proc(t: ^testing.T) {
    buffer: [64]u8
    out: Out
    OutInit(&out, buffer[:])
    outTransaction(&out, GOLDEN_TX)
    testing.expect_value(t, string(buffer[8:34]), "01MA86M4G0WSGMPGKXF63RSKR0")
    testing.expect_value(t, out.length, 35)
}

@(test)
AnswersOfTheGatewayAreParsedTest :: proc(t: ^testing.T) {
    buffer: [1024]u8
    answer: Answer = MessageParse(fromHex(GOLDEN_OBSERVED_ADDRESS, buffer[:]))
    testing.expect_value(t, answer.kind, AnswerKind.OBSERVED_ADDRESS)
    testing.expect_value(t, answer.port, 1000)
    testing.expect_value(t, MessageParse(fromHex(GOLDEN_GET_NOT_FOUND, buffer[:])).kind, AnswerKind.GET_NOT_FOUND)
    testing.expect_value(t, MessageParse(fromHex(GOLDEN_SUBSCRIBED, buffer[:])).kind, AnswerKind.SUBSCRIBED)
    testing.expect_value(t, MessageParse(fromHex(GOLDEN_SUBSCRIBE_NOT_FOUND, buffer[:])).kind, AnswerKind.SUBSCRIBE_NOT_FOUND)
    testing.expect_value(t, MessageParse(fromHex(GOLDEN_PUT_STORED, buffer[:])).kind, AnswerKind.PUT_STORED)
    // The ring Response that names a peer to connect to is not an answer to us.
    testing.expect_value(t, MessageParse(buffer[:0]).kind, AnswerKind.INVALID)
}

@(test)
GetAnswersCarryTheStateTest :: proc(t: ^testing.T) {
    buffer: [1024]u8
    found: Answer = MessageParse(fromHex(GOLDEN_GET_FOUND, buffer[:]))
    testing.expect_value(t, found.kind, AnswerKind.GET_FOUND)
    testing.expect_value(t, len(found.state), 42)
    notes := new(fn.RoomNotes)
    defer free(notes)
    // The captured stamps are old by now and a relic is not taken: stamp the notes with the clock of this run.
    state: [64]u8
    copy(state[:], found.state)
    at: int = 2
    for _ in 0 ..< int(state[0]) {
        now: u64 = fn.RoomWallMs()
        for i in 0 ..< 8 {
            state[at + 4 + i] = u8(now >> uint(8 * i))
        }
        at += 14 + int(state[at + 12]) + int(state[at + 13]) << 8
    }
    fn.RoomNotesMerge(notes, state[:len(found.state)])
    testing.expect_value(t, notes.notes[0].key, 1)
    testing.expect_value(t, notes.notes[1].key, 2)
    testing.expect_value(t, string(notes.notes[1].data[:notes.notes[1].length]), "hello2")
    // The answer of a node that holds the code: key, state, parameters in one message.
    with_code: Answer = MessageParse(fromHex(GOLDEN_GET_CODE_HASH, buffer[:]))
    testing.expect_value(t, with_code.kind, AnswerKind.GET_FOUND)
    testing.expect_value(t, len(with_code.state), 616)
}

@(test)
PutBodyOfTheRoomContractHasTheCapturedSizeTest :: proc(t: ^testing.T) {
    contract, _ := fn.ContractFileParse(fn.ROOM_CONTRACT)
    parameters: [32]u8 = fn.RoomParameters("odin-spike-gateway-test")
    key: fn.ContractKey = fn.ContractKeyOf(contract.code_hash, parameters[:])
    state: [21]u8 = {1, 0, 1, 0, 0, 0, 0xcc, 0xb2, 0x7c, 0x90, 0xa2, 1, 0, 0, 5, 0, 'h', 'e', 'l', 'l', 'o'}
    body := make([]u8, LIGHT_SEND)
    defer delete(body)
    message: []u8 = MessagePutBody(body, contract.wasm, key, parameters[:], state[:])
    // 92110 bytes was the size of the body that the gateway accepted ("stored") with the same contract, parameters and a 21 byte state.
    testing.expect_value(t, len(message), 92110)
    testing.expect_value(t, key.id[0], 0x42)    // the key of the room "odin-spike-gateway-test" that lives on the network
}
