#+build !windows
package fake_lan

import "core:net"
import "core:sys/posix"

@(private="file")
IpMreq :: struct {
    multiaddr: [4]u8,
    interface_address: [4]u8,
}

// core:net has no multicast: the membership is asked of the system directly (IP_ADD_MEMBERSHIP, on the default interface; 35 on Linux, 12 on the BSDs and macOS)
multicastJoin :: proc(socket: net.UDP_Socket, group: [4]u8) -> bool {
    request: IpMreq = {multiaddr = group}
    option: posix.Sock_Option = posix.Sock_Option(35) when ODIN_OS == .Linux else posix.Sock_Option(12)
    return posix.setsockopt(posix.FD(socket), posix.IPPROTO_IP, option, &request, size_of(request)) == .OK
}
