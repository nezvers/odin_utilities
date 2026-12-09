#+build !js
// Command rules that behave like Claude Code's permission rules (code.claude.com/docs/en/permissions, read 2026-12-08): allow, ask and deny,
// deny first; a rule without `*` is one exact command, `*` is any text, a trailing " *" also matches the bare command, ":*" is the same;
// joined commands pass only when every part does; read only commands run unasked; command rules are kept per repository. The file is amsg's
// own, in the person's settings folder: never in the repository, which others can write, nor in Claude Code's settings.
package ai_messaging

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

RULES_MAX :: 64
RULE_TEXT_MAX :: 200
RULES_FILE_MAX :: 64 * 1024
RULE_SAVE_MOST :: 5                      // rules one answer adds for a joined command, as Claude Code

RuleVerb :: enum {
    DENY,                                // refused in every mode
    ASK,                                 // asked in every mode
    ALLOW,
}

RuleVerdict :: enum {
    NONE,                                // no rule says: the mode decides
    DENY,
    ASK,
    ALLOW,
}

Rule :: struct {
    verb: RuleVerb,
    text: [RULE_TEXT_MAX]byte,
    length: int,
}

AllowRules :: struct {
    list: [RULES_MAX]Rule,
    count: int,
    changes: bool,                       // files of the working folder change without a question, until the program ends
    file_data: [600]byte,
    file_length: int,                    // 0: nothing is kept
    root_data: [600]byte,                // the repository (else the folder) the rules in `list` belong to
    root_length: int,
    asked: [ASKED_MAX][ASKED_LENGTH]byte, // rules for commands that were asked about lately, newest first (not kept: a front end offers them for --allow and the like)
    asked_length: [ASKED_MAX]int,
    asked_count: int,
}

ASKED_MAX :: 12
ASKED_LENGTH :: 160

// A question was shown: the command and the rules the question offers for it are remembered (newest first, each once) for completion of `--allow`,
// `--never` and `--always-ask`. Only commands are kept; a path or an unknown tool has no rule typed by hand.
RulesAsked :: proc(rules: ^AllowRules, folder: string, kind: QuestionKind, subject: string) {
    if kind != .RUN {
        return
    }
    remember :: proc(rules: ^AllowRules, text: string) {
        if text == "" || len(text) > ASKED_LENGTH {
            return
        }
        at: int = rules.asked_count
        for i in 0 ..< rules.asked_count {
            if string(rules.asked[i][:rules.asked_length[i]]) == text {
                at = i
                break
            }
        }
        if at == rules.asked_count {
            if rules.asked_count < ASKED_MAX {
                rules.asked_count += 1
            } else {
                at = ASKED_MAX - 1                       // the oldest goes
            }
        }
        for i := at; i > 0; i -= 1 {                     // everything before it moves down one: the new one is first
            rules.asked[i] = rules.asked[i - 1]
            rules.asked_length[i] = rules.asked_length[i - 1]
        }
        rules.asked_length[0] = copy(rules.asked[0][:], text)
    }
    suggestion: string = RuleSuggestion(rules, folder, kind, subject)
    parts: []string = strings.split(suggestion, ", ", context.temp_allocator)
    for i := len(parts) - 1; i >= 0; i -= 1 {            // the first suggestion ends up first
        remember(rules, parts[i])
    }
    remember(rules, strings.trim_space(subject))         // the command itself is the most exact rule: it goes in front
}

// The rules to offer (newest first, temp allocator).
RulesAskedList :: proc(rules: ^AllowRules) -> []string {
    list: []string = make([]string, rules.asked_count, context.temp_allocator)
    for i in 0 ..< rules.asked_count {
        list[i] = string(rules.asked[i][:rules.asked_length[i]])
    }
    return list
}

RuleText :: proc(rule: ^Rule) -> string {
    return string(rule.text[:rule.length])
}

// `*` is any text, also none; everything else stands for itself.
@(private = "file")
Wildcard :: proc(pattern: string, text: string, fold: bool) -> bool {
    p, t: int
    star: int = -1
    mark: int
    lower :: proc(c: u8, fold: bool) -> u8 {
        return c + 32 if fold && c >= 'A' && c <= 'Z' else c
    }
    for t < len(text) {
        if p < len(pattern) && pattern[p] == '*' {
            star, mark = p, t
            p += 1
        } else if p < len(pattern) && lower(pattern[p], fold) == lower(text[t], fold) {
            p += 1
            t += 1
        } else if star >= 0 {
            mark += 1
            p, t = star + 1, mark
        } else {
            return false
        }
    }
    for p < len(pattern) && pattern[p] == '*' {
        p += 1
    }
    return p == len(pattern)
}

// Does `rule` match one command? Without case on Windows, as Claude Code does for PowerShell.
RuleMatches :: proc(rule: string, command: string) -> bool {
    pattern: string = rule
    if strings.has_suffix(pattern, ":*") {
        pattern = fmt.tprintf("%s *", pattern[:len(pattern) - 2])
    }
    fold: bool = ODIN_OS == .Windows
    if strings.has_suffix(pattern, " *") && strings.count(pattern, "*") == 1 && Wildcard(pattern[:len(pattern) - 2], command, fold) {
        return true
    }
    return Wildcard(pattern, command, fold)
}

// The first word and what follows it.
@(private = "file")
FirstWord :: proc(command: string) -> (word: string, rest: string) {
    space: int = strings.index_any(command, " \t")
    if space < 0 {
        return command, ""
    }
    return command[:space], strings.trim_left_space(command[space:])
}

// Without the wrappers Claude Code looks through; `assignments` also drops leading NAME=value (for deny and ask only: an allow rule must
// not match past them).
@(private = "file")
Unwrapped :: proc(command: string, assignments: bool) -> string {
    left: string = command
    for {
        word, rest := FirstWord(left)
        if rest == "" {
            return left
        }
        switch word {
        case "timeout", "time", "nice", "nohup", "stdbuf", "command", "builtin", "noglob":
            for {
                next, after := FirstWord(rest)               // its flags and the time of `timeout`
                if after == "" || !(strings.has_prefix(next, "-") || (word == "timeout" && next[0] >= '0' && next[0] <= '9')) {
                    break
                }
                rest = after
            }
        case "xargs":
            if strings.has_prefix(rest, "-") {
                return left
            }
        case:
            if !assignments || strings.index_byte(word, '=') <= 0 {
                return left
            }
        }
        left = rest
    }
}

// The common aliases, so that a deny or ask rule for the cmdlet or the command also holds for them.
@(private = "file")
Canonical :: proc(command: string) -> string {
    when ODIN_OS == .Windows {
        word, rest := FirstWord(command)
        name: string
        switch strings.to_lower(word, context.temp_allocator) {
        case "gci", "ls", "dir":
            name = "Get-ChildItem"
        case "cat", "gc", "type":
            name = "Get-Content"
        case "rm", "del", "ri", "erase", "rd", "rmdir":
            name = "Remove-Item"
        case:
            return command
        }
        return name if rest == "" else fmt.tprintf("%s %s", name, rest)
    } else {
        return command
    }
}

// Deny and ask look at everything that can start a command, nested ones too: too many parts is better than one that hides.
@(private = "file")
LoosePartsHit :: proc(rules: ^AllowRules, verb: RuleVerb, command: string) -> bool {
    rest: string = command
    for rest != "" {
        cut: int = strings.index_any(rest, "&|;\r\n()`{}")
        part: string = strings.trim_space(rest if cut < 0 else rest[:cut])
        rest = "" if cut < 0 else rest[cut + 1:]
        part = strings.trim_suffix(part, "$")
        if part == "" {
            continue
        }
        bare: string = Unwrapped(part, true)
        for i in 0 ..< rules.count {
            rule: ^Rule = &rules.list[i]
            if kind, _ := PathRuleParse(RuleText(rule)); kind != .NONE {
                continue
            }
            if rule.verb == verb && (RuleMatches(RuleText(rule), bare) || RuleMatches(RuleText(rule), part) || RuleMatches(Canonical(RuleText(rule)), Canonical(bare))) {
                return true
            }
        }
    }
    return false
}

// The joined commands of `command` for allowing, and what its output is redirected to. False: it holds something that can run more than its
// words say (substitution, variables, escapes, blocks, input from a file), so no rule covers it.
CommandParts :: proc(command: string) -> (parts: []string, targets: []string, plain: bool) {
    odd: string = "`$(){}^%!@<\x00" if ODIN_OS == .Windows else "`$(){}^%!@<\x00\\"
    // what only moves one stream into another, or throws it away, is not a file
    text: string = command
    for harmless in ([]string{"2>&1", "1>&2", "2>/dev/null", ">/dev/null", "2>nul", ">nul", "2>$null"}) {
        text, _ = strings.replace_all(text, harmless, " ", context.temp_allocator)
    }
    if text == "" || strings.contains_any(text, odd) {
        return
    }
    list, files: [dynamic]string
    list.allocator, files.allocator = context.temp_allocator, context.temp_allocator
    rest: string = text
    for rest != "" {
        cut: int = strings.index_any(rest, "&|;\r\n")
        part: string = strings.trim_space(rest if cut < 0 else rest[:cut])
        rest = "" if cut < 0 else rest[cut + 1:]
        if arrow := strings.index_byte(part, '>'); arrow >= 0 {
            target: string = strings.trim_space(strings.trim_left(part[arrow:], ">"))
            if target == "" || strings.contains_any(target, "> *?\"'") {
                return
            }
            append(&files, target)
            part = strings.trim_space(strings.trim_right(part[:arrow], "12"))
        }
        if part != "" {
            append(&list, part)
        }
    }
    return list[:], files[:], len(list) > 0
}

// A word of a command that names something inside the folder: relative, no way up, no link out of it.
@(private = "file")
InsideArgument :: proc(folder: string, word: string) -> bool {
    name: string = strings.trim(word, "\"'")
    if name == "" {
        return true
    }
    if name[0] == '/' || name[0] == '\\' || name[0] == '~' || strings.contains(name, "..") || strings.contains_rune(name, ':') {
        return false
    }
    return strings.contains_any(name, "*?") || !PathThroughLink(folder, name)
}

// Commands that only look (Claude Code runs them unasked), here only on what is in the folder.
ReadOnlyCommand :: proc(folder: string, command: string) -> bool {
    word, rest := FirstWord(command)
    name: string = strings.to_lower(word, context.temp_allocator) if ODIN_OS == .Windows else word
    switch name {
    case "echo", "pwd", "cd", "which", "where", "ls", "cat", "head", "tail", "grep", "wc", "diff", "stat", "du", "find", "git":
    case "dir", "type", "findstr", "get-content", "get-childitem", "get-location":
        if ODIN_OS != .Windows {
            return false
        }
    case:
        return false
    }
    if name == "echo" {
        return true
    }
    if name == "git" {
        sub, _ := FirstWord(rest)
        if sub != "status" && sub != "log" && sub != "diff" && sub != "show" {
            return false
        }
    }
    if (name == "which" || name == "where") && strings.contains(rest, "-") {
        return false
    }
    arguments: string = rest
    for argument in strings.fields_iterator(&arguments) {
        if strings.has_prefix(argument, "--output") || strings.has_prefix(argument, "--ext-diff") || strings.has_prefix(argument, "--no-index") {
            return false
        }
        if name == "find" && (strings.has_prefix(argument, "-exec") || strings.has_prefix(argument, "-ok") || argument == "-delete" || strings.has_prefix(argument, "-fprint") || strings.has_prefix(argument, "-files0") || argument == "-L") {
            return false
        }
        if (name == "find" || name == "git") && strings.contains_any(argument, "*?") && argument[0] != '"' && argument[0] != '\'' {
            return false
        }
        if ODIN_OS == .Windows && len(argument) <= 3 && argument[0] == '/' && (name == "dir" || name == "findstr" || name == "where") {
            continue                                            // the flags of Windows' own commands
        }
        // "--file=/etc/x" and "-f/etc/x" name a file too
        value: string = argument
        if argument[0] == '-' {
            equals: int = strings.index_byte(argument, '=')
            slash: int = strings.index_any(argument, "/\\~")
            value = argument[equals + 1:] if equals >= 0 else (argument[slash:] if slash >= 0 else "")
        }
        if !InsideArgument(folder, value) {
            return false
        }
    }
    return true
}

// These ask every time unless a rule names the exact command; removing the top of a disk or the home folder always asks.
@(private = "file")
AsksEveryTime :: proc(part: string) -> (always: bool, even_exact: bool) {
    word, rest := FirstWord(Unwrapped(part, true))
    switch word {
    case "watch", "setsid", "ionice", "flock":
        return true, false
    case "find":
        return strings.contains(rest, "-exec") || strings.contains(rest, "-delete") || strings.contains(rest, "-fprint"), false
    case "rm", "rmdir", "del", "rd", "Remove-Item":
        arguments: string = rest
        for argument in strings.fields_iterator(&arguments) {
            name: string = strings.trim_right(strings.trim(argument, "\"'"), "/\\*")
            if argument[0] != '-' && (name == "" || name == "~" || (len(name) == 2 && name[1] == ':')) {
                return true, true
            }
        }
    }
    return
}

@(private = "file")
PartAllowed :: proc(rules: ^AllowRules, folder: string, part: string) -> bool {
    always, even_exact := AsksEveryTime(part)
    if even_exact {
        return false
    }
    bare: string = Unwrapped(part, false)
    if !always && ReadOnlyCommand(folder, bare) {
        return true
    }
    for i in 0 ..< rules.count {
        rule: ^Rule = &rules.list[i]
        text: string = RuleText(rule)
        if kind, _ := PathRuleParse(text); rule.verb != .ALLOW || kind != .NONE || (always && strings.contains_rune(text, '*')) {
            continue
        }
        if RuleMatches(text, part) || RuleMatches(text, bare) {
            return true
        }
    }
    return false
}

// The parts of a command that nothing allows (temp allocator). `plain` false: no rule can allow it.
Uncovered :: proc(rules: ^AllowRules, folder: string, command: string) -> (left: []string, plain: bool) {
    parts, targets: []string
    parts, targets, plain = CommandParts(command)
    list: [dynamic]string
    list.allocator = context.temp_allocator
    for part in parts {
        if !PartAllowed(rules, folder, part) {
            append(&list, part)
        }
    }
    // writing into a file is a change: allowed where changes are
    for target in targets {
        if !rules.changes || !InsideArgument(folder, target) {
            append(&list, fmt.tprintf("> %s", target))
        }
    }
    return list[:], plain
}

// ============================================================ path rules: Read(...), Edit(...)
// As Claude Code's (permissions documentation, read 2026-12-09): `Read(pattern)` is for reading (read, list, search, and `cat` and the like in a
// command), `Edit(pattern)` for changing (`Write(...)` is the same; also what a command redirects into). A Read rule that denies also denies
// changing. A bare `Read` or `Edit` is every path. The pattern is gitignore style: `*` is within one name, `**` crosses folders, `?` is one
// character, a name that is a folder covers what is in it. Where it starts: `//path` from the root of the disk (`//c/Users/..` on Windows),
// `~/path` from the home folder, `/path` from the repository, `./path` from the working folder, `path` the same, but in a deny or ask rule
// (and for any name without a slash) at any depth. A link counts by where it points too: an allow rule needs both to match, deny and ask either.

PathRuleKind :: enum {
    NONE,                                // not a path rule: a command rule
    READ,
    EDIT,
}

// `Read(x)`, `Edit(x)`, `Write(x)`, or a bare name.
PathRuleParse :: proc(text: string) -> (kind: PathRuleKind, pattern: string) {
    name: string = text
    if open := strings.index_byte(text, '('); open > 0 {
        if !strings.has_suffix(text, ")") {
            return .NONE, ""
        }
        name, pattern = text[:open], text[open + 1:len(text) - 1]
    }
    switch name {
    case "Read":
        return .READ, pattern
    case "Edit", "Write":
        return .EDIT, pattern
    }
    return .NONE, ""
}

// A path as the names between its separators; a drive letter is the first name, in lower case (`C:\Users` is c, Users), as Claude Code writes it.
@(private = "file")
PathSegments :: proc(path: string) -> []string {
    text: string = path
    list: [dynamic]string
    list.allocator = context.temp_allocator
    if len(text) >= 2 && text[1] == ':' {
        append(&list, strings.to_lower(text[:1], context.temp_allocator))
        text = text[2:]
    }
    rest, _ := strings.replace_all(text, "\\", "/", context.temp_allocator)
    for name in strings.split_iterator(&rest, "/") {
        if name == ".." && len(list) > 0 {
            pop(&list)
        } else if name != "" && name != "." && name != ".." {
            append(&list, name)
        }
    }
    return list[:]
}

@(private = "file")
PathJoin :: proc(first: []string, second: []string) -> []string {
    list: [dynamic]string
    list.allocator = context.temp_allocator
    append(&list, ..first)
    append(&list, ..second)
    return list[:]
}

// One name against a pattern with `*` and `?`.
@(private = "file")
NameMatches :: proc(pattern: string, name: string, fold: bool) -> bool {
    lower :: proc(c: u8, fold: bool) -> u8 {
        return c + 32 if fold && c >= 'A' && c <= 'Z' else c
    }
    p, n: int
    star: int = -1
    mark: int
    for n < len(name) {
        if p < len(pattern) && pattern[p] == '*' {
            star, mark = p, n
            p += 1
        } else if p < len(pattern) && (pattern[p] == '?' || lower(pattern[p], fold) == lower(name[n], fold)) {
            p += 1
            n += 1
        } else if star >= 0 {
            mark += 1
            p, n = star + 1, mark
        } else {
            return false
        }
    }
    for p < len(pattern) && pattern[p] == '*' {
        p += 1
    }
    return p == len(pattern)
}

// The names of a path against the names of a pattern; what the pattern has used up before the path ends is a folder that holds the rest.
@(private = "file")
PathMatches :: proc(pattern: []string, path: []string, fold: bool) -> bool {
    if len(pattern) == 0 {
        return true
    }
    if pattern[0] == "**" {
        for skip in 0 ..= len(path) {
            if PathMatches(pattern[1:], path[skip:], fold) {
                return true
            }
        }
        return false
    }
    return len(path) > 0 && NameMatches(pattern[0], path[0], fold) && PathMatches(pattern[1:], path[1:], fold)
}

// The pattern of a rule as names from the root of the disk (or from anywhere, with a leading `**`).
@(private = "file")
PathPattern :: proc(rules: ^AllowRules, folder: string, pattern: string, verb: RuleVerb) -> []string {
    text, _ := strings.replace_all(pattern, "\\", "/", context.temp_allocator)
    home: string = os.get_env("USERPROFILE" if ODIN_OS == .Windows else "HOME", context.temp_allocator)
    switch {
    case strings.has_prefix(text, "//"):
        return PathSegments(text[2:])
    case text == "~" || strings.has_prefix(text, "~/"):
        return PathJoin(PathSegments(home), PathSegments(text[1:]))
    case strings.has_prefix(text, "/"):
        root: string = string(rules.root_data[:rules.root_length]) if rules.root_length > 0 else folder
        return PathJoin(PathSegments(root), PathSegments(text))
    case strings.has_prefix(text, "./"):
        return PathJoin(PathSegments(folder), PathSegments(text))
    }
    if verb != .ALLOW || !strings.contains(strings.trim_right(text, "/"), "/") {
        return PathJoin({"**"}, PathSegments(text))
    }
    return PathJoin(PathSegments(folder), PathSegments(text))
}

// What the path rules say about one path (relative to `folder`, or absolute): deny first, then ask, then allow.
RulesJudgePath :: proc(rules: ^AllowRules, folder: string, edit: bool, path: string) -> RuleVerdict {
    if rules.count == 0 || path == "" {
        return .NONE
    }
    here, _ := os.get_absolute_path(folder, context.temp_allocator)
    full, _ := PathInside(here, path)
    if full == "" {
        full = path
    }
    // where it is, and where a link leads to
    seen: [2][]string
    count: int = 1
    seen[0] = PathSegments(full)
    if real, error := os.get_absolute_path(full, context.temp_allocator); error == nil && real != full {
        seen[1] = PathSegments(real)
        count = 2
    }
    fold: bool = ODIN_OS == .Windows
    for verb in ([]RuleVerb{.DENY, .ASK, .ALLOW}) {
        for i in 0 ..< rules.count {
            kind, pattern := PathRuleParse(RuleText(&rules.list[i]))
            if rules.list[i].verb != verb || kind == .NONE || (kind == .EDIT && !edit) || (kind == .READ && edit && verb != .DENY) {
                continue
            }
            // `!pattern` is every path except those: `Read(!src/**)` denies reading anywhere outside src
            negated: bool = strings.has_prefix(pattern, "!")
            names: []string = PathPattern(rules, here, pattern[1:] if negated else pattern, verb) if pattern != "" else nil
            hits: int
            for k in 0 ..< count {
                if PathMatches(names, seen[k], fold) != negated {
                    hits += 1
                }
            }
            if hits == count || (hits > 0 && verb != .ALLOW) {
                return RuleVerdict(int(verb) + 1)
            }
        }
    }
    return .NONE
}

// Do any path rules exist?
@(private = "file")
HasPathRules :: proc(rules: ^AllowRules) -> bool {
    for i in 0 ..< rules.count {
        if kind, _ := PathRuleParse(RuleText(&rules.list[i])); kind != .NONE {
            return true
        }
    }
    return false
}

// What a command is reading or changing, as far as its words say (a deny or an ask for a path counts wherever it hides, so the command is
// split loosely): `cat file`, the files of a reader, `tee file`, and what is redirected with `>`. DENY or ASK; the rules never allow a command.
@(private = "file")
PathRulesOfCommand :: proc(rules: ^AllowRules, folder: string, command: string) -> RuleVerdict {
    if !HasPathRules(rules) {
        return .NONE
    }
    worst: RuleVerdict
    check :: proc(rules: ^AllowRules, folder: string, edit: bool, word: string, worst: ^RuleVerdict) {
        name: string = strings.trim(word, "\"'")
        if name == "" || name[0] == '-' {
            return
        }
        #partial switch RulesJudgePath(rules, folder, edit, name) {
        case .DENY:
            worst^ = .DENY
        case .ASK:
            if worst^ != .DENY {
                worst^ = .ASK
            }
        }
    }
    rest: string = command
    for rest != "" {
        cut: int = strings.index_any(rest, "&|;\r\n()`{}")
        part: string = strings.trim_space(rest if cut < 0 else rest[:cut])
        rest = "" if cut < 0 else rest[cut + 1:]
        if part == "" {
            continue
        }
        words: []string = strings.fields(Unwrapped(part, true), context.temp_allocator)
        reader: bool
        writer: bool
        if len(words) > 0 {
            switch words[0] {
            case "cat", "head", "tail", "less", "more", "type", "bat", "nl", "tac", "xxd", "od", "hexdump", "strings", "Get-Content", "gc", "sed", "awk", "grep", "rg", "wc", "sort":
                reader = true
            case "tee", "Out-File", "Set-Content", "Add-Content":
                writer = true
            }
        }
        redirect: bool
        for word, index in words {
            if word == ">" || word == ">>" || word == "1>" || word == "2>" || word == "&>" {
                redirect = true
            } else if redirect {
                check(rules, folder, true, word, &worst)
                redirect = false
            } else if strings.has_prefix(word, ">") && len(strings.trim_left(word, ">")) > 0 {
                check(rules, folder, true, strings.trim_left(word, ">"), &worst)
            } else if index > 0 && (reader || writer) {
                check(rules, folder, writer, word, &worst)
            }
        }
    }
    return worst
}

// What the rules say. `subject` is the whole command, or the path of a changed or read file.
RulesJudge :: proc(rules: ^AllowRules, folder: string, kind: QuestionKind, subject: string) -> RuleVerdict {
    switch kind {
    case .OTHER:
    case .READ:
        return RulesJudgePath(rules, folder, false, subject)
    case .CHANGE:
        #partial switch verdict: RuleVerdict = RulesJudgePath(rules, folder, true, subject); verdict {
        case .DENY, .ASK, .ALLOW:
            return verdict
        }
        return .ALLOW if rules.changes else .NONE
    case .RUN:
        paths: RuleVerdict = PathRulesOfCommand(rules, folder, subject)
        if paths == .DENY || LoosePartsHit(rules, .DENY, subject) {
            return .DENY
        }
        if paths == .ASK || LoosePartsHit(rules, .ASK, subject) {
            return .ASK
        }
        if subject == "" || len(subject) > PERMISSION_TEXT_MAX - 100 {      // what cannot be shown whole is not allowed by a rule
            return .NONE
        }
        left, plain := Uncovered(rules, folder, subject)
        if plain && len(left) == 0 {
            return .ALLOW
        }
    }
    return .NONE
}

// What option 2 adds when nothing is typed after it, one rule per part, separated by ", ". "" = no option 2.
RuleSuggestion :: proc(rules: ^AllowRules, folder: string, kind: QuestionKind, subject: string) -> string {
    if kind == .READ {
        // a read outside the working folder: the folder of that file, not more (never a whole drive or the root)
        full, within := PathWithin(folder, subject)
        names: []string = PathSegments(full)
        if subject == "" || within || len(names) < 3 {
            return ""
        }
        folder_rule: string = strings.join(names[:len(names) - 1], "/", context.temp_allocator)
        if strings.contains_any(folder_rule, "*?[]!(),") {      // it would be a pattern, or two rules, or none: type that one yourself
            return ""
        }
        return fmt.tprintf("Read(//%s/**)", folder_rule)
    }
    if kind != .RUN {
        return "changes in this folder (until you quit)" if kind == .CHANGE else ""
    }
    left, plain := Uncovered(rules, folder, subject)
    if !plain || len(subject) > PERMISSION_TEXT_MAX - 100 || LoosePartsHit(rules, .ASK, subject) {
        return ""
    }
    words: [dynamic]string
    words.allocator = context.temp_allocator
    next: for part in left {
        always, _ := AsksEveryTime(part)
        if always || part[0] == '>' {
            return ""
        }
        word, rest := FirstWord(Unwrapped(part, false))
        second, _ := FirstWord(rest)
        plain_word: bool = second != "" && second[0] != '-'
        for c in second {
            plain_word = plain_word && ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '-' || c == '_')
        }
        rule: string = fmt.tprintf("%s %s *", word, second) if plain_word else fmt.tprintf("%s *", word)
        for have in words {
            if have == rule {
                continue next
            }
        }
        if len(words) == RULE_SAVE_MOST {
            break
        }
        append(&words, rule)
    }
    return strings.join(words[:], ", ", context.temp_allocator)
}

// Rules separated by commas. False: one is too long or there is no room.
RulesAdd :: proc(rules: ^AllowRules, list: string, verb: RuleVerb = .ALLOW) -> bool {
    rest: string = list
    next: for word in strings.split_iterator(&rest, ",") {
        text: string = strings.trim_space(word)
        if text == "" {
            continue
        }
        for i in 0 ..< rules.count {
            if rules.list[i].verb == verb && RuleText(&rules.list[i]) == text {
                continue next
            }
        }
        if rules.count == RULES_MAX || len(text) > RULE_TEXT_MAX || strings.contains_any(text, "\t\r\n") {
            return false
        }
        rules.list[rules.count] = {verb = verb, length = len(text)}
        copy(rules.list[rules.count].text[:], text)
        rules.count += 1
    }
    RulesSave(rules)
    return true
}

// `--forget <rule|changes|all>`. False: there is no such rule.
RulesForget :: proc(rules: ^AllowRules, what: string) -> bool {
    found: bool
    if what == "changes" || what == "all" {
        found = rules.changes
        rules.changes = false
    }
    for i: int = rules.count - 1; i >= 0; i -= 1 {
        if what == "all" || RuleText(&rules.list[i]) == what {
            rules.count -= 1
            rules.list[i] = rules.list[rules.count]
            found = true
        }
    }
    if found {
        RulesSave(rules)
    }
    return found || what == "all"
}

// `--allowed` (temp allocator).
RulesText :: proc(rules: ^AllowRules) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    strings.write_string(&out, "rules:")
    names: [RuleVerb]string = {.DENY = "never", .ASK = "always ask", .ALLOW = "allowed"}
    for verb in RuleVerb {
        for i in 0 ..< rules.count {
            if rules.list[i].verb == verb {
                fmt.sbprintf(&out, "\n  %s: %s", names[verb], RuleText(&rules.list[i]))
            }
        }
    }
    if rules.changes {
        strings.write_string(&out, "\n  allowed until you quit: changes in the working folder")
    }
    if rules.count == 0 && !rules.changes {
        strings.write_string(&out, " none")
    } else if rules.file_length > 0 && rules.root_length > 0 {
        fmt.sbprintf(&out, "\n  command rules are kept for %s in %s (--forget <rule>, changes or all)", string(rules.root_data[:rules.root_length]), string(rules.file_data[:rules.file_length]))
    }
    return strings.to_string(out)
}

// Where the rules are kept ("" = nowhere).
RulesKeepIn :: proc(rules: ^AllowRules, file: string) {
    rules.file_length = copy(rules.file_data[:], file) if len(file) <= len(rules.file_data) else 0
}

// The rules of the repository `folder` is in (else of the folder itself) become the current ones.
RulesUse :: proc(rules: ^AllowRules, folder: string) {
    root: string = folder
    at: string = folder
    for at != "" {
        if os.exists(fmt.tprintf("%s/.git", at)) {
            root = at
            break
        }
        slash: int = max(strings.last_index_byte(at, '/'), strings.last_index_byte(at, '\\'))
        at = at[:slash] if slash > 0 else ""
    }
    if len(root) > len(rules.root_data) || root == string(rules.root_data[:rules.root_length]) {
        return
    }
    if rules.root_length > 0 {
        rules.count, rules.changes = 0, false
    }
    rules.root_length = copy(rules.root_data[:], root)
    if rules.file_length == 0 {
        return
    }
    data, error := os.read_entire_file(string(rules.file_data[:rules.file_length]), context.temp_allocator)
    if error != nil || len(data) > RULES_FILE_MAX {
        return
    }
    rest: string = string(data)
    for line in strings.split_lines_iterator(&rest) {
        fields: []string = strings.split_n(line, "\t", 3, context.temp_allocator)
        if len(fields) != 3 || fields[1] != root || fields[2] == "" || len(fields[2]) > RULE_TEXT_MAX || rules.count == RULES_MAX {
            continue
        }
        verb: RuleVerb = .DENY if fields[0] == "deny" else (.ASK if fields[0] == "ask" else .ALLOW)
        if fields[0] == "deny" || fields[0] == "ask" || fields[0] == "allow" {
            rules.list[rules.count] = {verb = verb, length = len(fields[2])}
            copy(rules.list[rules.count].text[:], fields[2])
            rules.count += 1
        }
    }
}

// Writes this repository's rules again and leaves the other repositories' lines.
RulesSave :: proc(rules: ^AllowRules) {
    if rules.file_length == 0 || rules.root_length == 0 {
        return
    }
    file: string = string(rules.file_data[:rules.file_length])
    root: string = string(rules.root_data[:rules.root_length])
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    if data, error := os.read_entire_file(file, context.temp_allocator); error == nil {
        rest: string = string(data)
        for line in strings.split_lines_iterator(&rest) {
            fields: []string = strings.split_n(line, "\t", 3, context.temp_allocator)
            if len(fields) == 3 && fields[1] != root {
                fmt.sbprintf(&out, "%s\n", line)
            }
        }
    }
    names: [RuleVerb]string = {.DENY = "deny", .ASK = "ask", .ALLOW = "allow"}
    for i in 0 ..< rules.count {
        fmt.sbprintf(&out, "%s\t%s\t%s\n", names[rules.list[i].verb], root, RuleText(&rules.list[i]))
    }
    slash: int = max(strings.last_index_byte(file, '/'), strings.last_index_byte(file, '\\'))
    if slash > 0 && !os.exists(file[:slash]) {
        os.make_directory_all(file[:slash])
    }
    _ = os.write_entire_file(file, strings.to_string(out))
}

@(test)
RuleMatchTest :: proc(t: ^testing.T) {
    testing.expect(t, RuleMatches("npm run build", "npm run build") && !RuleMatches("npm run build", "npm run build --watch"))
    testing.expect(t, RuleMatches("npm run *", "npm run test --watch"))
    testing.expect(t, RuleMatches("ls *", "ls") && RuleMatches("ls:*", "ls -a") && !RuleMatches("ls *", "lsof") && RuleMatches("ls*", "lsof"))
    testing.expect(t, !RuleMatches("* --help *", "npm --help"))
    testing.expect(t, RuleMatches("git * main", "git push origin main"))
}

@(test)
RulesJudgeTest :: proc(t: ^testing.T) {
    rules: ^AllowRules = new(AllowRules, context.temp_allocator)
    judge :: proc(rules: ^AllowRules, command: string) -> RuleVerdict {
        return RulesJudge(rules, ".", .RUN, command)
    }
    command: string = "make build && odin version"
    testing.expect_value(t, RuleSuggestion(rules, ".", .RUN, command), "make build *, odin version *")
    testing.expect(t, RulesAdd(rules, "odin version"))
    testing.expect_value(t, judge(rules, command), RuleVerdict.NONE)
    testing.expect(t, RulesAdd(rules, "make *"))
    testing.expect_value(t, judge(rules, command), RuleVerdict.ALLOW)
    testing.expect_value(t, judge(rules, "timeout 5 make x 2>&1"), RuleVerdict.ALLOW)
    testing.expect_value(t, judge(rules, "A=1 make x"), RuleVerdict.NONE)
    // deny comes first, also nested and behind assignments; ask over allow
    testing.expect(t, RulesAdd(rules, "git push *", .DENY) && RulesAdd(rules, "make deploy", .ASK))
    for hidden in ([]string{"git push", "make x; git push -f", "FOO=1 git push", "echo $(git push)", "timeout 3 git push"}) {
        testing.expectf(t, judge(rules, hidden) == .DENY, "not denied: %s", hidden)
    }
    testing.expect_value(t, judge(rules, "make deploy"), RuleVerdict.ASK)
    // only looking, and only here
    for safe in ([]string{"git status", "git log --oneline | head -5", "ls src", "grep -n x a.txt", "echo hi"}) {
        testing.expectf(t, judge(rules, safe) == .ALLOW, "asks: %s", safe)
    }
    for unsafe in ([]string{"cat /etc/passwd", "cat ../x", "cat ~/x", "grep --file=/etc/x a", "find . -delete", "git diff --output=x", "git commit", "ls $(x)", "echo a > f", "make x > ../f", "rm -rf /"}) {
        testing.expectf(t, judge(rules, unsafe) != .ALLOW, "allowed: %s", unsafe)
    }
    testing.expect(t, RulesAdd(rules, "rm *"))
    testing.expect_value(t, judge(rules, "rm -rf /"), RuleVerdict.NONE)
    testing.expect_value(t, RuleSuggestion(rules, ".", .RUN, "watch make"), "")
    rules.changes = true
    testing.expect_value(t, judge(rules, "echo a > f"), RuleVerdict.ALLOW)
}

@(test)
RulesKeptTest :: proc(t: ^testing.T) {
    folder: string = TempFolder("rules")
    defer os.remove_all(folder)
    defer delete(folder)
    file: string = fmt.tprintf("%s/settings/permissions.txt", folder)
    for name in ([]string{"one/.git", "one/deep", "two/.git"}) {
        testing.expect(t, os.make_directory_all(fmt.tprintf("%s/%s", folder, name)) == nil)
    }
    rules: ^AllowRules = new(AllowRules, context.temp_allocator)
    RulesKeepIn(rules, file)
    RulesUse(rules, fmt.tprintf("%s/one/deep", folder))
    testing.expect(t, RulesAdd(rules, "make *") && RulesAdd(rules, "git push *", .DENY))
    rules.changes = true
    RulesUse(rules, fmt.tprintf("%s/two", folder))
    testing.expect(t, rules.count == 0 && !rules.changes)
    testing.expect(t, RulesAdd(rules, "odin *"))
    again: ^AllowRules = new(AllowRules, context.temp_allocator)
    RulesKeepIn(again, file)
    RulesUse(again, fmt.tprintf("%s/one", folder))
    testing.expect(t, again.count == 2 && !again.changes)        // edits are not kept
    testing.expect(t, RulesForget(again, "all") && !RulesForget(again, "make *"))
    left, _ := os.read_entire_file(file, context.temp_allocator)
    testing.expect(t, strings.contains(string(left), "odin *") && !strings.contains(string(left), "make *"), string(left))
}

@(test)
RulePathTest :: proc(t: ^testing.T) {
    folder: string = TempFolder("pathrules")
    defer os.remove_all(folder)
    defer delete(folder)
    rules: ^AllowRules = new(AllowRules, context.temp_allocator)
    for text, name in ([]string{"Read", "Edit(a)", "Write(a b)", "Readme", "Read(a", "git push", "Edit()"}) {
        kind, _ := PathRuleParse(text)
        expected: [7]PathRuleKind = {.READ, .EDIT, .EDIT, .NONE, .NONE, .NONE, .EDIT}
        testing.expect_value(t, kind, expected[name])
    }
    look :: proc(rules: ^AllowRules, folder: string, edit: bool, path: string) -> RuleVerdict {
        return RulesJudgePath(rules, folder, edit, path)
    }
    testing.expect(t, RulesAdd(rules, "Read(.env), Read(./secrets/**), Read(//**/id_rsa)", .DENY))
    // a bare name is at any depth; ./ is this folder only; a read that is denied is no change either
    for hidden in ([]string{".env", "sub/dir/.env", "secrets/a/b.txt", "secrets", "keys/id_rsa"}) {
        testing.expectf(t, look(rules, folder, false, hidden) == .DENY && look(rules, folder, true, hidden) == .DENY, "not denied: %s", hidden)
    }
    for free in ([]string{"notes.txt", "other/secrets/x", "env", "dir/.envrc"}) {
        testing.expectf(t, look(rules, folder, false, free) == .NONE, "denied: %s", free)
    }
    // allow is anchored at the folder and says nothing about the other kind; ask beats allow; a rule with `*` stays in one name
    testing.expect(t, RulesAdd(rules, "Edit(docs/**), Read(src), Edit(*.lock)"))
    testing.expect(t, RulesAdd(rules, "Edit(*.lock)", .ASK))
    testing.expect_value(t, look(rules, folder, true, "docs/a.md"), RuleVerdict.ALLOW)
    testing.expect_value(t, look(rules, folder, true, "x/docs/a.md"), RuleVerdict.NONE)
    testing.expect_value(t, look(rules, folder, false, "src/deep/a.odin"), RuleVerdict.ALLOW)
    testing.expect_value(t, look(rules, folder, true, "src/a.odin"), RuleVerdict.NONE)
    testing.expect_value(t, look(rules, folder, true, "a/b/Cargo.lock"), RuleVerdict.ASK)
    testing.expect_value(t, look(rules, folder, false, "Cargo.lock"), RuleVerdict.NONE)
    // a file of the folder: the path rules come before the "changes are free" switch
    rules.changes = true
    testing.expect_value(t, RulesJudge(rules, folder, .CHANGE, "Cargo.lock"), RuleVerdict.ASK)
    testing.expect_value(t, RulesJudge(rules, folder, .CHANGE, ".env"), RuleVerdict.DENY)
    testing.expect_value(t, RulesJudge(rules, folder, .CHANGE, "a.txt"), RuleVerdict.ALLOW)
    testing.expect_value(t, RulesJudge(rules, folder, .READ, "secrets/x"), RuleVerdict.DENY)
    testing.expect_value(t, RulesJudge(rules, folder, .READ, "a.txt"), RuleVerdict.NONE)
    // a command that reads or writes such a path; the rest of the commands is judged as before
    for hidden in ([]string{"cat .env", "head -5 ./sub/.env", "echo x > secrets/a", "echo x >secrets/a", "ls | tee secrets/log", "echo $(cat .env)", "grep key keys/id_rsa"}) {
        testing.expectf(t, RulesJudge(rules, folder, .RUN, hidden) == .DENY, "not denied: %s", hidden)
    }
    testing.expect_value(t, RulesJudge(rules, folder, .RUN, "echo x > Cargo.lock"), RuleVerdict.ASK)
    testing.expect_value(t, RulesJudge(rules, folder, .RUN, "git status"), RuleVerdict.ALLOW)
    testing.expect_value(t, RulesJudge(rules, folder, .RUN, "cat notes.txt"), RuleVerdict.ALLOW)

    // `!` turns a rule round: everything except the pattern. A deny for all but src, an allow for all but the vendor folder
    only: ^AllowRules = new(AllowRules, context.temp_allocator)
    testing.expect(t, RulesAdd(only, "Read(!src/**)", .DENY))
    testing.expect(t, RulesAdd(only, "Edit(!vendor/**)"))
    testing.expect_value(t, look(only, folder, false, "src/a/b.odin"), RuleVerdict.NONE)
    testing.expect_value(t, look(only, folder, false, "docs/a.md"), RuleVerdict.DENY)
    testing.expect_value(t, look(only, folder, false, ".env"), RuleVerdict.DENY)
    testing.expect_value(t, look(only, folder, true, "docs/a.md"), RuleVerdict.DENY)      // a denied read is no change either
    testing.expect_value(t, look(only, folder, true, "src/a.odin"), RuleVerdict.ALLOW)
    allow_only: ^AllowRules = new(AllowRules, context.temp_allocator)
    testing.expect(t, RulesAdd(allow_only, "Edit(!vendor/**)"))
    testing.expect_value(t, look(allow_only, folder, true, "src/a.odin"), RuleVerdict.ALLOW)
    testing.expect_value(t, look(allow_only, folder, true, "vendor/x.c"), RuleVerdict.NONE)

    // option 2 of a read outside the folder: its own folder, as a rule that then allows it (and the file next to it), not the folder above
    outside: string = fmt.aprintf("%s/pathrules_outside_plain", os.temp_dir(context.temp_allocator) or_else ".")
    defer delete(outside)
    target: string = fmt.tprintf("%s/notes.txt", outside)
    testing.expect_value(t, RuleSuggestion(only, folder, .READ, "/tmp/a[1]/notes.txt"), "")
    suggestion: string = RuleSuggestion(only, folder, .READ, target)
    testing.expect(t, strings.has_prefix(suggestion, "Read(//") && strings.has_suffix(suggestion, "/**)"), suggestion)
    testing.expect_value(t, RuleSuggestion(only, folder, .READ, "inside.txt"), "")
    testing.expect_value(t, RuleSuggestion(only, folder, .READ, ""), "")
    free: ^AllowRules = new(AllowRules, context.temp_allocator)
    testing.expect(t, RulesAdd(free, suggestion), suggestion)
    testing.expect_value(t, RulesJudge(free, folder, .READ, target), RuleVerdict.ALLOW)
    testing.expect_value(t, RulesJudge(free, folder, .READ, fmt.tprintf("%s/sub/more.txt", outside)), RuleVerdict.ALLOW)
    testing.expect_value(t, RulesJudge(free, folder, .READ, fmt.tprintf("%s/../other.txt", outside)), RuleVerdict.NONE)
}

@(test)
RulesAskedTest :: proc(t: ^testing.T) {
    rules: ^AllowRules = new(AllowRules, context.temp_allocator)
    RulesAsked(rules, ".", .READ, "/etc/passwd")                         // only commands are kept
    testing.expect_value(t, len(RulesAskedList(rules)), 0)
    RulesAsked(rules, ".", .RUN, "make build")
    RulesAsked(rules, ".", .RUN, "odin version")
    asked: []string = RulesAskedList(rules)
    testing.expect_value(t, asked[0], "odin version")                    // the newest first, the command itself in front of its wildcard rule
    testing.expect_value(t, asked[len(asked) - 1], "make build *")
    RulesAsked(rules, ".", .RUN, "make build")                          // asked again: moves to the front, kept once
    again: []string = RulesAskedList(rules)
    testing.expect_value(t, again[0], "make build")
    testing.expect_value(t, len(again), len(asked))
    for i in 0 ..< 30 {
        RulesAsked(rules, ".", .RUN, fmt.tprintf("tool%d", i))
    }
    testing.expect_value(t, len(RulesAskedList(rules)), ASKED_MAX)       // the oldest go
}
