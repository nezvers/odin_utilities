#+build !js
package p2p

import "core:testing"

// ============================================================ tests

@(test)
TurnIntegrityGoldenTest :: proc(t: ^testing.T) {
    // values computed with Python's hashlib and hmac, a different implementation than the one under test
    key: [16]byte = TurnKey("user", "example.org", "secret")
    expected_key: [16]byte = {0xa9, 0x83, 0x2f, 0xed, 0x4a, 0x75, 0x67, 0xb4, 0x0e, 0x43, 0x44, 0x3f, 0x9f, 0x30, 0xc2, 0x72}
    testing.expect_value(t, key, expected_key)

    txid: StunTxId = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12}
    buffer: [256]byte
    offset: int = StunBegin(buffer[:], TURN_ALLOCATE, txid)
    offset = StunAppend(buffer[:], offset, TURN_ATTR_TRANSPORT, []byte{17, 0, 0, 0})
    offset = StunAppend(buffer[:], offset, TURN_ATTR_USERNAME, transmute([]byte)string("user"))
    offset = StunAppend(buffer[:], offset, TURN_ATTR_REALM, transmute([]byte)string("example.org"))
    offset = StunAppend(buffer[:], offset, TURN_ATTR_NONCE, transmute([]byte)string("abcdef"))
    offset = StunSign(buffer[:], offset, key[:])
    testing.expect_value(t, offset, 88)
    testing.expect_value(t, GetU16BE(buffer[2:]), u16(68))
    expected_mac: [20]byte = {0x04, 0xce, 0x0b, 0x4a, 0xbd, 0xa9, 0x2f, 0x56, 0xda, 0x97, 0x97, 0xb1, 0x31, 0xc3, 0xd9, 0xb4, 0x8a, 0x01, 0xda, 0xba}
    mac, found := StunFindAttribute(buffer[:offset], TURN_ATTR_INTEGRITY)
    testing.expect(t, found)
    testing.expect_value(t, string(mac), string(expected_mac[:]))
    testing.expect(t, StunVerify(buffer[:offset], key[:]))
    wrong: [16]byte = TurnKey("user", "example.org", "other")
    testing.expect(t, !StunVerify(buffer[:offset], wrong[:]))
    buffer[30] ~= 1
    testing.expect(t, !StunVerify(buffer[:offset], key[:]))
}
