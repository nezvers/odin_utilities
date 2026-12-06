package fake_lan

import "core:net"

// Non blocking sockets of the kind a LAN game uses. Everything is non blocking: the engine is pumped from a frame loop.

// A UDP socket bound to `port` on every interface, sharing the port with the game that uses it too (a broadcast reaches every socket bound to it), able to send broadcasts. `group` (not
// all zero) joins that multicast group. Port 0 = any port.
UdpOpen :: proc(port: u16, group: [4]u8 = {}) -> (socket: net.UDP_Socket, ok: bool) {
    made, make_error := net.make_unbound_udp_socket(.IP4)
    if make_error != nil { return {}, false }
    _ = net.set_option(made, .Reuse_Address, true)
    _ = net.set_option(made, .Broadcast, true)
    if net.bind(made, {net.IP4_Any, int(port)}) != nil {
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

UdpPort :: proc(socket: net.UDP_Socket) -> u16 {
    endpoint, error := net.bound_endpoint(socket)
    return u16(endpoint.port) if error == nil else 0
}

// A TCP socket that listens on every interface
TcpListen :: proc(port: u16) -> (socket: net.TCP_Socket, ok: bool) {
    listener, error := net.listen_tcp({net.IP4_Any, int(port)})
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
