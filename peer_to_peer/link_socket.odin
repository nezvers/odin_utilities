#+build !js
package p2p

// The parts of a Link that need real sockets; link_web.odin stands in for them in a browser.

import "base:runtime"
import "core:crypto"
import "core:net"
import "core:testing"
import "core:time"

// The address the UDP sockets bind: every interface, or only the loopback one (`loopback_only`).
@(private)
LinkBindAddress :: proc(config: LinkConfig) -> net.IP4_Address {
    return net.IP4_Loopback if config.loopback_only else net.IP4_Any
}

// A demo that plays its script in a window (demo_kit) is a test program too: a new path every run, so Windows would ask about the firewall every time. Its links stay on the loopback
// address whatever the demo asks for.
@(private)
DEMO_TEST :: #config(DEMO_TEST, false)

// Opens the socket (non blocking). Returns false when the port cannot be bound.
LinkInit :: proc(link: ^Link, config: LinkConfig = {}) -> bool {
    LinkClear(link)
    config: LinkConfig = config
    when DEMO_TEST { config.loopback_only = true }
    link.config = config
    socket, make_error := net.make_unbound_udp_socket(.IP4)
    if make_error == nil {
        LinkSocketBuffers(socket)
    }
    if make_error != nil {
        return false
    }
    if net.bind(socket, {address = LinkBindAddress(config), port = int(config.port)}) != nil {
        net.close(socket)
        return false
    }
    if net.set_blocking(socket, false) != nil {
        net.close(socket)
        return false
    }
    bound, bound_error := net.bound_endpoint(socket)
    if bound_error != nil {
        net.close(socket)
        return false
    }
    link.socket = socket
    link.open = true
    link.local_port = bound.port
    LinkOpenV6(link)
    for link.id == 0 {
        crypto.rand_bytes((cast([^]byte)&link.id)[:size_of(link.id)])
    }
    // a program that hides its addresses has no direct channel
    if !config.no_webrtc && !config.relay_only && !config.derp_only {
        LinkRtcDriver(link, RtcNativeDriver(link))
    }
    return true
}

// The IPv6 socket is optional: on the same port as the IPv4 one when it can (one port to forward, one number in the logs),
// else on a port of its own (a dual stack system lets the IPv6 socket take the IPv4 port too).
@(private)
LinkOpenV6 :: proc(link: ^Link) {
    if link.config.no_ipv6 || link.config.loopback_only {
        return
    }
    socket, make_error := net.make_unbound_udp_socket(.IP6)
    if make_error == nil {
        LinkSocketBuffers(socket)
    }
    if make_error != nil {
        return
    }
    if net.bind(socket, {address = net.IP6_Any, port = link.local_port}) != nil && net.bind(socket, {address = net.IP6_Any, port = 0}) != nil {
        net.close(socket)
        return
    }
    bound, bound_error := net.bound_endpoint(socket)
    if bound_error != nil || net.set_blocking(socket, false) != nil {
        net.close(socket)
        return
    }
    link.socket6 = socket
    link.has_v6 = true
    link.local_port6 = bound.port
}

// Resolves the STUN host names (a blocking DNS lookup, so do it at start, not per frame). Returns how many resolved.
LinkResolveStun :: proc(servers: []net.Endpoint) -> int {
    count: int
    for host in STUN_SERVERS {
        if count >= len(servers) {
            break
        }
        endpoint, error := net.resolve_ip4(host)
        if error == nil {
            servers[count] = endpoint
            count += 1
        }
    }
    return count
}

// Asks the router to forward this link's UDP port (PCP, NAT-PMP or UPnP, see portmap.odin). Call it after the gathering and
// BEFORE the code is made. It BLOCKS for up to a few seconds. On success the public address of the mapping is the first
// candidate and the code says the NAT is open, so the peer does not have to punch (nor guess ports); the filtering test runs
// again, from a STUN server that answers from another address: if that answer arrives, strangers really can reach the
// mapping (`nat_filtering == .OPEN` after NAT_MEASURED), which is the proof from the outside. `state` is yours (about 16 KB)
// and must stay alive until LinkClose, which removes the mapping.
LinkPortMap :: proc(link: ^Link, state: ^PortMapState, now_ms: i64, timeout_ms: i64 = 1500) -> bool {
    assert(link.open && link.gather == .DONE && link.transport.send == nil)
    if !PortMapOpen(state, link.local_port, timeout_ms) {
        return false
    }
    link.portmap = state
    LinkAddCandidateFirst(link, state.external)
    link.nat_mapping = .INDEPENDENT
    link.nat_filtering = .OPEN
    link.nat_port_delta = 0
    link.nat_last_port = 0
    LinkFilterBegin(link, now_ms)
    return true
}

// Asked, not required: a system with a lower limit gives what it has
@(private)
LinkSocketBuffers :: proc(socket: net.UDP_Socket) {
    _ = net.set_option(socket, .Receive_Buffer_Size, SOCKET_BUFFER)
    _ = net.set_option(socket, .Send_Buffer_Size, SOCKET_BUFFER)
}

// Only a page has an address to carry a code (derp_web.odin).
PageShare :: proc(code: string) {}

PageCode :: proc(buffer: []byte) -> string {
    return ""
}

@(private)
LinkPlatformClose :: proc(link: ^Link) {
    if link.transport.send == nil {
        net.close(link.socket)
        if link.has_v6 {
            net.close(link.socket6)
        }
    }
    if link.portmap != nil && link.portmap.protocol != .NONE {
        PortMapClose(link.portmap)
    }
}

@(private)
LinkSocketSend :: proc(link: ^Link, to: net.Endpoint, data: []byte) {
    if _, is_v6 := to.address.(net.IP6_Address); is_v6 {
        if link.has_v6 {
            net.send_udp(link.socket6, data, to)
        }
        return
    }
    net.send_udp(link.socket, data, to)
}

// As LinkReadRaw.
@(private)
LinkSocketRead :: proc(link: ^Link) -> (length: int, from: net.Endpoint) {
    error: net.UDP_Recv_Error
    length, from, error = net.recv_udp(link.socket, link.datagram[:])
    if error == .Would_Block {
        if !link.has_v6 {
            return 0, from
        }
        length, from, error = net.recv_udp(link.socket6, link.datagram[:])
        if error == .Would_Block {
            return 0, from
        }
    }
    if error != nil {
        return -1, from
    }
    return length, from
}

// The addresses of the network cards.
@(private)
LinkGatherInterfaces :: proc(link: ^Link) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()      // only what is allocated here is released: the caller keeps its own temporary memory
    interfaces, error := net.enumerate_interfaces(context.temp_allocator)
    if error == nil {
        for interface in interfaces {
            if .Up not_in interface.link.state {
                continue
            }
            for lease in interface.unicast {
                if address6, is_v6 := lease.address.(net.IP6_Address); is_v6 {
                    if link.has_v6 && IsPublicAddress(address6) {
                        LinkAddCandidate(link, {address = address6, port = link.local_port6})
                    }
                    continue
                }
                address, is_ip4 := lease.address.(net.IP4_Address)
                // 169.254 is the "no network configured" address, nobody can reach it
                if !is_ip4 || address[0] == 127 || address[0] == 169 && address[1] == 254 {
                    continue
                }
                LinkAddCandidate(link, {address = address, port = link.local_port})
            }
        }
    }
}

// The extra sockets of birthday punching (birthday.odin): small buffers, bound to any port, never blocking.
@(private)
LinkSocketExtraOpen :: proc(link: ^Link, index: int) -> bool {
    socket, make_error := net.make_unbound_udp_socket(.IP4)
    if make_error != nil {
        return false
    }
    if net.bind(socket, {address = LinkBindAddress(link.config), port = 0}) != nil || net.set_blocking(socket, false) != nil {
        net.close(socket)
        return false
    }
    link.extra_sockets[index] = socket
    return true
}

@(private)
LinkSocketExtraClose :: proc(link: ^Link, index: int) {
    net.close(link.extra_sockets[index])
}

@(private)
LinkSocketExtraSend :: proc(link: ^Link, index: int, to: net.Endpoint, data: []byte) {
    net.send_udp(link.extra_sockets[index], data, to)
}

@(private)
LinkSocketExtraRead :: proc(link: ^Link, index: int) -> (length: int, from: net.Endpoint) {
    error: net.UDP_Recv_Error
    length, from, error = net.recv_udp(link.extra_sockets[index], link.datagram[:])
    if error != nil {
        return 0, from
    }
    return length, from
}

@(test)
test_device_a_link_bound_to_loopback_only :: proc(t: ^testing.T) {
    link: ^Link = new(Link)
    defer free(link)
    testing.expect(t, LinkInit(link, {loopback_only = true}))
    defer LinkClose(link)
    bound, error := net.bound_endpoint(link.socket)
    testing.expect_value(t, error, nil)
    testing.expect_value(t, bound.address, net.Address(net.IP4_Loopback))
    testing.expect(t, !link.has_v6)
    LinkGatherLocal(link)
    testing.expect_value(t, link.candidate_count, 1)
    testing.expect_value(t, link.candidates[0].address, net.Address(net.IP4_Loopback))
}

@(test)
test_device_link_socket_options :: proc(t: ^testing.T) {
    a: ^Link = new(Link)
    b: ^Link = new(Link)
    defer free(a)
    defer free(b)
    testing.expect(t, LinkInit(a, {loopback_only = true}))
    testing.expect(t, LinkInit(b, {loopback_only = true}))
    defer LinkClose(a)
    defer LinkClose(b)
    testing.expect(t, LinkSocketExtraOpen(a, 3))
    defer LinkSocketExtraClose(a, 3)
    hello: [5]byte = {'h', 'e', 'l', 'l', 'o'}
    LinkSocketExtraSend(a, 3, {address = net.IP4_Loopback, port = b.local_port}, hello[:])
    length: int
    from: net.Endpoint
    for _ in 0 ..< 200 {
        length, from = LinkSocketRead(b)
        if length > 0 {
            break
        }
        time.sleep(time.Millisecond)
    }
    testing.expect_value(t, length, 5)
    testing.expect(t, from.port != a.local_port)          // another socket: its own port
    LinkSocketSend(b, from, hello[:])
    got: int
    for attempt := 0; attempt < 200 && got == 0; attempt += 1 {
        got, _ = LinkSocketExtraRead(a, 3)
        time.sleep(time.Millisecond)
    }
    testing.expect_value(t, got, 5)
}
