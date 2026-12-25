#+build !js
package p2p

import "core:crypto"
import "core:testing"

@(private = "file")
PairBoth :: proc(code_a: string, code_b: string, identity_b: string = "app") -> (a, b: ^Pair, key_a, key_b: [PAIR_KEY_SIZE]byte, error_a, error_b: PairError) {
    a, b = new(Pair), new(Pair)
    entropy_a, entropy_b: [PAIR_ENTROPY_SIZE]byte
    crypto.rand_bytes(entropy_a[:])
    crypto.rand_bytes(entropy_b[:])
    PairStart(a, code_a, "app", entropy_a[:])
    PairStart(b, code_b, identity_b, entropy_b[:])
    key_a, error_a = PairFinish(a, b.message[:])
    key_b, error_b = PairFinish(b, a.message[:])
    return
}

@(test)
PairSameCodeSameKeyTest :: proc(t: ^testing.T) {
    a, b, key_a, key_b, error_a, error_b := PairBoth("7-crossover-clockwork", "7-crossover-clockwork")
    defer free(a)
    defer free(b)
    testing.expect_value(t, error_a, PairError.NONE)
    testing.expect_value(t, error_b, PairError.NONE)
    testing.expect(t, key_a == key_b)
    testing.expect(t, key_a != [PAIR_KEY_SIZE]byte{})
    // the confirmation tags: each side's tag is the other side's expected tag, and a tag sent back is not accepted
    tag_a: [PAIR_TAG_SIZE]byte = PairTag(a, key_a)
    tag_b: [PAIR_TAG_SIZE]byte = PairTag(b, key_b)
    testing.expect(t, tag_a != tag_b)
    testing.expect(t, PairTagOk(b, key_b, tag_a[:]))
    testing.expect(t, PairTagOk(a, key_a, tag_b[:]))
    testing.expect(t, !PairTagOk(a, key_a, tag_a[:]))
    testing.expect(t, !PairTagOk(a, key_a, tag_b[:5]))
}

@(test)
PairOtherCodeOtherKeyTest :: proc(t: ^testing.T) {
    a, b, key_a, key_b, error_a, error_b := PairBoth("7-crossover-clockwork", "7-crossover-clockwerk")
    defer free(a)
    defer free(b)
    testing.expect_value(t, error_a, PairError.NONE)       // nothing in the exchange says the codes differ
    testing.expect_value(t, error_b, PairError.NONE)
    testing.expect(t, key_a != key_b)
    tag_a: [PAIR_TAG_SIZE]byte = PairTag(a, key_a)
    testing.expect(t, !PairTagOk(b, key_b, tag_a[:]))      // the tag does
    // another application with the same code: another key too
    c, d, key_c, key_d, _, _ := PairBoth("7-crossover-clockwork", "7-crossover-clockwork", "another app")
    defer free(c)
    defer free(d)
    testing.expect(t, key_c != key_d)
}

@(test)
PairRefusesBadMessagesTest :: proc(t: ^testing.T) {
    pair: ^Pair = new(Pair)
    defer free(pair)
    entropy: [PAIR_ENTROPY_SIZE]byte
    crypto.rand_bytes(entropy[:])
    _, error := PairFinish(pair, pair.message[:])
    testing.expect_value(t, error, PairError.UNUSED)
    PairStart(pair, "3-a-b", "app", entropy[:])
    _, error = PairFinish(pair, pair.message[:5])
    testing.expect_value(t, error, PairError.MALFORMED)
    _, error = PairFinish(pair, pair.message[:])
    testing.expect_value(t, error, PairError.REFLECTED)
    junk: [PAIR_MESSAGE_SIZE]byte
    for &b in junk {
        b = 0xFF
    }
    _, error = PairFinish(pair, junk[:])
    testing.expect_value(t, error, PairError.BAD_ELEMENT)
    // one attempt only: after a good finish the same Pair answers nobody else
    other: ^Pair = new(Pair)
    defer free(other)
    PairStart(other, "3-a-b", "app", entropy[:])
    other.message[0] ~= 1
    _, error = PairFinish(pair, other.message[:])
    testing.expect(t, error == .NONE || error == .BAD_ELEMENT)
    if error == .NONE {
        _, error = PairFinish(pair, other.message[:])
        testing.expect_value(t, error, PairError.UNUSED)
    }
}

// Two messages of one pair of people never repeat: another random value gives another message and another key.
@(test)
PairIsFreshEachTimeTest :: proc(t: ^testing.T) {
    a, b, key_a, _, _, _ := PairBoth("1-x-y", "1-x-y")
    defer free(a)
    defer free(b)
    c, d, key_c, _, _, _ := PairBoth("1-x-y", "1-x-y")
    defer free(c)
    defer free(d)
    testing.expect(t, a.message != c.message)
    testing.expect(t, key_a != key_c)
}
