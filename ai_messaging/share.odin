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
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"
import p2p "../peer_to_peer"

ViewState :: enum {
    NONE,
    WAITING,                             // the member is not here yet
    ASKED,
    ACTIVE,
}

SHARE_HISTORY_MAX :: 12 * 1024           // bytes of the recent conversation that a joining member gets
SHARE_HISTORY_LINES :: 32                // and at most this many pieces of it: the viewer queues what it shows

Share :: struct {
    // the recent conversation of your agent, oldest first: [SessionOutKind u8][length u16][text] per piece, kept whether anyone looks or not
    history: [SHARE_HISTORY_MAX]byte,
    history_length: int,
    history_count: int,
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
    watches: [MAX_MEMBERS]bool,          // they have a screen: they are told what the agent does while it works
    told: [MAX_MEMBERS]ShareTold,
    // the viewer
    view: ViewState,
    host: u8,
    host_name: [NAME_MAX]byte,
    host_name_length: int,
    working: bool,                       // the joined agent is in a turn, as its person's program last said
    activity: AgentActivity,
    thinking_tokens: i64,
}

// What a viewer was told last about the turn in progress.
ShareTold :: struct {
    working: bool,
    activity: AgentActivity,
    tokens: i64,
    ms: i64,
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
        if s.share.viewing[id] && !ShareAllowed(s, u8(id)) && s.ask.current != id + 1 {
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

// A new conversation: what was before is nobody's to see.
ShareForget :: proc(s: ^Session) {
    s.share.history_length, s.share.history_count = 0, 0
}

// Keeps a piece of the conversation; the oldest goes when there is no room.
@(private)
ShareRemember :: proc(s: ^Session, kind: SessionOutKind, text: string) {
    h: ^Share = &s.share
    count: int = min(len(text), SESSION_OUT_MAX)
    for count > 0 && count < len(text) && text[count] & 0xC0 == 0x80 {
        count -= 1                                       // not in the middle of a character
    }
    for h.history_count > 0 && (h.history_count >= SHARE_HISTORY_LINES || h.history_length + 3 + count > SHARE_HISTORY_MAX) {
        oldest: int = 3 + int(h.history[1]) + int(h.history[2]) << 8
        h.history_length = copy(h.history[:], h.history[oldest:h.history_length])
        h.history_count -= 1
    }
    h.history[h.history_length] = u8(kind)
    h.history[h.history_length + 1] = u8(count)
    h.history[h.history_length + 2] = u8(count >> 8)
    copy(h.history[h.history_length + 3:], text[:count])
    h.history_length += 3 + count
    h.history_count += 1
}

// The recent conversation, for a member who just joined.
@(private)
ShareRecap :: proc(s: ^Session, member: u8) {
    h: ^Share = &s.share
    if h.history_count == 0 {
        return
    }
    EmbedPost(s, member, .SHARE_SHOW, u32(SessionOutKind.INFO), "earlier in this conversation:")
    for at := 0; at < h.history_length; {
        count: int = int(h.history[at + 1]) + int(h.history[at + 2]) << 8
        EmbedPost(s, member, .SHARE_SHOW, u32(h.history[at]), string(h.history[at + 3:][:count]))
        at += 3 + count
    }
    EmbedPost(s, member, .SHARE_SHOW, u32(SessionOutKind.INFO), "that was the earlier part, from here on it is live")
}

// What the person sees of their agent goes to the viewers too.
ShareShow :: proc(s: ^Session, kind: SessionOutKind, text: string, except := UNKNOWN_ID) {
    #partial switch kind {
    case .ASKED, .REPLY, .ACTION, .OUTPUT, .INTERRUPTED:
        ShareRemember(s, kind, text)
    case .WRITTEN:
        ShareRemember(s, .REPLY, text)                   // whoever reads it later saw no fragments
    }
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

// Whether the agent works, and at what: told to the viewers with a screen when it changes, the start and end of a turn at once, the rest at
// most twice a second.
@(private)
ShareStatus :: proc(s: ^Session, now_ms: i64) {
    borrowed: bool = s.embed.borrow == .ACTIVE && s.embed.working      // a prompted session's agent works on the lender's side
    working: bool = borrowed || AgentRunning(&s.agent) && s.embed.lend != .ACTIVE && AgentBusy(&s.agent)
    activity: AgentActivity = s.embed.activity if borrowed else sync.atomic_load(&s.agent.activity) if working else .THINKING
    tokens: i64 = s.embed.thinking_tokens if borrowed else sync.atomic_load(&s.agent.thinking_tokens) if working else 0
    for id in 0 ..< MAX_MEMBERS {
        member: u8 = u8(id)
        if !s.share.watches[id] || !ShareSees(s, member) {
            continue
        }
        told: ^ShareTold = &s.share.told[id]
        if working == told.working && (activity == told.activity && tokens == told.tokens || now_ms - told.ms < STATUS_INTERVAL_MS) {
            continue
        }
        if EmbedPost(s, member, .SHARE_STATUS, 0, fmt.tprintf("%d %d %d", int(working), int(activity), tokens)) {
            told^ = {working, activity, tokens, now_ms}
        }
    }
}

@(private)
ShareThought :: proc(s: ^Session, text: string) {
    for id in 0 ..< MAX_MEMBERS {
        if s.share.watches[id] && ShareSees(s, u8(id)) {
            EmbedPost(s, u8(id), .SHARE_THOUGHT, 0, text)
        }
    }
}

@(private)
ShareAdmit :: proc(s: ^Session, member: u8) {
    name: string = MessengerName(s.m, member)
    s.share.proving[member] = false
    s.share.viewing[member] = true
    // joining in the middle of a text: its later fragments mean nothing, the whole of it is shown when it is written
    s.share.broken[member] = AgentRunning(&s.agent) && AgentBusy(&s.agent)
    s.share.told[member] = {}
    s.share.viewer_length[member] = copy(s.share.viewer[member][:], name)
    EmbedPost(s, member, .SHARE_JOINED, 0, string(s.running_model[:s.running_model_length]) if AgentRunning(&s.agent) else "")
    ShareRecap(s, member)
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
    s.share.working = false
    EmbedPost(s, member, .SHARE_JOIN, 1 if s.config.watch else 0, "")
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
    s.share.working = false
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
        s.share.working = false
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
        s.share.watches[from] = job == 1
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
        if (joined || AskSentTo(s, from)) && job <= u32(max(SessionOutKind)) {
            s.thought_length = 0                         // it does something else now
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
    case .SHARE_STATUS:
        if joined || AskSentTo(s, from) {
            busy, _, rest := strings.partition(message, " ")
            activity, _, tokens := strings.partition(rest, " ")
            number, _ := strconv.parse_int(activity)
            if number >= 0 && number <= int(max(AgentActivity)) {
                s.share.working = busy == "1"
                s.share.activity = AgentActivity(number)
                s.share.thinking_tokens, _ = strconv.parse_i64(tokens)
                if !s.share.working {
                    s.thought_length = 0
                }
            }
        }
    case .SHARE_THOUGHT:
        if joined || AskSentTo(s, from) {
            SessionThought(s, RemoteClean(message))
        }
    case .SHARE_STOP:
        if ShareSees(s, from) && ShareAllowed(s, from) && s.embed.lend == .NONE && SessionInterrupt(s) {
            SessionNote(s, .INFO, fmt.tprintf("%s stopped the turn of your agent", name))
        }
    case .SHARE_END:
        if joined {
            s.share.view = .NONE
            s.share.working = false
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
ShareHistoryTest :: proc(t: ^testing.T) {
    s: ^Session = new(Session)
    defer free(s)
    for i in 0 ..< SHARE_HISTORY_LINES + 5 {
        ShareRemember(s, .ASKED, fmt.tprintf("line %d", i))
    }
    testing.expect_value(t, s.share.history_count, SHARE_HISTORY_LINES)
    testing.expect_value(t, string(s.share.history[3:9]), "line 5")          // the oldest went
    long: string = strings.repeat("x", SESSION_OUT_MAX + 100, context.temp_allocator)
    for _ in 0 ..< 20 {
        ShareRemember(s, .REPLY, long)
    }
    testing.expect(t, s.share.history_length <= SHARE_HISTORY_MAX)
    testing.expect_value(t, s.share.history_count, SHARE_HISTORY_MAX / (3 + SESSION_OUT_MAX))
    ShareForget(s)
    testing.expect_value(t, s.share.history_count, 0)
}

@(test)
ShareTest :: proc(t: ^testing.T) {
    pair: EmbedPair
    defer EmbedPairClose(&pair)
    if !EmbedPairOpen(t, &pair, "share", {watch = true}, {watch = true}) {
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

    // what was said before anyone joined
    testing.expect(t, SessionLine(owner.session, "before the join", p2p.LinkNow()))
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return NoteHasWrapped(nodes[1], "echo: [pc] before the join") && !AgentBusy(&nodes[1].session.agent)
    }))
    message, ok = ShareGrant(owner.session, "alice")
    testing.expect(t, ok, message)
    message, ok = ShareJoin(bob.session, "pc")
    testing.expect(t, ok, message)
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.share.view == .ACTIVE
    }))
    testing.expect_value(t, ShareViewers(owner.session), "alice")
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return NoteHas(nodes[0], "from here on it is live")
    }))
    testing.expect(t, NoteHas(bob, "pc: before the join"))
    testing.expect(t, NoteHasWrapped(bob, "echo: [pc] before the join"))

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

    // a viewer with a screen sees that it works and what it thinks, and can stop it
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return !AgentBusy(&nodes[1].session.agent) && !nodes[0].session.share.working
    }))
    testing.expect(t, SessionLine(bob.session, "hang", p2p.LinkNow()))
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.share.working && nodes[0].session.thought_length > 0
    }))
    testing.expect_value(t, string(bob.session.thought[:bob.session.thought_length]), "pondering")
    testing.expect(t, SessionInterrupt(bob.session))
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return !nodes[0].session.share.working && !AgentBusy(&nodes[1].session.agent)
    }))
    testing.expect(t, NoteHas(bob, AGENT_INTERRUPTED))
    testing.expect(t, NoteHas(owner, "alice stopped the turn"))

    message, ok = ShareStop(owner.session, "alice")
    testing.expect(t, ok, message)
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.share.view == .NONE
    }))
    testing.expect_value(t, ShareViewers(owner.session), "")
}
