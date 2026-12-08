#+build !js
package p2p

import "base:intrinsics"
import "core:fmt"
import "core:net"
import "core:strconv"
import "core:testing"
import "core:thread"
import "core:time"

// ============================================================ tests

@(test)
PortMapNatPmpCodecTest :: proc(t: ^testing.T) {
    request: [PORTMAP_PCP_SIZE]byte
    testing.expect_value(t, PortMapNatPmpMapRequest(request[:], 4000, 4001, 7200), 12)
    testing.expect_value(t, GetU16BE(request[4:]), u16(4000))
    testing.expect_value(t, GetU16BE(request[6:]), u16(4001))
    testing.expect_value(t, GetU32BE(request[8:]), u32(7200))

    // what a router answers: version 0, opcode 129, result 0, epoch, ports, lifetime
    reply: [16]byte
    reply[1] = 129
    PutU16BE(reply[8:], 4000)
    PutU16BE(reply[10:], 4005)
    PutU32BE(reply[12:], 3600)
    port, lifetime, ok := PortMapNatPmpMapParse(reply[:], 4000)
    testing.expect(t, ok)
    testing.expect_value(t, port, u16(4005))
    testing.expect_value(t, lifetime, u32(3600))
    _, _, wrong_port := PortMapNatPmpMapParse(reply[:], 4001)
    testing.expect(t, !wrong_port)
    reply[2] = 0
    reply[3] = 2        // result: not authorized
    _, _, refused := PortMapNatPmpMapParse(reply[:], 4000)
    testing.expect(t, !refused)

    address: [12]byte
    address[1] = 128
    address[8], address[9], address[10], address[11] = 203, 0, 113, 7
    ip, ip_ok := PortMapNatPmpAddressParse(address[:])
    testing.expect(t, ip_ok && ip == net.IP4_Address{203, 0, 113, 7})
}

@(test)
PortMapPcpCodecTest :: proc(t: ^testing.T) {
    nonce: PortMapNonce = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12}
    request: [PORTMAP_PCP_SIZE]byte
    testing.expect_value(t, PortMapPcpRequest(request[:], {192, 168, 1, 20}, nonce, 4000, 4000, 7200), PORTMAP_PCP_SIZE)
    testing.expect_value(t, request[0], u8(2))
    testing.expect_value(t, request[1], u8(1))
    testing.expect_value(t, request[36], u8(17))
    testing.expect_value(t, request[20], u8(192))

    reply: [PORTMAP_PCP_SIZE]byte
    reply[0] = 2
    reply[1] = 0x81
    PutU32BE(reply[4:], 7200)
    copy(reply[24:36], nonce[:])
    PutU16BE(reply[42:], 4123)
    reply[54], reply[55] = 0xFF, 0xFF
    reply[56], reply[57], reply[58], reply[59] = 203, 0, 113, 7
    external, lifetime, ok := PortMapPcpParse(reply[:], nonce)
    testing.expect(t, ok)
    testing.expect_value(t, external, net.Endpoint{address = net.IP4_Address{203, 0, 113, 7}, port = 4123})
    testing.expect_value(t, lifetime, u32(7200))
    other: PortMapNonce = {9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9}
    _, _, wrong_nonce := PortMapPcpParse(reply[:], other)
    testing.expect(t, !wrong_nonce)
    reply[3] = 2
    _, _, refused := PortMapPcpParse(reply[:], nonce)
    testing.expect(t, !refused)
}

@(test)
PortMapTextTest :: proc(t: ^testing.T) {
    endpoint, path, ok := PortMapParseUrl("http://192.168.1.1:49152/rootDesc.xml")
    testing.expect(t, ok)
    testing.expect_value(t, endpoint, net.Endpoint{address = net.IP4_Address{192, 168, 1, 1}, port = 49152})
    testing.expect_value(t, path, "/rootDesc.xml")
    endpoint, path, ok = PortMapParseUrl("http://10.0.0.1/desc")
    testing.expect(t, ok && endpoint.port == 80 && path == "/desc")
    _, _, bad := PortMapParseUrl("https://router.local/x")
    testing.expect(t, !bad)

    testing.expect_value(t, TagValue("<a><controlURL>/ctl/IPConn</controlURL></a>", "controlURL"), "/ctl/IPConn")
    testing.expect_value(t, TagValue("<a></a>", "controlURL"), "")
    response: string = "HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=120\r\nLocation: http://192.168.1.1:5000/desc.xml\r\nST: x\r\n\r\n"
    testing.expect_value(t, HeaderValue(response, "location"), "http://192.168.1.1:5000/desc.xml")
    testing.expect_value(t, HeaderValue(response, "nothing"), "")
}

// A router on loopback that speaks PCP, then NAT-PMP only, over UDP.
@(private = "file")
FakeRouter :: struct {
    // what it saw, told when the test fails: a runner is not at hand
    running: bool,
    received, sent, last_length: int,
    first_byte: u8,
    send_error: net.UDP_Send_Error,
    socket: net.UDP_Socket,
    speaks_pcp: bool,
    address: net.IP4_Address,       // the public address it reports
    done: bool,
}

@(private = "file")
router_send :: proc(router: ^FakeRouter, reply: []byte, to: net.Endpoint) {
    if _, error := net.send_udp(router.socket, reply, to); error != nil {
        router.send_error = error
    } else {
        router.sent += 1
    }
}

@(private = "file")
FakeRouterRun :: proc(router: ^FakeRouter) {
    buffer: [128]byte
    start: i64 = LinkNow()
    intrinsics.atomic_store(&router.running, true)
    for !router.done && LinkNow() - start < 20000 {
        length, from, error := net.recv_udp(router.socket, buffer[:])
        if error != nil || length <= 0 {
            time.sleep(time.Millisecond)
            continue
        }
        router.received += 1
        router.last_length, router.first_byte = length, buffer[0]
        reply: [PORTMAP_PCP_SIZE]byte
        switch {
        case buffer[0] == 2 && length >= PORTMAP_PCP_SIZE:
            if !router.speaks_pcp {
                // NAT-PMP only: "unsupported version"
                reply[1] = 0x81
                reply[3] = 1
                router_send(router, reply[:8], from)
                continue
            }
            reply[0] = 2
            reply[1] = 0x81
            PutU32BE(reply[4:], 7200)
            copy(reply[24:36], buffer[24:36])
            reply[36] = 17
            PutU16BE(reply[40:], GetU16BE(buffer[40:]))
            PutU16BE(reply[42:], GetU16BE(buffer[42:]) + 100)
            reply[54], reply[55] = 0xFF, 0xFF
            copy(reply[56:60], router.address[:])
            router_send(router, reply[:], from)
        case buffer[0] == 0 && buffer[1] == 0:
            reply[1] = 128
            copy(reply[8:12], router.address[:])
            router_send(router, reply[:12], from)
        case buffer[0] == 0 && buffer[1] == 1:
            reply[1] = 129
            PutU16BE(reply[8:], GetU16BE(buffer[4:]))
            PutU16BE(reply[10:], GetU16BE(buffer[4:]) + 200)
            PutU32BE(reply[12:], GetU32BE(buffer[8:]))
            router_send(router, reply[:16], from)
        }
    }
}

@(private = "file")
TestRouterUdp :: proc(t: ^testing.T, speaks_pcp: bool, expected: PortMapProtocol, expected_port: int) {
    socket, make_error := net.make_unbound_udp_socket(.IP4)
    testing.expect(t, make_error == nil)
    defer net.close(socket)
    testing.expect(t, net.bind(socket, {address = net.IP4_Loopback, port = 0}) == nil)
    testing.expect(t, net.set_blocking(socket, false) == nil)
    endpoint, _ := net.bound_endpoint(socket)
    router: FakeRouter = {socket = socket, speaks_pcp = speaks_pcp, address = {203, 0, 113, 7}}
    worker: ^thread.Thread = thread.create_and_start_with_poly_data(&router, FakeRouterRun)
    defer thread.destroy(worker)
    // a loaded computer may take seconds to start a thread (GitHub's Windows): not part of what is tested
    for waited := LinkNow(); !intrinsics.atomic_load(&router.running) && LinkNow() - waited < 10000; {
        time.sleep(time.Millisecond)
    }

    state: ^PortMapState = new(PortMapState)
    defer free(state)
    started: i64 = LinkNow()
    mapped: bool = PortMapTryUdp(state, endpoint, {192, 168, 1, 20}, 4000, 4000)
    testing.expectf(t, mapped, "after %d ms: router at %v running %v received %d (last %d bytes, version %d) sent %d send error %v", LinkNow() - started, endpoint,
        router.running, router.received, router.last_length, router.first_byte, router.sent, router.send_error)
    testing.expect_value(t, state.protocol, expected)
    testing.expect_value(t, state.external, net.Endpoint{address = net.IP4_Address{203, 0, 113, 7}, port = expected_port})
    router.done = true
    thread.join(worker)
}

@(test)
PortMapPcpRouterTest :: proc(t: ^testing.T) {
    TestRouterUdp(t, true, .PCP, 4100)
}

@(test)
PortMapNatPmpRouterTest :: proc(t: ^testing.T) {
    TestRouterUdp(t, false, .NAT_PMP, 4200)
}

@(test)
PortMapSilentRouterTest :: proc(t: ^testing.T) {
    // nobody answers: the attempt ends by its own timeout and says no
    socket, _ := net.make_unbound_udp_socket(.IP4)
    defer net.close(socket)
    net.bind(socket, {address = net.IP4_Loopback, port = 0})
    endpoint, _ := net.bound_endpoint(socket)
    state: ^PortMapState = new(PortMapState)
    defer free(state)
    started: i64 = LinkNow()
    testing.expect(t, !PortMapTryUdp(state, endpoint, {192, 168, 1, 20}, 4000, 300))
    testing.expect(t, LinkNow() - started < 2000)
    testing.expect_value(t, state.protocol, PortMapProtocol.NONE)
}

// A router description and control service over TCP on loopback.
@(private = "file")
FakeIgd :: struct {
    listener: net.TCP_Socket,
    port: int,
    done: bool,
    conflicts: int,                 // answer AddPortMapping with 718 this many times
    mapped_port: int,
    deleted: bool,
}

@(private = "file")
FakeIgdRun :: proc(igd: ^FakeIgd) {
    buffer: [4096]byte
    start: i64 = LinkNow()
    for !igd.done && LinkNow() - start < 8000 {
        client, _, accept_error := net.accept_tcp(igd.listener)
        if accept_error != nil {
            time.sleep(time.Millisecond)
            continue
        }
        // macOS and the BSDs hand out a connection that is non blocking like its (non blocking) listener: the receive timeout needs a blocking one
        net.set_blocking(client, true)
        net.set_option(client, .Receive_Timeout, 500 * time.Millisecond)
        length, _ := net.recv_tcp(client, buffer[:])
        request: string = string(buffer[:max(length, 0)])
        answer: [1024]byte
        text: string
        switch {
        case IndexOf(request, "GET /rootDesc.xml") == 0:
            text = fmt.bprintf(answer[:], "HTTP/1.1 200 OK\r\nContent-Type: text/xml\r\nConnection: close\r\n\r\n<root><device><serviceList><service><serviceType>urn:schemas-upnp-org:service:Layer3Forwarding:1</serviceType><controlURL>/ctl/L3F</controlURL></service></serviceList><deviceList><device><serviceList><service><serviceType>urn:schemas-upnp-org:service:WANIPConnection:1</serviceType><controlURL>/ctl/IPConn</controlURL></service></serviceList></device></deviceList></device></root>")
        case IndexOf(request, "#GetExternalIPAddress") >= 0:
            text = fmt.bprintf(answer[:], "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n<s:Envelope><s:Body><u:GetExternalIPAddressResponse><NewExternalIPAddress>203.0.113.7</NewExternalIPAddress></u:GetExternalIPAddressResponse></s:Body></s:Envelope>")
        case IndexOf(request, "#AddPortMapping") >= 0:
            if igd.conflicts > 0 {
                igd.conflicts -= 1
                text = fmt.bprintf(answer[:], "HTTP/1.1 500 Internal Server Error\r\nConnection: close\r\n\r\n<s:Envelope><s:Body><s:Fault><detail><UPnPError><errorCode>718</errorCode></UPnPError></detail></s:Fault></s:Body></s:Envelope>")
            } else {
                port_text: string = TagValue(request, "NewExternalPort")
                igd.mapped_port, _ = strconv.parse_int(port_text)
                text = fmt.bprintf(answer[:], "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n<s:Envelope><s:Body><u:AddPortMappingResponse/></s:Body></s:Envelope>")
            }
        case IndexOf(request, "#DeletePortMapping") >= 0:
            igd.deleted = true
            text = fmt.bprintf(answer[:], "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n")
        case:
            text = fmt.bprintf(answer[:], "HTTP/1.1 404 Not Found\r\nConnection: close\r\n\r\n")
        }
        net.send_tcp(client, transmute([]byte)text)
        net.close(client)
    }
}

@(test)
PortMapUpnpRouterTest :: proc(t: ^testing.T) {
    listener, listen_error := net.listen_tcp({address = net.IP4_Loopback, port = 0})
    testing.expect(t, listen_error == nil)
    defer net.close(listener)
    net.set_blocking(listener, false)
    endpoint, _ := net.bound_endpoint(listener)
    igd: FakeIgd = {listener = listener, port = endpoint.port, conflicts = 2}
    worker: ^thread.Thread = thread.create_and_start_with_poly_data(&igd, FakeIgdRun)
    defer thread.destroy(worker)

    state: ^PortMapState = new(PortMapState)
    defer free(state)
    location: [64]byte
    url: string = fmt.bprintf(location[:], "http://127.0.0.1:%d/rootDesc.xml", endpoint.port)
    testing.expect(t, PortMapTryUpnp(state, url, {192, 168, 1, 20}, 4000, 2000))
    testing.expect_value(t, state.protocol, PortMapProtocol.UPNP)
    // two conflicts, so the third external port is the one that was granted
    testing.expect_value(t, state.external, net.Endpoint{address = net.IP4_Address{203, 0, 113, 7}, port = 4002})
    testing.expect_value(t, igd.mapped_port, 4002)
    PortMapClose(state, 2000)
    testing.expect(t, igd.deleted)
    testing.expect_value(t, state.protocol, PortMapProtocol.NONE)
    igd.done = true
    thread.join(worker)
}
