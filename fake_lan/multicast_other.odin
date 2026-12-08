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

// Where an announcement goes on this computer when its own broadcasts do not arrive. Linux's loopback has a broadcast address that reaches every listener of the
// port; macOS has none (measured on a GitHub runner: sent, never heard), only the plain address, which reaches one of them.
LOCAL_BROADCAST :: net.IP4_Address{127, 255, 255, 255} when ODIN_OS == .Linux else net.IP4_Loopback

// macOS lets two sockets have one port only when both ask for it with SO_REUSEPORT (core:net does not set it there); Linux needs no more than Reuse_Address
socketShare :: proc(socket: net.UDP_Socket) {
    when ODIN_OS == .Darwin {
        SO_REUSEPORT :: 0x0200
        yes: i32 = 1
        _ = posix.setsockopt(posix.FD(socket), posix.SOL_SOCKET, posix.Sock_Option(SO_REUSEPORT), &yes, size_of(yes))
    }
}

// A program starts with a small limit of open files (256 on a macOS desktop): raised as far as the system lets it. What it says afterwards is not what can really be
// opened (measured on macOS), so nothing is computed from it.
socketRaiseLimit :: proc(wanted: int) {
    limit: posix.rlimit
    if posix.getrlimit(.NOFILE, &limit) != .OK { return }
    for target in ([?]int{wanted, 10240, 4096}) {
        if int(limit.rlim_cur) >= target { return }
        raised: posix.rlimit = {rlim_cur = min(posix.rlim_t(target), limit.rlim_max), rlim_max = limit.rlim_max}
        if posix.setrlimit(.NOFILE, &raised) == .OK { return }
    }
}

// What to try when a computer does not receive its own broadcasts, in a log line
broadcastAdvice :: proc(lan: ^FakeLan, port: u16) {
    when ODIN_OS == .Darwin {
        LanLog(lan, "if guests see no game: allow Local Network access")
    } else {
        LanLog(lan, "if guests see no game: ufw allow %d/udp", port)
    }
}
