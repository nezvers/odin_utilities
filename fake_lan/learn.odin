package fake_lan

import "core:net"
import "core:testing"

// Learn what a game announces: listens on a range of UDP ports for broadcasts (the game is started on this computer as the host, its LAN announcement goes to the broadcast address on a port
// nobody wrote down) and lists the ports where something arrived. One socket per port, all non blocking and polled by `LearnUpdate`, so it runs for a few seconds and is closed again.
// Not for a multicast announcement (the group has to be known to join it) and not for what other programs say on the network all the time (see `LEARN_IGNORED`).

LEARN_PORTS_MAX :: 16000
LEARN_SPARE :: 512                  // sockets given back when the system has no more: for the link, the engine and the rest of the program
LEARN_HEARD_MAX :: 8
LEARN_SAMPLE :: 128

// What every network says anyway: NetBIOS, DHCP, mDNS, SSDP, WS-Discovery, LLMNR
LEARN_IGNORED :: [?]u16{67, 68, 137, 138, 1900, 3702, 5353, 5355}

Heard :: struct {
    port: u16,
    group: [4]u8,                   // the multicast group it came to (all zero: a broadcast)
    count: int,                     // datagrams seen on that port
    length: int,                    // bytes of the first one
    from: [4]u8,                    // its sender
    sample: [LEARN_SAMPLE]u8,       // the first bytes of it
    sample_length: int,
}

Learn :: struct {
    sockets: [LEARN_PORTS_MAX]net.UDP_Socket,
    ports: [LEARN_PORTS_MAX]u16,
    groups: [LEARN_PORTS_MAX][4]u8,         // the group a socket joined (all zero: none)
    count: int,                     // sockets open
    heard: [LEARN_HEARD_MAX]Heard,
    heard_count: int,
    active: bool,
    full: bool,                     // the system gave no more sockets: not every port asked for is listened on
}

// Opens a socket on every port from `first` to `last` (ports that are taken exclusively by another program are left out). Returns how many were opened.
LearnBegin :: proc(learn: ^Learn, first, last: int) -> int {
    LearnEnd(learn)
    return LearnAddRange(learn, first, last)
}

// More ports to listen on (a second range)
LearnAddRange :: proc(learn: ^Learn, first, last: int) -> int {
    learn.active = true
    socketRaiseLimit(LEARN_PORTS_MAX + LEARN_SPARE)
    for port in max(first, 1) ..= min(last, 65535) {
        if learn.full || learn.count >= LEARN_PORTS_MAX { break }
        if learnIgnored(u16(port)) { continue }
        socket, ok := UdpOpen(u16(port))
        if !ok {
            learnCheckRoom(learn)           // taken by another program, or no sockets left at all
            continue
        }
        learn.sockets[learn.count], learn.ports[learn.count] = socket, u16(port)
        learn.count += 1
    }
    return learn.count
}

// A multicast group to listen on too (a game that announces to a group, Minecraft Java: 224.0.2.60 port 4445)
LearnAddGroup :: proc(learn: ^Learn, group: [4]u8, port: u16) -> bool {
    if learn.full || learn.count >= LEARN_PORTS_MAX { return false }
    socket, ok := UdpOpen(port, group)
    if !ok { return false }
    learn.active = true
    learn.sockets[learn.count], learn.ports[learn.count], learn.groups[learn.count] = socket, port, group
    learn.count += 1
    return true
}

// When not even a socket on any port opens, the system has no more (macOS allows a program about 10000): some are given back, or nothing else could open one
@(private="file")
learnCheckRoom :: proc(learn: ^Learn) {
    probe, ok := UdpOpen(0)
    if ok {
        net.close(probe)
        return
    }
    for _ in 0 ..< min(LEARN_SPARE, learn.count) {
        learn.count -= 1
        net.close(learn.sockets[learn.count])
        learn.groups[learn.count] = {}
    }
    learn.full = true
}

learnIgnored :: proc(port: u16) -> bool {
    ignored: [len(LEARN_IGNORED)]u16 = LEARN_IGNORED
    for known in ignored { if known == port { return true } }
    return false
}

// Reads what arrived (call every frame or every few frames)
LearnUpdate :: proc(learn: ^Learn) {
    if !learn.active { return }
    buffer: [1500]byte
    for i in 0 ..< learn.count {
        for _ in 0 ..< 4 {
            length, from, error := net.recv_udp(learn.sockets[i], buffer[:])
            if error != nil || length <= 0 { break }
            learnNote(learn, learn.ports[i], learn.groups[i], buffer[:length], from)
        }
    }
}

@(private="file")
learnNote :: proc(learn: ^Learn, port: u16, group: [4]u8, data: []byte, from: net.Endpoint) {
    for &entry in learn.heard[:learn.heard_count] {
        if entry.port == port && entry.group == group { entry.count += 1; return }
    }
    if learn.heard_count >= LEARN_HEARD_MAX { return }
    entry: ^Heard = &learn.heard[learn.heard_count]
    entry^ = {port = port, group = group, count = 1, length = len(data)}
    if address, is_v4 := from.address.(net.IP4_Address); is_v4 { entry.from = ([4]u8)(address) }
    entry.sample_length = copy(entry.sample[:], data)
    learn.heard_count += 1
}

LearnEnd :: proc(learn: ^Learn) {
    for i in 0 ..< learn.count {
        net.close(learn.sockets[i])
        learn.groups[i] = {}
    }
    learn.count = 0
    learn.active, learn.full = false, false
}

// Which way the heard datagram names the game's TCP port, if it does (the flags of an Announce): Minecraft's text or Terraria's number. Empty: it names none we know.
LearnGuessFlags :: proc(entry: ^Heard) -> bit_set[ProfileFlag; u8] {
    flags: bit_set[ProfileFlag; u8]
    for flag in ProfileFlag {
        if _, found := announcedPort(entry.sample[:entry.sample_length], {flag}); found { flags += {flag} }
    }
    return flags
}

// The first bytes of a heard datagram as text, unprintable bytes as dots
LearnSampleText :: proc(entry: ^Heard, out: []u8) -> string {
    n: int = min(entry.sample_length, len(out))
    for k in 0 ..< n {
        c: u8 = entry.sample[k]
        out[k] = c if c >= 32 && c < 127 else '.'
    }
    return string(out[:n])
}

@(test)
test_learn_hears_a_broadcast_on_one_of_the_ports :: proc(t: ^testing.T) {
    learn: ^Learn = new(Learn)
    defer { LearnEnd(learn); free(learn) }
    opened: int = LearnBegin(learn, 47760, 47769)
    testing.expect(t, opened >= 8, "most of the ports of the range are open")
    sender, sender_ok := UdpOpen(0)
    testing.expect(t, sender_ok)
    if !sender_ok { return }
    defer net.close(sender)
    ad: string = "game here"
    net.send_udp(sender, transmute([]byte)ad, {net.IP4_Loopback, 47765})
    net.send_udp(sender, transmute([]byte)ad, {net.IP4_Loopback, 47765})
    for _ in 0 ..< 50 {
        LearnUpdate(learn)
        if learn.heard_count > 0 && learn.heard[0].count >= 2 { break }
        for _ in 0 ..< 1_000_000 {}
    }
    testing.expect_value(t, learn.heard_count, 1)
    if learn.heard_count == 1 {
        testing.expect_value(t, learn.heard[0].port, 47765)
        testing.expect_value(t, learn.heard[0].length, 9)
        text: [LEARN_SAMPLE]u8
        testing.expect_value(t, LearnSampleText(&learn.heard[0], text[:]), "game here")
    }
    // a multicast group: what arrives on its port is marked with the group
    LearnEnd(learn)
    learn.heard_count = 0
    testing.expect(t, LearnAddGroup(learn, {224, 0, 2, 60}, 47770))
    net.send_udp(sender, transmute([]byte)ad, {net.IP4_Loopback, 47770})
    for _ in 0 ..< 50 {
        LearnUpdate(learn)
        if learn.heard_count > 0 { break }
        for _ in 0 ..< 1_000_000 {}
    }
    testing.expect_value(t, learn.heard_count, 1)
    if learn.heard_count == 1 { testing.expect_value(t, learn.heard[0].group, [4]u8{224, 0, 2, 60}) }
    // the way a heard datagram names a TCP port
    terraria: Heard
    terraria.sample_length = copy(terraria.sample[:], []u8{0xf2, 0x03, 0, 0, 0x61, 0x1e, 0, 0})
    testing.expect_value(t, LearnGuessFlags(&terraria), bit_set[ProfileFlag; u8]{.TCP_PORT_TERRARIA})
    minecraft: Heard
    minecraft.sample_length = copy(minecraft.sample[:], "[MOTD]a[/MOTD][AD]25565[/AD]")
    testing.expect_value(t, LearnGuessFlags(&minecraft), bit_set[ProfileFlag; u8]{.TCP_PORT_IN_TEXT})
    testing.expect_value(t, LearnGuessFlags(&Heard{}), bit_set[ProfileFlag; u8]{})
    // ignored ports are never opened
    LearnEnd(learn)
    testing.expect_value(t, LearnBegin(learn, 137, 138), 0)
}
