#+build js
package p2p

// The direct channel of a page: a WebRTC data channel, unordered and never resent (the Link does that itself). The JavaScript side is
// p2p.js. The STUN servers of stun.odin tell each browser its public address.

foreign import p2p_web "p2p_web"

@(default_calling_convention = "contextless")
foreign p2p_web {
    p2p_rtc_open :: proc(offer: []u8, servers: string) -> i32 ---
    p2p_rtc_local :: proc(handle: i32, buffer: []u8) -> i32 ---
    p2p_rtc_answer :: proc(handle: i32, description: []u8) ---
    p2p_rtc_state :: proc(handle: i32) -> i32 ---
    p2p_rtc_send :: proc(handle: i32, data: []u8) ---
    p2p_rtc_receive :: proc(handle: i32, buffer: []u8) -> i32 ---
    p2p_rtc_close :: proc(handle: i32) ---
}

@(private)
RtcWebDriver :: proc() -> RtcDriver {
    return {
        open = proc(user: rawptr, offer: []byte) -> i32 {
            servers: [256]byte
            length: int
            for server in STUN_SERVERS {
                if length + len(server) + 1 > len(servers) {
                    break
                }
                length += copy(servers[length:], server)
                servers[length] = ' '
                length += 1
            }
            return p2p_rtc_open(offer, string(servers[:length]))
        },
        local = proc(user: rawptr, handle: i32, buffer: []byte) -> int {
            return int(p2p_rtc_local(handle, buffer))
        },
        answer = proc(user: rawptr, handle: i32, description: []byte) {
            p2p_rtc_answer(handle, description)
        },
        state = proc(user: rawptr, handle: i32) -> RtcState {
            switch p2p_rtc_state(handle) {
            case 0: return .CONNECTING
            case 1: return .OPEN
            }
            return .CLOSED
        },
        send = proc(user: rawptr, handle: i32, data: []byte) {
            p2p_rtc_send(handle, data)
        },
        receive = proc(user: rawptr, handle: i32, buffer: []byte) -> int {
            return int(p2p_rtc_receive(handle, buffer))
        },
        close = proc(user: rawptr, handle: i32) {
            p2p_rtc_close(handle)
        },
    }
}
