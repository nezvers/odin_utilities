#+build js
package p2p

// A browser has no UDP sockets: a Link there reaches its peers only through a relay (LinkDerpBegin, derp_web.odin). The protocol,
// the encryption and the reliable channel are the same code as everywhere else, so a browser and a desktop program play together.

import "core:crypto"
import "core:net"

PortMapState :: struct {
    external: net.Endpoint,
}

LinkInit :: proc(link: ^Link, config: LinkConfig = {}) -> bool {
    LinkClear(link)
    link.config = config
    link.open = true
    for link.id == 0 {
        crypto.rand_bytes((cast([^]byte)&link.id)[:size_of(link.id)])
    }
    return true
}

LinkResolveStun :: proc(servers: []net.Endpoint) -> int {
    return 0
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
