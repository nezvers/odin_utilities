package widgets

import "core:strconv"
import "core:strings"
import "core:fmt"
import "core:testing"
import "core:unicode/utf8"
import tui ".."

// Read only source code: a line number gutter, the current line, a small highlighter and diff coloring. The text is a string of the caller and is
// never copied or split: lines are found by walking it (`CodeLines`), so a frame costs the length of the text up to the last visible line plus
// one pass for the longest line. Nothing allocates.

CODE_SCROLL_STEP :: 4                                    // columns one Left or Right moves
CODE_WHEEL_STEP :: 3
CODE_LINE_MAX :: 1024                                    // bytes of one line the highlighter marks; the rest of a longer line stays plain

// A language of the highlighter is plain data, so adding one is filling in a struct.
Language :: struct {
    name: string,
    keywords: []string,
    types: []string,                                     // built-in types and constants, in theme.code_type
    line_comment: string,                                // "//", "#"; "" for none
    block_comment: [2]string,                            // {"/*", "*/"}; {} for none
    quotes: string,                                      // the characters that open (and close) a string
    escape: u8,                                          // escapes a quote inside a string ('\\'), 0 for none
}

CodeState :: struct {
    line: int,                                           // the current line (0 based), highlighted
    offset: int,                                         // first line shown
    scroll_x: int,                                       // cells scrolled to the right
}

CodeOptions :: struct {
    name: string,                                        // what a screen reader calls the view (the file name); "" is "Code"
    language: ^Language,                                 // nil: no highlighting
    diff: bool,                                          // the text is a unified diff: + and - lines are colored, @@ in accent
    no_line_numbers: bool,
    first_number: int,                                   // the number of the first line (0: 1)
    tab_width: int,                                      // 0: 4
    scrollbar: bool,                                     // when the lines do not fit
}

// What a byte of a line is, for coloring.
CodeToken :: enum u8 {
    PLAIN,
    KEYWORD,
    TYPE,
    STRING,
    NUMBER,
    COMMENT,
    DIFF_ADD,
    DIFF_REMOVE,
    DIFF_HUNK,
    DIFF_HEADER,
}

// Walks the lines of a text without cutting it. A final newline does not start an empty line, a text without any newline is one line (an empty
// text is one empty line); "\r\n" ends a line like "\n".
CodeLines :: struct {
    rest: string,
    started: bool,
    done: bool,
}

CodeLinesBegin :: proc(code: string) -> CodeLines {
    return CodeLines{rest = code}
}

CodeNextLine :: proc(it: ^CodeLines) -> (line: string, ok: bool) {
    if it.done {
        return
    }
    newline: int = strings.index_byte(it.rest, '\n')
    if newline < 0 {
        it.done = true
        if it.rest == "" && it.started {
            return
        }
        it.started = true
        return strings.trim_suffix(it.rest, "\r"), true
    }
    it.started = true
    line = it.rest[:newline]
    it.rest = it.rest[newline + 1:]
    return strings.trim_suffix(line, "\r"), true
}

// The number of lines `CodeNextLine` gives for `code`: to set `CodeState.line` or to size a scroll.
CodeLineCount :: proc(code: string) -> int {
    count: int = strings.count(code, "\n") + 1
    if strings.has_suffix(code, "\n") {
        count -= 1
    }
    return max(count, 1)
}

// Source code with a gutter of line numbers, the current line marked and a simple highlighter (keywords, types, strings, comments, numbers).
// Long lines are cut, not wrapped: the view scrolls sideways. While focused: Up Down (k j) move the current line, PageUp PageDown by a page,
// Home End (g G) to the ends, Left Right (h l) scroll sideways. A click focuses it and picks a line, the wheel scrolls (Shift+wheel sideways).
// Returns true when the current line changed.
//
// With `options.diff` the text is a unified diff and lines are colored by their first character instead of by a language.
//
//   CodeView(&ui, inner, source, &state, {language = &LANG_ODIN})
CodeView :: proc(ui: ^Ui, area: tui.Rect, code: string, state: ^CodeState, options: CodeOptions = {}) -> (changed: bool) {
    if area.width <= 0 || area.height <= 0 {
        return false
    }
    count: int = CodeLineCount(code)
    tab: int = options.tab_width if options.tab_width > 0 else 4
    first: int = options.first_number if options.first_number != 0 else 1

    body: tui.Rect = area
    bar: tui.Rect
    if options.scrollbar && count > area.height && body.width > 1 {
        bar, body = tui.TuiRectCutRight(body, 1)
    }
    gutter: tui.Rect
    if !options.no_line_numbers {
        digits: int = max(CodeDigits(first), CodeDigits(first + count - 1))
        gutter, body = tui.TuiRectCutLeft(body, min(digits + 1, max(body.width - 1, 0)))
    }
    height: int = body.height
    longest: int
    widths: CodeLines = CodeLinesBegin(code)
    for line in CodeNextLine(&widths) {
        longest = max(longest, CodeLineWidth(line, tab))
    }
    max_x: int = max(longest - body.width, 0)
    old: int = state.line
    state.line = clamp(state.line, 0, count - 1)
    state.offset = clamp(state.offset, 0, max(count - height, 0))
    state.scroll_x = clamp(state.scroll_x, 0, max_x)

    page: int = max(height - 1, 1)
    key_it: EventIter
    for key, index in UiNextKey(ui, state, &key_it) {
        used: bool = true
        #partial switch key.code {
        case .UP:
            state.line -= 1
        case .DOWN:
            state.line += 1
        case .PAGE_UP:
            state.line -= page
        case .PAGE_DOWN:
            state.line += page
        case .HOME:
            state.line = 0
        case .END:
            state.line = count - 1
        case .LEFT:
            state.scroll_x -= CODE_SCROLL_STEP
        case .RIGHT:
            state.scroll_x += CODE_SCROLL_STEP
        case .CHARACTER:
            if key.modifiers - {.SHIFT} != {} {
                used = false
            } else {
                switch key.character {
                case 'k':
                    state.line -= 1
                case 'j':
                    state.line += 1
                case 'g':
                    state.line = 0
                case 'G':
                    state.line = count - 1
                case 'h':
                    state.scroll_x -= CODE_SCROLL_STEP
                case 'l':
                    state.scroll_x += CODE_SCROLL_STEP
                case:
                    used = false
                }
            }
        case:
            used = false
        }
        if used {
            UiConsume(ui, index)
            state.line = clamp(state.line, 0, count - 1)
            // The view follows the current line, as a cursor does.
            if state.line < state.offset {
                state.offset = state.line
            }
            if state.line >= state.offset + height {
                state.offset = state.line - height + 1
            }
            state.offset = clamp(state.offset, 0, max(count - height, 0))
            state.scroll_x = clamp(state.scroll_x, 0, max_x)
        }
    }
    mouse_area: tui.Rect = {area.x, area.y, area.width - bar.width, area.height}
    mouse_it: EventIter
    for mouse, index in UiNextMouse(ui, nil, mouse_area, &mouse_it) {
        #partial switch mouse.kind {
        case .PRESS:
            UiFocus(ui, state)
            row: int = state.offset + mouse.y - body.y
            if mouse.button == .LEFT && mouse.y >= body.y && row < count {
                state.line = row
            }
        case .WHEEL_UP, .WHEEL_DOWN, .WHEEL_LEFT, .WHEEL_RIGHT:
            back: bool = mouse.kind == .WHEEL_UP || mouse.kind == .WHEEL_LEFT
            sideways: bool = mouse.kind == .WHEEL_LEFT || mouse.kind == .WHEEL_RIGHT || .SHIFT in mouse.modifiers
            if sideways {
                step: int = -CODE_SCROLL_STEP if back else CODE_SCROLL_STEP
                state.scroll_x = clamp(state.scroll_x + step, 0, max_x)
            } else {
                step: int = -CODE_WHEEL_STEP if back else CODE_WHEEL_STEP
                state.offset = clamp(state.offset + step, 0, max(count - height, 0))
            }
            UiConsume(ui, index)
        }
    }

    UiAccess(ui, {role = .VIEW, name = options.name if options.name != "" else "Code", value = f32(state.offset) / f32(count - height) if count > height else 0, rect = area, focusable = true, focused = UiFocused(ui, state)})

    // Whether a block comment is open at the start of the first shown line needs the lines before it.
    in_comment: bool
    lines: CodeLines = CodeLinesBegin(code)
    language: ^Language = options.language if !options.diff else nil
    for _ in 0 ..< state.offset {
        line, _ := CodeNextLine(&lines)
        if language != nil && language.block_comment[0] != "" {
            in_comment = CodeHighlight(line, language, in_comment, nil)
        }
    }

    tui.TuiClip(ui.t, mouse_area)                        // the gutter is drawn in it too; CodeDrawLine keeps to the body itself
    kinds: [CODE_LINE_MAX]CodeToken
    for row in state.offset ..< min(state.offset + height, count) {
        line, _ := CodeNextLine(&lines)
        y: int = body.y + row - state.offset
        current: bool = row == state.line
        base: tui.Style = ui.theme.text
        if current {
            base = StylePatch(base, ui.theme.current_line)
            tui.TuiFill(ui.t, {body.x, y, body.width, 1}, ' ', base)
        }
        if gutter.width > 0 {
            CodeDrawNumber(ui, gutter, y, first + row, ui.theme.text if current else ui.theme.line_number)
        }
        used: int = min(len(line), CODE_LINE_MAX)
        for index in 0 ..< used {
            kinds[index] = .PLAIN
        }
        switch {
        case options.diff:
            kind: CodeToken = CodeDiffKind(line)
            for index in 0 ..< used {
                kinds[index] = kind
            }
        case language != nil:
            in_comment = CodeHighlight(line, language, in_comment, kinds[:used])
        }
        CodeDrawLine(ui, body, y, line, kinds[:used], tab, state.scroll_x, base)
    }
    tui.TuiClipEnd(ui.t)

    if bar.width > 0 {
        Scrollbar(ui, bar, count, height, &state.offset)
    }
    return state.line != old
}

@(private)
CodeDigits :: proc(number: int) -> int {
    buffer: [24]u8
    return len(strconv.write_int(buffer[:], i64(number), 10))
}

// The number right aligned in the gutter, cut at its left when it does not fit (one cell stays free to the right).
@(private)
CodeDrawNumber :: proc(ui: ^Ui, gutter: tui.Rect, y: int, number: int, style: tui.Style) {
    buffer: [24]u8
    text: string = strconv.write_int(buffer[:], i64(number), 10)
    width: int = min(len(text), gutter.width - 1)
    if width > 0 {
        TextDraw(ui.t, gutter.x + gutter.width - 1 - width, y, text[len(text) - width:], style)
    }
}

@(private)
CodeDiffKind :: proc(line: string) -> CodeToken {
    switch {
    case strings.has_prefix(line, "+++"), strings.has_prefix(line, "---"):
        return .DIFF_HEADER
    case strings.has_prefix(line, "@@"):
        return .DIFF_HUNK
    case strings.has_prefix(line, "+"):
        return .DIFF_ADD
    case strings.has_prefix(line, "-"):
        return .DIFF_REMOVE
    }
    return .PLAIN
}

@(private)
CodeTokenStyle :: proc(ui: ^Ui, kind: CodeToken, base: tui.Style) -> tui.Style {
    over: tui.Style
    switch kind {
    case .PLAIN:
        return base
    case .KEYWORD:
        over = ui.theme.code_keyword
    case .TYPE:
        over = ui.theme.code_type
    case .STRING:
        over = ui.theme.code_string
    case .NUMBER:
        over = ui.theme.code_number
    case .COMMENT:
        over = ui.theme.code_comment
    case .DIFF_ADD:
        over = ui.theme.diff_add
    case .DIFF_REMOVE:
        over = ui.theme.diff_remove
    case .DIFF_HUNK:
        over = ui.theme.accent
    case .DIFF_HEADER:
        over = ui.theme.title
    }
    return StylePatch(base, over)
}

// One line from column `scroll_x` on, a cluster at a time. A tab fills to the next multiple of `tab`; a wide character cut by either edge is
// left out rather than shown in half.
@(private)
CodeDrawLine :: proc(ui: ^Ui, body: tui.Rect, y: int, line: string, kinds: []CodeToken, tab: int, scroll_x: int, base: tui.Style) {
    column: int
    position: int
    for position < len(line) {
        bytes, width := TextCluster(line[position:])
        at: int = position
        position += bytes
        character, _ := utf8.decode_rune_in_string(line[at:])
        if line[at] == '\t' {
            width = tab - column % tab
            character = ' '
        }
        x: int = column - scroll_x
        column += width
        if x < 0 {
            continue
        }
        if x + width > body.width {
            break
        }
        kind: CodeToken = kinds[at] if at < len(kinds) else .PLAIN
        style: tui.Style = CodeTokenStyle(ui, kind, base)
        if character == ' ' {
            for offset in 0 ..< width {
                tui.TuiPut(ui.t, body.x + x + offset, y, ' ', style)
            }
        } else if width > 0 {
            tui.TuiPutCluster(ui.t, body.x + x, y, line[at:at + bytes], style)
        }
    }
}

// Cells of a line with its tabs expanded.
@(private)
CodeLineWidth :: proc(line: string, tab: int) -> int {
    column: int
    rest: string = line
    for len(rest) > 0 {
        bytes, width := TextCluster(rest)
        column += tab - column % tab if rest[0] == '\t' else width
        rest = rest[bytes:]
    }
    return column
}

// Marks the tokens of one line in `kinds` (it may be shorter than the line: the rest is not marked, nil marks nothing and only follows the
// comments). `in_comment`: a block comment is open at the start of the line. Returns whether one is open at its end.
CodeHighlight :: proc(line: string, language: ^Language, in_comment: bool, kinds: []CodeToken) -> (still_in_comment: bool) {
    mark :: proc(kinds: []CodeToken, from: int, to: int, kind: CodeToken) {
        for index in from ..< min(to, len(kinds)) {
            kinds[index] = kind
        }
    }
    open: string = language.block_comment[0]
    close: string = language.block_comment[1]
    i: int
    if in_comment {
        end: int = strings.index(line, close)
        if end < 0 {
            mark(kinds, 0, len(line), .COMMENT)
            return true
        }
        mark(kinds, 0, end + len(close), .COMMENT)
        i = end + len(close)
    }
    for i < len(line) {
        c: u8 = line[i]
        rest: string = line[i:]
        switch {
        case language.line_comment != "" && strings.has_prefix(rest, language.line_comment):
            mark(kinds, i, len(line), .COMMENT)
            return false
        case open != "" && strings.has_prefix(rest, open):
            end: int = strings.index(line[i + len(open):], close)
            if end < 0 {
                mark(kinds, i, len(line), .COMMENT)
                return true
            }
            to: int = i + len(open) + end + len(close)
            mark(kinds, i, to, .COMMENT)
            i = to
        case strings.index_byte(language.quotes, c) >= 0:
            j: int = i + 1
            for j < len(line) && line[j] != c {
                if language.escape != 0 && line[j] == language.escape {
                    j += 1
                }
                j += 1
            }
            to: int = min(j + 1, len(line))
            mark(kinds, i, to, .STRING)
            i = to
        case CodeIsDigit(c) && (i == 0 || !CodeIsWord(line[i - 1])):
            j: int = i
            for j < len(line) && (CodeIsWord(line[j]) || (line[j] == '.' && j + 1 < len(line) && CodeIsDigit(line[j + 1]))) {
                j += 1
            }
            mark(kinds, i, j, .NUMBER)
            i = j
        case CodeIsWord(c) || (c == '#' && i + 1 < len(line) && CodeIsWord(line[i + 1])):  // the # of C's #include
            j: int = i + 1
            for j < len(line) && CodeIsWord(line[j]) {
                j += 1
            }
            word: string = line[i:j]
            if CodeHasWord(language.keywords, word) {
                mark(kinds, i, j, .KEYWORD)
            } else if CodeHasWord(language.types, word) {
                mark(kinds, i, j, .TYPE)
            }
            i = j
        case:
            i += 1
        }
    }
    return false
}

@(private)
CodeIsDigit :: proc(c: u8) -> bool {
    return c >= '0' && c <= '9'
}

@(private)
CodeIsWord :: proc(c: u8) -> bool {
    return c == '_' || CodeIsDigit(c) || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c >= 0x80
}

@(private)
CodeHasWord :: proc(words: []string, word: string) -> bool {
    for candidate in words {
        if candidate == word {
            return true
        }
    }
    return false
}

// The language a code fence or a file type names ("odin", "py", "js", ...), or nil.
LanguageByName :: proc(name: string) -> ^Language {
    switch name {
    case "odin":
        return &LANG_ODIN
    case "c", "h", "cpp", "c++":
        return &LANG_C
    case "go":
        return &LANG_GO
    case "python", "py":
        return &LANG_PYTHON
    case "javascript", "js", "typescript", "ts":
        return &LANG_JAVASCRIPT
    case "sh", "bash", "shell", "zsh", "console":
        return &LANG_SHELL
    }
    return nil
}

// ---- built in languages ----------------------------------------------------------------------------------------------------------------------------

LANG_ODIN := Language {
    name = "Odin",
    keywords = {"package", "import", "foreign", "proc", "struct", "enum", "union", "bit_set", "bit_field", "map", "matrix", "distinct", "dynamic",
        "if", "else", "when", "for", "in", "not_in", "switch", "case", "break", "continue", "fallthrough", "return", "defer", "or_else", "or_return",
        "or_break", "or_continue", "using", "do", "where", "cast", "transmute", "auto_cast", "context", "size_of", "align_of", "offset_of", "type_of", "typeid_of"},
    types = {"int", "uint", "i8", "i16", "i32", "i64", "i128", "u8", "u16", "u32", "u64", "u128", "uintptr", "f16", "f32", "f64", "bool", "b8", "b16", "b32",
        "b64", "string", "cstring", "rune", "rawptr", "typeid", "any", "complex64", "complex128", "quaternion256", "true", "false", "nil"},
    line_comment = "//",
    block_comment = {"/*", "*/"},
    quotes = "\"'`",
    escape = '\\',
}

LANG_C := Language {
    name = "C",
    keywords = {"if", "else", "for", "while", "do", "switch", "case", "default", "break", "continue", "return", "goto", "sizeof", "typedef", "struct", "union",
        "enum", "static", "extern", "const", "volatile", "inline", "register", "restrict", "auto", "#include", "#define", "#ifdef", "#ifndef", "#endif", "#if",
        "#else", "#pragma"},
    types = {"void", "char", "short", "int", "long", "float", "double", "signed", "unsigned", "bool", "size_t", "ssize_t", "int8_t", "int16_t", "int32_t",
        "int64_t", "uint8_t", "uint16_t", "uint32_t", "uint64_t", "NULL", "true", "false"},
    line_comment = "//",
    block_comment = {"/*", "*/"},
    quotes = "\"'",
    escape = '\\',
}

LANG_GO := Language {
    name = "Go",
    keywords = {"package", "import", "func", "return", "if", "else", "for", "range", "switch", "case", "default", "break", "continue", "fallthrough", "goto",
        "go", "defer", "select", "chan", "map", "struct", "interface", "type", "var", "const"},
    types = {"bool", "string", "int", "int8", "int16", "int32", "int64", "uint", "uint8", "uint16", "uint32", "uint64", "uintptr", "byte", "rune", "float32",
        "float64", "complex64", "complex128", "error", "any", "true", "false", "nil", "iota"},
    line_comment = "//",
    block_comment = {"/*", "*/"},
    quotes = "\"'`",
    escape = '\\',
}

LANG_PYTHON := Language {
    name = "Python",
    keywords = {"def", "class", "return", "if", "elif", "else", "for", "while", "in", "not", "and", "or", "is", "import", "from", "as", "with", "try", "except",
        "finally", "raise", "pass", "break", "continue", "lambda", "yield", "global", "nonlocal", "assert", "del", "async", "await", "match", "case"},
    types = {"int", "float", "str", "bytes", "bool", "list", "dict", "set", "tuple", "object", "None", "True", "False", "self"},
    line_comment = "#",
    quotes = "\"'",
    escape = '\\',
}

LANG_JAVASCRIPT := Language {
    name = "JavaScript",
    keywords = {"function", "return", "if", "else", "for", "while", "do", "switch", "case", "default", "break", "continue", "const", "let", "var", "new",
        "delete", "typeof", "instanceof", "in", "of", "class", "extends", "super", "this", "import", "export", "from", "as", "async", "await", "yield",
        "try", "catch", "finally", "throw", "interface", "type", "enum", "implements"},
    types = {"true", "false", "null", "undefined", "NaN", "Infinity", "number", "string", "boolean", "object", "any", "void", "never", "unknown"},
    line_comment = "//",
    block_comment = {"/*", "*/"},
    quotes = "\"'`",
    escape = '\\',
}

LANG_SHELL := Language {
    name = "Shell",
    keywords = {"if", "then", "else", "elif", "fi", "for", "while", "until", "do", "done", "case", "esac", "in", "function", "return", "local", "export", "set",
        "unset", "shift", "exit", "echo", "cd", "source"},
    types = {"true", "false"},
    line_comment = "#",
    quotes = "\"'",
    escape = '\\',
}

@(test)
CodeViewTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 8)
    defer UiRigDestroy(rig)

    source :: "package main\n\nmain :: proc() {\n    x: int = 42 // answer\n    s := \"hi\"\n}\n"
    state: CodeState
    options: CodeOptions = {language = &LANG_ODIN}
    frame :: proc(rig: ^UiRig, area: tui.Rect, code: string, state: ^CodeState, options: CodeOptions) -> bool {
        UiRigBegin(rig)
        changed: bool = CodeView(&rig.ui, area, code, state, options)
        UiRigEnd(rig)
        return changed
    }

    testing.expect_value(t, CodeLineCount(source), 6)
    testing.expect_value(t, CodeLineCount(""), 1)
    testing.expect_value(t, CodeLineCount("a\n\n"), 2)

    frame(rig, {0, 0, 40, 8}, source, &state, options)
    testing.expect_value(t, UiRigRow(rig, 0), "1 package main")
    testing.expect_value(t, UiRigRow(rig, 3), "4     x: int = 42 // answer")
    testing.expect_value(t, UiRigRow(rig, 6), "")
    // the current line (the first) has its number in the text color and a filled background, others the gutter color
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.fg, THEME_DEFAULT.text.fg)
    testing.expect_value(t, UiRigCell(rig, 0, 1).style.fg, THEME_DEFAULT.line_number.fg)
    testing.expect_value(t, UiRigCell(rig, 20, 0).style.bg, THEME_DEFAULT.current_line.bg)
    testing.expect_value(t, UiRigCell(rig, 20, 1).style.bg, tui.COLOR_DEFAULT)
    // highlighting: keyword, type, number, comment
    testing.expect_value(t, UiRigCell(rig, 2, 0).style.fg, THEME_DEFAULT.code_keyword.fg)   // "package"
    testing.expect_value(t, UiRigCell(rig, 2, 0).style.fg, THEME_DEFAULT.code_keyword.fg)
    testing.expect_value(t, UiRigCell(rig, 10, 3).style.fg, THEME_DEFAULT.code_type.fg)      // "int"
    testing.expect_value(t, UiRigCell(rig, 15, 3).style.fg, THEME_DEFAULT.code_number.fg)    // "42"
    testing.expect_value(t, UiRigCell(rig, 20, 3).style.fg, THEME_DEFAULT.code_comment.fg)   // "// answer"
    testing.expect_value(t, UiRigCell(rig, 12, 4).style.fg, THEME_DEFAULT.code_string.fg)    // "hi"
    testing.expect_value(t, UiRigCell(rig, 6, 3).style.fg, tui.COLOR_DEFAULT)                // plain "x"

    // keys move the current line only with the focus
    UiRigKey(rig, .DOWN)
    testing.expect(t, !frame(rig, {0, 0, 40, 8}, source, &state, options))
    UiFocus(&rig.ui, &state)
    UiRigKey(rig, .DOWN)
    UiRigKey(rig, .CHARACTER, 'j')
    testing.expect(t, frame(rig, {0, 0, 40, 8}, source, &state, options))
    testing.expect_value(t, state.line, 2)
    UiRigKey(rig, .CHARACTER, 'G', {.SHIFT})
    frame(rig, {0, 0, 40, 8}, source, &state, options)
    testing.expect_value(t, state.line, 5)
    UiRigKey(rig, .HOME)
    frame(rig, {0, 0, 40, 8}, source, &state, options)
    testing.expect_value(t, state.line, 0)

    // a click picks the line and focuses the view
    UiFocus(&rig.ui, nil)
    UiRigMouse(rig, .PRESS, 10, 4)
    frame(rig, {0, 0, 40, 8}, source, &state, options)
    testing.expect_value(t, state.line, 4)
    testing.expect(t, UiFocused(&rig.ui, &state))

    // a short area: the view follows the current line, the wheel scrolls without moving it
    state = {}
    short: tui.Rect = {0, 0, 40, 3}
    UiFocus(&rig.ui, &state)
    for _ in 0 ..< 4 {
        UiRigKey(rig, .DOWN)
    }
    frame(rig, short, source, &state, options)
    testing.expect_value(t, state.line, 4)
    testing.expect_value(t, state.offset, 2)
    testing.expect_value(t, UiRigRow(rig, 0), "3 main :: proc() {")
    UiRigMouse(rig, .WHEEL_UP, 5, 1, .NONE)
    frame(rig, short, source, &state, options)
    testing.expect_value(t, state.offset, 0)
    testing.expect_value(t, state.line, 4)

    // sideways scroll with Right, a wide character cut by the left edge is dropped
    state = {}
    wide :: "ab世cd efghij"
    UiFocus(&rig.ui, &state)
    UiRigKey(rig, .RIGHT)
    frame(rig, {0, 0, 8, 2}, wide, &state, {no_line_numbers = true})
    testing.expect_value(t, state.scroll_x, 4)
    testing.expect_value(t, UiRigRow(rig, 0), "cd efghi")
    state.scroll_x = 3
    frame(rig, {0, 0, 8, 2}, wide, &state, {no_line_numbers = true})
    testing.expect_value(t, UiRigRow(rig, 0), " cd efgh")
    state.scroll_x = 0
    frame(rig, {0, 0, 5, 2}, wide, &state, {no_line_numbers = true})
    testing.expect_value(t, UiRigRow(rig, 0), "ab世c")
    frame(rig, {0, 0, 4, 2}, wide, &state, {no_line_numbers = true})
    testing.expect_value(t, UiRigRow(rig, 0), "ab世")

    // a block comment carries over lines, also above the first shown one
    comment :: "/* one\ntwo */ int\nint"
    state = {}
    frame(rig, {0, 0, 40, 4}, comment, &state, {language = &LANG_C, no_line_numbers = true})
    testing.expect_value(t, UiRigCell(rig, 0, 1).style.fg, THEME_DEFAULT.code_comment.fg)
    testing.expect_value(t, UiRigCell(rig, 7, 1).style.fg, THEME_DEFAULT.code_type.fg)
    state = {offset = 1}
    frame(rig, {0, 0, 40, 1}, comment, &state, {language = &LANG_C, no_line_numbers = true})
    testing.expect_value(t, UiRigCell(rig, 1, 0).style.fg, THEME_DEFAULT.code_comment.fg)

    // diff coloring and the first number
    diff :: "--- a\n+++ b\n@@ -1 +1 @@\n-old\n+new\n same"
    state = {}
    frame(rig, {0, 0, 40, 8}, diff, &state, {diff = true, first_number = 10})
    testing.expect_value(t, UiRigRow(rig, 3), "13 -old")
    testing.expect_value(t, UiRigCell(rig, 4, 3).style.fg, THEME_DEFAULT.diff_remove.fg)
    testing.expect_value(t, UiRigCell(rig, 4, 4).style.fg, THEME_DEFAULT.diff_add.fg)
    testing.expect_value(t, UiRigCell(rig, 4, 2).style.fg, THEME_DEFAULT.accent.fg)
    testing.expect_value(t, UiRigCell(rig, 4, 0).style.attrs, THEME_DEFAULT.title.attrs)

    // a scrollbar when the lines do not fit
    state = {}
    frame(rig, {0, 0, 20, 3}, source, &state, {scrollbar = true})
    testing.expect_value(t, UiRigCell(rig, 19, 0).character, '┃')

    // edges: zero size, an empty text, a gutter wider than the area
    testing.expect(t, !frame(rig, {0, 0, 0, 5}, source, &state, options))
    testing.expect(t, !frame(rig, {0, 0, 5, 0}, source, &state, options))
    frame(rig, {0, 0, 10, 3}, "", &state, options)
    testing.expect_value(t, UiRigRow(rig, 0), "1")
    frame(rig, {0, 0, 1, 3}, source, &state, options)
    testing.expect_value(t, UiRigRow(rig, 0), "p")
    testing.expect_value(t, rig.screen.clip_count, 0)

    // lines of a text
    it: CodeLines = CodeLinesBegin("a\r\nb\n")
    first, _ := CodeNextLine(&it)
    second, _ := CodeNextLine(&it)
    _, more := CodeNextLine(&it)
    testing.expect_value(t, first, "a")
    testing.expect_value(t, second, "b")
    testing.expect(t, !more)
    testing.expect(t, LanguageByName("py") == &LANG_PYTHON && LanguageByName("cobol") == nil)
}

@(test)
CodeViewScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        state: CodeState,
        source: [512]u8,
        length: int,
    }
    program: ^Program = new(Program)
    defer free(program)
    for number in 0 ..< 20 {
        program.length += len(fmt.bprintf(program.source[program.length:], "line %d\n", number))
    }
    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        CodeView(ui, {0, 0, 30, 5}, string(program.source[:program.length]), &program.state, {name = "main.odin", scrollbar = true})
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 32, 6)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .VIEW, "main.odin")
            return ok && node.value == 0 && node.focusable && node.rect == tui.Rect{0, 0, 30, 5}
        }, "the code view lists itself at the top"),
        Expect(proc(c: ^ScriptContext) -> bool { return RowHas(c, 0, "line 0") && RowHas(c, 4, "line 4") }, "the first lines are drawn"),
        ClickOn(.VIEW, "main.odin"),
        Key(.END),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, _ := UiAccessFind(c.ui, .VIEW, "main.odin")
            return IsFocused(c, .VIEW, "main.odin") && node.value == 1 && RowHas(c, 4, "line 19")
        }, "End goes to the last line"),
        Key(.HOME),
        Key(.PAGE_DOWN),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, _ := UiAccessFind(c.ui, .VIEW, "main.odin")
            return (cast(^Program)c.data).state.line == 4 && node.value == 0 && RowHas(c, 0, "line 0")
        }, "PageDown moves the current line, the view stays"),
        Scroll(3, 2, 3),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, _ := UiAccessFind(c.ui, .VIEW, "main.odin")
            return node.value > 0 && !RowHas(c, 0, "line 0")
        }, "the wheel scrolls the lines"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        testing.expectf(t, false, "step %d: %s", report.failures[index].step, FailureMessage(&report.failures[index]))
    }
    testing.expect(t, report.ok && report.finished)
}
