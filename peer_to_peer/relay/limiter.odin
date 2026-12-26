#+build !js
package relay

// Counts events per IPv4 address in a window and refuses an address for a while when it has too many (failed logins, wrong secrets, rooms made). A fixed table: when it is full of
// addresses that are not banned, the one with the oldest window is taken over; when all are banned nothing is added. One thread owns it (the server that holds it).

import "core:net"
import "core:testing"

BANS :: 256

Ban :: struct {
    address:      u32,                        // 0: free
    count:        int,
    window_start: i64,
    until:        i64,
}

Limiter :: struct {
    bans:      [BANS]Ban,
    max:       int,                           // events within window_ms that ban an address
    window_ms: i64,
    ban_ms:    i64,
}

LimiterInit :: proc(limiter: ^Limiter, max: int, window_ms: i64, ban_ms: i64) {
    limiter^ = {max = max, window_ms = window_ms, ban_ms = ban_ms}
}

// 0 when the address is not an IPv4 one (it is never limited)
AddressOf :: proc(address: net.Address) -> u32 {
    ip4, ok := address.(net.IP4_Address)
    if !ok { return 0 }
    return u32(ip4[0]) << 24 | u32(ip4[1]) << 16 | u32(ip4[2]) << 8 | u32(ip4[3])
}

LimiterBanned :: proc(limiter: ^Limiter, address: u32, now_ms: i64) -> bool {
    if address == 0 { return false }
    for &ban in limiter.bans {
        if ban.address == address { return now_ms < ban.until }
    }
    return false
}

// One event of `address`; true when it just got banned
LimiterNote :: proc(limiter: ^Limiter, address: u32, now_ms: i64) -> bool {
    if address == 0 { return false }
    entry: ^Ban
    for &ban in limiter.bans {
        if ban.address == address { entry = &ban; break }
    }
    if entry == nil {
        for &ban in limiter.bans {
            if ban.address == 0 { entry = &ban; break }
            if now_ms >= ban.until && (entry == nil || ban.window_start < entry.window_start) { entry = &ban }
        }
        if entry == nil { return false }
        entry^ = {address = address, window_start = now_ms}
    }
    if now_ms - entry.window_start >= limiter.window_ms { entry.count, entry.window_start = 0, now_ms }
    entry.count += 1
    if entry.count >= limiter.max {
        entry.until, entry.count = now_ms + limiter.ban_ms, 0
        return true
    }
    return false
}

@(test)
test_an_address_is_banned_after_max_events_in_the_window :: proc(t: ^testing.T) {
    limiter: Limiter
    LimiterInit(&limiter, 3, 1000, 5000)
    testing.expect(t, !LimiterNote(&limiter, 7, 0))
    testing.expect(t, !LimiterNote(&limiter, 7, 10))
    testing.expect(t, LimiterNote(&limiter, 7, 20))
    testing.expect(t, LimiterBanned(&limiter, 7, 4000))
    testing.expect(t, !LimiterBanned(&limiter, 8, 4000))
    testing.expect(t, !LimiterBanned(&limiter, 7, 5020))
    // events spread over more than the window never add up
    for i in 0 ..< 10 { testing.expect(t, !LimiterNote(&limiter, 9, i64(i) * 1000)) }
    testing.expect(t, !LimiterBanned(&limiter, 9, 10_000))
}
