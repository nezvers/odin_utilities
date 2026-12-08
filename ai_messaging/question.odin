#+build !js
// The question before an agent runs or changes something, and its answers, for your own agent (permission.odin) and a borrowed one
// (embed.odin): 1 yes, 2 yes and do not ask again (for what amsg suggests, or what the person types after the 2), 3 no, any other line is
// no with that as the reason. The rules live until the program ends.
package ai_messaging

import "core:fmt"
import "core:strings"
import "core:testing"

ALLOW_RULES :: 32
ALLOW_RULE_MAX :: 120

QuestionKind :: enum {
    OTHER,                               // no rule can cover it: reading elsewhere, an unknown tool, something too long to show whole
    RUN,                                 // a command: rules are the words it starts with
    CHANGE,                              // a file of the working folder
}

AllowRules :: struct {
    commands: [ALLOW_RULES][ALLOW_RULE_MAX]byte,
    lengths: [ALLOW_RULES]int,
    count: int,
    changes: bool,                       // files of the working folder change without a question
}

AllowRule :: proc(rules: ^AllowRules, i: int) -> string {
    return string(rules.commands[i][:rules.lengths[i]])
}

// The commands that are joined in `command`. False: it holds something that can run or write more than its words say (redirection,
// substitution, variables, escapes, blocks), so no rule covers it. A separator inside quotes only makes more parts, which asks more.
CommandParts :: proc(command: string) -> (parts: []string, plain: bool) {
    if command == "" || strings.contains_any(command, "<>`$(){}^%!@\\\x00") && !PlainBackslashes(command) {
        return nil, false
    }
    list: [dynamic]string
    list.allocator = context.temp_allocator
    rest: string = command
    for rest != "" {
        cut: int = strings.index_any(rest, "&|;\r\n")
        part: string = strings.trim_space(rest if cut < 0 else rest[:cut])
        if part != "" {
            append(&list, part)
        }
        rest = "" if cut < 0 else rest[cut + 1:]
    }
    return list[:], len(list) > 0
}

// A backslash is a path on Windows and an escape in sh.
@(private = "file")
PlainBackslashes :: proc(command: string) -> bool {
    return ODIN_OS == .Windows && !strings.contains_any(command, "<>`$(){}^%!@\x00")
}

// "odin version" covers itself and what follows it, not "odin versions".
@(private = "file")
RuleCovers :: proc(rules: ^AllowRules, part: string) -> bool {
    for i in 0 ..< rules.count {
        rule: string = AllowRule(rules, i)
        if strings.has_prefix(part, rule) && (len(part) == len(rule) || part[len(rule)] == ' ') {
            return true
        }
    }
    return false
}

// The parts no rule covers (temp allocator); `plain` false: no rule can.
Uncovered :: proc(rules: ^AllowRules, command: string) -> (left: []string, plain: bool) {
    parts: []string
    parts, plain = CommandParts(command)
    list: [dynamic]string
    list.allocator = context.temp_allocator
    for part in parts {
        if !RuleCovers(rules, part) {
            append(&list, part)
        }
    }
    return list[:], plain
}

// May this go ahead without a question?
RulesAllow :: proc(rules: ^AllowRules, kind: QuestionKind, subject: string) -> bool {
    switch kind {
    case .OTHER:
    case .CHANGE:
        return rules.changes
    case .RUN:
        left, plain := Uncovered(rules, subject)
        return plain && len(left) == 0
    }
    return false
}

// What option 2 offers when nothing is typed after it: the program of each part not yet covered (temp allocator). "" = no option 2.
RuleSuggestion :: proc(rules: ^AllowRules, kind: QuestionKind, subject: string) -> string {
    if kind != .RUN {
        return "changes in this folder" if kind == .CHANGE else ""
    }
    left, plain := Uncovered(rules, subject)
    if !plain {
        return ""
    }
    words: [dynamic]string
    words.allocator = context.temp_allocator
    next: for part in left {
        space: int = strings.index_byte(part, ' ')
        word: string = part if space < 0 else part[:space]
        for have in words {
            if have == word {
                continue next
            }
        }
        append(&words, word)
    }
    return strings.join(words[:], ", ", context.temp_allocator)
}

// Rules separated by commas. False: one is too long or there is no room.
RulesAdd :: proc(rules: ^AllowRules, list: string) -> bool {
    rest: string = list
    for word in strings.split_iterator(&rest, ",") {
        rule: string = strings.trim_space(word)
        if rule == "" || RuleCovers(rules, rule) {
            continue
        }
        if rules.count == ALLOW_RULES || len(rule) > ALLOW_RULE_MAX {
            return false
        }
        rules.lengths[rules.count] = copy(rules.commands[rules.count][:], rule)
        rules.count += 1
    }
    return true
}

// `--forget <rule|changes|all>`. False: there is no such rule.
RulesForget :: proc(rules: ^AllowRules, what: string) -> bool {
    if what == "all" {
        rules^ = {}
        return true
    }
    if what == "changes" {
        had: bool = rules.changes
        rules.changes = false
        return had
    }
    for i in 0 ..< rules.count {
        if AllowRule(rules, i) == what {
            rules.count -= 1
            rules.commands[i], rules.lengths[i] = rules.commands[rules.count], rules.lengths[rules.count]
            return true
        }
    }
    return false
}

// `--allowed` (temp allocator).
RulesText :: proc(rules: ^AllowRules) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    strings.write_string(&out, "allowed without a question:")
    for i in 0 ..< rules.count {
        fmt.sbprintf(&out, " \"%s\"", AllowRule(rules, i))
    }
    if rules.changes {
        strings.write_string(&out, " changes in the working folder")
    }
    if rules.count == 0 && !rules.changes {
        strings.write_string(&out, " nothing you added (--embed-allow and --agent-allow say what else)")
    } else {
        strings.write_string(&out, "   (--forget <one>, changes or all)")
    }
    return strings.to_string(out)
}

// The question as the person reads it (temp allocator). `what` is the whole of what would happen.
QuestionText :: proc(rules: ^AllowRules, who: string, kind: QuestionKind, subject: string, what: string) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    fmt.sbprintf(&out, "%s wants to:", who)
    rest: string = what
    for line in strings.split_lines_iterator(&rest) {
        fmt.sbprintf(&out, "\n  |  %s", line)
    }
    strings.write_string(&out, "\n  1) Yes")
    if suggestion := RuleSuggestion(rules, kind, subject); suggestion != "" {
        fmt.sbprintf(&out, "\n  2) Yes, and don't ask again for: %s%s", suggestion, "   (or: 2 your own, rules)" if kind == .RUN else "")
    }
    strings.write_string(&out, "\n  3) No   (or type why not)")
    return strings.to_string(out)
}

// A line typed while a question is open. True: it was an answer. Commands (--, /), messages (a leading space) and an empty line are not.
QuestionAnswer :: proc(s: ^Session, line: string, now_ms: i64) -> bool {
    kind: QuestionKind
    subject: string
    switch {
    case s.permission.active:
        kind, subject = s.permission.kind, string(s.permission.subject[:s.permission.subject_length])
    case s.embed.question.active:
        kind, subject = EmbedQuestion(s)
    case:
        return false
    }
    if line == "" || line[0] == ' ' || line[0] == '\t' {
        return false
    }
    word: string = strings.trim_space(line)
    switch word {
    case "1", "y", "yes", "--yes", "--yes tool":
        return SessionToolAnswer(s, true, now_ms)
    case "3", "n", "no", "--no", "--no tool":
        return SessionToolAnswer(s, false, now_ms)
    }
    if word == "2" || strings.has_prefix(word, "2 ") {
        typed: string = strings.trim_space(word[1:])
        if RuleSuggestion(&s.rules, kind, subject) == "" || (typed != "" && kind != .RUN) {
            SessionNote(s, .INFO, "there is no rule for this one: 1 yes, 3 no")
            return true
        }
        if kind == .CHANGE {
            s.rules.changes = true
        } else if !RulesAdd(&s.rules, typed if typed != "" else RuleSuggestion(&s.rules, kind, subject)) {
            SessionNote(s, .INFO, "that rule is too long, or there are too many (--forget)")
            return true
        }
        SessionNote(s, .INFO, RulesText(&s.rules))
        if RulesAllow(&s.rules, kind, subject) {
            return SessionToolAnswer(s, true, now_ms)
        }
        left, _ := Uncovered(&s.rules, subject)
        SessionNote(s, .INFO, fmt.tprintf("not covered: %s. Run all of it this once? 1 yes, 3 no", strings.join(left, ", ", context.temp_allocator)))
        return true
    }
    if strings.has_prefix(word, "--") || word[0] == '/' {
        return false
    }
    SessionNote(s, .INFO, fmt.tprintf("no. Told the agent: %s", word))
    return SessionToolAnswer(s, false, now_ms, word)
}

@(test)
AllowRulesTest :: proc(t: ^testing.T) {
    rules: AllowRules
    command: string = "where odin & odin version && odin root"
    testing.expect_value(t, RuleSuggestion(&rules, .RUN, command), "where, odin")
    testing.expect(t, RulesAdd(&rules, "odin version, odin root"))
    testing.expect(t, !RulesAllow(&rules, .RUN, command))
    left, _ := Uncovered(&rules, command)
    testing.expect_value(t, strings.join(left, ",", context.temp_allocator), "where odin")
    testing.expect(t, RulesAllow(&rules, .RUN, "odin version -x ; odin root"))
    testing.expect(t, !RulesAllow(&rules, .RUN, "odin versions"))
    // what could do more than it says is never covered
    for tricky in ([]string{"odin root > f", "odin root $(rm x)", "odin root `x`", "odin version %CMD%", "odin version\ndel x", "odin version | sh", ""}) {
        testing.expect(t, !RulesAllow(&rules, .RUN, tricky), tricky)
    }
    testing.expect_value(t, RuleSuggestion(&rules, .RUN, "echo a > b"), "")
    testing.expect_value(t, RuleSuggestion(&rules, .OTHER, ""), "")
    testing.expect(t, !RulesAllow(&rules, .CHANGE, "a"))
    rules.changes = true
    testing.expect(t, RulesAllow(&rules, .CHANGE, "a") && !RulesAllow(&rules, .OTHER, "a"))
    testing.expect(t, RulesForget(&rules, "odin root") && !RulesForget(&rules, "odin root"))
    testing.expect(t, !RulesAllow(&rules, .RUN, "odin root"))
    testing.expect(t, strings.contains(QuestionText(&rules, "the agent", .RUN, "make x", "run: make x"), "2) Yes, and don't ask again for: make"))
    testing.expect(t, RulesForget(&rules, "all") && rules.count == 0)
}
