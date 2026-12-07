#+build !js
package p2p

import "base:runtime"
import "core:net"
import "core:os"
import "core:testing"
import "core:time"

@(test)
TlsVerifyChainTest :: proc(t: ^testing.T) {
    context.allocator = runtime.heap_allocator()         // the certificates parsed from the fixture stay allocated to the end
    built_in, _, _ := TlsRootsSummary()
    testing.expect_value(t, built_in, 2)

    chain: TlsRoots
    testing.expect_value(t, TlsRootsAddPem(&chain, TEST_CHAIN), 5)
    ders: [dynamic][]byte
    defer delete(ders)
    for der in chain.ders {
        append(&ders, der)
    }
    pinned: time.Time = time.unix(1_795_000_000, 0)           // 2026-11-18, inside the validity of the leaf
    why, ok := TlsVerifyChain(ders[:], "derp8e.tailscale.com", pinned)
    testing.expect(t, ok, why)

    why, ok = TlsVerifyChain(ders[:], "derp1.tailscale.com", pinned)
    testing.expect(t, !ok && strings_contain(why, "not for"))
    delete(why)

    late: time.Time = time.unix(2_000_000_000, 0)             // 2033
    why, ok = TlsVerifyChain(ders[:], "derp8e.tailscale.com", late)
    testing.expect(t, !ok && strings_contain(why, "date"))
    delete(why)
    early: time.Time = time.unix(1_600_000_000, 0)            // 2020
    why, ok = TlsVerifyChain(ders[:], "derp8e.tailscale.com", early)
    testing.expect(t, !ok)
    delete(why)

    // one byte of the leaf changed: it no longer verifies
    damaged: []byte = make([]byte, len(ders[0]))
    defer delete(damaged)
    copy(damaged, ders[0])
    damaged[len(damaged) / 2] ~= 1
    broken: [dynamic][]byte
    defer delete(broken)
    append(&broken, damaged)
    for i in 1 ..< len(ders) {
        append(&broken, ders[i])
    }
    why, ok = TlsVerifyChain(broken[:], "derp8e.tailscale.com", pinned)
    testing.expect(t, !ok)
    delete(why)

    // a leaf alone cannot reach a root
    why, ok = TlsVerifyChain(ders[:1], "derp8e.tailscale.com", pinned)
    testing.expect(t, !ok && strings_contain(why, "authority"))
    delete(why)

    // an address is not a name
    why, ok = TlsVerifyChain(ders[:], "192.0.2.1", pinned)
    testing.expect(t, !ok)
    delete(why)
}

@(private)
strings_contain :: proc(text: string, part: string) -> bool {
    for i in 0 ..= len(text) - len(part) {
        if text[i:i + len(part)] == part {
            return true
        }
    }
    return false
}

// A site whose authority Windows does not keep in its store until it has used it (example.com, only when asked for: P2P_LIVE=1). Windows
// names the root, the rest is checked here. Elsewhere there is no such help, so a refusal is not a failure.
@(test)
TlsSystemTrustLiveTest :: proc(t: ^testing.T) {
    if os.get_env("P2P_LIVE", context.temp_allocator) == "" {
        return
    }
    socket, dial_error, dial_ok := TcpDial("example.com", 443)
    testing.expect(t, dial_ok, dial_error)
    if !dial_ok {
        delete(dial_error)
        return
    }
    tls: Tls
    connected: bool = TlsConnect(&tls, socket, "example.com")
    when ODIN_OS == .Windows {
        testing.expect(t, connected, tls.failure)
    }
    if connected {
        TlsClose(&tls)
    } else {
        net.close(socket)
    }
}
