#+build !js
package p2p

import "core:crypto"
import "core:crypto/sha2"
import "core:fmt"
import "core:net"
import "core:testing"
import "core:time"

import light "../freenet/light"

PAIR_TIMEOUT_MS :: 300_000
PAIR_LINGER_MS :: 15_000                // our sealed note must reach the network before the node closes
PAIR_PEEK_MS :: 4_000                   // a host looks this long at the room before it says its code: a room with notes is taken
PAIR_HOST_TRIES :: 8                    // numbers a host tries before it gives up

// What a finished pairing gives to the program that goes on: a room name and a password, both made from the key (the key itself never leaves).
PairSecret :: struct {
    room:     [32]byte,                 // hex of the first 16 bytes of sha256(label "room" || key)
    password: [32]byte,                 // hex of the first 16 bytes of sha256(label "password" || key)
    check:    [PAIR_CHECK_MAX]byte,     // four words of the list that both people can read aloud, see PairSecretCheck
    check_length: int,
    payload: [PAIR_PAYLOAD_MAX]byte,    // what the other side sent along (a host's group), payload_length bytes
    payload_length: int,
}

PAIR_CHECK_WORDS :: 4                   // 32 bits: somebody in between has one chance in four billion of showing the same words to both
PAIR_CHECK_MAX :: PAIR_CHECK_WORDS * 12

// Runs the whole pairing over the public Freenet network, blocking: opens a light node on `pair:<number>`, runs the PairRoom until it ends and keeps
// the node a while so the other side can finish. `log` gets a status line about every 10 s (nil: none). Answers the end state (DONE gives `secret`).
// `announce` (a host): the code is not said before the room was seen empty (PAIR_PEEK_MS after the network is ready); a room with notes of
// somebody else answers TAKEN at once and nothing was said, so the host can try another number (PairHost).
PairRun :: proc(parts: PairCodeParts, code: string, identity: string, secret: ^PairSecret, log: proc(text: string), announce: proc(code: string) = nil, payload: []byte = nil) -> PairRoomState {
    node: ^light.Light = new(light.Light)
    defer free(node)
    name: string = fmt.tprintf("pair:%s", parts.number)
    if !light.LightOpen(node, name, {gateways = FreenetGatewaysCurrent()}) {
        if log != nil { log(fmt.tprintf("freenet: %s", node.error)) }
        return .BROKEN
    }
    provider: Rendezvous = RendezvousFreenet(node)
    entropy: [PAIR_ROOM_ENTROPY]byte
    crypto.rand_bytes(entropy[:])
    room: ^PairRoom = new(PairRoom)
    defer free(room)
    // the secret room is what the pairing is for: the sealed note only has to be there, and has to read as an invite (an address of the
    // documentation range, nobody connects to it)
    placeholder: Invite = {kind = .INVITE}
    InviteAddCandidate(&placeholder, {address = net.IP4_Address{192, 0, 2, 1}, port = 9})
    if !PairRoomBegin(room, parts.number, code, identity, entropy[:], placeholder) || !PairRoomPayload(room, payload) {
        light.LightClose(node)
        return .BROKEN
    }
    started: i64 = LinkNow()
    last_note: i64
    result: PairRoomState = .WAITING_MESSAGE
    announced: bool = announce == nil
    ready_at: i64
    for LinkNow() - started < PAIR_TIMEOUT_MS {
        now: i64 = LinkNow()
        light.LightUpdate(node, now)
        if !announced {
            if light.LightReady(node) && ready_at == 0 {
                ready_at = now
            }
            if ready_at != 0 && now - ready_at >= PAIR_PEEK_MS {
                probe: [RENDEZVOUS_NOTE_MAX]byte
                if _, found := light.LightFetch(node, 0, probe[:]); found {
                    light.LightClose(node)
                    return .TAKEN
                }
                announce(code)
                announced = true
            }
            time.sleep(10 * time.Millisecond)
            continue
        }
        if log != nil && now - last_note >= 10_000 {
            last_note = now
            visible: int
            probe: [RENDEZVOUS_NOTE_MAX]byte
            text: string = ""
            for {
                length, found := light.LightFetch(node, visible, probe[:])
                if !found { break }
                if length >= PAIR_NOTE_HEADER {
                    text = fmt.tprintf("%s [type %d side %x len %d]", text, probe[0], GetU32BE(probe[1:]), length)
                }
                visible += 1
            }
            log(fmt.tprintf("t %d s: freenet ready %v, %d note(s) in the room%s, pairing %v", (now - started) / 1000, light.LightReady(node), visible, text, room.state))
        }
        state: PairRoomState = PairRoomUpdate(room, provider, now)
        #partial switch state {
        case .DONE, .WRONG_CODE:
            // a wrong code is found out by the other side through our note too: it has to get there
            for linger: i64 = LinkNow(); LinkNow() - linger < PAIR_LINGER_MS; {
                light.LightUpdate(node, LinkNow())
                PairRoomRefresh(room, provider, LinkNow())
                time.sleep(10 * time.Millisecond)
            }
            if state == .DONE && secret != nil {
                PairSecretMake(secret, room.key[:])
                copy(secret.payload[:], room.their_payload[:room.their_payload_length])
                secret.payload_length = room.their_payload_length
            }
            result = state
        case .ROOM_FULL, .BROKEN:
            result = state
        }
        if result != .WAITING_MESSAGE { break }
        time.sleep(10 * time.Millisecond)
    }
    light.LightClose(node)
    return result
}

// Room name and password from a key, each under its own label so that one does not give the other.
PairSecretMake :: proc(secret: ^PairSecret, key: []byte) {
    labels: [2]string = {"peer_to_peer pair room v1", "peer_to_peer pair password v1"}
    for label, i in labels {
        digest: [32]byte
        state: sha2.Context_256
        sha2.init_256(&state)
        sha2.update(&state, transmute([]byte)label)
        sha2.update(&state, key)
        sha2.final(&state, digest[:])
        target: ^[32]byte = &secret.room if i == 0 else &secret.password
        DIGITS: string = "0123456789abcdef"
        for b, j in digest[:16] {
            target[j * 2] = DIGITS[b >> 4]
            target[j * 2 + 1] = DIGITS[b & 15]
        }
    }
    // words to compare aloud: each side got its key from its own run of the exchange, so a man in the middle (who made a different key with
    // each) shows different words to the two people
    label: string = "peer_to_peer pair check v1"
    digest: [32]byte
    state: sha2.Context_256
    sha2.init_256(&state)
    sha2.update(&state, transmute([]byte)label)
    sha2.update(&state, key)
    sha2.final(&state, digest[:])
    length: int
    for i in 0 ..< PAIR_CHECK_WORDS {
        words: [256]string = PAIR_WORDS
        word: string = words[digest[i]]
        if i > 0 {
            secret.check[length] = ' '
            length += 1
        }
        copy(secret.check[length:], word)
        length += len(word)
    }
    secret.check_length = length
}

// The words of a finished pairing as text (they point into the secret).
PairSecretCheck :: proc(secret: ^PairSecret) -> string {
    return string(secret.check[:secret.check_length])
}

// A new code for the host: a random number 1..9999 (or `number`, for a test that wants a busy one) and random words.
// `words` is 2 to PAIR_CODE_WORDS_MAX: more words are a longer password (8 bits each) for a room that somebody watches.
PairHostCode :: proc(buffer: []byte, number: u32 = 0, words: int = 2) -> string {
    random: [2 + PAIR_CODE_WORDS_MAX]byte
    crypto.rand_bytes(random[:])
    chosen: u32 = number if number != 0 else (u32(random[0]) | u32(random[1]) << 8) % 9999 + 1
    return PairCodeMake(buffer, chosen, random[2:2 + clamp(words, 2, PAIR_CODE_WORDS_MAX)])
}

// The host side: makes a code, looks at the room, says the code (`announce`) only when the number is free, else takes another number
// (up to PAIR_HOST_TRIES; TAKEN when all were). A ROOM_FULL after the code was said (two strangers came) is the end: the person is told.
PairHost :: proc(identity: string, secret: ^PairSecret, log: proc(text: string), announce: proc(code: string), first_number: u32 = 0, words: int = 2, payload: []byte = nil) -> PairRoomState {
    buffer: [PAIR_CODE_MAX]byte
    for attempt in 0 ..< PAIR_HOST_TRIES {
        code: string = PairHostCode(buffer[:], first_number if attempt == 0 else 0, words)
        parts, _, _ := PairCodeParse(code)
        state: PairRoomState = PairRun(parts, code, identity, secret, log, announce, payload)
        if state != .TAKEN {
            return state
        }
        if log != nil { log("that number is taken, trying another") }
    }
    return .TAKEN
}

// The whole pairing for a program with a plain console (stdout and stderr): the host prints its code, the guest's typed code is cleaned and
// checked (a typo gets "Did you mean"), the outcome is said in words. Answers 0 when `secret` is filled, else the exit code the program ends with
// (2: the typed code is no code, 3: wrong code, busy or damaged, 1: nobody came).
PairConsole :: proc(is_host: bool, typed: string, identity: string, secret: ^PairSecret, words: int = 2) -> int {
    state: PairRoomState
    log :: proc(text: string) { fmt.println(text) }
    if is_host {
        fmt.println("pairing: looking for a free number in Freenet...")
        state = PairHost(identity, secret, log, proc(code: string) {
            fmt.printfln("code: %s     (tell it to the other side: it works once)", code)
        }, 0, words)
    } else {
        code_buffer: [PAIR_CODE_MAX]byte
        code: string = PairCodeClean(code_buffer[:], typed)
        if _, ok, bad := PairCodeParse(code); !ok {
            suggestion_buffer: [PAIR_CODE_MAX]byte
            if fixed, found := PairCodeSuggest(suggestion_buffer[:], code); found {
                fmt.eprintfln("%q is not a code. Did you mean %s ?", bad, fixed)
            } else {
                fmt.eprintfln("%q is not a code: a number, then two words of the list (7-acorn-nest)", code)
            }
            return 2
        }
        parts, _, _ := PairCodeParse(code)
        fmt.println("pairing: waiting for the other side through Freenet...")
        state = PairRun(parts, code, identity, secret, log)
    }
    switch state {
    case .DONE:
        fmt.println("pairing: done, the code was right")
        fmt.printfln("check words: %s   (read them to each other: they must be the same on both sides)", PairSecretCheck(secret))
        return 0
    case .WRONG_CODE:
        fmt.eprintln("pairing: the other side did not know this code (or somebody is in between). It is used up: make a new one.")
    case .ROOM_FULL, .TAKEN:
        fmt.eprintln("pairing: that number is busy with other people. Try again.")
    case .BROKEN:
        fmt.eprintln("pairing: damaged notes in the room, or no Freenet.")
    case .IDLE, .WAITING_MESSAGE, .WAITING_SEALED:
        fmt.eprintln("pairing: nobody came within 5 minutes")
        return 1
    }
    return 3
}

@(test)
PairSecretMakeTest :: proc(t: ^testing.T) {
    key_a: [32]byte
    key_b: [32]byte
    key_b[0] = 1
    a, a_again, b: PairSecret
    PairSecretMake(&a, key_a[:])
    PairSecretMake(&a_again, key_a[:])
    PairSecretMake(&b, key_b[:])
    testing.expect(t, a == a_again, "the same key gives the same room and password")
    testing.expect(t, a.room != b.room && a.password != b.password, "another key gives another room and password")
    testing.expect(t, a.room != a.password, "the room name does not give the password")
    testing.expect(t, PairSecretCheck(&a) == PairSecretCheck(&a_again), "the same key shows the same words")
    testing.expect(t, PairSecretCheck(&a) != PairSecretCheck(&b), "another key shows other words")
    words: int = 1
    for c in PairSecretCheck(&a) {
        words += 1 if c == ' ' else 0
    }
    testing.expect_value(t, words, PAIR_CHECK_WORDS)
    for c in a.room {
        testing.expect(t, (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'), "hex only")
    }
}

@(test)
PairHostCodeWordsTest :: proc(t: ^testing.T) {
    buffer: [PAIR_CODE_MAX]byte
    for words in 2 ..= PAIR_CODE_WORDS_MAX {
        code: string = PairHostCode(buffer[:], 0, words)
        parts, ok, _ := PairCodeParse(code)
        testing.expect(t, ok, "a made code reads back")
        testing.expect_value(t, parts.count, words)
    }
    code: string = PairHostCode(buffer[:], 0, 99)
    parts, _, _ := PairCodeParse(code)
    testing.expect_value(t, parts.count, PAIR_CODE_WORDS_MAX)
    code = PairHostCode(buffer[:], 4242, 2)
    testing.expect(t, len(code) > 5 && code[:5] == "4242-", "a forced number is used")
}
