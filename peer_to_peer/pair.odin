package p2p

// Pairing with a short code (design: PAIRING.md): a symmetric SPAKE2 over ristretto255. Two people who know the same short code
// (`7-crossover-clockwork`) each send ONE message of 32 bytes and get the same 32 byte key; somebody in the middle, or a person
// who typed another code, gets a different key and has had one guess at the code. The key says nothing by itself: both sides
// then send a confirmation tag (`PairTag`) and a wrong tag means a wrong code, which the person is told once and the room is not
// used again. Not compatible with magic-wormhole (that needs python-spake2's group); the caller provides the 64 random bytes.
//
//   PairStart(&pair, code, "my app", entropy)      the message to send is `pair.message`
//   PairFinish(&pair, their_message) -> key        both sides now hold the same key if the codes agree
//   PairTag(&pair, key, true), PairTagOk(&pair, key, tag)   key confirmation, one tag each way
//
// Limits: one attempt per Pair (it holds a secret scalar that must never answer two different peers); the code's own entropy is
// whatever the caller's word list gives (two words of 8 bits make 16 bits: the room must allow one failed attempt, no more).

import "core:crypto"
import "core:crypto/hmac"
import "core:crypto/ristretto255"
import "core:crypto/sha2"
import "core:mem"

PAIR_MESSAGE_SIZE :: 32
PAIR_ENTROPY_SIZE :: 64
PAIR_KEY_SIZE :: 32
PAIR_TAG_SIZE :: 32

PairError :: enum {
    NONE,
    MALFORMED,      // not 32 bytes
    BAD_ELEMENT,    // not a group element: damaged, or made up
    REFLECTED,      // our own message came back
    UNUSED,         // PairFinish without PairStart, or twice
}

Pair :: struct {
    blind: ristretto255.Scalar,                  // the code as a scalar
    secret: ristretto255.Scalar,                 // x
    code_hash: [32]byte,
    identity_hash: [32]byte,
    message: [PAIR_MESSAGE_SIZE]byte,            // what to send: x * G + w * M
    theirs: [PAIR_MESSAGE_SIZE]byte,             // the other side's message, once finished
    started: bool,
}

// The fixed point of the symmetric exchange: nobody knows its discrete logarithm because it comes out of a hash.
@(private = "file")
PairBlindPoint :: proc(point: ^ristretto255.Group_Element) {
    context_text: string = "peer_to_peer pair v1 point M"
    digest: [64]byte
    ctx: sha2.Context_512
    sha2.init_512(&ctx)
    sha2.update(&ctx, transmute([]byte)context_text)
    sha2.final(&ctx, digest[:])
    ristretto255.ge_set_wide_bytes(point, digest[:])
}

// Starts an exchange for `code` of the application `identity` (a text that both programs use, it keeps two applications' pairings
// apart). `entropy` is 64 random bytes of the caller's, used once.
PairStart :: proc(pair: ^Pair, code: string, identity: string, entropy: []byte) {
    assert(len(entropy) == PAIR_ENTROPY_SIZE)
    pair^ = {}
    password: [64]byte
    {
        ctx: sha2.Context_512
        sha2.init_512(&ctx)
        text: string = "peer_to_peer pair v1 password"
        sha2.update(&ctx, transmute([]byte)text)
        sha2.update(&ctx, transmute([]byte)code)
        sha2.final(&ctx, password[:])
    }
    ristretto255.sc_set_bytes_wide(&pair.blind, password[:])
    ristretto255.sc_set_bytes_wide(&pair.secret, entropy)
    {
        ctx: sha2.Context_256
        sha2.init_256(&ctx)
        sha2.update(&ctx, transmute([]byte)code)
        sha2.final(&ctx, pair.code_hash[:])
        sha2.init_256(&ctx)
        sha2.update(&ctx, transmute([]byte)identity)
        sha2.final(&ctx, pair.identity_hash[:])
    }
    blind_point, mine, base: ristretto255.Group_Element
    PairBlindPoint(&blind_point)
    ristretto255.ge_scalarmult(&blind_point, &blind_point, &pair.blind)
    ristretto255.ge_scalarmult_generator(&base, &pair.secret)
    ristretto255.ge_add(&mine, &base, &blind_point)
    ristretto255.ge_bytes(&mine, pair.message[:])
    pair.started = true
}

// Their message in, the key out (all zero with an error). The key is the same on both sides only for the same code.
PairFinish :: proc(pair: ^Pair, theirs: []byte) -> (key: [PAIR_KEY_SIZE]byte, error: PairError) {
    if !pair.started {
        return {}, .UNUSED
    }
    if len(theirs) != PAIR_MESSAGE_SIZE {
        return {}, .MALFORMED
    }
    if crypto.compare_constant_time(theirs, pair.message[:]) == 1 {
        return {}, .REFLECTED
    }
    element: ristretto255.Group_Element
    if !ristretto255.ge_set_bytes(&element, theirs) {
        return {}, .BAD_ELEMENT
    }
    // (theirs - w * M) * x
    blind_point, unblinded, shared: ristretto255.Group_Element
    PairBlindPoint(&blind_point)
    ristretto255.ge_scalarmult(&blind_point, &blind_point, &pair.blind)
    ristretto255.ge_negate(&blind_point, &blind_point)
    ristretto255.ge_add(&unblinded, &element, &blind_point)
    ristretto255.ge_scalarmult(&shared, &unblinded, &pair.secret)
    shared_bytes: [32]byte
    ristretto255.ge_bytes(&shared, shared_bytes[:])

    // neither side knows who is first: the two messages go in sorted order
    first, second: []byte = theirs, pair.message[:]
    if mem.compare(theirs, pair.message[:]) > 0 {
        first, second = pair.message[:], theirs
    }
    ctx: sha2.Context_256
    sha2.init_256(&ctx)
    sha2.update(&ctx, pair.code_hash[:])
    sha2.update(&ctx, pair.identity_hash[:])
    sha2.update(&ctx, first)
    sha2.update(&ctx, second)
    sha2.update(&ctx, shared_bytes[:])
    sha2.final(&ctx, key[:])
    copy(pair.theirs[:], theirs)
    pair.started = false         // the secret answers one peer only
    mem.zero_explicit(&pair.secret, size_of(pair.secret))
    return key, .NONE
}

// The proof that this side holds `key`: a tag over the two messages in the order sender then receiver, so a tag cannot be sent back.
// `mine` = the tag this side sends, else the tag it expects from the other.
@(private = "file")
PairTagOf :: proc(pair: ^Pair, key: [PAIR_KEY_SIZE]byte, mine: bool) -> (tag: [PAIR_TAG_SIZE]byte) {
    key: [PAIR_KEY_SIZE]byte = key
    input: [2 * PAIR_MESSAGE_SIZE]byte
    if mine {
        copy(input[:PAIR_MESSAGE_SIZE], pair.message[:])
        copy(input[PAIR_MESSAGE_SIZE:], pair.theirs[:])
    } else {
        copy(input[:PAIR_MESSAGE_SIZE], pair.theirs[:])
        copy(input[PAIR_MESSAGE_SIZE:], pair.message[:])
    }
    hmac.sum(.SHA256, tag[:], input[:], key[:])
    return
}

// The tag to send after PairFinish.
PairTag :: proc(pair: ^Pair, key: [PAIR_KEY_SIZE]byte) -> [PAIR_TAG_SIZE]byte {
    return PairTagOf(pair, key, true)
}

// Is `tag` the other side's proof? False means a wrong code (or somebody in between): stop and tell the person, do not try again.
PairTagOk :: proc(pair: ^Pair, key: [PAIR_KEY_SIZE]byte, tag: []byte) -> bool {
    expected: [PAIR_TAG_SIZE]byte = PairTagOf(pair, key, false)
    return len(tag) == PAIR_TAG_SIZE && crypto.compare_constant_time(expected[:], tag) == 1
}
