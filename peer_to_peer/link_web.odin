#+build js
package p2p

// A browser has no UDP sockets: a Link there meets its peers through a relay (LinkDerpBegin, derp_web.odin), and two pages then move to
// a direct WebRTC channel (rtc.odin). The protocol, the encryption and the reliable channel are the same code as everywhere else, so a
// browser and a desktop program play together (over the relay: a desktop program has no WebRTC here).

import "core:crypto"
import "core:net"

PortMapState :: struct {
    external: net.Endpoint,
}

LinkInit :: proc(link: ^Link, config: LinkConfig = {}) -> bool {
    LinkClear(link)
    link.config = config
    link.open = true
    if !config.no_webrtc {
        LinkRtcDriver(link, RtcWebDriver())
    }
    for link.id == 0 {
        crypto.rand_bytes((cast([^]byte)&link.id)[:size_of(link.id)])
    }
    return true
}

LinkResolveStun :: proc(servers: []net.Endpoint) -> int {
    return 0
}

@(private)
LinkRtcRaw :: proc(link: ^Link, from: net.Endpoint, data: []byte) -> bool {
    return false
}

@(private)
LinkPlatformClose :: proc(link: ^Link) {}

@(private)
LinkSocketSend :: proc(link: ^Link, to: net.Endpoint, data: []byte) {}

@(private)
LinkSocketRead :: proc(link: ^Link) -> (length: int, from: net.Endpoint) {
    return 0, {}
}

@(private)
LinkGatherInterfaces :: proc(link: ^Link) {}

// A browser has no sockets: birthday punching (birthday.odin) opens none.
@(private)
LinkSocketExtraOpen :: proc(link: ^Link, index: int) -> bool {
    return false
}

@(private)
LinkSocketExtraClose :: proc(link: ^Link, index: int) {}

@(private)
LinkSocketExtraSend :: proc(link: ^Link, index: int, to: net.Endpoint, data: []byte) {}

@(private)
LinkSocketExtraRead :: proc(link: ^Link, index: int) -> (length: int, from: net.Endpoint) {
    return 0, {}
}
