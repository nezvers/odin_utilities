package fake_lan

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
}

BuiltinSource :: struct {
    name: string,
    spec: string,                   // the text ProfileParse reads
}

// The ports are the ones the games document; none of them was tried against the game here (the tests use stand-in servers), so a game that does not connect needs the Custom entry
BUILTIN_SOURCES :: [?]BuiltinSource{
    {"Minecraft Java (Open to LAN)", "a4445@224.0.2.60!mc"},
    {"Warcraft III / StarCraft LAN", "t6112 u6112"},
    {"Source games (L4D2, CS, TF2)", "t27015 u27015-27020"},
    {"Quake / Doom engines", "u26000 u27910 u27960 u5029"},
    {"Terraria (LAN game list)", "t7777 a8888"},
    {"Valheim (direct IP)", "u2456-2458"},
    {"Don't Starve Together", "u10999"},
}

// A profile from a list of words: `t7777` a TCP port, `u27015-27020` UDP ports, `a4445` an announcement caught on UDP 4445 (`a4445@224.0.2.60` to a multicast group, `!mc` after it:
// the TCP port is in its text). Words are separated by spaces or commas. False when a word is not understood or a list is full.
ProfileParse :: proc(spec: string, name: string = "") -> (profile: Profile, ok: bool) {
    profile.name_length = min(len(name), PROFILE_NAME_MAX)
    copy(profile.name[:], name[:profile.name_length])
    rest: string = spec
    for word in wordNext(&rest) {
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
                if text[bang + 1:] != "mc" { return {}, false }
                announce.flags = {.TCP_PORT_IN_TEXT}
                text = text[:bang]
            }
            if at := strings.index_byte(text, '@'); at >= 0 {
                group, group_parsed := address4Parse(text[at + 1:])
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
@(private)
address4Parse :: proc(text: string) -> (address: [4]u8, ok: bool) {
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
    for bad in ([]string{"", "x7", "t0", "t70000", "u5-3", "a4445@1.2.3", "a4445!zz", "t12a"}) {
        _, parsed := ProfileParse(bad)
        testing.expectf(t, !parsed, "%q is not a profile", bad)
    }
    for index in 0 ..< PROFILE_BUILTIN_COUNT {
        built: Profile = ProfileBuiltin(index)
        testing.expectf(t, built.name_length > 0, "built in profile %d has a name", index)
    }
}
