package main

import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

// Completion of what is typed in the screen: the commands that start with "--" and their arguments (members, the values a command takes, files).
// Pure text in, candidates out: `screen.odin` shows them and applies a pick. A line is completed only when it starts with "--" and a letter
// (the lines that `Command` takes as commands), only on its last line, and only the word before the cursor.

COMPLETE_MAX :: 64                                       // candidates kept (a folder with more shows the first of them)

Candidate :: struct {
    text: string,                                        // what replaces the word
    help: string,                                        // one line about it
}

// What an argument can be.
Arg :: struct {
    values: []string,
    members: bool,                                       // the names of the members of the channel
    all: bool,                                           // `all` (everybody)
    path: bool,                                          // a file or folder on this computer
    offers: bool,                                        // the numbers of the file offers that wait for an answer
    transfers: bool,                                     // the numbers of the transfers that are running or wait
    rules: bool,                                         // the command rules that are set
    channels: bool,                                      // the groups joined before in this run (a group's name is not sent in the clear: the network cannot be asked)
    names: bool,                                         // the name in use and the one of the user account
    asked: bool,                                         // the commands the agent asked about lately and the rules offered for them
    rest: bool,                                          // the word is the rest of the line (a rule has spaces in it)
    optional: bool,                                      // the command does without it: Enter on an empty word sends the line
    free: bool,                                          // free text may stand here: Enter takes a candidate only after Tab or the arrows
    help: string,                                        // shown when nothing is typed yet and there is nothing to list
}

// What the running program knows that a completion can offer (strings in the temp allocator).
Lists :: struct {
    members: []string,
    offers: []string,
    transfers: []string,
    rules: []string,
    asked: []string,
    channels: []string,
    names: []string,
}

Spec :: struct {
    name: string,
    help: string,
    args: []Arg,
}

MODELS :: []string{"haiku", "sonnet", "opus"}
ASK_ALL :: []string{"ask", "all"}
EMBED_ALLOWS :: []string{"ask", "read", "edit", "all"}
DEVICE_SCOPES :: []string{"none", "folder", "full", "default", "me"}
LISTEN :: []string{"mentions", "all", "none"}
TRUST :: []string{"ask", "members"}
SHELLS :: []string{"sh", "powershell"}
YES_NO :: []string{"agent", "tool"}
SLASH :: []string{"/compact", "/clear", "/context", "/cost", "/model", "/help"}
PROMPT_TRIGGERS :: []string{"system", "start", "owner", "message", "group", "private", "remote", "idle", "spawned", "join", "leave", "file", "embed"}

// The commands of `HelpUser` (the ones typed in a running amsg), in the order of that help. The arguments follow the order they are typed in.
@(rodata)
SPECS := []Spec{
    {"--all", "text to everybody", {}},
    {"--group", "join another group (leaves this one)", {{channels = true, help = "the name of the group"}}},
    {"--to", "private message: --to bob text", {{members = true}}},
    {"--send", "a file or folder: --send bob path (all: everybody)", {{members = true, all = true}, {path = true}}},
    {"--yes", "answer an offer (--yes 3), --yes agent, --yes tool", {{values = YES_NO, offers = true}}},
    {"--no", "decline an offer (--no 3), --no agent, --no tool", {{values = YES_NO, offers = true}}},
    {"--cancel", "stop a transfer: --cancel 3", {{transfers = true}}},
    {"--who", "who is in the channel", {}},
    {"--code", "the code to join this channel", {}},
    {"--reconnect", "connect again", {}},
    {"--invite", "a short code that lets a new member join this group", {}},
    {"--tour", "a guided tour of the screen and the settings", {}},
    {"--settings", "the page of settings: name, group, options", {}},
    {"--name", "change your name (joins the group again)", {{names = true, help = "your new name, one word"}}},
    {"--channel", "the old name of --group", {{channels = true, help = "the name of the group"}}},
    {"--password", "the password of the group (joins again)", {{help = "the password: it is not listed, and not kept in the history"}}},
    {"--leave", "leave the group, stay open", {}},
    {"--version", "which build this is", {}},
    {"--quit", "leave the channel and close", {}},
    {"--compact", "output for an agent that reads it", {}},
    {"--no-compact", "the boxes and drawing characters again", {}},
    {"--verbose", "show everything, or be quiet again", {}},
    {"--help", "the commands", {}},
    {"--get-config", "one line that starts amsg as it is set now", {{values = SHELLS, optional = true}}},
    {"--spawn", "start your agent: --spawn [model], or ask a member's: --spawn bob [model]", {{values = MODELS, members = true, optional = true}, {values = MODELS, optional = true}}},
    {"--dismiss", "end your agent, or ask a member to end theirs", {{members = true, optional = true}}},
    {"--agents", "yours and who else has one", {}},
    {"--listen", "what the channel passes to your agent", {{values = LISTEN}}},
    {"--trust", "how far your agent believes other members", {{values = TRUST, members = true}}},
    {"--prompts", "your prompts: --prompts file, or alone to show them", {{path = true, optional = true}}},
    {"--prompt", "one prompt: --prompt trigger text|@file|-", {{values = PROMPT_TRIGGERS}, {path = true, optional = true, free = true}}},
    {"--others-prompt", "on|off: other members may send prompts to your agent (@you-agent text)", {{values = {"on", "off"}, optional = true}}},
    {"--device", "what a borrowed agent may reach here (none, folder [path], full, default), or whose device your prompts work on: --device bob", {{values = DEVICE_SCOPES, members = true, optional = true}, {path = true, optional = true}}},
    {"--embed", "ask a member's agent to work here: --embed pc [model]", {{members = true}, {values = MODELS, optional = true}}},
    {"--allow", "ask|read|edit|all: what the agent may do without asking; else a command rule: git status (exact), git push * (all that start so)", {{values = EMBED_ALLOWS, asked = true, rest = true}}},
    {"--never", "a rule that is always refused", {{asked = true, rest = true}}},
    {"--always-ask", "a rule that always asks", {{asked = true, rest = true}}},
    {"--allowed", "the rules", {}},
    {"--forget", "take a rule back (a rule as --allowed shows it, changes, or all)", {{rules = true, rest = true, values = {"changes", "all"}}}},
    {"--cmd", "a slash command on a member's agent: --cmd bob /compact", {{members = true}, {values = SLASH}}},
    {"--private", "a slash command on a member's agent (same as --cmd)", {{members = true}, {values = SLASH}}},
    {"--share", "a member sees your agent and types to it", {{members = true}}},
    {"--unshare", "stop that (with the member, or everybody)", {{members = true, optional = true}}},
    {"--join", "see and type to a member's shared agent", {{members = true}}},
    {"--subscribe", "with a member: their agent's report when it goes idle; alone: be told when an agent starts or ends", {{members = true, optional = true}}},
    {"--unsubscribe", "stop that (with the member, or alone)", {{members = true, optional = true}}},
    {"--remote", "a member may run commands on this device (all: every member)", {{members = true, all = true}}},
    {"--remote_disable", "take remote control back", {{members = true, optional = true}}},
    {"--run", "a command on a member's device: --run bob command", {{members = true}}},
    {"--stop", "stop the terminal command that runs", {}},
    {"--kick", "(host) dismiss a member's agent", {{members = true}}},
    {"--ban", "(host) remove a member", {{members = true}}},
    {"--close_group", "(host) end the group", {}},
    {"--end", "finish a pasted prompt", {}},
    {"--abort", "drop a pasted prompt", {}},
}

// Is this a line to complete (a command being typed), and where does the word before the cursor start? `words` are the finished words before it.
// Only the last line of the text counts and the cursor must be on it.
CompleteWord :: proc(text: string, cursor: int) -> (word_start: int, words: []string, ok: bool) {
    line_start: int = strings.last_index_byte(text[:cursor], '\n') + 1
    if line_start > 0 || strings.index_byte(text[cursor:], '\n') >= 0 {
        return 0, nil, false                             // a message of several lines is not a command
    }
    before: string = text[:cursor]
    if len(before) < 2 || before[0] != '-' || before[1] != '-' {
        return 0, nil, false
    }
    word_start = strings.last_index_byte(before, ' ') + 1
    list: [dynamic]string = make([dynamic]string, context.temp_allocator)
    rest: string = before[:word_start]
    for word in strings.fields_iterator(&rest) {
        append(&list, word)
    }
    return word_start, list[:], true
}

// Whether Enter takes the first candidate although none was picked with Tab or the arrows: the word before the cursor is unfinished (it is
// none of the candidates), or it is empty where the command needs an argument. Else Enter sends what is typed. `candidates` and `word_start`
// are what `Complete` found for this text and cursor.
CompleteOnEnter :: proc(text: string, cursor, word_start: int, candidates: []Candidate) -> bool {
    if len(candidates) == 0 || candidates[0].text == "" {
        return false
    }
    if cursor < len(text) && text[cursor] != ' ' && text[cursor] != '\n' {
        return false                                     // the cursor is inside a word
    }
    word: string = text[min(word_start, cursor):cursor]
    mention: bool = len(word) > 0 && word[0] == '@'
    for candidate in candidates {
        if candidate.text == word || (mention && strings.equal_fold(candidate.text, word)) {
            return false
        }
    }
    if mention {
        return true
    }
    if strings.has_suffix(word, "/") || strings.has_suffix(word, "\\") {
        return false                                     // a folder is a thing to send too
    }
    _, words, ok := CompleteWord(text, cursor)
    if !ok {
        return false
    }
    if len(words) == 0 {
        return true                                      // the name of a command
    }
    for spec in SPECS {
        if spec.name != words[0] || len(spec.args) == 0 {
            continue
        }
        if spec.args[0].rest {
            return false
        }
        index: int = len(words) - 1
        if index >= len(spec.args) {
            return false
        }
        arg: Arg = spec.args[index]
        return !arg.free && (word != "" || !arg.optional)
    }
    return false
}

// "@bo" in a message is completed to the handle of a member's agent ("@bob-agent"). Not after `--prompt`, where "@" starts a file name.
@(private = "file")
CompleteMention :: proc(text: string, cursor: int, members: []string, out: ^[dynamic]Candidate) -> (word_start: int, mention: bool) {
    before: string = text[:cursor]
    word_start = max(strings.last_index_byte(before, ' '), strings.last_index_byte(before, '\n')) + 1
    word: string = before[word_start:]
    if len(word) == 0 || word[0] != '@' || strings.has_prefix(text, "--prompt") {
        return 0, false
    }
    for name in members {
        handle: string = strings.concatenate({"@", name, "-agent"}, context.temp_allocator)
        if len(handle) >= len(word) && strings.equal_fold(handle[:len(word)], word) && len(out) < COMPLETE_MAX {
            append(out, Candidate{handle, "their agent"})
        }
        plain: string = handle[:len(handle) - len("-agent")]
        if len(plain) >= len(word) && strings.equal_fold(plain[:len(word)], word) && len(out) < COMPLETE_MAX {
            append(out, Candidate{plain, "member"})
        }
    }
    everybody: string = "@all"
    if len(everybody) >= len(word) && strings.equal_fold(everybody[:len(word)], word) && len(out) < COMPLETE_MAX {
        append(out, Candidate{"@all", "everybody (the people; agents only hear it when named)"})
    }
    all_agents: string = "@all-agents"
    if len(all_agents) >= len(word) && strings.equal_fold(all_agents[:len(word)], word) && len(out) < COMPLETE_MAX {
        append(out, Candidate{"@all-agents", "every member's running agent"})
    }
    return word_start, true
}

// The candidates for the word that ends at `cursor` (the part of it before the cursor is the prefix). `members` are the names on the channel.
// Candidates are in the temp allocator; files are listed only with `files` (it asks the disk).
Complete :: proc(text: string, cursor: int, lists: Lists, files: bool, out: ^[dynamic]Candidate) -> (word_start: int) {
    if at, mention := CompleteMention(text, cursor, lists.members, out); mention {
        return at
    }
    start, words, ok := CompleteWord(text, cursor)
    if !ok {
        return 0
    }
    prefix: string = text[start:cursor]
    if len(words) == 0 {
        for spec in SPECS {
            if strings.has_prefix(spec.name, prefix) && len(out) < COMPLETE_MAX {
                append(out, Candidate{spec.name, spec.help})
            }
        }
        // a name that is only a prefix of longer ones and typed in full is still listed: the person sees what else there is
        return start
    }
    spec: Spec
    found: bool
    for candidate in SPECS {
        if candidate.name == words[0] {
            spec, found = candidate, true
            break
        }
    }
    index: int = len(words) - 1
    if found && len(spec.args) > 0 && spec.args[0].rest {
        index = 0                                        // one argument, the rest of the line
    }
    if !found || index >= len(spec.args) {
        return start
    }
    arg: Arg = spec.args[index]
    if arg.rest {
        start = len(words[0]) + 1                        // the word is the rest of the line: a rule has spaces in it
        for start < cursor && text[start - 1] != ' ' {
            start += 1
        }
        prefix = text[min(start, cursor):cursor]
    }
    add :: proc(out: ^[dynamic]Candidate, prefix: string, text: string, help: string) {
        if strings.has_prefix(text, prefix) && len(out) < COMPLETE_MAX {
            append(out, Candidate{text, help})
        }
    }
    for value in arg.values {
        add(out, prefix, value, "")
    }
    if arg.members {
        for name in lists.members {
            add(out, prefix, name, "member")
        }
    }
    if arg.all {                                                    // after the members: the first Tab gives a name
        add(out, prefix, "all", "everybody")
    }
    if arg.offers {
        for number in lists.offers {
            add(out, prefix, number, "file offer")
        }
    }
    if arg.transfers {
        for number in lists.transfers {
            add(out, prefix, number, "transfer")
        }
    }
    if arg.rules {
        for rule in lists.rules {
            add(out, prefix, rule, "rule")
        }
    }
    if arg.channels {
        for name in lists.channels {
            add(out, prefix, name, "group")
        }
    }
    if arg.names {
        for name in lists.names {
            add(out, prefix, name, "name")
        }
    }
    if arg.asked {
        for rule in lists.asked {
            add(out, prefix, rule, "asked about")
        }
    }
    if arg.path && files {
        CompletePath(prefix, out)
    }
    if len(out) == 0 && prefix == "" && arg.help != "" {
        append(out, Candidate{"", arg.help})             // nothing to list: say what goes here (picking it changes nothing)
    }
    return start
}

// Files and folders that start with what was typed of a path (`~` and both kinds of slash are understood in the folder part). A folder ends with a slash.
CompletePath :: proc(prefix: string, out: ^[dynamic]Candidate) {
    slash: int = max(strings.last_index_byte(prefix, '/'), strings.last_index_byte(prefix, '\\')) + 1
    folder: string = prefix[:slash]
    name: string = prefix[slash:]
    lookup: string = folder if folder != "" else "."
    if strings.has_prefix(lookup, "~") {
        home: string = os.get_env("HOME" when ODIN_OS != .Windows else "USERPROFILE", context.temp_allocator)
        lookup = strings.concatenate({home, lookup[1:]}, context.temp_allocator)
    }
    entries, error := os.read_all_directory_by_path(lookup, context.temp_allocator)
    if error != nil {
        return
    }
    slice.sort_by(entries, proc(a, b: os.File_Info) -> bool {
        return a.name < b.name
    })
    for entry in entries {
        if !strings.has_prefix(entry.name, name) || (name == "" && strings.has_prefix(entry.name, ".")) || len(out) >= COMPLETE_MAX {
            continue
        }
        full: string = strings.concatenate({folder, entry.name, "/" if entry.type == .Directory else ""}, context.temp_allocator)
        append(out, Candidate{full, "folder" if entry.type == .Directory else ""})
    }
}

// ---- tests ------------------------------------------------------------------------------------------------------------------------------------------

@(private = "file")
Texts :: proc(candidates: []Candidate) -> string {
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    for candidate, i in candidates {
        if i > 0 {
            strings.write_byte(&builder, ' ')
        }
        strings.write_string(&builder, candidate.text)
    }
    return strings.to_string(builder)
}

@(test)
CompleteCommandTest :: proc(t: ^testing.T) {
    out: [dynamic]Candidate = make([dynamic]Candidate, context.temp_allocator)
    start: int = Complete("--su", 4, {}, false, &out)
    testing.expect_value(t, start, 0)
    testing.expect_value(t, Texts(out[:]), "--subscribe")
    clear(&out)
    Complete("--", 2, {}, false, &out)
    testing.expect_value(t, len(out), len(SPECS))
    // not a command: a plain message, a message of several lines, a cursor on another line
    clear(&out)
    Complete("hello", 5, {}, false, &out)
    Complete("--who\n--su", 10, {}, false, &out)
    Complete("--su\nmore", 4, {}, false, &out)
    testing.expect_value(t, len(out), 0)
}

@(test)
CompleteArgumentTest :: proc(t: ^testing.T) {
    members: []string = {"bob", "bobby", "carol"}
    out: [dynamic]Candidate = make([dynamic]Candidate, context.temp_allocator)
    start: int = Complete("--to bo", 7, {members = members}, false, &out)
    testing.expect_value(t, start, 5)
    testing.expect_value(t, Texts(out[:]), "bob bobby")
    clear(&out)
    Complete("--send a", 8, {members = members}, false, &out)                          // everybody
    testing.expect_value(t, Texts(out[:]), "all")
    clear(&out)
    Complete("--allow ", 8, {members = members}, false, &out)
    testing.expect_value(t, Texts(out[:]), "ask read edit all")
    clear(&out)
    Complete("--embed carol s", 15, {members = members}, false, &out)                  // the second argument: the model
    testing.expect_value(t, Texts(out[:]), "sonnet")
    clear(&out)
    Complete("--spawn ", 8, {members = members}, false, &out)                          // a model or a member
    testing.expect_value(t, Texts(out[:]), "haiku sonnet opus bob bobby carol")
    clear(&out)
    Complete("--to bob some text", 18, {members = members}, false, &out)               // past the arguments: free text
    testing.expect_value(t, len(out), 0)
    clear(&out)
    Complete("--who now", 9, {members = members}, false, &out)
    testing.expect_value(t, len(out), 0)
    // the cursor in the middle: only what is before it is the prefix
    clear(&out)
    start = Complete("--to carxyz", 8, {members = members}, false, &out)
    testing.expect_value(t, start, 5)
    testing.expect_value(t, Texts(out[:]), "carol")
}

@(test)
CompleteListsTest :: proc(t: ^testing.T) {
    lists: Lists = {offers = {"3", "12"}, transfers = {"3", "4", "12"}, rules = {"git status", "git push *", "odin version"}}
    out: [dynamic]Candidate = make([dynamic]Candidate, context.temp_allocator)
    Complete("--yes ", 6, lists, false, &out)
    testing.expect_value(t, Texts(out[:]), "agent tool 3 12")
    clear(&out)
    Complete("--no 1", 6, lists, false, &out)
    testing.expect_value(t, Texts(out[:]), "12")
    clear(&out)
    Complete("--cancel ", 9, lists, false, &out)
    testing.expect_value(t, Texts(out[:]), "3 4 12")
    // a rule has spaces: the word is the rest of the line
    clear(&out)
    start: int = Complete("--forget git p", 14, lists, false, &out)
    testing.expect_value(t, start, 9)
    testing.expect_value(t, Texts(out[:]), "git push *")
    clear(&out)
    Complete("--forget ", 9, lists, false, &out)
    testing.expect_value(t, Texts(out[:]), "changes all git status git push * odin version")
}

@(test)
CompleteAskedTest :: proc(t: ^testing.T) {
    lists: Lists = {asked = {"git push origin main", "git push *", "make build *"}}
    out: [dynamic]Candidate = make([dynamic]Candidate, context.temp_allocator)
    start: int = Complete("--allow g", 9, lists, false, &out)
    testing.expect_value(t, start, 8)
    testing.expect_value(t, Texts(out[:]), "git push origin main git push *")
    clear(&out)
    start = Complete("--never git push ", 17, lists, false, &out)           // the rule has spaces: the word is the rest of the line
    testing.expect_value(t, start, 8)
    testing.expect_value(t, Texts(out[:]), "git push origin main git push *")
    clear(&out)
    Complete("--always-ask git p", 18, lists, false, &out)
    testing.expect_value(t, Texts(out[:]), "git push origin main git push *")
    // one candidate: the whole rule is put in, with no space after it
    clear(&out)
    Complete("--allow ma", 10, lists, false, &out)
    testing.expect_value(t, Texts(out[:]), "make build *")
}

@(test)
CompletePathTest :: proc(t: ^testing.T) {
    out: [dynamic]Candidate = make([dynamic]Candidate, context.temp_allocator)
    Complete("--send bob ai_messaging/tool/amsg/comp", 38, {members = {"bob"}}, true, &out)
    testing.expect_value(t, Texts(out[:]), "ai_messaging/tool/amsg/complete.odin")
    clear(&out)
    Complete("--send bob ai_messaging/tool/am", 31, {members = {"bob"}}, true, &out)
    testing.expect_value(t, Texts(out[:]), "ai_messaging/tool/amsg/")
    testing.expect_value(t, out[0].help, "folder")
    clear(&out)
    Complete("--send bob ai_messaging/tool/am", 31, {members = {"bob"}}, false, &out)  // the disk is not asked unless wanted
    testing.expect_value(t, len(out), 0)
}

@(test)
CompleteGroupTest :: proc(t: ^testing.T) {
    out: [dynamic]Candidate = make([dynamic]Candidate, context.temp_allocator)
    lists: Lists = {channels = {"team", "tea-room", "lab"}, names = {"alice", "carol"}}
    Complete("--cha", 5, lists, false, &out)
    testing.expect_value(t, Texts(out[:]), "--channel")
    clear(&out)
    Complete("--channel te", 12, lists, false, &out)
    testing.expect_value(t, Texts(out[:]), "team tea-room")
    clear(&out)
    Complete("--name ", 7, lists, false, &out)
    testing.expect_value(t, Texts(out[:]), "alice carol")
    clear(&out)
    Complete("--password ", 11, lists, false, &out)                  // a secret is not listed: only what goes there
    testing.expect_value(t, len(out), 1)
    testing.expect_value(t, out[0].text, "")
    clear(&out)
    Complete("--leave ", 8, lists, false, &out)
    testing.expect_value(t, len(out), 0)
}

@(test)
CompleteOnEnterTest :: proc(t: ^testing.T) {
    lists: Lists = {members = {"bob", "Carol"}, asked = {"git status *"}, channels = {"team"}}
    takes :: proc(text: string, lists: Lists) -> bool {
        out: [dynamic]Candidate = make([dynamic]Candidate, context.temp_allocator)
        start: int = Complete(text, len(text), lists, false, &out)
        return CompleteOnEnter(text, len(text), start, out[:])
    }
    for text in ([]string{"--sen", "--to ", "--to b", "--send bob", "--embed ", "@", "hey @bo", "--group te"}) {
        // "--send bob" has a member typed in full: nothing to take
        testing.expect_value(t, takes(text, lists), text != "--send bob")
    }
    // typed in full, an argument the command does without, free text, a command that lacks nothing
    for text in ([]string{"--allow", "--to bob", "@bob", "@carol", "--spawn ", "--subscribe ", "--embed bob ", "--allow git s", "--to bob hi", "--who", "hello"}) {
        testing.expectf(t, !takes(text, lists), "Enter should send %q", text)
    }
}

@(test)
CompleteMentionTest :: proc(t: ^testing.T) {
    members: []string = {"bob", "Carol"}
    out: [dynamic]Candidate = make([dynamic]Candidate, context.temp_allocator)
    testing.expect_value(t, Complete("@", 1, {members = members}, false, &out), 0)
    testing.expect_value(t, Texts(out[:]), "@bob-agent @bob @Carol-agent @Carol @all @all-agents")
    clear(&out)
    testing.expect_value(t, Complete("hey @ca", 7, {members = members}, false, &out), 4)     // any case
    testing.expect_value(t, Texts(out[:]), "@Carol-agent @Carol")
    clear(&out)
    testing.expect_value(t, Complete("--to bob ask @b", 15, {members = members}, false, &out), 13)
    testing.expect_value(t, Texts(out[:]), "@bob-agent @bob")
    clear(&out)
    Complete("--prompt owner=x @b", 19, {members = members}, false, &out)                    // a file there
    testing.expect_value(t, len(out), 0)
    clear(&out)
    Complete("mail@b", 6, {members = members}, false, &out)                                  // inside a word: no mention
    testing.expect_value(t, len(out), 0)
}
