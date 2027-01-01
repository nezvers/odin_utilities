#+build !js
package ui_editor

// The fields of a struct among the arguments: set, taken out, shared by several elements, made a field of the state.

import "core:strings"
import "core:testing"

@(private = "file")
SOURCE :: `package a
import ui "../.."
import ui_audio "../../widgets/audio"
import ui_picker "../../widgets/picker"
State :: struct { open: bool, level: f32 }
//ui:layout
L :: proc(ctx: ^ui.Context, s: ^State) {
    if ui.UiContainer(ctx, "all") {
        ui_picker.UiAboutDialog(ctx, "about", &s.open, {name = "P", version = "1"})
        ui_audio.UiValueBar(ctx, "level", &s.level)
        if ui_audio.UiDeviceCard(ctx, "eq", {
            title = "EQ", // what it is
            disabled = true,
        }) {}
        if ui_audio.UiDeviceCard(ctx, "delay", {title = "Delay"}) {}
        if ui_audio.UiDeviceCard(ctx, "placed", DELAY) {}
    }
}
`

@(private = "file")
Bed :: struct {
    editor: ^Editor,
    document: ^Document,
    history: History,
}

@(private = "file")
bedMake :: proc() -> (bed: Bed) {
    bed.editor = new(Editor)
    bed.document = ProjectAdd(&bed.editor.project, "p.odin", SOURCE)
    return
}

@(private = "file")
bedFree :: proc(bed: ^Bed) {
    HistoryFree(&bed.history)
    ProjectFree(&bed.editor.project)
    free(bed.editor)
}

@(private = "file")
nodeOf :: proc(bed: ^Bed, name: string) -> int { return NodePath(bed.document, LayoutFind(bed.document, "L"), "all", name) }

// One change, what the source says then, and one undo
@(private = "file")
expectEdit :: proc(t: ^testing.T, bed: ^Bed, names: []string, edit: Edit, wanted: []string, loc := #caller_location) {
    nodes: [dynamic]int = make([dynamic]int, context.temp_allocator)
    for name in names { append(&nodes, nodeOf(bed, name)) }
    edit: Edit = edit
    testing.expect_value(t, argumentApplyAll(bed.editor, bed.document, &bed.history, nodes[0], nodes[:], &edit), StructureError.NONE, loc = loc)
    for text in wanted { testing.expect(t, strings.contains(bed.document.source, text), bed.document.source, loc = loc) }
    Undo(bed.document, &bed.history)
    testing.expect(t, bed.document.source == SOURCE, "one step", loc = loc)
}

@(test)
test_a_field_of_a_struct_is_set_and_taken_out :: proc(t: ^testing.T) {
    bed: Bed = bedMake()
    defer bedFree(&bed)
    expectEdit(t, &bed, {"about"}, {kind = .ARGUMENT, place = 3, field = "info.name", text = `"Q"`}, {`{name = "Q", version = "1"})`})
    expectEdit(t, &bed, {"about"}, {kind = .ARGUMENT, place = 3, field = "info.copyright", text = `"Me"`}, {`{name = "P", version = "1", copyright = "Me"})`})
    expectEdit(t, &bed, {"about"}, {kind = .ARGUMENT, place = 3, field = "info.icon", text = "ui_default.LucideIcon(.SAVE)"}, {`version = "1", icon = ui_default.LucideIcon(.SAVE)})`, `import ui_default "../../default_style"`})
    expectEdit(t, &bed, {"about"}, {kind = .ARGUMENT_RESET, field = "info.name"}, {`&s.open, {version = "1"})`})
    expectEdit(t, &bed, {"about"}, {kind = .ARGUMENT_RESET, field = "info.version"}, {`{name = "P"})`})
    // a struct the call leaves out comes with its first field and goes with its last one
    expectEdit(t, &bed, {"level"}, {kind = .ARGUMENT, place = 3, field = "spec.snap", text = "0.1"}, {`&s.level, spec = {snap = 0.1})`})
    testing.expect_value(t, ArgumentSet(bed.document, &bed.history, nodeOf(&bed, "level"), 3, "spec.snap", "0.1"), StructureError.NONE)
    testing.expect_value(t, ArgumentTakeOut(bed.document, &bed.history, nodeOf(&bed, "level"), "spec.snap"), StructureError.NONE)
    testing.expect(t, bed.document.source == SOURCE, bed.document.source)
    // one field a line stays so, with what is written beside it
    expectEdit(t, &bed, {"eq"}, {kind = .ARGUMENT, place = 2, field = "card.close", text = "&s.open"}, {"            title = \"EQ\", // what it is\n            disabled = true,\n            close = &s.open,\n        }) {}"})
    expectEdit(t, &bed, {"eq"}, {kind = .ARGUMENT_RESET, field = "card.disabled"}, {"            title = \"EQ\", // what it is\n        }) {}"})
    // what is no literal is left alone
    testing.expect_value(t, ArgumentSet(bed.document, &bed.history, nodeOf(&bed, "placed"), 2, "card.disabled", "true"), StructureError.NOT_POSSIBLE)
    testing.expect_value(t, ArgumentTakeOut(bed.document, &bed.history, nodeOf(&bed, "placed"), "card.disabled"), StructureError.NOT_POSSIBLE)
    testing.expect_value(t, ArgumentTakeOut(bed.document, &bed.history, nodeOf(&bed, "delay"), "card.disabled"), StructureError.NOT_POSSIBLE)
}

// A switch is for all selected elements, a text is of one
@(test)
test_a_field_of_a_struct_is_given_to_several :: proc(t: ^testing.T) {
    bed: Bed = bedMake()
    defer bedFree(&bed)
    expectEdit(t, &bed, {"delay", "eq"}, {kind = .ARGUMENT, place = 2, field = "card.disabled", text = "true"}, {`{title = "Delay", disabled = true})`})
    expectEdit(t, &bed, {"delay", "eq"}, {kind = .ARGUMENT_RESET, field = "card.disabled"}, {"what it is\n        }) {}", `{title = "Delay"})`})
    expectEdit(t, &bed, {"delay", "eq"}, {kind = .ARGUMENT, place = 2, field = "card.title", text = `"X"`}, {`{title = "X"})`, `title = "EQ"`})
}

@(test)
test_a_field_of_a_struct_reads_a_new_field_of_the_state :: proc(t: ^testing.T) {
    bed: Bed = bedMake()
    defer bedFree(&bed)
    text, error := ArgumentFieldAdd(&bed.editor.project, bed.document, &bed.history, "L", nodeOf(&bed, "delay"), 2, name = "card.folded")
    testing.expect_value(t, error, StructureError.NONE)
    testing.expect_value(t, text, "&s.delay_folded")
    testing.expect(t, strings.contains(bed.document.source, `{title = "Delay", folded = &s.delay_folded})`) && strings.contains(bed.document.source, "delay_folded: bool"), bed.document.source)
    Undo(bed.document, &bed.history)
    testing.expect(t, bed.document.source == SOURCE, "one step")
}
