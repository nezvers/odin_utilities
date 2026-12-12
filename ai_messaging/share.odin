#+build !js
// A shared view of your agent. The members you name see what it says and does as it happens, and what they type goes to it, so that several
// people or devices work with one agent and one conversation:
//   - `--share bob` (or the names at the start, or on the settings page) gives the access; `--unshare [bob]` takes it back;
//   - bob types `--join alice`; his plain lines then go to alice's agent as "[shared bob] ...", and `--dismiss` leaves.
// What keeps this from being a hole: only the person of the agent gives the access, to members named one by one. A name typed in the session is
// for the member who is there now; names of the start line or the settings page are standing, and need a password on the channel (tool/amsg).
// A device with an owner password asks for its proof as well. What a viewer types is always wrapped with their name, so it is never a slash
// command. Questions of the agent stay with its person: a viewer is told that it waits, and cannot answer.
// The messages travel as embed messages (embed.odin) of types of their own, which an older program drops.
package ai_messaging

import "core:fmt"
import "core:strings"
import "core:testing"
import p2p "../p2p"

ViewState :: enum {
    NONE,
    WAITING,                             // the member is not here yet
    ASKED,
    ACTIVE,
}

Share :: struct {
    // the person of the agent
    names: [EMBED_NAMES][NAME_MAX]byte,  // standing: whoever of these joins may
    name_lengths: [EMBED_NAMES]int,
    name_count: int,
    allowed: [MAX_MEMBERS]bool,          // typed for the member who is there
    viewing: [MAX_MEMBERS]bool,          // joined now
    viewer: [MAX_MEMBERS][NAME_MAX]byte, // and who that was: an id can be given to somebody else
    viewer_length: [MAX_MEMBERS]int,
    proving: [MAX_MEMBERS]bool,          // joins when the owner password is proved
    broken: [MAX_MEMBERS]bool,           // a fragment of the text being written did not reach them: the whole of it is shown
    // the viewer
    view: ViewState,
    host: u8,
    host_name: [NAME_MAX]byte,
    host_name_length: int,
}

// ---------------------------------------------------------------------------------------------------------------- giving access

// `--share NAME`: the member who is here now may see the agent and type to it, until `--unshare` or until they leave.
ShareGrant :: proc(s: ^Session, name: string) -> (message: string, ok: bool) {
    member: u8 = SessionMemberOf(s, name)
    if member == UNKNOWN_ID || member == MessengerSelf(s.m) {
        return fmt.tprintf("no member called %s (see --who)", strings.trim_space(name)), false
    }
    who: string = MessengerName(s.m, member)
    s.share.allowed[member] = true
    if !EmbedPost(s, member, .SHARE_OFFER, 0, "") {
        return "not sent: too much is waiting to be sent", false
    }
    return fmt.tprintf("%s may now see your agent and type to it (they join with --join %s). --unshare %s takes it back", who, MessengerName(s.m, MessengerSelf(s.m)), who), true
}

// `--unshare [NAME]`: takes the access back from one member, or from all.
ShareStop :: proc(s: ^Session, name: string) -> (message: string, ok: bool) {
    wanted: string = strings.trim_space(name)
    member: u8 = SessionMemberOf(s, wanted) if wanted != "" else UNKNOWN_ID
    had: bool
    for i := s.share.name_count - 1; i >= 0; i -= 1 {
        if wanted == "" || strings.equal_fold(string(s.share.names[i][:s.share.name_lengths[i]]), wanted) {
            last: int = s.share.name_count - 1
            s.share.names[i] = s.share.names[last]
            s.share.name_lengths[i] = s.share.name_lengths[last]
            s.share.name_count -= 1
            had = true
        }
    }
    for id in 0 ..< MAX_MEMBERS {
        if wanted != "" && u8(id) != member {
            continue
        }
        had |= s.share.allowed[id] || s.share.viewing[id]
        s.share.allowed[id] = false
        ShareDrop(s, u8(id), "the access was taken back")
    }
    if wanted == "" {
        return "nobody sees your agent any more" if had else "your agent is shared with nobody", true
    }
    if !had {
        return fmt.tprintf("your agent is not shared with %s", wanted), false
    }
    return fmt.tprintf("%s does not see your agent any more", wanted), true
}

@(private)
ShareDrop :: proc(s: ^Session, member: u8, why: string) {
    s.share.proving[member] = false
    if !s.share.viewing[member] {
        return
    }
    s.share.viewing[member] = false
    EmbedPost(s, member, .SHARE_END, 0, why)
}

// The standing names, comma separated (temp memory): what the settings page shows.
ShareNames :: proc(s: ^Session) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    for i in 0 ..< s.share.name_count {
        if i > 0 {
            strings.write_string(&out, ", ")
        }
        strings.write_string(&out, string(s.share.names[i][:s.share.name_lengths[i]]))
    }
    return strings.to_string(out)
}

// Replaces the standing names while running; a viewer who is not among them any more and was not typed by `--share` is put out.
ShareNamesSet :: proc(s: ^Session, list: string) {
    s.share.name_count = 0
    EmbedNameAdd(&s.share.names, &s.share.name_lengths, &s.share.name_count, list)
    for id in 0 ..< MAX_MEMBERS {
        if s.share.viewing[id] && !ShareAllowed(s, u8(id)) {
            ShareDrop(s, u8(id), "the access was taken back")
        }
    }
}

@(private)
ShareAllowed :: proc(s: ^Session, member: u8) -> bool {
    name: string = MessengerName(s.m, member)
    return name != "" && (s.share.allowed[member] || EmbedNameIn(&s.share.names, &s.share.name_lengths, s.share.name_count, name))
}

// Who sees the agent now, comma separated (temp memory).
ShareViewers :: proc(s: ^Session) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    for id in 0 ..< MAX_MEMBERS {
        if ShareSees(s, u8(id)) {
            fmt.sbprintf(&out, "%s%s", ", " if strings.builder_len(out) > 0 else "", MessengerName(s.m, u8(id)))
        }
    }
    return strings.to_string(out)
}

@(private)
ShareSees :: proc(s: ^Session, member: u8) -> bool {
    return s.share.viewing[member] && strings.equal_fold(MessengerName(s.m, member), string(s.share.viewer[member][:s.share.viewer_length[member]]))
}

// What the person sees of their agent goes to the viewers too.
ShareShow :: proc(s: ^Session, kind: SessionOutKind, text: string, except := UNKNOWN_ID) {
    for id in 0 ..< MAX_MEMBERS {
        member: u8 = u8(id)
        if member == except || !ShareSees(s, member) {
            continue
        }
        sent: SessionOutKind = kind
        if kind == .WRITTEN && s.share.broken[id] {
            sent = .REPLY                                // they have only a part of it
        }
        if kind == .PARTIAL && s.share.broken[id] {
            continue
        }
        posted: bool = EmbedPost(s, member, .SHARE_SHOW, u32(sent), text)
        if kind == .PARTIAL && !posted {
            s.share.broken[id] = true
        } else if kind == .WRITTEN || kind == .REPLY {
            s.share.broken[id] = false
        }
    }
}

@(private)
ShareAdmit :: proc(s: ^Session, member: u8) {
    name: string = MessengerName(s.m, member)
    s.share.proving[member] = false
    s.share.viewing[member] = true
    s.share.broken[member] = false
    s.share.viewer_length[member] = copy(s.share.viewer[member][:], name)
    EmbedPost(s, member, .SHARE_JOINED, 0, string(s.running_model[:s.running_model_length]) if AgentRunning(&s.agent) else "")
    SessionNote(s, .INFO, fmt.tprintf("%s sees your agent now and can type to it (--unshare %s ends that)", name, name))
}

// The owner password was proved (embed.odin) or refused.
@(private)
ShareOnProof :: proc(s: ^Session, member: u8, proved: bool) {
    if !s.share.proving[member] {
        return
    }
    s.share.proving[member] = false
    if proved {
        ShareAdmit(s, member)
    } else {
        EmbedPost(s, member, .SHARE_END, 0, "wrong owner password")
    }
}

// ---------------------------------------------------------------------------------------------------------------- the viewer

// `--join NAME`: see that member's agent and type to it, as soon as they are in the channel.
ShareJoin :: proc(s: ^Session, name: string) -> (message: string, ok: bool) {
    wanted: string = strings.trim_space(name)
    if wanted == "" || len(wanted) > NAME_MAX {
        return "usage: --join <member>   (see and type to their agent; they give the access with --share)", false
    }
    if s.share.view != .NONE {
        return "you are joined to an agent already (--dismiss leaves it)", false
    }
    if AgentRunning(&s.agent) || s.embed.borrow != .NONE || s.embed.lend != .NONE {
        return "you have an agent of your own here (--dismiss first)", false
    }
    s.share.host_name_length = copy(s.share.host_name[:], wanted)
    s.share.view = .WAITING
    member: u8 = SessionMemberOf(s, wanted)
    if member == UNKNOWN_ID {
        return fmt.tprintf("waiting for %s to join the channel, to join their agent", wanted), true
    }
    ShareAsk(s, member)
    return fmt.tprintf("asking to join the agent of %s", wanted), true
}

@(private)
ShareAsk :: proc(s: ^Session, member: u8) {
    s.share.host = member
    s.share.view = .ASKED
    EmbedPost(s, member, .SHARE_JOIN, 0, "")
}

// Leaves the agent of another member. False: you are joined to none.
ShareLeave :: proc(s: ^Session, now_ms: i64) -> bool {
    if s.share.view == .NONE {
        return false
    }
    if s.share.view != .WAITING {
        EmbedPost(s, s.share.host, .SHARE_END, 0, "left")
        EmbedFlush(s, now_ms)
    }
    s.share.view = .NONE
    return true
}

// A line typed while joined: it goes to their agent.
ShareLine :: proc(s: ^Session, text: string) {
    if s.share.view != .ACTIVE {
        SessionNote(s, .INFO, "not joined yet: type it again in a moment")
        return
    }
    if len(text) > EMBED_MAX || !EmbedPost(s, s.share.host, .SHARE_SAY, 0, text) {
        SessionNote(s, .INFO, "not sent: too long, or too much is waiting to be sent")
    }
}

// ---------------------------------------------------------------------------------------------------------------- the channel

// Ids of an earlier connection mean nothing now.
@(private)
ShareOnConnected :: proc(s: ^Session) {
    s.share.allowed = false
    s.share.viewing = false
    s.share.proving = false
}

@(private)
ShareOnJoin :: proc(s: ^Session, member: u8, name: string) {
    if int(member) >= MAX_MEMBERS || member == MessengerSelf(s.m) {
        return
    }
    if s.share.view != .NONE && strings.equal_fold(name, string(s.share.host_name[:s.share.host_name_length])) {
        ShareAsk(s, member)
    }
}

@(private)
ShareOnLeft :: proc(s: ^Session, member: u8) {
    if int(member) >= MAX_MEMBERS {
        return
    }
    s.share.allowed[member] = false
    s.share.viewing[member] = false
    s.share.proving[member] = false
    if s.share.view != .NONE && s.share.view != .WAITING && member == s.share.host {
        s.share.view = .WAITING                          // joined again when they are back
        SessionNote(s, .INFO, "the member whose agent you joined left: it is joined again when they are back (--dismiss gives up)")
    }
}

// The program ends: both sides are told.
@(private)
ShareShutdown :: proc(s: ^Session, now_ms: i64) {
    for id in 0 ..< MAX_MEMBERS {
        ShareDrop(s, u8(id), "their program ended")
    }
    ShareLeave(s, now_ms)
}

@(private)
ShareMessage :: proc(s: ^Session, from: u8, type: EmbedType, job: u32, message: string) {
    name: string = MessengerName(s.m, from)
    joined: bool = s.share.view != .NONE && s.share.view != .WAITING && from == s.share.host
    #partial switch type {
    case .SHARE_OFFER:
        SessionNote(s, .INFO, fmt.tprintf("%s shares their agent with you: --join %s to see it and type to it", name, name))
    case .SHARE_JOIN:
        if !ShareAllowed(s, from) {
            EmbedPost(s, from, .SHARE_END, 0, "their agent is not shared with you (they type --share and your name)")
            SessionNote(s, .INFO, fmt.tprintf("%s asks to join your agent: --share %s lets them", name, name))
        } else if s.embed.has_key && !s.embed.proved[from] {
            s.share.proving[from] = true
            EmbedChallenge(s, from)
        } else {
            ShareAdmit(s, from)
        }
    case .SHARE_JOINED:
        if joined {
            s.share.view = .ACTIVE
            SessionNote(s, .INFO, fmt.tprintf("you joined the agent of %s%s. What you type goes to it, --dismiss leaves", name, fmt.tprintf(" (%s)", RemoteCleanLine(message)) if message != "" else " (none runs right now)"))
        }
    case .SHARE_SHOW:
        if joined && job <= u32(max(SessionOutKind)) {
            SessionNote(s, SessionOutKind(job), RemoteClean(message))
        }
    case .SHARE_SAY:
        if !ShareSees(s, from) || !ShareAllowed(s, from) {
            return
        }
        if !AgentRunning(&s.agent) || s.embed.lend != .NONE {
            EmbedPost(s, from, .SHARE_SHOW, u32(SessionOutKind.INFO), "no agent runs there right now: not sent")
            return
        }
        heard: string = fmt.tprintf("%s: %s", name, message)
        SessionNote(s, .ASKED, heard)
        ShareShow(s, .ASKED, heard, except = from)
        if !SessionToAgent(s, fmt.tprintf("[shared %s] %s", name, message)) {
            EmbedPost(s, from, .SHARE_SHOW, u32(SessionOutKind.INFO), "the agent does not take messages any more")
        }
    case .SHARE_END:
        if joined {
            s.share.view = .NONE
            SessionNote(s, .INFO, fmt.tprintf("you are not joined to the agent of %s any more: %s", name, RemoteClean(message)))
        } else if s.share.viewing[from] {
            s.share.viewing[from] = false
            SessionNote(s, .INFO, fmt.tprintf("%s left your agent", name))
        }
    }
}

// ---------------------------------------------------------------------------------------------------------------- tests

// bob joins alice's agent: not without the access; then both see the answer, his line reaches the agent with his name, and the access goes back.
@(test)
ShareTest :: proc(t: ^testing.T) {
    pair: EmbedPair
    defer EmbedPairClose(&pair)
    if !EmbedPairOpen(t, &pair, "share", {}, {}) {
        return
    }
    nodes: []^Node = pair.nodes[:]
    bob, owner: ^Node = pair.nodes[0], pair.nodes[1]     // bob views, "pc" has the agent
    message, ok := SessionSpawn(owner.session, "", p2p.LinkNow())
    testing.expect(t, ok, message)
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[1].session.intro_done
    }))
    message, ok = ShareJoin(bob.session, "pc")
    testing.expect(t, ok, message)
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.share.view == .NONE      // refused
    }))
    testing.expect(t, NoteHas(bob, "not shared with you"))

    message, ok = ShareGrant(owner.session, "alice")
    testing.expect(t, ok, message)
    message, ok = ShareJoin(bob.session, "pc")
    testing.expect(t, ok, message)
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.share.view == .ACTIVE
    }))
    testing.expect_value(t, ShareViewers(owner.session), "alice")

    // what the viewer types: to the agent with their name, never as a slash command; the answer shows on both
    testing.expect(t, SessionLine(bob.session, "/compact now", p2p.LinkNow()))
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return NoteHasWrapped(nodes[0], "echo: [shared alice] /compact now")
    }))
    testing.expect(t, NoteHasWrapped(owner, "echo: [shared alice] /compact now"))
    testing.expect(t, NoteHas(owner, "alice: /compact now"))
    // what the person types to it shows on the viewer too
    testing.expect(t, SessionLine(owner.session, "from the desk", p2p.LinkNow()))
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return NoteHas(nodes[0], "pc: from the desk")
    }))

    message, ok = ShareStop(owner.session, "alice")
    testing.expect(t, ok, message)
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.share.view == .NONE
    }))
    testing.expect_value(t, ShareViewers(owner.session), "")
}
