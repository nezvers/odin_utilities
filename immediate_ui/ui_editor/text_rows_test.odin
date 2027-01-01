#+build !js
package ui_editor

// The texts that are written out in a call: changed, added, moved and taken out, with the icons and the danger of the buttons they name.

import "core:strings"
import "core:testing"

@(private = "file")
SOURCE :: `package a
import ui "../.."
import ui_picker "../../widgets/picker"
State :: struct { open: bool, page: int, names: []string }
//ui:layout
L :: proc(ctx: ^ui.Context, s: ^State) {
    if ui.UiContainer(ctx, "all") {
        ui_picker.UiConfirm(ctx, "sure", &s.open, "Words", {"Yes", "No", s.names[0]}, danger = 1, icons = {.CHECK, .CLOSE})
        ui_picker.UiWelcome(ctx, "hello", &s.open, {headline = "P", actions = {"New", "Open"}, recent = {"a", "b"}}, icons = {.NONE, .FILE})
        ui.UiTabBar(ctx, "tabs", {
            "One", // the first
            "Two", "Three",
        }, &s.page)
        ui.UiTabBar(ctx, "listed", s.names, &s.page)
    }
}
`

@(test)
test_the_texts_of_a_list_are_changed_one_by_one :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    document: ^Document = ProjectAdd(&project, "p.odin", SOURCE)
    history: History
    defer HistoryFree(&history)
    Case :: struct {
        name, field: string,
        kind: EditKind,
        index, to: int,
        text: string,
        wanted: string,
    }
    for one in ([]Case{
        {"sure", "buttons", .TEXT_SET, 0, 0, `"Sure"`, `{"Sure", "No", s.names[0]}, danger = 1, icons = {.CHECK, .CLOSE})`},
        {"sure", "buttons", .TEXT_ADD, 3, 0, "", `{"Yes", "No", s.names[0], "Text"}, danger = 1`},
        // what belongs to a button goes with it
        {"sure", "buttons", .TEXT_MOVE, 1, 0, "", `{"No", "Yes", s.names[0]}, danger = 0, icons = {.CLOSE, .CHECK})`},
        {"sure", "buttons", .TEXT_MOVE, 1, 2, "", `{"Yes", s.names[0], "No"}, danger = 2, icons = {.CHECK, .NONE, .CLOSE})`},
        {"sure", "buttons", .TEXT_REMOVE, 0, 0, "", `{"No", s.names[0]}, danger = 0, icons = {.CLOSE})`},
        {"sure", "buttons", .TEXT_REMOVE, 1, 0, "", `{"Yes", s.names[0]}, icons = {.CHECK})`},
        {"sure", "buttons", .TEXT_REMOVE, 2, 0, "", `{"Yes", "No"}, danger = 1, icons = {.CHECK, .CLOSE})`},
        {"hello", "info.actions", .TEXT_REMOVE, 1, 0, "", `actions = {"New"}, recent = {"a", "b"}})`},
        {"hello", "info.actions", .TEXT_MOVE, 0, 1, "", `actions = {"Open", "New"}, recent = {"a", "b"}}, icons = {.FILE})`},
        // the recent files are no buttons
        {"hello", "info.recent", .TEXT_REMOVE, 1, 0, "", `actions = {"New", "Open"}, recent = {"a"}}, icons = {.NONE, .FILE})`},
        // the lines stay as they are written
        {"tabs", "labels", .TEXT_REMOVE, 0, 0, "", "ctx, \"tabs\", {\n            \"Two\", \"Three\",\n        }"},
        {"tabs", "labels", .TEXT_REMOVE, 1, 0, "", "// the first\n            \"Three\",\n        }"},
        {"tabs", "labels", .TEXT_REMOVE, 2, 0, "", "// the first\n            \"Two\",\n        }"},
        {"tabs", "labels", .TEXT_ADD, 3, 0, "", "\"Two\", \"Three\",\n            \"Text\",\n        }"},
    }) {
        error: StructureError = TextsEdit(document, &history, NodePath(document, LayoutFind(document, "L"), "all", one.name), one.field, one.kind, one.index, one.to, one.text)
        testing.expectf(t, error == .NONE, "%v: %v", one, error)
        testing.expectf(t, strings.contains(document.source, one.wanted), "%v\n%s", one, document.source)
        Undo(document, &history)
        testing.expect(t, document.source == SOURCE, "one step")
    }
    node: int = NodePath(document, LayoutFind(document, "L"), "all", "sure")
    testing.expect_value(t, TextsEdit(document, &history, node, "buttons", .TEXT_MOVE, 0, -1), StructureError.NOT_POSSIBLE)
    testing.expect_value(t, TextsEdit(document, &history, node, "buttons", .TEXT_REMOVE, 3), StructureError.NOT_POSSIBLE)
    testing.expect_value(t, TextsEdit(document, &history, NodePath(document, LayoutFind(document, "L"), "all", "listed"), "labels", .TEXT_ADD, 0), StructureError.NOT_POSSIBLE)
    // a second new one has another text: the texts are the names of the buttons
    for _ in 0 ..< 2 { TextsEdit(document, &history, node, "buttons", .TEXT_ADD, 0) }
    testing.expect(t, strings.contains(document.source, `s.names[0], "Text", "Text 2"}`), document.source)
}

// A list of the state is written out as it is now
@(test)
test_a_list_of_the_state_is_written_out :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    ProjectAdd(&project, "p.odin", SOURCE)
    interpreter: Interpreter
    testing.expect(t, InterpreterInit(&interpreter, &project, "L"))
    defer InterpreterFree(&interpreter)
    SampleMake(&interpreter)
    StateSet(&interpreter, elementPath("names", 0), `A "b"`)
    plain: string = textsPlain(&interpreter, "names")
    testing.expect(t, strings.has_prefix(plain, `{"A \"b\"", "`), plain)
    testing.expect_value(t, textsPlain(&interpreter, ""), `{"Text"}`)
}
