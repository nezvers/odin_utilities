package mux

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import tui "../terminal_ui"

// The line a client types at the bottom of its screen (`command-prompt`, `:`) and the question before a command (`confirm-before`), from `cmd-command-prompt.c`,
// `cmd-confirm-before.c` and the prompt of `status.c`. A client has one at a time, in fixed storage (`CommandContext.prompt`); while it is open the client's keys
// go to it and not to the pane.

PROMPT_RUNES_MAX :: 512
PROMPT_TEXT_MAX :: 512
PROMPT_HISTORY_MAX :: 64

PromptKind :: enum u8 {
    NONE,
    COMMAND,                                             // text is typed and put into a template
    CONFIRM,                                             // one key: yes or no
    SEARCH,                                              // the text `choose-tree` looks for
    FILTER,                                              // the filter of `choose-tree`
    CUSTOMIZE,                                           // a value or a command of `customize-mode`
}

PromptText :: struct {
    bytes: [PROMPT_TEXT_MAX]byte,
    length: int,
}

Prompt :: struct {
    kind: PromptKind,
    single: bool,                                        // `-1`: the first character is the answer
    key_name: bool,                                      // `-k`: the next key is the answer, by its name
    numeric: bool,                                       // `-N`: digits are typed, any other key answers and is then a key like every other
    literal: bool,                                       // commas do not separate several prompts (`-l`, and the default label)
    space: bool,                                         // a blank goes between the label and the input
    default_yes: bool,                                   // `confirm-before -y`: Enter says yes
    confirm_key: rune,
    labels: PromptText,                                  // `-p`, one per field, separated by commas
    inputs: PromptText,                                  // `-I`, the same way
    template: PromptText,                                // the command, "" is what was typed; `%%` and `%1` stand for the answers
    answers: PromptText,                                 // of the fields before this one, each ends with a NUL
    fields: int,
    field: int,
    input: [PROMPT_RUNES_MAX]rune,
    length: int,
    cursor: int,
    history_at: int,                                     // the entry of the history shown, the count of entries: none
    pane: int,                                           // the active pane when the prompt opened
    command_mode: bool,                                  // `status-keys vi`: Escape was typed, letters move and edit
    saved: PromptText,                                   // what `C-w` took out last, for `C-y`
}

// What a key does to the line.
@(private = "file")
PromptAction :: enum u8 {
    NONE, ENTER, CANCEL, LEFT, RIGHT, HOME, END, BACKSPACE, DELETE, CLEAR, CUT_END, CUT_WORD, PASTE, SWAP, UP, DOWN,
    FORWARD_WORD, BACKWARD_WORD,                         // by `word-separators` (tmux's emacs moves)
    VI_WORD, VI_BIG_WORD, VI_END, VI_BIG_END, VI_BIG_BACK,
}

// The keys of tmux's `status_prompt_key`.
@(private = "file")
PromptKeyAction :: proc(key: tui.Key) -> PromptAction {
    #partial switch key.code {
    case .ENTER:     return .ENTER
    case .ESCAPE:    return .CANCEL
    case .BACKSPACE: return .BACKSPACE
    case .DELETE:    return .DELETE
    case .HOME:      return .HOME
    case .END:       return .END
    case .UP:        return .UP
    case .DOWN:      return .DOWN
    case .LEFT:      return .BACKWARD_WORD if .CTRL in key.modifiers else .LEFT
    case .RIGHT:     return .FORWARD_WORD if .CTRL in key.modifiers else .RIGHT
    case .CHARACTER:
        if .CTRL in key.modifiers {
            switch key.character {
            case 'a':      return .HOME
            case 'e':      return .END
            case 'b':      return .LEFT
            case 'f':      return .RIGHT
            case 'h':      return .BACKSPACE
            case 'd':      return .DELETE
            case 'p':      return .UP
            case 'n':      return .DOWN
            case 'u':      return .CLEAR
            case 'k':      return .CUT_END
            case 'w':      return .CUT_WORD
            case 'y':      return .PASTE
            case 't':      return .SWAP
            case 'c', 'g': return .CANCEL
            }
        } else if .ALT in key.modifiers {
            switch key.character {
            case 'f': return .FORWARD_WORD
            case 'b': return .BACKWARD_WORD
            }
        }
    }
    return .NONE
}

// tmux's `status_prompt_translate_key`: with `status-keys vi` the line starts as typed text with a few of the keys above, and Escape turns to the command keys.
// False: the key does not insert and `action` says what it does.
@(private = "file")
PromptViKey :: proc(p: ^Prompt, key: tui.Key) -> (action: PromptAction, insert: bool) {
    control: bool = .CTRL in key.modifiers
    if !p.command_mode {
        if key.code == .ESCAPE {
            p.command_mode = true
            return .NONE, false
        }
        if control && key.code == .CHARACTER && strings.contains_rune("acghkenptuvwy", key.character) {
            return PromptKeyAction(key), false
        }
        if key.code == .CHARACTER {
            return .NONE, !control && .ALT not_in key.modifiers
        }
        return PromptKeyAction(key), false
    }
    if .ALT in key.modifiers || (control && key.code != .CHARACTER) {
        return .NONE, false
    }
    #partial switch key.code {
    case .BACKSPACE: return .LEFT, false
    case .ESCAPE:
        p.command_mode = false
        return .NONE, false
    case .ENTER:     return .ENTER, false
    case .DELETE:    return .DELETE, false
    case .LEFT:      return .LEFT, false
    case .RIGHT:     return .RIGHT, false
    case .UP:        return .UP, false
    case .DOWN:      return .DOWN, false
    case .CHARACTER:
    case:            return .NONE, false
    }
    if control {
        return (PromptKeyAction(key) if key.character == 'c' || key.character == 'h' else .NONE), false
    }
    switch key.character {
    case 'A', 'I', 'C', 's', 'a':                        // these go back to typing, and then act
        p.command_mode = false
    case 'S':
        p.command_mode = false
        return .CLEAR, false
    case 'i':
        p.command_mode = false
        return .NONE, false
    }
    switch key.character {
    case 'A', '$':      return .END, false
    case 'I', '0', '^': return .HOME, false
    case 'C', 'D':      return .CUT_END, false
    case 'X':           return .BACKSPACE, false
    case 'b':           return .BACKWARD_WORD, false
    case 'B':           return .VI_BIG_BACK, false
    case 'd':           return .CLEAR, false
    case 'e':           return .VI_END, false
    case 'E':           return .VI_BIG_END, false
    case 'w':           return .VI_WORD, false
    case 'W':           return .VI_BIG_WORD, false
    case 'p':           return .PASTE, false
    case 'q':           return .CANCEL, false
    case 's', 'x':      return .DELETE, false
    case 'j':           return .DOWN, false
    case 'k':           return .UP, false
    case 'h':           return .LEFT, false
    case 'a', 'l':      return .RIGHT, false
    }
    return .NONE, false
}

@(private = "file")
PromptBlank :: proc(p: ^Prompt, at: int) -> bool {
    return at < p.length && p.input[at] == ' '
}

@(private = "file")
PromptSeparator :: proc(p: ^Prompt, at: int, separators: string) -> bool {
    return at < p.length && p.input[at] < utf8.RUNE_SELF && strings.contains_rune(separators, p.input[at])
}

// Where the next word starts (tmux's `status_prompt_forward_word`; emacs stops behind the word).
@(private = "file")
PromptForwardWord :: proc(p: ^Prompt, vi: bool, separators: string) {
    at: int = p.cursor
    for !vi && PromptBlank(p, at) {
        at += 1
    }
    if at < p.length {
        separator: bool = PromptSeparator(p, at, separators) && !PromptBlank(p, at)
        for {
            at += 1
            if PromptBlank(p, at) {
                for vi && PromptBlank(p, at) {
                    at += 1
                }
                break
            }
            if at == p.length || separator != PromptSeparator(p, at, separators) {
                break
            }
        }
    }
    p.cursor = at
}

// On the last character of the word that follows.
@(private = "file")
PromptEndWord :: proc(p: ^Prompt, separators: string) {
    at: int = p.cursor
    if at == p.length {
        return
    }
    for {
        at += 1
        if at == p.length {
            p.cursor = at
            return
        }
        if !PromptBlank(p, at) {
            break
        }
    }
    separator: bool = PromptSeparator(p, at, separators)
    for {
        at += 1
        if at == p.length || PromptBlank(p, at) || separator != PromptSeparator(p, at, separators) {
            break
        }
    }
    p.cursor = at - 1
}

// Where the word before the cursor starts.
@(private = "file")
PromptWordStart :: proc(p: ^Prompt, separators: string) -> int {
    at: int = p.cursor
    for at != 0 {
        at -= 1
        if !PromptBlank(p, at) {
            break
        }
    }
    separator: bool = PromptSeparator(p, at, separators)
    for at != 0 {
        at -= 1
        if PromptBlank(p, at) || separator != PromptSeparator(p, at, separators) {
            return at + 1
        }
    }
    return at
}

// What was cut last, else the newest paste buffer, up to its first control character.
@(private = "file")
PromptInsertSaved :: proc(c: ^CommandContext) {
    p: ^Prompt = &c.prompt
    text: string = PromptTextGet(&p.saved)
    if text == "" && c.home.server.buffer_count > 0 {
        text = c.home.server.buffers[c.home.server.buffer_count - 1]
    }
    for r in text {
        if r < ' ' || r == 0x7f {
            break
        }
        PromptInsert(p, r)
    }
}

@(private)
PromptTextSet :: proc(t: ^PromptText, text: string) -> bool {
    if len(text) > len(t.bytes) {
        return false
    }
    t.length = copy(t.bytes[:], text)
    return true
}

PromptTextGet :: proc(t: ^PromptText) -> string {
    return string(t.bytes[:t.length])
}

// The part of a comma separated list for a field.
@(private)
PromptPart :: proc(list: string, index: int, literal: bool) -> string {
    if literal {
        return list if index == 0 else ""
    }
    rest: string = list
    for i := 0; ; i += 1 {
        end: int = strings.index_byte(rest, ',')
        if i == index {
            return rest if end < 0 else rest[:end]
        }
        if end < 0 {
            return ""
        }
        rest = rest[end + 1:]
    }
}

// What stands in front of the input (temp memory).
PromptLabel :: proc(p: ^Prompt) -> string {
    label: string = PromptPart(PromptTextGet(&p.labels), p.field, p.literal)
    return strings.concatenate({label, " "}, context.temp_allocator) if p.space else label
}

// The text typed so far (temp memory).
PromptInput :: proc(p: ^Prompt) -> string {
    return utf8.runes_to_string(p.input[:p.length], context.temp_allocator)
}

@(private)
PromptSetInput :: proc(p: ^Prompt, text: string) {
    p.length = 0
    for r in text {
        if p.length == len(p.input) {
            break
        }
        p.input[p.length] = r
        p.length += 1
    }
    p.cursor = p.length
}

@(private)
PromptActivePane :: proc(c: ^CommandContext) -> int {
    if c.home == nil || c.home.current == nil || c.home.current.count == 0 {
        return -1
    }
    return WindowActive(c.home.current).id
}

@(private)
PromptStartField :: proc(c: ^CommandContext) {
    p: ^Prompt = &c.prompt
    PromptSetInput(p, PromptPart(PromptTextGet(&p.inputs), p.field, p.literal))
    p.history_at = c.home.server.history_count
}

// Only a client that is looking can be asked: a command typed in a shell has nobody to type the answer.
@(private)
PromptAllowed :: proc(c: ^CommandContext) -> bool {
    if !c.attached || c.home == nil {
        c.message = "no current client"
        return false
    }
    return true
}

@(private)
CmdCommandPrompt :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("1CbeFiklI:NPp:t:T:", args)
    if !ok {
        c.message = reason
        return false
    }
    if a.present['i'] {
        c.message = "command-prompt: -i is not supported"
        return false
    }
    if len(a.positional) > 1 {
        c.message = "command-prompt: too many arguments"
        return false
    }
    if !PromptAllowed(c) {
        return false
    }
    if c.prompt.kind != .NONE {
        return true
    }
    p: ^Prompt = &c.prompt
    p^ = {single = a.present['1'], numeric = a.present['N'], key_name = a.present['k'], literal = a.present['l']}
    ctx: FormatContext = {c.session, c.window, -1}
    template: string = a.positional[0] if len(a.positional) > 0 else ""
    if a.present['F'] {
        template = FormatExpand(ctx, template)
    }
    label: string
    switch {
    case a.present['p']:
        label, p.space = FormatExpand(ctx, a.value['p']), true
    case template != "":
        word: string = template
        if end := strings.index_any(word, " ,"); end >= 0 {
            word = word[:end]
        }
        label, p.space, p.literal = fmt.tprintf("(%s)", word), true, true
    case:
        label, p.literal = ":", true
    }
    inputs: string = FormatExpand(ctx, a.value['I']) if a.present['I'] else ""
    if !PromptTextSet(&p.template, template) || !PromptTextSet(&p.labels, label) || !PromptTextSet(&p.inputs, inputs) {
        c.message = "command-prompt: too long"
        return false
    }
    p.kind = .COMMAND
    p.fields = 1 if p.literal else strings.count(label, ",") + 1
    p.pane = PromptActivePane(c)
    PromptStartField(c)
    return true
}

@(private)
CmdConfirmBefore :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("bc:p:t:y", args)
    if !ok {
        c.message = reason
        return false
    }
    if len(a.positional) != 1 {
        c.message = "confirm-before: usage: confirm-before [-y] [-c key] [-p prompt] command"
        return false
    }
    key: rune = 'y'
    if a.present['c'] {
        text: string = a.value['c']
        if len(text) != 1 || text[0] <= 31 || text[0] >= 127 {
            c.message = "invalid confirm key"
            return false
        }
        key = rune(text[0])
    }
    if !PromptAllowed(c) {
        return false
    }
    if c.prompt.kind != .NONE {
        return true
    }
    p: ^Prompt = &c.prompt
    p^ = {literal = true, confirm_key = key, default_yes = a.present['y'], fields = 1}
    command: string = a.positional[0]
    label: string
    if a.present['p'] {
        label, p.space = FormatExpand({c.session, c.window, -1}, a.value['p']), true
    } else {
        word: string = command
        if end := strings.index_byte(word, ' '); end >= 0 {
            word = word[:end]
        }
        label = fmt.tprintf("Confirm '%s'? (%r/n) ", word, key)
    }
    if !PromptTextSet(&p.template, command) || !PromptTextSet(&p.labels, label) {
        c.message = "confirm-before: too long"
        return false
    }
    p.kind = .CONFIRM
    p.pane = PromptActivePane(c)
    return true
}

// `(search)` of `choose-tree`: no history, no template.
@(private)
PromptSearch :: proc(c: ^CommandContext) {
    p: ^Prompt = &c.prompt
    p^ = {kind = .SEARCH, literal = true, space = true, fields = 1, pane = PromptActivePane(c)}
    PromptTextSet(&p.labels, "(search)")
}

// `(filter)` of `choose-tree`, with the filter there is.
@(private)
PromptFilter :: proc(c: ^CommandContext) {
    p: ^Prompt = &c.prompt
    p^ = {kind = .FILTER, literal = true, space = true, fields = 1, pane = PromptActivePane(c)}
    PromptTextSet(&p.labels, "(filter)")
    PromptSetInput(p, string(c.tree.filter[:c.tree.filter_length]))
}

// tmux's `cmd_template_replace`: `%N` of the number of the answer, and the first `%%`, become the answer. In `'%%'` quotes are escaped, after `%%%` or `%1%` the
// characters that mean something between double quotes are.
TemplateReplace :: proc(template: string, answer: string, number: int) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    replaced: bool
    for i := 0; i < len(template); i += 1 {
        if template[i] != '%' || i + 1 >= len(template) {
            strings.write_byte(&out, template[i])
            continue
        }
        next: byte = template[i + 1]
        single, double: bool
        switch {
        case next >= '1' && next <= '9' && int(next - '0') == number:
        case next == '%' && !replaced:
            replaced, single = true, true
        case:
            strings.write_byte(&out, '%')
            continue
        }
        i += 1
        if i + 1 < len(template) && template[i + 1] == '%' {
            i += 1
            single, double = false, true
        }
        for b in transmute([]u8)answer {
            if single && b == '\'' {
                strings.write_string(&out, `'\''`)
                continue
            }
            if double && strings.index_byte(`"\$;~`, b) >= 0 {
                strings.write_byte(&out, '\\')
            }
            strings.write_byte(&out, b)
        }
    }
    return strings.to_string(out)
}

PromptHistoryAdd :: proc(sv: ^Server, line: string) {
    if line == "" || (sv.history_count > 0 && sv.history[sv.history_count - 1] == line) {
        return
    }
    // `prompt-history-limit` (tmux 100); the storage holds PROMPT_HISTORY_MAX
    limit: int = min(OptionNumber(&sv.global, "prompt-history-limit"), PROMPT_HISTORY_MAX)
    if limit <= 0 {
        return
    }
    for sv.history_count >= limit {
        delete(sv.history[0], sv.allocator)
        copy(sv.history[:], sv.history[1:])
        sv.history_count -= 1
    }
    sv.history[sv.history_count] = strings.clone(line, sv.allocator)
    sv.history_count += 1
}

// The file `history-file` names: an absolute path, or `~/` under the home folder (as tmux; anything else is no file).
@(private)
PromptHistoryPath :: proc(sv: ^Server) -> (path: string, ok: bool) {
    text: string = OptionText(&sv.global, "history-file")
    switch {
    case text == "":
        return "", false
    case strings.has_prefix(text, "~/"):
        home: string = os.get_env("USERPROFILE" if ODIN_OS == .Windows else "HOME", context.temp_allocator)
        if home == "" {
            return "", false
        }
        return fmt.tprintf("%s%s", home, text[1:]), true
    case filepath.is_abs(text) || text[0] == '/':
        return text, true
    }
    return "", false
}

// Reads the lines of `history-file` into the history (`type:text`; a line without a known type is a command, as in old tmux files). Only the command
// prompt has a history here, the other types of tmux (search, target, window-target) are left out, and so out of the file when it is saved again.
PromptHistoryLoad :: proc(sv: ^Server) {
    path, ok := PromptHistoryPath(sv)
    if !ok {
        return
    }
    data, error := os.read_entire_file(path, context.temp_allocator)
    if error != nil {
        return
    }
    for line in strings.split_lines(string(data), context.temp_allocator) {
        text: string = line
        if colon := strings.index_byte(line, ':'); colon >= 0 {
            switch line[:colon] {
            case "command":
                text = line[colon + 1:]
            case "search", "target", "window-target":
                continue
            }
        }
        PromptHistoryAdd(sv, text)
    }
}

// Writes the history back (at the end of the server, as tmux does).
PromptHistorySave :: proc(sv: ^Server) {
    path, ok := PromptHistoryPath(sv)
    if !ok {
        return
    }
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    for line in sv.history[:sv.history_count] {
        fmt.sbprintfln(&out, "command:%s", line)
    }
    _ = os.write_entire_file(path, transmute([]byte)strings.to_string(out))
}

PromptHistoryDestroy :: proc(sv: ^Server) {
    for line in sv.history[:sv.history_count] {
        delete(line, sv.allocator)
    }
    sv.history_count = 0
}

// The command of an answered prompt. It runs with the prompt closed, so that it can open one of its own.
@(private)
PromptRun :: proc(c: ^CommandContext, command: string) {
    p: ^Prompt = &c.prompt
    // a command that was meant for a pane must not hit another one (the pane can end, or another client move away, while the question is open)
    meant_for_pane: bool = p.kind == .CONFIRM || p.template.length > 0
    changed: bool = meant_for_pane && p.pane != PromptActivePane(c)
    p.kind = .NONE
    if changed {
        c.message = "cancelled: the active pane changed"
        return
    }
    CommandRunText(c, command)
}

@(private)
PromptSubmit :: proc(c: ^CommandContext) {
    p: ^Prompt = &c.prompt
    answer: string = PromptInput(p)
    if p.kind == .SEARCH {
        p.kind = .NONE
        TreeSearchFor(c, answer)
        return
    }
    if p.kind == .CUSTOMIZE {
        p.kind = .NONE
        CustomizeAnswer(c, strings.clone(answer, context.temp_allocator))
        return
    }
    if p.kind == .FILTER {
        p.kind = .NONE
        c.tree.filter_length = copy(c.tree.filter[:], answer)
        return
    }
    if !p.numeric {
        PromptHistoryAdd(c.home.server, answer)
    }
    if p.answers.length + len(answer) + 1 > len(p.answers.bytes) {
        p.kind = .NONE
        c.message = "command-prompt: the answers are too long"
        return
    }
    p.answers.length += copy(p.answers.bytes[p.answers.length:], answer)
    p.answers.bytes[p.answers.length] = 0
    p.answers.length += 1
    p.field += 1
    if p.field < p.fields {
        PromptStartField(c)
        return
    }
    command: string = PromptTextGet(&p.template)
    if command == "" {
        command = "%1"
    }
    rest: string = PromptTextGet(&p.answers)
    for number := 1; rest != ""; number += 1 {
        end: int = strings.index_byte(rest, 0)
        command = TemplateReplace(command, rest[:end], number)
        rest = rest[end + 1:]
    }
    PromptRun(c, strings.clone(command, context.temp_allocator))
}

@(private)
PromptInsert :: proc(p: ^Prompt, r: rune) {
    if p.length == len(p.input) {
        return
    }
    copy(p.input[p.cursor + 1:p.length + 1], p.input[p.cursor:p.length])
    p.input[p.cursor] = r
    p.length += 1
    p.cursor += 1
}

// Takes the characters from `from` to `to` out of the input.
@(private)
PromptDelete :: proc(p: ^Prompt, from: int, to: int) {
    copy(p.input[from:], p.input[to:p.length])
    p.length -= to - from
    p.cursor = from
}

@(private)
PromptRecall :: proc(c: ^CommandContext, step: int) {
    p: ^Prompt = &c.prompt
    sv: ^Server = c.home.server
    at: int = clamp(p.history_at + step, 0, sv.history_count)
    if at == p.history_at {
        return
    }
    p.history_at = at
    PromptSetInput(p, sv.history[at] if at < sv.history_count else "")
}

// A key while the prompt is open. True when the prompt closed and the key is still to be handled (`-N`).
PromptKey :: proc(c: ^CommandContext, key: tui.Key) -> (pass_on: bool) {
    p: ^Prompt = &c.prompt
    control: bool = .CTRL in key.modifiers
    typed: bool = key.code == .CHARACTER && !control && .ALT not_in key.modifiers
    if p.key_name {
        PromptSetInput(p, KeyString(key))
        PromptSubmit(c)
        return false
    }
    if p.numeric {
        if typed && key.character >= '0' && key.character <= '9' {
            PromptInsert(p, key.character)
            return false
        }
        PromptSubmit(c)
        return true
    }
    cancels: bool = key.code == .ESCAPE || (control && key.code == .CHARACTER && (key.character == 'c' || key.character == 'g'))
    if p.kind == .CONFIRM {
        if (typed && key.character == p.confirm_key) || (key.code == .ENTER && p.default_yes) {
            PromptRun(c, strings.clone(PromptTextGet(&p.template), context.temp_allocator))
        } else {
            p.kind = .NONE
        }
        return false
    }
    action: PromptAction
    insert: bool
    if p.single {
        action, insert = PromptKeyAction(key), typed
        if cancels {
            action = .CANCEL
        }
    } else if OptionNumber(&c.home.options, "status-keys") == 1 {
        action, insert = PromptViKey(p, key)
    } else {
        action, insert = PromptKeyAction(key), typed
    }
    if insert {
        PromptInsert(p, key.character)
        if p.single {
            PromptSubmit(c)
        }
        return false
    }
    separators: string = OptionText(&c.home.options, "word-separators")
    switch action {
    case .NONE:
    case .CANCEL:
        if p.kind == .SEARCH {
            TreeSearchFor(c, "")
        }
        p.kind = .NONE
    case .ENTER:
        PromptSubmit(c)
    case .LEFT:
        p.cursor = max(p.cursor - 1, 0)
    case .RIGHT:
        p.cursor = min(p.cursor + 1, p.length)
    case .HOME:
        p.cursor = 0
    case .END:
        p.cursor = p.length
    case .BACKSPACE:
        if p.cursor > 0 {
            PromptDelete(p, p.cursor - 1, p.cursor)
        }
    case .DELETE:
        if p.cursor < p.length {
            PromptDelete(p, p.cursor, p.cursor + 1)
        }
    case .CLEAR:
        PromptSetInput(p, "")
    case .CUT_END:
        p.length = p.cursor
    case .CUT_WORD:
        at: int = PromptWordStart(p, separators)
        PromptTextSet(&p.saved, utf8.runes_to_string(p.input[at:min(p.cursor, at + len(p.saved.bytes) / utf8.UTF_MAX)], context.temp_allocator))
        PromptDelete(p, at, p.cursor)
    case .PASTE:
        PromptInsertSaved(c)
    case .SWAP:
        at: int = min(p.cursor + 1, p.length)
        if at >= 2 {
            p.input[at - 2], p.input[at - 1] = p.input[at - 1], p.input[at - 2]
            p.cursor = at
        }
    case .UP:
        if p.kind == .COMMAND {
            PromptRecall(c, -1)
        }
    case .DOWN:
        if p.kind == .COMMAND {
            PromptRecall(c, 1)
        }
    case .FORWARD_WORD:
        PromptForwardWord(p, false, separators)
    case .BACKWARD_WORD:
        p.cursor = PromptWordStart(p, separators)
    case .VI_BIG_BACK:
        p.cursor = PromptWordStart(p, "")
    case .VI_WORD:
        PromptForwardWord(p, true, separators)
    case .VI_BIG_WORD:
        PromptForwardWord(p, true, "")
    case .VI_END:
        PromptEndWord(p, separators)
    case .VI_BIG_END:
        PromptEndWord(p, "")
    }
    return false
}

// Pasted text goes into an open prompt, up to the end of its first line.
PromptPaste :: proc(p: ^Prompt, text: string) {
    if p.kind == .CONFIRM || p.kind == .NONE {
        return
    }
    for r in text {
        if r == '\r' || r == '\n' {
            break
        }
        PromptInsert(p, r if r >= ' ' else ' ')
    }
}

@(private)
RuneColumns :: proc(r: rune) -> int {
    bytes, size := utf8.encode_rune(r)
    return tui.TuiTextWidth(string(bytes[:size]))
}

// The prompt on the row `y`: the label, the input around the cursor, and the cursor.
PromptDraw :: proc(p: ^Prompt, t: ^tui.Tui, y: int, style: tui.Style) {
    label: string = PromptLabel(p)
    tui.TuiText(t, 0, y, label, style)
    x: int = tui.TuiTextWidth(label)
    // a long input scrolls so that the cursor stays on the screen
    first: int
    before: int
    for r in p.input[:p.cursor] {
        before += RuneColumns(r)
    }
    for first < p.cursor && x + before >= t.columns {
        before -= RuneColumns(p.input[first])
        first += 1
    }
    if first < p.length {
        tui.TuiText(t, x, y, utf8.runes_to_string(p.input[first:p.length], context.temp_allocator), style)
    }
    tui.TuiCursor(t, min(x + before, t.columns - 1), y, true)
}

@(test)
TemplateReplaceTest :: proc(t: ^testing.T) {
    testing.expect_value(t, TemplateReplace("%1", "kill-pane -t 1", 1), "kill-pane -t 1")
    testing.expect_value(t, TemplateReplace("rename-window -- '%%'", "it's", 1), `rename-window -- 'it'\''s'`)
    testing.expect_value(t, TemplateReplace(`display "%%%"`, `a"$`, 1), `display "a\"\$"`)
    testing.expect_value(t, TemplateReplace("%1 %2 %%", "a", 1), "a %2 a")
    testing.expect_value(t, TemplateReplace(TemplateReplace("x %% y %%", "one", 1), "two", 2), "x one y two")
    testing.expect_value(t, TemplateReplace("100% sure", "x", 1), "100% sure")
}

@(test)
PromptViTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/k"}
    } else {
        command: []string = {"/bin/sh"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command = command
    defer ServerDestroy(&sv)
    c: CommandContext = {server = &sv, attached = true}
    testing.expect(t, CommandRunText(&c, "new-session -d -s a"), c.message)
    c.home = sv.sessions[0]
    testing.expect(t, CommandRunText(&c, "set -g status-keys vi ; command-prompt -p x"), c.message)

    // typed text, then after Escape: keys by name or one rune each, and the line and cursor that come of them
    Keys :: proc(c: ^CommandContext, keys: string) {
        for r in keys {
            key: tui.Key = {code = .CHARACTER, character = r}
            if r == '\e' {
                key = {code = .ESCAPE}
            }
            PromptKey(c, key)
        }
    }
    Line :: proc(t: ^testing.T, c: ^CommandContext, keys: string, input: string, cursor: int, loc := #caller_location) {
        Keys(c, keys)
        testing.expect_value(t, PromptInput(&c.prompt), input, loc = loc)
        testing.expect_value(t, c.prompt.cursor, cursor, loc = loc)
    }
    Line(t, &c, "one two.six", "one two.six", 11)
    Line(t, &c, "\e0", "one two.six", 0)
    testing.expect(t, c.prompt.command_mode)
    Line(t, &c, "w", "one two.six", 4)
    Line(t, &c, "e", "one two.six", 6)
    Line(t, &c, "W", "one two.six", 11)
    Line(t, &c, "b", "one two.six", 8)
    Line(t, &c, "B", "one two.six", 4)
    Line(t, &c, "x", "one wo.six", 4)
    Line(t, &c, "hh", "one wo.six", 2)
    Line(t, &c, "ay", "oney wo.six", 4)                // `a` goes back to typing, a character further
    Line(t, &c, "\e$", "oney wo.six", 11)
    Line(t, &c, "0D", "", 0)
    Line(t, &c, "iab cd\eS", "", 0)                    // `i` types again, `S` empties the line
    testing.expect(t, !c.prompt.command_mode)
    Line(t, &c, "ab\e0\eq", "qab", 1)                  // a second Escape goes back to typing: `q` is a letter there
    Line(t, &c, "\e", "qab", 1)
    Keys(&c, "q")
    testing.expect_value(t, c.prompt.kind, PromptKind.NONE)
}

@(test)
PromptHistoryFileTest :: proc(t: ^testing.T) {
    temp, _ := os.temp_dir(context.temp_allocator)
    path: string = fmt.tprintf("%s/mux_history_test.txt", temp)
    defer os.remove(path)
    _ = os.write_entire_file(path, transmute([]byte)string("command:old one\nsearch:skipped\nplain line\n"))
    sv: Server
    ServerInit(&sv, context.allocator)
    bindings: Bindings
    c: CommandContext = {server = &sv, bindings = &bindings}
    testing.expect(t, CommandRunText(&c, fmt.tprintf("set -s history-file '%s'", path)), c.message)
    PromptHistoryLoad(&sv)
    testing.expect_value(t, sv.history_count, 2)
    PromptHistoryAdd(&sv, "new one")
    testing.expect(t, CommandRunText(&c, "set -s prompt-history-limit 2"), c.message)
    PromptHistoryAdd(&sv, "newest")
    testing.expect_value(t, sv.history_count, 2)
    ServerDestroy(&sv)                                   // saves
    data, _ := os.read_entire_file(path, context.temp_allocator)
    testing.expect_value(t, string(data), "command:new one\ncommand:newest\n")
}

@(test)
PromptTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/k"}
    } else {
        command: []string = {"/bin/sh"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command = command
    defer ServerDestroy(&sv)
    bindings: Bindings
    c: CommandContext = {server = &sv, bindings = &bindings, attached = true}
    testing.expect(t, CommandRunDefaults(&c), c.message)
    testing.expect(t, CommandRunText(&c, "new-session -d -s a"), c.message)
    c.home = sv.sessions[0]

    Type :: proc(c: ^CommandContext, text: string) {
        for r in text {
            key: tui.Key = {code = .CHARACTER, character = r}
            if r == '\r' {
                key = {code = .ENTER}
            }
            ClientKey(c, key)
        }
    }
    Bound :: proc(c: ^CommandContext, character: rune) {
        ClientKey(c, {code = .CHARACTER, character = 'b', modifiers = {.CTRL}})
        ClientKey(c, {code = .CHARACTER, character = character})
    }

    // ":" runs what is typed, with the editing keys; the prompt closes
    Bound(&c, ':')
    testing.expect_value(t, c.prompt.kind, PromptKind.COMMAND)
    testing.expect_value(t, PromptLabel(&c.prompt), ":")
    Type(&c, "new-window -n tow")
    ClientKey(&c, {code = .LEFT})
    ClientKey(&c, {code = .BACKSPACE})
    ClientKey(&c, {code = .END})
    Type(&c, "o\r")
    testing.expect_value(t, c.prompt.kind, PromptKind.NONE)
    testing.expect_value(t, c.home.count, 2)
    testing.expect_value(t, WindowName(c.home.current), "two")

    // the line comes back from the history
    Bound(&c, ':')
    ClientKey(&c, {code = .UP})
    testing.expect_value(t, PromptInput(&c.prompt), "new-window -n two")
    ClientKey(&c, {code = .ESCAPE})
    testing.expect_value(t, c.prompt.kind, PromptKind.NONE)

    // "," offers the name; a quote in the answer stays part of it
    Bound(&c, ',')
    testing.expect_value(t, PromptLabel(&c.prompt), "(rename-window) ")
    testing.expect_value(t, PromptInput(&c.prompt), "two")
    ClientKey(&c, {code = .CHARACTER, character = 'u', modifiers = {.CTRL}})
    Type(&c, "bob's\r")
    testing.expect_value(t, WindowName(c.home.current), "bob's")

    // several prompts fill %1 and %2
    testing.expect(t, CommandRunText(&c, `command-prompt -p "first,second" "new-window -n '%1-%2'"`), c.message)
    testing.expect_value(t, PromptLabel(&c.prompt), "first ")
    Type(&c, "a\r")
    testing.expect_value(t, PromptLabel(&c.prompt), "second ")
    Type(&c, "b\r")
    testing.expect_value(t, WindowName(c.home.current), "a-b")

    // "&" asks: only the key says yes
    Bound(&c, '&')
    testing.expect_value(t, PromptLabel(&c.prompt), "kill-window a-b? (y/n) ")
    Type(&c, "n")
    testing.expect_value(t, c.home.count, 3)
    Bound(&c, '&')
    Type(&c, "y")
    testing.expect_value(t, c.home.count, 2)
    testing.expect(t, CommandRunText(&c, "confirm-before -y kill-window"), c.message)
    testing.expect_value(t, PromptLabel(&c.prompt), "Confirm 'kill-window'? (y/n) ")
    Type(&c, "\r")
    testing.expect_value(t, c.home.count, 1)

    // a question about a pane that is no longer the active one does nothing
    testing.expect(t, CommandRunText(&c, "split-window"), c.message)
    Bound(&c, 'x')
    testing.expect(t, CommandRunText(&c, "select-pane -t +"), c.message)
    Type(&c, "y")
    testing.expect_value(t, c.home.current.count, 2)

    // nobody to ask for a command from a shell
    outside: CommandContext = {server = &sv, bindings = &bindings}
    testing.expect(t, !CommandRunText(&outside, "command-prompt"))
    testing.expect_value(t, outside.message, "no current client")
}

// `show-prompt-history` and `clear-prompt-history [-T type]`, as tmux. Only the command prompt keeps a history here; the other types of tmux are empty.
@(private)
CmdPromptHistory :: proc(c: ^CommandContext, name: string, args: []string) -> bool {
    a, reason, ok := ArgsParse("T:", args)
    if !ok {
        c.message = reason
        return false
    }
    TYPES := [?]string{"command", "search", "target", "window-target"}
    type: string = a.value['T']
    if a.present['T'] && type != TYPES[0] && type != TYPES[1] && type != TYPES[2] && type != TYPES[3] {
        c.message = fmt.tprintf("invalid type: %s", type)
        return false
    }
    sv: ^Server = c.server if c.server != nil else c.home.server
    if strings.has_prefix(name, "clear") {
        if !a.present['T'] || type == TYPES[0] {
            PromptHistoryDestroy(sv)
        }
        return true
    }
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    for listed in TYPES {
        if a.present['T'] && listed != type {
            continue
        }
        fmt.sbprintf(&out, "History for %s:\n\n", listed)
        if listed == TYPES[0] {
            for line, i in sv.history[:sv.history_count] {
                fmt.sbprintf(&out, "%d: %s\n", i + 1, line)
            }
        }
        strings.write_byte(&out, '\n')
    }
    c.message = strings.trim_right(strings.to_string(out), "\n")
    return true
}

@(test)
PromptHistoryCommandTest :: proc(t: ^testing.T) {
    sv: Server
    ServerInit(&sv, context.allocator)
    defer ServerDestroy(&sv)
    bindings: Bindings
    c: CommandContext = {server = &sv, bindings = &bindings}
    // without a session: a configuration or a command from a shell may ask
    testing.expect(t, CommandRunText(&c, "start-server"), c.message)
    PromptHistoryAdd(&sv, "kill-window")
    PromptHistoryAdd(&sv, "split-window -h")
    testing.expect(t, CommandRunText(&c, "show-prompt-history -T command"), c.message)
    testing.expect_value(t, c.message, "History for command:\n\n1: kill-window\n2: split-window -h")
    testing.expect(t, CommandRunText(&c, "showphist"), c.message)
    testing.expect(t, strings.contains(c.message, "History for window-target:"), c.message)
    testing.expect(t, !CommandRunText(&c, "clear-prompt-history -T nonsense"))
    testing.expect_value(t, c.message, "invalid type: nonsense")
    testing.expect(t, CommandRunText(&c, "clear-prompt-history -T search"), c.message)
    testing.expect_value(t, sv.history_count, 2)
    testing.expect(t, CommandRunText(&c, "clearphist"), c.message)
    testing.expect_value(t, sv.history_count, 0)
}
