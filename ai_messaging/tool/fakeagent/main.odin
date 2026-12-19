// A stand-in for `claude -p --input-format stream-json --output-format stream-json`, for the tests of ai_messaging: no network, no model, no cost.
// It takes the same command line as agent.odin gives to Claude Code and answers in the same JSON lines.
//
//   init line first: {"type":"system","subtype":"init","model":<--model, or "fake-default">}
//   for every user message: an assistant text "echo: <content>" and a result line; when the text after "] " starts with a command it also acts
//   on the channel the way the agent's MCP server would (the control door named in the --mcp-config file):
//     stream:<text> (the text in fragments of 4 bytes, ASCII, then whole)
//     think:<ms> (reports 204 tokens of thought, waits, answers)
//     hang (sends a thought and waits for the next line, an interrupt: ends the turn as Claude Code does then)
//     device:<name> (the device tool: the tools act on that member's device)   say:<text>   tell:<name>:<text>   send:<name>:<path>   inbox   who   prompt (prints the system prompt file)   die (exits)
//     then it prints the answer of the door as a second assistant text
// The end of its input ends it.
package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import ai "../.."

main :: proc() {
    model: string = "fake-default"
    config_path, prompt_path: string
    for i := 1; i < len(os.args); i += 1 {
        switch os.args[i] {
        case "--model":
            i += 1
            model = os.args[i] if i < len(os.args) else model
        case "--mcp-config":
            i += 1
            config_path = os.args[i] if i < len(os.args) else ""
        case "--append-system-prompt-file":
            i += 1
            prompt_path = os.args[i] if i < len(os.args) else ""
        }
    }
    address, token: string
    if data, error := os.read_entire_file(config_path, context.allocator); error == nil {
        if value, parse_error := json.parse(data, .JSON, false, context.allocator); parse_error == .None {
            root, _ := value.(json.Object)
            servers, _ := root["mcpServers"].(json.Object)
            amsg, _ := servers["amsg"].(json.Object)
            env, _ := amsg["env"].(json.Object)
            address, _ = env["AMSG_CONTROL"].(json.String)
            token, _ = env["AMSG_TOKEN"].(json.String)
        }
    }
    Print(fmt.tprintf(`{{"type":"system","subtype":"init","model":%s}}`, ai.JsonQuote(model)))

    pending: [dynamic]byte
    chunk: [4096]byte
    for {
        count, error := os.read(os.stdin, chunk[:])
        if error != nil || count <= 0 {
            return
        }
        for b in chunk[:count] {
            if b != '\n' {
                append(&pending, b)
                continue
            }
            Handle(string(pending[:]), address, token, prompt_path)
            clear(&pending)
        }
    }
}

Print :: proc(line: string) {
    out: string = fmt.tprintf("%s\n", line)
    os.write(os.stdout, transmute([]byte)out)
}

Say :: proc(text: string) {
    Print(fmt.tprintf(`{{"type":"assistant","message":{{"content":[{{"type":"text","text":%s}}]}}}}`, ai.JsonQuote(text)))
}

Handle :: proc(line: string, address: string, token: string, prompt_path: string) {
    if strings.contains(line, `"type":"control_request"`) {
        Print(`{"type":"result","subtype":"error_during_execution","is_error":true,"total_cost_usd":0.001}`)
        return
    }
    value, parse_error := json.parse(transmute([]byte)line, .JSON, false, context.temp_allocator)
    if parse_error != .None {
        return
    }
    root, _ := value.(json.Object)
    message, _ := root["message"].(json.Object)
    content, _ := message["content"].(json.String)
    Print(`{"type":"system","subtype":"init","model":"again"}`)             // Claude Code repeats its init line with every turn
    Say(fmt.tprintf("echo: %s", content))
    command: string = content
    if close := strings.index(content, "] "); close >= 0 {
        command = content[close + 2:]
        for strings.has_prefix(command, "[") {                        // "[bob | ...] [from alice] read:f.txt": more than one tag
            more: int = strings.index(command, "] ")
            if more < 0 {
                break
            }
            command = command[more + 2:]
        }
    }
    switch {
    case strings.has_prefix(command, "say:"):
        Door(address, token, "say", command[4:])
    case strings.has_prefix(command, "tell:"):
        parts: []string = strings.split_n(command[5:], ":", 2, context.temp_allocator)
        if len(parts) == 2 {
            Door(address, token, "tell", fmt.tprintf("%s\n%s", parts[0], parts[1]))
        }
    case strings.has_prefix(command, "send:"):
        parts: []string = strings.split_n(command[5:], ":", 2, context.temp_allocator)
        if len(parts) == 2 {
            Door(address, token, "send", fmt.tprintf("%s\n%s", parts[0], parts[1]))
        }
    // the tools of an agent that works on another device
    case strings.has_prefix(command, "shell:"):
        if Door(address, token, "shell", command[6:]) {
            return                                       // no result: the interrupt ends the turn
        }
    case strings.has_prefix(command, "read:"):
        if Door(address, token, "read", fmt.tprintf("%s\x00\x00", command[5:])) {
            return                                       // refused: no result, the interrupt ends the turn
        }
    case strings.has_prefix(command, "list:"):
        parts: []string = strings.split_n(command[5:], ":", 2, context.temp_allocator)
        if len(parts) == 2 {
            if Door(address, token, "list", fmt.tprintf("%s\x00%s", parts[0], parts[1])) {
                return                                       // refused: no result, the interrupt ends the turn
            }
        }
    case strings.has_prefix(command, "search:"):
        parts: []string = strings.split_n(command[7:], ":", 2, context.temp_allocator)
        if len(parts) == 2 {
            if Door(address, token, "search", fmt.tprintf("%s\x00%s\x00\x00false", parts[0], parts[1])) {
                return                                       // refused: no result, the interrupt ends the turn
            }
        }
    case strings.has_prefix(command, "write:"):
        parts: []string = strings.split_n(command[6:], ":", 2, context.temp_allocator)
        if len(parts) == 2 {
            if Door(address, token, "write", fmt.tprintf("%s\x00%s\x00false", parts[0], parts[1])) {
                return                                       // refused: no result, the interrupt ends the turn
            }
        }
    case strings.has_prefix(command, "ask:"):
        // as the permission tool of Claude Code: waits until the person answers (kind 1 = run a command)
        if Door(address, token, "approve", fmt.tprintf("1\x00%s\x00runs the command", command[4:])) {
            return
        }
    case strings.has_prefix(command, "device:"):
        Door(address, token, "device", command[7:])
    case command == "inbox":
        Door(address, token, "inbox", "")
    case command == "who":
        Door(address, token, "who", "")
    case command == "prompt":
        if text, error := os.read_entire_file(prompt_path, context.temp_allocator); error == nil {
            Say(string(text))
        }
    case command == "env":
        Say(fmt.tprintf("env AMSG_AGENT=%s", os.get_env("AMSG_AGENT", context.temp_allocator)))
    case command == "report":
        // narration, a tool call, then the report: the report is what follows the last tool call
        Say("let me look at it")
        Print(`{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"mcp__amsg__who","input":{}}]}}`)
        Say("REPORT: all done")
    case strings.has_prefix(command, "think:"):
        Print(`{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}}`)
        Print(`{"type":"system","subtype":"thinking_tokens","estimated_tokens":204,"estimated_tokens_delta":204}`)
        milliseconds, _ := strconv.parse_int(command[6:])
        time.sleep(time.Duration(milliseconds) * time.Millisecond)
        Say("thought")
    case command == "hang":
        Print(`{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}}`)
        Print(`{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"pondering"}}}`)
        return                                           // no result: it waits to be interrupted
    case strings.has_prefix(command, "stream:"):
        // as Claude Code with --include-partial-messages: the fragments, then the whole block, then its end
        text: string = command[7:]
        Print(`{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}}`)
        for at := 0; at < len(text); at += 4 {
            Print(fmt.tprintf(`{{"type":"stream_event","event":{{"type":"content_block_delta","index":0,"delta":{{"type":"text_delta","text":%s}}}}}}`, ai.JsonQuote(text[at:min(at + 4, len(text))])))
        }
        Say(text)
        Print(`{"type":"stream_event","event":{"type":"content_block_stop","index":0}}`)
    case command == "long":
        Say(strings.repeat("long report text ", 400, context.temp_allocator))
    case command == "die":
        os.exit(3)
    }
    Print(`{"type":"result","subtype":"success","is_error":false,"result":"","total_cost_usd":0.001,"usage":{"input_tokens":10,"output_tokens":5,"cache_read_input_tokens":100,"cache_creation_input_tokens":0}}`)
}

// True when the person refused without a reason: the turn is interrupted then, as Claude Code's would be while it works on the refusal.
Door :: proc(address: string, token: string, command: string, args: string) -> (refused: bool) {
    response, ok := ai.ControlCall(address, token, command, args, context.temp_allocator, 30 * time.Second)
    Say(fmt.tprintf("door %s: %s", command, response if ok else "no answer"))
    return ok && strings.contains(response, "said no. Stop here")
}
