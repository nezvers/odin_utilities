#+build !js
package ui_editor

// Conditions and loops that the editor puts around elements, and what they ask and go over.

import ui ".."
import ui_default "../default_style"
import "core:fmt"
import "core:strings"
import "core:testing"

@(private = "file")
FLOW :: `package a
import ui "../.."
Card :: struct { title: string, parts: []string, seen: bool }
// What it shows
State :: struct {
    cards: []Card,
    failed: bool,
    name: [32]u8,
    count: int,
}
//ui:layout
L :: proc(ctx: ^ui.Context, s: ^State) {
    if ui.UiContainer(ctx, "all") {
        // the first one
        ui.UiText(ctx, "a", "A")
        ui.UiButton(ctx, "Press")
        if ui.UiContainer(ctx, "box") {
            ui.UiText(ctx, "b", "B")
        }
    }
}
`

@(private = "file")
Flow :: struct {
    project: Project,
    history: History,
    document: ^Document,
}

@(private = "file")
named :: proc(document: ^Document, name: string) -> int {
    for &node, i in document.nodes { if node.name == name { return i } }
    return NODE_NONE
}

@(private = "file")
kindOf :: proc(document: ^Document, kind: NodeKind) -> int {
    for &node, i in document.nodes { if node.kind == kind { return i } }
    return NODE_NONE
}

@(private = "file")
has :: proc(t: ^testing.T, flow: ^Flow, error: StructureError, wanted: string, loc := #caller_location) {
    testing.expect_value(t, error, StructureError.NONE, loc = loc)
    testing.expect(t, strings.contains(flow.document.source, wanted), flow.document.source, loc = loc)
}

// The layout runs, no name is there twice and nothing is missing
@(private = "file")
runs :: proc(t: ^testing.T, flow: ^Flow, loc := #caller_location) {
    storage: ^ui.Storage(1024, 2048, 256, 16384) = new(ui.Storage(1024, 2048, 256, 16384))
    defer free(storage)
    ctx: ^ui.Context = new(ui.Context)
    defer free(ctx)
    style: ui.Style = ui_default.StyleMake()
    ui.UiInit(ctx, storage, proc(ctx: ^ui.Context, text: string, font_size: f32) -> ui.Vec2 { return {f32(len(text)) * font_size * 0.5, font_size} })
    interpreter: Interpreter
    defer InterpreterFree(&interpreter)
    testing.expect(t, InterpreterInit(&interpreter, &flow.project, "L"), loc = loc)
    SampleMake(&interpreter)
    ui.UiBegin(ctx, {}, 0.016, {800, 600}, &style)
    InterpreterRun(&interpreter, ctx)
    ui.UiEnd(ctx)
    testing.expect_value(t, interpreter.problem, "", loc = loc)
    testing.expect(t, ui.UiProblems(ctx) == {}, fmt.tprint(ui.UiProblems(ctx)), loc = loc)
}

@(private = "file")
back :: proc(t: ^testing.T, flow: ^Flow, steps: int, loc := #caller_location) {
    for _ in 0 ..< steps { Undo(flow.document, &flow.history) }
    testing.expect(t, flow.document.source == FLOW, flow.document.source, loc = loc)
}

@(test)
test_a_condition_is_put_around_elements :: proc(t: ^testing.T) {
    flow: Flow
    defer { HistoryFree(&flow.history); ProjectFree(&flow.project) }
    flow.document = ProjectAdd(&flow.project, "flow.odin", FLOW)
    document: ^Document = flow.document
    has(t, &flow, NodesWrap(document, &flow.history, {named(document, "a"), named(document, "Press")}, "if true {}"), "        if true {\n            // the first one\n            ui.UiText(ctx, \"a\", \"A\")\n            ui.UiButton(ctx, \"Press\")\n        }\n")
    runs(t, &flow)
    branch: int = kindOf(document, .BRANCH)
    has(t, &flow, ConditionSet(document, &flow.history, branch, "!s.failed"), "if !s.failed {")
    has(t, &flow, ConditionSet(document, &flow.history, branch, "s.count > 3 && s.failed"), "if s.count > 3 && s.failed {")
    runs(t, &flow)
    // what the canvas cannot work out, and what is no source, changes nothing
    testing.expect_value(t, ConditionSet(document, &flow.history, branch, "ready(s)"), StructureError.UNKNOWN)
    testing.expect_value(t, ConditionSet(document, &flow.history, branch, "s.count >"), StructureError.SOURCE)
    testing.expect(t, strings.contains(document.source, "if s.count > 3 && s.failed {"))
    back(t, &flow, 3)
    // a new field is named after what it shows, one step
    NodesWrap(document, &flow.history, {named(document, "b")}, "if true {}")
    text, error := conditionField(&flow.project, document, &flow.history, "L", kindOf(document, .BRANCH), NODE_NONE)
    has(t, &flow, error, "    b_shown: bool,\n}")
    testing.expect_value(t, text, "s.b_shown")
    testing.expect(t, strings.contains(document.source, "if s.b_shown {"))
    runs(t, &flow)
    back(t, &flow, 2)
}

@(test)
test_an_else_is_added_to_a_condition :: proc(t: ^testing.T) {
    flow: Flow
    defer { HistoryFree(&flow.history); ProjectFree(&flow.project) }
    flow.document = ProjectAdd(&flow.project, "flow.odin", FLOW)
    document: ^Document = flow.document
    testing.expect_value(t, ElseAdd(&flow.project, document, &flow.history, "L", named(document, "a")), StructureError.NOT_POSSIBLE)
    NodesWrap(document, &flow.history, {named(document, "b")}, "if true {}")
    // from the condition or from what is in it, one step
    has(t, &flow, ElseAdd(&flow.project, document, &flow.history, "L", named(document, "b")), "            if true {\n                ui.UiText(ctx, \"b\", \"B\")\n            } else {\n                ui.UiText(ctx, \"text\", \"Text\")\n            }\n")
    testing.expect_value(t, document.nodes[nodeFrom(document, LayoutFind(document, "L"), flow.history.place)].name, "text")
    runs(t, &flow)
    // only one
    testing.expect_value(t, ElseAdd(&flow.project, document, &flow.history, "L", kindOf(document, .BRANCH)), StructureError.NOT_POSSIBLE)
    // what the condition asks changes as before, and the else can have a condition with an else of its own (only one of the two is shown, so both can have the name)
    has(t, &flow, ConditionSet(document, &flow.history, kindOf(document, .BRANCH), "s.failed"), "if s.failed {")
    NodesWrap(document, &flow.history, {named(document, "text")}, "if s.count > 3 {}")
    has(t, &flow, ElseAdd(&flow.project, document, &flow.history, "L", named(document, "text")), "                } else {\n                    ui.UiText(ctx, \"text\", \"Text\")\n                }\n            }\n")
    runs(t, &flow)
    back(t, &flow, 5)
    // a comment behind the brace stays there, an `else if` gets one too
    source: string = "package a\nimport ui \"../..\"\nS :: struct { a, b: bool }\n//ui:layout\nM :: proc(ctx: ^ui.Context, s: ^S) {\n    if s.a { ui.UiText(ctx, \"x\", \"X\") } else if s.b {\n        ui.UiText(ctx, \"y\", \"Y\")\n    } // note\n}\n"
    flow.document = ProjectAdd(&flow.project, "chain.odin", source)
    history: History
    defer HistoryFree(&history)
    testing.expect_value(t, ElseAdd(&flow.project, flow.document, &history, "M", named(flow.document, "x")), StructureError.NOT_POSSIBLE)
    has(t, &flow, ElseAdd(&flow.project, flow.document, &history, "M", named(flow.document, "y")), "    } else {\n        ui.UiText(ctx, \"text\", \"Text\")\n    } // note\n}")
    Undo(flow.document, &history)
    testing.expect_value(t, flow.document.source, source)
}

@(test)
test_a_loop_is_put_around_elements :: proc(t: ^testing.T) {
    flow: Flow
    defer { HistoryFree(&flow.history); ProjectFree(&flow.project) }
    flow.document = ProjectAdd(&flow.project, "flow.odin", FLOW)
    document: ^Document = flow.document
    // one with a name gets the number in it
    has(t, &flow, NodesRepeat(document, &flow.history, "L", {named(document, "box")}), "        for i in 0 ..< 3 {\n            if ui.UiContainer(ctx, ui.UiFormat(ctx, \"box%d\", i)) {\n                ui.UiText(ctx, \"b\", \"B\")\n")
    runs(t, &flow)
    loop: int = kindOf(document, .LOOP)
    has(t, &flow, LoopSet(document, &flow.history, "L", loop, "s.cards"), "for card, i in s.cards {")
    runs(t, &flow)
    // the lists: a text field is none
    options: [dynamic]FieldOption = make([dynamic]FieldOption, context.temp_allocator)
    listsOffered(&flow.project, document, LayoutFind(document, "L"), named(document, "b"), &options)
    testing.expect_value(t, len(options), 3)
    testing.expect_value(t, options[0].source, "card.parts")
    testing.expect_value(t, options[1].source, "s.cards")
    // a loop in the loop has names of its own
    has(t, &flow, NodesRepeat(document, &flow.history, "L", {named(document, "b")}), "for j in 0 ..< 3 {\n                    ui.UiText(ctx, ui.UiFormat(ctx, \"b%d\", j), \"B\")")
    inner: int = loop
    for &node, i in document.nodes { if node.kind == .LOOP && node.variables[0] == "j" { inner = i } }
    has(t, &flow, LoopSet(document, &flow.history, "L", inner, "card.parts"), "for part, j in card.parts {")
    runs(t, &flow)
    // what uses the element keeps the list
    testing.expect_value(t, LoopSet(document, &flow.history, "L", loop, "0 ..< 5"), StructureError.LOOP_VARIABLE)
    has(t, &flow, LoopSet(document, &flow.history, "L", inner, "0 ..< 5"), "for j in 0 ..< 5 {")
    testing.expect_value(t, LoopSet(document, &flow.history, "L", inner, "parts(s)"), StructureError.UNKNOWN)
    back(t, &flow, 5)
    // others go into a container that has it: several, and one whose name is what it shows
    has(t, &flow, NodesRepeat(document, &flow.history, "L", {named(document, "a"), named(document, "Press")}), "        for i in 0 ..< 3 {\n            if ui.UiContainer(ctx, ui.UiFormat(ctx, \"item%d\", i)) {\n                // the first one\n                ui.UiText(ctx, \"a\", \"A\")\n                ui.UiButton(ctx, \"Press\")\n            }\n        }\n")
    runs(t, &flow)
    back(t, &flow, 1)
    has(t, &flow, NodesRepeat(document, &flow.history, "L", {named(document, "Press")}), "ui.UiFormat(ctx, \"item%d\", i)) {\n                ui.UiButton(ctx, \"Press\")")
    // a new list has a struct for its fields, over the comment of the state
    has(t, &flow, loopList(&flow.project, document, &flow.history, "L", kindOf(document, .LOOP)), "Item :: struct {\n}\n\n// What it shows\nState :: struct {")
    testing.expect(t, strings.contains(document.source, "    items: []Item,\n}") && strings.contains(document.source, "for item, i in s.items {"), document.source)
    runs(t, &flow)
    node: int = named(document, "Press")
    text, error := ArgumentFieldAdd(&flow.project, document, &flow.history, "L", node, 3, kindOf(document, .LOOP))
    has(t, &flow, error, "Item :: struct {\n    press_disabled: bool,\n}")
    testing.expect_value(t, text, "item.press_disabled")
    runs(t, &flow)
    back(t, &flow, 3)
}
