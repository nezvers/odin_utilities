#+build !js
// The person says yes or no to what their own agent wants to do, as at Claude Code's own keyboard. Claude Code asks through an MCP tool
// (--permission-prompt-tool): the bridge (mcp.odin) words the question, the session shows it and holds the call until `--yes tool` or
// `--no tool`. What Claude Code itself lets through (reading in its folder) never gets here.
package ai_messaging

import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:testing"

PERMISSION_WAIT_MS :: 10 * 60 * 1000     // an unanswered question is a no
PERMISSION_TEXT_MAX :: 1700
PERMISSION_SUBJECT_MAX :: 16000          // the rules see all of a command, also what is too long to show

Permission :: struct {
    active: bool,
    socket: net.TCP_Socket,              // the tool call that waits
    since_ms: i64,
    kind: QuestionKind,                  // what the rules of question.odin look at
    subject: [PERMISSION_SUBJECT_MAX]byte,
    subject_length: int,
    folder: [600]byte,                   // the agent's
    folder_length: int,
}

// What the agent wants, in full where it fits: what is approved must be what was read (temp allocator).
PermissionText :: proc(name: string, input: json.Object) -> string {
    text: string
    if command, is_text := input["command"].(json.String); is_text && (name == "Bash" || name == "PowerShell") {
        text = fmt.tprintf("run: %s", RemoteClean(command))
    } else {
        text = strings.trim_prefix(ViewCall(name, input), "agent: ")
        if path, has_path := input["file_path"].(json.String); has_path && name == "Read" {
            text = fmt.tprintf("read %s", RemoteClean(path))
        }
    }
    if len(text) <= PERMISSION_TEXT_MAX {
        return text
    }
    cut: int = PERMISSION_TEXT_MAX
    for cut > 0 && text[cut] & 0xC0 == 0x80 {
        cut -= 1
    }
    return fmt.tprintf("%s\n(NOT SHOWN: %d more bytes of it)", text[:cut], len(text) - cut)
}

// What the bridge sends: the kind, what rules look at, what the person reads. A command too long to be shown whole has no subject, so that
// no rule covers what was not read.
PermissionRequest :: proc(name: string, input: json.Object) -> string {
    kind: QuestionKind = .OTHER
    subject: string
    switch name {
    case "Bash", "PowerShell":
        kind = .RUN
        subject, _ = input["command"].(json.String)
    case "Edit", "Write":
        kind = .CHANGE
        subject, _ = input["file_path"].(json.String)
    case "Read":
        kind = .READ
        subject, _ = input["file_path"].(json.String)
    case "Grep", "Glob":
        // a search reads what is under its path (the working folder when it has none)
        kind = .READ
        subject, _ = input["path"].(json.String)
        if subject == "" {
            subject = "."
        }
    }
    if len(subject) > PERMISSION_SUBJECT_MAX || strings.contains_rune(subject, 0) {
        kind, subject = .OTHER, ""
    }
    return strings.join({fmt.tprint(int(kind)), subject, PermissionText(name, input)}, "\x00", context.temp_allocator)
}

// A call of the agent asks to be allowed.
PermissionAsk :: proc(s: ^Session, request: ^ControlRequest, now_ms: i64) {
    fields: []string = strings.split_n(request.args, "\x00", 3, context.temp_allocator)
    if len(fields) != 3 {
        ControlReply(request, "refused: not a question")
        return
    }
    kind: QuestionKind = .OTHER
    switch fields[0] {
    case "1":
        kind = .RUN
    case "2":
        kind = .CHANGE
    case "3":
        kind = .READ
    }
    subject, what: string = fields[1], fields[2]
    folder, error := os.get_absolute_path(s.config.agent_dir, context.temp_allocator)
    if error != nil {
        folder = s.config.agent_dir
    }
    RulesUse(&s.rules, folder)
    if kind == .CHANGE {
        // a rule for changes is for the agent's own folder only
        if _, within := PathWithin(folder, subject); !within {
            kind = .OTHER
        }
    }
    verdict: RuleVerdict = RulesJudge(&s.rules, folder, kind, subject)
    switch {
    case verdict == .DENY:
        ControlReply(request, "refused by a rule of the person (never): do not try it another way")
        SessionNote(s, .INFO, fmt.tprintf("refused by your rule: %s", what))
    case verdict == .ALLOW:
        ControlReply(request, "allow")
    case s.config.agent_allow_all && verdict != .ASK:
        ControlReply(request, "allow")
    case s.config.nobody_to_ask:
        ControlReply(request, "refused: nobody is at this device to say yes (it would need --agent-allow all)")
        SessionNote(s, .INFO, fmt.tprintf("refused, nobody can be asked here (--agent-allow all says yes ahead): %s", what))
    case s.permission.active:
        ControlReply(request, "refused: another call waits for an answer")
    case:
        s.permission = {active = true, socket = request.socket, since_ms = now_ms, kind = kind}
        s.permission.subject_length = copy(s.permission.subject[:], subject)
        s.permission.folder_length = copy(s.permission.folder[:], folder)
        RulesAsked(&s.rules, folder, kind, subject)
        SessionNote(s, .INFO, QuestionText(&s.rules, folder, kind, subject, what, s.config.compact))
    }
}

@(private = "file")
PermissionEnd :: proc(s: ^Session, reply: string) {
    request: ControlRequest
    request.socket = s.permission.socket
    s.permission.active = false
    ControlReply(&request, reply)
}

// `--yes tool` / `--no tool`, for your own agent or a borrowed one (embed.odin). False: nothing waits. A no without a reason ends the agent's turn: it
// has nothing to answer to.
SessionToolAnswer :: proc(s: ^Session, accept: bool, now_ms: i64, reason: string = "") -> bool {
    if s.permission.active {
        PermissionEnd(s, "allow" if accept else ("the person said no. Stop here and wait for what they say." if reason == "" else fmt.tprintf("the person said no: %s", reason)))
        if !accept && reason == "" {
            AgentInterrupt(&s.agent)                     // after the answer, which stays in what it knows
        }
        return true
    }
    return EmbedAnswer(s, accept, now_ms, reason)
}

// Every frame: a question nobody answers, or whose agent is gone, ends as a no.
PermissionUpdate :: proc(s: ^Session, now_ms: i64) {
    if !s.permission.active {
        return
    }
    if !AgentRunning(&s.agent) {
        PermissionEnd(s, "the agent was stopped")
    } else if now_ms - s.permission.since_ms > PERMISSION_WAIT_MS {
        PermissionEnd(s, "the person did not answer")
        SessionNote(s, .INFO, "no answer: your agent was told no")
    }
}

@(test)
PermissionTest :: proc(t: ^testing.T) {
    // the question and what Claude Code gets back
    log: [dynamic]string
    log.allocator = context.temp_allocator
    answer :: proc(user: rawptr, command: string, args: string) -> (string, bool) {
        append(cast(^[dynamic]string)user, fmt.tprintf("%s: %s", command, args))
        return "allow" if strings.contains(args, "echo") else "the person said no", true
    }
    allowed, _ := McpHandle(transmute([]byte)string(`{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"approve","arguments":{"tool_name":"Bash","input":{"command":"echo 1\necho 2","timeout":5000}}}}`), answer, &log)
    testing.expect_value(t, log[0], "approve: 1\x00echo 1\necho 2\x00run: echo 1\necho 2")
    testing.expect(t, strings.contains(allowed, `\"behavior\":\"allow\"`) && strings.contains(allowed, "5000"), allowed)
    refused, _ := McpHandle(transmute([]byte)string(`{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"approve","arguments":{"tool_name":"Write","input":{"file_path":"a","content":"x"}}}}`), answer, &log)
    testing.expect_value(t, log[1], "approve: 2\x00a\x00write a\n+ x")
    testing.expect(t, strings.contains(refused, `\"behavior\":\"deny\"`) && strings.contains(refused, "the person said no"), refused)
    value, _ := json.parse_string(`{"command":"x"}`, .JSON, false, context.temp_allocator)
    object: json.Object = value.(json.Object)
    object["command"] = json.String(strings.repeat("y", PERMISSION_TEXT_MAX + 100, context.temp_allocator))
    testing.expect(t, strings.contains(PermissionText("Bash", object), "NOT SHOWN: 105 more bytes"))
    // a search is a read of what is under its path (the working folder without one), so Read(...) rules judge it
    for name in ([]string{"Grep", "Glob"}) {
        searched, _ := json.parse_string(`{"pattern":"key","path":"secrets"}`, .JSON, false, context.temp_allocator)
        testing.expect(t, strings.has_prefix(PermissionRequest(name, searched.(json.Object)), "3\x00secrets\x00"))
        bare, _ := json.parse_string(`{"pattern":"key"}`, .JSON, false, context.temp_allocator)
        testing.expect(t, strings.has_prefix(PermissionRequest(name, bare.(json.Object)), "3\x00.\x00"))
    }
}
