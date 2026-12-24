package mux

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import vt_lib "../virtual_terminal"

// The formats of tmux (`#{window_index}`, `#{?pane_active,*,}`, `#{==:a,b}`, `#{=5:window_name}`, `#{W:...}`): a port of `format_expand1` and
// `format_replace` of tmux 3.6 (`references/tmux36/format.c`). Results live in the temp allocator. Not here: `%` times in anything but `FormatExpandTime` and `#{T:}`,
// colours (`c:`), regular expressions (`s/a/b/` replaces text, `m:` is a glob), the loops over sessions and clients (`S:`, `L:`), searches (`C:`), `N:`.

FORMAT_LOOP_LIMIT :: 100

// What a format is about: the session, a window of it and one pane of that window (-1: the active one).
FormatContext :: struct {
    session: ^Session,
    window: ^Window,
    pane: int,
}

@(private)
FormatState :: struct {
    ctx: FormatContext,
    loop: int,
    time: bool,                                          // `%` is `strftime`'s, as in a status line
    now: i64,                                            // one moment for all of it
    nojobs: bool,                                        // `#()` expands to nothing: inside of a command and of what one printed
}

// The text of a template with its `#{}` replaced.
FormatExpand :: proc(ctx: FormatContext, template: string) -> string {
    es: FormatState = {ctx = ctx}
    if es.ctx.window == nil && es.ctx.session != nil {
        es.ctx.window = es.ctx.session.current
    }
    return Expand1(&es, template)
}

// tmux's `format_skip`: the place of the first byte of `end` that is outside of `#{}` and not escaped (`#,`, `##`, `#{`, `#}`, `#:`); -1 when there is none.
@(private)
Skip :: proc(s: string, end: string) -> int {
    brackets: int
    for i := 0; i < len(s); i += 1 {
        if s[i] == '#' && i + 1 < len(s) && s[i + 1] == '{' {
            brackets += 1
        }
        if s[i] == '#' && i + 1 < len(s) && strings.contains_rune(",#{}:", rune(s[i + 1])) {
            i += 1
            continue
        }
        if s[i] == '}' {
            brackets -= 1
        }
        if strings.contains_rune(end, rune(s[i])) && brackets == 0 {
            return i
        }
    }
    return -1
}

// A format is true when it is not empty and not "0".
FormatTrue :: proc(s: string) -> bool {
    return s != "" && s != "0"
}

// As the status line and `display-message` expand: the `%` of the time first, then the `#{}`.
FormatExpandTime :: proc(ctx: FormatContext, template: string) -> string {
    es: FormatState = {ctx = ctx, time = true, now = Now()}
    if es.ctx.window == nil && es.ctx.session != nil {
        es.ctx.window = es.ctx.session.current
    }
    return Expand1(&es, template)
}

// The `)` that closes a `#(` whose command starts at `from`, -1 when there is none.
@(private)
JobEnd :: proc(template: string, from: int) -> int {
    brackets: int = 1
    for i in from ..< len(template) {
        switch template[i] {
        case '(':
            brackets += 1
        case ')':
            brackets -= 1
            if brackets == 0 {
                return i
            }
        }
    }
    return -1
}

// `#(command)`: what the program printed last (`FormatJobText`). The command and the output are formats themselves, without further programs.
@(private)
JobExpand :: proc(es: ^FormatState, command: string) -> string {
    if es.nojobs || es.ctx.session == nil || es.ctx.session.server == nil {
        return ""
    }
    next: FormatState = es^
    next.nojobs, next.time = true, false
    line: string = Expand1(&next, command)
    if line == "" {
        return ""
    }
    return Expand1(&next, FormatJobText(es.ctx.session, line))
}

@(private)
Expand1 :: proc(es: ^FormatState, template: string) -> string {
    template := template
    if es.time && strings.contains_rune(template, '%') {
        template = TimeText(template, LocalTime(es.now))
    }
    if template == "" || es.loop == FORMAT_LOOP_LIMIT {
        return ""
    }
    es.loop += 1
    defer es.loop -= 1
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    style_end: int = -1
    i: int
    for i < len(template) {
        if template[i] != '#' {
            strings.write_byte(&out, template[i])
            i += 1
            continue
        }
        i += 1
        if i >= len(template) {
            break
        }
        ch: u8 = template[i]
        i += 1
        switch ch {
        case '(':
            end: int = JobEnd(template, i)
            if end < 0 {
                return strings.to_string(out)            // an open `#(`
            }
            strings.write_string(&out, JobExpand(es, template[i:end]))
            i = end + 1
        case '{':
            end: int = Skip(template[i - 2:], "}")
            if end < 0 {
                return strings.to_string(out)            // an open `#{`: tmux stops here
            }
            end += i - 2
            body: string = template[i:end]
            value, ok := Replace(es, body)
            if !ok {
                return strings.to_string(out)
            }
            strings.write_string(&out, value)
            i = end + 1
        case '[', '#':
            // `##[` (two or more #) is a style that is left for the drawing; `#[` too
            n: int = 2 - (1 if ch == '[' else 0)
            ptr: int = i - (1 if ch == '[' else 0)
            for ptr < len(template) && template[ptr] == '#' {
                ptr += 1
                n += 1
            }
            if ptr < len(template) && template[ptr] == '[' {
                if skip := Skip(template[i - 2:], "]"); skip >= 0 {
                    style_end = i - 2 + skip
                }
                strings.write_string(&out, template[i - 2:i - 2 + n + 1])
                i = ptr + 1
                continue
            }
            strings.write_byte(&out, ch)
        case '}', ',':
            strings.write_byte(&out, ch)
        case:
            short: string
            if i - 1 > style_end {                       // not inside of #[]
                switch ch {
                case 'D':
                    short = "pane_id"
                case 'F':
                    short = "window_flags"
                case 'H':
                    short = "host"
                case 'I':
                    short = "window_index"
                case 'P':
                    short = "pane_index"
                case 'S':
                    short = "session_name"
                case 'T':
                    short = "pane_title"
                case 'W':
                    short = "window_name"
                case 'h':
                    short = "host_short"
                }
            }
            if short == "" {
                strings.write_byte(&out, '#')
                strings.write_byte(&out, ch)
                continue
            }
            value, ok := Replace(es, short)
            if !ok {
                return strings.to_string(out)
            }
            strings.write_string(&out, value)
        }
    }
    return strings.to_string(out)
}

@(private)
Modifier :: struct {
    name: string,
    args: [3]string,
    argc: int,
}

@(private)
IsEnd :: proc(c: u8) -> bool {
    return c == ';' || c == ':'
}

@(private)
IsPunct :: proc(c: u8) -> bool {
    return c > 32 && c < 127 && !(c >= '0' && c <= '9') && !(c >= 'a' && c <= 'z') && !(c >= 'A' && c <= 'Z')
}

// tmux's `format_build_modifiers`: the list before the first `:`. `rest` is what follows it. No list (or a text that is not one) gives `ok` false.
@(private)
BuildModifiers :: proc(es: ^FormatState, text: string, list: []Modifier) -> (count: int, rest: string, ok: bool) {
    at: int
    for at < len(text) && text[at] != ':' {
        if text[at] == ';' {
            at += 1
        }
        if at >= len(text) {
            break
        }
        c: u8 = text[at]
        next: u8 = text[at + 1] if at + 1 < len(text) else 0
        if strings.contains_rune("labcdnwtETSWPL!<>", rune(c)) && IsEnd(next) {
            if count >= len(list) {
                return 0, text, false
            }
            list[count] = {name = text[at:at + 1]}
            count += 1
            at += 1
            continue
        }
        if at + 2 < len(text) + 1 {
            two: string = text[at:min(at + 2, len(text))]
            third: u8 = text[at + 2] if at + 2 < len(text) else 0
            if (two == "||" || two == "&&" || two == "!!" || two == "!=" || two == "==" || two == "<=" || two == ">=") && IsEnd(third) {
                if count >= len(list) {
                    return 0, text, false
                }
                list[count] = {name = two}
                count += 1
                at += 2
                continue
            }
        }
        if !strings.contains_rune("mCLNPSst=pReqW", rune(c)) {
            break
        }
        if IsEnd(next) {
            if count >= len(list) {
                return 0, text, false
            }
            list[count] = {name = text[at:at + 1]}
            count += 1
            at += 1
            continue
        }
        modifier: Modifier = {name = text[at:at + 1]}
        if !IsPunct(next) || next == '-' {
            // one argument without a wrapper: up to the next `:` or `;`
            end: int = Skip(text[at + 1:], ":;")
            if end < 0 {
                break
            }
            modifier.args[0] = Expand1(es, text[at + 1:at + 1 + end])
            modifier.argc = 1
            at += 1 + end
        } else {
            // arguments between wrapper characters: `s/a/b/`
            wrapper: u8 = next
            ends: string = fmt.tprintf("%c;:", wrapper)
            at += 1
            for {
                if at < len(text) && text[at] == wrapper && at + 1 < len(text) + 1 && (at + 1 >= len(text) || IsEnd(text[at + 1])) {
                    at += 1
                    break
                }
                end: int = Skip(text[at + 1:], ends)
                if end < 0 {
                    break
                }
                at += 1
                if modifier.argc < len(modifier.args) {
                    modifier.args[modifier.argc] = Expand1(es, text[at:at + end])
                    modifier.argc += 1
                }
                at += end
                if at >= len(text) || IsEnd(text[at]) {
                    break
                }
            }
        }
        if count >= len(list) {
            return 0, text, false
        }
        list[count] = modifier
        count += 1
    }
    if at >= len(text) || text[at] != ':' {
        return 0, text, false
    }
    return count, text[at + 1:], true
}

// Splits `a,b` at the first comma outside of `#{}` (tmux's `format_choose`); `expand` expands both halves.
@(private)
Choose :: proc(es: ^FormatState, text: string, expand: bool) -> (left: string, right: string, ok: bool) {
    comma: int = Skip(text, ",")
    if comma < 0 {
        return "", "", false
    }
    left, right = text[:comma], text[comma + 1:]
    if expand {
        left, right = Expand1(es, left), Expand1(es, right)
    }
    return left, right, true
}

// A window as a number of columns shown: the runes (no wide characters here).
@(private)
Width :: proc(text: string) -> int {
    return utf8.rune_count_in_string(text)
}

@(private)
TrimLeft :: proc(text: string, limit: int) -> string {
    count: int
    for r, at in text {
        if count == limit {
            return text[:at]
        }
        _ = r
        count += 1
    }
    return text
}

@(private)
TrimRight :: proc(text: string, limit: int) -> string {
    total: int = Width(text)
    if total <= limit {
        return text
    }
    skip: int = total - limit
    count: int
    for r, at in text {
        if count == skip {
            return text[at:]
        }
        _ = r
        count += 1
    }
    return text
}

@(private)
Flag :: proc(on: bool) -> string {
    return "1" if on else "0"
}

// The `session_group*` variables; all empty for a session in no group.
@(private)
FormatGroup :: proc(s: ^Session, name: string) -> (value: string, ok: bool) {
    group: ^SessionGroup = s.group
    if group == nil {
        return "", true
    }
    attached: int
    if s.server != nil {
        for home in s.server.client_homes {
            attached += 1 if home != nil && home.group == group else 0
        }
    }
    switch name {
    case "session_group":
        return group.name, true
    case "session_group_size":
        return fmt.tprintf("%d", group.count), true
    case "session_group_attached":
        return fmt.tprintf("%d", attached), true
    case "session_group_many_attached":
        return Flag(attached > 1), true
    }
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    for member, i in group.members[:group.count] {
        fmt.sbprintf(&out, "%s%s", "," if i > 0 else "", member.name)
    }
    return strings.to_string(out), true
}

// tmux's `format_replace` for the text inside of one `#{}`.
@(private)
Replace :: proc(es: ^FormatState, key: string) -> (value: string, ok: bool) {
    list: [8]Modifier
    count, copy, has_list := BuildModifiers(es, key, list[:])
    if !has_list {
        count, copy = 0, key
    }
    literal, length, show_width, expand, not, not_not, basename, dirname, quote, character, colour: bool
    cmp: ^Modifier
    bool_op: ^Modifier
    mexp: ^Modifier
    loop_windows, loop_panes, loop_sessions: bool
    timed, time_text, pretty: bool
    time_format: string
    subs: [4]^Modifier
    nsub: int
    limit, pad: int
    marker: string
    for i in 0 ..< count {
        m: ^Modifier = &list[i]
        if len(m.name) == 1 {
            switch m.name[0] {
            case 'm', '<', '>':
                cmp = m
            case '!':
                not = true
            case 's':
                if m.argc >= 2 && nsub < len(subs) {
                    subs[nsub] = m
                    nsub += 1
                }
            case '=':
                if m.argc >= 1 {
                    number, valid := strconv.parse_int(m.args[0])
                    limit = number if valid else 0
                    if m.argc >= 2 {
                        marker = m.args[1]
                    }
                }
            case 'p':
                if m.argc >= 1 {
                    number, valid := strconv.parse_int(m.args[0])
                    pad = number if valid else 0
                }
            case 'w':
                show_width = true
            case 'e':
                if m.argc >= 1 && m.argc <= 3 {
                    mexp = m
                }
            case 'l':
                literal = true
            case 'a':
                character = true
            case 'b':
                basename = true
            case 'c':
                colour = true
            case 'd':
                dirname = true
            case 'n':
                length = true
            case 'q':
                quote = true
            case 'E':
                expand = true
            case 'T':
                expand, timed = true, true
            case 't':
                time_text = true
                if m.argc >= 1 && strings.contains_rune(m.args[0], 'p') {
                    pretty = true
                } else if m.argc >= 2 && strings.contains_rune(m.args[0], 'f') {
                    time_format = m.args[1]
                }
            case 'W':
                loop_windows = true
            case 'P':
                loop_panes = true
            case 'S':
                loop_sessions = true
            }
        } else {
            switch m.name {
            case "||", "&&":
                bool_op = m
            case "!!":
                not_not = true
            case "==", "!=", ">=", "<=":
                cmp = m
            }
        }
    }
    switch {
    case literal:
        value = Unescape(copy)
    case character:
        number, valid := strconv.parse_int(Expand1(es, copy))
        value = fmt.tprintf("%c", rune(number)) if valid && number >= 32 && number <= 126 else ""
    case colour:
        value = ""                                       // colours are not converted here
    case loop_sessions:
        value = LoopSessions(es, copy)
    case loop_windows:
        value = LoopWindows(es, copy) or_return
    case loop_panes:
        value = LoopPanes(es, copy) or_return
    case not:
        value = Flag(!FormatTrue(Expand1(es, copy)))
    case not_not:
        value = Flag(FormatTrue(Expand1(es, copy)))
    case bool_op != nil:
        and: bool = bool_op.name == "&&"
        result: bool = and
        rest: string = copy
        for (result if and else !result) {
            comma: int = Skip(rest, ",")
            operand: string = rest if comma < 0 else rest[:comma]
            truth: bool = FormatTrue(Expand1(es, operand))
            result = (result && truth) if and else (result || truth)
            if comma < 0 {
                break
            }
            rest = rest[comma + 1:]
        }
        value = Flag(result)
    case cmp != nil:
        left, right, found := Choose(es, copy, true)
        if !found {
            return "", false
        }
        switch cmp.name {
        case "==":
            value = Flag(left == right)
        case "!=":
            value = Flag(left != right)
        case "<":
            value = Flag(left < right)
        case ">":
            value = Flag(left > right)
        case "<=":
            value = Flag(left <= right)
        case ">=":
            value = Flag(left >= right)
        case "m":
            // the pattern comes first, then the text; flags `i` (ignore case) and `r` (regular expression, not here)
            flags: string = cmp.args[0] if cmp.argc > 0 else ""
            value = Flag(!strings.contains_rune(flags, 'r') && GlobMatch(left, right, strings.contains_rune(flags, 'i')))
        }
    case len(copy) > 0 && copy[0] == '?':
        value = Conditional(es, copy[1:])
    case mexp != nil:
        value = Expression(es, mexp, copy)
    case:
        if strings.contains(copy, "#{") {
            value = Expand1(es, copy)
        } else {
            found: bool
            value, found = FormatFind(es.ctx, copy)
            if found && time_text {
                at, valid := strconv.parse_i64(value)
                switch {
                case !valid || at <= 0:
                    value = ""
                case pretty:
                    value = PrettyTime(at, Now())
                case:
                    // without a format of its own: as `ctime` writes it
                    value = TimeText(time_format if time_format != "" else "%a %b %e %H:%M:%S %Y", LocalTime(at))
                }
            } else if found {
                if basename {
                    value = value[strings.last_index_any(value, SEPARATORS) + 1:]
                } else if dirname {
                    if slash := strings.last_index_any(value, SEPARATORS); slash > 0 {
                        value = value[:slash]
                    } else if slash == 0 {
                        value = "/"
                    } else {
                        value = "."
                    }
                }
                if quote {
                    builder: strings.Builder = strings.builder_make(context.temp_allocator)
                    for r in value {
                        if strings.contains_rune("|&;<>()$`\\\"' *?[#~=%", r) {
                            strings.write_byte(&builder, '\\')
                        }
                        strings.write_rune(&builder, r)
                    }
                    value = strings.to_string(builder)
                }
            } else {
                value = ""
            }
        }
    }
    if expand {
        was: bool = es.time
        if timed && !was {
            es.time, es.now = true, Now()
        }
        value = Expand1(es, value)
        es.time = was
    }
    for sub in subs[:nsub] {
        value, _ = strings.replace_all(value, Expand1(es, sub.args[0]), Expand1(es, sub.args[1]), context.temp_allocator)
    }
    if limit > 0 {
        trimmed: string = TrimLeft(value, limit)
        value = strings.concatenate({trimmed, marker}, context.temp_allocator) if marker != "" && trimmed != value else trimmed
    } else if limit < 0 {
        trimmed: string = TrimRight(value, -limit)
        value = strings.concatenate({marker, trimmed}, context.temp_allocator) if marker != "" && trimmed != value else trimmed
    }
    if pad > 0 {
        if missing := pad - Width(value); missing > 0 {
            value = strings.concatenate({value, strings.repeat(" ", missing, context.temp_allocator)}, context.temp_allocator)
        }
    } else if pad < 0 {
        if missing := -pad - Width(value); missing > 0 {
            value = strings.concatenate({strings.repeat(" ", missing, context.temp_allocator), value}, context.temp_allocator)
        }
    }
    if length {
        value = fmt.tprintf("%d", len(value))
    }
    if show_width {
        value = fmt.tprintf("%d", Width(value))
    }
    return value, true
}

// `#{?cond,yes,cond2,yes2,else}`: the first condition that is true gives its value; a condition is a variable name, else it is expanded (and when that changes
// nothing it counts as false).
@(private)
Conditional :: proc(es: ^FormatState, text: string) -> string {
    rest: string = text
    for {
        comma: int = Skip(rest, ",")
        if comma < 0 {
            return Expand1(es, rest)                     // no pair left: the last text is the else
        }
        condition: string = rest[:comma]
        found, has := FormatFind(es.ctx, condition)
        if !has {
            found = Expand1(es, condition)
            if found == condition {
                found = ""
            }
        }
        rest = rest[comma + 1:]
        comma = Skip(rest, ",")
        if FormatTrue(found) {
            if comma < 0 {
                return Expand1(es, rest)
            }
            return Expand1(es, rest[:comma])
        }
        if comma < 0 {
            return ""
        }
        rest = rest[comma + 1:]
    }
}

// `#{e|+|f|2:a,b}`: arithmetic on two numbers (`+ - * / % m` and the comparisons); flag `f` computes with fractions, then the decimals come third.
@(private)
Expression :: proc(es: ^FormatState, m: ^Modifier, text: string) -> string {
    left, right, found := Choose(es, text, true)
    if !found {
        return ""
    }
    use_float: bool = m.argc >= 2 && strings.contains_rune(m.args[1], 'f')
    decimals: int = 2
    if m.argc >= 3 {
        if number, valid := strconv.parse_int(m.args[2]); valid {
            decimals = number
        }
    }
    a, a_ok := strconv.parse_f64(left)
    b, b_ok := strconv.parse_f64(right)
    if !a_ok || !b_ok {
        return ""
    }
    result: f64
    switch m.args[0] {
    case "+":
        result = a + b
    case "-":
        result = a - b
    case "*":
        result = a * b
    case "/":
        if b == 0 {
            return ""
        }
        result = a / b if use_float else f64(i64(a) / i64(b))
    case "%", "m":
        if i64(b) == 0 {
            return ""
        }
        result = f64(i64(a) % i64(b))
    case "==":
        result = 1 if a == b else 0
    case "!=":
        result = 1 if a != b else 0
    case "<":
        result = 1 if a < b else 0
    case ">":
        result = 1 if a > b else 0
    case "<=":
        result = 1 if a <= b else 0
    case ">=":
        result = 1 if a >= b else 0
    case:
        return ""
    }
    if use_float {
        return fmt.tprintf("%.*f", decimals, result)
    }
    return fmt.tprintf("%d", i64(result))
}

// `#{l:text}`: the text as it is, with the escapes of formats (`#,` `##` `#}` `#{` `#:`) undone outside of `#{}` (tmux's `format_unescape`).
@(private)
Unescape :: proc(text: string) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    brackets: int
    for i := 0; i < len(text); i += 1 {
        if text[i] == '#' && i + 1 < len(text) && text[i + 1] == '{' {
            brackets += 1
        }
        if brackets == 0 && text[i] == '#' && i + 1 < len(text) && strings.contains_rune(",#{}:", rune(text[i + 1])) {
            i += 1
            strings.write_byte(&out, text[i])
            continue
        }
        if text[i] == '}' {
            brackets -= 1
        }
        strings.write_byte(&out, text[i])
    }
    return strings.to_string(out)
}

// What ends a folder in `b:` and `d:`: Windows paths have both.
@(private)
SEPARATORS :: "/\\" when ODIN_OS == .Windows else "/"

// `fnmatch` without the options: `*`, `?`, `[a-z]`, `[!x]`.
GlobMatch :: proc(pattern: string, text: string, ignore_case: bool) -> bool {
    p: string = pattern
    t: string = text
    if ignore_case {
        p = strings.to_lower(pattern, context.temp_allocator)
        t = strings.to_lower(text, context.temp_allocator)
    }
    return GlobAt(p, t)
}

@(private)
GlobAt :: proc(p: string, t: string) -> bool {
    pi, ti: int
    star: int = -1
    mark: int
    for ti < len(t) {
        if pi < len(p) && p[pi] == '*' {
            star, mark = pi, ti
            pi += 1
        } else if pi < len(p) && p[pi] == '?' {
            pi += 1
            ti += 1
        } else if pi < len(p) && p[pi] == '[' {
            close: int = strings.index_byte(p[pi + 1:], ']')
            if close < 0 {
                return false
            }
            set: string = p[pi + 1:pi + 1 + close]
            negate: bool = len(set) > 0 && (set[0] == '!' || set[0] == '^')
            if negate {
                set = set[1:]
            }
            hit: bool
            for k := 0; k < len(set); k += 1 {
                if k + 2 < len(set) && set[k + 1] == '-' {
                    hit = hit || (t[ti] >= set[k] && t[ti] <= set[k + 2])
                    k += 2
                } else {
                    hit = hit || t[ti] == set[k]
                }
            }
            if hit == negate {
                if star < 0 {
                    return false
                }
                pi, mark = star + 1, mark + 1
                ti = mark
                continue
            }
            pi += close + 2
            ti += 1
        } else if pi < len(p) && p[pi] == t[ti] {
            pi += 1
            ti += 1
        } else if star >= 0 {
            pi = star + 1
            mark += 1
            ti = mark
        } else {
            return false
        }
    }
    for pi < len(p) && p[pi] == '*' {
        pi += 1
    }
    return pi == len(p)
}

// `#{W:other,current}`: the text for every window of the session in the order of their numbers; the second text (when there is one) is for the current window.
@(private)
LoopWindows :: proc(es: ^FormatState, text: string) -> (value: string, ok: bool) {
    s: ^Session = es.ctx.session
    if s == nil {
        return "", false
    }
    all, active, has_active := Choose(es, text, false)
    if !has_active {
        all = text
    }
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    for i in 0 ..< s.count {
        window: ^Window = s.windows[i]
        next: FormatState = es^
        next.ctx = {session = s, window = window, pane = -1}
        strings.write_string(&out, Expand1(&next, active if has_active && window == s.current else all))
    }
    return strings.to_string(out), true
}

// `#{S:other,active}`: every session by name, the one the format is for in the second form. Without a server: the one session.
@(private)
LoopSessions :: proc(es: ^FormatState, text: string) -> string {
    own: ^Session = es.ctx.session
    if own == nil || own.server == nil {
        return Expand1(es, text)
    }
    all, active, has_active := Choose(es, text, false)
    if !has_active {
        all = text
    }
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    for s in own.server.sessions[:own.server.count] {
        next: FormatState = es^
        next.ctx = {session = s, window = s.current, pane = -1}
        strings.write_string(&out, Expand1(&next, active if has_active && s == own else all))
    }
    return strings.to_string(out)
}

// `#{P:other,active}`: the same for the panes of the window, by pane number.
@(private)
LoopPanes :: proc(es: ^FormatState, text: string) -> (value: string, ok: bool) {
    w: ^Window = es.ctx.window
    if w == nil {
        return "", false
    }
    all, active, has_active := Choose(es, text, false)
    if !has_active {
        all = text
    }
    order: [WINDOW_PANES_MAX]int
    for i in 0 ..< w.count {
        order[i] = i
    }
    for i in 1 ..< w.count {                             // by pane number (insertion sort: few panes)
        for j := i; j > 0 && w.panes[order[j - 1]].id > w.panes[order[j]].id; j -= 1 {
            order[j - 1], order[j] = order[j], order[j - 1]
        }
    }
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    for i in 0 ..< w.count {
        index: int = order[i]
        next: FormatState = es^
        next.ctx = {session = es.ctx.session, window = w, pane = index}
        strings.write_string(&out, Expand1(&next, active if has_active && index == w.active else all))
    }
    return strings.to_string(out), true
}

@(private)
WindowFlags :: proc(ctx: FormatContext) -> string {
    s: ^Session = ctx.session
    if s == nil || ctx.window == nil {
        return ""
    }
    mark: string
    if ctx.window == s.current {
        mark = "*"
    } else if s.last_count > 0 && s.last[0] == ctx.window {
        mark = "-"
    }
    if WindowMarked(s.server, ctx.window) {
        mark = strings.concatenate({mark, "M"}, context.temp_allocator)
    }
    return strings.concatenate({AlertFlags(ctx.window), mark, "Z" if ctx.window.zoomed else ""}, context.temp_allocator)
}

// The name of a window: the one it was given, else `automatic-rename-format` for its active pane (by default the program). Temp memory or the window's.
@(private)
WindowName :: proc(w: ^Window) -> string {
    if w.name != "" || w.count == 0 {
        return w.name
    }
    if w.naming {
        return w.panes[w.active].name
    }
    w.naming = true
    defer w.naming = false
    return FormatExpand({window = w, pane = w.active}, OptionText(&w.options, "automatic-rename-format"))
}

// Where `#{option}` looks: the pane of the format, else the active one of the window, else the session.
@(private)
FormatOptions :: proc(ctx: FormatContext, w: ^Window, s: ^Session) -> ^Options {
    if w == nil {
        return &s.options
    }
    if w.count == 0 {
        return &w.options
    }
    return PaneOptions(w, w.panes[ctx.pane if ctx.pane >= 0 && ctx.pane < w.count else w.active])
}

// The value of a variable (`ok` false: there is none by that name). Options are variables too (`#{base-index}`, `#{@user}`).
FormatFind :: proc(ctx: FormatContext, name: string) -> (value: string, ok: bool) {
    s: ^Session = ctx.session
    w: ^Window = ctx.window
    if w == nil && s != nil {
        w = s.current
    }
    if s != nil && s.server != nil && strings.has_prefix(name, "hook") {
        if hook, found := HookVariable(s.server.hook, name); found {
            return hook, true
        }
    }
    if s != nil && s.server != nil && s.server.listing_buffer > 0 && strings.has_prefix(name, "buffer_") {
        sv: ^Server = s.server
        at: int = sv.listing_buffer - 1
        switch name {
        case "buffer_name":
            return BufferName(sv, at), true
        case "buffer_size":
            return fmt.tprintf("%d", len(sv.buffers[at])), true
        case "buffer_sample":
            return BufferSample(sv.buffers[at]), true
        case "buffer_created":
            return fmt.tprintf("%d", sv.buffer_times[at]), true
        }
    }
    pane: int = ctx.pane
    if w != nil && (pane < 0 || pane >= w.count) {
        pane = w.active
    }
    p: ^Pane
    if w != nil && w.count > 0 {
        p = w.panes[pane]
    }
    switch name {
    case "version":
        return "3.6", true
    case "host":
        return HostName(), true
    case "host_short":
        host: string = HostName()
        dot: int = strings.index_byte(host, '.')
        return host[:dot] if dot >= 0 else host, true
    case "start_time":
        server: ^Server = s.server if s != nil else nil
        return fmt.tprintf("%d", server.started) if server != nil else "", true
    case "uid":
        return UserIdText(UserSelf()), true
    case "user":
        return UserGroupName(UserSelf(), false), true
    case "socket_path":
        return s.server.socket_path if s != nil && s.server != nil else "", true
    case "client_uid", "client_user", "client_readonly", "client_flags":
        // the client being listed, else the one being served; none: empty, as tmux
        server: ^Server = s.server if s != nil else nil
        slot: int = -1
        if server != nil {
            slot = server.listing_client - 1 if server.listing_client > 0 else server.client_seen - 1
        }
        if slot < 0 {
            return "", true
        }
        who: ClientWho = server.client_who[slot]
        switch name {
        case "client_uid":
            return UserIdText(who.user) if who.user.length > 0 else "", true
        case "client_user":
            return UserGroupName(who.user, false) if who.user.length > 0 else "", true
        case "client_readonly":
            return Flag(who.read_only), true
        case:
            return ClientFlagsText(who), true
        }
    }
    if s != nil {
        switch name {
        case "session_name":
            return s.name if s.name != "" else fmt.tprintf("%d", s.id), true
        case "session_path":
            return s.folder, true
        case "session_id":
            return fmt.tprintf("$%d", s.id), true
        case "session_created":
            return fmt.tprintf("%d", s.created), true
        case "session_windows":
            return fmt.tprintf("%d", s.count), true
        case "session_attached":
            attached: int
            for home in s.server.client_homes {
                attached += 1 if home == s else 0
            }
            return fmt.tprintf("%d", attached), true
        case "session_alerts":                           // `2#!~`: the windows with a flag, by number
            out: strings.Builder = strings.builder_make(context.temp_allocator)
            for window in s.windows[:s.count] {
                if window.alerts == {} {
                    continue
                }
                if strings.builder_len(out) > 0 {
                    strings.write_byte(&out, ',')
                }
                fmt.sbprintf(&out, "%d%s%s%s", WindowNumber(s, window), "#" if .ACTIVITY in window.alerts else "", "!" if .BELL in window.alerts else "",
                    "~" if .SILENCE in window.alerts else "")
            }
            return strings.to_string(out), true
        case "session_grouped":
            return Flag(s.group != nil), true
        case "session_group", "session_group_size", "session_group_list", "session_group_attached", "session_group_many_attached":
            return FormatGroup(s, name)
        case "session_many_attached", "session_marked", "session_alert":
            return "0", true
        }
    }
    if w != nil {
        switch name {
        case "window_index":
            return fmt.tprintf("%d", WindowNumber(s, w)), true
        case "window_id":
            return fmt.tprintf("@%d", w.id), true
        case "window_name":
            return WindowName(w), true
        case "window_active":
            return Flag(s != nil && w == s.current), true
        case "window_last_flag":
            return Flag(s != nil && s.last_count > 0 && s.last[0] == w), true
        case "window_start_flag":
            return Flag(s != nil && s.count > 0 && s.windows[0] == w), true
        case "window_end_flag":
            return Flag(s != nil && s.count > 0 && s.windows[s.count - 1] == w), true
        // the size of the tree: a window made smaller than its panes need is as big as they need (tmux 3.6 prints that)
        case "window_width":
            return fmt.tprintf("%d", w.layout.cells[w.layout.root].sx), true
        case "window_height":
            return fmt.tprintf("%d", w.layout.cells[w.layout.root].sy), true
        case "window_panes":
            return fmt.tprintf("%d", w.count), true
        case "window_layout":
            return LayoutDump(&w.layout), true
        case "window_visible_layout":
            return WindowVisibleLayout(w), true
        case "window_zoomed_flag":
            return Flag(w.zoomed), true
        case "window_flags", "window_raw_flags":
            return WindowFlags({s, w, pane}), true
        case "window_marked_flag":
            return Flag(s != nil && WindowMarked(s.server, w)), true
        case "window_bell_flag":
            return Flag(.BELL in w.alerts), true
        case "window_activity_flag":
            return Flag(.ACTIVITY in w.alerts), true
        case "window_silence_flag":
            return Flag(.SILENCE in w.alerts), true
        case "window_bigger":
            return Flag(s != nil && s.server != nil && s.server.client_bigger), true
        case "window_linked":
            return Flag(w.links > 1), true
        case "window_offset_x", "window_offset_y":
            if s == nil || s.server == nil || !s.server.client_bigger {
                return "", true
            }
            return fmt.tprintf("%d", s.server.client_offset[0 if name == "window_offset_x" else 1]), true
        }
    }
    if p != nil {
        rect := WindowRect(w, p)
        base: int = OptionNumber(&w.options, "pane-base-index")
        switch name {
        case "client_name":
            return fmt.tprintf("client-%d", s.server.listing_client - 1) if s != nil && s.server != nil && s.server.listing_client > 0 else "", true
        case "client_key_table":
            return string(s.server.client_table[:s.server.client_table_length]) if s != nil && s.server != nil else "", true
        case "client_prefix":
            return Flag(s != nil && s.server != nil && s.server.client_prefix), true
        case "client_width":
            size: [2]int = s.server.client_size if s != nil && s.server != nil else {}
            return fmt.tprintf("%d", size.x if size.x > 0 else s.columns) if s != nil else "", true
        case "client_height":
            size: [2]int = s.server.client_size if s != nil && s.server != nil else {}
            return fmt.tprintf("%d", size.y if size.y > 0 else s.rows + StatusRows(s)) if s != nil else "", true
        case "pane_marked_set":
            return Flag(s != nil && s.server.marked != 0), true
        case "pane_marked":
            return Flag(s != nil && s.server.marked == p.id + 1), true
        case "pane_start_path":
            return p.folder, true
        case "pane_current_command":
            return p.name, true
        case "pane_current_path":
            return PaneFolder(p), true
        case "pane_id":
            return fmt.tprintf("%%%d", p.id), true
        case "pane_title":
            title: string = vt_lib.VtTitle(&p.vt)
            return title if title != "" else HostName(), true
        case "pane_in_mode":
            return "1" if p.copy != nil else "0", true
        case "copy_cursor_word":
            if p.copy == nil {
                return "", true
            }
            return CopyCursorWord(p.copy, OptionText(&s.options, "word-separators") if s != nil else ""), true
        case "pane_index":
            return fmt.tprintf("%d", pane + base), true
        case "pane_active":
            return Flag(pane == w.active), true
        case "pane_width":
            return fmt.tprintf("%d", rect.width), true
        case "pane_height":
            return fmt.tprintf("%d", rect.height), true
        case "pane_left":
            return fmt.tprintf("%d", rect.x), true
        case "pane_top":
            return fmt.tprintf("%d", rect.y), true
        case "pane_right":
            return fmt.tprintf("%d", rect.x + rect.width - 1), true
        case "pane_bottom":
            return fmt.tprintf("%d", rect.y + rect.height - 1), true
        case "pane_at_left":
            return Flag(rect.x == 0), true
        case "pane_at_top":
            return Flag(rect.y == (1 if w.layout.status == 1 else 0)), true
        case "pane_at_right":
            return Flag(rect.x + rect.width == w.layout.cells[w.layout.root].sx), true
        case "pane_at_bottom":
            return Flag(rect.y + rect.height == w.layout.cells[w.layout.root].sy - (1 if w.layout.status == 2 else 0)), true
        case "pane_dead":
            return Flag(p.exited), true
        case "pane_dead_status":
            return fmt.tprintf("%d", p.exit_code) if p.exited else "", true
        case "pane_dead_signal":
            return "", true
        case "pane_dead_time":
            return fmt.tprintf("%d", p.dead_time) if p.dead else "", true
        case "pane_pipe":
            return Flag(p.pipe != nil), true
        case "history_size":
            return fmt.tprintf("%d", p.copy.history if p.copy != nil else vt_lib.VtHistoryCount(&p.vt)), true
        case "scroll_position":
            return fmt.tprintf("%d", max(p.copy.history - p.copy.top, 0)) if p.copy != nil else "", true
        case "search_present":
            return Flag(p.copy.marked) if p.copy != nil else "", true
        case "search_timed_out":
            return "0" if p.copy != nil else "", true
        case "search_count":
            return fmt.tprintf("%d", p.copy.found) if p.copy != nil && p.copy.found > 0 else "", true
        case "search_count_partial":
            return "0" if p.copy != nil && p.copy.found > 0 else "", true
        case "history_limit":
            return fmt.tprintf("%d", p.history_lines), true
        case "history_bytes":
            return "0", true                              // tmux counts the bytes of its grid lines: not the same here
        case "pane_synchronized":
            return Flag(OptionNumber(PaneOptions(w, p), "synchronize-panes") != 0), true
        case "pane_input_off":
            return "0", true
        }
    }
    if strings.has_prefix(name, "@") {
        text: string = OptionText(FormatOptions(ctx, w, s), name) if (w != nil || s != nil) else ""
        return text, text != ""
    }
    if s != nil && OptionFind(name) >= 0 {
        text, found := OptionShow(FormatOptions(ctx, w, s), name)
        // a flag is a number in a format, so that `#{?synchronize-panes,...}` asks it
        if found && OPTION_TABLE[OptionFind(name)].kind == .FLAG {
            return Flag(text == "on"), true
        }
        return text, found
    }
    return "", false
}

@(test)
FormatTest :: proc(t: ^testing.T) {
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
    testing.expect(t, CommandRunText(&c, "new-window -n logs; split-window -h"), c.message)
    ctx: FormatContext = {&s, s.current, -1}
    check :: proc(t: ^testing.T, ctx: FormatContext, template: string, want: string, loc := #caller_location) {
        testing.expect_value(t, FormatExpand(ctx, template), want, loc)
    }
    check(t, ctx, "#{window_index}:#{window_name}", "1:logs")
    check(t, ctx, "#I #W #S", "1 logs 0")
    check(t, ctx, "#{pane_id}.#{pane_index} #{pane_width}x#{pane_height}", "%2.1 39x24")
    check(t, ctx, "#{?window_active,yes,no}", "yes")
    check(t, ctx, "#{?window_zoomed_flag,Z,}-", "-")
    check(t, ctx, "#{?window_zoomed_flag,a,#{?pane_active,b,c}}", "b")
    check(t, ctx, "#{==:#{window_name},logs}", "1")
    check(t, ctx, "#{!=:a,b}#{&&:1,0}#{||:0,1}#{!:0}", "1011")
    check(t, ctx, "#{=3:window_name}|#{=-2:window_name}|#{=/3/...:window_name}", "log|gs|log...")
    check(t, ctx, "#{p6:window_name}|#{p-6:window_name}|", "logs  |  logs|")
    check(t, ctx, "#{n:window_name}#{w:window_name}", "44")
    check(t, ctx, "#{s/o/0/:window_name}", "l0gs")
    check(t, ctx, "#{l:#{window_name}}", "#{window_name}")
    check(t, ctx, "#{m:l*,#{window_name}}", "1")
    check(t, ctx, "#{e|+:3,4}#{e|*:3,4}#{e|/|f|1:7,2}", "712" + "3.5")
    check(t, ctx, "##{x} #, ##", "#{x} , #")
    check(t, ctx, "#{W:#{window_index},[#{window_index}]}", "0[1]")
    check(t, ctx, "#{P:#{pane_id} }", "%1 %2 ")
    check(t, ctx, "#{base-index}#{@nothing}|#{session_windows}", "0|2")
    check(t, ctx, "#[fg=red]#{window_name}#[default]", "#[fg=red]logs#[default]")
    check(t, ctx, "#{unknown_variable}-", "-")
    check(t, ctx, "#{window_flags}", "*")
    check(t, ctx, "#{window_layout}", LayoutDump(&s.current.layout))
}
