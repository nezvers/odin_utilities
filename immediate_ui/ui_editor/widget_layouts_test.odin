#+build !js
package ui_editor

// The layouts of the library's widgets in a project: copied, run from the source, given to all widgets of a kind.

import "core:fmt"
import "core:strings"
import "core:testing"
import ui ".."
import example "example"

WIDGET_EXAMPLE :: #load("example/widgets.odin", string)

// A copy of each layout of the library does what the compiled one does, with every sample turned on and off
@(test)
test_a_copy_of_every_widget_layout_is_shown_the_same :: proc(t: ^testing.T) {
    for entry, kind in WIDGETS {
        project: Project
        defer ProjectFree(&project)
        history: History
        defer HistoryFree(&history)
        document: ^Document = ProjectAdd(&project, "login.odin", EXAMPLE)
        testing.expect_value(t, WidgetLayoutCopy(&project, document, &history, kind, "CopyLayout"), StructureError.NONE)
        testing.expect(t, sourceHolds(document.source, fmt.tprintf("CopyLayout :: proc(ctx: ^ui.Context, s: ^ui.%v) {{\n    if ui.UiWidget(ctx, &s.widget, s.box) {{", entry.state)), document.source)
        testing.expect(t, sourceHolds(document.source, fmt.tprintf("    parts.layouts.%s = CopyLayout\n", entry.field)))
        for problem in ProblemsFind(&project) { testing.expectf(t, false, "%s: %s", entry.library, problem.text) }
        interpreter: Interpreter
        testing.expect(t, InterpreterInit(&interpreter, &project, "CopyLayout"))
        defer InterpreterFree(&interpreter)
        compiled, interpreted: ^ExampleBench = exampleBenchMake(), exampleBenchMake()
        defer { free(compiled); free(interpreted) }
        same :: proc(t: ^testing.T, interpreter: ^Interpreter, kind: WidgetKind, compiled: ^ExampleBench, interpreted: ^ExampleBench) {
            for _ in 0 ..< 2 {
                ui.UiBegin(&compiled.ctx, {}, 1.0 / 60, {400, 300}, &compiled.style)
                if ui.UiColumn(&compiled.ctx, {size = {ui.Grow(), ui.Grow()}, padding = ui.PaddingAll(24), exact = true}) { WIDGETS[kind].preview(interpreter, &compiled.ctx) }
                ui.UiEnd(&compiled.ctx)
                ui.UiBegin(&interpreted.ctx, {}, 1.0 / 60, {400, 300}, &interpreted.style)
                InterpreterRun(interpreter, &interpreted.ctx)
                ui.UiEnd(&interpreted.ctx)
            }
            expectSame(t, &compiled.ctx, &interpreted.ctx)
            testing.expect_value(t, interpreter.problem, "")
        }
        same(t, &interpreter, kind, compiled, interpreted)
        testing.expect(t, len(interpreter.state) > 0)
        flags: [dynamic]string = make([dynamic]string, context.temp_allocator)
        for path, value in interpreter.state { if _, is_flag := value.(bool); is_flag { append(&flags, path) } }
        for path in flags {
            StateSet(&interpreter, path, !interpreter.state[path].(bool))
            same(t, &interpreter, kind, compiled, interpreted)
        }
        // the box of the widget is an element of the layout that is looked at
        box: int = document.nodes[LayoutFind(document, "CopyLayout").root].first_child
        shown: bool
        for ref in interpreter.element_nodes { shown ||= ref.document == document && ref.node == box }
        testing.expectf(t, shown, "%s: its box is not on the canvas", entry.library)
        for Undo(document, &history) {}
        testing.expect(t, document.source == EXAMPLE, "undo gives the bytes back")
    }
}

// The program and the editor with a check box that is a switch: in the layout that uses it, and with clicks on it
@(test)
test_a_widget_with_a_layout_of_the_project_is_shown_and_used_the_same :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    ProjectAdd(&project, "settings.odin", SETTINGS)
    ProjectAdd(&project, "theme.odin", THEMES)
    ProjectAdd(&project, "widgets.odin", WIDGET_EXAMPLE)
    interpreter: Interpreter
    testing.expect(t, InterpreterInit(&interpreter, &project, "SettingsLayout"))
    defer InterpreterFree(&interpreter)
    compiled, interpreted: ^ExampleBench = exampleBenchMake(), exampleBenchMake()
    defer { free(compiled); free(interpreted) }
    example.SharedStyles(&compiled.style.parts)
    pages, qualities: []string = {"Pages 1", "Pages 2", "Pages 3"}, {"Qualities 1", "Qualities 2", "Qualities 3"}
    SampleMake(&interpreter)
    for text, i in pages { StateSet(&interpreter, elementPath("pages", i), text) }
    for text, i in qualities { StateSet(&interpreter, elementPath("qualities", i), text) }
    program: example.SettingsState = {pages = pages, qualities = qualities}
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
        rect, _ := ui.UiElementRect(&compiled.ctx, ui.UiIdPath("page", "dark"))
        point = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
    }
    testing.expect(t, program.dark)
    dark, _ := interpreter.state["dark"].(bool)
    testing.expect(t, dark)
    testing.expect(t, interpreted.style.parts.layouts == {}, "the procs of the interpreter stay in it")
    // its parts are of the call here: the label can be styled there, the track has a style of its own that is changed in the layout of the switch
    document: ^Document = interpreter.document
    toggle: int = NodePath(document, LayoutFind(document, "SettingsLayout"), "page", "dark")
    labels, apart: int
    for ref, i in interpreter.element_nodes {
        if ref.node != toggle || ref.document != document { continue }
        part, ok := PartOf(&interpreter, &interpreted.ctx, i)
        if !ok { apart += 1 } else if part.path == "label" && part.shared == "toggle" { labels += 1 }
    }
    testing.expect_value(t, labels, 1)
    testing.expect_value(t, apart, 3)
}

@(test)
test_a_kind_gets_another_layout_and_the_built_in_one_again :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    history: History
    defer HistoryFree(&history)
    document: ^Document = ProjectAdd(&project, "widgets.odin", WIDGET_EXAMPLE)
    // a copy of what is there now: its name, its comments, its styles
    testing.expect_value(t, WidgetLayoutCopy(&project, document, &history, .TOGGLE, "OtherLayout"), StructureError.NONE)
    testing.expect(t, sourceHolds(document.source, "OtherLayout :: proc(ctx: ^ui.Context, s: ^ui.ToggleState) {\n"))
    testing.expect(t, sourceHolds(document.source, "            // the knob is pushed to the right\n"))
    testing.expect(t, sourceHolds(document.source, "parts.layouts.toggle = OtherLayout\n"))
    testing.expect_value(t, strings.count(document.source, "&SWITCH_KNOB"), 2)
    testing.expect_value(t, len(ProblemsFind(&project)), 0)
    testing.expect_value(t, WidgetLayoutSet(&project, document, &history, .TOGGLE, "SwitchLayout"), StructureError.NONE)
    testing.expect(t, sourceHolds(document.source, "parts.layouts.toggle = SwitchLayout\n"))
    testing.expect_value(t, WidgetLayoutSet(&project, document, &history, .TOGGLE, ""), StructureError.NONE)
    testing.expect(t, sourceHolds(document.source, "SharedStyles :: proc(parts: ^ui.PartStyles) {\n}\n"), document.source)
    _, use := WidgetLayoutFind(&project, .TOGGLE)
    testing.expect(t, use == nil)
    // a second kind in the proc that is there
    testing.expect_value(t, WidgetLayoutCopy(&project, document, &history, .BUTTON, "ButtonLayout"), StructureError.NONE)
    testing.expect_value(t, strings.count(document.source, "//ui:shared"), 1)
    testing.expect(t, sourceHolds(document.source, "    parts.layouts.button = ButtonLayout\n}\n"))
    for Undo(document, &history) {}
    testing.expect(t, document.source == WIDGET_EXAMPLE)
}

@(test)
test_a_widget_layout_that_cannot_work_is_a_problem :: proc(t: ^testing.T) {
    HEAD :: "package p\n//ui:shared\nShared :: proc(parts: ^ui.PartStyles) { parts.layouts.button = L }\n//ui:layout\nL :: proc(c: ^ui.Context, s: ^ui.ButtonState) {\n"
    BOX :: "    if ui.UiWidget(c, &s.widget, s.box) {\n"
    cases: [6]struct { source: string, kind: ProblemKind, count: int } = {
        {HEAD + BOX + "        ui.UiText(c, \"a\", s.text)\n    }\n}\n", .SYNTAX, 0},
        {HEAD + "    ui.UiText(c, \"a\", s.text)\n}\n", .WIDGET_LOST, 1},
        {HEAD + BOX + "        ui.UiButton(c, \"a\")\n    }\n}\n", .WIDGET_LOOP, 1},
        {HEAD + BOX + "        ui.UiText(c, \"a\", s.words)\n    }\n}\n", .FIELD_MISSING, 1},
        {"package p\n//ui:shared\nShared :: proc(parts: ^ui.PartStyles) { parts.layouts.button = Gone }\n", .LAYOUT_MISSING, 1},
        {"package p\n//ui:shared\nShared :: proc(parts: ^ui.PartStyles) { parts.layouts.toggle = L }\n//ui:layout\nL :: proc(c: ^ui.Context, s: ^ui.ButtonState) {\n" + BOX + "    }\n}\n", .LAYOUT_MISSING, 1},
    }
    for test in cases {
        project: Project
        defer ProjectFree(&project)
        ProjectAdd(&project, "p.odin", test.source)
        problems: []Problem = ProblemsFind(&project)
        testing.expect_value(t, len(problems), test.count, loc = #location())
        for problem in problems { testing.expect_value(t, problem.kind, test.kind) }
    }
    // one that uses itself ends on the canvas
    project: Project
    defer ProjectFree(&project)
    ProjectAdd(&project, "p.odin", cases[2].source)
    interpreter: Interpreter
    testing.expect(t, InterpreterInit(&interpreter, &project, "L"))
    defer InterpreterFree(&interpreter)
    bench: ^ExampleBench = exampleBenchMake()
    defer free(bench)
    ui.UiBegin(&bench.ctx, {}, 1.0 / 60, {400, 300}, &bench.style)
    InterpreterRun(&interpreter, &bench.ctx)
    ui.UiEnd(&bench.ctx)
    testing.expect_value(t, interpreter.problem, "L calls itself")
}
