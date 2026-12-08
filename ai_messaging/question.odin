#+build !js
// The question before an agent runs or changes something, and its answers, for your own agent (permission.odin) and a borrowed one
// (embed.odin): 1 yes, 2 yes and do not ask again (for what amsg suggests, or what the person types after the 2), 3 no, any other line is
// no with that as the reason. The rules are in rules.odin.
package ai_messaging

import "core:fmt"
import "core:strings"
import "core:testing"

QuestionKind :: enum {
    OTHER,                               // no rule can cover it: reading elsewhere, an unknown tool, something too long to show whole
    RUN,                                 // a command: rules are the words it starts with
    CHANGE,                              // a file of the working folder
}

// The question as the person reads it (temp allocator). `what` is the whole of what would happen.
QuestionText :: proc(rules: ^AllowRules, folder: string, who: string, kind: QuestionKind, subject: string, what: string) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    fmt.sbprintf(&out, "%s wants to:", who)
    rest: string = what
    for line in strings.split_lines_iterator(&rest) {
        fmt.sbprintf(&out, "\n  |  %s", line)
    }
    strings.write_string(&out, "\n  1) Yes")
    if suggestion := RuleSuggestion(rules, folder, kind, subject); suggestion != "" {
        fmt.sbprintf(&out, "\n  2) Yes, and don't ask again for: %s%s", suggestion, "   (or: 2 your own *, rules *)" if kind == .RUN else "")
    }
    strings.write_string(&out, "\n  3) No   (or type why not)")
    return strings.to_string(out)
}

// A line typed while a question is open. True: it was an answer. Commands (--, /), messages (a leading space) and an empty line are not.
QuestionAnswer :: proc(s: ^Session, line: string, now_ms: i64) -> bool {
    kind: QuestionKind
    subject: string
    folder: string
    switch {
    case s.permission.active:
        folder = string(s.permission.folder[:s.permission.folder_length])
        kind, subject = s.permission.kind, string(s.permission.subject[:s.permission.subject_length])
    case s.embed.question.active:
        kind, subject = EmbedQuestion(s)
        folder = s.embed.folder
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
        if RuleSuggestion(&s.rules, folder, kind, subject) == "" || (typed != "" && kind != .RUN) {
            SessionNote(s, .INFO, "there is no rule for this one: 1 yes, 3 no")
            return true
        }
        if kind == .CHANGE {
            s.rules.changes = true
        } else if !RulesAdd(&s.rules, typed if typed != "" else RuleSuggestion(&s.rules, folder, kind, subject)) {
            SessionNote(s, .INFO, "that rule is too long, or there are too many (--forget)")
            return true
        }
        SessionNote(s, .INFO, RulesText(&s.rules))
        if RulesJudge(&s.rules, folder, kind, subject) == .ALLOW {
            return SessionToolAnswer(s, true, now_ms)
        }
        left, _ := Uncovered(&s.rules, folder, subject)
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
QuestionTextTest :: proc(t: ^testing.T) {
    rules: ^AllowRules = new(AllowRules, context.temp_allocator)
    said: string = QuestionText(rules, ".", "the agent", .RUN, "make x", "run: make x")
    testing.expect(t, strings.contains(said, "|  run: make x") && strings.contains(said, "2) Yes, and don't ask again for: make x *"), said)
    testing.expect(t, !strings.contains(QuestionText(rules, ".", "the agent", .OTHER, "", "read /x"), "2)"))
}
