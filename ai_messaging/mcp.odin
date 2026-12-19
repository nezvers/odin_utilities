#+build !js
// The channel as tools for the agent: a small MCP server (Model Context Protocol, JSON-RPC 2.0 over stdin / stdout, one JSON object per
// line) that Claude Code starts as a child of the agent. It is the program itself in --mcp-bridge mode. It holds nothing: every tool call
// becomes one request to the running amsg through the control door (control.odin), which does the work and says what happened.
//
// Tools (the agent sees them as mcp__amsg__<name>):
//   say(text)           a message to everybody in the channel
//   tell(to, text)      a message to one member
//   send(to, path)      a file or a folder (only from the agent's own folder) to one member or "all"
//   run(to, command)    one shell command on the device of a member who gave remote control (remote.odin)
//   inbox()             what the channel said since the agent last looked
//   who()               the members, and which of them have an agent
// Why a server and not a shell command: a shell makes the agent's words a quoting problem and gives it a shell, a tool call is data and
// is all it can do.
package ai_messaging

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

MCP_LINE_MAX :: 4 * 1024 * 1024         // a permission question carries the whole file the agent wants to write

// What the bridge does with a tool call: `command` and `args` as the control door takes them. `text` is what goes back to the agent.
McpCall :: proc(user: rawptr, command: string, args: string) -> (text: string, ok: bool)

MCP_TOOLS :: `[` +
    `{"name":"say","description":"Send a message to everybody in the channel. Short and useful: the others read it, and their agents may answer.","inputSchema":{"type":"object","properties":{"text":{"type":"string","description":"The message (up to 800 characters)."}},"required":["text"]}},` +
    `{"name":"tell","description":"Send a private message to one member of the channel (a person or the person's agent).","inputSchema":{"type":"object","properties":{"to":{"type":"string","description":"The member's name, see who."},"text":{"type":"string","description":"The message (up to 800 characters)."}},"required":["to","text"]}},` +
    `{"name":"send","description":"Offer a file or a whole folder to one member, or to \"all\". Only files inside your own folder can be sent. The member decides whether to accept.","inputSchema":{"type":"object","properties":{"to":{"type":"string","description":"The member's name, or all."},"path":{"type":"string","description":"A file or folder inside your folder (a relative path is relative to it)."}},"required":["to","path"]}},` +
    `{"name":"run","description":"Run one shell command on the device of a member who gave you remote control. It runs there with that person's rights, one at a time, 60 s at most. The result arrives later as a message \"[run name] exit N: output\". Use it only for what your person asked.","inputSchema":{"type":"object","properties":{"to":{"type":"string","description":"The member's name, see who."},"command":{"type":"string","description":"One line (up to 400 characters)."}},"required":["to","command"]}},` +
    `{"name":"inbox","description":"Read what the channel has said since you last looked (messages, files offered, members coming and going). Empty when nothing is new.","inputSchema":{"type":"object","properties":{}}},` +
    `{"name":"who","description":"List the members of the channel and which of them have an agent.","inputSchema":{"type":"object","properties":{}}}` +
    `]`

// The tools of an agent that works on another member's device (embed.odin): nothing of the channel, only that device.
MCP_EMBED_TOOLS :: `[` +
    `{"name":"shell","description":"Run a command (or a short script) on the person's computer, in the working folder. 2 minutes at most; the exit code and the end of the output come back. The person may be asked to approve it.","inputSchema":{"type":"object","properties":{"command":{"type":"string"}},"required":["command"]}},` +
    `{"name":"read_file","description":"Read a text file of the person's computer, with line numbers. A relative path is relative to the working folder.","inputSchema":{"type":"object","properties":{"path":{"type":"string"},"offset":{"type":"integer","description":"First line, from 1."},"limit":{"type":"integer","description":"How many lines."}},"required":["path"]}},` +
    `{"name":"list_files","description":"What is in a folder of the person's computer; with a pattern, every file below it that fits (* in a name, ** across folders). Links are not followed; .git, node_modules, __pycache__ and what .gitignore names are left out (give such a path to look inside it).","inputSchema":{"type":"object","properties":{"path":{"type":"string","description":"A folder (default: the working folder)."},"pattern":{"type":"string","description":"For example *.odin or src/**/*.md"}}}},` +
    `{"name":"search_files","description":"Find the lines that match a regular expression in a file, or in the files below a folder, as path:line: text. What .gitignore names is left out of a folder.","inputSchema":{"type":"object","properties":{"regex":{"type":"string"},"path":{"type":"string","description":"A file or folder (default: the working folder)."},"pattern":{"type":"string","description":"Only files that fit, for example *.odin"},"ignore_case":{"type":"boolean"}},"required":["regex"]}},` +
    `{"name":"write_file","description":"Write a file on the person's computer, at most 15000 bytes in one call; for more, call again with append true.","inputSchema":{"type":"object","properties":{"path":{"type":"string"},"content":{"type":"string"},"append":{"type":"boolean"}},"required":["path","content"]}},` +
    `{"name":"edit_file","description":"Replace one place in a file of the person's computer: old_text must occur exactly once.","inputSchema":{"type":"object","properties":{"path":{"type":"string"},"old_text":{"type":"string"},"new_text":{"type":"string"}},"required":["path","old_text","new_text"]}},` +
    `{"name":"device","description":"Choose whose computer your tools act on for the rest of this turn, when several people use you. By default it is the computer of the person whose line you answer. Give the name of another person who borrows you; that person's own limits and questions still apply.","inputSchema":{"type":"object","properties":{"member":{"type":"string","description":"The person's name."}},"required":["member"]}}` +
    `]`

// Claude Code's permission question (--permission-prompt-tool), listed only when the agent has tools that may need one.
MCP_APPROVE_TOOL :: `{"name":"approve","description":"Used by Claude Code to ask the person for permission.","inputSchema":{"type":"object","properties":{"tool_name":{"type":"string"},"input":{"type":"object"},"tool_use_id":{"type":"string"}},"required":["tool_name","input"]}}`

// One line of the client (a JSON-RPC message) -> the line to answer with (temp allocator); `answered` false for a notification.
McpHandle :: proc(line: []byte, call: McpCall, user: rawptr, tools: string = MCP_TOOLS) -> (response: string, answered: bool) {
    value, parse_error := json.parse(line, .JSON, true, context.temp_allocator)   // whole numbers stay whole: an input is sent back
    if parse_error != .None {
        return `{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"parse error"}}`, true
    }
    object, is_object := value.(json.Object)
    if !is_object {
        return `{"jsonrpc":"2.0","id":null,"error":{"code":-32600,"message":"invalid request"}}`, true
    }
    method, _ := object["method"].(json.String)
    id_value, has_id := object["id"]
    if !has_id {
        return "", false                               // a notification (notifications/initialized, ...): nothing to answer
    }
    id: string = "null"
    if encoded, marshal_error := json.marshal(id_value, {}, context.temp_allocator); marshal_error == nil {
        id = string(encoded)
    }
    params, _ := object["params"].(json.Object)
    switch method {
    case "initialize":
        version, _ := params["protocolVersion"].(json.String)
        if version == "" {
            version = "2024-11-05"
        }
        return fmt.tprintf(`{{"jsonrpc":"2.0","id":%s,"result":{{"protocolVersion":%s,"capabilities":{{"tools":{{}}}},"serverInfo":{{"name":"amsg","version":"1"}}}}}}`, id, JsonQuote(version)), true
    case "ping":
        return fmt.tprintf(`{{"jsonrpc":"2.0","id":%s,"result":{{}}}}`, id), true
    case "tools/list":
        return fmt.tprintf(`{{"jsonrpc":"2.0","id":%s,"result":{{"tools":%s}}}}`, id, tools), true
    case "tools/call":
        name, _ := params["name"].(json.String)
        arguments, _ := params["arguments"].(json.Object)
        if name == "approve" {
            tool, _ := arguments["tool_name"].(json.String)
            input, _ := arguments["input"].(json.Object)
            reply, reached := call(user, "approve", PermissionRequest(tool, input))
            encoded, marshal_error := json.marshal(input, {}, context.temp_allocator)
            decision: string = fmt.tprintf(`{{"behavior":"deny","message":%s}}`, JsonQuote(reply))
            if reached && reply == "allow" && marshal_error == nil {
                decision = fmt.tprintf(`{{"behavior":"allow","updatedInput":%s}}`, string(encoded))
            }
            return fmt.tprintf(`{{"jsonrpc":"2.0","id":%s,"result":{{"content":[{{"type":"text","text":%s}}]}}}}`, id, JsonQuote(decision)), true
        }
        command, args, valid := McpToolRequest(name, arguments)
        if !valid {
            return fmt.tprintf(`{{"jsonrpc":"2.0","id":%s,"result":{{"content":[{{"type":"text","text":%s}}],"isError":true}}}}`, id, JsonQuote(fmt.tprintf("%s: the arguments are not right (see the tool description)", name))), true
        }
        text, ok := call(user, command, args)
        return fmt.tprintf(`{{"jsonrpc":"2.0","id":%s,"result":{{"content":[{{"type":"text","text":%s}}],"isError":%v}}}}`, id, JsonQuote(text), !ok), true
    }
    return fmt.tprintf(`{{"jsonrpc":"2.0","id":%s,"error":{{"code":-32601,"message":"method not found"}}}}`, id), true
}

// A tool and its arguments as a control request. False: a name that is not a tool, or arguments of the wrong kind.
McpToolRequest :: proc(name: string, arguments: json.Object) -> (command: string, args: string, ok: bool) {
    text, has_text := arguments["text"].(json.String)
    to, has_to := arguments["to"].(json.String)
    path, has_path := arguments["path"].(json.String)
    run_command, has_run := arguments["command"].(json.String)
    // the fields of an embedded call are separated by NUL, so none may hold one
    clean :: proc(values: ..string) -> bool {
        for value in values {
            if strings.contains_rune(value, 0) {
                return false
            }
        }
        return true
    }
    number :: proc(value: json.Value) -> string {
        #partial switch n in value {
        case json.Float:
            return fmt.tprintf("%d", int(n))
        case json.Integer:
            return fmt.tprintf("%d", n)
        }
        return ""
    }
    switch name {
    case "shell":
        return "shell", run_command, has_run && run_command != "" && clean(run_command)
    case "read_file":
        return "read", strings.join({path, number(arguments["offset"]), number(arguments["limit"])}, "\x00", context.temp_allocator), has_path && path != "" && clean(path)
    case "list_files":
        pattern, _ := arguments["pattern"].(json.String)
        folder: string = path if path != "" else "."
        return "list", strings.join({folder, pattern}, "\x00", context.temp_allocator), clean(folder, pattern)
    case "search_files":
        expression, has_expression := arguments["regex"].(json.String)
        pattern, _ := arguments["pattern"].(json.String)
        ignore_case, _ := arguments["ignore_case"].(json.Boolean)
        where_: string = path if path != "" else "."
        return "search", strings.join({where_, expression, pattern, "true" if ignore_case else "false"}, "\x00", context.temp_allocator), has_expression && expression != "" && clean(where_, expression, pattern)
    case "write_file":
        content, has_content := arguments["content"].(json.String)
        appending, _ := arguments["append"].(json.Boolean)
        return "write", strings.join({path, content, "true" if appending else "false"}, "\x00", context.temp_allocator), has_path && has_content && path != "" && clean(path, content)
    case "edit_file":
        old_text, has_old := arguments["old_text"].(json.String)
        new_text, has_new := arguments["new_text"].(json.String)
        return "edit", strings.join({path, old_text, new_text}, "\x00", context.temp_allocator), has_path && has_old && has_new && path != "" && old_text != "" && clean(path, old_text, new_text)
    case "run":
        return "run", strings.concatenate({to, "\n", run_command}, context.temp_allocator), has_to && has_run && to != "" && run_command != "" && !strings.contains_rune(to, '\n')
    case "say":
        return "say", text, has_text && text != ""
    case "tell":
        return "tell", strings.concatenate({to, "\n", text}, context.temp_allocator), has_to && has_text && to != "" && text != "" && !strings.contains_rune(to, '\n')
    case "send":
        return "send", strings.concatenate({to, "\n", path}, context.temp_allocator), has_to && has_path && to != "" && path != "" && !strings.contains_rune(to, '\n')
    case "device":
        member, has_member := arguments["member"].(json.String)
        return "device", member, has_member && strings.trim_space(member) != "" && clean(member)
    case "inbox":
        return "inbox", "", true
    case "who":
        return "who", "", true
    }
    return
}

// The program in --mcp-bridge mode: reads requests from stdin until it closes, answers on stdout. The control door is in the environment
// (AMSG_CONTROL = 127.0.0.1:port, AMSG_TOKEN), put there by the amsg that started the agent.
McpServe :: proc() {
    address: string = os.get_env("AMSG_CONTROL", context.allocator)
    token: string = os.get_env("AMSG_TOKEN", context.allocator)
    kind: string = os.get_env("AMSG_TOOLS", context.temp_allocator)
    embedded: bool = kind == "embed"
    Context :: struct {
        address, token: string,
        wait: time.Duration,
    }
    // a call to another device waits for its person's yes and for the command
    bridge: Context = {address, token, 15 * time.Minute if embedded else 10 * time.Second}
    tools: string = MCP_EMBED_TOOLS if embedded else MCP_TOOLS
    if kind == "ask" {
        tools = strings.concatenate({MCP_TOOLS[:len(MCP_TOOLS) - 1], ",", MCP_APPROVE_TOOL, "]"})
    }
    call :: proc(user: rawptr, command: string, args: string) -> (text: string, ok: bool) {
        bridge: ^Context = cast(^Context)user
        wait: time.Duration = 15 * time.Minute if command == "approve" else bridge.wait   // a person reads the question
        response, call_ok := ControlCall(bridge.address, bridge.token, command, args, context.temp_allocator, wait)
        if !call_ok {
            return "the channel program does not answer (is it still running?)", false
        }
        return response, !strings.has_prefix(response, "error:") && response != "denied"
    }
    pending: [dynamic]byte
    chunk: [4096]byte
    for {
        count, error := os.read(os.stdin, chunk[:])
        if error != nil || count <= 0 {
            return
        }
        for b in chunk[:count] {
            if b != '\n' {
                if len(pending) < MCP_LINE_MAX {
                    append(&pending, b)
                }
                continue
            }
            if len(strings.trim_space(string(pending[:]))) > 0 {
                response, answered := McpHandle(pending[:], call, &bridge, tools)
                if answered {
                    out: string = fmt.tprintf("%s\n", response)
                    os.write(os.stdout, transmute([]byte)out)
                }
            }
            clear(&pending)
            free_all(context.temp_allocator)
        }
    }
}

// ---------------------------------------------------------------------------------------------------------------- tests

McpTestCall :: proc(user: rawptr, command: string, args: string) -> (text: string, ok: bool) {
    log: ^[dynamic]string = cast(^[dynamic]string)user
    append(log, fmt.aprintf("%s|%s", command, args))
    return "sent" if command != "who" else "error: nobody", command != "who"
}

@(test)
McpTest :: proc(t: ^testing.T) {
    log: [dynamic]string
    defer {
        for entry in log {
            delete(entry)
        }
        delete(log)
    }
    ask :: proc(line: string, log: ^[dynamic]string) -> json.Object {
        response, answered := McpHandle(transmute([]byte)line, McpTestCall, log)
        if !answered {
            return nil
        }
        value, _ := json.parse(transmute([]byte)response, .JSON, false, context.temp_allocator)
        object, _ := value.(json.Object)
        return object
    }
    // initialize repeats the version the client asked for; a notification gets no answer
    initialize := ask(`{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"claude","version":"1"}}}`, &log)
    result, _ := initialize["result"].(json.Object)
    version, _ := result["protocolVersion"].(json.String)
    testing.expect_value(t, version, "2025-06-18")
    testing.expect(t, ask(`{"jsonrpc":"2.0","method":"notifications/initialized"}`, &log) == nil)

    // the list names the six tools, every one with a schema
    listing := ask(`{"jsonrpc":"2.0","id":"abc","method":"tools/list"}`, &log)
    id, _ := listing["id"].(json.String)
    testing.expect_value(t, id, "abc")
    list_result, _ := listing["result"].(json.Object)
    tools, _ := list_result["tools"].(json.Array)
    testing.expect_value(t, len(tools), 6)
    for tool in tools {
        entry, _ := tool.(json.Object)
        _, has_schema := entry["inputSchema"]
        testing.expect(t, has_schema)
    }

    // calls reach the program as control requests; the text of the answer goes back
    say := ask(`{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"say","arguments":{"text":"hello \"group\"\nsecond line"}}}`, &log)
    say_result, _ := say["result"].(json.Object)
    content, _ := say_result["content"].(json.Array)
    first, _ := content[0].(json.Object)
    text, _ := first["text"].(json.String)
    testing.expect_value(t, text, "sent")
    is_error, _ := say_result["isError"].(json.Boolean)
    testing.expect(t, !is_error)
    ask(`{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"tell","arguments":{"to":"bob","text":"psst"}}}`, &log)
    ask(`{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"send","arguments":{"to":"all","path":"notes.txt"}}}`, &log)
    ask(`{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"inbox","arguments":{}}}`, &log)
    testing.expect_value(t, len(log), 4)
    if len(log) == 4 {
        testing.expect_value(t, log[0], "say|hello \"group\"\nsecond line")
        testing.expect_value(t, log[1], "tell|bob\npsst")
        testing.expect_value(t, log[2], "send|all\nnotes.txt")
        testing.expect_value(t, log[3], "inbox|")
    }

    // an error of the program is an error result (the agent sees it and can say so), wrong arguments never reach it
    who := ask(`{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"who","arguments":{}}}`, &log)
    who_result, _ := who["result"].(json.Object)
    who_error, _ := who_result["isError"].(json.Boolean)
    testing.expect(t, who_error)
    before: int = len(log)
    bad := ask(`{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"say","arguments":{}}}`, &log)
    bad_result, _ := bad["result"].(json.Object)
    bad_flag, _ := bad_result["isError"].(json.Boolean)
    testing.expect(t, bad_flag)
    ask(`{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"delete_everything","arguments":{}}}`, &log)
    testing.expect_value(t, len(log), before)                           // the two bad calls were not passed on

    // garbage and unknown methods are answered with errors, not with a crash
    garbage := ask(`{{{`, &log)
    testing.expect(t, garbage["error"] != nil)
    unknown := ask(`{"jsonrpc":"2.0","id":10,"method":"resources/list"}`, &log)
    unknown_error, _ := unknown["error"].(json.Object)
    code, _ := unknown_error["code"].(json.Float)
    testing.expect_value(t, int(code), -32601)
}

@(test)
McpEmbedTest :: proc(t: ^testing.T) {
    log: [dynamic]string
    defer {
        for entry in log {
            delete(entry)
        }
        delete(log)
    }
    listing, _ := McpHandle(transmute([]byte)string(`{"jsonrpc":"2.0","id":1,"method":"tools/list"}`), McpTestCall, &log, MCP_EMBED_TOOLS)
    value, parse_error := json.parse(transmute([]byte)listing, .JSON, false, context.temp_allocator)
    testing.expect_value(t, parse_error, json.Error.None)
    root, _ := value.(json.Object)
    result, _ := root["result"].(json.Object)
    tools, _ := result["tools"].(json.Array)
    testing.expect_value(t, len(tools), 7)
    for line in ([?]string{
        `{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"shell","arguments":{"command":"dir"}}}`,
        `{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"read_file","arguments":{"path":"a","offset":3}}}`,
        `{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"write_file","arguments":{"path":"a","content":"b"}}}`,
        `{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"edit_file","arguments":{"path":"a","old_text":"b","new_text":""}}}`,
        `{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"write_file","arguments":{"path":"a","content":"b\u0000c"}}}`,
    }) {
        McpHandle(transmute([]byte)line, McpTestCall, &log, MCP_EMBED_TOOLS)
    }
    testing.expect_value(t, len(log), 4)                      // the one with a NUL is refused
    for line in ([?]string{
        `{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"list_files","arguments":{}}}`,
        `{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"search_files","arguments":{"regex":"x+","pattern":"*.md","ignore_case":true}}}`,
        `{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"search_files","arguments":{"path":"a"}}}`,
    }) {
        McpHandle(transmute([]byte)line, McpTestCall, &log, MCP_EMBED_TOOLS)
    }
    testing.expect_value(t, len(log), 6)                      // a search without an expression is refused
    if len(log) == 6 {
        testing.expect_value(t, log[4], "list|.\x00")
        testing.expect_value(t, log[5], "search|.\x00x+\x00*.md\x00true")
        testing.expect_value(t, log[0], "shell|dir")
        testing.expect_value(t, log[1], "read|a\x003\x00")
        testing.expect_value(t, log[2], "write|a\x00b\x00false")
        testing.expect_value(t, log[3], "edit|a\x00b\x00")
    }
}
