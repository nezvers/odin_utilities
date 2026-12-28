#+private file
package demo_common

// A fake LAN room between two computers: one hosts (picks what the game uses), the other joins; the codes are exchanged by hand (chat, mail) as in peer_to_peer/tool/chat, then the guest's
// computer has the host's game ports. Start the LAN game on the host, "Open to LAN" or create a game as usual; on the guest look for LAN games or connect to `localhost`.

import "core:fmt"
import "core:net"
import "core:strconv"
import "core:strings"
import "core:sync"
import kit "../../demo_kit"
import p2p "../../peer_to_peer"
import fake_lan ".."

@(private="package")
demo_room: kit.Demo = {
    name = "room",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
    fit = {X0 - 16, 0, 1100, 620},     // from the left edge of the pages to the right column of the host's room
}

Stage :: enum {
    START,
    HOST_GATHER,                    // looking for our own addresses
    HOST_CODE,                      // the invite is shown, the guest's reply is awaited
    GUEST_INPUT,                    // the invite is pasted here
    GUEST_GATHER,
    GUEST_CODE,                     // the reply is shown, the host adds it
    CONNECTED,
    LEARN,                          // listening for the announcement of a game that runs on this computer
}

X0 :: 190                           // the kit's menu takes the left side
FIELD_W :: 560
EXIT_BUTTON :: kit.Rect{X0, 480, 160, 28}
DEBUG_BUTTON :: kit.Rect{X0 + 180, 480, 200, 28}     // where every page ends it
RELAY_SERVER :: 4                   // the relay the host starts with (a relay that stays down is replaced by the library)
MAX_RETRIES :: 30                  // 30 rounds of 20 s: ten minutes to carry a code across
CODE_LINE :: 56                     // characters of a code per drawn line

net_thread: NetThread               // carries the traffic between the frames; its mutex guards the link, the engine and the page's state
link: ^p2p.Link
lan: ^fake_lan.FakeLan
learner: ^fake_lan.Learn
stats_log_ms: i64
net_debug: bool                     // the optional network panel: ping and packet loss per member (turns the probes of the link on)
learn_started: i64
learn_opened: int
stage: Stage
preset: int                         // the built in profile the ports text came from
dropdown_open: bool

// One text field: the characters and where the keyboard goes
Field :: struct {
    text: [64]u8,
    length: int,
    focus: bool,
}

// What the game uses, one field each: a preset fills all of them, they stay free to edit. An optional part has an enable toggle (its field keeps its text while it is off).
f_tcp, f_udp, f_announce, f_group: Field
announce_on: bool                   // the game announces itself (the LAN game list)
multicast_on: bool                  // ... to a multicast group, else by broadcast
names_tcp: bool                     // ... and the announcement says which TCP port the game listens on, as text (Minecraft)
names_terraria: bool                // ... or as a number after the magic of the packet (Terraria)
rewrite_ip: bool                    // the game sends its server's address: the host replaces it
name_buffer: [p2p.NAME_MAX]u8
name_length: int
name_focus: bool
room: [fake_lan.PROFILE_NAME_MAX]u8      // what the guests see as the name of the room
room_length: int
room_focus: bool
paste: [p2p.CODE_TEXT_MAX + 32]u8
paste_length: int
paste_focus: bool
code_buffer: [p2p.CODE_TEXT_MAX]u8
code: string
pending: p2p.Invite                 // the invite of the host, joined when our addresses are known
message: string                     // the last thing to tell the user, a view of message_buffer
message_buffer: [200]u8
message_error: bool                 // red and with the debug text on offer
use_stun: bool
use_relay: bool                      // a free DERP relay carries the join: the guest needs no reply code to paste back, and strict NATs still connect
now_ms: i64
retries: int                        // times the guest started punching again while the host had no reply yet

init :: proc(ctx: ^kit.Context) {
    use_stun = ctx.log == nil       // a test run stays off the internet
    use_relay = use_stun
    copy(name_buffer[:], "player")
    name_length = len("player")
    presetSelect(0)
    copy(room[:], "LAN room")
    room_length = len("LAN room")
    lan = new(fake_lan.FakeLan)
    learner = new(fake_lan.Learn)
    stage = .START
    message = ""
    // a test run steps the network from its frames only, so that its checks see a state that holds still
    if ctx.log == nil { net_thread_start(&net_thread, netStep) }
}

finit :: proc(ctx: ^kit.Context) {
    net_thread_stop(&net_thread)
    stop()
    fake_lan.LearnEnd(learner)
    free(learner)
    free(lan)
    lan = nil
}

// Closes the link and the engine, back to the start
stop :: proc() {
    fake_lan.LearnEnd(learner)
    if link != nil {
        fake_lan.LanClose(lan)
        p2p.LinkClose(link)
        free(link)
        link = nil
    }
    stage = .START
    code = ""
    paste_length = 0
    retries = 0
}

// Tell the user something. It also goes into the log of the engine so the debug text has the whole story. An error is red and the debug text can be copied.
report :: proc(is_error: bool, format: string, args: ..any) {
    text: string = fmt.bprintf(message_buffer[:], format, ..args)
    message, message_error = text, is_error
    fake_lan.LanLog(lan, "%s%s", "ERROR: " if is_error else "", text)
}

// Everything a bug report needs, as text: state of the demo, of the link and the peers, the numbers of the engine and its log from the oldest line
debugText :: proc() -> string {
    builder: strings.Builder
    strings.builder_init(&builder, context.temp_allocator)
    fmt.sbprintfln(&builder, "fake_lan demo debug, stage %v, preset %d", stage, preset)
    profile, problems := chosenProfile()
    fmt.sbprintfln(&builder, "fields: tcp [%s] udp [%s] announce %v [%s] multicast %v [%s] names tcp port %v terraria %v rewrite ip %v, problems %v, tcp ports %d udp ports %d", fieldText(&f_tcp), fieldText(&f_udp), announce_on, fieldText(&f_announce), multicast_on, fieldText(&f_group), names_tcp, names_terraria, rewrite_ip, problems, profile.tcp_count, profile.udp_count)
    fmt.sbprintfln(&builder, "engine: role %v has profile %v, profile name %s", lan.role, lan.has_profile, fake_lan.ProfileName(&lan.profile))
    if link != nil {
        fmt.sbprintfln(&builder, "link: role %v, nat mapping %v filtering %v, candidates %d, stun %v, relay wanted %v, relay state %v server %d", link.role, link.nat_mapping, link.nat_filtering, link.candidate_count, use_stun, use_relay, link.derp.state, link.derp.server)
        if link.derp.failure != "" { fmt.sbprintfln(&builder, "relay failure (%v): %s", link.derp.failure_kind, link.derp.failure) }
        for peer in 0 ..< p2p.MAX_PEERS {
            state: p2p.PeerState = link.peers[peer].state
            if state == .EMPTY { continue }
            candidate: ^p2p.Peer = &link.peers[peer]
            stats: p2p.PeerStats = p2p.LinkPeerStats(link, peer, now_ms)
            fmt.sbprintfln(&builder, "  link figures (probing %v): ping %.0f ms jitter %.0f ms, loss out %.2f in %.2f round %.2f (probes %d), reliable rtt %.0f ms, resent %d, in flight %d, tx %d rx %d, window full %d times", stats.probing, stats.rtt_ms, stats.jitter_ms, stats.loss_out, stats.loss_in, stats.loss_round, stats.probes, stats.reliable_rtt_ms, stats.resent, stats.in_flight, stats.tx_packets, stats.rx_packets, lan.stats.window_full)
            fmt.sbprintfln(&builder, "peer %d %s: %v, %s, its nat mapping %v filtering %v, %d candidates, punching since %d ms, last packet %d ms ago, retries %d", peer, p2p.LinkPeerName(link, peer), state, "relayed" if candidate.via_relay else "direct", candidate.nat_mapping, candidate.nat_filtering, candidate.candidate_count, now_ms - candidate.punch_start_ms, now_ms - candidate.rx_ms if candidate.rx_ms != 0 else -1, retries)
        }
    } else {
        fmt.sbprintln(&builder, "link: none")
    }
    stats: fake_lan.Stats = lan.stats
    fmt.sbprintfln(&builder, "stats: tcp %d connections up %d down %d bytes, udp up %d down %d, announcements %d, dropped %d", stats.tcp_connections, stats.tcp_bytes_up, stats.tcp_bytes_down, stats.udp_up, stats.udp_down, stats.announces, stats.dropped)
    if learner.heard_count > 0 || learner.active { fmt.sbprintfln(&builder, "learn: %d ports open, %d heard", learner.count, learner.heard_count) }
    if message != "" { fmt.sbprintfln(&builder, "message: %s", message) }
    fmt.sbprintln(&builder, "log, oldest first:")
    count: int = min(lan.log_count, fake_lan.LOG_LINES)
    for age := count - 1; age >= 0; age -= 1 {
        line, _ := fake_lan.LanLogLine(lan, age)
        fmt.sbprintfln(&builder, "  %s", line)
    }
    return strings.to_string(builder)
}

// The accepted reply of a guest, pasted by the host (the first guest and every later one)
acceptPasted :: proc() {
    reply, ok := p2p.InviteDecode(string(paste[:paste_length]))
    if !ok || reply.kind != .REPLY {
        report(true, "that is not a reply code")
    } else if peer, added := p2p.LinkAcceptReply(link, reply, now_ms); added {
        report(false, "connecting %s...", p2p.LinkPeerName(link, peer))
    } else {
        report(true, "that reply does not belong to this room, or the room is full (%d guests at most)", p2p.MAX_PEERS)
    }
    paste_length = 0
}

// The name the guests see for the room
roomText :: proc() -> string {
    text: string = strings.trim_space(string(room[:room_length]))
    return text if text != "" else "LAN room"
}

nameText :: proc() -> string {
    return strings.trim_space(string(name_buffer[:name_length])) if name_length > 0 else "player"
}

// A fresh link that starts gathering its addresses; false (with a message) when the socket cannot be opened
begin :: proc(relay_server: int = 0) -> bool {
    link = new(p2p.Link)
    if !p2p.LinkInit(link, {include_loopback = !use_stun, loopback_only = ODIN_TEST}) {
        free(link)
        link = nil
        report(true, "cannot open a UDP socket")
        return false
    }
    servers: [p2p.STUN_MAX_SERVERS]net.Endpoint
    count: int
    if use_stun { count = p2p.LinkResolveStun(servers[:]) }
    // the relay connects while the addresses are gathered (LinkGathered waits for it)
    if relay_server > 0 && !p2p.LinkDerpBegin(link, relay_server, p2p.LinkNow()) { fake_lan.LanLog(lan, "the relay %d cannot be used", relay_server) }
    p2p.LinkGatherBegin(link, servers[:count], p2p.LinkNow())
    return true
}

fieldSet :: proc(field: ^Field, text: string) {
    field.length = min(len(text), len(field.text))
    copy(field.text[:], text[:field.length])
}

fieldText :: proc(field: ^Field) -> string {
    return strings.trim_space(string(field.text[:field.length]))
}

// A preset fills every field (and the toggles) from its profile
presetSelect :: proc(index: int) {
    preset = index
    profile: fake_lan.Profile = fake_lan.ProfileBuiltin(index)
    scratch: [64]u8
    fieldSet(&f_tcp, fake_lan.PortsFormat(profile.tcp[:profile.tcp_count], scratch[:]))
    fieldSet(&f_udp, fake_lan.PortsFormat(profile.udp[:profile.udp_count], scratch[:]))
    announce_on = profile.announce_count > 0
    multicast_on, names_tcp, names_terraria = false, false, false
    rewrite_ip = profile.rewrite_ip
    fieldSet(&f_announce, "")
    fieldSet(&f_group, "")
    if announce_on {
        announce: fake_lan.Announce = profile.announce[0]
        fieldSet(&f_announce, fmt.bprintf(scratch[:], "%d", announce.port))
        multicast_on = announce.group != {}
        if multicast_on { fieldSet(&f_group, fake_lan.Ip4Format(announce.group, scratch[:])) }
        names_tcp = .TCP_PORT_IN_TEXT in announce.flags
        names_terraria = .TCP_PORT_TERRARIA in announce.flags
    }
}

// The how-to of a preset is shown while the fields are still the preset's
f_howto_shown :: proc() -> bool {
    profile, _ := chosenProfile()
    return fake_lan.ProfileName(&profile) == fake_lan.ProfileBuiltinName(preset)
}

Problem :: enum { TCP, UDP, ANNOUNCE, GROUP, NOTHING }

// The profile of the fields, named after the preset while it is still the preset's, and what is wrong with a field
chosenProfile :: proc() -> (profile: fake_lan.Profile, problems: bit_set[Problem]) {
    ok: bool
    profile.tcp_count, ok = fake_lan.PortsParse(fieldText(&f_tcp), profile.tcp[:])
    if !ok { problems += {.TCP} }
    profile.udp_count, ok = fake_lan.PortsParse(fieldText(&f_udp), profile.udp[:])
    if !ok { problems += {.UDP} }
    if announce_on {
        announce: fake_lan.Announce
        number, parsed := strconv.parse_int(fieldText(&f_announce))
        if !parsed || number < 1 || number > 65535 { problems += {.ANNOUNCE} } else { announce.port = u16(number) }
        if multicast_on {
            group, group_ok := fake_lan.Ip4Parse(fieldText(&f_group))
            if !group_ok { problems += {.GROUP} } else { announce.group = group }
        }
        if names_tcp { announce.flags += {.TCP_PORT_IN_TEXT} }
        if names_terraria { announce.flags += {.TCP_PORT_TERRARIA} }
        profile.announce[0], profile.announce_count = announce, 1
    }
    if profile.tcp_count + profile.udp_count + profile.announce_count == 0 { problems += {.NOTHING} }
    profile.rewrite_ip = rewrite_ip
    builtin: fake_lan.Profile = fake_lan.ProfileBuiltin(preset)
    named: fake_lan.Profile = profile
    named.name, named.name_length = builtin.name, builtin.name_length
    custom: string = "Custom ports"
    if named != builtin {
        profile.name_length = len(custom)
        copy(profile.name[:], custom)
    } else {
        profile.name, profile.name_length = builtin.name, builtin.name_length
    }
    return
}

// A field that is used or, when its toggle is off, shown as it is but grey and not editable
fieldDraw :: proc(ctx: ^kit.Context, rect: kit.Rect, field: ^Field, enabled: bool, placeholder: string) {
    if enabled {
        kit.TextField(ctx, rect, field.text[:], &field.length, &field.focus, placeholder)
        return
    }
    kit.DrawRect(ctx, rect, kit.LIGHT_GRAY)
    kit.DrawRectOutline(ctx, rect, 1, kit.GRAY)
    kit.DrawText(ctx, string(field.text[:field.length]), {rect.x + 6, rect.y + (rect.w - 16) * 0.5}, 16, kit.GRAY)
}

// The fake LAN address of the host as a guest uses it: every guest's computer answers for the host on its own loopback address
HOST_ADDRESS :: "127.0.0.1"

LEARN_MS :: 30000

learnStart :: proc() {
    // the likeliest first, for a system that has fewer sockets than all of these (macOS): Minecraft Bedrock and the group of Minecraft Java, the Source family,
    // then everything low, then the rest of the high range
    learn_opened = fake_lan.LearnBegin(learner, 19132, 19133)
    _ = fake_lan.LearnAddGroup(learner, {224, 0, 2, 60}, 4445)
    learn_opened = fake_lan.LearnAddRange(learner, 27000, 27999)
    learn_opened = fake_lan.LearnAddRange(learner, 1024, 9999)
    learn_opened = fake_lan.LearnAddRange(learner, 25000, 26999)
    learn_started = p2p.LinkNow()
    learn_only_port = 0
    stage = .LEARN
    fake_lan.LanLog(lan, "learning: listening for announcements")
    if learner.full { fake_lan.LanLog(lan, "this system allows %d ports only, some are left out", learner.count) }
}

// Script only: drops what else was heard, so a game announcing itself on this machine's network cannot change a picture
learn_only_port: u16
learnKeepOnly :: proc(port: u16) {
    kept: int
    for entry in learner.heard[:learner.heard_count] {
        if entry.port == port {
            learner.heard[kept] = entry
            kept += 1
        }
    }
    learner.heard_count = kept
}

learnStop :: proc() {
    fake_lan.LearnEnd(learner)
    if stage == .LEARN { stage = .START }
}

// The heard announcement becomes the announcement fields
// Which heard entry is on that port (-1: none)
learnFind :: proc(port: u16) -> int {
    for entry, index in learner.heard[:learner.heard_count] { if entry.port == port { return index } }
    return -1
}

learnUse :: proc(index: int) {
    if index < 0 || index >= learner.heard_count { return }
    entry: fake_lan.Heard = learner.heard[index]
    fieldSet(&f_announce, fmt.tprintf("%d", entry.port))
    // the packet may say where the game listens: the matching toggle is switched on
    guessed: bit_set[fake_lan.ProfileFlag; u8] = fake_lan.LearnGuessFlags(&learner.heard[index])
    announce_on, multicast_on, names_tcp, names_terraria = true, entry.group != {}, .TCP_PORT_IN_TEXT in guessed, .TCP_PORT_TERRARIA in guessed
    if entry.group != {} {
        scratch: [16]u8
        fieldSet(&f_group, fake_lan.Ip4Format(entry.group, scratch[:]))
    }
    fake_lan.LanLog(lan, "learned: announcement on UDP %d (%d datagrams, %d bytes)", entry.port, entry.count, entry.length)
    learnStop()
}

STATS_LOG_MS :: 3000
PROBE_MS :: 100                     // one probe per member every 100 ms: about 600 bytes a second

update :: proc(ctx: ^kit.Context) {
    sync.guard(&net_thread.mutex)
    if stage == .LEARN && learner.active {
        fake_lan.LearnUpdate(learner)
        if learn_only_port != 0 { learnKeepOnly(learn_only_port) }
        if p2p.LinkNow() - learn_started >= LEARN_MS { fake_lan.LearnEnd(learner) }      // the list stays
    }
    netStep()
}

// Everything that moves traffic: the link, its events and the engine. The network thread calls it about every millisecond, and each frame once.
netStep :: proc() {
    if link == nil { return }
    now_ms = p2p.LinkNow()
    p2p.LinkProbeSet(link, PROBE_MS if net_debug else 0)
    p2p.LinkUpdate(link, now_ms)
    // a figures line per member every 3 s into the log, so "Copy debug info" shows how the link behaved before a problem (the reference project's playtest log does the same)
    if net_debug && now_ms - stats_log_ms >= STATS_LOG_MS {
        stats_log_ms = now_ms
        for peer in 0 ..< p2p.MAX_PEERS {
            if link.peers[peer].state != .CONNECTED { continue }
            stats: p2p.PeerStats = p2p.LinkPeerStats(link, peer, now_ms)
            fake_lan.LanLog(lan, "stats p%d ping=%.0f jitter=%.0f loss_out=%.2f loss_in=%.2f round=%.2f resent=%d window=%d full=%d", peer, stats.rtt_ms, stats.jitter_ms, stats.loss_out, stats.loss_in, stats.loss_round, stats.resent, stats.in_flight, lan.stats.window_full)
        }
    }
    for {
        event, ok := p2p.LinkPollEvent(link)
        if !ok { break }
        #partial switch event.kind {
        case .PEER_CONNECTED:
            fake_lan.LanPeerConnected(lan, link, event.peer, now_ms)
            stage = .CONNECTED
        case .DERP_READY:
            fake_lan.LanLog(lan, "relay ready: %s", p2p.LinkDerpHost(link))
        case .DERP_FAILED:
            report(true, "the relay could not be used: %s (%s)", link.derp.failure, p2p.DerpAdvice(link.derp.failure_kind))
        case .PEER_FAILED:
            // a guest waits for the host to paste its reply code, which a person carries by hand and takes longer than the 20 s of one punching round: start again
            if lan.role == .GUEST && stage == .GUEST_CODE && retries < MAX_RETRIES && p2p.LinkPeerRetry(link, event.peer, now_ms) {
                retries += 1
                report(false, "waiting for the host to add your reply code (try %d of %d)", retries, MAX_RETRIES)
                continue
            }
            report(true, "could not reach %s (a firewall or a strict router; try the other way round)", p2p.LinkPeerName(link, event.peer))
        case .PEER_LOST:
            fake_lan.LanPeerLost(lan, event.peer)
            report(false, "%s left", p2p.LinkPeerName(link, event.peer))
            if lan.role == .GUEST { stage = .GUEST_CODE }
        }
    }
    fake_lan.LanUpdate(lan, link, now_ms)
    #partial switch stage {
    case .HOST_GATHER:
        if p2p.LinkGathered(link) {
            profile, _ := chosenProfile()
            profile.name_length = min(len(roomText()), fake_lan.PROFILE_NAME_MAX)
            copy(profile.name[:], roomText()[:profile.name_length])
            p2p.LinkHost(link, nameText())
            fake_lan.LanHost(lan, profile)
            code, _ = p2p.InviteEncode(p2p.LinkMakeInvite(link), code_buffer[:])
            stage = .HOST_CODE
        }
    case .GUEST_GATHER:
        if p2p.LinkGathered(link) && link.derp.state != .CONNECTING {
            if p2p.LinkJoin(link, pending, nameText(), now_ms) {
                fake_lan.LanGuest(lan)
                code, _ = p2p.InviteEncode(p2p.LinkMakeInvite(link), code_buffer[:])
                stage = .GUEST_CODE
            } else {
                report(true, "that is not an invite code")
                stop()
            }
        }
    }
}

// A long code as lines
drawCode :: proc(ctx: ^kit.Context, y: f32) -> f32 {
    at: f32 = y
    for start := 0; start < len(code); start += CODE_LINE {
        kit.DrawText(ctx, code[start:min(start + CODE_LINE, len(code))], {X0, at}, 16, kit.DARK_BLUE)
        at += 20
    }
    return at
}

draw :: proc(ctx: ^kit.Context) {
    sync.guard(&net_thread.mutex)
    kit.Label(ctx, {X0, 14}, "Fake LAN room: play LAN games over the internet", kit.BLACK)
    y: f32 = 44
    switch stage {
    case .START:
        kit.Label(ctx, {X0, y + 4}, "LAN user name")
        kit.TextField(ctx, {X0 + 140, y - 2, 220, 26}, name_buffer[:], &name_length, &name_focus, "player")
        y += 38
        kit.Label(ctx, {X0, y + 4}, "Room name")
        kit.TextField(ctx, {X0 + 140, y - 2, 220, 26}, room[:], &room_length, &room_focus, "LAN room")
        kit.Label(ctx, {X0 + 370, y + 4}, "(what your guests see)", kit.DARK_GRAY)
        y += 38
        kit.Label(ctx, {X0, y + 6}, "Game preset")
        preset_rect: kit.Rect = {X0 + 140, y - 2, 400, 28}
        y += 38
        _, problems := chosenProfile()
        bad :: proc(ctx: ^kit.Context, y: f32, text: string) { kit.Label(ctx, {X0 + 450, y + 6}, text, kit.RED) }
        hint :: proc(ctx: ^kit.Context, y: f32, text: string) { kit.Label(ctx, {X0 + 450, y + 6}, text, kit.DARK_GRAY) }
        kit.Label(ctx, {X0, y + 6}, "TCP ports")
        fieldDraw(ctx, {X0 + 140, y - 2, 300, 28}, &f_tcp, true, "none")
        if .TCP in problems { bad(ctx, y, "numbers like 7777 or 7000-7010") } else { hint(ctx, y, "the game's server ports, e.g. 7777") }
        y += 38
        kit.Label(ctx, {X0, y + 6}, "UDP ports")
        fieldDraw(ctx, {X0 + 140, y - 2, 300, 28}, &f_udp, true, "none")
        if .UDP in problems { bad(ctx, y, "numbers like 27015 or 27015-27020") } else { hint(ctx, y, "e.g. 27015-27020") }
        y += 38
        kit.Toggle(ctx, {X0, y - 2, 132, 28}, "Announcement", &announce_on)
        fieldDraw(ctx, {X0 + 140, y - 2, 120, 28}, &f_announce, announce_on, "port")
        if kit.Button(ctx, {X0 + 270, y - 2, 170, 28}, "Learn from game") { learnStart() }
        if .ANNOUNCE in problems { bad(ctx, y, "a UDP port number") } else { hint(ctx, y, "UDP port the game announces itself on (finds LAN games)") }
        y += 38
        kit.Toggle(ctx, {X0, y - 2, 132, 28}, "Multicast group", &multicast_on)
        fieldDraw(ctx, {X0 + 140, y - 2, 160, 28}, &f_group, announce_on && multicast_on, "224.0.2.60")
        if .GROUP in problems { bad(ctx, y, "four numbers like 224.0.2.60") } else { hint(ctx, y, "the group it is sent to" if multicast_on else "off: sent as a broadcast to the whole network") }
        y += 38
        kit.Toggle(ctx, {X0, y - 2, 132, 28}, "Names TCP port", &names_tcp)
        kit.Toggle(ctx, {X0 + 140, y - 2, 190, 28}, "Port in Terraria packet", &names_terraria)
        kit.Toggle(ctx, {X0 + 336, y - 2, 108, 28}, "Rewrite IP", &rewrite_ip)
        hint(ctx, y - 6, "the announcement says where the game listens (Minecraft text, Terraria number)")
        y += 52
        if kit.Button(ctx, {X0, y, 200, 32}, "Host LAN") && problems == {} && begin(RELAY_SERVER if use_relay else 0) { stage = .HOST_GATHER }
        if kit.Button(ctx, {X0 + 220, y, 200, 32}, "Join LAN") { stage, message, message_error = .GUEST_INPUT, "", false }
        kit.Toggle(ctx, {X0 + 440, y, 300, 32}, "Relay: no reply code to paste", &use_relay)
        if .NOTHING in problems { kit.Label(ctx, {X0 + 440, y + 40}, "nothing to forward: fill in a port or the announcement", kit.RED) }
        if f_howto_shown() {
            kit.Label(ctx, {X0, y + 50}, fake_lan.ProfileBuiltinHowto(preset), kit.DARK_BLUE)
            kit.Label(ctx, {X0, y + 72}, "Not tried against the real game yet: when it does not connect, change the fields above.", kit.DARK_GRAY)
        }
        // last: the list is drawn over the widgets above it
        names: [fake_lan.PROFILE_BUILTIN_COUNT]string
        for index in 0 ..< fake_lan.PROFILE_BUILTIN_COUNT { names[index] = fake_lan.ProfileBuiltinName(index) }
        choice: int = preset
        if kit.Dropdown(ctx, preset_rect, names[:], &choice, &dropdown_open) { presetSelect(choice) }
    case .HOST_GATHER, .GUEST_GATHER:
        kit.Label(ctx, {X0, y}, "Looking for your network addresses...")
        if kit.Button(ctx, EXIT_BUTTON, "Cancel") { stop() }
    case .HOST_CODE:
        profile: ^fake_lan.Profile = &lan.profile
        kit.Label(ctx, {X0, y}, fmt.tprintf("Room: %s   (TCP %d ports, UDP %d ports)", fake_lan.ProfileName(profile), profile.tcp_count, profile.udp_count))
        y += 30
        kit.Label(ctx, {X0, y}, "1. Send this code to your friend:")
        y = drawCode(ctx, y + 24)
        if kit.Button(ctx, {X0, y + 6, 140, 26}, "Copy code") { kit.ClipboardSet(ctx, code) }
        y += 50
        kit.Label(ctx, {X0, y}, "2. Paste the reply code your friend sends back:")
        y += 26
        kit.TextField(ctx, {X0, y, FIELD_W, 28}, paste[:], &paste_length, &paste_focus, "reply code")
        y += 38
        if kit.Button(ctx, {X0, y, 140, 28}, "Accept reply") {
            acceptPasted()
        }
        y = drawPeers(ctx, y + 44)
        if kit.Button(ctx, EXIT_BUTTON, "Cancel") { stop() }
    case .GUEST_INPUT:
        kit.Label(ctx, {X0, y}, "Paste the code the host sent you:")
        y += 26
        kit.TextField(ctx, {X0, y, FIELD_W, 28}, paste[:], &paste_length, &paste_focus, "invite code")
        y += 38
        if kit.Button(ctx, {X0, y, 140, 28}, "Join") {
            invite, ok := p2p.InviteDecode(string(paste[:paste_length]))
            if !ok || invite.kind != .INVITE {
                report(true, "that is not an invite code")
            } else if begin(int(invite.derp_server) if use_relay else 0) {
                pending, message, message_error, stage = invite, "", false, .GUEST_GATHER
            }
        }
        if kit.Button(ctx, EXIT_BUTTON, "Back") { stop() }
    case .GUEST_CODE:
        kit.Label(ctx, {X0, y}, "Send this reply code back to the host:")
        y = drawCode(ctx, y + 24)
        if kit.Button(ctx, {X0, y + 6, 140, 26}, "Copy code") { kit.ClipboardSet(ctx, code) }
        if link.derp.state == .READY {
            kit.Label(ctx, {X0, y + 46}, "Connecting through the relay: no reply code needs to be sent back (the code above is only a fallback).")
        } else {
            kit.Label(ctx, {X0, y + 46}, "Connecting as soon as the host adds it...")
        }
        if kit.Button(ctx, EXIT_BUTTON, "Cancel") { stop() }
    case .CONNECTED:
        drawConnected(ctx, y)
    case .LEARN:
        drawLearn(ctx, y)
    }
    if message != "" { kit.Label(ctx, {X0, 520}, message, kit.RED if message_error else kit.DARK_GRAY) }
    if message_error || lan.log_count > 0 {
        if kit.Button(ctx, DEBUG_BUTTON, "Copy debug info") { kit.ClipboardSet(ctx, debugText()) }
        if message_error {
            for age in 0 ..< min(lan.log_count, 3) {
                line, _ := fake_lan.LanLogLine(lan, age)
                kit.Label(ctx, {X0, 544 + f32(age) * 18}, line, kit.DARK_GRAY)
            }
        }
    }
    // the optional panel with ping and packet loss per member, on the pages where there are members
    if stage == .CONNECTED || stage == .HOST_CODE { kit.Toggle(ctx, {X0 + 400, 480, 200, 28}, "Network debug", &net_debug) }
}

// The page that listens for the announcement of a game: start the game as the host while it runs
drawLearn :: proc(ctx: ^kit.Context, top: f32) {
    y: f32 = top
    left: f32 = max(0, f32(LEARN_MS - (p2p.LinkNow() - learn_started)) / 1000) if learner.active else 0
    kit.Label(ctx, {X0, y}, "Start your game now as the host (for example Terraria: Multiplayer, Host & Play, or Minecraft: Open to LAN).")
    y += 24
    if learner.active {
        kit.Label(ctx, {X0, y}, fmt.tprintf("Listening on UDP ports 1024-9999, 19132-19133, 25000-27999 and the Minecraft group, about %d s left", (int(left) + 9) / 10 * 10), kit.DARK_GRAY)
    } else {
        kit.Label(ctx, {X0, y}, "Done listening.", kit.DARK_GRAY)
    }
    y += 34
    for &entry, index in learner.heard[:learner.heard_count] {
        if kit.Button(ctx, {X0, y, 70, 26}, "Use") { learnUse(index) }
        text: [32]u8
        kit.Label(ctx, {X0 + 84, y + 4}, fmt.tprintf("UDP %d%s   %d datagrams   from %d.%d.%d.%d   %d bytes   %s", entry.port, " (multicast)" if entry.group != {} else "", entry.count, entry.from[0], entry.from[1], entry.from[2], entry.from[3], entry.length, fake_lan.LearnSampleText(&entry, text[:])))
        if fake_lan.LearnGuessFlags(&entry) != {} { kit.Label(ctx, {X0 + 84, y + 20}, "(it names the game's TCP port: that toggle is switched on by Use)", kit.DARK_GRAY) }
        y += 42
    }
    if learner.heard_count == 0 {
        kit.Label(ctx, {X0, y}, "Nothing heard yet." if learner.active else "Nothing heard: is the game hosting? A game that announces by multicast (Minecraft) or on a port outside these ranges is not found.", kit.DARK_GRAY if learner.active else kit.RED)
    }
    if !learner.active && kit.Button(ctx, {X0 + 180, 480, 160, 28}, "Listen again") { learnStart() }
    if kit.Button(ctx, EXIT_BUTTON, "Back") { learnStop() }
}

// Ping and packet loss per member (the numbers come from p2p.LinkPeerStats; green under 5 percent loss, yellow under 20, red above, like the project the Link grew out of)
lossColor :: proc(loss: f32) -> kit.Color {
    if loss < 0 { return kit.DARK_GRAY }
    if loss < 0.05 { return kit.DARK_GREEN }
    if loss < 0.2 { return kit.ORANGE }
    return kit.RED
}

percent :: proc(loss: f32) -> string { return "--" if loss < 0 else fmt.tprintf("%d%%", int(loss * 100 + 0.5)) }

drawNetDebug :: proc(ctx: ^kit.Context, x, top: f32) {
    y: f32 = top
    kit.Label(ctx, {x, y}, "Network, last 3 s (out: ours lost, in: theirs)", kit.DARK_GRAY)
    y += 22
    for peer in 0 ..< p2p.MAX_PEERS {
        if link == nil || link.peers[peer].state != .CONNECTED { continue }
        stats: p2p.PeerStats = p2p.LinkPeerStats(link, peer, now_ms)
        worst: f32 = max(stats.loss_in, stats.loss_out, stats.loss_round)
        ping: string = "--" if stats.rtt_ms < 0 else fmt.tprintf("%d", int(stats.rtt_ms + 0.5))
        jitter: string = "--" if stats.jitter_ms < 0 else fmt.tprintf("%d", int(stats.jitter_ms + 0.5))
        kit.Label(ctx, {x, y}, fmt.tprintf("%s: ping %s ms, jitter %s ms, %s", p2p.LinkPeerName(link, peer), ping, jitter, "relayed" if stats.via_relay else "direct"), lossColor(worst))
        kit.Label(ctx, {x + 10, y + 18}, fmt.tprintf("loss out %s in %s round %s, window %d/%d, resent %d", percent(stats.loss_out), percent(stats.loss_in), percent(stats.loss_round), stats.in_flight, p2p.WINDOW, stats.resent), lossColor(worst))
        y += 42
        if y > 440 { break }
    }
    kit.Label(ctx, {x, y}, fmt.tprintf("full window %d times, %d dropped", lan.stats.window_full, lan.stats.dropped), kit.DARK_GRAY)
}

// The other members one line each, also the ones that are still joining or could not be reached
drawPeers :: proc(ctx: ^kit.Context, top: f32) -> f32 {
    y: f32 = top
    if link == nil { return y }
    // members in the order shown (you first): the same name twice gets numbers, so two people who kept "player" can be told apart
    names: [p2p.MAX_PEERS + 1]string
    names[0] = nameText()
    count: int = 1
    for peer in 0 ..< p2p.MAX_PEERS {
        if link.peers[peer].state == .EMPTY { continue }
        names[count] = p2p.LinkPeerName(link, peer)
        count += 1
    }
    shown: int = 1
    for peer in 0 ..< p2p.MAX_PEERS {
        state: p2p.PeerState = link.peers[peer].state
        if state == .EMPTY { continue }
        label: [p2p.NAME_MAX + 8]u8
        name: string = fake_lan.NameUnique(names[:count], shown, label[:])
        shown += 1
        role: string = "a guest" if lan.role == .HOST else "the host"
        status: string
        color: kit.Color = kit.BLACK
        #partial switch state {
        case .CONNECTED:
            status = "relayed" if link.peers[peer].via_relay else "direct"
        case .PUNCHING:
            status, color = "joining...", kit.DARK_GRAY
        case .FAILED:
            status, color = "could not be reached", kit.RED
        case .LOST:
            status, color = "left", kit.DARK_GRAY
        case:
            status = fmt.tprintf("%v", state)
        }
        kit.Label(ctx, {X0 + 10, y}, fmt.tprintf("%s   (%s, %s)", name, role, status), color)
        // like the party card of the reference project: "42ms 98%", the share of probes answered in the last 3 s, coloured by it
        if net_debug && state == .CONNECTED {
            stats: p2p.PeerStats = p2p.LinkPeerStats(link, peer, now_ms)
            ping: string = "--ms" if stats.rtt_ms < 0 else fmt.tprintf("%dms", int(stats.rtt_ms + 0.5))
            health: string = "--" if stats.loss_round < 0 else fmt.tprintf("%d%%", int((1 - stats.loss_round) * 100 + 0.5))
            kit.Label(ctx, {X0 + 300, y}, fmt.tprintf("%s %s", ping, health), lossColor(stats.loss_round))
        }
        // the host answers on every guest's computer at the loopback address: a game takes it as the server address
        if lan.role == .GUEST && state == .CONNECTED {
            kit.Label(ctx, {X0 + 380, y}, "server IP " + HOST_ADDRESS, kit.DARK_BLUE)
            if kit.Button(ctx, {X0 + 560, y - 4, 130, 24}, "Copy IP") { kit.ClipboardSet(ctx, HOST_ADDRESS) }
        }
        y += 22
    }
    return y
}

drawConnected :: proc(ctx: ^kit.Context, top: f32) {
    y: f32 = top
    profile: ^fake_lan.Profile = &lan.profile
    if lan.role == .HOST {
        kit.Label(ctx, {X0, y}, fmt.tprintf("Hosting \"%s\". Start the game here and open it to the LAN; your friends see it as a LAN game.", fake_lan.ProfileName(profile)))
    } else if fake_lan.LanReady(lan) {
        kit.Label(ctx, {X0, y}, fmt.tprintf("In the room \"%s\". Look for LAN games, or connect to localhost (this computer).", fake_lan.ProfileName(profile)))
    } else {
        kit.Label(ctx, {X0, y}, "Connected, waiting for the room's settings...")
    }
    y += 30
    if lan.role == .GUEST && fake_lan.LanReady(lan) {
        scratch: [64]u8
        tcp: string = fake_lan.PortsFormat(profile.tcp[:profile.tcp_count], scratch[:])
        text: string = fmt.tprintf("Direct connect: 127.0.0.1   TCP %s", tcp if tcp != "" else "none")
        scratch2: [64]u8
        udp: string = fake_lan.PortsFormat(profile.udp[:profile.udp_count], scratch2[:])
        kit.Label(ctx, {X0, y}, fmt.tprintf("%s   UDP %s", text, udp if udp != "" else "none"), kit.DARK_BLUE)
        // the first port, as games that take an address and a port want it
        first: u16 = profile.tcp[0] if profile.tcp_count > 0 else profile.udp[0] if profile.udp_count > 0 else 0
        copy_text: string = fmt.tprintf("127.0.0.1:%d", first) if first != 0 else "127.0.0.1"
        if kit.Button(ctx, {X0 + 560, y - 6, 220, 26}, fmt.tprintf("Copy %s", copy_text)) { kit.ClipboardSet(ctx, copy_text) }
        y += 30
    }
    kit.Label(ctx, {X0, y}, "Members of the room", kit.DARK_GRAY)
    y += 22
    kit.Label(ctx, {X0 + 10, y}, fmt.tprintf("%s   (you, %s)", nameText(), "the host" if lan.role == .HOST else "a guest"))
    if lan.role == .HOST {
        kit.Label(ctx, {X0 + 230, y}, "your guests use " + HOST_ADDRESS, kit.DARK_BLUE)
        if kit.Button(ctx, {X0 + 420, y - 4, 90, 24}, "Copy IP") { kit.ClipboardSet(ctx, HOST_ADDRESS) }
    }
    y += 22
    y = drawPeers(ctx, y)
    y += 10
    if lan.role == .HOST {
        // the same invite code serves every guest: each one sends back a reply of its own
        right: f32 = X0 + 520
        kit.Label(ctx, {right, top + 30}, "Add another guest (up to 8 in the room)", kit.DARK_GRAY)
        if kit.Button(ctx, {right, top + 54, 200, 26}, "Copy invite code") { kit.ClipboardSet(ctx, code) }
        kit.TextField(ctx, {right, top + 88, 400, 28}, paste[:], &paste_length, &paste_focus, "reply code of the guest")
        if kit.Button(ctx, {right + 410, top + 88, 140, 28}, "Accept reply") { acceptPasted() }
    }
    // the figures go in the right column, below the guest controls of the host: the left column already is full of lines
    if net_debug { drawNetDebug(ctx, X0 + 520, top + (140 if lan.role == .HOST else 30)) }
    stats: fake_lan.Stats = lan.stats
    kit.Label(ctx, {X0, y}, fmt.tprintf("TCP connections %d   up %d B   down %d B", stats.tcp_connections, stats.tcp_bytes_up, stats.tcp_bytes_down))
    kit.Label(ctx, {X0, y + 22}, fmt.tprintf("UDP datagrams  up %d   down %d     announcements %d     dropped %d", stats.udp_up, stats.udp_down, stats.announces, stats.dropped))
    y += 60
    for age in 0 ..< fake_lan.LOG_LINES {
        line, ok := fake_lan.LanLogLine(lan, age)
        if !ok || y > 460 { break }                 // the buttons below keep their place
        kit.Label(ctx, {X0, y}, line[:min(len(line), 64)], kit.DARK_GRAY)       // the whole line is in "Copy debug info"; the right column is not for it
        y += 20
    }
    if kit.Button(ctx, EXIT_BUTTON, "Leave the room") { stop() }
}

// What the script clicks: the places of the widgets of the start page
HOST_BUTTON :: kit.Vec2{X0 + 100, 374}
JOIN_BUTTON :: kit.Vec2{X0 + 320, 374}
PRESET_BUTTON :: kit.Vec2{X0 + 340, 134}
LEARN_BUTTON :: kit.Vec2{X0 + 355, 246}
PRESET_TERRARIA :: kit.Vec2{X0 + 340, 146 + 4 * 28 + 14}      // the fifth entry of the list under the button

script: []kit.Step = {
    kit.Wait(3),
    // a window run has no log, so the relay is on by default: the script stays off the internet
    kit.Check(proc(ctx: ^kit.Context) -> bool { use_relay = false; return true }, "the script runs without the relay"),
    kit.Capture("start"),
    kit.Wait(1),
    kit.Click(PRESET_BUTTON),
    kit.Wait(1),
    kit.Capture("presets"),
    kit.Wait(1),
    kit.Click(PRESET_TERRARIA),
    kit.Wait(1),
    kit.Capture("terraria"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        profile, problems := chosenProfile()
        return problems == {} && !dropdown_open && fake_lan.ProfileName(&profile) == "Terraria (LAN list + Join via IP)" && fake_lan.ProfileHasTcp(&profile, 7777) && profile.announce[0].port == 8888 && .TCP_PORT_TERRARIA in profile.announce[0].flags && names_terraria && !multicast_on && announce_on && fieldText(&f_tcp) == "7777"
    }, "the Terraria preset fills in its TCP port and the announcement port"),
    // learn the announcement of a game: a broadcast arrives on a port nobody listed
    kit.Click(LEARN_BUTTON),
    kit.WaitUntil(proc(ctx: ^kit.Context) -> bool { return stage == .LEARN && learner.count > 5000 }, "the learning page listens on thousands of UDP ports"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        sender, ok := fake_lan.UdpOpen(0)
        if !ok { return false }
        defer net.close(sender)
        ad: string = "game here"
        net.send_udp(sender, transmute([]byte)ad, {net.IP4_Loopback, 8899})
        return true
    }, "a game announces on UDP 8899"),
    kit.WaitUntil(proc(ctx: ^kit.Context) -> bool { return learnFind(8899) >= 0 }, "the announcement is heard"),
    // a real game on this network (a Terraria world announces itself every second) would be on the page too: the picture shows only ours
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        learn_only_port = 8899
        return true
    }, "only the announcement of this script stays on the page"),
    kit.Wait(1),
    kit.Capture("learn"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        learnUse(learnFind(8899))
        return stage == .START && fieldText(&f_announce) == "8899" && announce_on && !multicast_on && !learner.active
    }, "using the heard port fills the announcement field and ends the listening"),
    kit.Click(HOST_BUTTON),
    kit.WaitUntil(proc(ctx: ^kit.Context) -> bool { return stage == .HOST_CODE }, "the invite code appears"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        invite, ok := p2p.InviteDecode(code)
        return ok && invite.kind == .INVITE && fake_lan.ProfileName(&lan.profile) == "LAN room" && lan.role == .HOST && fake_lan.ProfileHasTcp(&lan.profile, 7777)
    }, "the code of the room can be read back and names the host"),
    kit.Wait(2),
    kit.Click({X0 + 80, 494}),      // Cancel
    kit.Check(proc(ctx: ^kit.Context) -> bool { return stage == .START && link == nil }, "cancel returns to the start and closes the link"),
    kit.Click(JOIN_BUTTON),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return stage == .GUEST_INPUT }, "join asks for a code"),
    kit.Click({X0 + 100, 84}),
    kit.Type("not-a-code"),
    kit.Click({X0 + 70, 122}),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return stage == .GUEST_INPUT && message == "that is not an invite code" }, "a wrong code is refused"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        text: string = debugText()
        return message_error && strings.contains(text, "ERROR: that is not an invite code") && strings.contains(text, "stage GUEST_INPUT") && strings.contains(text, "tcp [7777]")
    }, "the debug text names the error, the stage and the fields"),
    kit.Capture("error"),
    kit.Wait(1),
    // The page of a guest that is in a room, with no network: the state a joined guest has, set by hand
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        presetSelect(4)
        profile, _ := chosenProfile()
        lan.role, lan.profile, lan.has_profile = .GUEST, profile, true
        stage, message, message_error = .CONNECTED, "", false
        return true
    }, "a guest page can be shown without a network"),
    kit.Wait(2),
    kit.Capture("guest_room"),
    kit.Wait(1),
    // and the host's page, where more guests are added with the same invite code
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        lan.role = .HOST
        message, message_error = "", false
        return true
    }, "a host page can be shown without a network"),
    kit.Wait(2),
    kit.Capture("host_room"),
    kit.Wait(1),
    // the optional network panel must not run into the guest controls or the buttons
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        net_debug = true
        return true
    }, "the network panel is switched on"),
    kit.Wait(2),
    kit.Capture("host_room_net"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        net_debug = false
        return true
    }, "and off again"),
}
