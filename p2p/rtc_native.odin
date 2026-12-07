#+build !js
package p2p

// The direct channel of a desktop program: it answers the offer of a page with its own small WebRTC (webrtc/), over the same UDP socket
// as everything else, so the addresses and the hole in the router are the ones the link has already found. It never offers: a desktop
// program that should be offered to says so (RtcSignal.ASK), and a page offers.

import "base:runtime"
import "core:net"
import "webrtc"

@(private)
RtcNativeDriver :: proc(link: ^Link) -> RtcDriver {
    get :: proc(user: rawptr, handle: i32) -> ^webrtc.WebRtc {
        return cast(^webrtc.WebRtc)(cast(^Link)user).rtc.native[handle - 1]
    }
    return {
        user = link,
        answers_only = true,
        open = proc(user: rawptr, offer: []byte) -> i32 {
            link: ^Link = cast(^Link)user
            if len(offer) == 0 {
                return 0
            }
            addresses: [MAX_CANDIDATES]net.Endpoint
            count: int
            for candidate in link.candidates[:link.candidate_count] {
                if _, relay := DerpEndpointSlot(candidate); !relay {
                    addresses[count] = candidate
                    count += 1
                }
            }
            for &place, i in link.rtc.native {
                if place != nil {
                    continue
                }
                rtc: ^webrtc.WebRtc = new(webrtc.WebRtc, runtime.heap_allocator())
                output: webrtc.Output = {user = link, send = proc(user: rawptr, to: net.Endpoint, data: []byte) {
                    // the addresses come from the other side: never one of the made up ones that stand for a relay or a channel
                    _, relay := DerpEndpointSlot(to)
                    _, channel := RtcEndpointSlot(to)
                    if !relay && !channel {
                        LinkSendRaw(cast(^Link)user, to, data)
                    }
                }}
                if !webrtc.WebRtcInit(rtc, offer, addresses[:count], output, LinkNow()) {
                    free(rtc, runtime.heap_allocator())
                    return 0
                }
                place = rtc
                return i32(i + 1)
            }
            return 0
        },
        local = proc(user: rawptr, handle: i32, buffer: []byte) -> int {
            return copy(buffer, webrtc.WebRtcAnswer(get(user, handle)))
        },
        answer = proc(user: rawptr, handle: i32, description: []byte) {},
        state = proc(user: rawptr, handle: i32) -> RtcState {
            switch webrtc.WebRtcState(get(user, handle)) {
            case .CONNECTING: return .CONNECTING
            case .OPEN: return .OPEN
            case .CLOSED:
            }
            return .CLOSED
        },
        update = proc(user: rawptr, handle: i32) {
            webrtc.WebRtcUpdate(get(user, handle), LinkNow())
        },
        send = proc(user: rawptr, handle: i32, data: []byte) {
            webrtc.WebRtcSend(get(user, handle), data)
        },
        receive = proc(user: rawptr, handle: i32, buffer: []byte) -> int {
            return webrtc.WebRtcReceive(get(user, handle), buffer)
        },
        close = proc(user: rawptr, handle: i32) {
            link: ^Link = cast(^Link)user
            rtc: ^webrtc.WebRtc = get(user, handle)
            webrtc.WebRtcClose(rtc)
            free(rtc, runtime.heap_allocator())
            link.rtc.native[handle - 1] = nil
        },
    }
}

// A datagram of the socket that belongs to one of the WebRTC connections (they are told apart by their first byte and, for the checks,
// by the user name in them). A packet of the Link never is: it starts with PACKET_MAGIC.
@(private)
LinkRtcRaw :: proc(link: ^Link, from: net.Endpoint, data: []byte) -> bool {
    if len(data) == 0 || data[0] >= 64 {
        return false
    }
    for place in link.rtc.native {
        if place != nil && webrtc.WebRtcDatagram(cast(^webrtc.WebRtc)place, from, data, LinkNow()) {
            return true
        }
    }
    return false
}
