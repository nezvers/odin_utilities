package fake_lan

import "core:net"
import win "core:sys/windows"

// core:net has no multicast: the membership is asked of the system directly (IP_ADD_MEMBERSHIP, on the default interface)
multicastJoin :: proc(socket: net.UDP_Socket, group: [4]u8) -> bool {
    request: win.ip_mreq
    request.imr_multiaddr = transmute(win.in_addr)group
    return win.setsockopt(win.SOCKET(socket), win.IPPROTO_IP, win.IP_ADD_MEMBERSHIP, &request, size_of(request)) == 0
}

// The same as in multicast_other.odin, where they say why; Windows needs none of it
LOCAL_BROADCAST :: net.IP4_Address{127, 255, 255, 255}

socketShare :: proc(socket: net.UDP_Socket) {}

socketRaiseLimit :: proc(wanted: int) {}

broadcastAdvice :: proc(lan: ^FakeLan, port: u16) {
    LanLog(lan, "if guests see no game: let UDP %d in through the firewall", port)
}
