#+build !js
// The AI agent of a member: a `claude -p` process (Claude Code, non interactive) that is kept open and talked to in stream-json. Lines go in
// as user messages ({"type":"user","message":{...}}), what Claude does comes out as one JSON object per line: this file turns the lines that
// matter (its answers, the tools it calls, the end of a turn, its exit) into AgentEvents for the program.
//
// What the agent is allowed to do is decided here, not by Claude's settings: it starts with NO built in tools (`--tools=`), none of the
// settings, hooks, plugins or MCP servers of the person (`--setting-sources=`, `--strict-mcp-config`), and one MCP server of ours, `amsg`
// (the program itself in --mcp-bridge mode, see mcp.odin), whose tools are say / tell / send / inbox / who. Everything the agent reads from
// other members is text from strangers: with no shell and no file tools the worst a hostile message can do is make it say something.
// `tools` widens that on purpose (for example "Read,Glob" to let it read what was received).
//
// One reader thread per agent (a blocked read must not stop the network) parses the lines and queues the events; AgentPoll is for the
// main loop. Windows note: Odin drops an empty argument from a command line, so options that need an empty value are written as `--x=`.
package ai_messaging

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
@(require) import win32 "core:sys/windows"
import "core:testing"
import "core:thread"
import "core:time"

AGENT_EVENTS :: 64
AGENT_TEXT_MAX :: 1800                   // one event carries at most this much text; a longer answer comes as several events
AGENT_LINE_MAX :: 1 << 20                // a longer line of output is skipped (the init line with a big skill list is about 5 KB)

// Starting a process hands it every inheritable handle that exists at that moment, also the ends of the pipes that another thread has just
// made for ITS child: the pipe then never ends while that other process lives (the reader waits for ever). One start at a time, from making
// the pipes to closing our copies of the child's ends, keeps the pipes of two agents apart. Anything else that starts a process in this
// program while agents may start (the build of a test helper) takes it too.
agent_spawn_mutex: sync.Mutex

AgentState :: enum {
    NONE,
    RUNNING,
    ENDED,
}

AgentEventKind :: enum {
    NONE,
    READY,                               // the session started: text = the model that answers
    TEXT,                                // the agent says something (to the person at the keyboard)
    PARTIAL,                             // a fragment of a TEXT that is still being written (AgentConfig.partial), as it comes: not trimmed
    TOOL,                                // the agent calls a tool: text = name and arguments, short
    TOOL_ERROR,                          // a tool call was refused or failed: text says why
    DONE,                                // the turn is over; `cost` is its price in US dollars; is_error + text when it went wrong
    ENDED,                               // the process is gone (text says how)
    ACTION,                              // a call of one of Claude Code's own tools, as lines for the person (tool_view.odin)
    OUTPUT,                              // the start of what such a call gave back
    THOUGHT,                             // a fragment of the summary of its thinking (AgentConfig.thoughts)
}

// What a turn is busy with, for the person who waits (a screen's activity line).
AgentActivity :: enum {
    THINKING,                            // the model works on what comes next
    WRITING,
    TOOL,
}

// What Claude Code counted for a turn (`usage` of its result line). The cache numbers are part of the context the model read, not of the input_tokens.
Usage :: struct {
    input: i64,
    output: i64,
    cache_read: i64,                     // read from the prompt cache (cheap)
    cache_write: i64,                    // written to it
}

UsageAdd :: proc(total: ^Usage, more: Usage) {
    total.input += more.input
    total.output += more.output
    total.cache_read += more.cache_read
    total.cache_write += more.cache_write
}

UsageAny :: proc(u: Usage) -> bool {
    return u.input + u.output + u.cache_read + u.cache_write > 0
}

// 1234 is "1.2k", 2500000 "2.5M".
UsageCount :: proc(n: i64) -> string {
    switch {
    case n >= 1_000_000:
        return fmt.tprintf("%.1fM", f64(n) / 1e6)
    case n >= 1000:
        return fmt.tprintf("%.1fk", f64(n) / 1e3)
    }
    return fmt.tprintf("%d", n)
}

// "1.2k in, 340 out, 8.0k cached" (cache reads and writes together).
UsageText :: proc(u: Usage) -> string {
    return fmt.tprintf("%s in, %s out, %s cached", UsageCount(u.input), UsageCount(u.output), UsageCount(u.cache_read + u.cache_write))
}

AgentEvent :: struct {
    kind: AgentEventKind,
    is_error: bool,
    streamed: bool,                      // TEXT: its fragments came before it
    interrupted: bool,                   // DONE: the turn was stopped (AgentInterrupt)
    cost: f64,
    usage: Usage,                        // DONE: the tokens of the turn
    text: [AGENT_TEXT_MAX]byte,
    text_length: int,
}

AgentEventText :: proc(event: ^AgentEvent) -> string {
    return string(event.text[:event.text_length])
}

AgentConfig :: struct {
    command: string,                     // "claude" (looked up in PATH) or a full path
    model: string,                       // "haiku", "sonnet", "opus" or a full model id; "" = what Claude Code uses by default
    tools: string,                       // built in tools to allow besides the amsg ones, "Read,Glob" ("" = none)
    working_dir: string,                 // where the agent runs (it has no tool that uses it unless `tools` adds some)
    mcp_config: string,                  // file with the MCP server that gives it the channel (made by the session)
    prompt_file: string,                 // file with the text appended to the system prompt: who it is, what the channel is
    log_file: string,                    // stderr of Claude Code goes here ("" = nowhere)
    partial: bool,                       // also the text while it is being written (PARTIAL events)
    thoughts: bool,                      // and summaries of its thinking (THOUGHT events)
    denied: string,                      // rules Claude Code refuses by itself, "Bash(git push *),..." ("" = none)
    ask: bool,                           // Claude Code asks the channel program before what it would ask a person (permission.odin)
}

Agent :: struct {
    state: AgentState,
    process: os.Process,
    input: ^os.File,
    output: ^os.File,
    log: ^os.File,
    reader: ^thread.Thread,
    mutex: sync.Mutex,
    events: [AGENT_EVENTS]AgentEvent,
    head: int,
    count: int,
    model: [AGENT_MODEL_MAX]byte,        // as asked for
    model_length: int,
    sent: int,                           // messages given to it
    done: int,                           // turns it finished
    history_replay: bool,                // after a typed /compact: the messages it keeps are sent again until the turn ends
    channel_call: bool,                  // the last tool call was one of the channel (its result is not shown); calls made together share it
    block_streamed: bool,                // the reader thread's: fragments of the current text block were passed on
    activity: AgentActivity,             // of the turn in progress; written by the reader thread, read with atomics
    thinking_tokens: i64,                // Claude Code's estimate for that turn, atomic
    interrupting: bool,                  // AgentInterrupt was sent and the turn has not ended yet, atomic
}

// A model name is a word of letters, digits and . _ : - [ ] only: it goes to a command line and comes from other people's requests too.
AgentModelValid :: proc(model: string) -> bool {
    if len(model) > AGENT_MODEL_MAX {
        return false
    }
    for c in transmute([]byte)model {
        ok: bool = c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '.' || c == '_' || c == ':' || c == '-' || c == '[' || c == ']'
        if !ok {
            return false
        }
    }
    return true
}

AgentModel :: proc(agent: ^Agent) -> string {
    return string(agent.model[:agent.model_length])
}

AgentRunning :: proc(agent: ^Agent) -> bool {
    return agent.state == .RUNNING
}

// Turns still being worked on (what was sent and has no answer yet).
AgentBusy :: proc(agent: ^Agent) -> bool {
    return agent.state == .RUNNING && agent.sent > agent.done
}

// Claude Code on Windows may offer its shell as "PowerShell" only, and drops a "Bash" it does not have without a word: a person who allows
// "Bash" means commands, so both are asked for there. Only the plain word: "Bash(git:*)" is a limit that must not become a whole shell.
AgentTools :: proc(tools: string, allocator := context.temp_allocator) -> string {
    when ODIN_OS == .Windows {
        bash, powershell: bool
        rest: string = tools
        for word in strings.split_iterator(&rest, ",") {
            name: string = strings.trim_space(word)
            bash = bash || name == "Bash"
            powershell = powershell || strings.has_prefix(name, "PowerShell")
        }
        if bash && !powershell {
            return fmt.aprintf("%s,PowerShell", tools, allocator = allocator)
        }
    }
    return tools
}

// The command line of the agent: everything is decided here.
AgentCommand :: proc(config: AgentConfig, allocator := context.temp_allocator) -> []string {
    command: [dynamic]string
    command.allocator = allocator
    append(&command, config.command if config.command != "" else "claude")
    append(&command, "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--no-session-persistence")
    append(&command, "--setting-sources=", "--strict-mcp-config", "--mcp-config", config.mcp_config)
    tools: string = AgentTools(config.tools, allocator)
    ahead: string = tools                                // allowed without a question
    if config.ask {
        // "Bash(git:*)" names the tool Bash and is a rule the person wrote: only such rules are allowed ahead
        names, rules: [dynamic]string
        names.allocator, rules.allocator = allocator, allocator
        rest: string = tools
        for word in strings.split_iterator(&rest, ",") {
            bracket: int = strings.index_byte(word, '(')
            append(&names, strings.trim_space(word if bracket < 0 else word[:bracket]))
            if bracket >= 0 {
                append(&rules, strings.trim_space(word))
            }
        }
        tools = strings.join(names[:], ",", allocator)
        ahead = strings.join(rules[:], ",", allocator)
        append(&command, "--permission-prompt-tool", "mcp__amsg__approve")
    }
    append(&command, fmt.aprintf("--tools=%s", tools, allocator = allocator))
    allowed: string = "mcp__amsg" if ahead == "" else fmt.aprintf("mcp__amsg,%s", ahead, allocator = allocator)
    append(&command, "--allowedTools", allowed)
    if config.denied != "" {
        append(&command, "--disallowedTools", config.denied)
    }
    if config.prompt_file != "" {
        append(&command, "--append-system-prompt-file", config.prompt_file)
    }
    if config.model != "" {
        append(&command, "--model", config.model)
    }
    if config.thoughts {
        // (not in `claude --help`; seen with 2.1.341. A version that does not know it ends at once: session.odin starts it again without)
        append(&command, "--thinking-display", "summarized")
    }
    if config.partial {
        append(&command, "--include-partial-messages")
    }
    return command[:]
}

// The passwords of amsg stay with amsg: no process it starts for an agent or for another member gets them.
SecretVariable :: proc(variable: string) -> bool {
    upper: string = strings.to_upper(variable, context.temp_allocator)
    return strings.has_prefix(upper, "AMSG_PASSWORD=") || strings.has_prefix(upper, "AMSG_OWNER_PASSWORD=")
}

// Starts the process. `error` says what is wrong (no Claude Code, a bad model name, ...).
AgentStart :: proc(agent: ^Agent, config: AgentConfig) -> (error: string, ok: bool) {
    if agent.state == .RUNNING {
        return "the agent is already running", false
    }
    if !AgentModelValid(config.model) {
        return "the model name has characters that a model name does not have", false
    }
    agent^ = {}
    agent.model_length = copy(agent.model[:], config.model)
    sync.mutex_lock(&agent_spawn_mutex)
    defer sync.mutex_unlock(&agent_spawn_mutex)
    stdin_read, stdin_write, stdin_error := os.pipe()
    stdout_read, stdout_write, stdout_error := os.pipe()
    if stdin_error != nil || stdout_error != nil {
        return "cannot make the pipes for the agent", false
    }
    if config.log_file != "" {
        agent.log, _ = os.open(config.log_file, {.Write, .Create, .Trunc, .Inheritable})
    }
    // Our ends stay ours. Odin makes both ends of a pipe inheritable on Windows: the agent then holds the write end of its own input and
    // never sees it end when this program is killed, and so would any command started later. (Elsewhere they close at exec.)
    when ODIN_OS == .Windows {
        win32.SetHandleInformation(win32.HANDLE(os.fd(stdin_write)), win32.HANDLE_FLAG_INHERIT, 0)
        win32.SetHandleInformation(win32.HANDLE(os.fd(stdout_read)), win32.HANDLE_FLAG_INHERIT, 0)
    }
    // the environment of the agent is ours plus a mark: a program run in it (amsg, if the agent were given a shell) knows it is not a person
    environment, _ := os.environ(context.temp_allocator)
    marked: [dynamic]string
    marked.allocator = context.temp_allocator
    for variable in environment {
        if !SecretVariable(variable) {
            append(&marked, variable)
        }
    }
    append(&marked, "AMSG_AGENT=1")
    process, start_error := os.process_start({
        working_dir = config.working_dir,
        env = marked[:],
        command = AgentCommand(config),
        stdin = stdin_read,
        stdout = stdout_write,
        stderr = agent.log,
    })
    // our copies of the ends that belong to the child go: the reader sees the end of the output when the child is gone
    os.close(stdin_read)
    os.close(stdout_write)
    if start_error != nil {
        os.close(stdin_write)
        os.close(stdout_read)
        if agent.log != nil {
            os.close(agent.log)
        }
        return fmt.tprintf("cannot start \"%s\" (%v): is Claude Code installed and in the PATH? --agent-cmd gives its path", config.command if config.command != "" else "claude", start_error), false
    }
    agent.process = process
    agent.input = stdin_write
    agent.output = stdout_read
    agent.state = .RUNNING
    agent.reader = thread.create_and_start_with_data(agent, AgentRead)
    return "", true
}

// A user message for the agent.
AgentSend :: proc(agent: ^Agent, text: string) -> bool {
    if agent.state != .RUNNING {
        return false
    }
    line: string = fmt.tprintf(`{{"type":"user","message":{{"role":"user","content":%s}}}}%s`, JsonQuote(text), "\n")
    if _, error := os.write(agent.input, transmute([]byte)line); error != nil {
        return false
    }
    agent.sent += 1
    return true
}

// Stops the turn in progress, as Esc does in Claude Code: it ends with a result of its own, and the agent takes the next message.
AgentInterrupt :: proc(agent: ^Agent) -> bool {
    if !AgentBusy(agent) {
        return false
    }
    sync.atomic_store(&agent.interrupting, true)
    // (the request of the Agent SDK; not in the command line's documentation, seen with 2.1.341)
    line: string = `{"type":"control_request","request_id":"amsg","request":{"subtype":"interrupt"}}` + "\n"
    _, error := os.write(agent.input, transmute([]byte)line)
    return error == nil
}

// Ends the agent: closes its input (Claude Code ends at that), a moment later the process is killed if it is still there.
AgentStop :: proc(agent: ^Agent) {
    if agent.state == .NONE {
        return
    }
    if agent.input != nil {
        os.close(agent.input)
        agent.input = nil
    }
    if agent.state == .RUNNING || agent.state == .ENDED {
        // process_wait gives the handle back itself when the process has ended
        state, wait_error := os.process_wait(agent.process, 1500 * time.Millisecond)
        if wait_error != nil || !state.exited {
            _ = os.process_kill(agent.process)
            _, _ = os.process_wait(agent.process, 3000 * time.Millisecond)
        }
    }
    if agent.reader != nil {
        thread.join(agent.reader)
        thread.destroy(agent.reader)
        agent.reader = nil
    }
    if agent.output != nil {
        os.close(agent.output)
        agent.output = nil
    }
    if agent.log != nil {
        os.close(agent.log)
        agent.log = nil
    }
    agent.state = .NONE
    agent.count = 0
    sync.atomic_store(&agent.interrupting, false)
}

AgentPoll :: proc(agent: ^Agent) -> (event: AgentEvent, ok: bool) {
    sync.mutex_lock(&agent.mutex)
    defer sync.mutex_unlock(&agent.mutex)
    if agent.count == 0 {
        return
    }
    event = agent.events[agent.head]
    agent.head = (agent.head + 1) % AGENT_EVENTS
    agent.count -= 1
    if event.kind == .DONE {
        agent.done += 1
    }
    return event, true
}

@(private)
AgentPush :: proc(agent: ^Agent, kind: AgentEventKind, text: string, is_error: bool = false, cost: f64 = 0, streamed: bool = false, usage: Usage = {}, interrupted: bool = false) {
    for {
        sync.mutex_lock(&agent.mutex)
        if agent.count < AGENT_EVENTS {
            event: ^AgentEvent = &agent.events[(agent.head + agent.count) % AGENT_EVENTS]
            event^ = {kind = kind, is_error = is_error, cost = cost, streamed = streamed, usage = usage, interrupted = interrupted}
            event.text_length = min(len(text), AGENT_TEXT_MAX)
            copy(event.text[:event.text_length], text)
            agent.count += 1
            sync.mutex_unlock(&agent.mutex)
            return
        }
        sync.mutex_unlock(&agent.mutex)
        time.sleep(time.Millisecond)
    }
}

// Long text in pieces that fit an event, cut at a line end when there is one, else at a space. A piece after the first starts with a newline (in
// place of the one, or the space, it was cut at): the text is trimmed before, so a reader knows that it continues the reply and is not a new one.
@(private)
AgentPushText :: proc(agent: ^Agent, kind: AgentEventKind, text: string, streamed: bool = false) {
    rest: string = strings.trim_space(text)
    continued: bool
    for len(rest) > 0 {
        room: int = AGENT_TEXT_MAX - int(continued)
        piece: int = min(len(rest), room)
        skip: int
        if piece < len(rest) {
            cut: int = strings.last_index_byte(rest[:piece + 1], '\n')
            if cut <= piece / 2 {
                cut = strings.last_index_byte(rest[:piece + 1], ' ')
            }
            if cut > piece / 2 {
                piece, skip = cut, 1
            }
            // never in the middle of a UTF-8 sequence
            for piece > 0 && piece < len(rest) && rest[piece] & 0xC0 == 0x80 {
                piece -= 1
            }
        }
        AgentPush(agent, kind, fmt.tprintf("\n%s", rest[:piece]) if continued else rest[:piece], streamed = streamed)
        rest = rest[piece + skip:]
        continued = true
    }
}

// One line of the output of Claude Code. Views into the parsed value are only used before it is deleted.
AgentLine :: proc(agent: ^Agent, line: []byte) {
    value, parse_error := json.parse(line, .JSON, false, context.temp_allocator)
    if parse_error != .None {
        return
    }
    object, is_object := value.(json.Object)
    if !is_object {
        return
    }
    kind, _ := object["type"].(json.String)
    switch kind {
    case "system":
        subtype, _ := object["subtype"].(json.String)
        if subtype == "init" {
            model, _ := object["model"].(json.String)
            AgentPush(agent, .READY, model)
        }
        // (compaction that Claude Code does by itself comes in the middle of a turn: what follows it is new)
        if subtype == "thinking_tokens" {
            // (not in the documentation; seen with 2.1.341) the estimate while the thought itself is not sent
            if delta, _ := object["estimated_tokens_delta"].(json.Float); delta > 0 {
                sync.atomic_add(&agent.thinking_tokens, i64(delta))
            }
        }
        if subtype == "compact_boundary" {
            metadata, _ := object["compact_metadata"].(json.Object)
            trigger, _ := metadata["trigger"].(json.String)
            agent.history_replay = trigger == "manual"
        }
    case "stream_event":
        // only with --include-partial-messages: the text of a block comes in fragments, and the whole block follows as "assistant"
        inner, _ := object["event"].(json.Object)
        inner_kind, _ := inner["type"].(json.String)
        switch inner_kind {
        case "content_block_start":
            agent.block_streamed = false
            block, _ := inner["content_block"].(json.Object)
            switch block_type, _ := block["type"].(json.String); block_type {
            case "thinking", "redacted_thinking":
                sync.atomic_store(&agent.activity, .THINKING)
            case "text":
                sync.atomic_store(&agent.activity, .WRITING)
            case "tool_use":
                sync.atomic_store(&agent.activity, .TOOL)
            }
        case "content_block_delta":
            delta, _ := inner["delta"].(json.Object)
            delta_kind, _ := delta["type"].(json.String)
            if delta_kind == "thinking_delta" {
                if thought, _ := delta["thinking"].(json.String); thought != "" {
                    AgentPush(agent, .THOUGHT, thought[:min(len(thought), AGENT_TEXT_MAX)])
                }
            }
            if delta_kind != "text_delta" {
                return
            }
            rest, _ := delta["text"].(json.String)
            for len(rest) > 0 {
                piece: int = min(len(rest), AGENT_TEXT_MAX)
                for piece > 0 && piece < len(rest) && rest[piece] & 0xC0 == 0x80 {
                    piece -= 1
                }
                if piece == 0 {
                    break
                }
                AgentPush(agent, .PARTIAL, rest[:piece])
                agent.block_streamed = true
                rest = rest[piece:]
            }
        }
    case "assistant":
        if agent.history_replay {
            return                                       // said before: a terminal does not print it again
        }
        message, _ := object["message"].(json.Object)
        blocks, _ := message["content"].(json.Array)
        for block in blocks {
            part, _ := block.(json.Object)
            block_kind, _ := part["type"].(json.String)
            switch block_kind {
            case "text":
                text, _ := part["text"].(json.String)
                AgentPushText(agent, .TEXT, text, agent.block_streamed)
                agent.block_streamed = false             // said of this block only: the next may come whole, without any event before it
            case "tool_use":
                name, _ := part["name"].(json.String)
                input_text: string
                if input, has_input := part["input"]; has_input {
                    if encoded, marshal_error := json.marshal(input, {}, context.temp_allocator); marshal_error == nil {
                        input_text = string(encoded)
                    }
                }
                // the channel's own tools show what they did by themselves (and a lent agent's calls show where they run)
                agent.channel_call = strings.has_prefix(name, "mcp__amsg__")
                if agent.channel_call {
                    AgentPush(agent, .TOOL, fmt.tprintf("%s %s", name, input_text[:min(len(input_text), 300)]))
                } else {
                    arguments, _ := part["input"].(json.Object)
                    AgentPush(agent, .ACTION, ViewCall(name, arguments))
                }
            }
        }
    case "user":
        sync.atomic_store(&agent.activity, .THINKING)    // after a tool the model goes on
        // a tool result that is an error: usually a call that the permissions refused
        message, _ := object["message"].(json.Object)
        // what a slash command prints (/compact: "Compacted") comes as a user message in a tag
        if said, is_text := message["content"].(json.String); is_text {
            for tag in ([2]string{"local-command-stdout", "local-command-stderr"}) {
                rest: string = strings.trim_space(said)
                open_tag: string = fmt.tprintf("<%s>", tag)
                if strings.has_prefix(rest, open_tag) {
                    rest = strings.trim_suffix(rest[len(open_tag):], fmt.tprintf("</%s>", tag))
                    AgentPushText(agent, .TEXT, rest)
                }
            }
        }
        blocks, _ := message["content"].(json.Array)
        for block in blocks {
            part, _ := block.(json.Object)
            block_kind, _ := part["type"].(json.String)
            is_error, _ := part["is_error"].(json.Boolean)
            if block_kind != "tool_result" {
                continue
            }
            // the result is a text, or a list of blocks of it
            text, _ := part["content"].(json.String)
            if pieces, listed := part["content"].(json.Array); listed && len(pieces) > 0 {
                first, _ := pieces[0].(json.Object)
                text, _ = first["text"].(json.String)
            }
            if !agent.channel_call {
                AgentPush(agent, .OUTPUT, ViewLines(text, "", VIEW_LINES), is_error)
            } else if is_error {
                AgentPush(agent, .TOOL_ERROR, text)
            }
        }
    case "conversation_reset":
        AgentPushText(agent, .TEXT, "(conversation cleared)")       // /clear prints nothing: a terminal empties its screen
    case "result":
        sync.atomic_store(&agent.activity, .THINKING)    // for the turn that comes next
        sync.atomic_store(&agent.thinking_tokens, 0)
        agent.history_replay = false
        failed, _ := object["is_error"].(json.Boolean)
        cost, _ := object["total_cost_usd"].(json.Float)
        // an interrupted turn is not a failed one
        subtype, _ := object["subtype"].(json.String)
        interrupted: bool = sync.atomic_exchange(&agent.interrupting, false) && subtype == "error_during_execution"
        failed = failed && !interrupted
        result: string
        if failed {
            result, _ = object["result"].(json.String)
        }
        usage: Usage
        if counted, has_usage := object["usage"].(json.Object); has_usage {
            number :: proc(o: json.Object, name: string) -> i64 {
                #partial switch n in o[name] {
                case json.Integer:
                    return i64(n)
                case json.Float:
                    return i64(n)
                }
                return 0
            }
            usage = {number(counted, "input_tokens"), number(counted, "output_tokens"), number(counted, "cache_read_input_tokens"), number(counted, "cache_creation_input_tokens")}
        }
        AgentPush(agent, .DONE, result, failed, cost, false, usage, interrupted = interrupted)
    }
}

@(private)
AgentRead :: proc(data: rawptr) {
    agent: ^Agent = cast(^Agent)data
    chunk: [4096]byte
    line: [dynamic]byte
    defer delete(line)
    skipping: bool
    for {
        read, error := os.read(agent.output, chunk[:])
        if error != nil || read <= 0 {
            break
        }
        for b in chunk[:read] {
            if b == '\n' {
                if !skipping && len(line) > 0 {
                    AgentLine(agent, line[:])
                    free_all(context.temp_allocator)
                }
                clear(&line)
                skipping = false
            } else if !skipping {
                if len(line) >= AGENT_LINE_MAX {
                    skipping = true
                    clear(&line)
                } else {
                    append(&line, b)
                }
            }
        }
    }
    AgentPush(agent, .ENDED, "the agent process ended")
    agent.state = .ENDED
}

// ---------------------------------------------------------------------------------------------------------------- JSON text

// A string as a JSON string literal (temp allocator).
JsonQuote :: proc(text: string) -> string {
    builder: strings.Builder
    strings.builder_init(&builder, context.temp_allocator)
    strings.write_byte(&builder, '"')
    for i in 0 ..< len(text) {
        c: u8 = text[i]
        switch c {
        case '"':
            strings.write_string(&builder, `\"`)
        case '\\':
            strings.write_string(&builder, `\\`)
        case '\n':
            strings.write_string(&builder, `\n`)
        case '\r':
            strings.write_string(&builder, `\r`)
        case '\t':
            strings.write_string(&builder, `\t`)
        case:
            if c < 32 {
                fmt.sbprintf(&builder, `\u%04x`, int(c))
            } else {
                strings.write_byte(&builder, c)
            }
        }
    }
    strings.write_byte(&builder, '"')
    return strings.to_string(builder)
}

// ---------------------------------------------------------------------------------------------------------------- tests

@(test)
AgentModelTest :: proc(t: ^testing.T) {
    for good in ([?]string{"", "haiku", "sonnet", "opus", "claude-haiku-5-5", "claude-opus-5-5[1m]", "claude-sonnet-4-20250514"}) {
        testing.expectf(t, AgentModelValid(good), "%q", good)
    }
    for bad in ([?]string{"a b", "haiku;rm", "x\"y", "--model", "a\nb", "$(x)", "name/with/slash"}) {
        // "--model" is made of allowed characters: a model name that looks like an option is harmless as an argument of --model, but refuse it
        // anyway when it starts with a dash
        valid: bool = AgentModelValid(bad) && !strings.has_prefix(bad, "-")
        testing.expectf(t, !valid, "%q", bad)
    }
    testing.expect(t, !AgentModelValid(strings.repeat("a", AGENT_MODEL_MAX + 1, context.temp_allocator)))
}

@(test)
AgentCommandTest :: proc(t: ^testing.T) {
    plain: []string = AgentCommand({command = "claude", model = "haiku", mcp_config = "c.json", prompt_file = "p.txt"})
    joined: string = strings.join(plain, " ", context.temp_allocator)
    testing.expect(t, strings.has_prefix(joined, "claude -p --input-format stream-json --output-format stream-json"))
    testing.expect(t, !strings.contains(joined, "--include-partial-messages"))
    streaming: string = strings.join(AgentCommand({mcp_config = "m.json", partial = true}), " ", context.temp_allocator)
    testing.expect(t, strings.has_suffix(streaming, " --include-partial-messages"))
    testing.expect(t, strings.contains(joined, "--setting-sources= --strict-mcp-config --mcp-config c.json --tools= --allowedTools mcp__amsg"))
    testing.expect(t, strings.contains(joined, "--append-system-prompt-file p.txt --model haiku"))
    for argument in plain {
        testing.expect(t, argument != "")                                   // an empty argument would be dropped on Windows
    }
    wider: string = strings.join(AgentCommand({tools = "Read,Glob", mcp_config = "c.json"}), " ", context.temp_allocator)
    testing.expect(t, strings.contains(wider, "--tools=Read,Glob --allowedTools mcp__amsg,Read,Glob"))
    testing.expect(t, !strings.contains(wider, "--model"))
    asking: string = strings.join(AgentCommand({tools = "Read,Edit,Bash(git:*)", mcp_config = "c.json", ask = true}), " ", context.temp_allocator)
    testing.expect(t, strings.contains(asking, "--permission-prompt-tool mcp__amsg__approve --tools=Read,Edit,Bash --allowedTools mcp__amsg,Bash(git:*)"), asking)
    shell: string = "Read,Bash,PowerShell" if ODIN_OS == .Windows else "Read,Bash"
    testing.expect_value(t, AgentTools("Read,Bash"), shell)
    testing.expect_value(t, AgentTools("Bash(git:*)"), "Bash(git:*)")          // a limited shell stays limited
    testing.expect_value(t, AgentTools("Bash,PowerShell"), "Bash,PowerShell")
}

// Lines that Claude Code printed for a real session (shortened), through AgentLine.
@(test)
AgentLineTest :: proc(t: ^testing.T) {
    agent: ^Agent = new(Agent)
    defer free(agent)
    lines: []string = {
        `{"type":"system","subtype":"init","cwd":"x","model":"claude-haiku-5-5","tools":[]}`,
        `{"type":"rate_limit_event","rate_limit_info":{}}`,
        `not json at all`,
        `{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"","signature":"abc"},{"type":"text","text":"Hi there!"}]}}`,
        `{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"mcp__amsg__say","input":{"text":"hello group"}}]}}`,
        `{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"permission denied","is_error":true,"tool_use_id":"t1"}]}}`,
        `{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"fine","tool_use_id":"t1"}]}}`,
        `{"type":"result","subtype":"success","is_error":false,"result":"Hi there!","total_cost_usd":0.00062679,"usage":{"input_tokens":12,"output_tokens":340,"cache_read_input_tokens":8000,"cache_creation_input_tokens":1500}}`,
        `{"type":"result","subtype":"error_during_execution","is_error":true,"result":"it broke","total_cost_usd":0.5}`,
    }
    for line in lines {
        AgentLine(agent, transmute([]byte)line)
        free_all(context.temp_allocator)
    }
    expected: [7]struct {
        kind: AgentEventKind,
        text: string,
    } = {
        {.READY, "claude-haiku-5-5"},
        {.TEXT, "Hi there!"},
        {.TOOL, `mcp__amsg__say {"text":"hello group"}`},
        {.TOOL_ERROR, "permission denied"},
        {.DONE, ""},
        {.DONE, "it broke"},
        {.NONE, ""},
    }
    for want, i in expected[:6] {
        event, ok := AgentPoll(agent)
        testing.expectf(t, ok, "event %d is missing", i)
        testing.expect_value(t, event.kind, want.kind)
        testing.expect_value(t, AgentEventText(&event), want.text)
        if i == 4 {
            testing.expect(t, !event.is_error && event.cost > 0.0006 && event.cost < 0.0007)
            testing.expect_value(t, event.usage, Usage{12, 340, 8000, 1500})
            testing.expect_value(t, UsageText(event.usage), "12 in, 340 out, 9.5k cached")
        }
        if i == 5 {
            testing.expect(t, event.is_error)
        }
    }
    _, more := AgentPoll(agent)
    testing.expect(t, !more)

    // a long answer comes as several events that together hold all of it
    long: string = strings.repeat("word ", 1000, context.temp_allocator)
    AgentPushText(agent, .TEXT, long)
    total: int
    pieces: int
    for {
        event, ok := AgentPoll(agent)
        if !ok {
            break
        }
        total += event.text_length
        pieces += 1
        testing.expect(t, event.text_length <= AGENT_TEXT_MAX)
    }
    testing.expect(t, pieces >= 3 && total >= 4900)

    // cut at line ends, the pieces together are the text as it was, indentation and empty lines too
    indented: string = strings.repeat("    an indented line of a long reply\n\n", 200, context.temp_allocator)
    AgentPushText(agent, .TEXT, indented)
    joined: strings.Builder = strings.builder_make(context.temp_allocator)
    for count := 0; ; count += 1 {
        event, ok := AgentPoll(agent)
        if !ok {
            break
        }
        testing.expect_value(t, strings.has_prefix(AgentEventText(&event), "\n"), count > 0)
        strings.write_string(&joined, AgentEventText(&event))
    }
    testing.expect_value(t, strings.to_string(joined), strings.trim_space(indented))
}

@(test)
JsonQuoteTest :: proc(t: ^testing.T) {
    testing.expect_value(t, JsonQuote("plain"), `"plain"`)
    testing.expect_value(t, JsonQuote("a \"quoted\" \\ line\nnext\ttab"), `"a \"quoted\" \\ line\nnext\ttab"`)
    testing.expect_value(t, JsonQuote("\x01"), `"\u0001"`)
    testing.expect_value(t, JsonQuote("héllo ✓"), `"héllo ✓"`)
}

// What the death of this program does to the pipes: its end of the agent's input closes, and nothing else. The agent has to notice, else
// it runs on for hours (it did on Windows, where it had inherited that very end).
@(test)
AgentEndsWithItsInputTest :: proc(t: ^testing.T) {
    fake: string = FakeAgent()
    testing.expect(t, fake != "")
    if fake == "" {
        return
    }
    agent: ^Agent = new(Agent)
    defer free(agent)
    message, ok := AgentStart(agent, {command = fake, mcp_config = "none"})
    testing.expect(t, ok, message)
    if !ok {
        return
    }
    defer AgentStop(agent)
    wait :: proc(agent: ^Agent, kind: AgentEventKind) -> bool {
        for start := time.tick_now(); time.tick_since(start) < 10 * time.Second; {
            if event, polled := AgentPoll(agent); polled && event.kind == kind {
                return true
            }
            time.sleep(time.Millisecond)
        }
        return false
    }
    testing.expect(t, wait(agent, .READY))
    os.close(agent.input)
    agent.input = nil
    testing.expect(t, wait(agent, .ENDED), "the agent did not see the end of its input")
}

// A slash command (/usage) answers with a whole text and no fragments: it is not on the screen yet, whatever was streamed before it.
@(test)
AgentInterruptedTest :: proc(t: ^testing.T) {
    agent: ^Agent = new(Agent)
    defer free(agent)
    feed :: proc(agent: ^Agent, line: string) {
        AgentLine(agent, transmute([]byte)line)
    }
    feed(agent, `{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"I am"}}}`)
    agent.interrupting = true
    feed(agent, `{"type":"result","subtype":"error_during_execution","is_error":true,"total_cost_usd":0.01}`)
    event, _ := AgentPoll(agent)
    testing.expect_value(t, event.kind, AgentEventKind.THOUGHT)
    testing.expect_value(t, AgentEventText(&event), "I am")
    event, _ = AgentPoll(agent)
    testing.expect(t, event.kind == .DONE && event.interrupted && !event.is_error)
    command: string = strings.join(AgentCommand({thoughts = true}), " ", context.temp_allocator)
    testing.expect(t, strings.contains(command, "--thinking-display summarized"))
}

@(test)
AgentActivityTest :: proc(t: ^testing.T) {
    agent: ^Agent = new(Agent)
    defer free(agent)
    feed :: proc(agent: ^Agent, line: string) {
        AgentLine(agent, transmute([]byte)line)
    }
    feed(agent, `{"type":"system","subtype":"thinking_tokens","estimated_tokens":50,"estimated_tokens_delta":50}`)
    feed(agent, `{"type":"system","subtype":"thinking_tokens","estimated_tokens":204,"estimated_tokens_delta":154}`)
    testing.expect_value(t, agent.thinking_tokens, 204)
    feed(agent, `{"type":"stream_event","event":{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","name":"Read"}}}`)
    testing.expect_value(t, agent.activity, AgentActivity.TOOL)
    feed(agent, `{"type":"user","message":{"content":[{"type":"tool_result","content":"ok"}]}}`)
    testing.expect_value(t, agent.activity, AgentActivity.THINKING)
    feed(agent, `{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}}`)
    testing.expect_value(t, agent.activity, AgentActivity.WRITING)
    feed(agent, `{"type":"result","subtype":"success","total_cost_usd":0.01}`)
    testing.expect_value(t, agent.thinking_tokens, 0)
    testing.expect_value(t, agent.activity, AgentActivity.THINKING)
}

@(test)
AgentWholeTextAfterStreamTest :: proc(t: ^testing.T) {
    agent: ^Agent = new(Agent)
    defer free(agent)
    lines: []string = {
        `{"type":"stream_event","event":{"type":"content_block_start","index":0}}`,
        `{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hi"}}}`,
        `{"type":"assistant","message":{"content":[{"type":"text","text":"Hi"}]}}`,
        `{"type":"stream_event","event":{"type":"content_block_stop","index":0}}`,
        `{"type":"result","subtype":"success","is_error":false,"result":"Hi"}`,
        `{"type":"assistant","message":{"content":[{"type":"text","text":"Current session: 8% used"}]}}`,
        `{"type":"system","subtype":"compact_boundary","compact_metadata":{"trigger":"manual"}}`,
        `{"type":"user","message":{"role":"user","content":"This session is being continued"},"isSynthetic":true}`,
        `{"type":"assistant","message":{"content":[{"type":"text","text":"Current session: 8% used"}]}}`,
        `{"type":"user","message":{"role":"user","content":"<local-command-stdout>Compacted </local-command-stdout>"},"isReplay":true}`,
        `{"type":"conversation_reset"}`,
    }
    said: [dynamic]string
    said.allocator = context.temp_allocator
    for line in lines {
        AgentLine(agent, transmute([]byte)line)
    }
    seen: int
    for {
        event, ok := AgentPoll(agent)
        if !ok {
            break
        }
        if event.kind == .TEXT {
            testing.expectf(t, event.streamed == (seen == 0), "text %d streamed %v", seen, event.streamed)
            append(&said, strings.clone(AgentEventText(&event), context.temp_allocator))
            seen += 1
        }
    }
    testing.expect_value(t, strings.join(said[:], "|", context.temp_allocator), "Hi|Current session: 8% used|Compacted|(conversation cleared)")
}
