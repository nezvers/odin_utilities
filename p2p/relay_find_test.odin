#+build !js
package p2p

import "core:testing"

@(test)
RelayClassifyTest :: proc(t: ^testing.T) {
    txid: StunTxId = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12}
    data: [128]byte
    // a real server answer: Allocate error 401 with the REALM attribute
    length: int = StunBegin(data[:], 0x0113, txid)
    length = StunAppend(data[:], length, TURN_ATTR_ERROR, {0, 0, 4, 1, 'U', 'n', 'a', 'u', 't', 'h'})
    length = StunAppend(data[:], length, TURN_ATTR_REALM, transmute([]byte)string("example.org"))
    info, ok := RelayClassify(data[:length], txid)
    testing.expect(t, ok)
    testing.expect_value(t, info.state, RelayState.WANTS_LOGIN)
    testing.expect_value(t, info.code, 401)
    testing.expect_value(t, string(info.realm[:info.realm_length]), "example.org")

    // another error code is alive but not usable
    length = StunBegin(data[:], 0x0113, txid)
    length = StunAppend(data[:], length, TURN_ATTR_ERROR, {0, 0, 4, 20})
    info, ok = RelayClassify(data[:length], txid)
    testing.expect(t, ok)
    testing.expect_value(t, info.state, RelayState.OTHER_ERROR)

    // success without credentials: an open relay
    length = StunBegin(data[:], 0x0103, txid)
    info, ok = RelayClassify(data[:length], txid)
    testing.expect(t, ok)
    testing.expect_value(t, info.state, RelayState.OPEN)

    // somebody else's transaction, or not an Allocate answer, is ignored
    other: StunTxId = {9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9}
    _, ok = RelayClassify(data[:length], other)
    testing.expect(t, !ok)
    length = StunBegin(data[:], STUN_BINDING_SUCCESS, txid)
    _, ok = RelayClassify(data[:length], txid)
    testing.expect(t, !ok)
}
