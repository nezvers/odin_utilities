#+build !js
package p2p

import "core:os"
import "core:testing"
import "core:time"

// ---------------------------------------------------------------------------------------------------------------- tests

@(test)
DerpFramesTest :: proc(t: ^testing.T) {
    alice, alice_public, bob, bob_public, server, server_public: BoxKey
    testing.expect(t, BoxKeyGenerate(&alice, &alice_public))
    testing.expect(t, BoxKeyGenerate(&bob, &bob_public))
    testing.expect(t, BoxKeyGenerate(&server, &server_public))

    // ClientInfo: the server (who knows its private key) opens what the client sealed
    info: [5 + 32 + 24 + 16 + 32]byte
    nonce: [BOX_NONCE_SIZE]byte = BoxNonce()
    length: int = DerpClientInfo(info[:], alice, alice_public, server_public, nonce)
    testing.expect_value(t, info[0], DERP_FRAME_CLIENT_INFO)
    testing.expect_value(t, int(info[4]), length - 5)
    testing.expect_value(t, string(info[5:37]), string(alice_public[:]))
    opened: [64]byte
    testing.expect(t, BoxOpen(opened[:], info[5 + 32 + 24:length], nonce, BoxShared(server, alice_public)))
    testing.expect_value(t, string(opened[:13]), `{"version":2}`)

    // SendPacket towards bob: the layout of derpnet, and bob can open it
    data: string = "hello through the relay"
    frame: [256]byte
    sent: int = DerpSendFrame(frame[:], bob_public, BoxShared(alice, bob_public), nonce, transmute([]byte)data)
    testing.expect_value(t, frame[0], DERP_FRAME_SEND_PACKET)
    testing.expect_value(t, sent, 5 + 32 + 24 + 16 + len(data))
    testing.expect_value(t, int(frame[3]) << 8 | int(frame[4]), sent - 5)
    testing.expect_value(t, string(frame[5:37]), string(bob_public[:]))
    packet: [64]byte
    testing.expect(t, BoxOpen(packet[:], frame[5 + 32 + 24:sent], nonce, BoxShared(bob, alice_public)))
    testing.expect_value(t, string(packet[:len(data)]), data)
    // a third party cannot read it
    stranger, stranger_public: BoxKey
    testing.expect(t, BoxKeyGenerate(&stranger, &stranger_public))
    testing.expect(t, !BoxOpen(packet[:], frame[5 + 32 + 24:sent], nonce, BoxShared(stranger, alice_public)))
}

// Against a real public relay, only when asked for (P2P_LIVE=1): the network is not part of the normal test run.
@(test)
DerpLiveTest :: proc(t: ^testing.T) {
    if os.get_env("P2P_LIVE", context.temp_allocator) == "" {
        return
    }
    private_a, public_a, private_b, public_b: BoxKey
    testing.expect(t, BoxKeyGenerate(&private_a, &public_a))
    testing.expect(t, BoxKeyGenerate(&private_b, &public_b))
    a: ^Derp = new(Derp)
    b: ^Derp = new(Derp)
    defer free(a)
    defer free(b)
    host: string = DERP_SERVERS[3].host
    testing.expect(t, DerpOpen(a, host, private_a))
    testing.expect(t, DerpOpen(b, host, private_b))
    defer DerpClose(a)
    defer DerpClose(b)
    message: string = "through a real relay"
    testing.expect(t, DerpSend(a, public_b, transmute([]byte)message))
    buffer: [256]byte
    for _ in 0 ..< 3000 {
        packet, ok, _ := DerpPoll(b, buffer[:])
        if ok {
            testing.expect_value(t, string(buffer[:packet.length]), message)
            testing.expect_value(t, packet.from, public_a)
            return
        }
        time.sleep(time.Millisecond)
    }
    testing.expect(t, false, "nothing arrived through the relay")
}
