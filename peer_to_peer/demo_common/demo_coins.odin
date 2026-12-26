package demo_common

// "Coin grab": the screens and the connecting. A host gets a code (in a browser: its own address becomes the link to share), a guest joins with
// it, and everybody grabs coins. The side panel shows what the network is doing, which is what the sample is for.

import "core:fmt"
import "core:net"
import "core:strings"
import kit "../../demo_kit"
import p2p ".."

RELAY :: #config(RELAY, 4)              // 1 = the first of p2p.DERP_SERVERS: pick one near the players
WEB :: ODIN_OS == .JS

// A code (or a whole link with it after '#') to join at the start: the command line of the desktop programs. A page reads its address instead.
JoinCode: string

Screen :: enum {
    MENU,
    INVITED,                    // a page opened by a link: nothing is connected until the person says so
    CONNECTING,
    PLAYING,
}

ARENA_AT :: kit.Vec2{24, 96}
PANEL_X :: f32(1008)
HOST_BUTTON :: kit.Rect{440, 220, 400, 56}
JOIN_BUTTON :: kit.Rect{440, 296, 400, 56}
SOLO_BUTTON :: kit.Rect{440, 372, 400, 56}
MODE_BUTTON :: kit.Rect{440, 448, 400, 40}
START_BUTTON :: kit.Rect{440, 372, 400, 56}
RELAY_ADDRESS_FIELD :: kit.Rect{440, 524, 400, 28}
RELAY_ROOM_FIELD :: kit.Rect{440, 558, 400, 28}
RELAY_HOST_BUTTON :: kit.Rect{440, 594, 196, 40}
RELAY_JOIN_BUTTON :: kit.Rect{644, 594, 196, 40}
LEAVE_BUTTON :: kit.Rect{PANEL_X, 604, 240, 40}
COPY_BUTTON :: kit.Rect{PANEL_X, 556, 240, 40}

COLORS :: [MAX_PLAYERS]kit.Color{
    {230, 60, 60, 255}, {50, 130, 240, 255}, {40, 170, 90, 255}, {200, 100, 210, 255}, {240, 150, 30, 255},
    {30, 170, 180, 255}, {140, 110, 80, 255}, {120, 120, 130, 255}, {160, 190, 40, 255},
}

Game :: struct {
    screen: Screen,
    session: Session,
    link: ^p2p.Link,                    // made once, used again for every game
    hosting: bool,
    rollback: bool,                     // the host's choice for its next game: no referee, both run the match (rollback.odin)
    rb: ^Rollback,                      // the running rollback game, nil in the referee mode
    relay: bool,                        // the game runs through the relay driver (relay_driver.odin): its Link changes at a handoff
    leave_at_ms: i64,                   // a relay host that named its successor goes then
    announced: bool,                    // the host has its code, or the guest asked to join
    invite: p2p.Invite,                 // guest: the host's
    pending: [p2p.CODE_TEXT_MAX]byte,   // of the link, until the person joins
    pending_length: int,
    code: [p2p.CODE_TEXT_MAX]byte,
    code_length: int,
    notice: [200]byte,
    notice_length: int,
}

game: Game

demo_coins: kit.Demo = {name = "coin grab", init = init, finit = finit, update = update, draw = draw, script = script, fit = {0, 0, 1260, 680}}

script: []kit.Step = {
    kit.Wait(5),
    kit.Capture("menu"),                // in a window the menu has the relay fields (the program installed the driver); headless it has not
    kit.Click({640, 468}),              // the mode of a hosted game
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return game.rollback }, "the mode button switches to rollback"),
    kit.Click({640, 468}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !game.rollback }, "and back to the referee"),
    kit.Click({640, 400}),              // play alone
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return game.screen == .PLAYING && game.session.mode == .SOLO }, "playing alone"),
    kit.Hold(.D, 30),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        start: f32 = ARENA.x * 0.15
        return game.session.match.players[0].position.x > start + SPEED * 0.4
    }, "half a second to the right moves the square"),
    kit.Capture("playing"),
    kit.Click({PANEL_X + 120, 624}),    // leave
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return game.screen == .MENU }, "back in the menu"),
}

say :: proc(text: string) {
    game.notice_length = copy(game.notice[:], text)
}

init :: proc(ctx: ^kit.Context) {
    link: ^p2p.Link = game.link
    if game.rb != nil { free(game.rb) }
    game = {link = link}
    text: [p2p.CODE_TEXT_MAX]byte
    if code := p2p.PageCode(text[:]); code != "" {
        invited(code)
    } else if JoinCode != "" {
        join(JoinCode)
    }
}

// Whoever made a link must not learn who opens it just by sending it: joining shows our address to the other players.
invited :: proc(code: string) {
    game.pending_length = copy(game.pending[:], code)
    game.screen = .INVITED
}

finit :: proc(ctx: ^kit.Context) {
    leave()
}

// The host presses Start: everybody connected plays, each guest is told its player and the number of players
rollback_begin_host :: proc() {
    game.rb = new(Rollback)
    roster: [p2p.MAX_PEERS]int
    count: int = rollback_start_host(game.rb, game.link, ROLLBACK_SEED, &roster)
    if count == 0 {
        free(game.rb)
        game.rb = nil
        return
    }
    for player, peer in roster {
        if player > 0 { p2p.LinkSend(game.link, peer, {MESSAGE_ROLLBACK, u8(player), u8(count)}, true, p2p.LinkNow()) }
    }
}

leave :: proc() {
    if game.relay {
        relay_driver.close()
        game.link, game.relay, game.leave_at_ms = nil, false, 0
    } else if game.link != nil {
        p2p.LinkClose(game.link)        // tells the others
    }
    game.session = {}
    if game.rb != nil { free(game.rb); game.rb = nil }
    game.screen = .MENU
    p2p.PageShare("")
}

// Opens the link and starts finding out how this computer can be reached. False: no socket.
open_link :: proc() -> bool {
    if game.link == nil {
        game.link = new(p2p.Link)
    }
    if !p2p.LinkInit(game.link) {
        say("could not open a socket")
        return false
    }
    p2p.LinkProbeSet(game.link, p2p.PROBE_DEFAULT_MS)       // for the ping on the panel
    game.announced = false
    game.code_length = 0
    return true
}

gather :: proc() {
    // a desktop also asks the STUN servers (a blocking DNS look up), so that two desktops connect directly; a browser has no use for them
    servers: [p2p.STUN_MAX_SERVERS]net.Endpoint
    count: int = p2p.LinkResolveStun(servers[:])
    p2p.LinkGatherBegin(game.link, servers[:count], p2p.LinkNow())
    game.screen = .CONNECTING
}

host :: proc() {
    say("")
    if !open_link() { return }
    game.hosting = true
    p2p.LinkDerpBegin(game.link, RELAY, p2p.LinkNow())
    gather()
}

join :: proc(text: string) {
    code: string = strings.trim_space(text)
    if mark := strings.last_index_byte(code, '#'); mark >= 0 {
        code = code[mark + 1:]
    }
    invite, ok := p2p.InviteDecode(code)
    if !ok {
        // the version byte of a code is readable whatever the version: say what is wrong instead of a guess
        fault, version := p2p.InviteExplain(code)
        say(p2p.InviteFaultText(fault, version))
        return
    }
    if invite.kind != .INVITE {
        say("that is not a host's code")
        return
    }
    // joining starts at once when a link is opened, and this game only ever hosts on the listed relays
    if invite.derp_server == p2p.DERP_CUSTOM {
        say("that code names a relay of its own, which this game does not use")
        return
    }
    say("")
    if !open_link() { return }
    game.hosting = false
    game.invite = invite
    if !p2p.LinkDerpBeginInvite(game.link, invite, p2p.LinkNow()) {
        say("the code names no relay")
        leave()
        return
    }
    gather()
}

solo :: proc() {
    say("")
    game.hosting = true
    session_start(&game.session, .SOLO, nil, 12345)
    game.screen = .PLAYING
}

network :: proc() {
    link: ^p2p.Link = game.link
    if link == nil || !link.open { return }
    now: i64 = p2p.LinkNow()
    if game.relay {
        relay_driver.update(game.rb, now)
        game.link, link = relay_driver.link(), relay_driver.link()
        if game.leave_at_ms != 0 && now >= game.leave_at_ms {
            leave()
            return
        }
    } else {
        p2p.LinkUpdate(link, now)
    }
    if !game.announced && p2p.LinkGathered(link) {
        game.announced = true
        // the library has tried a few times by now; a game is made and joined through the relay, so there is nothing without it
        if link.derp.state != .READY {
            say(fmt.tprintf("the relay cannot be reached: %s", link.derp.failure))
            leave()
            return
        }
        if !game.hosting {
            if !p2p.LinkJoin(link, game.invite, "guest", now) {
                say("this code cannot be joined")
                leave()
                return
            }
        } else {
            p2p.LinkHost(link, "host")
            code, ok := p2p.InviteEncode(p2p.LinkMakeInvite(link), game.code[:])
            game.code_length = len(code) if ok else 0
            p2p.PageShare(code)
            when !WEB {
                fmt.println("the code of this game:", code)
            }
            // in the rollback mode the match starts when the guest is there: both need the same start
            if !game.rollback { session_start(&game.session, .HOST, link, u32(now)) }
            game.screen = .PLAYING
        }
    }
    for {
        event, ok := p2p.LinkPollEvent(link)
        if !ok { break }
        #partial switch event.kind {
        case .PEER_CONNECTED:
            if !game.hosting && game.rb == nil && game.session.mode == .OFF {
                session_start(&game.session, .GUEST, link, 1)
                game.screen = .PLAYING
            }
        case .PEER_FAILED:
            if !game.hosting && !(game.relay && game.rb != nil) {
                say("nobody answered: the code may be of a game that has ended")
                leave()
                return
            }
        case .PEER_LOST:
            // in a relay match the loss of the host is the driver's to handle (a guest takes the room over)
            if !game.hosting && !(game.relay && game.rb != nil) {
                say("the host left or went silent")
                leave()
                return
            }
        }
    }
}

// A guest starts in the referee mode and switches when the host says it plays the other way
rollback_guest_switch :: proc() {
    if game.rb != nil || game.session.mode != .GUEST || !game.session.rollback_asked { return }
    game.rb = new(Rollback)
    started: bool
    if game.session.rollback_me == ROLLBACK_SPECTATOR {
        started = rollback_start_spectator(game.rb, game.link, ROLLBACK_SEED, game.session.rollback_count, game.session.rollback_active)
    } else {
        started = rollback_start_guest(game.rb, game.link, ROLLBACK_SEED, game.session.rollback_me, game.session.rollback_count)
    }
    if started {
        game.session = {}
    } else {
        free(game.rb)
        game.rb = nil
        game.session.rollback_asked = false
    }
}

update :: proc(ctx: ^kit.Context) {
    network()
    if game.screen != .PLAYING { return }
    rollback_guest_switch()
    buttons: Buttons
    keys := &ctx.input
    if !ctx.ui_focus {
        if kit.KeyDown(keys, .W) || kit.KeyDown(keys, .UP) { buttons |= UP }
        if kit.KeyDown(keys, .S) || kit.KeyDown(keys, .DOWN) { buttons |= DOWN }
        if kit.KeyDown(keys, .A) || kit.KeyDown(keys, .LEFT) { buttons |= LEFT }
        if kit.KeyDown(keys, .D) || kit.KeyDown(keys, .RIGHT) { buttons |= RIGHT }
    }
    if game.rb != nil {
        rollback_update(game.rb, buttons, ctx.delta_time, p2p.LinkNow())
        return
    }
    session_update(&game.session, buttons, ctx.delta_time, p2p.LinkNow())
}

draw :: proc(ctx: ^kit.Context) {
    kit.DrawText(ctx, "Coin grab", {24, 24}, 40, kit.BLACK)
    notice: string = string(game.notice[:game.notice_length])
    switch game.screen {
    case .MENU:
        if kit.Button(ctx, HOST_BUTTON, "Host a game") { host() }
        when !WEB {
            if kit.Button(ctx, JOIN_BUTTON, "Join with the copied code or link") {
                clipboard: [p2p.CODE_TEXT_MAX + 256]byte
                pasted: string = kit.ClipboardGet(ctx, clipboard[:])
                if pasted == "" {
                    // an empty clipboard, a copied picture and a missing tool all look the same from here: name the likely one first
                    say("no text to paste: copy the host's code first (Linux also needs wl-clipboard, xclip or xsel)" if ODIN_OS == .Linux else "no text to paste: copy the host's code first")
                } else {
                    join(pasted)
                }
            }
        } else {
            kit.Label(ctx, {JOIN_BUTTON.x, JOIN_BUTTON.y + 18}, "To join, open the link the host sends you.")
        }
        if kit.Button(ctx, SOLO_BUTTON, "Play alone") { solo() }
        if kit.Button(ctx, MODE_BUTTON, "A hosted game: rollback, no referee" if game.rollback else "A hosted game: the host is the referee") { game.rollback = !game.rollback }
        kit.Label(ctx, {440, 498 if relay_available() else 508}, "Move with WASD or the arrow keys.")
        if relay_available() {
            // a room on a relay: a rollback match in which a guest takes over when the host leaves
            kit.TextField(ctx, RELAY_ADDRESS_FIELD, RelayAddress[:], &RelayAddressLength, &relay_address_focus, "relay address, e.g. 127.0.0.1")
            if kit.TextField(ctx, RELAY_ROOM_FIELD, RelayRoom[:], &RelayRoomLength, &relay_room_focus, "room name") { relay_join() }
            if kit.Button(ctx, RELAY_HOST_BUTTON, "Host room on the relay") { relay_host() }
            if kit.Button(ctx, RELAY_JOIN_BUTTON, "Join the room") { relay_join() }
        }
        if notice != "" { kit.Label(ctx, {440, 640 if relay_available() else 540}, notice, {200, 40, 40, 255}) }
    case .INVITED:
        kit.Label(ctx, {440, 220}, "You have a link to somebody's game.")
        kit.Label(ctx, {440, 250}, "Players who join can see each other's IP address.")
        if kit.Button(ctx, JOIN_BUTTON, "Join this game") {
            game.screen = .MENU
            join(string(game.pending[:game.pending_length]))
        }
        if kit.Button(ctx, SOLO_BUTTON, "Not now") { leave() }
    case .CONNECTING:
        kit.Label(ctx, {440, 300}, "Connecting to the host..." if !game.hosting else "Making your game...")
        if kit.Button(ctx, SOLO_BUTTON, "Cancel") { leave() }
    case .PLAYING:
        draw_arena(ctx)
        draw_panel(ctx)
    }
}

draw_arena :: proc(ctx: ^kit.Context) {
    colors := COLORS
    kit.DrawRect(ctx, {ARENA_AT.x, ARENA_AT.y, ARENA.x, ARENA.y}, {235, 235, 238, 255})
    kit.DrawRectOutline(ctx, {ARENA_AT.x, ARENA_AT.y, ARENA.x, ARENA.y}, 2, {90, 90, 100, 255})
    if game.rb != nil {
        match: ^Match = rollback_match(game.rb)
        for coin in match.coins { kit.DrawCircle(ctx, ARENA_AT + coin, COIN_SIZE / 2, {250, 190, 20, 255}) }
        for player, i in match.players[:ROLLBACK_PLAYERS] {
            if !player.present { continue }
            at: [2]f32 = ARENA_AT + player.position - {PLAYER_SIZE / 2, PLAYER_SIZE / 2}
            kit.DrawRect(ctx, {at.x, at.y, PLAYER_SIZE, PLAYER_SIZE}, colors[i])
            if i == game.rb.me { kit.DrawRectOutline(ctx, {at.x - 3, at.y - 3, PLAYER_SIZE + 6, PLAYER_SIZE + 6}, 2, kit.BLACK) }
        }
        return
    }
    if game.hosting && game.rollback && game.session.mode == .OFF {
        guests: int
        for &peer in game.link.peers { if peer.state == .CONNECTED { guests += 1 } }
        if guests == 0 {
            kit.Label(ctx, ARENA_AT + {ARENA.x / 2 - 90, ARENA.y / 2}, "waiting for the guests...")
        } else {
            kit.Label(ctx, ARENA_AT + {ARENA.x / 2 - 150, ARENA.y / 2 - 60}, fmt.tprintf("%d guest%s here. Others can still join before you start.", guests, "" if guests == 1 else "s"))
            if kit.Button(ctx, {ARENA_AT.x + ARENA.x / 2 - 130, ARENA_AT.y + ARENA.y / 2 - 20, 260, 48}, "Start the match") { rollback_begin_host() }
        }
        return
    }
    if game.session.me < 0 {
        kit.Label(ctx, ARENA_AT + {ARENA.x / 2 - 90, ARENA.y / 2}, "waiting for the host...")
        return
    }
    for coin in game.session.match.coins {
        kit.DrawCircle(ctx, ARENA_AT + coin, COIN_SIZE / 2, {250, 190, 20, 255})
    }
    for player, i in game.session.match.players {
        if !player.present { continue }
        at: [2]f32 = ARENA_AT + session_position(&game.session, i) - {PLAYER_SIZE / 2, PLAYER_SIZE / 2}
        kit.DrawRect(ctx, {at.x, at.y, PLAYER_SIZE, PLAYER_SIZE}, colors[i])
        if i == game.session.me {
            kit.DrawRectOutline(ctx, {at.x - 3, at.y - 3, PLAYER_SIZE + 6, PLAYER_SIZE + 6}, 2, kit.BLACK)
        }
    }
}

draw_panel :: proc(ctx: ^kit.Context) {
    colors := COLORS
    y: f32 = 96
    if game.rb != nil {
        match: ^Match = rollback_match(game.rb)
        for player, i in match.players[:ROLLBACK_PLAYERS] {
            if !player.present { continue }
            kit.DrawRect(ctx, {PANEL_X, y, 16, 16}, colors[i])
            kit.Label(ctx, {PANEL_X + 24, y}, fmt.tprintf("%scoins %d%s", "host  " if i == 0 else "", player.score, "  (you)" if i == game.rb.me else ""))
            y += 24
        }
        y = 340
        stats: p2p.PeerStats = p2p.LinkPeerStats(game.link, game.rb.peer, p2p.LinkNow())
        for text in ([?]string{
            fmt.tprintf("ping %s", ping_text(stats)),
            fmt.tprintf("route: %s", path_text(p2p.LinkPeerPath(game.link, game.rb.peer))),
            fmt.tprintf("input delay %d ticks", game.rb.delay),
            fmt.tprintf("rollbacks %d", game.rb.sync.rollbacks),
            fmt.tprintf("ticks played again %d", game.rb.sync.resimulated),
            fmt.tprintf("ticks waited %d", game.rb.stalled),
            "same game as the other: yes" if rollback_in_step(game.rb) else "same game as the other: NO",
        }) {
            kit.Label(ctx, {PANEL_X, y}, text, {70, 70, 80, 255})
            y += 22
        }
        if kit.Button(ctx, LEAVE_BUTTON, "Leave") { relay_leave() }
        return
    }
    for player, i in game.session.match.players {
        if !player.present { continue }
        kit.DrawRect(ctx, {PANEL_X, y, 16, 16}, colors[i])
        kit.Label(ctx, {PANEL_X + 24, y}, fmt.tprintf("%scoins %d%s", "host  " if i == 0 else "", player.score, "  (you)" if i == game.session.me else ""))
        y += 24
    }
    y = 340
    line :: proc(ctx: ^kit.Context, y: ^f32, text: string) {
        kit.Label(ctx, {PANEL_X, y^}, text, {70, 70, 80, 255})
        y^ += 22
    }
    link: ^p2p.Link = game.link
    #partial switch game.session.mode {
    case .HOST:
        line(ctx, &y, "you host: others join")
        line(ctx, &y, "with your link" if WEB else "with your code")
        for &peer, i in link.peers {
            if peer.state != .CONNECTED { continue }
            stats: p2p.PeerStats = p2p.LinkPeerStats(link, i, p2p.LinkNow())
            line(ctx, &y, fmt.tprintf("guest %d: %s, %s", i + 1, ping_text(stats), path_text(p2p.LinkPeerPath(link, i))))
        }
    case .GUEST:
        stats: p2p.PeerStats = p2p.LinkPeerStats(link, 0, p2p.LinkNow())
        line(ctx, &y, fmt.tprintf("ping %s", ping_text(stats)))
        line(ctx, &y, fmt.tprintf("route: %s", path_text(p2p.LinkPeerPath(link, 0))))
        line(ctx, &y, fmt.tprintf("snapshots %d", game.session.snapshots))
        line(ctx, &y, fmt.tprintf("correction %.1f", game.session.correction))
    case .SOLO:
        line(ctx, &y, "alone, no network")
    }
    if game.hosting && game.code_length > 0 && (game.session.mode == .HOST || game.rollback) {
        if kit.Button(ctx, COPY_BUTTON, "Copy the link" if WEB else "Copy the code") {
            code: string = string(game.code[:game.code_length])
            kit.ClipboardSet(ctx, code)
            p2p.PageShare(code)             // a page may copy only right after a click
        }
    }
    if kit.Button(ctx, LEAVE_BUTTON, "Leave") { relay_leave() }
}

ping_text :: proc(stats: p2p.PeerStats) -> string {
    return fmt.tprintf("%.0f ms", stats.rtt_ms) if stats.rtt_ms >= 0 else "..."
}

path_text :: proc(path: p2p.PeerPath) -> string {
    switch path {
    case .NONE: return "none"
    case .LAN: return "local"
    case .DIRECT: return "direct"
    case .RELAY: return "relay"
    case .MAILBOX: return "mailbox"
    }
    return ""
}
