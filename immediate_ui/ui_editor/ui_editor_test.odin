#+build !js
package ui_editor

// The proof of the editor: the example is compiled into this program and also read from its source. Both have to give the same elements and the same draw commands.

import "core:os"
import "core:strings"
import "core:testing"
import ui ".."
import ui_default "../default_style"
import example "example"

EXAMPLE :: #load("example/login.odin", string)

@(private)
ExampleBench :: struct {
    storage: ui.Storage(128, 256, 64, 4096),
    ctx: ui.Context,
    style: ui.Style,
    painter: ui_default.Painter,        // the themes of the sections are in it
}

@(private)
exampleBenchMake :: proc() -> ^ExampleBench {
    bench: ^ExampleBench = new(ExampleBench)
    bench.style = ui_default.StyleMake()
    ui.UiInit(&bench.ctx, &bench.storage, proc(ctx: ^ui.Context, text: string, font_size: f32) -> ui.Vec2 {
        // a strong text is wider: a face that gets lost on the way shows
        return {f32(len(text)) * font_size * (0.6 if ui.UiMeasureHasTag(ctx, "strong") else 0.5), font_size}
    }, &bench.painter)
    bench.painter.theme = ui_default.THEME_DARK
    example.DefaultTheme(&bench.painter.theme, &bench.style.metrics)
    return bench
}

// What the program shows and what the editor shows, for the same state
@(private)
expectSame :: proc(t: ^testing.T, compiled: ^ui.Context, interpreted: ^ui.Context) {
    testing.expect_value(t, interpreted.element_count, compiled.element_count)
    testing.expect_value(t, interpreted.command_count, compiled.command_count)
    testing.expect_value(t, interpreted.problems, compiled.problems)
    for i in 0 ..< min(compiled.element_count, interpreted.element_count) {
        testing.expect_value(t, interpreted.elements[i].rect, compiled.elements[i].rect)
        testing.expect_value(t, interpreted.elements[i].id, compiled.elements[i].id)
    }
    for i in 0 ..< min(compiled.command_count, interpreted.command_count) {
        a, b: ^ui.DrawInfo = &compiled.commands[i].info, &interpreted.commands[i].info
        testing.expect_value(t, b.kind, a.kind)
        testing.expect_value(t, b.rect, a.rect)
        testing.expect_value(t, b.flags, a.flags)
        testing.expect_value(t, b.text, a.text)
        testing.expect_value(t, b.section, a.section)
        theme, metrics := ui_default.SectionTheme(interpreted, b.section)
        wanted_theme, wanted_metrics := ui_default.SectionTheme(compiled, a.section)
        testing.expect(t, theme^ == wanted_theme^ && metrics^ == wanted_metrics^, "the theme of the section is not the one of the program")
        #partial switch a.kind {
        case .PART_BOX, .BUTTON:
            testing.expect_value(t, ui.BoxResolve({cast(^ui.BoxStyle)b.part.own, cast(^ui.BoxStyle)b.part.base}, {}), ui.BoxResolve({cast(^ui.BoxStyle)a.part.own, cast(^ui.BoxStyle)a.part.base}, {}))
        case .PART_TEXT:
            testing.expect_value(t, ui.TextResolve({cast(^ui.TextStyle)b.part.own, cast(^ui.TextStyle)b.part.base}, {}), ui.TextResolve({cast(^ui.TextStyle)a.part.own, cast(^ui.TextStyle)a.part.base}, {}))
        }
    }
}

@(test)
test_the_editor_shows_what_the_program_shows :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    document: ^Document = ProjectAdd(&project, "login.odin", EXAMPLE)
    testing.expect(t, !document.failed)
    interpreter: Interpreter
    testing.expect(t, InterpreterInit(&interpreter, &project, "LoginLayout"))
    defer InterpreterFree(&interpreter)
    compiled, interpreted: ^ExampleBench = exampleBenchMake(), exampleBenchMake()
    defer { free(compiled); free(interpreted) }

    // the hint, then the error, then busy (the button is disabled); the third frame of each presses the button and the fourth lets it go
    clicks: int
    for state in ([]example.LoginState{{title = "Welcome"}, {title = "Try again", failed = true}, {title = "Wait", failed = true, busy = true}}) {
        program: example.LoginState = state
        StateSet(&interpreter, "title", state.title)
        StateSet(&interpreter, "failed", state.failed)
        StateSet(&interpreter, "busy", state.busy)
        point: ui.Vec2
        for step in 0 ..< 5 {
            input: ui.Input = {mouse_position = point, mouse_down = step == 2, mouse_pressed = step == 2, mouse_released = step == 3}
            ui.UiBegin(&compiled.ctx, input, 1.0 / 60, {400, 300}, &compiled.style)
            example.LoginLayout(&compiled.ctx, &program)
            ui.UiEnd(&compiled.ctx)
            ui.UiBegin(&interpreted.ctx, input, 1.0 / 60, {400, 300}, &interpreted.style)
            InterpreterRun(&interpreter, &interpreted.ctx)
            ui.UiEnd(&interpreted.ctx)
            expectSame(t, &compiled.ctx, &interpreted.ctx)
            testing.expect_value(t, interpreter.problem, "")
            login, _ := interpreter.state["login"].(bool)
            testing.expect_value(t, login, program.login)
            if login { clicks += 1 }
            rect, found := ui.UiElementRect(&compiled.ctx, ui.UiIdPath("card", "actions", "login"))
            testing.expect(t, found)
            point = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
        }
    }
    testing.expect_value(t, clicks, 2)          // not while it is busy
}

// Is a text (lines ended by \n) in a source, whose lines end as they did in the file: git gives the example out with \r\n on Windows? An edit never mixes the two.
@(private)
sourceHolds :: proc(source: string, wanted: string) -> bool {
    windows: int = strings.count(source, "\r\n")
    if windows != 0 && windows != strings.count(source, "\n") { return false }
    plain, _ := strings.remove_all(source, "\r", context.temp_allocator)
    return strings.contains(plain, wanted)
}

SETTINGS :: #load("example/settings.odin", string)
THEMES :: #load("example/theme.odin", string)

@(test)
test_lists_nested_layouts_and_widgets_with_a_value_are_shown_the_same :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    ProjectAdd(&project, "settings.odin", SETTINGS)
    ProjectAdd(&project, "theme.odin", THEMES)
    interpreter: Interpreter
    testing.expect(t, InterpreterInit(&interpreter, &project, "SettingsLayout"))
    defer InterpreterFree(&interpreter)
    compiled, interpreted: ^ExampleBench = exampleBenchMake(), exampleBenchMake()
    defer { free(compiled); free(interpreted) }
    tracks: [2]example.Track = {{name = "Drums", volume = 0.25}, {name = "Bass", mute = true, volume = 0.75}}
    program: example.SettingsState = {pages = {"General", "Mixer"}, qualities = {"Low", "High"}, dark = true, mixer = {master = 0.5, tracks = tracks[:]}}
    texts :: proc(interpreter: ^Interpreter, path: string, list: []string) {
        StateSet(interpreter, path, SampleList{len(list)})
        for text, i in list { StateSet(interpreter, elementPath(path, i), text) }
    }
    texts(&interpreter, "pages", program.pages)
    texts(&interpreter, "qualities", program.qualities)
    StateSet(&interpreter, "dark", true)
    StateSet(&interpreter, "mixer.tracks", SampleList{2})
    for track, i in tracks {
        place: string = elementPath("mixer.tracks", i)
        StateSet(&interpreter, join(place, ".name"), track.name)
        StateSet(&interpreter, join(place, ".mute"), track.mute)
        StateSet(&interpreter, join(place, ".volume"), f64(track.volume))
    }
    SampleMake(&interpreter)
    // presses: the toggle, the second tab, the first track's toggle, then a point of the slider
    targets: [4]ui.Id = {ui.UiIdPath("page", "dark"), 0, ui.UiIdPath("page", "track0", "mute"), ui.UiIdPath("page", "master")}
    targets[1] = ui.IdFromIndex(1, ui.UiIdPath("page", "pages"))
    for target in targets {
        point: ui.Vec2
        for step in 0 ..< 6 {
            input: ui.Input = {mouse_position = point, mouse_down = step == 3, mouse_pressed = step == 3, mouse_released = step == 4}
            ui.UiBegin(&compiled.ctx, input, 0.2, {400, 300}, &compiled.style)
            example.SettingsLayout(&compiled.ctx, &program)
            ui.UiEnd(&compiled.ctx)
            ui.UiBegin(&interpreted.ctx, input, 0.2, {400, 300}, &interpreted.style)
            InterpreterRun(&interpreter, &interpreted.ctx)
            ui.UiEnd(&interpreted.ctx)
            expectSame(t, &compiled.ctx, &interpreted.ctx)
            testing.expect_value(t, interpreter.problem, "")
            if rect, found := ui.UiElementRect(&compiled.ctx, target); found { point = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5} }
        }
    }
    testing.expect_value(t, program.dark, false)
    testing.expect_value(t, program.page, 1)
    testing.expect_value(t, tracks[0].mute, true)
    testing.expect_value(t, compiled.ctx.section_count, 1)
    testing.expect_value(t, compiled.painter.sections[0].theme.max_radius, 2)
    page, _ := interpreter.state["page"].(f64)
    testing.expect_value(t, int(page), program.page)
    mute, _ := interpreter.state["mixer.tracks[0].mute"].(bool)
    testing.expect_value(t, mute, tracks[0].mute)
}

PAGE :: #load("example/page.odin", string)

// A page of the web: margins that are auto, cards that wrap and a foot that is spread, in a narrow window and in one that is wider than the page
@(test)
test_a_page_is_shown_the_same_at_every_width :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    ProjectAdd(&project, "page.odin", PAGE)
    interpreter: Interpreter
    testing.expect(t, InterpreterInit(&interpreter, &project, "PageLayout"))
    defer InterpreterFree(&interpreter)
    compiled, interpreted: ^ExampleBench = exampleBenchMake(), exampleBenchMake()
    defer { free(compiled); free(interpreted) }
    cards: [3]example.Card = {{"Fast", "No hidden work, and nothing that a page has to wait for"}, {"Small", "One folder"}, {"Free", "Take it"}}
    program: example.PageState = {name = "Library", about = "Everything a small page needs, in one place and without a word too many", cards = cards[:]}
    StateSet(&interpreter, "about", program.about)
    StateSet(&interpreter, "name", program.name)
    StateSet(&interpreter, "cards", SampleList{len(cards)})
    for card, i in cards {
        StateSet(&interpreter, join(elementPath("cards", i), ".title"), card.title)
        StateSet(&interpreter, join(elementPath("cards", i), ".words"), card.words)
    }
    SampleMake(&interpreter)
    // one, two and three cards in a line; the last window is wider than the page
    for wanted in ([]struct { width: f32, lines: int, left: f32 }{{260, 3, 0}, {400, 2, 0}, {1000, 1, 220}}) {
        ui.UiBegin(&compiled.ctx, {}, 0.2, {wanted.width, 500}, &compiled.style)
        example.PageLayout(&compiled.ctx, &program)
        ui.UiEnd(&compiled.ctx)
        ui.UiBegin(&interpreted.ctx, {}, 0.2, {wanted.width, 500}, &interpreted.style)
        InterpreterRun(&interpreter, &interpreted.ctx)
        ui.UiEnd(&interpreted.ctx)
        expectSame(t, &compiled.ctx, &interpreted.ctx)
        testing.expect_value(t, interpreter.problem, "")
        site, _ := ui.UiElementRect(&compiled.ctx, ui.UiIdPath("site"))
        testing.expect_value(t, site.x, wanted.left)
        lines: int
        last: f32 = -1
        for name in ([]string{"card0", "card1", "card2"}) {
            rect, _ := ui.UiElementRect(&compiled.ctx, ui.UiIdPath("site", "cards", name))
            if rect.y > last { lines += 1 }
            last = rect.y
        }
        testing.expect_value(t, lines, wanted.lines)
        if lines == 2 {
            long, _ := ui.UiElementRect(&compiled.ctx, ui.UiIdPath("site", "cards", "card0"))
            short, _ := ui.UiElementRect(&compiled.ctx, ui.UiIdPath("site", "cards", "card1"))
            alone, _ := ui.UiElementRect(&compiled.ctx, ui.UiIdPath("site", "cards", "card2"))
            testing.expect(t, long.w == short.w && alone.w < long.w, "the cards of a line are as high as the highest")
        }
        foot, _ := ui.UiElementRect(&compiled.ctx, ui.UiIdPath("site", "foot"))
        testing.expect_value(t, foot.y + foot.w, 500 - 14)
        links, _ := ui.UiElementRect(&compiled.ctx, ui.UiIdPath("site", "head", "links"))
        testing.expect_value(t, links.x + links.z, site.x + site.z - 14)
    }
}

@(private = "file")
join :: proc(a: string, b: string) -> string { return strings.concatenate({a, b}, context.temp_allocator) }

@(test)
test_a_label_inside_of_a_button_is_an_element_of_its_own :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    document: ^Document = ProjectAdd(&project, "login.odin", EXAMPLE)
    interpreter: Interpreter
    InterpreterInit(&interpreter, &project, "LoginLayout")
    defer InterpreterFree(&interpreter)
    StateSet(&interpreter, "title", "Welcome")
    bench: ^ExampleBench = exampleBenchMake()
    defer free(bench)
    ui.UiBegin(&bench.ctx, {}, 1.0 / 60, {400, 300}, &bench.style)
    InterpreterRun(&interpreter, &bench.ctx)
    ui.UiEnd(&bench.ctx)
    login: int = NodePath(document, LayoutFind(document, "LoginLayout"), "card", "actions", "login")
    testing.expect(t, login != NODE_NONE)
    boxes, labels: int
    for node, i in interpreter.element_nodes {
        if node.node != login { continue }
        element: ^ui.Element = &bench.ctx.elements[i]
        if element.is_text {
            labels += 1
            testing.expect(t, element.rect.z < 120, "the label is smaller than the box it is in")
        } else {
            boxes += 1
            testing.expect_value(t, element.rect.z, 120)
        }
    }
    testing.expect_value(t, boxes, 1)
    testing.expect_value(t, labels, 1)
}

@(test)
test_an_edit_changes_only_its_bytes_and_undo_brings_them_back :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    document: ^Document = ProjectAdd(&project, "login.odin", EXAMPLE)
    history: History
    defer HistoryFree(&history)
    interpreter: Interpreter
    defer InterpreterFree(&interpreter)
    StateSet(&interpreter, "title", "Welcome")
    bench: ^ExampleBench = exampleBenchMake()
    defer free(bench)
    show :: proc(bench: ^ExampleBench, interpreter: ^Interpreter, project: ^Project) -> (login: ui.Rect, cancel: ui.Rect) {
        InterpreterInit(interpreter, project, "LoginLayout")
        ui.UiBegin(&bench.ctx, {}, 1.0 / 60, {400, 300}, &bench.style)
        InterpreterRun(interpreter, &bench.ctx)
        ui.UiEnd(&bench.ctx)
        login, _ = ui.UiElementRect(&bench.ctx, ui.UiIdPath("card", "actions", "login"))
        cancel, _ = ui.UiElementRect(&bench.ctx, ui.UiIdPath("card", "actions", "cancel"))
        return
    }
    login, cancel := show(bench, &interpreter, &project)
    testing.expect(t, cancel.x > login.x && cancel.y == login.y, "side by side")

    // a value that is there: horizontal to vertical
    testing.expect(t, StyleSet(document, &history, "ACTIONS", "direction", ".VERTICAL"))
    login, cancel = show(bench, &interpreter, &project)
    testing.expect(t, cancel.x == login.x && cancel.y > login.y, "one under the other")
    // a value that was inherited: added to the literal on one line, then to one with a line for each field (its comment stays)
    testing.expect(t, StyleSet(document, &history, "ACTIONS", "align_x", ".RIGHT"))
    _, cancel = show(bench, &interpreter, &project)
    login, _ = show(bench, &interpreter, &project)
    testing.expect_value(t, cancel.x + cancel.z, login.x + login.z)
    testing.expect(t, StyleSet(document, &history, "LOGIN", "icon.size", "12"))
    testing.expect(t, StyleSet(document, &history, "CARD", "gap", "20"))
    testing.expect(t, StyleReset(document, &history, "CARD", "shadow"))
    testing.expect(t, StyleReset(document, &history, "LOGIN", "box.wash"))
    testing.expect(t, !StyleReset(document, &history, "LOGIN", "box.gap"), "it was not set")
    expected: string = "    box = {fill = {role = .ACCENT}, width = {kind = .FIXED, min = 120, max = 120}},      // wider than its text\n    label = {ink = {role = .ACCENT_TEXT}},\n    icon = {size = 12},\n}"
    testing.expect(t, sourceHolds(document.source, expected), document.source)
    // an edit that breaks the source is refused
    before: int = len(document.source)
    testing.expect(t, !StyleSet(document, &history, "CARD", "gap", "}{"))
    testing.expect_value(t, len(document.source), before)
    for Undo(document, &history) {}
    testing.expect(t, document.source == EXAMPLE, "undo gives the bytes back")
    for Redo(document, &history) {}
    testing.expect(t, sourceHolds(document.source, expected))
}

@(test)
test_code_that_is_not_understood_is_locked :: proc(t: ^testing.T) {
    source: string = "package p\n//ui:layout\nL :: proc(c: ^ui.Context, s: ^S) {\n    count += 1\n    ui.UiText(c, \"a\", \"b\")\n    if compute() { ui.UiText(c, \"x\", \"y\") }\n}\nNot :: proc() {}\n"
    document: Document
    testing.expect(t, DocumentRead(&document, "p.odin", source))
    defer DocumentFree(&document)
    testing.expect_value(t, len(document.layouts), 1)
    kinds: [3]NodeKind
    count: int
    for child := document.nodes[document.layouts[0].root].first_child; child != NODE_NONE; child = document.nodes[child].next {
        kinds[count] = document.nodes[child].kind
        count += 1
    }
    testing.expect_value(t, count, 3)
    testing.expect_value(t, kinds, [3]NodeKind{.LOCKED, .WIDGET, .LOCKED})
    testing.expect_value(t, SpanText(&document, document.nodes[document.nodes[document.layouts[0].root].first_child].span), "count += 1")
}

@(test)
test_the_files_of_a_folder_are_read_in_the_order_of_their_names :: proc(t: ^testing.T) {
    entries: [6]os.File_Info = {{name = "theme.odin"}, {name = "a_b.odin"}, {name = "Login.odin"}, {name = "ab.odin"}, {name = "login.odin"}, {name = "login"}}
    entriesSort(entries[:])
    for name, i in ([6]string{"ab.odin", "a_b.odin", "login", "Login.odin", "login.odin", "theme.odin"}) {
        testing.expect_value(t, entries[i].name, name)
    }
}
