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
    READ,                                // reading a file (no question of its own: only the path rules look at it)
}

QUESTION_BOX :: "╭─"                    // what a question starts with: a front end shows it without its own marks
QUESTION_COMPACT :: "? "                 // and the compact one (for an agent that reads it: ASCII, three lines, how to answer in the last)
QUESTION_WIDTH :: 56

// The question as the person reads it (temp allocator). `what` is the whole of what would happen.
QuestionText :: proc(rules: ^AllowRules, folder: string, kind: QuestionKind, subject: string, what: string, compact: bool = false) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    title: string = "Run a command on this computer?" if kind == .RUN else ("Change a file?" if kind == .CHANGE else "Allow this on this computer?")
    if compact {
        // the same question without the box and the numbered lines: what an agent needs to answer it with one line
        fmt.sbprintf(&out, "%s%s%s", QUESTION_COMPACT, title, fmt.tprintf(" (in %s)", folder) if kind == .RUN else "")
        rest: string = strings.trim_prefix(strings.trim_prefix(what, "run: "), "change ")
        for line in strings.split_lines_iterator(&rest) {
            fmt.sbprintf(&out, "\n  %s", line)
        }
        strings.write_string(&out, "\n  answer with one line: 1 = yes")
        if suggestion := RuleSuggestion(rules, folder, kind, subject); suggestion != "" {
            fmt.sbprintf(&out, " | 2 = yes, and do not ask again for: %s", suggestion)
        }
        strings.write_string(&out, " | 3 = no (or type why not)")
        return strings.to_string(out)
    }
    fmt.sbprintf(&out, "%s %s ", QUESTION_BOX, title)
    for _ in 0 ..< QUESTION_WIDTH - len(title) - 4 {
        strings.write_string(&out, "─")
    }
    // the title says what the first word would
    rest: string = strings.trim_prefix(strings.trim_prefix(what, "run: "), "change ")
    for line in strings.split_lines_iterator(&rest) {
        fmt.sbprintf(&out, "\n│   %s", line)
    }
    if kind == .RUN {
        fmt.sbprintf(&out, "\n│   in %s", folder)
    }
    strings.write_string(&out, "\n╰")
    for _ in 0 ..< QUESTION_WIDTH - 1 {
        strings.write_string(&out, "─")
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
    said: string = QuestionText(rules, "/work", .RUN, "make x", "run: make x")
    testing.expect(t, strings.has_prefix(said, "╭─ Run a command on this computer? ─"), said)
    testing.expect(t, strings.contains(said, "\n│   make x\n│   in /work\n╰─"), said)
    testing.expect(t, strings.contains(said, "2) Yes, and don't ask again for: make x *"), said)
    changed: string = QuestionText(rules, "/work", .CHANGE, "a", "change a\n- 1\n+ 2")
    testing.expect(t, strings.contains(changed, "Change a file?") && strings.contains(changed, "\n│   a\n│   - 1\n│   + 2\n╰"), changed)
    testing.expect(t, !strings.contains(QuestionText(rules, ".", .OTHER, "", "read /x"), "2)"))
    read: string = QuestionText(rules, "/work", .READ, "/data/notes/a.txt", "read /data/notes/a.txt")
    testing.expect(t, strings.contains(read, "2) Yes, and don't ask again for: Read(//") && strings.contains(read, "/data/notes/**)"), read)
    testing.expect(t, !strings.contains(QuestionText(rules, "/work", .READ, "/work/a.txt", "read /work/a.txt"), "2)"))
    compact: string = QuestionText(rules, "/work", .RUN, "make x", "run: make x", true)
    testing.expect_value(t, compact, "? Run a command on this computer? (in /work)\n  make x\n  answer with one line: 1 = yes | 2 = yes, and do not ask again for: make x * | 3 = no (or type why not)")
    testing.expect(t, QuestionText(rules, ".", .OTHER, "", "read /x", true) == "? Allow this on this computer?\n  read /x\n  answer with one line: 1 = yes | 3 = no (or type why not)")
}
