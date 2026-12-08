#+build !js
// What a tool call of an agent does and what came of it, as lines for the person, the way Claude Code's own screen shows them: the command or
// file, the lines that change, and the start of the output. Cut to a few lines: the whole of it is in the files and with the agent.
package ai_messaging

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "core:testing"

VIEW_LINES :: 8                          // of an output
VIEW_CHANGE :: 6                         // of the lines taken away, and of the lines put in
VIEW_WIDTH :: 160                        // bytes of one line

// Up to `limit` lines of `text`, each behind `mark`, and how many were left out (temp allocator).
ViewLines :: proc(text: string, mark: string, limit: int) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    rest: string = strings.trim_right_space(RemoteClean(text))
    shown, left: int
    for line in strings.split_lines_iterator(&rest) {
        if shown == limit {
            left += 1
            continue
        }
        cut: int = min(len(line), VIEW_WIDTH)
        for cut > 0 && cut < len(line) && line[cut] & 0xC0 == 0x80 {
            cut -= 1
        }
        fmt.sbprintf(&out, "%s%s%s%s", "\n" if shown > 0 else "", mark, line[:cut], " ..." if cut < len(line) else "")
        shown += 1
    }
    if left > 0 {
        fmt.sbprintf(&out, "\n(%d more lines)", left)
    }
    return strings.to_string(out)
}

// The lines an edit takes away and puts in (temp allocator).
ViewChange :: proc(old_text: string, new_text: string) -> string {
    return strings.concatenate({ViewLines(old_text, "- ", VIEW_CHANGE), "\n" if old_text != "" && new_text != "" else "", ViewLines(new_text, "+ ", VIEW_CHANGE)}, context.temp_allocator)
}

// A call of one of Claude Code's own tools, from the arguments it sends (temp allocator).
ViewCall :: proc(name: string, input: json.Object) -> string {
    field :: proc(input: json.Object, key: string) -> string {
        value, _ := input[key].(json.String)
        return value
    }
    path: string = RemoteClean(field(input, "file_path"))
    switch name {
    case "Bash", "PowerShell":
        return fmt.tprintf("agent: run: %s", ViewLines(field(input, "command"), "", VIEW_CHANGE))
    case "Edit":
        return fmt.tprintf("agent: change %s\n%s", path, ViewChange(field(input, "old_string"), field(input, "new_string")))
    case "Write":
        return fmt.tprintf("agent: write %s\n%s", path, ViewLines(field(input, "content"), "+ ", VIEW_CHANGE))
    case "Read":
        return fmt.tprintf("agent: read %s", path)
    case "Grep", "Glob":
        return fmt.tprintf("agent: %s %s %s", "search for" if name == "Grep" else "find files", RemoteClean(field(input, "pattern")), RemoteClean(field(input, "path")))
    }
    encoded, _ := json.marshal(input, {}, context.temp_allocator)
    return fmt.tprintf("agent: %s %s", name, ViewLines(string(encoded), "", 1))
}

@(test)
ViewTest :: proc(t: ^testing.T) {
    testing.expect_value(t, ViewLines("a\r\nb\n", "", 8), "a\nb")
    testing.expect_value(t, ViewLines("1\n2\n3\n4\n", "> ", 2), "> 1\n> 2\n(2 more lines)")
    long: string = strings.repeat("x", VIEW_WIDTH + 5, context.temp_allocator)
    testing.expect_value(t, len(ViewLines(long, "", 1)), VIEW_WIDTH + 4)
    testing.expect_value(t, ViewChange("old", "new\nmore"), "- old\n+ new\n+ more")
    testing.expect_value(t, ViewChange("", "new"), "+ new")
    value, _ := json.parse_string(`{"file_path":"a.txt","old_string":"x = 1","new_string":"x = 2"}`, .JSON, false, context.temp_allocator)
    testing.expect_value(t, ViewCall("Edit", value.(json.Object)), "agent: change a.txt\n- x = 1\n+ x = 2")
}
