package fake_lan

import "core:net"
import "core:time"

// Non blocking sockets of the kind a LAN game uses. Everything is non blocking: the engine is pumped from a frame loop.

// Where the sockets bind: every interface, so that a game on this computer and the network both reach them. A test build (`odin test`, or a demo
// that plays its script in a window) binds the loopback address only (its traffic is all loopback): a socket on all interfaces makes Windows ask the person about the firewall, once per exe path, and a test
// program has a new path every run.
BIND_ADDRESS :: net.IP4_Loopback when ODIN_TEST || #config(DEMO_TEST, false) else net.IP4_Any

// A UDP socket bound to `port` on every interface, sharing the port with the game that uses it too (a broadcast reaches every socket bound to it), able to send broadcasts. `group` (not
// all zero) joins that multicast group. Port 0 = any port.
UdpOpen :: proc(port: u16, group: [4]u8 = {}) -> (socket: net.UDP_Socket, ok: bool) {
    made, make_error := net.make_unbound_udp_socket(.IP4)
    if make_error != nil { return {}, false }
    _ = net.set_option(made, .Reuse_Address, true)
    _ = net.set_option(made, .Broadcast, true)
    socketShare(made)
    if net.bind(made, {BIND_ADDRESS, int(port)}) != nil {
        net.close(made)
        return {}, false
    }
    if group != {} && !multicastJoin(made, group) {
        net.close(made)
        return {}, false
    }
    if net.set_blocking(made, false) != nil {
        net.close(made)
        return {}, false
    }
    return made, true
}

// Whether this computer receives its own broadcasts. A firewall that drops incoming traffic (ufw, on by default on some Linux systems) drops them too, so a game next to us would not hear what we
// send. Waits up to 50 ms, only on a computer that does not receive it; a computer without a network says no as well.
BroadcastHeard :: proc(target: net.IP4_Address = {255, 255, 255, 255}) -> bool {
    probe, ok := UdpOpen(0)
    if !ok { return true }
    defer net.close(probe)
    if net.set_blocking(probe, true) != nil || net.set_option(probe, .Receive_Timeout, 50 * time.Millisecond) != nil { return true }
    word: string = "fake_lan probe"
    if _, error := net.send_udp(probe, transmute([]byte)word, {target, int(UdpPort(probe))}); error != nil { return false }
    buffer: [32]byte
    n, _, error := net.recv_udp(probe, buffer[:])
    return error == nil && string(buffer[:n]) == word
}

UdpPort :: proc(socket: net.UDP_Socket) -> u16 {
    endpoint, error := net.bound_endpoint(socket)
    return u16(endpoint.port) if error == nil else 0
}

// A TCP socket that listens on every interface
TcpListen :: proc(port: u16) -> (socket: net.TCP_Socket, ok: bool) {
    listener, error := net.listen_tcp({BIND_ADDRESS, int(port)})
    if error != nil { return {}, false }
    if net.set_blocking(listener, false) != nil {
        net.close(listener)
        return {}, false
    }
    return listener, true
}

// A connection to a server of this computer (the game of the room owner); the connect itself blocks, on the loopback it is immediate or refused
TcpDialLocal :: proc(port: u16) -> (socket: net.TCP_Socket, ok: bool) {
    connection, error := net.dial_tcp_from_endpoint({net.IP4_Loopback, int(port)})
    if error != nil { return {}, false }
    _ = net.set_option(connection, .TCP_Nodelay, true)
    if net.set_blocking(connection, false) != nil {
        net.close(connection)
        return {}, false
    }
    return connection, true
}
