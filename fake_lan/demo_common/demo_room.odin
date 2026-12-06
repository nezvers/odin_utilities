#+private file
package demo_common

// A fake LAN room between two computers: one hosts (picks what the game uses), the other joins; the codes are exchanged by hand (chat, mail) as in p2p/tool/chat, then the guest's
// computer has the host's game ports. Start the LAN game on the host, "Open to LAN" or create a game as usual; on the guest look for LAN games or connect to `localhost`.

import "core:fmt"
import "core:net"
import "core:strings"
import kit "../../demo_kit"
import p2p "../../p2p"
import fake_lan ".."

@(private="package")
demo_room: kit.Demo = {
    name = "room",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
}

Stage :: enum {
    START,
    HOST_GATHER,                    // looking for our own addresses
    HOST_CODE,                      // the invite is shown, the guest's reply is awaited
    GUEST_INPUT,                    // the invite is pasted here
    GUEST_GATHER,
    GUEST_CODE,                     // the reply is shown, the host adds it
    CONNECTED,
}

X0 :: 190                           // the kit's menu takes the left side
FIELD_W :: 560
PRESET_LIST_Y :: 80                 // the open preset list
EXIT_BUTTON :: kit.Rect{X0, 480, 160, 28}     // where every page ends it
CODE_LINE :: 56                     // characters of a code per drawn line

link: ^p2p.Link
lan: ^fake_lan.FakeLan
stage: Stage
preset: int                         // the built in profile the ports text came from
ports: [120]u8                      // what the game uses, as fake_lan.ProfileParse reads it: filled by a preset, free to edit
ports_length: int
ports_focus: bool
dropdown_open: bool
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
message: string
use_stun: bool
now_ms: i64

init :: proc(ctx: ^kit.Context) {
    use_stun = ctx.log == nil       // a test run stays off the internet
    copy(name_buffer[:], "player")
    name_length = len("player")
    presetSelect(0)
    copy(room[:], "LAN room")
    room_length = len("LAN room")
    lan = new(fake_lan.FakeLan)
    stage = .START
    message = ""
}

finit :: proc(ctx: ^kit.Context) {
    stop()
    free(lan)
    lan = nil
}

// Closes the link and the engine, back to the start
stop :: proc() {
    if link != nil {
        fake_lan.LanClose(lan)
        p2p.LinkClose(link)
        free(link)
        link = nil
    }
    stage = .START
    code = ""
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
begin :: proc() -> bool {
    link = new(p2p.Link)
    if !p2p.LinkInit(link, {include_loopback = !use_stun}) {
        free(link)
        link = nil
        message = "cannot open a UDP socket"
        return false
    }
    servers: [p2p.STUN_MAX_SERVERS]net.Endpoint
    count: int
    if use_stun { count = p2p.LinkResolveStun(servers[:]) }
    p2p.LinkGatherBegin(link, servers[:count], p2p.LinkNow())
    return true
}

// A preset fills the ports text; the text may be changed afterwards
presetSelect :: proc(index: int) {
    preset = index
    spec: string = fake_lan.ProfileBuiltinSpec(index)
    copy(ports[:], spec)
    ports_length = len(spec)
}

// The profile of the ports text, named after the preset while the text is still the preset's
chosenProfile :: proc() -> (profile: fake_lan.Profile, ok: bool) {
    text: string = string(ports[:ports_length])
    name: string = fake_lan.ProfileBuiltinName(preset) if text == fake_lan.ProfileBuiltinSpec(preset) else "Custom ports"
    return fake_lan.ProfileParse(text, name)
}

update :: proc(ctx: ^kit.Context) {
    if link == nil { return }
    now_ms = p2p.LinkNow()
    p2p.LinkUpdate(link, now_ms)
    for {
        event, ok := p2p.LinkPollEvent(link)
        if !ok { break }
        #partial switch event.kind {
        case .PEER_CONNECTED:
            fake_lan.LanPeerConnected(lan, link, event.peer, now_ms)
            stage = .CONNECTED
        case .PEER_FAILED:
            message = fmt.tprintf("could not reach %s (a firewall or a strict router; try the other way round)", p2p.LinkPeerName(link, event.peer))
        case .PEER_LOST:
            fake_lan.LanPeerLost(lan, event.peer)
            message = fmt.tprintf("%s left", p2p.LinkPeerName(link, event.peer))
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
        if p2p.LinkGathered(link) {
            if p2p.LinkJoin(link, pending, nameText(), now_ms) {
                fake_lan.LanGuest(lan)
                code, _ = p2p.InviteEncode(p2p.LinkMakeInvite(link), code_buffer[:])
                stage = .GUEST_CODE
            } else {
                message = "that is not an invite code"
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
    kit.Label(ctx, {X0, 14}, "Fake LAN room: play LAN games over the internet", kit.BLACK)
    y: f32 = 44
    switch stage {
    case .START:
        if dropdown_open {
            kit.Label(ctx, {X0, y}, "Game preset: it fills in the ports below")
            for index in 0 ..< fake_lan.PROFILE_BUILTIN_COUNT {
                if kit.Button(ctx, {X0 + 140, PRESET_LIST_Y + f32(index) * 26, 400, 26}, fake_lan.ProfileBuiltinName(index)) {
                    presetSelect(index)
                    dropdown_open = false
                }
            }
            break
        }
        kit.Label(ctx, {X0, y + 4}, "LAN user name")
        kit.TextField(ctx, {X0 + 140, y - 2, 220, 26}, name_buffer[:], &name_length, &name_focus, "player")
        y += 38
        kit.Label(ctx, {X0, y + 4}, "Room name")
        kit.TextField(ctx, {X0 + 140, y - 2, 220, 26}, room[:], &room_length, &room_focus, "LAN room")
        kit.Label(ctx, {X0 + 370, y + 4}, "(what your guests see)", kit.DARK_GRAY)
        y += 38
        kit.Label(ctx, {X0, y + 6}, "Game preset")
        if kit.Button(ctx, {X0 + 140, y - 2, 400, 28}, fmt.tprintf("%s   v", fake_lan.ProfileBuiltinName(preset))) { dropdown_open = true }
        y += 38
        kit.Label(ctx, {X0, y + 6}, "Ports")
        kit.TextField(ctx, {X0 + 140, y - 2, 400, 28}, ports[:], &ports_length, &ports_focus, "t7777 u27015-27020 a4445")
        y += 36
        kit.Label(ctx, {X0 + 140, y}, "t = TCP port, u = UDP port (a-b is a range), a = the game's announcement that finds LAN games", kit.DARK_GRAY)
        kit.Label(ctx, {X0 + 140, y + 20}, "The host's ports are opened on every guest's computer; the host picks them for the room.", kit.DARK_GRAY)
        kit.Label(ctx, {X0 + 140, y + 40}, "a4445@224.0.2.60 = sent to that multicast group, !mc = the announcement names the TCP port (Minecraft)", kit.DARK_GRAY)
        y += 76
        _, valid := chosenProfile()
        if kit.Button(ctx, {X0, y, 200, 32}, "Host LAN") && valid && begin() { stage = .HOST_GATHER }
        if kit.Button(ctx, {X0 + 220, y, 200, 32}, "Join LAN") { stage = .GUEST_INPUT; message = "" }
        if !valid { kit.Label(ctx, {X0 + 440, y + 8}, "the ports text is not understood", kit.RED) }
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
            reply, ok := p2p.InviteDecode(string(paste[:paste_length]))
            if !ok { message = "that is not a code" } else if _, added := p2p.LinkAcceptReply(link, reply, now_ms); added { message = "connecting..." } else { message = "that reply does not belong to this room" }
            paste_length = 0
        }
        if kit.Button(ctx, EXIT_BUTTON, "Cancel") { stop() }
    case .GUEST_INPUT:
        kit.Label(ctx, {X0, y}, "Paste the code the host sent you:")
        y += 26
        kit.TextField(ctx, {X0, y, FIELD_W, 28}, paste[:], &paste_length, &paste_focus, "invite code")
        y += 38
        if kit.Button(ctx, {X0, y, 140, 28}, "Join") {
            invite, ok := p2p.InviteDecode(string(paste[:paste_length]))
            if !ok || invite.kind != .INVITE {
                message = "that is not an invite code"
            } else if begin() {
                pending, message, stage = invite, "", .GUEST_GATHER
            }
        }
        if kit.Button(ctx, EXIT_BUTTON, "Back") { stop() }
    case .GUEST_CODE:
        kit.Label(ctx, {X0, y}, "Send this reply code back to the host:")
        y = drawCode(ctx, y + 24)
        if kit.Button(ctx, {X0, y + 6, 140, 26}, "Copy code") { kit.ClipboardSet(ctx, code) }
        kit.Label(ctx, {X0, y + 46}, "Connecting as soon as the host adds it...")
        if kit.Button(ctx, EXIT_BUTTON, "Cancel") { stop() }
    case .CONNECTED:
        drawConnected(ctx, y)
    }
    if message != "" { kit.Label(ctx, {X0, 520}, message, kit.RED) }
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
    kit.Label(ctx, {X0, y}, "Members of the room", kit.DARK_GRAY)
    y += 22
    kit.Label(ctx, {X0 + 10, y}, fmt.tprintf("%s   (you, %s)", nameText(), "the host" if lan.role == .HOST else "a guest"))
    y += 22
    for peer in 0 ..< p2p.MAX_PEERS {
        if link.peers[peer].state != .CONNECTED { continue }
        path: string = "relayed" if link.peers[peer].via_relay else "direct"
        role: string = "a guest" if lan.role == .HOST else "the host"
        kit.Label(ctx, {X0 + 10, y}, fmt.tprintf("%s   (%s, %s)", p2p.LinkPeerName(link, peer), role, path))
        y += 22
    }
    y += 10
    stats: fake_lan.Stats = lan.stats
    kit.Label(ctx, {X0, y}, fmt.tprintf("TCP connections %d   up %d B   down %d B", stats.tcp_connections, stats.tcp_bytes_up, stats.tcp_bytes_down))
    kit.Label(ctx, {X0, y + 22}, fmt.tprintf("UDP datagrams  up %d   down %d     announcements %d     dropped %d", stats.udp_up, stats.udp_down, stats.announces, stats.dropped))
    y += 60
    for age in 0 ..< fake_lan.LOG_LINES {
        line, ok := fake_lan.LanLogLine(lan, age)
        if !ok { break }
        kit.Label(ctx, {X0, y}, line, kit.DARK_GRAY)
        y += 20
    }
    if kit.Button(ctx, EXIT_BUTTON, "Leave the room") { stop() }
}

// What the script clicks: the places of the widgets of the start page
HOST_BUTTON :: kit.Vec2{X0 + 100, 284}
JOIN_BUTTON :: kit.Vec2{X0 + 320, 284}
PRESET_BUTTON :: kit.Vec2{X0 + 340, 134}
PRESET_TERRARIA :: kit.Vec2{X0 + 340, PRESET_LIST_Y + 4 * 26 + 13}

script: []kit.Step = {
    kit.Wait(3),
    kit.Capture("start"),
    kit.Click(PRESET_BUTTON),
    kit.Wait(1),
    kit.Capture("presets"),
    kit.Click(PRESET_TERRARIA),
    kit.Wait(1),
    kit.Capture("terraria"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        profile, ok := chosenProfile()
        return ok && !dropdown_open && fake_lan.ProfileName(&profile) == "Terraria (LAN game list)" && fake_lan.ProfileHasTcp(&profile, 7777) && profile.announce[0].port == 8888
    }, "the Terraria preset fills in its ports and the LAN game list announcement"),
    kit.Click(HOST_BUTTON),
    kit.WaitUntil(proc(ctx: ^kit.Context) -> bool { return stage == .HOST_CODE }, "the invite code appears"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        invite, ok := p2p.InviteDecode(code)
        return ok && invite.kind == .INVITE && fake_lan.ProfileName(&lan.profile) == "LAN room" && lan.role == .HOST && lan.profile.announce_count > 0 && fake_lan.ProfileHasTcp(&lan.profile, 7777)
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
}
