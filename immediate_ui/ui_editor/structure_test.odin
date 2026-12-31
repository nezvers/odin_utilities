#+build !js
package ui_editor

// Every edit of the tree on one source: what it gives, that names stay apart, and that undo gives the bytes back.

import "core:strings"
import "core:testing"
import ui ".."

@(private = "file")
SOURCE :: `package p

import ui "../.."

S :: struct {
    title: string,
    items: []Item,
    many: bool,
}

Item :: struct { name: string, done: bool }

//ui:style
@(rodata)
CARD := ui.BoxStyle{gap = 8}

//ui:layout
L :: proc(ctx: ^ui.Context, s: ^S) {
    if ui.UiContainer(ctx, "card", &CARD) {
        // the title of it all
        ui.UiText(ctx, "title", s.title)      // from the program
        if ui.UiRow(ctx) {
            ui.UiText(ctx, "left", "Left")
            ui.UiText(ctx, "right", "Right")
        }
        for item, i in s.items {
            ui.UiText(ctx, ui.UiFormat(ctx, "item%d", i), item.name)
        }
        if s.many {
            ui.UiText(ctx, "note", "Many")
        } else {
            ui.UiText(ctx, "note", "Few")
        }
    }
    if ui.UiContainer(ctx, "other") {}
    ui.UiText(ctx, "title", "Outside")
}
`

@(private = "file")
Bed :: struct {
    project: Project,
    document: ^Document,
    history: History,
}

@(private = "file")
bedMake :: proc(bed: ^Bed) {
    bed.document = ProjectAdd(&bed.project, "p.odin", SOURCE)
}

@(private = "file")
bedFree :: proc(bed: ^Bed) {
    HistoryFree(&bed.history)
    ProjectFree(&bed.project)
}

@(private = "file")
at :: proc(bed: ^Bed, names: ..string) -> int {
    return NodePath(bed.document, LayoutFind(bed.document, "L"), ..names)
}

@(private = "file")
kindAt :: proc(bed: ^Bed, parent: int, kind: NodeKind) -> int {
    for child := bed.document.nodes[parent].first_child; child != NODE_NONE; child = bed.document.nodes[child].next {
        if bed.document.nodes[child].kind == kind { return child }
    }
    return NODE_NONE
}

// The source holds this text, no two names meet, and one undo gives the source back
@(private = "file")
expectStep :: proc(t: ^testing.T, bed: ^Bed, error: StructureError, holds: string, loc := #caller_location) {
    testing.expect_value(t, error, StructureError.NONE, loc = loc)
    testing.expect(t, strings.contains(bed.document.source, holds), bed.document.source, loc = loc)
    _, twice := NameDuplicate(bed.document, LayoutFind(bed.document, "L"))
    testing.expect(t, !twice, "two names meet", loc = loc)
    testing.expect(t, Undo(bed.document, &bed.history), loc = loc)
    testing.expect(t, bed.document.source == SOURCE, bed.document.source, loc = loc)
    testing.expect_value(t, bed.history.done, 0, loc = loc)
}

@(test)
test_an_element_is_added_at_the_end_and_before_another :: proc(t: ^testing.T) {
    bed: Bed
    bedMake(&bed)
    defer bedFree(&bed)
    layout: ^LayoutFunction = LayoutFind(bed.document, "L")
    text: string = ElementText(bed.document, layout, "UiText")
    testing.expect_value(t, text, `ui.UiText(ctx, "text", "Text")`)
    testing.expect_value(t, ElementText(bed.document, layout, "UiToggle", "many"), `ui.UiToggle(ctx, "toggle", &s.many, text = "Toggle")`)
    testing.expect_value(t, ElementText(bed.document, layout, "UiButton", "many"), `s.many = ui.UiButton(ctx, "button", text = "Button")`)
    testing.expect_value(t, ElementText(bed.document, layout, "UiRow"), `if ui.UiRow(ctx) {}`)
    expectStep(t, &bed, NodeInsert(bed.document, &bed.history, at(&bed, "card"), NODE_NONE, text), "        }\n        ui.UiText(ctx, \"text\", \"Text\")\n    }\n    if ui.UiContainer(ctx, \"other\")")
    // above the comment that belongs to the title
    expectStep(t, &bed, NodeInsert(bed.document, &bed.history, at(&bed, "card"), at(&bed, "card", "title"), text), "&CARD) {\n        ui.UiText(ctx, \"text\", \"Text\")\n        // the title")
    // the first child of a container on one line
    expectStep(t, &bed, NodeInsert(bed.document, &bed.history, at(&bed, "other"), NODE_NONE, text), "    if ui.UiContainer(ctx, \"other\") {\n        ui.UiText(ctx, \"text\", \"Text\")\n    }\n    ui.UiText(ctx, \"title\", \"Outside\")")
    // a name that is there, also when a row without a name is between; an else has the same name on purpose
    expectStep(t, &bed, NodeInsert(bed.document, &bed.history, at(&bed, "card"), NODE_NONE, `ui.UiText(ctx, "left", "x")`), `ui.UiText(ctx, "left_2", "x")`)
    // into the else
    expectStep(t, &bed, NodeInsert(bed.document, &bed.history, kindAt(&bed, at(&bed, "card"), .OTHERWISE), NODE_NONE, text), "\"Few\")\n            ui.UiText(ctx, \"text\", \"Text\")\n        }\n    }")
    testing.expect_value(t, NodeInsert(bed.document, &bed.history, at(&bed, "card", "title"), NODE_NONE, text), StructureError.NOT_POSSIBLE)
    testing.expect_value(t, NodeInsert(bed.document, &bed.history, at(&bed, "card"), NODE_NONE, "ui.UiText(("), StructureError.SOURCE)
    testing.expect(t, bed.document.source == SOURCE)
}

@(test)
test_an_element_is_removed_and_a_container_unwrapped :: proc(t: ^testing.T) {
    bed: Bed
    bedMake(&bed)
    defer bedFree(&bed)
    card: int = at(&bed, "card")
    // with its comments, above and behind
    expectStep(t, &bed, NodeRemove(bed.document, &bed.history, at(&bed, "card", "title")), "&CARD) {\n        if ui.UiRow(ctx) {")
    // a condition with its else, and only the else
    expectStep(t, &bed, NodeRemove(bed.document, &bed.history, kindAt(&bed, card, .BRANCH)), "item.name)\n        }\n    }\n")
    expectStep(t, &bed, NodeRemove(bed.document, &bed.history, kindAt(&bed, card, .OTHERWISE)), "\"Many\")\n        }\n    }\n")
    expectStep(t, &bed, NodeUnwrap(bed.document, &bed.history, kindAt(&bed, card, .CONTAINER)), "\n        ui.UiText(ctx, \"left\", \"Left\")\n        ui.UiText(ctx, \"right\", \"Right\")\n        for item")
    // the title of the card meets the one outside
    expectStep(t, &bed, NodeUnwrap(bed.document, &bed.history, card), "\n    // the title of it all\n    ui.UiText(ctx, \"title_2\", s.title)      // from the program\n    if ui.UiRow(ctx) {\n        ui.UiText(")
    expectStep(t, &bed, NodeUnwrap(bed.document, &bed.history, at(&bed, "other")), "\n    }\n    ui.UiText(ctx, \"title\", \"Outside\")")
    testing.expect_value(t, NodeUnwrap(bed.document, &bed.history, kindAt(&bed, card, .BRANCH)), StructureError.HAS_OTHERWISE)
    testing.expect_value(t, NodeUnwrap(bed.document, &bed.history, kindAt(&bed, card, .LOOP)), StructureError.LOOP_VARIABLE)
    testing.expect_value(t, NodeRemove(bed.document, &bed.history, LayoutFind(bed.document, "L").root), StructureError.NOT_POSSIBLE)
}

@(test)
test_elements_are_wrapped_moved_and_copied :: proc(t: ^testing.T) {
    bed: Bed
    bedMake(&bed)
    defer bedFree(&bed)
    card: int = at(&bed, "card")
    row: int = kindAt(&bed, card, .CONTAINER)
    expectStep(t, &bed, NodeWrap(bed.document, &bed.history, at(&bed, "card", "title"), row, "if ui.UiColumn(ctx) {}"), "        if ui.UiColumn(ctx) {\n            // the title of it all\n            ui.UiText(ctx, \"title\", s.title)      // from the program\n            if ui.UiRow(ctx) {\n                ui.UiText(ctx, \"left\"")
    // to another container, forward and back
    expectStep(t, &bed, NodeMove(bed.document, &bed.history, at(&bed, "card", "title"), at(&bed, "other"), NODE_NONE), "\"other\") {\n        // the title of it all\n        ui.UiText(ctx, \"title\", s.title)      // from the program\n    }")
    expectStep(t, &bed, NodeMove(bed.document, &bed.history, at(&bed, "title"), card, row), "// from the program\n        ui.UiText(ctx, \"title_2\", \"Outside\")\n        if ui.UiRow")
    // among its siblings: over the else as one
    expectStep(t, &bed, NodeMoveBy(bed.document, &bed.history, at(&bed, "card", "right"), false), "\"Right\")\n            ui.UiText(ctx, \"left\"")
    expectStep(t, &bed, NodeMoveBy(bed.document, &bed.history, kindAt(&bed, card, .LOOP), true), "\"Few\")\n        }\n        for item, i in s.items {\n            ui.UiText(")
    expectStep(t, &bed, NodeMoveBy(bed.document, &bed.history, kindAt(&bed, card, .BRANCH), false), "        if s.many {\n            ui.UiText(ctx, \"note\", \"Many\")\n        } else {\n            ui.UiText(ctx, \"note\", \"Few\")\n        }\n        for item")
    testing.expect_value(t, NodeMoveBy(bed.document, &bed.history, kindAt(&bed, card, .BRANCH), true), StructureError.NOT_POSSIBLE)
    testing.expect_value(t, NodeMove(bed.document, &bed.history, card, row, NODE_NONE), StructureError.NOT_POSSIBLE)
    testing.expect_value(t, NodeMove(bed.document, &bed.history, bed.document.nodes[kindAt(&bed, card, .LOOP)].first_child, card, NODE_NONE), StructureError.LOOP_VARIABLE)
    // where it is already: nothing to undo
    testing.expect_value(t, NodeMove(bed.document, &bed.history, kindAt(&bed, card, .BRANCH), card, NODE_NONE), StructureError.NONE)
    testing.expect_value(t, bed.history.done, 0)
    expectStep(t, &bed, NodeDuplicate(bed.document, &bed.history, at(&bed, "card")), "    if ui.UiContainer(ctx, \"card_2\", &CARD) {\n        // the title of it all\n        ui.UiText(ctx, \"title\", s.title)")
    // a row without a name: all the names in it meet
    expectStep(t, &bed, NodeDuplicate(bed.document, &bed.history, row), "\"left_2\", \"Left\")\n            ui.UiText(ctx, \"right_2\", \"Right\")")
    // the condition with both branches: they keep one name together or two, but meet no other
    expectStep(t, &bed, NodeDuplicate(bed.document, &bed.history, kindAt(&bed, card, .BRANCH)), "ui.UiText(ctx, \"note_2\", \"Many\")")
    expectStep(t, &bed, NodeRename(bed.document, &bed.history, at(&bed, "card", "left"), "right"), "ui.UiText(ctx, \"right_2\", \"Left\")")
    expectStep(t, &bed, NodeRename(bed.document, &bed.history, at(&bed, "card", "left"), "start"), "ui.UiText(ctx, \"start\", \"Left\")")
}

@(test)
test_several_elements_are_one_edit :: proc(t: ^testing.T) {
    bed: Bed
    bedMake(&bed)
    defer bedFree(&bed)
    card: int = at(&bed, "card")
    title, row, loop, branch, otherwise: int = at(&bed, "card", "title"), kindAt(&bed, card, .CONTAINER), kindAt(&bed, card, .LOOP), kindAt(&bed, card, .BRANCH), kindAt(&bed, card, .OTHERWISE)
    // every row of the card, as a range of the layers has them: what is inside of another one goes along
    all: []int = NodesTop(bed.document, {otherwise, branch, loop, at(&bed, "card", "left"), row, title, bed.document.nodes[branch].first_child})
    testing.expect_value(t, len(all), 4)
    testing.expect(t, all[0] == title && all[1] == row && all[2] == loop && all[3] == branch)
    expectStep(t, &bed, NodesWrap(bed.document, &bed.history, all, "if ui.UiColumn(ctx) {}"),
        "&CARD) {\n        if ui.UiColumn(ctx) {\n            // the title of it all\n            ui.UiText(ctx, \"title\", s.title)      // from the program\n            if ui.UiRow(ctx) {")
    testing.expect_value(t, NodesWrap(bed.document, &bed.history, all, "if ui.UiColumn(ctx) {}"), StructureError.NONE)
    testing.expect(t, strings.contains(bed.document.source, "\"Few\")\n            }\n        }\n    }\n    if ui.UiContainer(ctx, \"other\")"), bed.document.source)
    Undo(bed.document, &bed.history)
    // with others between them they come together at the place of the first
    expectStep(t, &bed, NodesWrap(bed.document, &bed.history, {title, loop}, "if ui.UiColumn(ctx) {}"), "from the program\n            for item, i in s.items {\n                ui.UiText(ctx, ui.UiFormat(ctx, \"item%d\", i), item.name)\n            }\n        }\n        if ui.UiRow(ctx) {")
    testing.expect_value(t, NodesWrap(bed.document, &bed.history, {title, at(&bed, "card", "left")}, "if ui.UiColumn(ctx) {}"), StructureError.SIBLINGS)
    expectStep(t, &bed, NodesRemove(bed.document, &bed.history, {title, loop, branch}), "&CARD) {\n        if ui.UiRow(ctx) {\n            ui.UiText(ctx, \"left\", \"Left\")\n            ui.UiText(ctx, \"right\", \"Right\")\n        }\n    }\n")
    expectStep(t, &bed, NodesDuplicate(bed.document, &bed.history, {title, row}), "\"right\", \"Right\")\n        }\n        // the title of it all\n        ui.UiText(ctx, \"title_2\", s.title)      // from the program\n        if ui.UiRow(ctx) {\n            ui.UiText(ctx, \"left_2\"")
    // from two containers into a third, in the order of the source
    expectStep(t, &bed, NodesMove(bed.document, &bed.history, {title, at(&bed, "card", "right")}, at(&bed, "other"), NODE_NONE), "\"other\") {\n        // the title of it all\n        ui.UiText(ctx, \"title\", s.title)      // from the program\n        ui.UiText(ctx, \"right\", \"Right\")\n    }")
    // before one that moves too: before what follows it
    expectStep(t, &bed, NodesMove(bed.document, &bed.history, {title, loop}, card, loop), "        }\n        // the title of it all\n        ui.UiText(ctx, \"title\", s.title)      // from the program\n        for item, i in s.items {\n            ui.UiText(ctx, ui.UiFormat(ctx, \"item%d\", i), item.name)\n        }\n        if s.many {")
    expectStep(t, &bed, NodesMoveBy(bed.document, &bed.history, {title, row}, true), "&CARD) {\n        for item, i in s.items {\n            ui.UiText(ctx, ui.UiFormat(ctx, \"item%d\", i), item.name)\n        }\n        // the title of it all\n")
    expectStep(t, &bed, NodesMoveBy(bed.document, &bed.history, {loop, branch}, false), "from the program\n        for item")
    testing.expect_value(t, NodesMoveBy(bed.document, &bed.history, {title, row}, false), StructureError.NOT_POSSIBLE)
    testing.expect_value(t, NodesMove(bed.document, &bed.history, {title, row}, card, loop), StructureError.NONE)
    testing.expect_value(t, bed.history.done, 0)
}

@(test)
test_a_row_gets_a_style_when_it_needs_one :: proc(t: ^testing.T) {
    bed: Bed
    bedMake(&bed)
    defer bedFree(&bed)
    // around an element: a box without a name, so the paths of what is in it stay
    testing.expect_value(t, NodeWrap(bed.document, &bed.history, at(&bed, "card", "title"), at(&bed, "card", "title"), boxText(bed.document, LayoutFind(bed.document, "L"))), StructureError.NONE)
    testing.expect_value(t, boxStyled(bed.document, &bed.history, "L", false, 6), StructureError.NONE)
    testing.expect(t, strings.contains(bed.document.source, "COLUMN := ui.BoxStyle{direction = .VERTICAL, gap = 6}\n\n//ui:layout"), bed.document.source)
    testing.expect(t, strings.contains(bed.document.source, "        if ui.UiContainer(ctx, \"\", style = &COLUMN) {\n            // the title of it all\n"), bed.document.source)
    box: int = nodeFrom(bed.document, LayoutFind(bed.document, "L"), bed.history.place)
    testing.expect_value(t, NodeTitle(&bed.document.nodes[box]), "Column")
    testing.expect_value(t, NodeRename(bed.document, &bed.history, box, "head"), StructureError.NONE)
    testing.expect(t, strings.contains(bed.document.source, "ui.UiContainer(ctx, \"head\", style = &COLUMN)"), bed.document.source)
    testing.expect(t, Undo(bed.document, &bed.history) && Undo(bed.document, &bed.history))
    testing.expect(t, bed.document.source == SOURCE, bed.document.source)
    // the row that is there already: its gap is the one of the theme until now
    row: int = kindAt(&bed, at(&bed, "card"), .CONTAINER)
    style_name, error := rowToBox(bed.document, &bed.history, LayoutFind(bed.document, "L"), row, 5)
    testing.expect_value(t, error, StructureError.NONE)
    testing.expect_value(t, style_name, "ROW")
    expectStep(t, &bed, .NONE, "ROW := ui.BoxStyle{direction = .HORIZONTAL, gap = 5}\n\n//ui:layout")
    // with what it says of its layout
    testing.expect_value(t, ArgumentSet(bed.document, &bed.history, row, 1, "layout", "{exact = true, padding = {1, 2, 3, 4}, align = {y = .CENTER}, size = {ui.Grow(), {}}}"), StructureError.NONE)
    _, error = rowToBox(bed.document, &bed.history, LayoutFind(bed.document, "L"), row, 5)
    testing.expect_value(t, error, StructureError.NONE)
    testing.expect(t, strings.contains(bed.document.source, "ROW := ui.BoxStyle{direction = .HORIZONTAL, align_y = .CENTER, zero = {.GAP}, width = {kind = .GROW}, padding = {left = 1, right = 2, top = 3, bottom = 4}}"), bed.document.source)
    testing.expect(t, strings.contains(bed.document.source, "if ui.UiContainer(ctx, \"\", style = &ROW) {"), bed.document.source)
}

@(test)
test_a_container_changes_its_direction_and_a_style_is_made :: proc(t: ^testing.T) {
    bed: Bed
    bedMake(&bed)
    defer bedFree(&bed)
    card: int = at(&bed, "card")
    expectStep(t, &bed, ContainerDirectionSet(bed.document, &bed.history, "L", kindAt(&bed, card, .CONTAINER), false), "if ui.UiColumn(ctx) {")
    expectStep(t, &bed, ContainerDirectionSet(bed.document, &bed.history, "L", card, true), "CARD := ui.BoxStyle{gap = 8, direction = .HORIZONTAL}")
    // no style yet: one is made, before the tag of the layout
    expectStep(t, &bed, ContainerDirectionSet(bed.document, &bed.history, "L", at(&bed, "other"), true), "//ui:style\n@(rodata)\nOTHER := ui.BoxStyle{direction = .HORIZONTAL}\n\n//ui:layout\nL :: proc")
    testing.expect_value(t, NodeStyleSet(bed.document, &bed.history, "L", at(&bed, "other"), "gap", "4"), StructureError.NONE)
    testing.expect(t, strings.contains(bed.document.source, "if ui.UiContainer(ctx, \"other\", style = &OTHER) {}"), bed.document.source)
    testing.expect_value(t, StyleUses(bed.document, "OTHER"), 1)
    testing.expect_value(t, StyleRemove(bed.document, &bed.history, "OTHER"), StructureError.NOT_POSSIBLE)
    testing.expect_value(t, NodeRemove(bed.document, &bed.history, at(&bed, "other")), StructureError.NONE)
    testing.expect_value(t, StyleRemove(bed.document, &bed.history, "OTHER"), StructureError.NONE)
    testing.expect(t, !strings.contains(bed.document.source, "OTHER"), bed.document.source)
    testing.expect(t, strings.contains(bed.document.source, "gap = 8}\n\n//ui:layout\nL :: proc"), bed.document.source)
    for Undo(bed.document, &bed.history) {}
    testing.expect(t, bed.document.source == SOURCE)
    // a shared style becomes a copy
    style_name, error := NodeStyleOwn(bed.document, &bed.history, LayoutFind(bed.document, "L"), card)
    testing.expect_value(t, error, StructureError.NONE)
    testing.expect_value(t, style_name, "CARD_2")
    expectStep(t, &bed, .NONE, "CARD_2 := ui.BoxStyle{gap = 8}\n\n//ui:layout")
    // fields of the state
    expectStep(t, &bed, StateFieldAdd(bed.document, &bed.history, "S", "pressed", "bool"), "    many: bool,\n    pressed: bool,\n}")
    expectStep(t, &bed, StateFieldAdd(bed.document, &bed.history, "Item", "count", "int"), "Item :: struct { name: string, done: bool, count: int, }")
    testing.expect_value(t, StateFieldAdd(bed.document, &bed.history, "S", "many", "bool"), StructureError.NOT_POSSIBLE)
    expectStep(t, &bed, ArgumentSet(bed.document, &bed.history, at(&bed, "card", "left"), 2, "text", `"Port"`), `ui.UiText(ctx, "left", "Port")`)
    expectStep(t, &bed, ArgumentSet(bed.document, &bed.history, at(&bed, "card", "left"), 5, "wrap", ".WORDS"), `ui.UiText(ctx, "left", "Left", wrap = .WORDS)`)
}

@(test)
test_a_source_with_windows_line_ends_keeps_them :: proc(t: ^testing.T) {
    windows, _ := strings.replace_all(SOURCE, "\n", "\r\n", context.temp_allocator)
    project: Project
    defer ProjectFree(&project)
    document: ^Document = ProjectAdd(&project, "p.odin", windows)
    history: History
    defer HistoryFree(&history)
    layout :: proc(document: ^Document) -> ^LayoutFunction { return LayoutFind(document, "L") }
    testing.expect_value(t, NodeMove(document, &history, NodePath(document, layout(document), "card", "title"), NodePath(document, layout(document), "other"), NODE_NONE), StructureError.NONE)
    testing.expect_value(t, NodeWrap(document, &history, NodePath(document, layout(document), "title"), NodePath(document, layout(document), "title"), "if ui.UiRow(ctx) {}"), StructureError.NONE)
    testing.expect_value(t, NodeUnwrap(document, &history, NodePath(document, layout(document), "card")), StructureError.NONE)
    testing.expect_value(t, NodeStyleSet(document, &history, "L", NodePath(document, layout(document), "other"), "gap", "4"), StructureError.NONE)
    testing.expect_value(t, strings.count(document.source, "\r\n"), strings.count(document.source, "\n"))
    for Undo(document, &history) {}
    testing.expect(t, document.source == windows)
}

@(private = "file")
Bench :: struct {
    storage: ui.Storage(128, 256, 64, 4096),
    ctx: ui.Context,
    style: ui.Style,
}

@(test)
test_lists_and_nested_layouts_run_with_samples :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    document: ^Document = ProjectAdd(&project, "p.odin", SOURCE)
    // the list is in a layout of another file
    ProjectAdd(&project, "q.odin", "package p\nMain :: struct { list: S, title: string }\n//ui:layout\nMainLayout :: proc(ctx: ^ui.Context, s: ^Main) {\n    ui.UiText(ctx, \"top\", s.title)\n    ListLayout(ctx, &s.list)\n}\n//ui:layout\nListLayout :: proc(ctx: ^ui.Context, s: ^S) {\n    for item, i in s.items {\n        if ui.UiRow(ctx) { ui.UiText(ctx, ui.UiFormat(ctx, \"item%d\", i), item.name) }\n    }\n}\n")
    interpreter: Interpreter
    defer InterpreterFree(&interpreter)
    testing.expect(t, InterpreterInit(&interpreter, &project, "MainLayout"))
    SampleMake(&interpreter)
    StateSet(&interpreter, "list.items[1].name", "Mine")
    bench: ^Bench = new(Bench)
    defer free(bench)
    ui.UiInit(&bench.ctx, &bench.storage, proc(ctx: ^ui.Context, text: string, font_size: f32) -> ui.Vec2 { return {f32(len(text)) * 8, 16} })
    texts :: proc(bench: ^Bench, interpreter: ^Interpreter) -> string {
        ui.UiBegin(&bench.ctx, {}, 1.0 / 60, {400, 300}, &bench.style)
        InterpreterRun(interpreter, &bench.ctx)
        ui.UiEnd(&bench.ctx)
        list: [dynamic]string = make([dynamic]string, context.temp_allocator)
        for element in bench.ctx.elements[:bench.ctx.element_count] {
            if element.is_text { append(&list, element.text.text) }
        }
        return strings.join(list[:], ",", context.temp_allocator)
    }
    testing.expect_value(t, texts(bench, &interpreter), "Title,Name,Mine,Name")
    testing.expect_value(t, interpreter.problem, "")
    // the elements know the file they are from
    found: int
    for ref in interpreter.element_nodes {
        if ref.document != nil && ref.document != document && ref.document.nodes[ref.node].kind == .WIDGET { found += 1 }
    }
    testing.expect_value(t, found, 4)
    StateSet(&interpreter, "list.items", SampleList{1})
    testing.expect_value(t, texts(bench, &interpreter), "Title,Name")
}
