# Pairing with a short code (design note; step 1, the key exchange, is built in `pair.odin`)

Today two people pair by pasting an `Invite` (`code.odin`): a Crockford base32 text of about 100 to 150 characters that carries the addresses, the NAT facts and the 16 byte secret that seals every packet. It has to be pasted, scanned or sent by a program. A short spoken code such as `7-crossover-clockwork` would let two people pair by reading it aloud, as `wormhole send` does. The idea comes from a magic-wormhole compatible transfer tool written in Blood (read 2026-12-25: its `spake2`, `mailbox`, `transit` and `code` files); this note says what odin_utilities has already, what is missing and what the smallest useful step is.

## What the short code is

`<number>-<word>-<word>`: the number says where to meet (a room), the words are a password of 16 bits each from a list of 256 words (two lists that alternate, so a misheard word is told apart). The password is only 16 to 32 bits, so it must never be a key by itself: a password authenticated key exchange (PAKE, SPAKE2) turns it into a strong key, and an attacker in the middle gets ONE guess per attempt, which also makes the pairing fail visibly for the honest side.

## What we have

- A meeting place that can carry notes by room: `Rendezvous` (`rendezvous.odin`; `RendezvousBoard` in memory, `RendezvousFreenet` on the public Freenet network, the DERP relay by channel name). Notes are small binary blobs by `room` and `key`.
- `nacl.odin` (box, secretbox style seal) and `core:crypto` for hashes and AEAD.
- A word free invite that already holds everything the guest needs.

## What is missing

1. **A PAKE.** `core:crypto` has `ristretto255` (public) and `_edwards25519` (internal group operations, the same curve the Blood tool uses), but no SPAKE2. The Blood version is 85 lines plus a 323 line curve file because it has to be wire compatible with python-spake2; ours does not need to be, so it can use ristretto255 (prime order group, no cofactor traps): `A = x*G + w*M`, `B = y*G + w*N`, key from `(B - w*N) * x`, with `M`, `N` made by hashing fixed strings to the group and `w` from HKDF of the code. `core:crypto/ristretto255` has what is needed (checked 2026-12-25): `ge_set_wide_bytes` (64 hashed bytes to a group element: `M` and `N` from SHA-512 of fixed strings), `ge_scalarmult`, `ge_scalarmult_generator`, `ge_add`, `ge_negate`, `ge_set_bytes` (refuses an invalid element), `sc_set_bytes_wide` (a scalar from 64 bytes).
2. **A room that is not secret.** The number is public. Two pairings that pick the same number must not break each other: the room holds up to two sides, a third message is ignored, and a failed key check ends that attempt (the Blood tool allocates numbers at the server; with a rendezvous without a server, pick the number at random from a range large enough for the people on the same relay at the same time, and say "taken" when the room already holds two sides).
3. **Key confirmation.** After SPAKE2 both sides send an HMAC of the transcript under the shared key. A mismatch means a wrong code (or a man in the middle): stop, tell the person, do not retry silently, and count the attempt so that the room is closed after the first failure (the number is then used up, as in wormhole).
4. **The payload.** Once the key is confirmed, each side seals its own `Invite` (or only its candidate list; the `secret` can then be derived from the PAKE key instead of being sent) with the key and posts it to the room. The existing `Link` then connects as before. The short code has no part in the packets.

## The smallest step that is useful (done 2026-12-25)

`pair.odin` has `PairStart` / `PairFinish` / `PairTag` / `PairTagOk` on ristretto255 (symmetric SPAKE2 with one hashed blind point `M`, key = sha256 over the code hash, the application identity, the two messages in sorted order and the shared point; the tag is an HMAC over the messages in sender then receiver order, so it cannot be sent back), tested in `pair_test.odin` (same code same key, a mistyped code or another application another key and a tag that fails, bad, short and reflected messages, one attempt per `Pair`). `pair_room.odin` (step 2, 2026-12-25) runs it over any `Rendezvous`: room `pair:<number>`, notes `[type][side id][...]`, our message, then our invite sealed (NaCl secretbox) with the key and the tag; a note that does not open or whose tag is wrong is `.WRONG_CODE`, a room with more than one other side is `.ROOM_FULL`, and a program reads the other's sealed note only after its own was left once (else the one that finishes first would never hand over its invite: found by the first test). Tested on `RendezvousBoard` (`pair_room_test.odin`: same code, wrong code, two numbers, a crowd). `pair_code.odin` + `pair_words.odin` (step 3, 2026-12-25): our own list of 256 plain nouns (no word starts another, none is one edit from another), `PairCodeMake` (`<number>-<word>-<word>`, 2 to 6 words), `PairCodeClean` (capitals, spaces, runs of dashes), `PairCodeParse`, and `PairCodeSuggest` (a word that is not on the list gets the nearest one within two edits, nothing for a word that is far from all). Not done: choosing the number (random from a range, with the room telling when it is taken: for now the caller picks it), the tools. The original plan of this step:

A library function pair, no network: `PairStart(code, entropy) -> (message, state)` and `PairFinish(state, their_message) -> key` over ristretto255, with tests (same code gives the same key on both ends, a different code does not, a reflected message is refused, an element that is not in the group is refused). Then a `PairRoom` that runs it over a `Rendezvous` with the key confirmation and the sealed invite exchange, tested on `RendezvousBoard`. The tools (`tool/chat`, `amsg`) would take `--pair CODE` last.

## Open questions

- Word list: 256 words in two lists needs a list with no near sounding pairs; the PGP word list is the known choice (public domain text in the wormhole project; we need our own copy of the list, or our own list).
- A hostile room: whoever runs the rendezvous sees both messages and can try ONE code (the attempt); it can also drop a message, which makes pairing fail but never succeed with a wrong party.
- Whether to be compatible with magic-wormhole at all. It would allow `wormhole send` to reach our members, but needs python-spake2's exact group and message format (the Blood tool shows how) and the mailbox server's WebSocket protocol; a lot more work for no use in our own programs. Recommended: not compatible.

## What the Blood tool also does that we may borrow

- Exit codes and a `--json` event stream for scripts (amsg already has `--json`).
- A fingerprint to compare aloud after pairing (`--verify`) for people who want certainty beyond the short code.
- Typo suggestion for a word code (`InviteSuggest` does the same for our long code, since 2026-12-25).
