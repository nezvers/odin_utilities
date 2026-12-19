#+build !js
// A prompt for the session of another member: `@bob-agent do this` typed by alice runs in bob's session as if bob had typed it (bob's agent,
// bob's device, bob's `--device` and `--allow` limits), and alice sees what the agent does as it happens, as the person of an agent sees it:
// the answer as it is written, its actions and their output, what it is doing, and the end of the turn.
//   - alice's program sends `ASK` straight to bob (no lender is involved, so it works for an agent of bob's own and for a borrowed one);
//   - bob's program takes it when "Others can send prompts to my agent" is on (`SessionConfig.prompts_open`): it shows `> alice: text` as a
//     prompt, the agent gets `[shared alice] text` (own agent) or `[from alice] text` (borrowed), and while that turn runs alice is a viewer
//     of the session (the machinery of share.odin: `ShareShow`, `ShareStatus`, `ShareThought`), only for that turn;
//   - one turn at a time: a prompt that comes while the agent works waits, and its writer is told how many are ahead of it (nothing is said
//     when it starts at once). The turn that ends takes its writer out of the view and starts the next one;
//   - questions of the agent (a gated command) stay with bob: the viewer cannot answer them, and what a viewer types never reaches the agent.
// A session whose agent is lent (embed.odin) is not prompted this way: the lender's own rule for a line that names it applies.
package ai_messaging

import "core:crypto"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import p2p "../peer_to_peer"

ASK_QUEUE :: 8                           // prompts of others that wait for the agent of this session
ASK_TEXT_MAX :: 2000                     // bytes of a prompt of another member

AskLine :: struct {
    member: u8,
    watch: bool,
    length: int,
    text: [ASK_TEXT_MAX]byte,
}

Ask :: struct {
    // the session that is prompted
    queue: [ASK_QUEUE]AskLine,
    count: int,
    current: int,                        // the member (+1) whose prompt runs now, 0 = none: they are the viewer of this turn
    // the writer
    sent: [MAX_MEMBERS]int,              // prompts to that member whose turn is not over: what they send back is shown
}

// ---------------------------------------------------------------------------------------------------------------- the writer

// `@bob-agent rest` at the start of a typed line, for a member of the channel other than this one: who and what.
AskHandle :: proc(s: ^Session, text: string) -> (member: u8, rest: string, ok: bool) {
    if len(text) < 8 || text[0] != '@' {
        return
    }
    end: int = strings.index_any(text, " \t\n,:")
    handle: string = text if end < 0 else text[:end]
    if !strings.has_suffix(strings.to_lower(handle, context.temp_allocator), "-agent") || len(handle) <= len("@-agent") {
        return
    }
    member = MessengerFindMember(s.m, handle[1:len(handle) - len("-agent")])
    if member == UNKNOWN_ID || member == MessengerSelf(s.m) || int(member) >= MAX_MEMBERS {
        return
    }
    if end < 0 {
        return member, "", true
    }
    return member, strings.trim_left(text[end:], " \t\n,:"), true
}

// Sends the prompt. What comes back is shown while the turn runs (`AskSentTo`).
AskSession :: proc(s: ^Session, member: u8, text: string) -> (message: string, ok: bool) {
    who: string = MessengerName(s.m, member)
    if text == "" {
        return fmt.tprintf("say what %s-agent should do after its name: @%s-agent text", who, who), false
    }
    if len(text) > ASK_TEXT_MAX {
        return fmt.tprintf("a prompt for another member is at most %d bytes", ASK_TEXT_MAX), false
    }
    if !EmbedPost(s, member, .ASK, 1 if s.config.watch else 0, text) {
        return "not sent: too much is waiting to be sent", false
    }
    s.ask.sent[member] += 1
    return fmt.tprintf("sent to %s-agent: you see here what it does", who), true
}

// Who holds the places of a queue of prompts, the running turn first and then the waiting ones, a name once with a count when it holds several:
// "alice (running), bob x2, carol". Nobody is limited to a share of the places: the people who use one agent sort that out between them, and this
// is what they need to see for it.
QueueHolders :: proc(s: ^Session, running: u8, waiting: []u8) -> string {
    builder: strings.Builder
    strings.builder_init(&builder, context.temp_allocator)
    name :: proc(s: ^Session, member: u8) -> string {
        who: string = MessengerName(s.m, member) if int(member) < MAX_MEMBERS else ""
        return who if who != "" else "somebody"
    }
    if running != UNKNOWN_ID {
        fmt.sbprintf(&builder, "%s (running)", name(s, running))
    }
    counted: [MAX_MEMBERS]bool
    for member in waiting {
        if int(member) >= MAX_MEMBERS || counted[member] {
            continue
        }
        counted[member] = true
        count: int
        for other in waiting {
            if other == member {
                count += 1
            }
        }
        if strings.builder_len(builder) > 0 {
            strings.write_string(&builder, ", ")
        }
        if count > 1 {
            fmt.sbprintf(&builder, "%s x%d", name(s, member), count)
        } else {
            strings.write_string(&builder, name(s, member))
        }
    }
    return strings.to_string(builder)
}

// Whether `member` runs a prompt of ours: what they send as a view of their session is for us.
AskSentTo :: proc(s: ^Session, member: u8) -> bool {
    return int(member) < MAX_MEMBERS && s.ask.sent[member] > 0
}

// Whether a prompt of ours is running in another member's session: the screen shows what they say about its work.
AskWatching :: proc(s: ^Session) -> bool {
    for count in s.ask.sent {
        if count > 0 {
            return true
        }
    }
    return false
}

// ---------------------------------------------------------------------------------------------------------------- the session

// Whether the agent of this session can take a prompt now: an own agent that is ready and quiet, a borrowed one that is not in a turn.
@(private)
AskIdle :: proc(s: ^Session) -> bool {
    if s.embed.borrow == .ACTIVE {
        return !s.embed.working
    }
    return AgentRunning(&s.agent) && s.intro_done && !AgentBusy(&s.agent)
}

@(private)
AskRefuse :: proc(s: ^Session, member: u8, why: string) {
    EmbedPost(s, member, .ASK_END, 1, why)
}

// A prompt of `from` for this session.
@(private)
AskReceive :: proc(s: ^Session, from: u8, watch: bool, text: string, now_ms: i64) {
    if int(from) >= MAX_MEMBERS || from == MessengerSelf(s.m) {
        return
    }
    who: string = MessengerName(s.m, from)
    own: string = MessengerName(s.m, MessengerSelf(s.m))
    if !s.config.prompts_open {
        SessionNote(s, .NOTE, fmt.tprintf("%s sent a prompt to your agent: refused (\"Others can send prompts to my agent\" is off)", who))
        AskRefuse(s, from, fmt.tprintf("%s does not take prompts from others (the setting \"Others can send prompts to my agent\"; @%s sends a message to the person)", own, own))
        return
    }
    if s.embed.lend == .ACTIVE {
        // the agent of this device works on other devices: the rule of a line that names a lent agent decides which session (embed.odin)
        EmbedLendMention(s, from, fmt.tprintf("@%s-agent %s", own, text), now_ms)
        EmbedPost(s, from, .ASK_END, 0, "")
        return
    }
    has_agent: bool = s.share.view == .NONE && (s.embed.borrow == .ACTIVE || AgentRunning(&s.agent) && s.embed.lend == .NONE)
    switch {
    case text == "" || len(text) > ASK_TEXT_MAX:
        AskRefuse(s, from, "the prompt is empty or too long")
    case !has_agent:
        AskRefuse(s, from, fmt.tprintf("%s has no agent in their session right now", own))
    case s.ask.count >= ASK_QUEUE:
        AskRefuse(s, from, fmt.tprintf("too many prompts wait for %s-agent (%s)", own, AskHolders(s)))
    case:
        busy: bool = s.ask.current != 0 || !AskIdle(s)
        ahead: int = s.ask.count + (1 if busy else 0)
        holders: string = AskHolders(s)                       // before this prompt takes its place
        line: ^AskLine = &s.ask.queue[s.ask.count]
        line.member, line.watch, line.length = from, watch, len(text)
        copy(line.text[:], text)
        s.ask.count += 1
        if ahead > 0 {
            EmbedPost(s, from, .SHARE_SHOW, u32(SessionOutKind.INFO), fmt.tprintf("%d prompt%s ahead of yours%s", ahead, "" if ahead == 1 else "s", fmt.tprintf(" (%s)", holders) if holders != "" else ""))
        }
        AskPump(s, now_ms)
    }
}

// The holders of the places of this session's queue of prompts (`QueueHolders`).
@(private)
AskHolders :: proc(s: ^Session) -> string {
    waiting: [ASK_QUEUE]u8
    for i in 0 ..< s.ask.count {
        waiting[i] = s.ask.queue[i].member
    }
    return QueueHolders(s, u8(s.ask.current - 1) if s.ask.current != 0 else UNKNOWN_ID, waiting[:s.ask.count])
}

// Starts the next prompt when the agent is quiet.
AskPump :: proc(s: ^Session, now_ms: i64) {
    if s.ask.current != 0 || s.ask.count == 0 || !AskIdle(s) {
        return
    }
    line: AskLine = s.ask.queue[0]
    copy(s.ask.queue[:], s.ask.queue[1:s.ask.count])
    s.ask.count -= 1
    member: u8 = line.member
    who: string = MessengerName(s.m, member)
    if who == "" {
        AskPump(s, now_ms)                                    // they left while they waited
        return
    }
    text: string = string(line.text[:line.length])
    // the writer is a viewer of this turn, and only of it
    s.share.viewing[member] = true
    s.share.viewer_length[member] = copy(s.share.viewer[member][:], who)
    s.share.watches[member] = line.watch
    s.share.broken[member] = false
    s.share.told[member] = {}
    s.ask.current = int(member) + 1
    SessionNote(s, .ASKED, fmt.tprintf("%s: %s", who, text))
    ShareShow(s, .ASKED, fmt.tprintf("%s: %s", who, text), except = member)
    EmbedPost(s, member, .SHARE_SHOW, u32(SessionOutKind.INFO), fmt.tprintf("%s-agent works on your prompt:", MessengerName(s.m, MessengerSelf(s.m))))
    if s.embed.borrow == .ACTIVE {
        EmbedLine(s, fmt.tprintf("[from %s] %s", who, text))
        if !s.embed.working {
            AskEnd(s, true, "the prompt could not be sent to the agent")
        }
    } else if !SessionToAgent(s, fmt.tprintf("[shared %s] %s", who, text)) {
        AskEnd(s, true, "the agent does not take messages any more")
    }
}

// The turn of the prompt in progress is over (or never started): its writer leaves the view and is told.
@(private)
AskEnd :: proc(s: ^Session, failed: bool, why: string) {
    if s.ask.current == 0 {
        return
    }
    member: u8 = u8(s.ask.current - 1)
    s.ask.current = 0
    s.share.viewing[member] = false
    s.share.watches[member] = false
    EmbedPost(s, member, .ASK_END, 1 if failed else 0, why)
}

// The agent finished a turn: if it was the prompt of another member, that member is told. The next one starts from `AskPump`.
AskTurnEnd :: proc(s: ^Session, failed: bool) {
    AskEnd(s, false, "")
    _ = failed                                                // what went wrong was shown to the viewer as the turn went (ShareShow)
}

// The agent is gone: every writer is told.
AskAbort :: proc(s: ^Session, why: string) {
    AskEnd(s, true, why)
    for i in 0 ..< s.ask.count {
        AskRefuse(s, s.ask.queue[i].member, why)
    }
    s.ask.count = 0
}

@(private)
AskOnConnected :: proc(s: ^Session) {
    s.ask = {}                                                // ids of an earlier connection mean nothing now
}

@(private)
AskOnLeft :: proc(s: ^Session, member: u8) {
    if int(member) >= MAX_MEMBERS {
        return
    }
    s.ask.sent[member] = 0
    kept: int
    for i in 0 ..< s.ask.count {
        if s.ask.queue[i].member != member {
            s.ask.queue[kept] = s.ask.queue[i]
            kept += 1
        }
    }
    s.ask.count = kept
    if s.ask.current == int(member) + 1 {
        s.ask.current = 0                                     // the turn goes on, nobody watches it
        s.share.viewing[member] = false
    }
}

// ---------------------------------------------------------------------------------------------------------------- the channel

@(private)
AskMessage :: proc(s: ^Session, from: u8, type: EmbedType, job: u32, message: string, now_ms: i64) {
    #partial switch type {
    case .ASK:
        AskReceive(s, from, job == 1, message, now_ms)
    case .ASK_END:
        if !AskSentTo(s, from) {
            return
        }
        s.ask.sent[from] -= 1
        if job == 1 {
            SessionNote(s, .INFO, fmt.tprintf("%s-agent: %s", MessengerName(s.m, from), RemoteClean(message)))
        }
        if s.ask.sent[from] == 0 && s.share.view != .ACTIVE {
            s.share.working = false
            s.thought_length = 0
        }
    }
}

// ---------------------------------------------------------------------------------------------------------------- tests

// alice, bob and the lender pc: alice and bob borrow the agent of pc. alice prompts bob's session with `@bob-agent`: it runs there as bob's own
// prompt (bob's folder, shown as `alice: text`) and alice sees what happens; pc, who borrows nothing, prompts alice's session the same way; a
// prompt that comes while one runs waits and is told so; with the setting off it is refused.
@(test)
AskTest :: proc(t: ^testing.T) {
    fake: string = FakeAgent()
    testing.expect(t, fake != "")
    if fake == "" {
        return
    }
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.tprintf("ask-%x", random)
    folder: string = TempFolder("ask")
    defer {
        os.remove_all(folder)
        delete(folder)
    }
    here, there, bobs: string = fmt.tprintf("%s/here", folder), fmt.tprintf("%s/there", folder), fmt.tprintf("%s/bobs", folder)
    for path in ([?]string{here, there, bobs}) {
        os.make_directory_all(path)
    }
    testing.expect_value(t, os.write_entire_file(fmt.tprintf("%s/f.txt", here), "alice file\n"), nil)
    testing.expect_value(t, os.write_entire_file(fmt.tprintf("%s/f.txt", bobs), "bob file\n"), nil)
    names: [3]string = {"alice", "pc", "bob"}
    configs: [3]SessionConfig = {
        {embed_dir = here, prompts_open = true}, {agent_command = fake, agent_dir = there, lend_names = "alice,bob"}, {embed_dir = bobs, prompts_open = true},
    }
    nodes: [3]^Node
    defer for node in nodes {
        if node != nil {
            SessionClose(node.session, p2p.LinkNow())
            free(node.session)
            NodeClose(node)
        }
    }
    for name, i in names {
        nodes[i] = NodeOpen({channel = channel, name = name, role = .HOST if i == 0 else .GUEST, lan = true, receive_dir = folder})
        if nodes[i] == nil {
            testing.expect(t, false, "cannot open a node")
            return
        }
        nodes[i].session = new(Session)
        testing.expect(t, SessionInit(nodes[i].session, nodes[i].m, configs[i]))
    }
    all: []^Node = nodes[:]
    testing.expect(t, PumpUntil(all, proc(nodes: []^Node) -> bool {
        return nodes[0].joined == 2 && nodes[1].connected && nodes[2].connected
    }))
    alice, pc, bob := nodes[0], nodes[1], nodes[2]
    message, ok := EmbedStart(alice.session, "pc", "haiku", p2p.LinkNow())
    testing.expect(t, ok, message)
    testing.expect(t, Until(all, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.borrow == .ACTIVE
    }))
    message, ok = EmbedStart(bob.session, "pc", "", p2p.LinkNow())
    testing.expect(t, ok, message)
    testing.expect(t, Until(all, proc(nodes: []^Node) -> bool {
        return nodes[2].session.embed.borrow == .ACTIVE
    }))

    // alice prompts bob's session: it runs on bob's computer as bob's prompt, and alice watches
    member, rest, found := AskHandle(alice.session, "@bob-agent read:f.txt")
    testing.expect(t, found && rest == "read:f.txt" && member == MessengerFindMember(alice.m, "bob"))
    message, ok = AskSession(alice.session, member, rest)
    testing.expect(t, ok, message)
    testing.expect(t, Until(all, proc(nodes: []^Node) -> bool {
        return nodes[2].session.embed.turns == 1 && nodes[0].session.ask.sent[MessengerFindMember(nodes[0].m, "bob")] == 0
    }))
    testing.expect(t, NoteHas(bob, "ASKED: alice: read:f.txt"))                      // shown on bob's screen as a prompt
    testing.expect(t, NoteHasWrapped(bob, "door read: 1\tbob file"))                 // bob's folder
    testing.expect(t, NoteHasWrapped(alice, "bob-agent works on your prompt"))
    testing.expect(t, NoteHasWrapped(alice, "door read: 1\tbob file"))               // alice sees the answer of the agent, as a viewer
    testing.expect(t, !NoteHasWrapped(alice, "alice file"))
    testing.expect(t, !alice.session.share.viewing[0] && bob.session.ask.current == 0)

    // pc borrows nothing and has no session: still may prompt the session of alice; a second prompt waits behind the first
    first, _, _ := AskHandle(pc.session, "@alice-agent think:400")
    message, ok = AskSession(pc.session, first, "think:400")
    testing.expect(t, ok, message)
    Pump(all, 150)
    message, ok = AskSession(pc.session, first, "read:f.txt")
    testing.expect(t, ok, message)
    testing.expect(t, Until(all, proc(nodes: []^Node) -> bool {
        return nodes[1].session.ask.sent[MessengerFindMember(nodes[1].m, "alice")] == 0
    }))
    testing.expect(t, NoteHas(pc, "1 prompt ahead of yours"))
    testing.expect(t, NoteHasWrapped(pc, "alice (running)") || NoteHasWrapped(pc, "pc (running)"))     // the holder of the place is named
    testing.expect(t, NoteHas(alice, "ASKED: pc: think:400") && NoteHas(alice, "ASKED: pc: read:f.txt"))
    testing.expect(t, NoteHasWrapped(pc, "door read: 1\talice file"))

    // with the setting off a prompt is refused, and the writer is told
    bob.session.config.prompts_open = false
    message, ok = AskSession(alice.session, member, "read:f.txt")
    testing.expect(t, ok, message)
    testing.expect(t, Until(all, proc(nodes: []^Node) -> bool {
        return NoteHasWrapped(nodes[0], "does not take prompts from others")
    }))
    testing.expect_value(t, bob.session.ask.count, 0)
    _, _, found = AskHandle(alice.session, "@nobody-agent hi")
    testing.expect(t, !found)
    _, _, found = AskHandle(alice.session, "@alice-agent hi")
    testing.expect(t, !found)                                                         // the own name is not a session to prompt
}

// The session that is prompted has an agent of its own: the agent gets `[shared alice] ...`, the writer sees the answer and that it works, and
// a prompt that comes while it works waits behind it.
@(test)
AskOwnAgentTest :: proc(t: ^testing.T) {
    pair: EmbedPair
    defer EmbedPairClose(&pair)
    if !EmbedPairOpen(t, &pair, "askown", {watch = true}, {watch = true, prompts_open = true}) {
        return
    }
    nodes: []^Node = pair.nodes[:]
    alice, owner: ^Node = pair.nodes[0], pair.nodes[1]       // alice writes, "pc" has the agent
    message, ok := SessionSpawn(owner.session, "", p2p.LinkNow())
    testing.expect(t, ok, message)
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[1].session.intro_done && !AgentBusy(&nodes[1].session.agent)
    }))
    member, rest, found := AskHandle(alice.session, "@pc-agent hang")
    testing.expect(t, found && rest == "hang")
    message, ok = AskSession(alice.session, member, rest)
    testing.expect(t, ok, message)
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.share.working && nodes[0].session.thought_length > 0
    }))
    testing.expect_value(t, string(alice.session.thought[:alice.session.thought_length]), "pondering")
    testing.expect(t, NoteHas(owner, "ASKED: alice: hang"))
    message, ok = AskSession(alice.session, member, "second one")
    testing.expect(t, ok, message)
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return NoteHas(nodes[0], "1 prompt ahead of yours")
    }))
    testing.expect(t, SessionInterrupt(owner.session))                      // the person of the session stops the first one
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return NoteHasWrapped(nodes[0], "echo: [shared alice] second one") && !AgentBusy(&nodes[1].session.agent) && nodes[0].session.ask.sent[MessengerFindMember(nodes[0].m, "pc")] == 0
    }))
    testing.expect(t, NoteHas(alice, AGENT_INTERRUPTED))
    testing.expect(t, !alice.session.share.working)
}
