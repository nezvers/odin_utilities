#+build !js
// Custom prompts of the person for their agent: a text per situation (`PromptTrigger`). They come from one file with a section per trigger,
// or one trigger at a time (a text, a file, a paste). The session puts the text in front of what starts that situation (session.odin).
//
// The file (version 1):
//   amsg-prompts 1                 optional, "# amsg-prompts 1" too
//   anything before the first section is a comment
//   ## system
//   Always answer in one line.
//   ## message
//   {from} wrote this: say who it is before you answer.
// A section is a line "## <trigger>" and everything up to the next one ("###" and deeper are text). Files stay readable by builds of another
// age: a section this build does not know is left out and named, what follows its name on the "## " line is ignored, a newer version number
// is read as far as it is understood.
// In a text {name} is the person, {channel} the channel, {from} the member that caused the event.
package ai_messaging

import "core:encoding/base64"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

PROMPTS_VERSION :: 1
PROMPT_TEXT_MAX :: 4096                  // bytes of one trigger
PROMPT_FILE_MAX :: 64 * 1024

PromptTrigger :: enum {
    SYSTEM,                              // standing instructions, part of the system prompt
    START,                               // with the first message, when the agent starts
    OWNER,                               // with every line the person types to it
    MESSAGE,                             // with every message of another member that reaches it
    GROUP,                               // ... of those, the ones to everybody
    PRIVATE,                             // ... the private ones
    REMOTE,                              // with an order of a member that has remote control of this device
    IDLE,                                // with an idle report of another agent
    SPAWNED,                             // with the news that an agent started or ended
    JOIN,                                // a member joined (the agent is only told when this has a text)
    LEAVE,                               // a member left (the same)
    FILE,                                // a file or folder of a member arrived (the same)
    EMBED,                               // standing instructions for an agent of another device that works here (embed.odin)
}

PROMPT_NAMES :: [PromptTrigger]string{
    .SYSTEM = "system", .START = "start", .OWNER = "owner", .MESSAGE = "message", .GROUP = "group", .PRIVATE = "private",
    .REMOTE = "remote", .IDLE = "idle", .SPAWNED = "spawned", .JOIN = "join", .LEAVE = "leave", .FILE = "file", .EMBED = "embed",
}

PROMPT_BASE64 :: "base64:"

Prompts :: struct {
    text: [PromptTrigger][PROMPT_TEXT_MAX]byte,
    length: [PromptTrigger]int,
}

PromptText :: proc(p: ^Prompts, trigger: PromptTrigger) -> string {
    return string(p.text[trigger][:p.length[trigger]])
}

PromptsAny :: proc(p: ^Prompts) -> bool {
    for length in p.length {
        if length > 0 {
            return true
        }
    }
    return false
}

PromptTriggerFromName :: proc(name: string) -> (trigger: PromptTrigger, ok: bool) {
    lowered: string = strings.to_lower(strings.trim_space(name), context.temp_allocator)
    names := PROMPT_NAMES
    for candidate, t in names {
        if lowered == candidate {
            return t, true
        }
    }
    return
}

// "system, start, ..." (temp allocator)
PromptTriggerList :: proc() -> string {
    names := PROMPT_NAMES
    list: [len(PromptTrigger)]string
    for name, t in names {
        list[int(t)] = name
    }
    return strings.join(list[:], ", ", context.temp_allocator)
}

// Replaces the text of a trigger; "" removes it. False when it is too long (nothing changes).
PromptSet :: proc(p: ^Prompts, trigger: PromptTrigger, text: string) -> bool {
    trimmed: string = strings.trim_space(text)
    if len(trimmed) > PROMPT_TEXT_MAX {
        return false
    }
    p.length[trigger] = copy(p.text[trigger][:], trimmed)
    return true
}

// A sections file. Triggers that the file has are replaced, the others stay. `message` says what was read and what was left out.
PromptsParse :: proc(p: ^Prompts, content: string) -> (message: string, ok: bool) {
    rest: string = strings.trim_prefix(content, "\xEF\xBB\xBF")
    version: int = PROMPTS_VERSION
    current: PromptTrigger
    known: bool                          // inside a section of a trigger this build knows
    sections, loaded: int
    unknown: [dynamic]string
    unknown.allocator = context.temp_allocator
    staged: ^Prompts = new(Prompts, context.temp_allocator)
    present: [PromptTrigger]bool
    builder: [PromptTrigger]strings.Builder
    for t in PromptTrigger {
        strings.builder_init(&builder[t], context.temp_allocator)
    }
    for line in strings.split_lines_iterator(&rest) {
        if strings.has_prefix(line, "## ") {
            sections += 1
            words: []string = strings.fields(line[3:], context.temp_allocator)
            known = false
            if len(words) > 0 {
                current, known = PromptTriggerFromName(words[0])
                if !known {
                    append(&unknown, words[0])
                }
            }
            if known {
                present[current] = true
            }
            continue
        }
        if sections == 0 {
            marker: string = strings.trim_space(strings.trim_left(line, "# "))
            if strings.has_prefix(marker, "amsg-prompts ") {
                if number, is_number := strconv.parse_int(strings.trim_space(marker[len("amsg-prompts "):])); is_number {
                    version = number
                }
            }
            continue
        }
        if known {
            strings.write_string(&builder[current], line)
            strings.write_byte(&builder[current], '\n')
        }
    }
    if sections == 0 {
        return fmt.tprintf("no section found: a section is a line \"## <trigger>\" (%s)", PromptTriggerList()), false
    }
    for t in PromptTrigger {
        if present[t] && !PromptSet(staged, t, strings.to_string(builder[t])) {
            names := PROMPT_NAMES
            return fmt.tprintf("the section \"%s\" is longer than %d bytes: nothing was loaded", names[t], PROMPT_TEXT_MAX), false
        }
    }
    for t in PromptTrigger {
        if present[t] {
            PromptSet(p, t, PromptText(staged, t))
            loaded += 1
        }
    }
    note: strings.Builder
    strings.builder_init(&note, context.temp_allocator)
    fmt.sbprintf(&note, "%d prompt section(s) loaded", loaded)
    if len(unknown) > 0 {
        fmt.sbprintf(&note, "; left out, not known to this build: %s", strings.join(unknown[:], ", ", context.temp_allocator))
    }
    if version > PROMPTS_VERSION {
        fmt.sbprintf(&note, "; the file is version %d, this build reads version %d", version, PROMPTS_VERSION)
    }
    return strings.to_string(note), true
}

PromptsLoadFile :: proc(p: ^Prompts, path: string) -> (message: string, ok: bool) {
    content, read_message, read := PromptReadFile(path, PROMPT_FILE_MAX)
    if !read {
        return read_message, false
    }
    return PromptsParse(p, content)
}

// One trigger from a specification: "trigger=text", "trigger=@file" (or "trigger text", "trigger @file"). "trigger -" removes it.
PromptsApply :: proc(p: ^Prompts, specification: string) -> (message: string, ok: bool) {
    spec: string = strings.trim_space(specification)
    cut: int = strings.index_any(spec, "= ")
    if cut <= 0 {
        return fmt.tprintf("a prompt is <trigger>=<text> or <trigger>=@<file>; triggers: %s", PromptTriggerList()), false
    }
    trigger, known := PromptTriggerFromName(spec[:cut])
    if !known {
        return fmt.tprintf("no trigger called %s; triggers: %s", spec[:cut], PromptTriggerList()), false
    }
    value: string = strings.trim_space(spec[cut + 1:])
    if strings.has_prefix(value, "@") {
        content, read_message, read := PromptReadFile(value[1:], PROMPT_TEXT_MAX)
        if !read {
            return read_message, false
        }
        value = content
    } else if value == "-" {
        value = ""
    } else if strings.has_prefix(value, PROMPT_BASE64) {
        // how --get-config writes a text of several lines into one line
        data, error := base64.decode(value[len(PROMPT_BASE64):], allocator = context.temp_allocator)
        if error != nil {
            return "that is not base64", false
        }
        value = string(data)
    }
    if !PromptSet(p, trigger, value) {
        return fmt.tprintf("too long (at most %d bytes)", PROMPT_TEXT_MAX), false
    }
    names := PROMPT_NAMES
    return fmt.tprintf("prompt \"%s\" %s", names[trigger], "removed" if p.length[trigger] == 0 else fmt.tprintf("set (%d bytes)", p.length[trigger])), true
}

@(private = "file")
PromptReadFile :: proc(path: string, limit: int) -> (content: string, message: string, ok: bool) {
    name: string = strings.trim(strings.trim_space(path), "\"")
    info, stat_error := os.stat(name, context.temp_allocator)
    if stat_error != nil {
        return "", fmt.tprintf("cannot read %s", name), false
    }
    if info.size > i64(limit) {
        return "", fmt.tprintf("%s is larger than %d bytes", name, limit), false
    }
    data, read_error := os.read_entire_file(name, context.temp_allocator)
    if read_error != nil {
        return "", fmt.tprintf("cannot read %s", name), false
    }
    return string(data), "", true
}

// The text of a trigger with its words filled in (temp allocator), "" when there is none.
PromptExpand :: proc(p: ^Prompts, trigger: PromptTrigger, name: string, channel: string, from: string) -> string {
    text: string = PromptText(p, trigger)
    if text == "" {
        return ""
    }
    words: [3][2]string = {{"{name}", name}, {"{channel}", channel}, {"{from}", from}}
    for word in words {
        text, _ = strings.replace_all(text, word[0], word[1], context.temp_allocator)
    }
    return text
}

// What is set, one line per trigger (temp allocator).
PromptsSummary :: proc(p: ^Prompts) -> string {
    builder: strings.Builder
    strings.builder_init(&builder, context.temp_allocator)
    names := PROMPT_NAMES
    for name, t in names {
        text: string = PromptText(p, t)
        if text == "" {
            continue
        }
        first: int = strings.index_byte(text, '\n')
        line: string = text if first < 0 else text[:first]
        cut: int = min(len(line), 80)
        for cut > 0 && cut < len(line) && line[cut] & 0xC0 == 0x80 {
            cut -= 1
        }
        fmt.sbprintf(&builder, "%s%s (%d bytes): %s", "\n" if strings.builder_len(builder) > 0 else "", name, len(text), line[:cut])
    }
    if strings.builder_len(builder) == 0 {
        return fmt.tprintf("no prompts of your own. Triggers: %s", PromptTriggerList())
    }
    return strings.to_string(builder)
}

// ---------------------------------------------------------------------------------------------------------------- tests

@(test)
PromptsParseTest :: proc(t: ^testing.T) {
    p: ^Prompts = new(Prompts)
    defer free(p)
    message, ok := PromptsParse(p, "# amsg-prompts 3\r\nwhat is above the first section is a comment\r\n## system\r\nBe short.\r\n### not a section\r\nStill short.\r\n\r\n## tomorrow with=options\r\nnot read\r\n## MESSAGE priority=2\r\n{from} wrote to {name} in {channel}.\r\n")
    testing.expect(t, ok, message)
    testing.expect_value(t, PromptText(p, .SYSTEM), "Be short.\n### not a section\nStill short.")
    testing.expect_value(t, PromptExpand(p, .MESSAGE, "alice", "team", "bob"), "bob wrote to alice in team.")
    testing.expect_value(t, PromptExpand(p, .START, "alice", "team", "bob"), "")
    testing.expect_value(t, message, "2 prompt section(s) loaded; left out, not known to this build: tomorrow; the file is version 3, this build reads version 1")

    // a file replaces only what it has, and an empty section removes
    message, ok = PromptsParse(p, "## message\n")
    testing.expect(t, ok, message)
    testing.expect_value(t, PromptText(p, .MESSAGE), "")
    testing.expect_value(t, PromptText(p, .SYSTEM), "Be short.\n### not a section\nStill short.")

    // nothing changes when a file is refused
    long: string = strings.concatenate({"## system\nnew\n## owner\n", strings.repeat("x", PROMPT_TEXT_MAX + 1, context.temp_allocator)}, context.temp_allocator)
    _, ok = PromptsParse(p, long)
    testing.expect(t, !ok)
    testing.expect(t, strings.has_prefix(PromptText(p, .SYSTEM), "Be short."))
    _, ok = PromptsParse(p, "just text")
    testing.expect(t, !ok)
}

@(test)
PromptsApplyTest :: proc(t: ^testing.T) {
    p: ^Prompts = new(Prompts)
    defer free(p)
    message, ok := PromptsApply(p, "owner=answer = briefly")
    testing.expect(t, ok, message)
    testing.expect_value(t, PromptText(p, .OWNER), "answer = briefly")
    message, ok = PromptsApply(p, "join greet {from}")
    testing.expect(t, ok, message)
    testing.expect_value(t, PromptExpand(p, .JOIN, "", "", "carol"), "greet carol")
    testing.expect(t, PromptsAny(p))
    testing.expect(t, strings.contains(PromptsSummary(p), "owner (16 bytes): answer = briefly"))
    _, ok = PromptsApply(p, "owner -")
    testing.expect(t, ok)
    testing.expect_value(t, PromptText(p, .OWNER), "")
    for bad in ([?]string{"", "owner", "nothing=x", "system=@no-such-file-here"}) {
        _, ok = PromptsApply(p, bad)
        testing.expectf(t, !ok, "%q", bad)
    }
}
