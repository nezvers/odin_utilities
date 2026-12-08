#+build !js
// The person says yes or no to what their own agent wants to do, as at Claude Code's own keyboard. Claude Code asks through an MCP tool
// (--permission-prompt-tool): the bridge (mcp.odin) words the question, the session shows it and holds the call until `--yes tool` or
// `--no tool`. What Claude Code itself lets through (reading in its folder) never gets here.
package ai_messaging

import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:strings"
import "core:testing"

PERMISSION_WAIT_MS :: 10 * 60 * 1000     // an unanswered question is a no
PERMISSION_TEXT_MAX :: 1700

Permission :: struct {
    active: bool,
    socket: net.TCP_Socket,              // the tool call that waits
    since_ms: i64,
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

// A call of the agent asks to be allowed.
PermissionAsk :: proc(s: ^Session, request: ^ControlRequest, now_ms: i64) {
    switch {
    case s.config.agent_allow_all:
        ControlReply(request, "allow")
    case s.config.nobody_to_ask:
        ControlReply(request, "refused: nobody is at this device to say yes (it would need --agent-allow all)")
        SessionNote(s, .INFO, fmt.tprintf("refused, nobody can be asked here (--agent-allow all says yes ahead): %s", request.args))
    case s.permission.active:
        ControlReply(request, "refused: another call waits for an answer")
    case:
        s.permission = {active = true, socket = request.socket, since_ms = now_ms}
        SessionNote(s, .INFO, fmt.tprintf("your agent wants to %s\n--yes tool or --no tool", request.args))
    }
}

@(private = "file")
PermissionEnd :: proc(s: ^Session, reply: string) {
    request: ControlRequest
    request.socket = s.permission.socket
    s.permission.active = false
    ControlReply(&request, reply)
}

// `--yes tool` / `--no tool`, for your own agent or a borrowed one (embed.odin). False: nothing waits.
SessionToolAnswer :: proc(s: ^Session, accept: bool, now_ms: i64) -> bool {
    if s.permission.active {
        PermissionEnd(s, "allow" if accept else "the person said no")
        return true
    }
    return EmbedAnswer(s, accept, now_ms)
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
    testing.expect_value(t, log[0], "approve: run: echo 1\necho 2")
    testing.expect(t, strings.contains(allowed, `\"behavior\":\"allow\"`) && strings.contains(allowed, "5000"), allowed)
    refused, _ := McpHandle(transmute([]byte)string(`{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"approve","arguments":{"tool_name":"Write","input":{"file_path":"a","content":"x"}}}}`), answer, &log)
    testing.expect_value(t, log[1], "approve: write a\n+ x")
    testing.expect(t, strings.contains(refused, `\"behavior\":\"deny\"`) && strings.contains(refused, "the person said no"), refused)
    value, _ := json.parse_string(`{"command":"x"}`, .JSON, false, context.temp_allocator)
    object: json.Object = value.(json.Object)
    object["command"] = json.String(strings.repeat("y", PERMISSION_TEXT_MAX + 100, context.temp_allocator))
    testing.expect(t, strings.contains(PermissionText("Bash", object), "NOT SHOWN: 105 more bytes"))
}
