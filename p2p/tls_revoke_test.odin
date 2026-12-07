#+build !js
package p2p

import "base:runtime"
import "core:crypto/x509"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

// ---------------------------------------------------------------------------------------------------------------- tests

REVOKE_TEST_CHAIN :: #load("trust/revoke_test_chain.pem")
REVOKE_TEST_CRL :: #load("trust/revoke_test.crl")
@(private)
revoke_crl_bytes: []byte = REVOKE_TEST_CRL
ISRG_X2_REAL_CRL :: #load("trust/isrg_x2_real.crl")

@(private)
revoke_test_serves: int

// The hook, the cache and the counter are global and the test runner is multi threaded: every test that fetches a list takes this lock.
// Without it CrlFetchTest got the list of the hook instead of asking its own server, whose thread then waited in accept forever.
@(private)
crl_test_lock: sync.Mutex

@(private)
RevokeTestServe :: proc(url: string) -> []byte {
    revoke_test_serves += 1
    copy_of: []byte = make([]byte, len(REVOKE_TEST_CRL), runtime.heap_allocator())
    copy(copy_of, REVOKE_TEST_CRL)
    return copy_of
}

// A list made with openssl for a small authority of our own (a good certificate and a revoked one), and the real list of ISRG Root X2.
@(test)
TlsRevocationTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&crl_test_lock)
    context.allocator = runtime.heap_allocator()
    pinned: time.Time = time.unix(1_795_000_000, 0)                   // 2026-11-18
    os.set_env("P2P_CACHE_DIR", "off")
    defer os.unset_env("P2P_CACHE_DIR")

    authority_chain: TlsRoots
    testing.expect_value(t, TlsRootsAddPem(&authority_chain, REVOKE_TEST_CHAIN), 3)
    good, revoked, authority: x509.Certificate = authority_chain.certs[0], authority_chain.certs[1], authority_chain.certs[2]

    // the list: parsed, signed by the authority, lists the second certificate only
    crl, parsed := CrlParse(REVOKE_TEST_CRL)
    testing.expect(t, parsed)
    testing.expect(t, CrlVerify(&crl, &authority, pinned))
    testing.expect(t, !CrlHas(&crl, good.serial))
    testing.expect(t, CrlHas(&crl, revoked.serial))
    testing.expect(t, !CrlVerify(&crl, &good, pinned))                                       // not its issuer
    testing.expect(t, !CrlVerify(&crl, &authority, time.unix(2_700_000_000, 0)))             // 2055: past its next update
    testing.expect(t, !CrlVerify(&crl, &authority, time.unix(1_600_000_000, 0)))             // 2020: before it was made
    damaged: []byte = make([]byte, len(REVOKE_TEST_CRL))
    defer delete(damaged)
    copy(damaged, REVOKE_TEST_CRL)
    damaged[len(damaged) - 10] ~= 1                                                          // a byte of the signature
    broken, broken_parsed := CrlParse(damaged)
    testing.expect(t, broken_parsed && !CrlVerify(&broken, &authority, pinned))
    damaged[len(damaged) - 10] ~= 1
    damaged[60] ~= 1                                                                         // a byte of the signed part
    changed, changed_parsed := CrlParse(damaged)
    testing.expect(t, !changed_parsed || !CrlVerify(&changed, &authority, pinned))
    _, truncated_parsed := CrlParse(revoke_crl_bytes[:len(REVOKE_TEST_CRL) - 7])
    testing.expect(t, !truncated_parsed)

    // where the certificates say their list is
    urls: [4]string
    testing.expect_value(t, CrlUrls(&good, urls[:]), 1)
    testing.expect_value(t, urls[0], "http://crl.test.invalid/ca.crl")

    // the whole check through the cache, the list coming from the hook instead of the network
    crl_fetch_hook = RevokeTestServe
    defer {
        crl_fetch_hook = nil
    }
    good_chain: []^x509.Certificate = {&good, &authority}
    revoked_chain: []^x509.Certificate = {&revoked, &authority}
    why, ok := TlsRevocationCheck(good_chain, pinned, .STRICT)
    testing.expect(t, ok, why)
    testing.expect_value(t, revoke_test_serves, 1)
    why, ok = TlsRevocationCheck(revoked_chain, pinned, .SOFT)
    testing.expect(t, !ok && strings.contains(why, "revoked"))
    delete(why)
    testing.expect_value(t, revoke_test_serves, 1)                                           // the list was kept
    why, ok = TlsRevocationCheck(revoked_chain, pinned, .OFF)
    testing.expect(t, ok)

    // a list that cannot be had: let through softly, refused strictly (and not asked again at once)
    crl_fetch_hook = proc(url: string) -> []byte {
        revoke_test_serves += 1
        return nil
    }
    sync.mutex_lock(&crl_mutex)
    clear(&crl_cache)
    sync.mutex_unlock(&crl_mutex)
    before: int = revoke_test_serves
    why, ok = TlsRevocationCheck(good_chain, pinned, .SOFT)
    testing.expect(t, ok)
    why, ok = TlsRevocationCheck(good_chain, pinned, .STRICT)
    testing.expect(t, !ok && strings.contains(why, "cannot tell"))
    delete(why)
    testing.expect_value(t, revoke_test_serves, before + 1)

    // the real list of ISRG Root X2: signed by it, one revoked certificate, and not the Root YE of the captured relay chain
    x2: TlsRoots
    testing.expect_value(t, TlsRootsAddPem(&x2, ISRG_ROOT_X2), 1)
    real_crl, real_parsed := CrlParse(ISRG_X2_REAL_CRL)
    testing.expect(t, real_parsed)
    real_time: time.Time = time.unix(1_795_000_000, 0)
    testing.expect(t, CrlVerify(&real_crl, &x2.certs[0], real_time))
    superseded: []byte = {0x6F, 0x5E, 0x60, 0xE6, 0x9C, 0x3A, 0x74, 0x69, 0x90, 0x66, 0x19, 0xD5, 0x6E, 0x4F, 0x49, 0x9A}
    root_ye_serial: []byte = {0x00, 0x87, 0x21, 0x65, 0xFC, 0x34, 0xB6, 0xE5, 0xFB, 0xA8, 0xAD, 0xD5, 0xB3, 0x70, 0x5F, 0xB5, 0x3A}
    testing.expect(t, CrlHas(&real_crl, superseded))
    testing.expect(t, !CrlHas(&real_crl, root_ye_serial))

    CrlDiskCacheCheck(t)
}

CrlTestServer :: struct {
    listener: net.TCP_Socket,
    variant: int,
}

CrlTestServe :: proc(data: rawptr) {
    server: ^CrlTestServer = cast(^CrlTestServer)data
    client, _, accept_error := net.accept_tcp(server.listener)
    if accept_error != nil {
        return
    }
    defer net.close(client)
    net.set_option(client, .Receive_Timeout, time.Second * 3)
    request: [1024]byte
    length: int
    for !strings.contains(string(request[:length]), "\r\n\r\n") && length < len(request) {
        count, error := net.recv_tcp(client, request[length:])
        if error != nil || count <= 0 {
            return
        }
        length += count
    }
    switch server.variant {
    case 0:
        head: string = fmt.tprintf("HTTP/1.1 200 OK\r\nContent-Type: application/pkix-crl\r\nContent-Length: %d\r\n\r\n", len(REVOKE_TEST_CRL))
        net.send_tcp(client, transmute([]byte)head)
        net.send_tcp(client, REVOKE_TEST_CRL)
    case 1:
        // two chunks, in pieces that do not meet the boundaries of the chunks
        net.send_tcp(client, transmute([]byte)string("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"))
        half: int = len(REVOKE_TEST_CRL) / 2
        first: string = fmt.tprintf("%x\r\n", half)
        net.send_tcp(client, transmute([]byte)first)
        net.send_tcp(client, revoke_crl_bytes[:half])
        second: string = fmt.tprintf("\r\n%x\r\n", len(REVOKE_TEST_CRL) - half)
        net.send_tcp(client, transmute([]byte)second)
        net.send_tcp(client, revoke_crl_bytes[half:])
        net.send_tcp(client, transmute([]byte)string("\r\n0\r\n\r\n"))
    case:
        net.send_tcp(client, transmute([]byte)string("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n"))
    }
    time.sleep(50 * time.Millisecond)
}

// The HTTP side against a server on loopback: Content-Length, chunked, and a 404.
@(test)
CrlFetchTest :: proc(t: ^testing.T) {
    sync.mutex_guard(&crl_test_lock)
    for variant in 0 ..< 3 {
        listener, listen_error := net.listen_tcp({address = net.IP4_Loopback, port = 0})
        testing.expect(t, listen_error == nil)
        endpoint, _ := net.bound_endpoint(listener)
        server: CrlTestServer = {listener, variant}
        worker: ^thread.Thread = thread.create_and_start_with_data(&server, CrlTestServe)
        body, body_ok := CrlFetch(fmt.tprintf("http://127.0.0.1:%d/x.crl", endpoint.port))
        thread.join(worker)
        thread.destroy(worker)
        net.close(listener)
        if variant == 2 {
            testing.expect(t, !body_ok)
        } else {
            testing.expectf(t, body_ok && string(body) == string(REVOKE_TEST_CRL), "variant %d", variant)
        }
        delete(body, runtime.heap_allocator())
    }
}

// A list fetched once is on the disk for the next run, is verified again when read back, and a damaged or foreign file is ignored.
// (Run from TlsRevocationTest: both use the cache and the hook, which are global, and tests run in parallel.)
@(private)
CrlDiskCacheCheck :: proc(t: ^testing.T) {
    context.allocator = runtime.heap_allocator()
    pinned: time.Time = time.unix(1_795_000_000, 0)
    temp_directory, _ := os.temp_directory(context.temp_allocator)      // not the TEMP variable: it exists on Windows only
    folder: string = fmt.aprintf("%s/p2p_crl_%d", temp_directory, time.tick_now()._nsec)
    defer os.remove_all(folder)
    defer delete(folder)
    os.set_env("P2P_CACHE_DIR", folder)
    defer os.unset_env("P2P_CACHE_DIR")

    chain: TlsRoots
    testing.expect_value(t, TlsRootsAddPem(&chain, REVOKE_TEST_CHAIN), 3)
    revoked, authority: x509.Certificate = chain.certs[1], chain.certs[2]
    chain_pointers: []^x509.Certificate = {&revoked, &authority}
    url: string = "http://crl.test.invalid/ca.crl"
    clear_memory :: proc() {
        sync.mutex_lock(&crl_mutex)
        clear(&crl_cache)
        sync.mutex_unlock(&crl_mutex)
    }
    clear_memory()
    crl_fetch_hook = RevokeTestServe
    defer {
        crl_fetch_hook = nil
    }

    before: int = revoke_test_serves
    why, ok := TlsRevocationCheck(chain_pointers, pinned, .SOFT)
    testing.expect(t, !ok && strings.contains(why, "revoked"))
    delete(why)
    testing.expect_value(t, revoke_test_serves, before + 1)
    path: string = CrlDiskPath(url)
    testing.expect(t, os.is_file(path))

    // a new run: nothing in memory, the file answers, nothing is fetched
    clear_memory()
    why, ok = TlsRevocationCheck(chain_pointers, pinned, .SOFT)
    testing.expect(t, !ok && strings.contains(why, "revoked"))
    delete(why)
    testing.expect_value(t, revoke_test_serves, before + 1)

    // a file that is not a good list (a changed byte) is ignored: the list is fetched again and the file replaced
    data, _ := os.read_entire_file(path, context.allocator)
    data[len(data) - 5] ~= 1
    _ = os.write_entire_file(path, data)
    delete(data)
    clear_memory()
    why, ok = TlsRevocationCheck(chain_pointers, pinned, .SOFT)
    testing.expect(t, !ok)
    delete(why)
    testing.expect_value(t, revoke_test_serves, before + 2)
    clear_memory()
    why, ok = TlsRevocationCheck(chain_pointers, pinned, .SOFT)
    delete(why)
    testing.expect_value(t, revoke_test_serves, before + 2)                                  // the replaced file is good again

    // past its next update (2055): the file is not used
    clear_memory()
    old_serves: int = revoke_test_serves
    _, _ = TlsRevocationCheck(chain_pointers, time.unix(2_700_000_000, 0), .SOFT)
    testing.expect_value(t, revoke_test_serves, old_serves + 1)

    // no cache wanted
    os.set_env("P2P_CACHE_DIR", "off")
    testing.expect_value(t, CrlDiskPath(url), "")
}
