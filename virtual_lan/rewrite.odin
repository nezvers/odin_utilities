package fake_lan

import "base:runtime"
import "core:fmt"
import "core:net"
import "core:testing"

// Some games put their server's own address inside what they send ("connect to 192.168.1.5"), which a guest cannot reach: there the host is a loopback address. The host replaces its
// addresses in what its game sends, before it leaves. Nothing may move (packets have lengths and offsets), so every replacement is as long as what it replaces.
// Limits: IPv4 only; as four bytes (either order) or as ASCII text, not UTF-16, compressed or encrypted; a text shorter than 9 characters (`10.0.0.1`) has no loopback address
// that short and stays; an address cut in two by TCP is missed; four bytes of other data that happen to equal an address are replaced too, so it is off unless the profile asks.

REWRITE_MAX :: 8                    // addresses of the host's computer

Rewrite :: struct {
    addresses: [REWRITE_MAX][4]u8,
    count: int,
}

// The addresses of this computer's network cards that are up
RewriteGather :: proc(rewrite: ^Rewrite) {
    rewrite.count = 0
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    interfaces, error := net.enumerate_interfaces(context.temp_allocator)
    if error != nil { return }
    for interface in interfaces {
        if .Up not_in interface.link.state { continue }
        for lease in interface.unicast {
            address, is_ip4 := lease.address.(net.IP4_Address)
            if !is_ip4 || address[0] == 127 || address == {} { continue }
            RewriteAdd(rewrite, ([4]u8)(address))
        }
    }
}

RewriteAdd :: proc(rewrite: ^Rewrite, address: [4]u8) {
    for i in 0 ..< rewrite.count { if rewrite.addresses[i] == address { return } }
    if rewrite.count >= REWRITE_MAX { return }
    rewrite.addresses[rewrite.count] = address
    rewrite.count += 1
}

// The loopback address written in exactly `length` characters (9 to 15). Every 127.x.y.z reaches this computer on Windows and Linux; macOS only has 127.0.0.1.
@(private)
loopbackText :: proc(length: int, out: []u8) -> (text: string, ok: bool) {
    if length < 9 || length > 15 { return "", false }
    digits: int = length - 6                    // "127." and two dots
    a: int = min(3, digits - 2)
    b: int = min(3, digits - a - 1)
    c: int = digits - a - b
    first: [4]string = {"", "0", "10", "100"}
    last: [4]string = {"", "1", "10", "100"}
    return fmt.bprintf(out, "127.%s.%s.%s", first[a], first[b], last[c]), true
}

// Replaces the addresses in `data` in place; returns how many places changed
RewriteApply :: proc(rewrite: ^Rewrite, data: []byte) -> (changed: int) {
    digit :: proc(data: []byte, at: int) -> bool { return at >= 0 && at < len(data) && data[at] >= '0' && data[at] <= '9' }
    for i in 0 ..< rewrite.count {
        address: [4]u8 = rewrite.addresses[i]
        text_buffer, alias_buffer: [16]u8
        text: string = Ip4Format(address, text_buffer[:])
        alias, has_alias := loopbackText(len(text), alias_buffer[:])
        reversed: [4]u8 = {address[3], address[2], address[1], address[0]}
        for at := 0; at < len(data); at += 1 {
            if at + 4 <= len(data) {
                four: [4]u8 = {data[at], data[at + 1], data[at + 2], data[at + 3]}
                if four == address || four == reversed {
                    loopback: [4]u8 = {127, 0, 0, 1} if four == address else {1, 0, 0, 127}
                    copy(data[at:], loopback[:])
                    changed += 1
                    at += 3
                    continue
                }
            }
            if !has_alias || at + len(text) > len(data) || string(data[at:at + len(text)]) != text { continue }
            // a whole address, not the middle of a longer number
            end: int = at + len(text)
            if digit(data, at - 1) || digit(data, end) || end < len(data) && data[end] == '.' && digit(data, end + 1) { continue }
            if at > 0 && data[at - 1] == '.' && digit(data, at - 2) { continue }
            copy(data[at:], alias)
            changed += 1
            at += len(text) - 1
        }
    }
    return
}

@(test)
test_the_hosts_address_is_replaced_without_moving_anything :: proc(t: ^testing.T) {
    buffer: [16]u8
    for length in 9 ..= 15 {
        text, ok := loopbackText(length, buffer[:])
        testing.expect(t, ok && len(text) == length, text)
        address, parsed := Ip4Parse(text)
        testing.expect(t, parsed && address[0] == 127, text)
    }
    _, short := loopbackText(8, buffer[:])
    testing.expect(t, !short)

    rewrite: Rewrite
    RewriteAdd(&rewrite, {192, 168, 1, 5})
    RewriteAdd(&rewrite, {192, 168, 1, 5})
    testing.expect_value(t, rewrite.count, 1)
    text: [64]u8
    n: int = copy(text[:], "join 192.168.1.5:7777 now")
    testing.expect_value(t, RewriteApply(&rewrite, text[:n]), 1)
    testing.expect_value(t, string(text[:n]), "join 127.100.0.1:7777 now")
    n = copy(text[:], "at 192.168.1.5.")                  // a sentence may end with it
    testing.expect_value(t, RewriteApply(&rewrite, text[:n]), 1)
    // another address that only contains these characters
    for other in ([]string{"192.168.1.50", "2192.168.1.5", "192.168.1.5.1", "1.192.168.1.5"}) {
        n = copy(text[:], other)
        testing.expectf(t, RewriteApply(&rewrite, text[:n]) == 0, "%s changed to %s", other, string(text[:n]))
    }
    packet: [11]u8 = {9, 192, 168, 1, 5, 9, 5, 1, 168, 192, 9}
    testing.expect_value(t, RewriteApply(&rewrite, packet[:]), 2)
    testing.expect_value(t, packet, [11]u8{9, 127, 0, 0, 1, 9, 1, 0, 0, 127, 9})
    cut: [3]u8 = {192, 168, 1}
    testing.expect_value(t, RewriteApply(&rewrite, cut[:]), 0)
    // too short to have a loopback text of its length: the bytes are still replaced
    short_one: Rewrite
    RewriteAdd(&short_one, {10, 0, 0, 1})
    n = copy(text[:], "10.0.0.1")
    testing.expect_value(t, RewriteApply(&short_one, text[:n]), 0)

    gathered: Rewrite
    RewriteGather(&gathered)
    for i in 0 ..< gathered.count { testing.expect(t, gathered.addresses[i][0] != 127) }
}
