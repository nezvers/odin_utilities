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

// What a finished pairing gives to the program that goes on: a room name and a password, both made from the key (the key itself never leaves).
PairSecret :: struct {
    room:     [32]byte,                 // hex of the first 16 bytes of sha256(label "room" || key)
    password: [32]byte,                 // hex of the first 16 bytes of sha256(label "password" || key)
}

// Runs the whole pairing over the public Freenet network, blocking: opens a light node on `pair:<number>`, runs the PairRoom until it ends and keeps
// the node a while so the other side can finish. `log` gets a status line about every 10 s (nil: none). Answers the end state (DONE gives `secret`).
PairRun :: proc(parts: PairCodeParts, code: string, identity: string, secret: ^PairSecret, log: proc(text: string)) -> PairRoomState {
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
    if !PairRoomBegin(room, parts.number, code, identity, entropy[:], placeholder) {
        light.LightClose(node)
        return .BROKEN
    }
    started: i64 = LinkNow()
    last_note: i64
    result: PairRoomState = .WAITING_MESSAGE
    for LinkNow() - started < PAIR_TIMEOUT_MS {
        now: i64 = LinkNow()
        light.LightUpdate(node, now)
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
}

// A new code for the host: a random number 1..9999 and random words. A busy number is answered with ROOM_FULL, the host makes another.
PairHostCode :: proc(buffer: []byte) -> string {
    random: [4]byte
    crypto.rand_bytes(random[:])
    number: u32 = (u32(random[0]) | u32(random[1]) << 8) % 9999 + 1
    return PairCodeMake(buffer, number, random[2:])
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
    for c in a.room {
        testing.expect(t, (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'), "hex only")
    }
}
