#+build !js
// An agent of another device that works HERE, as if it ran in this terminal. Two sides:
//   - the person (`--embed pc`): what they type goes to the agent on pc, its answers come back, and its tools act on THIS device: run a
//     command, read, write and change a file, in this folder and with this person's rights;
//   - the lender (`--lend alice`, or a yes to the request): runs the Claude Code process, on their account. It has none of its own tools,
//     so it cannot touch the lender's device, only ask the borrower's.
// What bounds it is on the side of the device that is worked on, because the other side may be a modified program: only the member that was
// asked may send a tool call, only while the session lasts, and the person's `EmbedAllow` says which calls need their yes. The lender sees
// everything the agent reads here: that is inherent, an agent cannot work on text it does not see.
// The owner password (`--owner-password`, optional) is a second secret besides the channel's: a device that has one gives neither an agent
// nor remote control to a member before they proved they know it (a challenge and a keyed hash, so it never travels).
//
// On the wire: `.EMBED` frames, a message of up to EMBED_MAX bytes in pieces. Fields of a message are separated by NUL.
package ai_messaging

import "base:runtime"
import "core:crypto"
import "core:crypto/argon2id"
import "core:crypto/hmac"
import "core:encoding/hex"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
@(require) import "core:sync"                  // only the Windows branch of the link test
import "core:testing"
import p2p "../peer_to_peer"

EMBED_MAX :: 16 * 1024                   // one message: a tool call or its result
EMBED_QUEUE :: 3 * EMBED_MAX             // messages waiting to leave
EMBED_PIECES_PER_UPDATE :: 8             // the receiver keeps 64 events: a message must not fill them at once
EMBED_OUTPUT_MAX :: 14000                // bytes of a tool result
EMBED_FILE_MAX :: 4 * 1024 * 1024        // a larger file is not read or edited
EMBED_APPROVAL_MS :: 10 * 60 * 1000      // an unanswered question about a tool call is a no
EMBED_SHELL_MS :: 120000                 // a command of the agent is stopped after this long (--remote-timeout changes it)
EMBED_NAMES :: 8
NONCE_SIZE :: 16

EmbedType :: enum u8 {
    NONE,
    CHALLENGE,                           // a device to a member: prove the owner password (a nonce)
    PROOF,
    BEGIN,                               // the person: model, system, shell, folder, their instructions, their environment
    ACCEPT,                              // the lender: the agent runs
    REFUSE,                              // the lender: why not
    LINE,                                // the person types
    REPLY,                               // the agent answers
    JOB,                                 // a tool call of the agent: tool and arguments (`job` numbers it)
    RESULT,                              // its result (`job`)
    DONE,                                // the turn is over (`job` 1: it failed, the text says why)
    END,                                 // either side: the session is over, and why
    PARTIAL,                             // the lender: a fragment of the answer that is being written (new types go at the end)
    BUILD,                               // either side, before BEGIN and ACCEPT: BuildId, so that a difference can be said
    WATCH,                               // the person's side, before BEGIN: a screen shows what the agent does, send STATUS
    STATUS,                              // the lender, only after WATCH: "<AgentActivity> <thinking tokens>" of the turn in progress
    THOUGHT,                             // the lender, only after WATCH: a fragment of the summary of its thinking
    INTERRUPT,                           // the person's side: stop the turn in progress
    SHARE_OFFER,                         // share.odin: the person of an agent to a member: you may join it
    SHARE_JOIN,                          // a member asks to see the agent
    SHARE_JOINED,                        // they do (the text is its model, empty when none runs)
    SHARE_SHOW,                          // to a viewer: something of the agent (`job` is the SessionOutKind)
    SHARE_SAY,                           // a viewer types to the agent
    SHARE_END,                           // either side: the view is over, and why
    SHARE_STATUS,                        // to a viewer with a screen: "<working 0|1> <AgentActivity> <thinking tokens>"
    SHARE_THOUGHT,                       // to a viewer with a screen: a fragment of the summary of the thinking
    SHARE_STOP,                          // a viewer stops the turn in progress
    NOTICE,                              // the lender to a borrower: a line for the person (your prompt waits, the agent works elsewhere now)
    PROMPT,                              // the lender to a borrower: somebody else's prompt runs in your session ("name\x00text"): shown as a prompt
    DEVICE,                              // a borrower to the lender: the device its next turns work on (a member's name, empty: its own)
    ASK,                                 // ask.odin, member to member: a prompt for your session (`job` 1: the writer has a screen)
    ASK_END,                             // the session to the writer: their prompt's turn is over (`job` 0), or it did not run, and why (`job` 1)
}

EmbedAllow :: enum {
    ASK,                                 // reading in the folder is free, everything else waits for a yes
    READ,                                // reading in the folder, nothing else at all
    EDIT,                                // reading and changing files in the folder is free; commands and other places wait for a yes
    ALL,                                 // no questions
}

// What the person lets a borrowed agent reach on this device, apart from what is asked (`EmbedAllow`).
EmbedScope :: enum {
    DEFAULT,                             // the folder is free as `EmbedAllow` says, other places are asked
    NONE,                                // nothing: no agent works on this device
    FOLDER,                              // only inside the folder: everything outside is refused
    FULL,                                // the whole device counts as the folder
}

EMBED_TURNS :: 8                         // lines of borrowers that wait for the agent (one turn runs at a time)
EMBED_GUEST_DESC :: 160

// A member that borrows the lent agent: where its tools act, as it said when it asked.
EmbedGuest :: struct {
    active: bool,
    watched: bool,                       // it shows what the agent does (WATCH)
    target: u8,                          // member + 1 whose device its turns work on, 0: its own (DEVICE)
    desc: [EMBED_GUEST_DESC]byte,        // "Linux, sh, /home/bob/project"
    desc_length: int,
}

// A line that waits for its turn.
EmbedTurn :: struct {
    member: u8,                          // whose session runs it
    text: string,                        // allocated
    sender: u8,                          // who wrote it (the member itself, or somebody who prompts its session)
}

BorrowState :: enum {
    NONE,
    WAITING,                             // the member is not here yet
    ASKED,
    ACTIVE,
}

LendState :: enum {
    NONE,
    ASKING,                              // waiting for the lender's yes
    CHALLENGED,                          // waiting for the owner password proof
    ACTIVE,
}

ShellJob :: struct {
    active: bool,
    id: u32,
    tree: ShellTree,                     // the shell and what it starts (tree_*.odin)
    started_ms: i64,
}

EmbedCall :: struct {
    active: bool,
    id: u32,
    since_ms: i64,
    data: [EMBED_MAX]byte,
    length: int,
}

Embed :: struct {
    // the person's side
    borrow: BorrowState,
    host: u8,                            // the lender
    host_name: [NAME_MAX]byte,
    host_name_length: int,
    model: [AGENT_MODEL_MAX]byte,
    model_length: int,
    allow: EmbedAllow,
    scope: EmbedScope,
    device_target: [NAME_MAX]byte,       // the member whose device the prompts of this one work on, as asked
    device_target_length: int,
    folder: string,                      // what "in the folder" means, absolute (allocated)
    working: bool,                       // a line is being answered
    turns: int,                          // turns finished in this session
    usage: Usage,                        // tokens of those turns, as the lender's agent counted them
    cost: f64,                           // and their price in US dollars
    failed: bool,                        // the last turn failed, or the session did not happen
    ended: bool,                         // a session that was asked for is over (a one shot program ends then)
    activity: AgentActivity,             // what the borrowed agent does, as it last said (STATUS)
    thinking_tokens: i64,
    question: EmbedCall,                 // a tool call that waits for the person
    shell: ShellJob,
    look: LookJob,                       // a list or search running on its thread (search.odin)
    // the lender's side
    lend: LendState,
    sender: u8,                          // who wrote the line of the running turn (the speaker, or another member)
    guest: u8,                           // the borrower whose line the agent works on now (the speaker); before the start, the one who asked
    guests: [MAX_MEMBERS]EmbedGuest,     // everybody who borrows it
    target: u8,                          // the member whose device the tool calls of this turn go to
    waiting: [EMBED_TURNS]EmbedTurn,
    waiting_count: int,
    join: LendState,                     // another member asks to borrow the agent that is lent already (ASKING, CHALLENGED)
    joiner: u8,
    join_request: string,                // its BEGIN (allocated)
    join_since_ms: i64,
    lend_since_ms: i64,
    request: [EMBED_MAX]byte,            // the BEGIN that waits
    request_length: int,
    names: [EMBED_NAMES][NAME_MAX]byte,  // members that are lent an agent without a question
    name_lengths: [EMBED_NAMES]int,
    name_count: int,
    watched: bool,                       // the borrower shows what the agent does (WATCH)
    watch_from: int,                     // who sent WATCH and has no agent yet: member + 1, 0 nobody
    status_activity: AgentActivity,      // what it was told last, and when
    status_tokens: i64,
    status_ms: i64,
    stream_broken: bool,                 // a fragment of the text being written did not fit in the queue
    peer_build: [32]byte,                // the build of the other side, as it said (BUILD)
    peer_build_length: int,
    peer_build_from: u8,
    held: bool,                          // a tool call of the agent waits for its result
    held_socket: net.TCP_Socket,
    held_since_ms: i64,
    next_job: u32,
    // the owner password
    has_key: bool,
    key: [32]byte,
    nonce: [MAX_MEMBERS][NONCE_SIZE]byte,
    challenged: [MAX_MEMBERS]bool,
    proved: [MAX_MEMBERS]bool,
    devices: [EMBED_NAMES][NAME_MAX]byte,   // devices that may ask this member for the proof (`--control`)
    device_lengths: [EMBED_NAMES]int,
    device_count: int,
    // messages out ([type u8][to u8][job u32][length u32][bytes]) and the one coming in
    out: [EMBED_QUEUE]byte,
    out_length: int,
    out_sent: int,                       // bytes of the first message that left
    in_data: [EMBED_MAX]byte,
    in_length: int,
}

// ---------------------------------------------------------------------------------------------------------------- setting up

EmbedAllowFromText :: proc(text: string) -> (allow: EmbedAllow, ok: bool) {
    switch strings.to_lower(strings.trim_space(text), context.temp_allocator) {
    case "ask":
        return .ASK, true
    case "read":
        return .READ, true
    case "edit":
        return .EDIT, true
    case "all":
        return .ALL, true
    }
    return
}

EmbedAllowText :: proc(allow: EmbedAllow) -> string {
    switch allow {
    case .ASK:
        return "ask (reading in the folder is free, everything else asks you)"
    case .READ:
        return "read (reading in the folder, nothing else)"
    case .EDIT:
        return "edit (files in the folder are free, commands and other places ask you)"
    case .ALL:
        return "all (no questions: it does anything you could do)"
    }
    return ""
}

// The key of the owner password. Slow on purpose: the channel's host sees the challenge and the proof and could try passwords against them.
EmbedOwnerKey :: proc(channel: string, password: string) -> (key: [32]byte, ok: bool) {
    salt: [128]byte
    length: int = copy(salt[:], "amsg-owner-v1:")
    length += copy(salt[length:], channel)
    parameters: argon2id.Parameters = argon2id.PARAMS_OWASP
    ok = argon2id.derive(&parameters, transmute([]byte)password, salt[:length], key[:], allocator = runtime.heap_allocator()) == nil
    return
}

// The proof of one challenge, bound to who asks and who answers: an answer cannot be carried to another pair.
EmbedProofOf :: proc(key: [32]byte, nonce: []byte, member: string, device: string) -> (proof: [32]byte) {
    key := key
    message: [NONCE_SIZE + 2 * NAME_MAX + 2]byte
    length: int = copy(message[:], nonce)
    length += copy(message[length:], strings.to_lower(member, context.temp_allocator))
    length += 1
    length += copy(message[length:], strings.to_lower(device, context.temp_allocator))
    hmac.sum(.SHA256, proof[:], message[:length], key[:])
    return
}

@(private)
EmbedNameAdd :: proc(names: ^[EMBED_NAMES][NAME_MAX]byte, lengths: ^[EMBED_NAMES]int, count: ^int, list: string) {
    for part in strings.split(list, ",", context.temp_allocator) {
        name: string = strings.trim_space(part)
        if name != "" && count^ < EMBED_NAMES {
            lengths[count^] = copy(names[count^][:], name)
            count^ += 1
        }
    }
}

// The members that are lent an agent without a question, comma separated (temp memory), and a replacement while running.
EmbedLendNames :: proc(s: ^Session) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    for i in 0 ..< s.embed.name_count {
        if i > 0 {
            strings.write_string(&out, ", ")
        }
        strings.write_string(&out, string(s.embed.names[i][:s.embed.name_lengths[i]]))
    }
    return strings.to_string(out)
}

EmbedLendNamesSet :: proc(s: ^Session, list: string) {
    s.embed.name_count = 0
    EmbedNameAdd(&s.embed.names, &s.embed.name_lengths, &s.embed.name_count, list)
}

@(private)
EmbedNameIn :: proc(names: ^[EMBED_NAMES][NAME_MAX]byte, lengths: ^[EMBED_NAMES]int, count: int, name: string) -> bool {
    for i in 0 ..< count {
        if strings.equal_fold(string(names[i][:lengths[i]]), name) {
            return true
        }
    }
    return false
}

EmbedInit :: proc(s: ^Session, lend_names: string, control_names: string, owner_password: string, allow: EmbedAllow) {
    e: ^Embed = &s.embed
    e.allow = allow
    e.scope = s.config.embed_scope
    if e.scope == .FOLDER && allow == .ALL {
        e.allow = .ASK
    }
    EmbedNameAdd(&e.names, &e.name_lengths, &e.name_count, lend_names)
    EmbedNameAdd(&e.devices, &e.device_lengths, &e.device_count, control_names)
    if owner_password != "" {
        e.key, e.has_key = EmbedOwnerKey(s.m.config.channel, owner_password)
    }
}

EmbedShutdown :: proc(s: ^Session, now_ms: i64) {
    EmbedStop(s, now_ms)
    EmbedLendEnd(s, "the program of the lender ended", now_ms)
    ShareShutdown(s, now_ms)
    EmbedFlush(s, now_ms)
    delete(s.embed.folder)
    s.embed.folder = ""
}

// ---------------------------------------------------------------------------------------------------------------- messages

// A message for a member. False: it does not fit in the queue (the caller says so; nothing partial is sent).
@(private)
EmbedPost :: proc(s: ^Session, to: u8, type: EmbedType, job: u32, text: string) -> bool {
    e: ^Embed = &s.embed
    data: string = text[:min(len(text), EMBED_MAX)]
    if e.out_length + 10 + len(data) > len(e.out) {
        return false
    }
    header: []byte = e.out[e.out_length:]
    header[0] = u8(type)
    header[1] = to
    for i in 0 ..< 4 {
        header[2 + i] = u8(job >> uint(8 * i))
        header[6 + i] = u8(u32(len(data)) >> uint(8 * i))
    }
    copy(header[10:], data)
    e.out_length += 10 + len(data)
    return true
}

// Sends what waits, as far as the link takes it.
EmbedFlush :: proc(s: ^Session, now_ms: i64) {
    e: ^Embed = &s.embed
    for _ in 0 ..< EMBED_PIECES_PER_UPDATE {
        if e.out_length == 0 {
            return
        }
        job, length: u32
        for i in 0 ..< 4 {
            job |= u32(e.out[2 + i]) << uint(8 * i)
            length |= u32(e.out[6 + i]) << uint(8 * i)
        }
        to: u8 = e.out[1]
        piece: int = min(int(length) - e.out_sent, EMBED_PIECE)
        data: []byte = e.out[10 + e.out_sent:][:piece]
        gone: bool = int(to) >= MAX_MEMBERS || MessengerName(s.m, to) == ""
        if !gone && !MessengerSendEmbed(s.m, to, u8(e.out[0]), job, u32(length), u32(e.out_sent), data, now_ms) {
            return                       // the window is full: next time
        }
        e.out_sent += piece
        if gone || e.out_sent >= int(length) {
            total: int = 10 + int(length)
            copy(e.out[:], e.out[total:e.out_length])
            e.out_length -= total
            e.out_sent = 0
        }
    }
}

// A piece arrived. Pieces of one message arrive in order; a message with a hole (events were lost) is dropped as a whole.
EmbedOnEvent :: proc(s: ^Session, event: ^Event, now_ms: i64) {
    e: ^Embed = &s.embed
    if int(event.member) >= MAX_MEMBERS || event.member == MessengerSelf(s.m) {
        return
    }
    piece: string = EventText(event)
    if event.offset == 0 {
        e.in_length = 0
    }
    if int(event.offset) != e.in_length || event.size > EMBED_MAX || e.in_length + len(piece) > int(event.size) {
        e.in_length = 0
        return
    }
    e.in_length += copy(e.in_data[e.in_length:], piece)
    if e.in_length < int(event.size) {
        return
    }
    message: string = string(e.in_data[:e.in_length])
    e.in_length = 0
    EmbedMessage(s, event.member, EmbedType(event.embed_type), event.job, message, now_ms)
}

@(private)
EmbedMessage :: proc(s: ^Session, from: u8, type: EmbedType, job: u32, message: string, now_ms: i64) {
    e: ^Embed = &s.embed
    borrowed: bool = (e.borrow == .ASKED || e.borrow == .ACTIVE) && from == e.host
    lent: bool = e.lend == .ACTIVE && int(from) < MAX_MEMBERS && e.guests[from].active
    switch type {
    case .NONE:
    case .SHARE_OFFER, .SHARE_JOIN, .SHARE_JOINED, .SHARE_SHOW, .SHARE_SAY, .SHARE_END, .SHARE_STATUS, .SHARE_THOUGHT, .SHARE_STOP:
        ShareMessage(s, from, type, job, message)
    case .ASK, .ASK_END:
        AskMessage(s, from, type, job, message, now_ms)
    case .BUILD:
        e.peer_build_from = from
        e.peer_build_length = copy(e.peer_build[:], RemoteCleanLine(message))
    case .CHALLENGE:
        EmbedAnswerChallenge(s, from, message)
    case .PROOF:
        EmbedCheckProof(s, from, message, now_ms)
    case .BEGIN:
        EmbedLendRequest(s, from, message, now_ms)
    case .ACCEPT:
        if borrowed && e.borrow == .ASKED {
            e.borrow = .ACTIVE
            EmbedCompareBuild(s, from)
            SessionNote(s, .NOTE, fmt.tprintf("the agent of %s works here now (%s). %s", MessengerName(s.m, from), RemoteClean(message), EmbedAllowText(e.allow)))
        }
    case .REFUSE:
        if borrowed {
            e.failed = true
            EmbedBorrowOver(s)
            SessionNote(s, .INFO, fmt.tprintf("%s does not give you an agent: %s", MessengerName(s.m, from), RemoteClean(message)))
        }
    case .LINE:
        if lent {
            EmbedLendLine(s, from, message, now_ms)
        }
    case .DEVICE:
        if lent {
            EmbedGuestTarget(s, from, message)
        }
    case .PROMPT:
        if borrowed {
            who, _, text := strings.partition(message, "\x00")
            SessionNote(s, .ASKED, fmt.tprintf("%s: %s", RemoteCleanLine(who), RemoteClean(text)))     // as a typed prompt is shown, the agent works on it here
        }
    case .NOTICE:
        if borrowed {
            SessionNote(s, .INFO, RemoteCleanLine(message))
        }
    case .REPLY:
        if borrowed {
            s.thought_length = 0
            SessionNote(s, .WRITTEN if job == 1 else .REPLY, RemoteClean(message))
            ShareShow(s, .WRITTEN if job == 1 else .REPLY, RemoteClean(message))     // whoever prompted this session sees it too (ask.odin)
        }
    case .PARTIAL:
        if borrowed {
            s.thought_length = 0
            SessionNote(s, .PARTIAL, RemoteClean(message))
            ShareShow(s, .PARTIAL, RemoteClean(message))
        }
    case .WATCH:
        e.watch_from = int(from) + 1                     // known when the agent starts: that decides if it sends its thoughts
    case .THOUGHT:
        if borrowed {
            SessionThought(s, RemoteClean(message))
            ShareThought(s, RemoteClean(message))
        }
    case .INTERRUPT:
        if lent {
            EmbedLendInterrupt(s, from, now_ms)
        }
    case .STATUS:
        if borrowed {
            activity, _, tokens := strings.partition(message, " ")
            number, _ := strconv.parse_int(activity)
            if number >= 0 && number <= int(max(AgentActivity)) {
                e.activity = AgentActivity(number)
                e.thinking_tokens, _ = strconv.parse_i64(tokens)
            }
        }
    case .JOB:
        if borrowed && e.borrow == .ACTIVE {
            s.thought_length = 0
            EmbedOnJob(s, job, message, now_ms)
        }
    case .RESULT:
        if lent && e.held && job == e.next_job && from == e.target {
            EmbedAnswerTool(s, message if message != "" else "error: an empty answer")
        }
    case .DONE:
        if borrowed {
            e.working = false
            e.activity, e.thinking_tokens = .THINKING, 0
            e.turns += 1
            e.failed = job == 1
            s.thought_length = 0
            text: string = message
            if at := strings.index_byte(message, 0); at >= 0 {
                // "input output cache_read cache_write cost" after the text
                text = message[:at]
                fields: []string = strings.split(message[at + 1:], " ", context.temp_allocator)
                if len(fields) >= 5 {
                    turn: Usage
                    turn.input, _ = strconv.parse_i64(fields[0])
                    turn.output, _ = strconv.parse_i64(fields[1])
                    turn.cache_read, _ = strconv.parse_i64(fields[2])
                    turn.cache_write, _ = strconv.parse_i64(fields[3])
                    cost, _ := strconv.parse_f64(fields[4])
                    UsageAdd(&e.usage, turn)
                    e.cost += cost
                }
            }
            if job == 1 {
                SessionNote(s, .INFO, fmt.tprintf("the agent could not finish: %s", RemoteClean(text)))
                ShareShow(s, .INFO, fmt.tprintf("the agent could not finish: %s", RemoteClean(text)))
            } else if job == 2 {
                SessionNote(s, .INTERRUPTED, AGENT_INTERRUPTED)
                ShareShow(s, .INTERRUPTED, AGENT_INTERRUPTED)
            }
            AskTurnEnd(s, job == 1)
        }
    case .END:
        if borrowed {
            e.failed = e.failed || e.working || e.turns == 0
            EmbedBorrowOver(s)
            SessionNote(s, .INFO, fmt.tprintf("the agent of %s is gone: %s", MessengerName(s.m, from), RemoteClean(message)))
        } else if lent {
            SessionNote(s, .INFO, fmt.tprintf("%s ended the session with your agent", MessengerName(s.m, from)))
            EmbedGuestDrop(s, from, now_ms)
        } else if e.lend != .NONE && e.lend != .ACTIVE && from == e.guest {
            SessionNote(s, .INFO, fmt.tprintf("%s ended the session with your agent", MessengerName(s.m, from)))
            EmbedLendOver(s, now_ms)
        } else if e.join != .NONE && from == e.joiner {
            EmbedJoinClear(s)
        }
    }
}

// ---------------------------------------------------------------------------------------------------------------- the owner password

// Asks `member` to prove the owner password.
EmbedChallenge :: proc(s: ^Session, member: u8) {
    e: ^Embed = &s.embed
    crypto.rand_bytes(e.nonce[member][:])
    e.challenged[member] = true
    text: string = string(hex.encode(e.nonce[member][:], context.temp_allocator))
    EmbedPost(s, member, .CHALLENGE, 0, text)
}

// Only a device the person named gets an answer: an answer to anybody would let a stranger collect one to try passwords against.
@(private)
EmbedAnswerChallenge :: proc(s: ^Session, from: u8, message: string) {
    e: ^Embed = &s.embed
    device: string = MessengerName(s.m, from)
    expected: bool = (e.borrow == .ASKED && from == e.host) || EmbedNameIn(&e.devices, &e.device_lengths, e.device_count, device)
    if !expected {
        SessionNote(s, .INFO, fmt.tprintf("%s asks for your owner password and you did not name them (--control %s): not answered", device, device))
        return
    }
    nonce, error := hex.decode(transmute([]byte)message, context.temp_allocator)
    if !e.has_key || error != nil || len(nonce) != NONCE_SIZE {
        SessionNote(s, .INFO, fmt.tprintf("%s asks for the owner password: start with --owner-password (or AMSG_OWNER_PASSWORD)", device))
        if e.borrow == .ASKED && from == e.host {
            e.failed = true
            EmbedPost(s, from, .END, 0, "no owner password")
            EmbedBorrowOver(s)
        }
        return
    }
    proof: [32]byte = EmbedProofOf(e.key, nonce, MessengerName(s.m, MessengerSelf(s.m)), device)
    EmbedPost(s, from, .PROOF, 0, string(hex.encode(proof[:], context.temp_allocator)))
}

@(private)
EmbedCheckProof :: proc(s: ^Session, from: u8, message: string, now_ms: i64) {
    e: ^Embed = &s.embed
    if !e.has_key || !e.challenged[from] {
        return
    }
    e.challenged[from] = false                       // a nonce is answered once
    name: string = MessengerName(s.m, from)
    expected: [32]byte = EmbedProofOf(e.key, e.nonce[from][:], name, MessengerName(s.m, MessengerSelf(s.m)))
    got, error := hex.decode(transmute([]byte)message, context.temp_allocator)
    if error != nil || len(got) != len(expected) || crypto.compare_constant_time(got, expected[:]) != 1 {
        SessionNote(s, .INFO, fmt.tprintf("%s does not know the owner password: nothing was given to them", name))
        if e.lend == .CHALLENGED && e.guest == from {
            EmbedPost(s, from, .REFUSE, 0, "wrong owner password")
            e.lend = .NONE
        }
        if e.join == .CHALLENGED && e.joiner == from {
            EmbedPost(s, from, .REFUSE, 0, "wrong owner password")
            EmbedJoinClear(s)
        }
        ShareOnProof(s, from, false)
        return
    }
    e.proved[from] = true
    ShareOnProof(s, from, true)
    if RemoteNameListed(s, name) {
        RemoteGrantListed(s, from, name, now_ms)
    }
    if e.lend == .CHALLENGED && e.guest == from {
        EmbedLendDecide(s, now_ms)
    }
    if e.join == .CHALLENGED && e.joiner == from {
        EmbedJoinDecide(s, now_ms)
    }
}

// ---------------------------------------------------------------------------------------------------------------- the person's side

// `--embed NAME [model]`: that member's agent works here, as soon as they are in the channel.
EmbedStart :: proc(s: ^Session, name: string, model: string, now_ms: i64) -> (message: string, ok: bool) {
    e: ^Embed = &s.embed
    wanted: string = strings.trim_space(name)
    if wanted == "" || len(wanted) > NAME_MAX {
        return "usage: --embed <member> [model]", false
    }
    if e.borrow != .NONE {
        return "an agent of another device is asked for already (--dismiss ends it)", false
    }
    if AgentRunning(&s.agent) || e.lend != .NONE {
        return "you have an agent of your own running (--dismiss first)", false
    }
    if s.share.view != .NONE {
        return "you are joined to the agent of another member (--dismiss first)", false
    }
    if !AgentModelValid(model) || strings.has_prefix(model, "-") {
        return "that is not a model name", false
    }
    if e.folder == "" {
        folder, error := os.get_absolute_path(s.config.embed_dir if s.config.embed_dir != "" else ".", context.temp_allocator)
        if error != nil || !os.is_dir(folder) {
            return "the folder to work in does not exist", false
        }
        e.folder = strings.clone(folder)
    }
    e.host_name_length = copy(e.host_name[:], wanted)
    e.model_length = copy(e.model[:], model)
    e.borrow = .WAITING
    e.working, e.failed, e.ended, e.turns = false, false, false, 0
    member: u8 = SessionMemberOf(s, wanted)
    if member == UNKNOWN_ID {
        return fmt.tprintf("waiting for %s to join, to ask for an agent that works in %s", wanted, e.folder), true
    }
    EmbedAsk(s, member)
    return fmt.tprintf("asking %s for an agent that works in %s", wanted, e.folder), true
}

@(private)
EmbedAsk :: proc(s: ^Session, member: u8) {
    e: ^Embed = &s.embed
    e.host = member
    e.borrow = .ASKED
    system: string = "Windows" if ODIN_OS == .Windows else ("macOS" if ODIN_OS == .Darwin else "Linux")
    shell: string = "cmd.exe (a batch script)" if ODIN_OS == .Windows else "sh"
    name: string = MessengerName(s.m, MessengerSelf(s.m))
    instructions: string = PromptExpand(&s.prompts, .EMBED, name, s.m.config.channel, "")
    request: string = strings.join({string(e.model[:e.model_length]), system, shell, e.folder, instructions, EmbedEnvironment(e.folder)}, "\x00", context.temp_allocator)
    e.peer_build_length = 0
    EmbedPost(s, member, .BUILD, 0, BuildId())
    if s.config.watch {
        EmbedPost(s, member, .WATCH, 0, "")
    }
    EmbedPost(s, member, .BEGIN, 0, request)
}

// Ends the session with the other device's agent. False: there is none.
EmbedStop :: proc(s: ^Session, now_ms: i64) -> bool {
    e: ^Embed = &s.embed
    if e.borrow == .NONE {
        return false
    }
    if e.borrow != .WAITING {
        EmbedPost(s, e.host, .END, 0, "dismissed")
        EmbedFlush(s, now_ms)
    }
    EmbedBorrowOver(s)
    return true
}

@(private)
EmbedBorrowOver :: proc(s: ^Session) {
    e: ^Embed = &s.embed
    EmbedShellKill(s)
    LookEnd(&e.look)
    e.question.active = false
    e.borrow = .NONE
    e.working = false
    e.ended = true
    AskAbort(s, "the agent of that session ended")
}

// A line typed by the person while the agent of the other device is theirs.
EmbedLine :: proc(s: ^Session, text: string) {
    e: ^Embed = &s.embed
    if e.borrow != .ACTIVE {
        SessionNote(s, .INFO, "the agent is not there yet: type it again in a moment")
        return
    }
    name: string = MessengerName(s.m, MessengerSelf(s.m))
    line: string = text if strings.has_prefix(text, "/") else SessionPrompted(s, text, name, .OWNER)
    if len(line) > EMBED_MAX || !EmbedPost(s, e.host, .LINE, 0, line) {
        SessionNote(s, .INFO, "not sent: too long, or too much is waiting to be sent")
        return
    }
    e.working = true
    e.activity, e.thinking_tokens = .THINKING, 0
    s.thought_length = 0
}

// ---------------------------------------------------------------------------------------------------------------- the tools, on the person's device

// `path` under `base`, both made absolute; false when it leads elsewhere (".." included). Links inside are not followed up.
PathInside :: proc(base_folder: string, path: string) -> (full: string, inside: bool) {
    base, base_error := os.get_absolute_path(base_folder, context.temp_allocator)
    if base_error != nil {
        // realpath on POSIX fails for a folder that is not there: judge by the lexical form, as for the file below
        cleaned_base, base_clean_error := os.clean_path(base_folder, context.temp_allocator)
        if base_clean_error != nil {
            return
        }
        base = cleaned_base
    }
    joined: string = path
    if !strings.has_prefix(path, "/") && !strings.has_prefix(path, "\\") && !(len(path) > 1 && path[1] == ':') {
        joined = fmt.tprintf("%s/%s", base, path)
    }
    absolute, error := os.get_absolute_path(joined, context.temp_allocator)
    if error != nil {
        // POSIX resolves a path through realpath, which fails for a file that is not there (yet); the lexical form is enough to judge it,
        // `..` is resolved by it and a link can only be inside the folder when the file exists, and then realpath above has seen it
        cleaned, clean_error := os.clean_path(joined, context.temp_allocator)
        if clean_error != nil {
            return
        }
        absolute = cleaned
    }
    inside_base, _ := strings.replace_all(base, "\\", "/", context.temp_allocator)
    inside_full, _ := strings.replace_all(absolute, "\\", "/", context.temp_allocator)
    inside_base = strings.trim_right(inside_base, "/")
    inside_full = strings.trim_right(inside_full, "/")
    when ODIN_OS == .Windows {
        // the file names of Windows do not care about case
        inside_base = strings.to_lower(inside_base, context.temp_allocator)
        inside_full = strings.to_lower(inside_full, context.temp_allocator)
    }
    // the folder itself is not a file in it, anything under it is
    return absolute, strings.has_prefix(inside_full, strings.concatenate({inside_base, "/"}, context.temp_allocator))
}

EmbedVerdict :: enum {
    RUN,
    ASK,
    REFUSE,
}

// What the person's setting says about one call. `inside`: the file is in the folder.
EmbedJudge :: proc(allow: EmbedAllow, tool: string, inside: bool) -> EmbedVerdict {
    reading: bool = tool == "read" || tool == "list" || tool == "search"
    changing: bool = tool == "write" || tool == "edit"
    switch allow {
    case .ALL:
        return .RUN
    case .READ:
        return .RUN if reading && inside else .REFUSE
    case .ASK:
        return .RUN if reading && inside else .ASK
    case .EDIT:
        return .RUN if (reading || changing) && inside else .ASK
    }
    return .REFUSE
}

// Is `full` reached through a link below the folder? Such a path counts as outside: the link may lead anywhere. (Where the system resolves
// links itself, `PathInside` has seen it already; on Windows the path is only text.)
PathThroughLink :: proc(folder: string, path: string) -> bool {
    full, _ := PathInside(folder, path)
    base, error := os.get_absolute_path(folder, context.temp_allocator)
    if error != nil {
        return true
    }
    for len(full) > len(base) {
        info, stat_error := os.lstat(full, context.temp_allocator)
        if stat_error == nil && info.type == .Symlink {
            return true
        }
        slash: int = max(strings.last_index_byte(full, '/'), strings.last_index_byte(full, '\\'))
        if slash <= 0 {
            break
        }
        full = full[:slash]
    }
    return false
}

// The folder itself or something under it, and not through a link.
PathWithin :: proc(folder: string, path: string) -> (full: string, within: bool) {
    full, _ = PathInside(folder, path)
    _, within = PathInside(folder, fmt.tprintf("%s/x", full))
    return full, within && !PathThroughLink(folder, path)
}

@(private)
EmbedFields :: proc(message: string) -> (fields: [5]string, count: int) {
    rest: string = message
    for count < len(fields) {
        cut: int = strings.index_byte(rest, 0)
        if cut < 0 || count == len(fields) - 1 {
            fields[count] = rest
            count += 1
            return
        }
        fields[count] = rest[:cut]
        count += 1
        rest = rest[cut + 1:]
    }
    return
}

// One line that says what a call would do, safe to show.
@(private)
EmbedDescribe :: proc(message: string) -> string {
    fields, _ := EmbedFields(message)
    switch fields[0] {
    case "shell":
        return fmt.tprintf("run: %s", RemoteClean(fields[1]))
    case "read":
        return fmt.tprintf("read %s", RemoteClean(fields[1]))
    case "write":
        return fmt.tprintf("%s %s (%d bytes)", "append to" if fields[3] == "true" else "write", RemoteClean(fields[1]), len(fields[2]))
    case "edit":
        return fmt.tprintf("change %s", RemoteClean(fields[1]))
    case "list":
        return fmt.tprintf("list %s%s", RemoteClean(fields[1]), fmt.tprintf(" (%s)", RemoteClean(fields[2])) if fields[2] != "" else "")
    case "search":
        return fmt.tprintf("search %s for %s%s", RemoteClean(fields[1]), RemoteClean(fields[2]), fmt.tprintf(" (%s)", RemoteClean(fields[3])) if fields[3] != "" else "")
    }
    return "do something unknown"
}

@(private)
EmbedReply :: proc(s: ^Session, job: u32, text: string) {
    result: string = text
    if len(result) > EMBED_MAX {
        result = result[:EMBED_MAX]
    }
    SessionNote(s, .OUTPUT, ViewLines(text, "", VIEW_LINES))
    ShareShow(s, .OUTPUT, ViewLines(text, "", VIEW_LINES))
    EmbedPost(s, s.embed.host, .RESULT, job, result)
}

@(private)
EmbedOnJob :: proc(s: ^Session, job: u32, message: string, now_ms: i64) {
    e: ^Embed = &s.embed
    if e.question.active || e.shell.active || e.look.active {
        EmbedReply(s, job, "error: another call is still running")
        return
    }
    fields, count := EmbedFields(message)
    tool: string = fields[0]
    needed: int
    switch tool {
    case "shell", "read":
        needed = 2
    case "list":
        needed = 3
    case "write", "edit":
        needed = 4
    case "search":
        needed = 5
    }
    if needed == 0 || count < needed || fields[1] == "" || (tool == "search" && fields[2] == "") {
        EmbedReply(s, job, "error: not a tool call")
        return
    }
    _, inside := PathWithin(e.folder, fields[1])
    switch e.scope {
    case .NONE:
        SessionNote(s, .INFO, fmt.tprintf("refused, this device does not take an agent (--device): %s", EmbedDescribe(message)))
        EmbedReply(s, job, "error: refused: the person does not let an agent work on their device. Say so and stop.")
        return
    case .FOLDER:
        if tool != "shell" && !inside {
            SessionNote(s, .INFO, fmt.tprintf("refused, outside the folder (--device folder): %s", EmbedDescribe(message)))
            EmbedReply(s, job, "error: refused: the person only lets the agent work inside the working folder")
            return
        }
    case .FULL:
        inside = true
    case .DEFAULT:
    }
    judged: EmbedVerdict = EmbedJudge(e.allow, tool, inside)
    RulesUse(&s.rules, e.folder)
    {
        kind, subject := EmbedKind(e.folder, message)
        verdict: RuleVerdict = RulesJudge(&s.rules, e.folder, kind, subject)
        if tool != "shell" && kind != .CHANGE {
            // a file outside the folder, or one that is read: the path rules alone
            verdict = RulesJudgePath(&s.rules, e.folder, tool == "write" || tool == "edit", fields[1])
        }
        switch verdict {
        case .NONE:
        case .DENY:
            SessionNote(s, .INFO, fmt.tprintf("refused by your rule: %s", EmbedDescribe(message)))
            EmbedReply(s, job, "error: refused by a rule of the person (never): do not try it another way")
            return
        case .ASK:
            if judged == .RUN {
                judged = .ASK
            }
        case .ALLOW:
            if judged == .ASK {
                judged = .RUN
            }
        }
    }
    switch judged {
    case .RUN:
        EmbedExecute(s, job, message, now_ms)
    case .REFUSE:
        EmbedReply(s, job, "error: refused: the person only allows reading in the working folder")
    case .ASK:
        e.question = {active = true, id = job, since_ms = now_ms}
        e.question.length = copy(e.question.data[:], message)
        kind, subject := EmbedKind(e.folder, message)
        what: string = fmt.tprintf("%s%s", EmbedDescribe(message), " (outside the folder)" if tool != "shell" && !inside else "")
        if tool == "edit" {
            what = fmt.tprintf("%s\n%s", what, ViewChange(fields[2], fields[3]))
        } else if tool == "write" {
            what = fmt.tprintf("%s\n%s", what, ViewLines(fields[2], "+ ", VIEW_CHANGE))
        }
        if len(what) > PERMISSION_TEXT_MAX {
            what = fmt.tprintf("%s\n(NOT SHOWN: %d more bytes of it)", what[:PERMISSION_TEXT_MAX], len(what) - PERMISSION_TEXT_MAX)
        }
        RulesAsked(&s.rules, e.folder, kind, subject)
        SessionNote(s, .INFO, QuestionText(&s.rules, e.folder, kind, subject, what, s.config.compact))
    }
}

// Folder scope comes with the strictest gate: a command cannot be confined to a folder, so every one of them asks.
EmbedScopeFolder :: proc(e: ^Embed) {
    e.scope = .FOLDER
    e.allow = .ASK
}

EmbedScopeText :: proc(scope: EmbedScope, folder: string) -> string {
    switch scope {
    case .DEFAULT:
        return fmt.tprintf("default (the folder %s as the allow mode says, other places ask you)", folder if folder != "" else "of the start")
    case .NONE:
        return "none (no agent works on this device)"
    case .FOLDER:
        return fmt.tprintf("folder (only inside %s, anything outside is refused)", folder if folder != "" else "the folder of the start")
    case .FULL:
        return "full (the whole device counts as the folder)"
    }
    return ""
}

// `--device`: what a borrowed agent may reach here (none, folder [PATH], full, default), or which member's device your prompts work on (a name,
// "me" for your own). `target` is the member you chose, shown by a bare `--device`.
EmbedDeviceCommand :: proc(s: ^Session, text: string, now_ms: i64) -> string {
    e: ^Embed = &s.embed
    words: []string = strings.fields(text, context.temp_allocator)
    if len(words) == 0 {
        target: string = string(e.device_target[:e.device_target_length])
        return fmt.tprintf("this device: %s. Permission gate: %s. Your prompts work on: %s", EmbedScopeText(e.scope, e.folder), EmbedAllowText(e.allow), target if target != "" else "your own device")
    }
    word: string = strings.to_lower(words[0], context.temp_allocator)
    switch word {
    case "none", "default", "full":
        e.scope = .NONE if word == "none" else .DEFAULT if word == "default" else .FULL
        return fmt.tprintf("this device: %s", EmbedScopeText(e.scope, e.folder))
    case "folder":
        if len(words) > 1 {
            path: string = strings.trim_space(text[len(words[0]):])
            if e.borrow != .NONE {
                return "the agent was told its working folder when it started: --dismiss first, then choose another"
            }
            folder, error := os.get_absolute_path(path, context.temp_allocator)
            if error != nil || !os.is_dir(folder) {
                return "that folder does not exist"
            }
            delete(e.folder)
            e.folder = strings.clone(folder)
        }
        EmbedScopeFolder(e)
        return fmt.tprintf("this device: %s. Permission gate set to ask (--allow edit|read|all changes it)", EmbedScopeText(e.scope, e.folder))
    }
    // a member's device: only for a borrower, the lender keeps the line of everybody
    if e.borrow != .ACTIVE {
        return "you borrow no agent: --device NAME chooses whose device a borrowed agent works on (--device none|folder|full|default is for this device)"
    }
    name: string = "" if word == "me" || word == "self" else words[0]
    if len(name) > NAME_MAX || !EmbedPost(s, e.host, .DEVICE, 0, name) {
        return "not sent: too long, or too much is waiting to be sent"
    }
    e.device_target_length = copy(e.device_target[:], name)
    return fmt.tprintf("asked the agent to work on %s (it says if that works)", name if name != "" else "your own device")
}

// The person's answer to a question about a call. False: nothing was waiting.
EmbedAnswer :: proc(s: ^Session, accept: bool, now_ms: i64, reason: string = "") -> bool {
    e: ^Embed = &s.embed
    if !e.question.active {
        return false
    }
    e.question.active = false
    if accept {
        EmbedExecute(s, e.question.id, string(e.question.data[:e.question.length]), now_ms)
    } else {
        EmbedReply(s, e.question.id, "error: the person said no. Stop here and wait for what they say." if reason == "" else fmt.tprintf("error: the person said no: %s", reason))
        if reason == "" && e.borrow == .ACTIVE {
            SessionInterrupt(s)                          // as for your own agent (`SessionToolAnswer`)
        }
    }
    return true
}

// What the rules of rules.odin look at: the whole command, or the changed file when it is in the folder.
@(private)
EmbedKind :: proc(folder: string, message: string) -> (kind: QuestionKind, subject: string) {
    fields, _ := EmbedFields(message)
    switch fields[0] {
    case "shell":
        return .RUN, fields[1]
    case "write", "edit":
        if _, within := PathWithin(folder, fields[1]); within {
            return .CHANGE, fields[1]
        }
    }
    return .OTHER, ""
}

EmbedQuestion :: proc(s: ^Session) -> (kind: QuestionKind, subject: string) {
    return EmbedKind(s.embed.folder, string(s.embed.question.data[:s.embed.question.length]))
}

@(private)
EmbedExecute :: proc(s: ^Session, job: u32, message: string, now_ms: i64) {
    e: ^Embed = &s.embed
    fields, _ := EmbedFields(message)
    tool: string = fields[0]
    described: string = EmbedDescribe(message)
    change: string
    switch tool {
    case "edit":
        change = ViewChange(fields[2], fields[3])
    case "write":
        change = ViewLines(fields[2], "+ ", VIEW_CHANGE)
    }
    action: string = fmt.tprintf("agent: %s%s%s", described, "\n" if change != "" else "", change)
    SessionNote(s, .ACTION, action)
    ShareShow(s, .ACTION, action)
    LogRecord(&s.log, now_ms, "r", fmt.tprintf("%d", e.host), fmt.tprintf("%d", job), described)
    full, _ := PathInside(e.folder, fields[1])
    switch tool {
    case "shell":
        if reason := ShellStart(s, &e.shell, e.folder, "embed", fields[1], now_ms); reason != "" {
            EmbedReply(s, job, fmt.tprintf("error: %s", reason))
        }
        e.shell.id = job
    case "read":
        EmbedReply(s, job, EmbedRead(full, fields[2], fields[3]))
    case "write":
        EmbedReply(s, job, EmbedWrite(full, fields[2], fields[3] == "true"))
    case "edit":
        EmbedReply(s, job, EmbedEdit(full, fields[2], fields[3]))
    case "list":
        if !LookStart(&e.look, job, false, full, fields[1], "", fields[2], false) {
            EmbedReply(s, job, "error: cannot start the call (a path that long?)")
        }
    case "search":
        if !LookStart(&e.look, job, true, full, fields[1], fields[2], fields[3], fields[4] == "true") {
            EmbedReply(s, job, "error: cannot start the call (a path that long?)")
        }
    }
}

@(private)
EmbedLoad :: proc(full: string) -> (text: string, error: string) {
    info, stat_error := os.stat(full, context.temp_allocator)
    if stat_error != nil || info.type == .Directory {
        return "", "error: no such file"
    }
    if info.size > EMBED_FILE_MAX {
        return "", "error: the file is too large, use a command to look at parts of it"
    }
    data, read_error := os.read_entire_file(full, context.temp_allocator)
    if read_error != nil {
        return "", "error: cannot read the file"
    }
    return string(data), ""
}

// The lines of a file with their numbers, from line `offset` (1 based), up to `limit` lines or what fits.
EmbedRead :: proc(full: string, offset_text: string, limit_text: string) -> string {
    content, error := EmbedLoad(full)
    if error != "" {
        return error
    }
    offset, offset_ok := strconv.parse_int(offset_text)
    if !offset_ok || offset < 1 {
        offset = 1
    }
    limit, limit_ok := strconv.parse_int(limit_text)
    if !limit_ok || limit < 1 {
        limit = 1 << 30
    }
    builder: strings.Builder
    strings.builder_init(&builder, context.temp_allocator)
    number: int
    rest: string = content
    for line in strings.split_lines_iterator(&rest) {
        number += 1
        if number < offset {
            continue
        }
        text: string = line
        if len(text) > 2000 {
            text = text[:2000]
        }
        if number - offset >= limit || strings.builder_len(builder) + len(text) + 16 > EMBED_OUTPUT_MAX {
            fmt.sbprintf(&builder, "(cut: continue with offset %d)\n", number)
            break
        }
        fmt.sbprintf(&builder, "%d\t%s\n", number, text)
    }
    if strings.builder_len(builder) == 0 {
        return "(no lines there)"
    }
    return strings.to_string(builder)
}

EmbedWrite :: proc(full: string, content: string, append_to: bool) -> string {
    slash: int = max(strings.last_index_byte(full, '/'), strings.last_index_byte(full, '\\'))
    if slash > 0 && !os.exists(full[:slash]) && os.make_directory_all(full[:slash]) != nil {
        return "error: cannot make the folder of the file"
    }
    if !append_to {
        if os.write_entire_file(full, content) != nil {
            return "error: cannot write the file"
        }
        return fmt.tprintf("wrote %d bytes", len(content))
    }
    file, open_error := os.open(full, {.Write, .Create, .Append}, {.Read_User, .Write_User})
    if open_error != nil {
        return "error: cannot open the file"
    }
    defer os.close(file)
    if _, write_error := os.write(file, transmute([]byte)content); write_error != nil {
        return "error: cannot write the file"
    }
    return fmt.tprintf("appended %d bytes", len(content))
}

// Replaces the one place of `old` by `new`. A file with Windows line ends takes text written with plain ones.
EmbedEdit :: proc(full: string, old: string, new: string) -> string {
    content, error := EmbedLoad(full)
    if error != "" {
        return error
    }
    from, to: string = old, new
    if strings.contains(content, "\r\n") && !strings.contains(from, "\r\n") {
        from, _ = strings.replace_all(from, "\n", "\r\n", context.temp_allocator)
        to, _ = strings.replace_all(to, "\n", "\r\n", context.temp_allocator)
    }
    count: int = strings.count(content, from) if from != "" else 0
    if count == 0 {
        return "error: the old text is not in the file"
    }
    if count > 1 {
        return fmt.tprintf("error: the old text is in the file %d times: give more of its surroundings", count)
    }
    changed, _ := strings.replace(content, from, to, 1, context.temp_allocator)
    if os.write_entire_file(full, changed) != nil {
        return "error: cannot write the file"
    }
    return "changed"
}

@(private)
EmbedShellKill :: proc(s: ^Session) {
    if s.embed.shell.active {
        ShellKill(s, &s.embed.shell, "embed")
    }
}

// ---------------------------------------------------------------------------------------------------------------- the lender's side

// Somebody asks for an agent that works on their device.
@(private)
EmbedLendRequest :: proc(s: ^Session, from: u8, message: string, now_ms: i64) {
    e: ^Embed = &s.embed
    if e.lend == .ACTIVE && int(from) < MAX_MEMBERS {
        EmbedJoinRequest(s, from, message, now_ms)
        return
    }
    refusal: string
    switch {
    case e.lend != .NONE:
        refusal = "an agent is lent already"
    case AgentRunning(&s.agent):
        refusal = "the person there has an agent of their own running"
    case e.borrow != .NONE:
        refusal = "the member there borrows an agent itself"
    }
    if refusal != "" {
        EmbedPost(s, from, .REFUSE, 0, refusal)
        return
    }
    e.guest = from
    e.lend_since_ms = now_ms
    e.request_length = copy(e.request[:], message)
    if e.has_key && !e.proved[from] {
        e.lend = .CHALLENGED
        EmbedChallenge(s, from)
        return
    }
    EmbedLendDecide(s, now_ms)
}

@(private)
EmbedLendDecide :: proc(s: ^Session, now_ms: i64) {
    e: ^Embed = &s.embed
    name: string = MessengerName(s.m, e.guest)
    if s.config.allow_remote || EmbedNameIn(&e.names, &e.name_lengths, e.name_count, name) {
        EmbedLendStart(s, now_ms)
        return
    }
    e.lend = .ASKING
    e.lend_since_ms = now_ms
    SessionNote(s, .INFO, fmt.tprintf("%s asks to borrow an agent that works on their device (it spends your Claude Code usage): --yes agent  or  --no agent", name))
}

// The person's answer. False: no borrower was waiting.
EmbedLendAnswer :: proc(s: ^Session, accept: bool, now_ms: i64) -> bool {
    e: ^Embed = &s.embed
    if e.lend != .ASKING {
        if e.join == .ASKING {
            if accept {
                EmbedJoinStart(s, now_ms)
            } else {
                EmbedPost(s, e.joiner, .REFUSE, 0, "declined")
                EmbedJoinClear(s)
                SessionNote(s, .INFO, "declined")
            }
            return true
        }
        return false
    }
    if accept {
        EmbedLendStart(s, now_ms)
    } else {
        EmbedPost(s, e.guest, .REFUSE, 0, "declined")
        e.lend = .NONE
        SessionNote(s, .INFO, "declined")
    }
    return true
}


// ---------------------------------------------------------------------------------------------------------------- one agent, many borrowers

@(private)
EmbedGuestCount :: proc(e: ^Embed) -> int {
    count: int
    for guest in e.guests {
        if guest.active {
            count += 1
        }
    }
    return count
}

// Remembers a member that borrows the agent, with where its tools act (the fields of its BEGIN: model, system, shell, folder, ...).
@(private)
EmbedGuestAdd :: proc(e: ^Embed, member: u8, fields: []string, watched: bool) {
    guest: ^EmbedGuest = &e.guests[member]
    guest^ = {active = true, watched = watched}
    guest.desc_length = copy(guest.desc[:], fmt.tprintf("%s, %s, %s", RemoteCleanLine(fields[1]), RemoteCleanLine(fields[2]), RemoteCleanLine(fields[3])))
}

@(private)
EmbedTurnsRemove :: proc(e: ^Embed, member: u8) -> (removed: int) {
    kept: int
    for i in 0 ..< e.waiting_count {
        if e.waiting[i].member == member {
            delete(e.waiting[i].text)
            removed += 1
            continue
        }
        e.waiting[kept] = e.waiting[i]
        kept += 1
    }
    for i in kept ..< e.waiting_count {
        e.waiting[i] = {}
    }
    e.waiting_count = kept
    return
}

@(private)
EmbedTurnsClear :: proc(e: ^Embed) {
    for i in 0 ..< e.waiting_count {
        delete(e.waiting[i].text)
        e.waiting[i] = {}
    }
    e.waiting_count = 0
}

// A borrower is gone (it left, or ended its session): what waits for it goes, and the agent is dismissed with the last one.
@(private)
EmbedGuestDrop :: proc(s: ^Session, member: u8, now_ms: i64) {
    e: ^Embed = &s.embed
    if int(member) >= MAX_MEMBERS || !e.guests[member].active {
        return
    }
    e.guests[member] = {}
    EmbedTurnsRemove(e, member)
    for i in 0 ..< MAX_MEMBERS {
        if e.guests[i].target == member + 1 {
            e.guests[i].target = 0
        }
    }
    if EmbedGuestCount(e) == 0 {
        SessionNote(s, .INFO, "nobody borrows your agent any more: it is dismissed")
        EmbedLendOver(s, now_ms)
        return
    }
    SessionNote(s, .INFO, fmt.tprintf("%s does not borrow your agent any more: it stays with the others", MessengerName(s.m, member)))
    if e.held && e.target == member {
        EmbedAnswerTool(s, "error: that member is gone")
    }
    if member == e.guest && AgentBusy(&s.agent) {
        SessionInterrupt(s)                              // nobody is left to read this answer
    }
}

// What the borrower `from` says about where its turns work (DEVICE): a member's name, or nothing for its own device.
@(private)
EmbedGuestTarget :: proc(s: ^Session, from: u8, name: string) {
    e: ^Embed = &s.embed
    wanted: string = strings.trim_space(name)
    if wanted == "" || strings.equal_fold(wanted, MessengerName(s.m, from)) {
        e.guests[from].target = 0
        EmbedPost(s, from, .NOTICE, 0, "your prompts work on your own device")
        return
    }
    member: u8 = SessionMemberOf(s, wanted)
    if member == UNKNOWN_ID || int(member) >= MAX_MEMBERS || !e.guests[member].active {
        EmbedPost(s, from, .NOTICE, 0, fmt.tprintf("%s does not borrow this agent, so it cannot work on their device (borrowing: %s)", wanted, EmbedGuestNames(s)))
        return
    }
    e.guests[from].target = member + 1
    EmbedPost(s, from, .NOTICE, 0, fmt.tprintf("your prompts work on %s's device now (%s)", MessengerName(s.m, member), string(e.guests[member].desc[:e.guests[member].desc_length])))
    EmbedPost(s, member, .NOTICE, 0, fmt.tprintf("%s's prompts to the agent work on your device now (your --device settings still decide what it may do)", MessengerName(s.m, from)))
}

@(private)
EmbedGuestNames :: proc(s: ^Session) -> string {
    builder: strings.Builder
    strings.builder_init(&builder, context.temp_allocator)
    for member in 0 ..< MAX_MEMBERS {
        if s.embed.guests[member].active {
            if strings.builder_len(builder) > 0 {
                strings.write_string(&builder, ", ")
            }
            strings.write_string(&builder, MessengerName(s.m, u8(member)))
        }
    }
    return strings.to_string(builder)
}

// The agent itself moves to another device for the rest of the turn (its `device` tool). The answer goes back to the agent.
EmbedTargetSet :: proc(s: ^Session, name: string) -> string {
    e: ^Embed = &s.embed
    if e.lend != .ACTIVE {
        return "error: no device to choose: the agent is not lent"
    }
    if e.held {
        return "error: a call is running: wait for its result"
    }
    member: u8 = SessionMemberOf(s, name)
    if member == UNKNOWN_ID || int(member) >= MAX_MEMBERS || !e.guests[member].active {
        return fmt.tprintf("error: %s does not borrow this agent. Devices you can work on: %s", strings.trim_space(name), EmbedGuestNames(s))
    }
    if member != e.target {
        e.target = member
        if member != e.guest {
            SessionNote(s, .INFO, fmt.tprintf("the agent works on the device of %s for %s's prompt", MessengerName(s.m, member), MessengerName(s.m, e.guest)))
            EmbedPost(s, e.guest, .NOTICE, 0, fmt.tprintf("the agent works on the device of %s now", MessengerName(s.m, member)))
            EmbedPost(s, member, .NOTICE, 0, fmt.tprintf("the agent works on your device for the prompt of %s (your --device settings still decide what it may do)", MessengerName(s.m, e.guest)))
        }
    }
    return fmt.tprintf("your tools act on the computer of %s now: %s", MessengerName(s.m, member), string(e.guests[member].desc[:e.guests[member].desc_length]))
}

// Another member asks for the agent that is lent already (BEGIN while it runs).
@(private)
EmbedJoinRequest :: proc(s: ^Session, from: u8, message: string, now_ms: i64) {
    e: ^Embed = &s.embed
    refusal: string
    switch {
    case e.guests[from].active:
        refusal = "you borrow this agent already"
    case e.join != .NONE:
        refusal = "another member waits for the answer: try again in a minute"
    case e.borrow != .NONE:
        refusal = "the member there borrows an agent itself"
    }
    if refusal != "" {
        EmbedPost(s, from, .REFUSE, 0, refusal)
        return
    }
    e.joiner = from
    e.join_since_ms = now_ms
    delete(e.join_request)
    e.join_request = strings.clone(message)
    if e.has_key && !e.proved[from] {
        e.join = .CHALLENGED
        EmbedChallenge(s, from)
        return
    }
    EmbedJoinDecide(s, now_ms)
}

@(private)
EmbedJoinDecide :: proc(s: ^Session, now_ms: i64) {
    e: ^Embed = &s.embed
    name: string = MessengerName(s.m, e.joiner)
    if s.config.allow_remote || EmbedNameIn(&e.names, &e.name_lengths, e.name_count, name) {
        EmbedJoinStart(s, now_ms)
        return
    }
    e.join = .ASKING
    e.join_since_ms = now_ms
    SessionNote(s, .INFO, fmt.tprintf("%s asks to borrow your lent agent too (it spends your Claude Code usage): --yes agent  or  --no agent", name))
}

@(private)
EmbedJoinStart :: proc(s: ^Session, now_ms: i64) {
    e: ^Embed = &s.embed
    member: u8 = e.joiner
    fields: []string = strings.split(e.join_request, "\x00", context.temp_allocator)
    if e.lend != .ACTIVE || len(fields) < 5 {
        EmbedPost(s, member, .REFUSE, 0, "the agent is not lent any more" if e.lend != .ACTIVE else "that request cannot be read: are both programs the same build?")
        EmbedJoinClear(s)
        return
    }
    watched: bool = e.watch_from == int(member) + 1
    if watched {
        e.watch_from = 0
    }
    EmbedGuestAdd(e, member, fields, watched)
    EmbedCompareBuild(s, member)
    EmbedPost(s, member, .BUILD, 0, BuildId())
    model: string = string(s.running_model[:s.running_model_length])
    EmbedPost(s, member, .ACCEPT, 0, model if model != "" else "the default model")
    SessionNote(s, .INFO, fmt.tprintf("%s borrows your agent too: it works on their device when they ask (%d borrow it now)", MessengerName(s.m, member), EmbedGuestCount(e)))
    EmbedJoinClear(s)
}

@(private)
EmbedJoinClear :: proc(s: ^Session) {
    s.embed.join = .NONE
    delete(s.embed.join_request)
    s.embed.join_request = ""
}

// A line of a borrower: it starts a turn, or waits behind the ones before it (one turn runs at a time).
@(private)
EmbedLendLine :: proc(s: ^Session, from: u8, text: string, now_ms: i64, sender: u8 = UNKNOWN_ID) {
    e: ^Embed = &s.embed
    sender: u8 = from if sender == UNKNOWN_ID else sender
    busy: bool = AgentBusy(&s.agent)
    if busy || e.waiting_count > 0 {
        senders: [EMBED_TURNS]u8
        for i in 0 ..< e.waiting_count {
            senders[i] = e.waiting[i].sender
        }
        holders: string = QueueHolders(s, e.sender if busy else UNKNOWN_ID, senders[:e.waiting_count])
        if e.waiting_count >= EMBED_TURNS {
            EmbedTell(s, sender, fmt.tprintf("too many prompts wait for the agent (%s): try again when some are answered", holders))
            return
        }
        ahead: int = e.waiting_count + (1 if busy else 0)
        e.waiting[e.waiting_count] = {from, strings.clone(text), sender}
        e.waiting_count += 1
        EmbedTell(s, sender, fmt.tprintf("%d prompt%s ahead of yours (%s): it starts when %s answered", ahead, "" if ahead == 1 else "s", holders, "that one is" if ahead == 1 else "those are"))
        return
    }
    EmbedRunTurn(s, from, text, now_ms, sender)
}

// The agent works on the line of `from`: its answers go to them, its tools act on their device (or the one they chose with --device).
@(private)
EmbedRunTurn :: proc(s: ^Session, from: u8, text: string, now_ms: i64, sender: u8) {
    e: ^Embed = &s.embed
    e.guest = from
    e.sender = sender
    if sender != from {
        // somebody else prompts this session: it shows there as a prompt, with their name
        EmbedPost(s, from, .PROMPT, 0, fmt.tprintf("%s\x00%s", MessengerName(s.m, sender), text))
    }
    e.watched = e.guests[from].watched
    e.stream_broken = false
    target: u8 = from
    if chosen := e.guests[from].target; chosen != 0 && e.guests[chosen - 1].active {
        target = chosen - 1
    }
    e.target = target
    alone: bool = EmbedGuestCount(e) == 1
    name: string = MessengerName(s.m, from)
    line: string
    switch {
    case sender != from:
        // the line says who wrote it: the agent answers them, and the borrower's session shows it as a prompt
        where_: string = "their computer" if target == from else fmt.tprintf("the computer of %s", MessengerName(s.m, target))
        line = fmt.tprintf("[%s writes in %s's session | your tools act on %s: %s] %s", MessengerName(s.m, sender), name, where_, string(e.guests[target].desc[:e.guests[target].desc_length]), text)
    case alone && strings.has_prefix(text, "/"):         // a slash command has to be the whole line, and only one person may give it
        line = text
    case alone && target == from:
        line = fmt.tprintf("[%s] %s", name, text)
    case:
        where_: string = "their computer" if target == from else fmt.tprintf("the computer of %s", MessengerName(s.m, target))
        line = fmt.tprintf("[%s | your tools act on %s: %s] %s", name, where_, string(e.guests[target].desc[:e.guests[target].desc_length]), text)
    }
    if !SessionToAgent(s, line) {
        EmbedLendEnd(s, "the agent does not take messages any more", now_ms)
    }
}

// The turn of a line that somebody else wrote in this session is over: they get the answer (the borrower has it on the screen already).
EmbedAnswerSender :: proc(s: ^Session, fallback: string) {
    e: ^Embed = &s.embed
    if e.sender == e.guest || e.sender == UNKNOWN_ID {
        return
    }
    answer: string = strings.trim_space(string(s.turn_text[:s.turn_text_length]))
    if answer == "" {
        answer = strings.trim_space(fallback)
    }
    if answer == "" {
        answer = "(done, no text)"
    }
    cut: int = min(len(answer), 700)
    for cut > 0 && cut < len(answer) && answer[cut] & 0xC0 == 0x80 {
        cut -= 1
    }
    EmbedTell(s, e.sender, fmt.tprintf("%s's session: %s%s", MessengerName(s.m, e.guest), answer[:cut], "..." if cut < len(answer) else ""))
    e.sender = UNKNOWN_ID
}

// The turn is over: the next line that waits starts.
EmbedNextTurn :: proc(s: ^Session, now_ms: i64) {
    e: ^Embed = &s.embed
    for e.lend == .ACTIVE && e.waiting_count > 0 && !AgentBusy(&s.agent) {
        turn: EmbedTurn = e.waiting[0]
        copy(e.waiting[:], e.waiting[1:e.waiting_count])
        e.waiting_count -= 1
        e.waiting[e.waiting_count] = {}
        if e.guests[turn.member].active {
            EmbedRunTurn(s, turn.member, turn.text, now_ms, turn.sender)
        }
        delete(turn.text)
    }
}

// Esc of a borrower: the turn in progress when it is theirs, else the lines of theirs that wait.
@(private)
EmbedLendInterrupt :: proc(s: ^Session, from: u8, now_ms: i64) {
    e: ^Embed = &s.embed
    if from == e.guest && AgentBusy(&s.agent) {
        SessionInterrupt(s)
        return
    }
    for _ in 0 ..< EmbedTurnsRemove(e, from) {
        EmbedPost(s, from, .DONE, 2, "")
    }
}

// Where a line that names the agent is for: `@owner-agent:bob text` is a prompt for bob's session (any member may write it, bob's own limits
// still decide what it may do), `@owner-agent text` is the writer's own session.
@(private)
EmbedMentionTarget :: proc(s: ^Session, text: string) -> (target: string, rest: string) {
    handle: string = fmt.tprintf("@%s-agent", MessengerName(s.m, MessengerSelf(s.m)))
    if len(text) < len(handle) || !strings.equal_fold(text[:len(handle)], handle) {
        return "", text
    }
    after: string = text[len(handle):]
    if len(after) > 1 && after[0] == ':' {
        end: int = strings.index_any(after, " \t\n,")
        if end < 0 {
            return after[1:], ""
        }
        return after[1:end], strings.trim_left(after[end:], " \t\n,")
    }
    return "", strings.trim_left(after, " \t\n,:")
}

// A message to a member from the lender's program (a notice about their prompt).
@(private)
EmbedTell :: proc(s: ^Session, member: u8, text: string) {
    if member == MessengerSelf(s.m) {
        SessionNote(s, .INFO, text)
    } else if int(member) < MAX_MEMBERS && s.embed.guests[member].active {
        EmbedPost(s, member, .NOTICE, 0, text)
    } else {
        MessengerSendText(s.m, member, text, p2p.LinkNow(), true)
    }
}

// `@owner-agent ...` while the agent is lent: a borrower's line is a prompt of their session, `@owner-agent:bob` a prompt for the session of
// bob from anybody (the lender types it too: `from` is then the lender itself). A member who borrows nothing and names nobody is told how.
EmbedLendMention :: proc(s: ^Session, from: u8, text: string, now_ms: i64) {
    e: ^Embed = &s.embed
    if e.lend != .ACTIVE || int(from) >= MAX_MEMBERS {
        return
    }
    target, rest := EmbedMentionTarget(s, text)
    if rest == "" {
        EmbedTell(s, from, "say what the agent should do after its name")
        return
    }
    session: u8 = from
    switch {
    case target != "":
        session = SessionMemberOf(s, target)
        if session == UNKNOWN_ID || int(session) >= MAX_MEMBERS || !e.guests[session].active {
            EmbedTell(s, from, fmt.tprintf("%s has no session with this agent. Sessions: %s", target, EmbedGuestNames(s)))
            return
        }
    case !e.guests[from].active && EmbedGuestCount(e) == 1:
        for member in 0 ..< MAX_MEMBERS {
            if e.guests[member].active {
                session = u8(member)
            }
        }
    case !e.guests[from].active:
        EmbedTell(s, from, fmt.tprintf("the agent has several sessions (%s): @%s-agent:NAME text prompts one of them. To use it on your device: --embed %s", EmbedGuestNames(s), MessengerName(s.m, MessengerSelf(s.m)), MessengerName(s.m, MessengerSelf(s.m))))
        return
    }
    EmbedLendLine(s, session, rest, now_ms, from)
}

@(private)
EmbedCompareBuild :: proc(s: ^Session, member: u8) {
    e: ^Embed = &s.embed
    theirs: string = string(e.peer_build[:e.peer_build_length]) if e.peer_build_from == member else ""
    if warning := BuildWarning(MessengerName(s.m, member), BuildId(), theirs); warning != "" {
        SessionNote(s, .INFO, warning)
    }
}

// What the lent agent is told: where its tools act.
EmbedPrompt :: proc(person: string, system: string, shell: string, folder: string, instructions: string, environment: string = "") -> string {
    own: string = fmt.tprintf("\n\nStanding instructions of %s:\n%s", person, instructions) if instructions != "" else ""
    return fmt.tprintf(
`You are the AI agent of %s and you work on %s's computer. Your tools act THERE. The computer this process runs on is only a relay: whatever your environment information says about a working folder, a platform, files or a user describes the relay, ignore it.

Their computer: %s. Commands run with %s. The working folder is %s: relative paths and commands start there.

Your tools: list_files and search_files to look around, read_file, write_file, edit_file, and shell (one command or a short script, 2 minutes at most, the end of the output comes back). Look with list_files, search_files and read_file rather than with commands: inside the working folder they need no approval. %s may be asked to approve a call and may say no; then do not try the same thing another way, say what you wanted and why.

Lines of %s arrive as "[%s] text". Your replies are shown in their terminal, so answer them as you would in a terminal session. Follow the CLAUDE.md and AGENTS.md files of the project.

Other people may use you too, one turn at a time. When a line starts with "[name | your tools act on ...: system, shell, folder]" your tools act on the computer that header names, not on the one above, and you answer the person named first. A plain "[name]" line is for your first person's computer. A line that goes on with "[from other] text" was written by that other person in the session of the one named first: do what it asks for the computer of the one named first, and answer in your normal reply. The device tool chooses another person's computer for the rest of a turn; the limits and questions of whoever owns the computer still apply.%s

# Environment
This describes %s's computer, where you work. It replaces what you are told elsewhere about an environment.
%s`,
        person, person, system, shell, folder, person, person, person, own, person, environment)
}

@(private)
EmbedLendStart :: proc(s: ^Session, now_ms: i64) {
    e: ^Embed = &s.embed
    fields: []string = strings.split(string(e.request[:e.request_length]), "\x00", context.temp_allocator)
    name: string = MessengerName(s.m, e.guest)
    if len(fields) < 5 {
        EmbedPost(s, e.guest, .REFUSE, 0, "that request cannot be read: are both programs the same build?")
        e.lend = .NONE
        return
    }
    model: string = fields[0] if fields[0] != "" else s.config.agent_model
    // what the borrower says about their device goes into the prompt: one line each
    prompt: string = EmbedPrompt(name, RemoteCleanLine(fields[1]), RemoteCleanLine(fields[2]), RemoteCleanLine(fields[3]), RemoteClean(fields[4]), RemoteClean(fields[5]) if len(fields) > 5 else "")
    e.watched = e.watch_from == int(e.guest) + 1
    e.watch_from = 0
    message, started := SessionStartAgent(s, model, prompt, true)
    if !started {
        EmbedPost(s, e.guest, .REFUSE, 0, message)
        e.lend = .NONE
        SessionNote(s, .INFO, message)
        return
    }
    e.lend = .ACTIVE
    EmbedGuestAdd(e, e.guest, fields, e.watched)
    e.target = e.guest
    EmbedCompareBuild(s, e.guest)
    EmbedPost(s, e.guest, .BUILD, 0, BuildId())
    EmbedPost(s, e.guest, .ACCEPT, 0, model if model != "" else "the default model")
    SessionNote(s, .INFO, fmt.tprintf("%s borrows an agent (%s): it works on their device and spends your Claude Code usage. --dismiss ends it", name, model if model != "" else "default model"))
    MessengerSendAgentStatus(s.m, ALL, true, model, "lent", now_ms)
}

// The agent of this device was lent and the session ends from this side.
EmbedLendEnd :: proc(s: ^Session, reason: string, now_ms: i64) {
    e: ^Embed = &s.embed
    if e.lend == .NONE {
        return
    }
    if e.lend == .ACTIVE {
        for member in 0 ..< MAX_MEMBERS {
            if e.guests[member].active {
                EmbedPost(s, u8(member), .END, 0, reason)
            }
        }
    } else {
        EmbedPost(s, e.guest, .REFUSE, 0, reason)
    }
    if e.join != .NONE {
        EmbedPost(s, e.joiner, .REFUSE, 0, reason)
    }
    EmbedFlush(s, now_ms)
    EmbedLendOver(s, now_ms)
}

@(private)
EmbedLendOver :: proc(s: ^Session, now_ms: i64) {
    e: ^Embed = &s.embed
    was: LendState = e.lend
    e.lend = .NONE                       // before the agent is dismissed: dismissing a lent agent ends the lending
    e.guests = {}
    EmbedTurnsClear(e)
    EmbedJoinClear(s)
    if e.held {
        EmbedAnswerTool(s, "error: the session is over")
    }
    if was == .ACTIVE && s.agent.state != .NONE {
        SessionDismiss(s, now_ms)
    }
}

@(private)
EmbedAnswerTool :: proc(s: ^Session, text: string) {
    request: ControlRequest
    request.socket = s.embed.held_socket
    ControlReply(&request, text)
    s.embed.held = false
}

// A tool call of the lent agent: it goes to the borrower, and the answer to the agent waits for theirs.
EmbedTool :: proc(s: ^Session, request: ^ControlRequest, now_ms: i64) {
    e: ^Embed = &s.embed
    if e.lend != .ACTIVE {
        ControlReply(request, "error: the session is over")
        return
    }
    if e.held {
        ControlReply(request, "error: one call at a time")
        return
    }
    if int(e.target) >= MAX_MEMBERS || !e.guests[e.target].active {
        ControlReply(request, "error: the member whose device it works on left: say so and stop")
        return
    }
    message: string = request.command if request.args == "" else strings.concatenate({request.command, "\x00", request.args}, context.temp_allocator)
    e.next_job += 1
    if len(message) > EMBED_MAX || !EmbedPost(s, e.target, .JOB, e.next_job, message) {
        ControlReply(request, "error: too large for one call: write it in parts (write_file with append)")
        return
    }
    e.held = true
    e.held_socket = request.socket
    e.held_since_ms = now_ms
}

// ---------------------------------------------------------------------------------------------------------------- every frame

EmbedOnJoin :: proc(s: ^Session, member: u8, name: string) {
    e: ^Embed = &s.embed
    if int(member) >= MAX_MEMBERS || member == MessengerSelf(s.m) {
        return
    }
    if e.borrow == .WAITING && strings.equal_fold(name, string(e.host_name[:e.host_name_length])) {
        EmbedAsk(s, member)
    }
}

EmbedOnLeft :: proc(s: ^Session, member: u8, now_ms: i64) {
    e: ^Embed = &s.embed
    if int(member) >= MAX_MEMBERS {
        return
    }
    e.proved[member] = false
    e.challenged[member] = false
    if (e.borrow == .ASKED || e.borrow == .ACTIVE) && member == e.host {
        e.failed = e.failed || e.working || e.turns == 0
        EmbedBorrowOver(s)
        SessionNote(s, .INFO, "the member whose agent worked here left: the session is over")
    }
    if e.join != .NONE && member == e.joiner {
        EmbedJoinClear(s)
    }
    if e.lend == .ACTIVE && e.guests[member].active {
        EmbedGuestDrop(s, member, now_ms)
    } else if e.lend != .NONE && member == e.guest {
        SessionNote(s, .INFO, "the member who borrowed your agent left: it is dismissed")
        EmbedLendOver(s, now_ms)
    }
}

EmbedUpdate :: proc(s: ^Session, now_ms: i64) {
    e: ^Embed = &s.embed
    if e.shell.active {
        if done, exit_code, text := ShellPoll(s, &e.shell, "embed", s.config.remote_timeout_ms if s.config.remote_timeout_ms > 0 else EMBED_SHELL_MS, EMBED_OUTPUT_MAX, now_ms); done {
            EmbedReply(s, e.shell.id, fmt.tprintf("exit %d\n%s", exit_code, text))
        }
    }
    if result, done := LookPoll(&e.look); done {
        EmbedReply(s, e.look.id, result)
    }
    if e.question.active && now_ms - e.question.since_ms > EMBED_APPROVAL_MS {
        e.question.active = false
        EmbedReply(s, e.question.id, "error: the person did not answer")
    }
    if (e.lend == .ASKING || e.lend == .CHALLENGED) && now_ms - e.lend_since_ms > REQUEST_WAIT_MS {
        EmbedPost(s, e.guest, .REFUSE, 0, "no answer")
        e.lend = .NONE
        SessionNote(s, .INFO, "the request for an agent timed out")
    }
    if e.join != .NONE && e.join != .ACTIVE && now_ms - e.join_since_ms > REQUEST_WAIT_MS {
        EmbedPost(s, e.joiner, .REFUSE, 0, "no answer")
        EmbedJoinClear(s)
        SessionNote(s, .INFO, "the request to join your lent agent timed out")
    }
    if e.held && now_ms - e.held_since_ms > EMBED_APPROVAL_MS + EMBED_SHELL_MS + 60000 {
        EmbedAnswerTool(s, "error: no answer from their device")
    }
    EmbedStatus(s, now_ms)
    EmbedFlush(s, now_ms)
}

STATUS_INTERVAL_MS :: 500

// Tells a borrower with a screen what the agent does: only changes, at most twice a second. One that is lost (a full queue) is not missed for long.
@(private)
EmbedStatus :: proc(s: ^Session, now_ms: i64) {
    e: ^Embed = &s.embed
    if e.lend != .ACTIVE || !e.watched {
        return
    }
    if !AgentBusy(&s.agent) {
        e.status_activity, e.status_tokens = .THINKING, 0      // what the borrower assumes when it sends the next line
        return
    }
    activity: AgentActivity = sync.atomic_load(&s.agent.activity)
    tokens: i64 = sync.atomic_load(&s.agent.thinking_tokens)
    if (activity == e.status_activity && tokens == e.status_tokens) || now_ms - e.status_ms < STATUS_INTERVAL_MS {
        return
    }
    if EmbedPost(s, e.guest, .STATUS, 0, fmt.tprintf("%d %d", int(activity), tokens)) {
        e.status_activity, e.status_tokens, e.status_ms = activity, tokens, now_ms
    }
}

// ---------------------------------------------------------------------------------------------------------------- tests

@(test)
EmbedJudgeTest :: proc(t: ^testing.T) {
    for tool in ([?]string{"read", "list", "search", "write", "edit", "shell"}) {
        for inside in ([?]bool{false, true}) {
            testing.expect_value(t, EmbedJudge(.ALL, tool, inside), EmbedVerdict.RUN)
            looking: bool = tool == "read" || tool == "list" || tool == "search"
            testing.expect_value(t, EmbedJudge(.READ, tool, inside), EmbedVerdict.RUN if looking && inside else EmbedVerdict.REFUSE)
            testing.expect_value(t, EmbedJudge(.ASK, tool, inside), EmbedVerdict.RUN if looking && inside else EmbedVerdict.ASK)
            testing.expect_value(t, EmbedJudge(.EDIT, tool, inside), EmbedVerdict.RUN if tool != "shell" && inside else EmbedVerdict.ASK)
        }
    }
    full, inside := PathInside(".", "a/b.txt")
    testing.expect(t, inside && strings.has_suffix(full, "b.txt"), full)
    for outside in ([?]string{"..", "../x", "a/../../x", "."}) {
        _, in_folder := PathInside(".", outside)
        testing.expectf(t, !in_folder, "%q", outside)
    }
}

// A link inside the folder must not be a way out without a question.
@(test)
EmbedLinkTest :: proc(t: ^testing.T) {
    folder: string = TempFolder("embed-link")
    defer os.remove_all(folder)
    defer delete(folder)
    work: string = fmt.tprintf("%s/work", folder)
    away: string = fmt.tprintf("%s/away", folder)
    testing.expect(t, strings.has_prefix(EmbedWrite(fmt.tprintf("%s/secret.txt", away), "elsewhere\n", false), "wrote"))
    testing.expect(t, strings.has_prefix(EmbedWrite(fmt.tprintf("%s/own.txt", work), "mine\n", false), "wrote"))
    link: string = fmt.tprintf("%s/door", work)
    when ODIN_OS == .Windows {
        // a junction needs no special rights, a symbolic link does
        windows_link, _ := strings.replace_all(link, "/", "\\", context.temp_allocator)
        windows_away, _ := strings.replace_all(away, "/", "\\", context.temp_allocator)
        sync.mutex_lock(&agent_spawn_mutex)
        state, _, _, error := os.process_exec({command = {"cmd", "/c", "mklink", "/J", windows_link, windows_away}}, context.temp_allocator)
        sync.mutex_unlock(&agent_spawn_mutex)
        testing.expect(t, error == nil && state.exit_code == 0)
        defer os.remove(link)                                  // the link itself, before the folders go: never what it points to
    } else {
        testing.expect_value(t, os.symlink(away, link), nil)
        defer os.remove(link)
    }
    _, within := PathWithin(work, "own.txt")
    testing.expect(t, within)
    _, within = PathWithin(work, ".")
    testing.expect(t, within)
    for through in ([?]string{"door", "door/secret.txt", "door/new.txt", ".."}) {
        _, within = PathWithin(work, through)
        testing.expectf(t, !within, "%q", through)
    }
    testing.expect_value(t, EmbedList(work, ".", "*.txt"), "own.txt\n")
    testing.expect_value(t, EmbedSearch(work, ".", "elsewhere", "", false), "(nothing found)\n")
    testing.expect(t, strings.contains(EmbedList(work, ".", ""), "door (a link, not followed)"))
}

@(test)
EmbedFilesTest :: proc(t: ^testing.T) {
    folder: string = TempFolder("embed-files")
    defer os.remove_all(folder)
    defer delete(folder)
    file: string = fmt.tprintf("%s/new/dir/a.txt", folder)
    testing.expect_value(t, EmbedWrite(file, "one\r\ntwo\r\nthree\r\n", false), "wrote 17 bytes")
    testing.expect_value(t, EmbedRead(file, "", ""), "1\tone\n2\ttwo\n3\tthree\n")
    testing.expect_value(t, EmbedRead(file, "2", "1"), "2\ttwo\n(cut: continue with offset 3)\n")
    testing.expect_value(t, EmbedEdit(file, "one\ntwo", "1\n2"), "changed")
    testing.expect_value(t, EmbedRead(file, "", "2"), "1\t1\n2\t2\n(cut: continue with offset 3)\n")
    testing.expect_value(t, EmbedEdit(file, "absent", "x"), "error: the old text is not in the file")
    testing.expect(t, strings.has_prefix(EmbedEdit(file, "\n", "x"), "error: the old text is in the file 3 times"))
    testing.expect_value(t, EmbedWrite(file, "four\n", true), "appended 5 bytes")
    testing.expect(t, strings.has_suffix(EmbedRead(file, "", ""), "4\tfour\n"))
    testing.expect_value(t, EmbedRead(folder, "", ""), "error: no such file")
}

@(test)
EmbedProofTest :: proc(t: ^testing.T) {
    key, ok := EmbedOwnerKey("channel", "mine")
    testing.expect(t, ok)
    other, _ := EmbedOwnerKey("another", "mine")
    testing.expect(t, key != other)
    nonce: [NONCE_SIZE]byte = 7
    proof: [32]byte = EmbedProofOf(key, nonce[:], "Alice", "pc")
    testing.expect(t, proof == EmbedProofOf(key, nonce[:], "alice", "PC"))
    testing.expect(t, proof != EmbedProofOf(key, nonce[:], "mallory", "pc"))
    testing.expect(t, proof != EmbedProofOf(key, nonce[:], "alice", "mallory"))
    testing.expect(t, proof != EmbedProofOf(other, nonce[:], "alice", "pc"))
}

// Two members, each in a folder of their own: alice borrows the agent of pc. The agent is the stand-in (tool/fakeagent), its tool calls go
// through the real control door and the channel to alice's folder.
@(private)
EmbedPair :: struct {
    nodes: [2]^Node,
    folder: string,
    here: string,                        // alice's working folder
    there: string,                       // pc's agent folder
}

@(private)
EmbedPairOpen :: proc(t: ^testing.T, pair: ^EmbedPair, tag: string, alice: SessionConfig, pc: SessionConfig) -> bool {
    fake: string = FakeAgent()
    testing.expect(t, fake != "")
    if fake == "" {
        return false
    }
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.tprintf("%s-%x", tag, random)
    pair.folder = TempFolder(tag)
    pair.here = fmt.aprintf("%s/here", pair.folder)
    pair.there = fmt.aprintf("%s/there", pair.folder)
    os.make_directory_all(pair.here)
    configs: [2]SessionConfig = {alice, pc}
    configs[0].embed_dir = pair.here
    configs[1].agent_command = fake
    configs[1].agent_dir = pair.there
    names: [2]string = {"alice", "pc"}
    for name, i in names {
        pair.nodes[i] = NodeOpen({channel = channel, name = name, role = .HOST if i == 0 else .GUEST, lan = true, receive_dir = pair.folder})
        if pair.nodes[i] == nil {
            testing.expect(t, false, "cannot open a node")
            return false
        }
        pair.nodes[i].session = new(Session)
        testing.expect(t, SessionInit(pair.nodes[i].session, pair.nodes[i].m, configs[i]))
    }
    return PumpUntil(pair.nodes[:], proc(nodes: []^Node) -> bool {
        return nodes[0].joined == 1 && nodes[1].connected
    })
}

@(private)
EmbedPairClose :: proc(pair: ^EmbedPair) {
    for node in pair.nodes {
        if node != nil {
            SessionClose(node.session, p2p.LinkNow())
            free(node.session)
            NodeClose(node)
        }
    }
    os.remove_all(pair.folder)
    delete(pair.folder)
    delete(pair.here)
    delete(pair.there)
}

// An answer reaches the borrower while it is written: fragments, then the whole text marked as shown.
@(test)
EmbedStreamTest :: proc(t: ^testing.T) {
    pair: EmbedPair
    defer EmbedPairClose(&pair)
    if !EmbedPairOpen(t, &pair, "stream", {}, {lend_names = "alice"}) {
        return
    }
    nodes: []^Node = pair.nodes[:]
    alice := pair.nodes[0]
    message, ok := EmbedStart(alice.session, "pc", "", p2p.LinkNow())
    testing.expect(t, ok, message)
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.borrow == .ACTIVE
    }))
    testing.expect(t, SessionLine(alice.session, "stream:one two three\nfour five six seven eight", p2p.LinkNow()))
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.turns == 1
    }))
    streamed: strings.Builder = strings.builder_make(context.temp_allocator)
    first_partial, written: int = -1, -1
    for note, i in alice.notes {
        if strings.has_prefix(note, "PARTIAL: ") {
            if first_partial < 0 {
                first_partial = i
            }
            strings.write_string(&streamed, note[len("PARTIAL: "):])
        }
        if note == "WRITTEN: one two three\nfour five six seven eight" {
            written = i
        }
        testing.expectf(t, !strings.has_prefix(note, "REPLY: one"), "shown twice: %s", note)
    }
    testing.expect_value(t, strings.to_string(streamed), "one two three\nfour five six seven eight")
    testing.expectf(t, first_partial >= 0 && written > first_partial, "%d %d", first_partial, written)
    // a text that was not streamed (the echo before it) is shown as before
    testing.expect(t, NoteHasWrapped(alice, "echo: [alice] stream:"))
}

// The lender says what its agent does only to a borrower that watches.
@(test)
EmbedStatusTest :: proc(t: ^testing.T) {
    for watch in ([2]bool{true, false}) {
        pair: EmbedPair
        defer EmbedPairClose(&pair)
        if !EmbedPairOpen(t, &pair, "status", {watch = watch}, {lend_names = "alice"}) {
            return
        }
        nodes: []^Node = pair.nodes[:]
        alice, pc := pair.nodes[0], pair.nodes[1]
        message, ok := EmbedStart(alice.session, "pc", "", p2p.LinkNow())
        testing.expect(t, ok, message)
        testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
            return nodes[0].session.embed.borrow == .ACTIVE
        }))
        testing.expect(t, SessionLine(alice.session, "think:1500", p2p.LinkNow()))
        if watch {
            testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
                return nodes[0].session.embed.thinking_tokens == 204
            }, EmbedState))
        }
        testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
            return nodes[0].session.embed.turns == 1
        }, EmbedState))
        testing.expect_value(t, pc.session.embed.watched, watch)
        testing.expect_value(t, pc.session.embed.status_ms != 0, watch)
        testing.expect_value(t, alice.session.embed.thinking_tokens, 0)

        // the thoughts come along for a watcher, and the person can stop the turn
        testing.expect(t, SessionLine(alice.session, "hang", p2p.LinkNow()))
        testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
            return AgentBusy(&nodes[1].session.agent) && (!nodes[0].session.config.watch || nodes[0].session.thought_length > 0)
        }, EmbedState))
        testing.expect_value(t, string(alice.session.thought[:alice.session.thought_length]), "pondering" if watch else "")
        testing.expect(t, SessionInterrupt(alice.session))
        testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
            return nodes[0].session.embed.turns == 2
        }, EmbedState))
        testing.expect(t, !alice.session.embed.failed)
        testing.expect(t, NoteHas(alice, AGENT_INTERRUPTED))
        testing.expect_value(t, alice.session.thought_length, 0)
    }
}

// Where a borrowed agent's call is when a wait for its turn gives up: nodes[0] borrows, nodes[1] lends.
@(private = "file")
EmbedState :: proc(nodes: []^Node) -> string {
    here: ^Embed = &nodes[0].session.embed
    there: ^Session = nodes[1].session
    return fmt.tprintf("borrower: %v, turns %d, working %v, failed %v, question %v, shell %v, list or search %v (done %v); lender: %v, agent running %v, call waiting for its result %v",
        here.borrow, here.turns, here.working, here.failed, here.question.active, here.shell.active, here.look.active, sync.atomic_load(&here.look.done),
        there.embed.lend, AgentRunning(&there.agent), there.embed.held)
}

@(test)
EmbedSessionTest :: proc(t: ^testing.T) {
    own: ^Prompts = new(Prompts)
    defer free(own)
    PromptSet(own, .EMBED, "Prefer tabs, {name} says.")
    pair: EmbedPair
    defer EmbedPairClose(&pair)
    if !EmbedPairOpen(t, &pair, "embed", {prompts = own}, {}) {
        return
    }
    nodes: []^Node = pair.nodes[:]
    alice, pc := pair.nodes[0], pair.nodes[1]
    testing.expect_value(t, os.write_entire_file(fmt.tprintf("%s/hello.txt", pair.here), "only on alice's disk\n"), nil)

    message, ok := EmbedStart(alice.session, "pc", "haiku", p2p.LinkNow())
    testing.expect(t, ok, message)
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[1].session.embed.lend == .ASKING
    }))
    testing.expect(t, NoteHas(pc, "alice asks to borrow an agent"))
    testing.expect(t, !AgentRunning(&pc.session.agent))
    testing.expect(t, SessionAnswer(pc.session, true, p2p.LinkNow()))
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.borrow == .ACTIVE
    }))

    // alice's typed line goes to the agent over there, its answer comes back as her agent's
    testing.expect(t, SessionLine(alice.session, "prompt", p2p.LinkNow()))
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.turns == 1
    }, EmbedState))
    testing.expect(t, NoteHasWrapped(alice, "echo: [alice] prompt"))
    // the lender counted the turn of the lent agent, the borrower was told the same numbers
    testing.expect_value(t, pc.session.usage, Usage{10, 5, 100, 0})
    testing.expect_value(t, alice.session.embed.usage, Usage{10, 5, 100, 0})
    testing.expect(t, abs(alice.session.embed.cost - 0.001) < 1e-9)
    testing.expect(t, NoteHasWrapped(alice, "work on alice's computer"))
    testing.expect(t, NoteHasWrapped(alice, "Prefer tabs, alice says."))

    // reading in the folder needs no yes, and it is alice's file that is read
    testing.expect(t, SessionLine(alice.session, "read:hello.txt", p2p.LinkNow()))
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.turns == 2
    }, EmbedState))
    testing.expect(t, NoteHasWrapped(alice, "door read: 1\tonly on alice's disk"))

    // listing and searching are free in the folder too; outside it they ask
    testing.expect(t, SessionLine(alice.session, "list:.:*.txt", p2p.LinkNow()))
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.turns == 3
    }, EmbedState))
    testing.expect(t, NoteHasWrapped(alice, "door list: hello.txt"))
    testing.expect(t, SessionLine(alice.session, "search:.:alice's d", p2p.LinkNow()))
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.turns == 4
    }, EmbedState))
    testing.expect(t, NoteHasWrapped(alice, "door search: hello.txt:1: only on alice's disk"))
    testing.expect(t, !alice.session.embed.question.active)
    testing.expect(t, SessionLine(alice.session, "list:..:", p2p.LinkNow()))
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.question.active
    }))
    testing.expect(t, NoteHas(alice, "│   list .. (outside the folder)"))
    testing.expect(t, EmbedAnswer(alice.session, false, p2p.LinkNow()))
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.turns == 5
    }, EmbedState))

    // writing asks her: no, then yes
    testing.expect(t, SessionLine(alice.session, "write:made.txt:from afar", p2p.LinkNow()))
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.question.active
    }))
    testing.expect(t, NoteHas(alice, "│   write made.txt (9 bytes)"))
    testing.expect(t, EmbedAnswer(alice.session, false, p2p.LinkNow()))
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.turns == 6
    }, EmbedState))
    testing.expect(t, NoteHasWrapped(alice, "door write: error: the person said no"))
    testing.expect(t, NoteHas(alice, AGENT_INTERRUPTED))         // a plain no ends the turn
    testing.expect(t, !os.exists(fmt.tprintf("%s/made.txt", pair.here)))
    testing.expect(t, SessionLine(alice.session, "write:made.txt:from afar", p2p.LinkNow()))
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.question.active
    }))
    testing.expect(t, EmbedAnswer(alice.session, true, p2p.LinkNow()))
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.turns == 7
    }, EmbedState))
    data, error := os.read_entire_file(fmt.tprintf("%s/made.txt", pair.here), context.temp_allocator)
    testing.expect(t, error == nil && string(data) == "from afar")
    testing.expect(t, !os.exists(fmt.tprintf("%s/made.txt", pair.there)))

    // a command runs on alice's device, in her folder
    alice.session.embed.allow = .ALL
    testing.expect(t, SessionLine(alice.session, "shell:echo from-embed> by-shell.txt && echo done", p2p.LinkNow()))
    testing.expect(t, PumpUntil(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.turns == 8
    }, 20000))
    testing.expect(t, NoteHasWrapped(alice, "door shell: exit 0"))
    testing.expect(t, os.exists(fmt.tprintf("%s/by-shell.txt", pair.here)))

    // a path rule of alice's refuses what the setting allows (--agent-allow all above), for reading and for a command that reads it
    testing.expect(t, RulesAdd(&alice.session.rules, "Read(hello.txt)", .DENY))
    testing.expect(t, SessionLine(alice.session, "read:hello.txt", p2p.LinkNow()))
    testing.expect(t, PumpUntil(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.turns == 9
    }, 20000))
    testing.expect(t, NoteHasWrapped(alice, "door read: error: refused by a rule of the person"))
    testing.expect(t, SessionLine(alice.session, "shell:cat hello.txt", p2p.LinkNow()))
    testing.expect(t, PumpUntil(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.turns == 10
    }, 20000))
    testing.expect(t, NoteHasWrapped(alice, "door shell: error: refused by a rule of the person"))

    // the channel does not reach a lent agent, except a borrower's line that names it (a line of hers, as if she had typed it)
    testing.expect(t, MessengerSendText(alice.m, 1, "@pc-agent hello over the channel", p2p.LinkNow()))
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.turns == 11
    }, EmbedState))
    testing.expect(t, NoteHasWrapped(alice, "echo: [alice] hello over the channel"))
    testing.expect(t, !NoteHas(pc, "echo: [private alice]"))

    // dismissing ends it on both sides
    message, ok = SessionDismiss(alice.session, p2p.LinkNow())
    testing.expect(t, ok, message)
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[1].session.embed.lend == .NONE && !AgentRunning(&nodes[1].session.agent)
    }))
    testing.expect(t, !SessionLine(alice.session, "hello", p2p.LinkNow()))
}

// With an owner password on the device the name is not enough: neither an agent nor remote control before the proof.
// Three members: pc lends its agent, alice and bob both borrow it. Each prompt works on its own member's device, one turn at a time.
@(test)
EmbedManyTest :: proc(t: ^testing.T) {
    fake: string = FakeAgent()
    testing.expect(t, fake != "")
    if fake == "" {
        return
    }
    random: [4]byte
    crypto.rand_bytes(random[:])
    channel: string = fmt.tprintf("many-%x", random)
    folder: string = TempFolder("many")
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
    configs: [3]SessionConfig = {{embed_dir = here}, {agent_command = fake, agent_dir = there, lend_names = "alice,bob"}, {embed_dir = bobs}}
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

    // both borrow the one agent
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
    testing.expect_value(t, EmbedGuestCount(&pc.session.embed), 2)
    testing.expect(t, NoteHas(pc, "bob borrows your agent too"))

    // alice's turn takes a while: bob's line waits behind it, and he is told so; alice, who started at once, was not
    testing.expect(t, SessionLine(alice.session, "think:400", p2p.LinkNow()))
    Pump(all, 150)
    testing.expect(t, SessionLine(bob.session, "read:f.txt", p2p.LinkNow()))
    testing.expect(t, Until(all, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.turns == 1 && nodes[2].session.embed.turns == 1
    }))
    testing.expect(t, NoteHas(bob, "1 prompt ahead of yours"))
    testing.expect(t, NoteHasWrapped(bob, "alice (running)"))           // who holds the place is shown
    testing.expect(t, !NoteHas(alice, "ahead of yours"))
    testing.expect(t, NoteHasWrapped(bob, "door read: 1\tbob file"))
    testing.expect(t, !NoteHasWrapped(alice, "bob file"))
    testing.expect(t, NoteHasWrapped(alice, "thought"))

    // a mention in the channel is the borrower's line; a header says whose device the tools act on
    pc_id: u8 = MessengerFindMember(bob.m, "pc")
    testing.expect(t, MessengerSendText(bob.m, pc_id, "@pc-agent hello", p2p.LinkNow()))
    testing.expect(t, Until(all, proc(nodes: []^Node) -> bool {
        return nodes[2].session.embed.turns == 2
    }))
    testing.expect(t, NoteHasWrapped(bob, "echo: [bob | your tools act on their computer:"))

    // alice sends her prompts to bob's device: his folder is read, and his own limits still decide
    testing.expect(t, strings.contains(EmbedDeviceCommand(alice.session, "bob", p2p.LinkNow()), "asked the agent"))
    testing.expect(t, Until(all, proc(nodes: []^Node) -> bool {
        return NoteHas(nodes[0], "work on bob's device now")
    }))
    testing.expect(t, SessionLine(alice.session, "read:f.txt", p2p.LinkNow()))
    testing.expect(t, Until(all, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.turns == 2
    }))
    testing.expect(t, NoteHasWrapped(alice, "door read: 1\tbob file"))
    testing.expect(t, NoteHas(bob, "work on your device now"))
    EmbedDeviceCommand(bob.session, "none", p2p.LinkNow())
    testing.expect(t, SessionLine(alice.session, "read:f.txt", p2p.LinkNow()))
    testing.expect(t, Until(all, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.turns == 3
    }))
    testing.expect(t, NoteHasWrapped(alice, "does not let an agent work on their device"))
    EmbedDeviceCommand(bob.session, "default", p2p.LinkNow())

    // the agent itself moves to alice's device for bob's turn (the device tool)
    testing.expect(t, SessionLine(bob.session, "device:alice", p2p.LinkNow()))
    testing.expect(t, Until(all, proc(nodes: []^Node) -> bool {
        return nodes[2].session.embed.turns == 3
    }))
    testing.expect(t, NoteHasWrapped(bob, "your tools act on the computer of alice"))
    testing.expect(t, NoteHas(alice, "the agent works on your device for the prompt of bob"))

    // the lender and a member who borrows nothing prompt bob's session: it shows there as a prompt with their name, the answer comes back to them
    EmbedDeviceCommand(alice.session, "me", p2p.LinkNow())
    testing.expect(t, Until(all, proc(nodes: []^Node) -> bool {
        return NoteHas(nodes[0], "work on your own device") || NoteHas(nodes[0], "your prompts work on your own device")
    }))
    EmbedLendMention(pc.session, MessengerSelf(pc.m), "@pc-agent:bob read:f.txt", p2p.LinkNow())
    testing.expect(t, Until(all, proc(nodes: []^Node) -> bool {
        return nodes[2].session.embed.turns == 4
    }))
    testing.expect(t, NoteHas(bob, "> pc: read:f.txt") || NoteHas(bob, "ASKED: pc: read:f.txt"))
    testing.expect(t, NoteHasWrapped(bob, "echo: [pc writes in bob's session"))
    testing.expect(t, NoteHasWrapped(bob, "door read: 1\tbob file"))
    testing.expect(t, Until(all, proc(nodes: []^Node) -> bool {
        return NoteHasWrapped(nodes[1], "bob's session:")
    }))
    EmbedLendMention(pc.session, MessengerSelf(pc.m), "@pc-agent:nobody hi", p2p.LinkNow())
    Pump(all, 50)
    testing.expect(t, NoteHas(pc, "nobody has no session with this agent"))
    EmbedLendMention(pc.session, MessengerSelf(pc.m), "@pc-agent hi", p2p.LinkNow())          // two sessions: the lender has to say which
    Pump(all, 50)
    testing.expect(t, NoteHas(pc, "has several sessions"))

    // bob stops borrowing: his mention is only a hint now, and the agent stays with alice
    message, ok = SessionDismiss(bob.session, p2p.LinkNow())
    testing.expect(t, ok, message)
    testing.expect(t, Until(all, proc(nodes: []^Node) -> bool {
        return EmbedGuestCount(&nodes[1].session.embed) == 1
    }))
    // with one session left a member who borrows nothing prompts that one
    testing.expect(t, MessengerSendText(bob.m, pc_id, "@pc-agent still there?", p2p.LinkNow()))
    testing.expect(t, Until(all, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.turns == 4
    }))
    testing.expect(t, NoteHas(alice, "ASKED: bob: still there?"))
    testing.expect(t, Until(all, proc(nodes: []^Node) -> bool {
        for text in nodes[2].texts {
            if strings.contains(text, "alice's session:") {
                return true
            }
        }
        return false
    }))

    // the lender ends it for the last one
    message, ok = SessionDismiss(pc.session, p2p.LinkNow())
    testing.expect(t, ok, message)
    testing.expect(t, Until(all, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.borrow == .NONE && nodes[1].session.embed.lend == .NONE
    }))
}

@(test)
EmbedOwnerPasswordTest :: proc(t: ^testing.T) {
    pair: EmbedPair
    defer EmbedPairClose(&pair)
    if !EmbedPairOpen(t, &pair, "owner", {owner_password = "wrong", control_names = "pc"}, {owner_password = "right", lend_names = "alice", remote_names = "alice"}) {
        return
    }
    nodes: []^Node = pair.nodes[:]
    alice, pc := pair.nodes[0], pair.nodes[1]
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return NoteHas(nodes[1], "alice does not know the owner password")
    }))
    testing.expect(t, !alice.session.remote.given[1])
    message, ok := EmbedStart(alice.session, "pc", "", p2p.LinkNow())
    testing.expect(t, ok, message)
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.ended
    }))
    testing.expect(t, NoteHas(alice, "wrong owner password"))
    testing.expect(t, alice.session.embed.failed)
    testing.expect(t, !AgentRunning(&pc.session.agent))

    // the right one: lent without a question, because the name is listed too
    key, made := EmbedOwnerKey(alice.m.config.channel, "right")
    testing.expect(t, made)
    alice.session.embed.key = key
    message, ok = EmbedStart(alice.session, "pc", "", p2p.LinkNow())
    testing.expect(t, ok, message)
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return nodes[0].session.embed.borrow == .ACTIVE
    }))
    testing.expect(t, pc.session.embed.proved[0])
    // and a member who names no device answers no challenge
    alice.session.embed.device_count = 0
    SessionDismiss(alice.session, p2p.LinkNow())
    EmbedChallenge(pc.session, 0)
    testing.expect(t, Until(nodes, proc(nodes: []^Node) -> bool {
        return NoteHas(nodes[0], "you did not name them")
    }))
}

@(test)
EmbedLendNamesTest :: proc(t: ^testing.T) {
    s: ^Session = new(Session)
    defer free(s)
    EmbedLendNamesSet(s, "bob, carol,,")
    testing.expect_value(t, EmbedLendNames(s), "bob, carol")
    EmbedLendNamesSet(s, "dave")
    testing.expect_value(t, EmbedLendNames(s), "dave")
    RemoteSetNames(s, "erin,frank")
    testing.expect_value(t, RemoteNames(s), "erin, frank")
}
