#+build !js

package ui_text

import "core:testing"
import ui "../.."

// A measure proc that knows two faces: a text inside of the tag "mono" is twice as wide
@(private = "file")
measureFaces :: proc(ctx: ^ui.Context, text: string, font_size: f32) -> ui.Vec2 {
    width: f32 = f32(len(text)) * font_size * 0.5
    return {width * 2 if ui.UiMeasureHasTag(ctx, "mono") else width, font_size}
}

@(test)
test_a_text_is_measured_with_the_tags_it_is_drawn_with :: proc(t: ^testing.T) {
    Test :: struct {
        storage: ui.Storage(64, 128, 32, 1024),
        ctx: ui.Context,
        style: ui.Style,
        area: [64]u8,
        area_length: int,
    }
    test: ^Test = new(Test)
    defer free(test)
    test.style = {metrics = ui.DEFAULT_METRICS}
    ui.UiInit(&test.ctx, &test.storage, measureFaces)
    test.area_length = copy(test.area[:], "aaaa bbbb cccc dddd")
    for _ in 0 ..< 2 {
        ui.UiBegin(&test.ctx, {mouse_position = {-100, -100}}, 1.0 / 60, {800, 600}, &test.style)
        if ui.UiWindow(&test.ctx, "window", {0, 0}, {ui.Fixed(600), {}}) {
            ui.UiLabel(&test.ctx, "same text")
            if ui.UiTagged(&test.ctx, "mono") { ui.UiLabel(&test.ctx, "same text") }
            ui.UiLabel(&test.ctx, "same text")
            // a wrapped text breaks by the widths of its face: 19 characters are 152 wide in the plain face and 304 in the other
            ui.ElementOpen(&test.ctx, {id = ui.UiId(&test.ctx, "narrow"), layout = {size = {ui.Fixed(200), ui.Fit()}, direction = .TOP_TO_BOTTOM}})
            ui.UiLabel(&test.ctx, "aaaa bbbb cccc dddd##plain", .WORDS)
            if ui.UiTagged(&test.ctx, "mono") { ui.UiLabel(&test.ctx, "aaaa bbbb cccc dddd##wide", .WORDS) }
            ui.ElementClose(&test.ctx)
            if ui.UiTagged(&test.ctx, "mono") { UiTextArea(&test.ctx, "area", test.area[:], &test.area_length, {ui.Fixed(200), ui.Fixed(120)}) }
        }
        ui.UiEnd(&test.ctx)
    }
    widths: [3]f32
    count: int
    plain_lines, wide_lines: int
    for command in ui.UiCommands(&test.ctx) {
        if command.kind != .DRAW || command.info.kind != .LABEL { continue }
        info: ui.DrawInfo = command.info
        if info.text == "same text" && count < 3 {
            widths[count] = info.rect.z
            count += 1
        }
        if info.name == "aaaa bbbb cccc dddd" {
            if ui.DrawInfoHasTag(&info, "mono") { wide_lines += 1 } else { plain_lines += 1 }
        }
    }
    testing.expect_value(t, count, 3)
    testing.expect_value(t, widths[0], 72)
    testing.expect_value(t, widths[1], 144)                     // the tagged one: measured in its face
    testing.expect_value(t, widths[2], 72)                      // and the tags do not stay for the next text (nor in the cache)
    testing.expect_value(t, plain_lines, 1)
    testing.expect(t, wide_lines >= 2, "the same words wrap in the wider face")
    // outside of a measure there are no tags
    testing.expect(t, !ui.UiMeasureHasTag(&test.ctx, "mono"))
    testing.expect_value(t, ui.UiProblems(&test.ctx), ui.Problems{})
}

@(test)
test_code_is_cut_into_spans :: proc(t: ^testing.T) {
    Expected :: struct { text: string, tag: string }
    check :: proc(t: ^testing.T, source: string, expected: []Expected, language: ^HighlightLanguage = nil) {
        spans: [16]TextSpan
        count: int = HighlightCode(source, 0, len(source), spans[:], language)
        testing.expectf(t, count == len(expected), "%q: %d spans, expected %d", source, count, len(expected))
        at: int
        for want, i in expected {
            if i >= count { break }
            testing.expectf(t, source[at:at + spans[i].length] == want.text && spans[i].tag == want.tag, "%q: span %d is %q %q", source, i, source[at:at + spans[i].length], spans[i].tag)
            at += spans[i].length
        }
    }
    check(t, "", {})
    check(t, "main :: proc() {", {{"main :: ", ""}, {"proc", SYNTAX_KEYWORD}, {"() {", ""}})
    check(t, "count: int = 0x1F // a number", {{"count: ", ""}, {"int", SYNTAX_TYPE}, {" = ", ""}, {"0x1F", SYNTAX_NUMBER}, {" ", ""}, {"// a number", SYNTAX_COMMENT}})
    check(t, "x := 1.5e3 + y.z", {{"x := ", ""}, {"1.5e3", SYNTAX_NUMBER}, {" + y.z", ""}})
    check(t, "say(\"a \\\" b // not\", 'c')", {{"say(", ""}, {"\"a \\\" b // not\"", SYNTAX_STRING}, {", ", ""}, {"'c'", SYNTAX_STRING}, {")", ""}})
    check(t, "s := `raw \\` + \"open", {{"s := ", ""}, {"`raw \\`", SYNTAX_STRING}, {" + ", ""}, {"\"open", SYNTAX_STRING}})
    // a word that only starts like a keyword is a name
    check(t, "format if_ready process", {{"format if_ready process", ""}})
    python: HighlightLanguage = {keywords = {"def", "return"}, line_comment = "#"}
    check(t, "def f(): # go", {{"def", SYNTAX_KEYWORD}, {" f(): ", ""}, {"# go", SYNTAX_COMMENT}}, &python)
    check(t, "x // y", {{"x // y", ""}}, &python)
    // a row of a longer text, and room for fewer spans than the row has: the rest is left to the caller
    text: string = "a := 1\nreturn a"
    spans: [2]TextSpan
    testing.expect_value(t, HighlightCode(text, 7, len(text), spans[:], nil), 2)
    testing.expect(t, spans[0] == TextSpan{6, SYNTAX_KEYWORD} && spans[1] == TextSpan{2, ""})
    testing.expect_value(t, HighlightCode("a = 1 + 2 + 3", 0, 13, spans[:], nil), 2)
}

@(test)
test_a_text_area_draws_its_rows_in_spans :: proc(t: ^testing.T) {
    Test :: struct {
        storage: ui.Storage(128, 256, 64, 2048),
        ctx: ui.Context,
        style: ui.Style,
        text: [128]u8,
        length: int,
    }
    test: ^Test = new(Test)
    defer free(test)
    test.style = {metrics = ui.DEFAULT_METRICS}
    ui.UiInit(&test.ctx, &test.storage, measureFaces)
    test.length = copy(test.text[:], "x: int = 42 // answer\nplain line\n\nreturn \"done\"")
    for _ in 0 ..< 2 {
        ui.UiBegin(&test.ctx, {mouse_position = {-100, -100}}, 1.0 / 60, {1200, 600}, &test.style)
        if ui.UiWindow(&test.ctx, "window", {0, 0}, {ui.Fixed(1000), {}}) {
            // in the code face (twice as wide in this test): every span is placed by the widths of that face, not only the first of the area
            if ui.UiTagged(&test.ctx, "mono") { UiTextArea(&test.ctx, "code", test.text[:], &test.length, {ui.Fixed(900), ui.Fixed(200)}, false, false, HighlightCode) }
        }
        ui.UiEnd(&test.ctx)
    }
    testing.expect_value(t, ui.UiProblems(&test.ctx), ui.Problems{})
    find :: proc(ctx: ^ui.Context, text: string) -> (info: ui.DrawInfo, found: bool) {
        for command in ui.UiCommands(ctx) {
            if command.kind == .DRAW && command.info.kind == .LABEL && command.info.text == text { return command.info, true }
        }
        return
    }
    size: f32 = ui.DEFAULT_METRICS.font_size
    name, name_found := find(&test.ctx, "x: ")
    type, type_found := find(&test.ctx, "int")
    number, number_found := find(&test.ctx, "42")
    comment, comment_found := find(&test.ctx, "// answer")
    plain, plain_found := find(&test.ctx, "plain line")
    keyword, keyword_found := find(&test.ctx, "return")
    text, text_found := find(&test.ctx, "\"done\"")
    testing.expect(t, name_found && type_found && number_found && comment_found && plain_found && keyword_found && text_found, "every span is a text")
    testing.expect(t, ui.DrawInfoHasTag(&type, SYNTAX_TYPE) && ui.DrawInfoHasTag(&number, SYNTAX_NUMBER) && ui.DrawInfoHasTag(&comment, SYNTAX_COMMENT) && ui.DrawInfoHasTag(&keyword, SYNTAX_KEYWORD) && ui.DrawInfoHasTag(&text, SYNTAX_STRING))
    testing.expect(t, !ui.DrawInfoHasTag(&name, SYNTAX_TYPE) && !ui.DrawInfoHasTag(&plain, SYNTAX_KEYWORD))
    // a span starts where the text before it ends: a size per letter in this face
    testing.expect_value(t, type.rect.x - name.rect.x, size * 3)
    testing.expect_value(t, number.rect.x - name.rect.x, size * 9)
    testing.expect_value(t, comment.rect.x - name.rect.x, size * 12)
    testing.expect_value(t, text.rect.x - keyword.rect.x, size * 7)
    testing.expect(t, type.rect.y == name.rect.y && plain.rect.y > name.rect.y && keyword.rect.y > plain.rect.y)
}

@(test)
test_comments_and_raw_strings_go_over_rows :: proc(t: ^testing.T) {
    // the rows of a text, each highlighted with the state the one before left
    Row :: struct { text: string, tags: [3]string, pieces: [3]string }
    check :: proc(t: ^testing.T, rows: []Row, language: ^HighlightLanguage = nil) {
        state: u32
        for row, r in rows {
            spans: [8]TextSpan
            count: int = HighlightCode(row.text, 0, len(row.text), spans[:], language, &state)
            at: int
            for i in 0 ..< 3 {
                if row.pieces[i] == "" {
                    testing.expectf(t, count <= i, "row %d %q has %d spans", r, row.text, count)
                    break
                }
                testing.expectf(t, i < count && row.text[at:at + spans[i].length] == row.pieces[i] && spans[i].tag == row.tags[i], "row %d %q: span %d", r, row.text, i)
                if i < count { at += spans[i].length }
            }
        }
        testing.expect_value(t, state, 0)
    }
    check(t, {
        {"a /* one", {"", SYNTAX_COMMENT, ""}, {"a ", "/* one", ""}},
        {"still /* deeper */ in", {SYNTAX_COMMENT, "", ""}, {"still /* deeper */ in", "", ""}},
        {"", {}, {}},
        {"end */ b := 1", {SYNTAX_COMMENT, "", SYNTAX_NUMBER}, {"end */", " b := ", "1"}},
        {"s := `raw", {"", SYNTAX_STRING, ""}, {"s := ", "`raw", ""}},
        {"// not a comment \\", {SYNTAX_STRING, "", ""}, {"// not a comment \\", "", ""}},
        {"end` + 2", {SYNTAX_STRING, "", SYNTAX_NUMBER}, {"end`", " + ", "2"}},
        {"/* a */ /* b */ x", {SYNTAX_COMMENT, "", SYNTAX_COMMENT}, {"/* a */", " ", "/* b */"}},
    })
    // C: the first end closes the comment, a backtick is nothing
    c: HighlightLanguage = {keywords = {"int"}, line_comment = "//", block_open = "/*", block_close = "*/"}
    check(t, {
        {"/* a /* b", {SYNTAX_COMMENT, "", ""}, {"/* a /* b", "", ""}},
        {"c */ int x", {SYNTAX_COMMENT, "", SYNTAX_KEYWORD}, {"c */", " ", "int"}},
        {"` int", {"", SYNTAX_KEYWORD, ""}, {"` ", "int", ""}},
    }, &c)
    // the state is right also when the spans have no room
    state: u32
    none: [1]TextSpan
    HighlightCode("a b 1 2 /* open", 0, 15, none[:], nil, &state)
    testing.expect_value(t, state, 1)
    HighlightCode("x", 0, 1, nil, nil, &state)
    testing.expect_value(t, state, 1)
}

@(test)
test_a_text_area_keeps_the_state_of_its_rows :: proc(t: ^testing.T) {
    Test :: struct {
        storage: ui.Storage(128, 256, 64, 2048),
        ctx: ui.Context,
        style: ui.Style,
        text: [128]u8,
        length: int,
        calls: int,
    }
    test: ^Test = new(Test)
    defer free(test)
    test.style = {metrics = ui.DEFAULT_METRICS}
    ui.UiInit(&test.ctx, &test.storage, measureFaces)
    test.length = copy(test.text[:], "a := 1 /* note\nreturn inside\nend */ return b")
    // a highlighter that counts how often it is asked
    counting :: proc(text: string, row_start: int, row_end: int, spans: []TextSpan, user: rawptr, state: ^u32) -> int {
        (cast(^int)user)^ += 1
        return HighlightCode(text, row_start, row_end, spans, nil, state)
    }
    frame :: proc(test: ^Test) {
        ui.UiBegin(&test.ctx, {mouse_position = {-100, -100}}, 1.0 / 60, {1200, 600}, &test.style)
        if ui.UiWindow(&test.ctx, "window", {0, 0}, {ui.Fixed(1000), {}}) {
            UiTextArea(&test.ctx, "code", test.text[:], &test.length, {ui.Fixed(900), ui.Fixed(200)}, false, false, counting, &test.calls)
        }
        ui.UiEnd(&test.ctx)
    }
    find :: proc(ctx: ^ui.Context, text: string) -> (info: ui.DrawInfo, found: bool) {
        for command in ui.UiCommands(ctx) {
            if command.kind == .DRAW && command.info.kind == .LABEL && command.info.text == text { return command.info, true }
        }
        return
    }
    frame(test)
    frame(test)
    inside, inside_found := find(&test.ctx, "return inside")
    testing.expect(t, inside_found && ui.DrawInfoHasTag(&inside, SYNTAX_COMMENT), "the row inside of the comment is a comment, its keyword too")
    end, end_found := find(&test.ctx, "end */")
    keyword, keyword_found := find(&test.ctx, "return")
    testing.expect(t, end_found && ui.DrawInfoHasTag(&end, SYNTAX_COMMENT) && keyword_found && ui.DrawInfoHasTag(&keyword, SYNTAX_KEYWORD), "after the end of the comment it is code again")
    // while the text is the same a frame only asks for the rows in view (3), the states are kept
    before: int = test.calls
    frame(test)
    testing.expect_value(t, test.calls - before, 3)
    // the text changes: the comment is closed in its first row, the second row is code
    test.length = copy(test.text[:], "a := 1 /* note */\nreturn inside\nend")
    frame(test)
    testing.expect_value(t, test.calls - before, 3 + 6)         // all rows for the states, then the rows in view
    _, inside_found = find(&test.ctx, "return inside")
    testing.expect(t, !inside_found)
    keyword, keyword_found = find(&test.ctx, "return")
    testing.expect(t, keyword_found && ui.DrawInfoHasTag(&keyword, SYNTAX_KEYWORD))
    testing.expect_value(t, ui.UiProblems(&test.ctx), ui.Problems{})
}
