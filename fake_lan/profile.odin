package fake_lan

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:testing"

// What a LAN game uses on the network: the ports its server listens on (TCP and UDP), and the announcements it sends so that clients find it ("Open to LAN" in Minecraft, the
// game list of an old RTS). The room owner picks a profile, the guests receive it, so everybody opens exactly the same ports.

PORTS_MAX :: 16                     // TCP ports and UDP ports each
ANNOUNCE_MAX :: 4
PROFILE_NAME_MAX :: 40
PROFILE_BUILTIN_COUNT :: len(BUILTIN_SOURCES)

ProfileFlag :: enum u8 {
    TCP_PORT_IN_TEXT,               // the announcement says where the server listens: `[AD]25565[/AD]` (Minecraft); that TCP port is forwarded too
    TCP_PORT_TERRARIA,              // ... as the 32 bit number after the 4 bytes of magic (`f2 03 00 00`, then the port, little endian), measured on Terraria
}

// An announcement a server sends by broadcast (group all zero) or to a multicast group; the host catches it on `port`, the guests send it again on their own network
Announce :: struct {
    port: u16,
    group: [4]u8,
    flags: bit_set[ProfileFlag; u8],
}

Profile :: struct {
    name: [PROFILE_NAME_MAX]u8,
    name_length: int,
    tcp: [PORTS_MAX]u16,
    tcp_count: int,
    udp: [PORTS_MAX]u16,
    udp_count: int,
    announce: [ANNOUNCE_MAX]Announce,
    announce_count: int,
    rewrite_ip: bool,               // the game puts its server's address in what it sends (rewrite.odin). Only the host acts on it, so it is not sent to guests
}

BuiltinSource :: struct {
    name: string,
    spec: string,                   // the text ProfileParse reads
    howto: string,                  // what the host and the guests do in the game
}

// The ports are the ones the games document; none of them was tried against the game here (the tests use stand-in servers), so a game that does not connect needs the Custom entry
BUILTIN_SOURCES :: [?]BuiltinSource{
    {"Minecraft Java (Open to LAN)", "a4445@224.0.2.60!mc", "Host: open a world to LAN. Guests: it appears in Multiplayer under the LAN worlds."},
    {"Warcraft III / StarCraft LAN", "t6112 u6112", "Host: create a LAN game. Guests: look in the LAN game list."},
    {"Source games (L4D2, CS, TF2)", "t27015 u27015-27020", "Host: start a LAN server. Guests: LAN tab of the server browser, or connect 127.0.0.1 in the console."},
    {"Quake / Doom engines", "u26000 u27910 u27960 u5029", "Host: start a server. Guests: connect to 127.0.0.1 (the game's own port)."},
    {"Terraria (LAN list + Join via IP)", "t7777 a8888!tr", "Host: Multiplayer, Host & Play. Guests: Join via IP 127.0.0.1 port 7777, or the list of local games."},
    {"Valheim (direct IP)", "u2456-2458", "Host: start a world. Guests: join by IP with 127.0.0.1:2456."},
    {"Don't Starve Together", "u10999", "Host: start a server. Guests: connect directly to 127.0.0.1."},
}

// A profile from a list of words: `t7777` a TCP port, `u27015-27020` UDP ports, `a4445` an announcement caught on UDP 4445 (`a4445@224.0.2.60` to a multicast group, `!mc` (Minecraft text) or `!tr` (Terraria packet) after it:
// the TCP port is in its text), `ip` the game sends its server's address. Words are separated by spaces or commas. False when a word is not understood or a list is full.
ProfileParse :: proc(spec: string, name: string = "") -> (profile: Profile, ok: bool) {
    profile.name_length = min(len(name), PROFILE_NAME_MAX)
    copy(profile.name[:], name[:profile.name_length])
    rest: string = spec
    for word in wordNext(&rest) {
        if word == "ip" {
            profile.rewrite_ip = true
            continue
        }
        if len(word) < 2 { return {}, false }
        body: string = word[1:]
        switch word[0] {
        case 't', 'u':
            first, last := 0, 0
            dash: int = strings.index_byte(body, '-')
            if dash < 0 {
                number, parsed := strconv.parse_int(body)
                if !parsed { return {}, false }
                first, last = number, number
            } else {
                low, low_parsed := strconv.parse_int(body[:dash])
                high, high_parsed := strconv.parse_int(body[dash + 1:])
                if !low_parsed || !high_parsed { return {}, false }
                first, last = low, high
            }
            if first < 1 || last > 65535 || last < first { return {}, false }
            for port in first ..= last {
                if word[0] == 't' {
                    if profile.tcp_count >= PORTS_MAX { return {}, false }
                    profile.tcp[profile.tcp_count] = u16(port)
                    profile.tcp_count += 1
                } else {
                    if profile.udp_count >= PORTS_MAX { return {}, false }
                    profile.udp[profile.udp_count] = u16(port)
                    profile.udp_count += 1
                }
            }
        case 'a':
            if profile.announce_count >= ANNOUNCE_MAX { return {}, false }
            announce: Announce
            text: string = body
            if bang := strings.index_byte(text, '!'); bang >= 0 {
                switch text[bang + 1:] {
                case "mc": announce.flags = {.TCP_PORT_IN_TEXT}
                case "tr": announce.flags = {.TCP_PORT_TERRARIA}
                case: return {}, false
                }
                text = text[:bang]
            }
            if at := strings.index_byte(text, '@'); at >= 0 {
                group, group_parsed := Ip4Parse(text[at + 1:])
                if !group_parsed { return {}, false }
                announce.group = group
                text = text[:at]
            }
            number, parsed := strconv.parse_int(text)
            if !parsed || number < 1 || number > 65535 { return {}, false }
            announce.port = u16(number)
            profile.announce[profile.announce_count] = announce
            profile.announce_count += 1
        case:
            return {}, false
        }
    }
    return profile, profile.tcp_count + profile.udp_count + profile.announce_count > 0
}

// One of the built in profiles (0 ..< PROFILE_BUILTIN_COUNT)
ProfileBuiltin :: proc(index: int) -> Profile {
    sources: [PROFILE_BUILTIN_COUNT]BuiltinSource = BUILTIN_SOURCES
    assert(index >= 0 && index < PROFILE_BUILTIN_COUNT)
    profile, ok := ProfileParse(sources[index].spec, sources[index].name)
    assert(ok, "a built in profile must parse")
    return profile
}

// The words of a built in profile (what the demo shows and lets the user change)
ProfileBuiltinSpec :: proc(index: int) -> string {
    sources: [PROFILE_BUILTIN_COUNT]BuiltinSource = BUILTIN_SOURCES
    assert(index >= 0 && index < PROFILE_BUILTIN_COUNT)
    return sources[index].spec
}

// What the host and the guests do in the game for a built in profile (from the games' documentation, none tried against the game here)
ProfileBuiltinHowto :: proc(index: int) -> string {
    sources: [PROFILE_BUILTIN_COUNT]BuiltinSource = BUILTIN_SOURCES
    assert(index >= 0 && index < PROFILE_BUILTIN_COUNT)
    return sources[index].howto
}

// The name of a built in profile without parsing it
ProfileBuiltinName :: proc(index: int) -> string {
    sources: [PROFILE_BUILTIN_COUNT]BuiltinSource = BUILTIN_SOURCES
    assert(index >= 0 && index < PROFILE_BUILTIN_COUNT)
    return sources[index].name
}

ProfileName :: proc(profile: ^Profile) -> string {
    return string(profile.name[:profile.name_length])
}

ProfileHasTcp :: proc(profile: ^Profile, port: u16) -> bool {
    for i in 0 ..< profile.tcp_count { if profile.tcp[i] == port { return true } }
    return false
}

ProfileHasUdp :: proc(profile: ^Profile, port: u16) -> bool {
    for i in 0 ..< profile.udp_count { if profile.udp[i] == port { return true } }
    return false
}

// The next word of a list separated by spaces and commas (empty words are skipped)
@(private)
wordNext :: proc(rest: ^string) -> (word: string, ok: bool) {
    for len(rest^) > 0 && (rest^[0] == ' ' || rest^[0] == ',') { rest^ = rest^[1:] }
    if len(rest^) == 0 { return "", false }
    end: int
    for end < len(rest^) && rest^[end] != ' ' && rest^[end] != ',' { end += 1 }
    word, rest^ = rest^[:end], rest^[end:]
    return word, true
}

// "a.b.c.d" as four bytes
Ip4Parse :: proc(text: string) -> (address: [4]u8, ok: bool) {
    rest: string = text
    index: int
    for part in strings.split_iterator(&rest, ".") {
        number, parsed := strconv.parse_int(part)
        if !parsed || number < 0 || number > 255 || index >= 4 { return {}, false }
        address[index] = u8(number)
        index += 1
    }
    return address, index == 4
}

// A list of ports for a text field: numbers and ranges (`7777, 27015-27020`) separated by spaces or commas into `out`. Empty text is no port. False when a word is not a port, a range is
// backwards or `out` is full.
PortsParse :: proc(text: string, out: []u16) -> (count: int, ok: bool) {
    rest: string = text
    for word in wordNext(&rest) {
        first, last: int
        if dash := strings.index_byte(word, '-'); dash >= 0 {
            low, low_parsed := strconv.parse_int(word[:dash])
            high, high_parsed := strconv.parse_int(word[dash + 1:])
            if !low_parsed || !high_parsed { return 0, false }
            first, last = low, high
        } else {
            number, parsed := strconv.parse_int(word)
            if !parsed { return 0, false }
            first, last = number, number
        }
        if first < 1 || last > 65535 || last < first { return 0, false }
        for port in first ..= last {
            if count >= len(out) { return 0, false }
            out[count] = u16(port)
            count += 1
        }
    }
    return count, true
}

// The text for a field from ports: runs of three or more in a row become a range (`27015-27020`), the rest are listed (`7777, 7780`). Cut when `out` is too short.
PortsFormat :: proc(ports: []u16, out: []u8) -> string {
    written: int
    put :: proc(out: []u8, written: ^int, text: string) {
        for i in 0 ..< len(text) { if written^ < len(out) { out[written^] = text[i]; written^ += 1 } }
    }
    number: [16]u8
    i: int
    for i < len(ports) {
        run: int = 1
        for i + run < len(ports) && int(ports[i + run]) == int(ports[i]) + run { run += 1 }
        if written > 0 { put(out, &written, ", ") }
        if run >= 3 {
            put(out, &written, fmt.bprintf(number[:], "%d-%d", ports[i], ports[i + run - 1]))
            i += run
        } else {
            put(out, &written, fmt.bprintf(number[:], "%d", ports[i]))
            i += 1
        }
    }
    return string(out[:written])
}

// "a.b.c.d" of four bytes
Ip4Format :: proc(address: [4]u8, out: []u8) -> string {
    return fmt.bprintf(out, "%d.%d.%d.%d", address[0], address[1], address[2], address[3])
}

// The name of member `index` as the room shows it: when an earlier member has the same name it gets " (2)", " (3)" ... so two people who both kept the default name can be told apart.
// Only the label differs, the name the game or the Link sees is not changed. Names are compared as written.
NameUnique :: proc(names: []string, index: int, out: []u8) -> string {
    same: int = 1
    for i in 0 ..< index { if names[i] == names[index] { same += 1 } }
    if same == 1 { return names[index] }
    return fmt.bprintf(out, "%s (%d)", names[index], same)
}

@(test)
test_equal_member_names_are_numbered :: proc(t: ^testing.T) {
    names: []string = {"player", "ann", "player", "player"}
    out: [64]u8
    testing.expect_value(t, NameUnique(names, 0, out[:]), "player")
    testing.expect_value(t, NameUnique(names, 1, out[:]), "ann")
    testing.expect_value(t, NameUnique(names, 2, out[:]), "player (2)")
    testing.expect_value(t, NameUnique(names, 3, out[:]), "player (3)")
}

@(test)
test_port_lists_for_text_fields_parse_and_format :: proc(t: ^testing.T) {
    ports: [PORTS_MAX]u16
    count, ok := PortsParse("7777, 7780 27015-27017", ports[:])
    testing.expect(t, ok)
    testing.expect_value(t, count, 5)
    text: [64]u8
    testing.expect_value(t, PortsFormat(ports[:count], text[:]), "7777, 7780, 27015-27017")
    count, ok = PortsParse("", ports[:])
    testing.expect(t, ok && count == 0)
    testing.expect_value(t, PortsFormat(nil, text[:]), "")
    for bad in ([]string{"x", "0", "70000", "5-3", "1-99999", "1-"}) {
        _, parsed := PortsParse(bad, ports[:])
        testing.expectf(t, !parsed, "%q is not a port list", bad)
    }
    _, fits := PortsParse("1-20", ports[:])
    testing.expect(t, !fits, "more ports than the list holds")
    group: [16]u8
    testing.expect_value(t, Ip4Format({224, 0, 2, 60}, group[:]), "224.0.2.60")
}

@(test)
test_profiles_parse_ports_ranges_and_announcements :: proc(t: ^testing.T) {
    profile, ok := ProfileParse("t7777, u27015-27017 a4445@224.0.2.60!mc", "x")
    testing.expect(t, ok)
    testing.expect_value(t, ProfileName(&profile), "x")
    testing.expect_value(t, profile.tcp_count, 1)
    testing.expect_value(t, profile.udp_count, 3)
    testing.expect(t, ProfileHasUdp(&profile, 27016) && !ProfileHasUdp(&profile, 27018) && ProfileHasTcp(&profile, 7777))
    testing.expect_value(t, profile.announce[0].group, [4]u8{224, 0, 2, 60})
    testing.expect(t, .TCP_PORT_IN_TEXT in profile.announce[0].flags)
    testing.expect(t, !profile.rewrite_ip)
    rewriting, rewriting_ok := ProfileParse("t7777 ip")
    testing.expect(t, rewriting_ok && rewriting.rewrite_ip)
    for bad in ([]string{"", "x7", "t0", "t70000", "u5-3", "a4445@1.2.3", "a4445!zz", "t12a"}) {
        _, parsed := ProfileParse(bad)
        testing.expectf(t, !parsed, "%q is not a profile", bad)
    }
    for index in 0 ..< PROFILE_BUILTIN_COUNT {
        built: Profile = ProfileBuiltin(index)
        testing.expectf(t, built.name_length > 0, "built in profile %d has a name", index)
    }
}
