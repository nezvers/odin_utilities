package mux

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"

// The command language as text, after tmux 3.6's `cmd-parse.y`: words (quotes, escapes, `$VAR`, `~`), `;` and line ends between commands, `#` comments,
// `{ }` blocks (a command argument that is itself commands: it becomes one word of command text), `%if`/`%elif`/`%else`/`%endif` and `NAME=value` /
// `%hidden NAME=value` assignments. Conditions, variables and assignments take effect while the text is read, before any of its commands runs, as in tmux.

PARSE_IF_MAX :: 16
PARSE_BLOCK_MAX :: 8

@(private)
TokenKind :: enum u8 {
    WORD,
    ASSIGNMENT,                                          // a word of the form NAME=value
    SEMICOLON,
    NEWLINE,
    OPEN,
    CLOSE,
    IF,
    ELIF,
    ELSE,
    ENDIF,
    HIDDEN,
    END,
    ERROR,
}

@(private)
IfScope :: struct {
    active: bool,                                        // its commands count
    taken: bool,                                         // a branch before was the one
    outer: bool,                                         // the scope around it counts
    closed: bool,                                        // `%else` was seen
}

Parser :: struct {
    text: string,
    at: int,
    line: int,                                           // of the character at `at`
    start_line: int,                                     // where the line began that is being read (a line a backslash continues is one)
    context_: ^CommandContext,                           // for variables, assignments and `%if`; may be nil
    reason: string,                                      // why the text cannot be read
    word: strings.Builder,                               // the token's text
    scopes: [PARSE_IF_MAX]IfScope,
    scope_count: int,
    depth: int,                                          // blocks around
    pushed: TokenKind,                                   // a token to be read again
    has_pushed: bool,
}

ParserInit :: proc(p: ^Parser, text: string, c: ^CommandContext = nil) {
    p^ = {text = text, line = 1, start_line = 1, context_ = c, word = strings.builder_make(context.temp_allocator)}
}

// The next character, without taking it. A backslash at the end of a line takes both away, "\r\n" is "\n".
@(private = "file")
Peek :: proc(p: ^Parser) -> (c: u8, ok: bool) {
    for p.at < len(p.text) {
        rest: string = p.text[p.at:]
        if rest[0] == '\r' && len(rest) > 1 && rest[1] == '\n' {
            p.at += 1
            continue
        }
        if rest[0] == '\\' {
            length: int = 2 if len(rest) > 1 && rest[1] == '\n' else 3 if len(rest) > 2 && rest[1] == '\r' && rest[2] == '\n' else 0
            before: int
            for before < p.at && p.text[p.at - 1 - before] == '\\' {
                before += 1
            }
            if length > 0 && before % 2 == 0 {
                p.at += length
                p.line += 1
                continue
            }
        }
        return rest[0], true
    }
    return 0, false
}

@(private = "file")
Take :: proc(p: ^Parser) -> (c: u8, ok: bool) {
    c, ok = Peek(p)
    if ok {
        p.at += 1
        if c == '\n' {
            p.line += 1
        }
    }
    return
}

@(private = "file")
Fail :: proc(p: ^Parser, reason: string) -> TokenKind {
    if p.reason == "" {
        p.reason = reason
    }
    return .ERROR
}

@(private = "file")
IsVariableStart :: proc(c: u8) -> bool {
    return c == '_' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
}

@(private = "file")
IsVariable :: proc(c: u8) -> bool {
    return IsVariableStart(c) || (c >= '0' && c <= '9')
}

@(private = "file")
ParserServer :: proc(c: ^CommandContext) -> ^Server {
    if c == nil {
        return nil
    }
    return c.server if c.session == nil else c.session.server
}

// The value of a variable: what `set-environment -g` and assignments say, else the process's own.
@(private)
ParserVariable :: proc(c: ^CommandContext, name: string) -> string {
    if server := ParserServer(c); server != nil {
        if at := EnvironmentFind(&server.environment, name); at >= 0 {
            return "" if server.environment.variables[at].removed else server.environment.variables[at].value
        }
    }
    return os.get_env(name, context.temp_allocator)
}

// `$NAME`, `${NAME}`; a `$` in front of anything else stays.
@(private = "file")
LexVariable :: proc(p: ^Parser) -> bool {
    c, ok := Peek(p)
    braces: bool = ok && c == '{'
    if braces {
        Take(p)
    } else if !ok || !IsVariableStart(c) {
        strings.write_byte(&p.word, '$')
        return true
    }
    name: strings.Builder = strings.builder_make(context.temp_allocator)
    for {
        c, ok = Peek(p)
        if braces && ok && c == '}' {
            Take(p)
            break
        }
        if !ok || !IsVariable(c) {
            if braces {
                Fail(p, "invalid environment variable")
                return false
            }
            break
        }
        Take(p)
        strings.write_byte(&name, c)
    }
    strings.write_string(&p.word, ParserVariable(p.context_, strings.to_string(name)))
    return true
}

@(private = "file")
LexEscape :: proc(p: ^Parser) -> bool {
    c, ok := Take(p)
    if !ok {
        strings.write_byte(&p.word, '\\')
        return true
    }
    switch c {
    case '0' ..= '3':
        value: int = int(c - '0')
        for _ in 0 ..< 2 {
            digit, more := Take(p)
            if !more || digit < '0' || digit > '7' {
                Fail(p, "invalid octal escape")
                return false
            }
            value = value * 8 + int(digit - '0')
        }
        strings.write_byte(&p.word, u8(value))
    case '4' ..= '7':
        Fail(p, "invalid octal escape")
        return false
    case 'a':
        strings.write_byte(&p.word, '\a')
    case 'b':
        strings.write_byte(&p.word, '\b')
    case 'e':
        strings.write_byte(&p.word, 0x1b)
    case 'f':
        strings.write_byte(&p.word, '\f')
    case 's':
        strings.write_byte(&p.word, ' ')
    case 'v':
        strings.write_byte(&p.word, '\v')
    case 'r':
        strings.write_byte(&p.word, '\r')
    case 'n':
        strings.write_byte(&p.word, '\n')
    case 't':
        strings.write_byte(&p.word, '\t')
    case 'u', 'U':
        value: int
        for _ in 0 ..< (4 if c == 'u' else 8) {
            digit, more := Take(p)
            switch {
            case more && digit >= '0' && digit <= '9':
                value = value * 16 + int(digit - '0')
            case more && digit >= 'a' && digit <= 'f':
                value = value * 16 + int(digit - 'a') + 10
            case more && digit >= 'A' && digit <= 'F':
                value = value * 16 + int(digit - 'A') + 10
            case:
                Fail(p, fmt.tprintf("invalid \\%c argument", rune(c)))
                return false
            }
        }
        if value == 0 || !utf8.valid_rune(rune(value)) {
            Fail(p, fmt.tprintf("invalid \\%c argument", rune(c)))
            return false
        }
        strings.write_rune(&p.word, rune(value))
    case:
        strings.write_byte(&p.word, c)
    }
    return true
}

// A word, from the character that is next.
@(private = "file")
LexWord :: proc(p: ^Parser) -> TokenKind {
    State :: enum u8 {
        START,
        NONE,
        DOUBLE,
        SINGLE,
    }
    state, last: State = .NONE, .START
    for {
        c, ok := Peek(p)
        if !ok {
            if state != .NONE {
                return Fail(p, "unterminated quote")
            }
            break
        }
        if state == .NONE && (c == ' ' || c == '\t' || c == '\n' || c == ';' || c == '}') {
            break
        }
        Take(p)
        if c == '\n' {
            // inside quotes: the indentation of the next line and a comment line are left out
            strings.write_byte(&p.word, '\n')
            for {
                c, ok = Peek(p)
                if !ok || (c != ' ' && c != '\t') {
                    break
                }
                Take(p)
            }
            if ok && c == '#' {
                if p.at + 1 >= len(p.text) || strings.index_byte(",#{}:", p.text[p.at + 1]) < 0 {
                    for {
                        c, ok = Peek(p)
                        if !ok || c == '\n' {
                            break
                        }
                        Take(p)
                    }
                }
            }
            continue
        }
        switch {
        case c == '\\' && state != .SINGLE:
            if !LexEscape(p) {
                return .ERROR
            }
        case c == '~' && last != state && state != .SINGLE:
            next, more := Peek(p)
            if !more || strings.index_byte("/ \t\n\"';}", next) >= 0 {
                home: string = ParserVariable(p.context_, "HOME")
                strings.write_string(&p.word, home if home != "" else HomeFolder())
            } else {
                strings.write_byte(&p.word, '~')                 // another user's home is not looked up
            }
        case c == '$' && state != .SINGLE:
            if !LexVariable(p) {
                return .ERROR
            }
        case c == '\'' && state != .DOUBLE:
            state = .SINGLE if state == .NONE else .NONE
            continue                                             // (`last` stays: a `~` after a quote is the start of what is quoted)
        case c == '"' && state != .SINGLE:
            state = .DOUBLE if state == .NONE else .NONE
            continue
        case:
            strings.write_byte(&p.word, c)
        }
        last = state
    }
    word: string = strings.to_string(p.word)
    if equals := strings.index_byte(word, '='); equals > 0 && IsVariableStart(word[0]) {
        for i in 1 ..< equals {
            if !IsVariable(word[i]) {
                return .WORD
            }
        }
        return .ASSIGNMENT
    }
    return .WORD
}

// `#{...}` as the condition of `%if`, unquoted.
@(private = "file")
LexFormat :: proc(p: ^Parser) -> TokenKind {
    strings.write_byte(&p.word, '#')
    brackets: int
    for {
        c, ok := Take(p)
        if !ok || c == '\n' {
            return Fail(p, "unterminated format")
        }
        strings.write_byte(&p.word, c)
        switch c {
        case '{':
            brackets += 1
        case '}':
            brackets -= 1
            if brackets == 0 {
                return .WORD
            }
        }
    }
}

// `condition`: a `#{` here starts a format and not a comment.
@(private = "file")
Lex :: proc(p: ^Parser, condition: bool = false) -> TokenKind {
    if p.has_pushed {
        p.has_pushed = false
        return p.pushed
    }
    strings.builder_reset(&p.word)
    for {
        c, ok := Peek(p)
        if !ok {
            return .END
        }
        switch c {
        case ' ', '\t', '\r':
            Take(p)
        case '\n':
            Take(p)
            return .NEWLINE
        case ';':
            Take(p)
            return .SEMICOLON
        case '{':
            Take(p)
            return .OPEN
        case '}':
            Take(p)
            return .CLOSE
        case '#':
            Take(p)
            if next, more := Peek(p); condition && more && next == '{' {
                return LexFormat(p)
            }
            for {
                c, ok = Peek(p)
                if !ok || c == '\n' {
                    break
                }
                Take(p)
            }
        case '%':
            end: int = p.at
            for end < len(p.text) && strings.index_byte(" \t\r\n;", p.text[end]) < 0 {
                end += 1
            }
            kind: TokenKind
            switch p.text[p.at:end] {
            case "%if":
                kind = .IF
            case "%elif":
                kind = .ELIF
            case "%else":
                kind = .ELSE
            case "%endif":
                kind = .ENDIF
            case "%hidden":
                kind = .HIDDEN
            case:
                return LexWord(p)
            }
            p.at = end
            return kind
        case:
            return LexWord(p)
        }
    }
}

@(private = "file")
Active :: proc(p: ^Parser) -> bool {
    return p.scope_count == 0 || p.scopes[p.scope_count - 1].active
}

// The word after `%if`: a format, true when it gives something else than "" and "0".
@(private = "file")
Condition :: proc(p: ^Parser) -> (value: bool, ok: bool) {
    kind: TokenKind = Lex(p, true)
    if kind != .WORD && kind != .ASSIGNMENT {
        Fail(p, "%if needs a condition")
        return
    }
    c: ^CommandContext = p.context_
    format: FormatContext = {nil, nil, -1}
    if c != nil && c.session != nil {
        format = {c.session, c.session.current, -1}
    }
    expanded: string = FormatExpand(format, strings.clone(strings.to_string(p.word), context.temp_allocator))
    return expanded != "" && expanded != "0", true
}

@(private = "file")
Assign :: proc(p: ^Parser, hidden: bool) {
    server: ^Server = ParserServer(p.context_)
    if server == nil || !Active(p) {
        return
    }
    entry: string = strings.to_string(p.word)
    equals: int = strings.index_byte(entry, '=')
    EnvironmentSet(&server.environment, entry[:equals], entry[equals + 1:], hidden = hidden)
}

// Quotes a word so that reading it gives it back, nothing expanded.
QuoteWord :: proc(word: string) -> string {
    if word == ";" {
        return ";"
    }
    if word != "" && word[0] != '%' && !strings.contains_any(word, " \t\r\n\"'\\;#{}$~") {
        return word
    }
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    strings.write_byte(&out, '"')
    for r in word {
        switch r {
        case '"', '\\', '$', '~':
            strings.write_byte(&out, '\\')
            strings.write_rune(&out, r)
        case '\n':
            strings.write_string(&out, `\n`)                     // a line break in quotes would take the next line's indentation
        case '\r':
            strings.write_string(&out, `\r`)
        case:
            strings.write_rune(&out, r)
        }
    }
    strings.write_byte(&out, '"')
    return strings.to_string(out)
}

// A word of a block. One that a prompt's answer goes into (`%%`, `%1`) is quoted with `'`, which `TemplateReplace` knows how to put an answer into.
@(private = "file")
QuoteBlockWord :: proc(word: string) -> string {
    if strings.contains_rune(word, '%') && !strings.contains_any(word, "\r\n") {
        escaped, _ := strings.replace_all(word, "'", `'\''`, context.temp_allocator)
        return fmt.tprintf("'%s'", escaped)
    }
    return QuoteWord(word)
}

// The commands up to the `}` that closes a block, as one word of command text.
@(private = "file")
Block :: proc(p: ^Parser) -> (text: string, ok: bool) {
    if p.depth >= PARSE_BLOCK_MAX {
        Fail(p, "too many blocks")
        return
    }
    p.depth += 1
    words: []string = make([]string, COMMAND_WORDS_MAX, context.temp_allocator)
    bytes: []byte = make([]byte, COMMAND_BYTES_MAX, context.temp_allocator)
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    for {
        count, _, closed := ParserNext(p, words, bytes)
        if p.reason != "" {
            return
        }
        if count > 0 {
            if strings.builder_len(out) > 0 {
                strings.write_string(&out, " ; ")
            }
            for word, i in words[:count] {
                if i > 0 {
                    strings.write_byte(&out, ' ')
                }
                strings.write_string(&out, QuoteBlockWord(word))
            }
        }
        if closed {
            break
        }
        if count == 0 {
            Fail(p, "missing }")
            return
        }
    }
    p.depth -= 1
    return strings.to_string(out), true
}

// The next command: its words into `words` (slices of `bytes`) and the line it is on. `count` 0 when there is none left, or the text cannot be read (`reason`
// says why). `closed`: the `}` of the block that is being read came.
ParserNext :: proc(p: ^Parser, words: []string, bytes: []byte) -> (count: int, line: int, closed: bool) {
    used: int
    full: bool
    put :: proc(words: []string, bytes: []byte, count: ^int, used: ^int, word: string) -> bool {
        if count^ >= len(words) || used^ + len(word) > len(bytes) {
            return false
        }
        copy(bytes[used^:], word)
        words[count^] = string(bytes[used^:][:len(word)])
        count^ += 1
        used^ += len(word)
        return true
    }
    for p.reason == "" {
        kind: TokenKind = Lex(p)
        // what ends a command is read again when there is one to give back first
        if count > 0 {
            #partial switch kind {
            case .IF, .ELIF, .ELSE, .ENDIF, .HIDDEN, .CLOSE, .END:
                if Active(p) {
                    p.pushed, p.has_pushed = kind, true
                    return
                }
                count, used = 0, 0                               // what a `%if` leaves out is read and thrown away
            }
        }
        switch kind {
        case .WORD, .ASSIGNMENT:
            if count == 0 {
                line = p.start_line
                if kind == .ASSIGNMENT {
                    Assign(p, false)
                    continue
                }
            }
            full = !put(words, bytes, &count, &used, strings.to_string(p.word))
        case .OPEN:
            if count == 0 {
                Fail(p, "syntax error: {")
                break
            }
            active: bool = Active(p)
            started: int = p.start_line
            text, ok := Block(p)
            p.start_line = started                               // what follows the `}` belongs to the command's line
            if ok && active {
                full = !put(words, bytes, &count, &used, text)
            }
        case .SEMICOLON, .NEWLINE:
            if kind == .NEWLINE {
                p.start_line = p.line
            }
            if count > 0 && Active(p) {
                return
            }
            count, used = 0, 0
        case .IF:
            if p.scope_count >= PARSE_IF_MAX {
                Fail(p, "too many nested %if")
                break
            }
            outer: bool = Active(p)
            value: bool
            ok: bool
            value, ok = Condition(p)
            if ok {
                p.scopes[p.scope_count] = {active = outer && value, taken = value, outer = outer}
                p.scope_count += 1
            }
        case .ELIF, .ELSE:
            if p.scope_count == 0 || p.scopes[p.scope_count - 1].closed {
                Fail(p, "syntax error: %else without %if")
                break
            }
            scope: ^IfScope = &p.scopes[p.scope_count - 1]
            value: bool = true
            if kind == .ELIF {
                ok: bool
                value, ok = Condition(p)
                if !ok {
                    break
                }
            } else {
                scope.closed = true
            }
            scope.active = scope.outer && !scope.taken && value
            scope.taken = scope.taken || value
        case .ENDIF:
            if p.scope_count == 0 {
                Fail(p, "syntax error: %endif without %if")
                break
            }
            p.scope_count -= 1
        case .HIDDEN:
            if Lex(p) != .ASSIGNMENT {
                Fail(p, "%hidden needs NAME=value")
                break
            }
            Assign(p, true)
        case .CLOSE:
            if p.depth == 0 {
                Fail(p, "syntax error: }")
                break
            }
            return count, line, true
        case .END:
            if p.scope_count > 0 {
                Fail(p, "%endif is missing")
            }
            return count if p.reason == "" else 0, line, false
        case .ERROR:
        }
        if full {
            Fail(p, "too many words or commands")
        }
    }
    return 0, p.start_line, false
}

// Cuts command text (several lines are allowed) into commands. `words` and `bytes` are the storage: a word is a slice of `bytes`. False with the reason when
// the text cannot be read (an open quote, a missing `}`, too many words). `c` gives variables, assignments and `%if` their meaning.
CommandSplit :: proc(text: string, words: []string, bytes: []byte, commands: []CommandRange, c: ^CommandContext = nil) -> (count: int, words_used: int, reason: string, ok: bool) {
    p: Parser
    ParserInit(&p, text, c)
    used: int
    for {
        n, _, _ := ParserNext(&p, words[words_used:], bytes[used:])
        if p.reason != "" {
            return 0, 0, p.reason, false
        }
        if n == 0 {
            return count, words_used, "", true
        }
        if count >= len(commands) {
            return 0, 0, "too many words or commands", false
        }
        commands[count] = {words_used, n}
        count += 1
        for word in words[words_used:][:n] {
            used += len(word)
        }
        words_used += n
    }
}

@(test)
ParseTest :: proc(t: ^testing.T) {
    Reads :: proc(t: ^testing.T, text: string, wanted: []string, location := #caller_location) {
        words: [64]string
        bytes: [1024]byte
        commands: [16]CommandRange
        count, _, reason, ok := CommandSplit(text, words[:], bytes[:], commands[:])
        testing.expect(t, ok, reason, loc = location)
        got: strings.Builder = strings.builder_make(context.temp_allocator)
        for range, i in commands[:count] {
            fmt.sbprintf(&got, "%s%s", " ;; " if i > 0 else "", strings.join(words[range.first:][:range.count], "|", context.temp_allocator))
        }
        testing.expect_value(t, strings.to_string(got), strings.join(wanted, " ;; ", context.temp_allocator), loc = location)
    }
    Refused :: proc(t: ^testing.T, text: string, location := #caller_location) {
        words: [64]string
        bytes: [1024]byte
        commands: [16]CommandRange
        _, _, _, ok := CommandSplit(text, words[:], bytes[:], commands[:])
        testing.expect(t, !ok, loc = location)
    }
    Reads(t, "a b # c\r\n d \\\n e; f\\\ng", {"a|b", "d|e", "fg"})
    Reads(t, `a "x\ty\u00e9\101" '\n' \; b\ c`, {`a|x` + "\ty\u00e9A" + `|\n|;|b c`})
    Reads(t, "a '$x' \"\\$y\" $ $1 %3 50% '~' x~", {"a|$x|$y|$|$1|%3|50%|~|x~"})
    Reads(t, "a 'one\n   two\n   # gone\n three'", {"a|one\ntwo\n\nthree"})
    // blocks: one word of command text, nested ones too
    Reads(t, "bind x {\n  split-window -h  # side\n  select-pane -L\n}\nnext", {"bind|x|split-window -h ; select-pane -L", "next"})
    Reads(t, "if a { b 'c d' { e } }", {`if|a|b "c d" e`})
    Reads(t, "command-prompt { rename-window -- \"%%\" }", {"command-prompt|rename-window -- '%%'"})
    Reads(t, "bind x { }; y", {"bind|x|", "y"})
    // conditions, also on one line and inside a block
    Reads(t, "%if 0\na\n%elif 1\nb\n%elif 1\nc\n%else\nd\n%endif", {"b"})
    Reads(t, "%if \"#{==:a,b}\"\na\n%else\n%if #{!=:a,b}\nb\n%endif\n%endif", {"b"})
    Reads(t, "%if 0\n%if 1\na\n%else\nb\n%endif\n%endif\nc %if 0 d %else e %endif f", {"c", "e", "f"})
    Reads(t, "bind x {\n%if 0\na\n%endif\nb\n}", {"bind|x|b"})
    Reads(t, "%if 0\nbind x { a }\n%endif\ny", {"y"})
    Refused(t, "a 'b")
    Refused(t, "bind x { a")
    Refused(t, "a }")
    Refused(t, "{ a }")
    Refused(t, "%if 1\na")
    Refused(t, "%endif")
    Refused(t, "%if 1\n%else\n%else\n%endif")
    Refused(t, `a \4`)

    for text in ([]string{"plain", "two words", `a "b" \c`, "#{x}", "$y", "~", "%if", "{", "a\n  b", ""}) {
        Reads(t, QuoteWord(text), {text})
    }

    // variables and assignments, with a server to keep them
    server: Server = {environment = {allocator = context.allocator}}
    defer EnvironmentDestroy(&server.environment)
    c: CommandContext = {server = &server}
    words: [16]string
    bytes: [256]byte
    commands: [4]CommandRange
    count, _, reason, ok := CommandSplit("A=1\n%hidden B=\"x $A\"\n%if 0\nA=2\n%endif\nC=3 show $A ${B} \"~/f\" $NOT_THERE.", words[:], bytes[:], commands[:], &c)
    testing.expect(t, ok && count == 1, reason)
    testing.expect_value(t, words[1], "1")
    testing.expect_value(t, words[2], "x 1")
    testing.expect_value(t, words[3], strings.concatenate({ParserVariable(&c, "HOME") if ParserVariable(&c, "HOME") != "" else HomeFolder(), "/f"}, context.temp_allocator))
    testing.expect_value(t, words[4], ".")
    testing.expect_value(t, ParserVariable(&c, "C"), "3")
    testing.expect(t, server.environment.variables[EnvironmentFind(&server.environment, "B")].hidden)
}

// A configuration as people write them, run on a session.
@(test)
ConfigTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/k"}
    } else {
        command: []string = {"/bin/sh"}
    }
    s: Session
    testing.expect(t, SessionInit(&s, 80, 24, command, 20, context.allocator))
    defer SessionDestroy(&s)
    bindings: Bindings
    c: CommandContext = {session = &s, window = s.current, bindings = &bindings}
    config: string = `
PLACE=left
%hidden SECRET=hush
%if "#{==:$PLACE,left}"
set -g @side "$PLACE ${PLACE}"
%else
set -g @side right
%endif
# the condition sees what was there before the file's commands ran
%if #{@side}
set -g @early yes
%endif
bind-key x {
  set -g @a 1
  set -g @b "two words"    # a comment
}
bind-key y set -g @c 1 \; set -g @d '$PLACE'
bind-key z 'set -g @e 1 ; set -g @f 1'
nonsense ; set -g @dropped 1
set -g @after 1
`
    errors: strings.Builder = strings.builder_make(context.temp_allocator)
    testing.expect_value(t, CommandRunConfig(&c, config, &errors), 1)
    testing.expect_value(t, strings.to_string(errors), "line 19: unknown command: nonsense\n")
    Option :: proc(c: ^CommandContext, name: string) -> string {
        c.message = ""                                   // an unset option says nothing
        CommandRunText(c, fmt.tprintf("show-options -gqv %s", name))
        return c.message
    }
    testing.expect_value(t, Option(&c, "@side"), "left left")
    testing.expect_value(t, Option(&c, "@early"), "")
    testing.expect_value(t, Option(&c, "@dropped"), "")
    testing.expect_value(t, Option(&c, "@after"), "1")
    for name in ([]string{"x", "y", "z"}) {
        key, _ := KeyFromName(name)
        testing.expect(t, CommandRunText(&c, BindingFind(&bindings, key)), c.message)
    }
    for pair in ([][2]string{{"@a", "1"}, {"@b", "two words"}, {"@c", "1"}, {"@d", "$PLACE"}, {"@e", "1"}, {"@f", "1"}}) {
        testing.expect_value(t, Option(&c, pair[0]), pair[1])
    }
    // an assignment goes to panes, a hidden one does not
    CommandRunText(&c, "show-environment -g PLACE")
    testing.expect_value(t, c.message, "PLACE=left")
    testing.expect(t, !CommandRunText(&c, "show-environment -g SECRET"))
    testing.expect(t, CommandRunText(&c, "show-environment -gh SECRET"))
    testing.expect_value(t, c.message, "SECRET=hush")
    start: PaneStart = SpawnStart(&c, s.server, &s, &s.environment, "", nil)
    _, hidden := EntryValue(start.environment, "SECRET")
    value, given := EntryValue(start.environment, "PLACE")
    testing.expect(t, !hidden && given && value == "left")

    // text that cannot be read runs nothing
    strings.builder_reset(&errors)
    testing.expect_value(t, CommandRunConfig(&c, "set -g @late 1\nbind x {\n", &errors), 1)
    testing.expect_value(t, strings.to_string(errors), "line 2: missing }\n")
    testing.expect_value(t, Option(&c, "@late"), "")
}
