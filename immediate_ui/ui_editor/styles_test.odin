#+build !js
package ui_editor

import ui ".."
import ui_default "../default_style"
import "core:strings"
import "core:testing"

@(private = "file")
LAYOUT :: `package p

import ui "../immediate_ui"

S :: struct { look: ui.TextStyle }

//ui:style
@(rodata)
FIRST := ui.TextStyle{size = 20}

//ui:style
@(rodata)
NAMED := ui.TextStyle{size = 21}

//ui:layout
L :: proc(ctx: ^ui.Context, s: ^S) {
    ui.UiText(ctx, "a", "A", &FIRST)
    ui.UiText(ctx, "b", "B", &NAMED)
    ui.UiText(ctx, "c", "Sea", &FAR)
    ui.UiText(ctx, "d", "D")
    ui.UiText(ctx, "e", "E", &s.look)
    ui.UiText(ctx, "f", "F")
}
`

@(private = "file")
STYLES :: `package p

import ui "../immediate_ui"

//ui:style
@(rodata)
FAR := ui.TextStyle{size = 22, face = .STRONG}

//ui:style
@(rodata)
TEXT := ui.TextStyle{size = 23}
`

@(private = "file")
PROGRAM :: `package p

import ui "../immediate_ui"

big :: proc() -> f32 { return NAMED.size }
`

@(test)
test_one_style_is_given_to_several_and_parted_again :: proc(t: ^testing.T) {
    painter: ^ui_default.Painter = new(ui_default.Painter)
    editor: ^Editor = new(Editor)
    defer { EditorFree(editor); free(editor); free(painter) }
    EditorInit(editor, painter)
    EditorAdd(editor, "layout.odin", LAYOUT)
    EditorAdd(editor, "styles.odin", STYLES)
    EditorAdd(editor, "program.odin", PROGRAM)
    document, layout := LayoutIn(&editor.project, nil, "L")
    styles, _ := StyleIn(&editor.project, nil, "FAR")
    if !testing.expect(t, layout != nil && styles != nil) { return }
    node :: proc(document: ^Document, name: string) -> int { return NodePath(document, LayoutFind(document, "L"), name) }
    back :: proc(editor: ^Editor) { for &file, i in editor.files { for Undo(editor.project.documents[i], &file.history) {} } }

    // the style of the program is not taken away
    testing.expect(t, styleIsOurs(&editor.project, document, node(document, "c")))
    testing.expect(t, styleIsOurs(&editor.project, document, node(document, "d")))
    testing.expect(t, !styleIsOurs(&editor.project, document, node(document, "e")))

    // one that is not used any more goes, in its own file; one the program reads stays
    testing.expect_value(t, StyleShare(editor, document, "L", {node(document, "a"), node(document, "b"), node(document, "c"), node(document, "d")}, "FIRST"), StructureError.NONE)
    testing.expect_value(t, strings.count(document.source, ", &FIRST)") + strings.count(document.source, ", style = &FIRST)"), 4)
    testing.expect(t, strings.contains(document.source, "NAMED := "), document.source)
    testing.expect(t, !strings.contains(styles.source, "FAR") && strings.contains(styles.source, "TEXT := "), styles.source)
    back(editor)
    testing.expect(t, document.source == LAYOUT && styles.source == STYLES)

    // a new one is not called as one of them, and as nothing in another file
    testing.expect_value(t, StyleShare(editor, document, "L", {node(document, "d"), node(document, "f")}, ""), StructureError.NONE)
    testing.expect(t, strings.contains(document.source, "TEXT_2 := ui.TextStyle{}") && strings.count(document.source, "style = &TEXT_2)") == 2, document.source)
    back(editor)

    // a copy of one that is in another file says the same
    testing.expect_value(t, StyleSplit(editor, document, "L", {node(document, "c")}), StructureError.NONE)
    testing.expect(t, strings.contains(document.source, "C := ui.TextStyle{size = 22, face = .STRONG}") && strings.contains(document.source, `"Sea", &C)`), document.source)
    testing.expect(t, styles.source == STYLES)
    back(editor)
    testing.expect(t, document.source == LAYOUT)
}

@(test)
test_a_style_is_chosen_and_renamed :: proc(t: ^testing.T) {
    painter: ^ui_default.Painter = new(ui_default.Painter)
    editor: ^Editor = new(Editor)
    defer { EditorFree(editor); free(editor); free(painter) }
    EditorInit(editor, painter)
    EditorAdd(editor, "layout.odin", LAYOUT)
    EditorAdd(editor, "styles.odin", STYLES + "\nmore :: proc() -> f32 { return FIRST.size }\nKind :: enum { NAMED_KIND, FAR_KIND }\n")
    EditorAdd(editor, "program.odin", PROGRAM)
    EditorAdd(editor, "other/styles.odin", "package other\n\nimport ui \"../../immediate_ui\"\n\n//ui:style\n@(rodata)\nABROAD := ui.TextStyle{}\n")
    EditorOpened(editor)
    document, _ := LayoutIn(&editor.project, nil, "L")
    styles, _ := StyleIn(&editor.project, nil, "FAR")
    node :: proc(document: ^Document, name: string) -> int { return NodePath(document, LayoutFind(document, "L"), name) }

    names: []string = stylesFor(editor, document, ui.TextStyle)
    testing.expect_value(t, strings.join(names, " ", context.temp_allocator), "FIRST NAMED FAR TEXT")
    testing.expect_value(t, len(stylesFor(editor, document, ui.ButtonStyle)), 0)

    testing.expect_value(t, StyleNameOf(" primary button "), "PRIMARY_BUTTON")
    testing.expect_value(t, StyleNameOf("Primary Button"), "PRIMARY_BUTTON")
    testing.expect_value(t, StyleNameOf("cardStyle"), "cardStyle")
    testing.expect_value(t, StyleNameOf("2nd"), "")
    testing.expect_value(t, StyleNameOf("a+b"), "")
    testing.expect_value(t, StyleNameOf(" "), "")

    // in the file of the style and in the one that reads it, as one step
    SelectNode(editor, node(document, "a"))
    styleRenameRun(editor, "heading")
    testing.expect(t, strings.contains(document.source, "HEADING := ") && strings.contains(document.source, `"A", &HEADING)`) && strings.contains(styles.source, "return HEADING.size"), document.source)
    testing.expect(t, EditorUndo(editor) && editor.steps_done == 0)
    testing.expect(t, document.source == LAYOUT && strings.contains(styles.source, "return FIRST.size"))
    // a name that is there
    styleRenameRun(editor, "far")
    testing.expect(t, document.source == LAYOUT && editor.message_bad)
    // the program names it
    SelectNode(editor, node(document, "b"))
    styleRenameRun(editor, "second")
    testing.expect(t, document.source == LAYOUT && editor.message_bad)

    // the same word as something else
    at, found := styleWordApart(styles, "FAR_KIND")
    testing.expect(t, found && strings.has_prefix(styles.source[at:], "FAR_KIND }"))
    _, found = styleWordApart(styles, "FAR")
    testing.expect(t, !found)

    // taken away, from the ones that have one
    testing.expect_value(t, StyleTakeOut(document, &editor.files[0].history, {node(document, "a"), node(document, "d")}), StructureError.NONE)
    testing.expect(t, strings.contains(document.source, `"A")`) && strings.contains(document.source, "FIRST := "), document.source)
}

@(test)
test_styles_that_nothing_uses_are_deleted :: proc(t: ^testing.T) {
    painter: ^ui_default.Painter = new(ui_default.Painter)
    editor: ^Editor = new(Editor)
    defer { EditorFree(editor); free(editor); free(painter) }
    SPARE :: "package p\n\nimport ui \"../immediate_ui\"\n\n// SPARE is for later\n//ui:style\n@(rodata)\nSPARE := ui.TextStyle{size = 9}\n"
    EditorInit(editor, painter)
    EditorAdd(editor, "layout.odin", LAYOUT)
    EditorAdd(editor, "styles.odin", STYLES + "\n//ui:style\n@(rodata)\nBOX := ui.BoxStyle{}\n\n//ui:style\n@(rodata)\nABROAD := ui.TextStyle{}\n")
    EditorAdd(editor, "spare.odin", SPARE)
    EditorAdd(editor, "program.odin", PROGRAM)
    EditorAdd(editor, "other/main.odin", "package other\n\nimport p \"..\"\n\nBOX :: 1\nsize :: proc() -> f32 { return p.ABROAD.size }\n")
    EditorOpened(editor)
    document, _ := LayoutIn(&editor.project, nil, "L")
    styles, _ := StyleIn(&editor.project, nil, "FAR")
    spare, _ := StyleIn(&editor.project, nil, "SPARE")
    before: string = strings.clone(styles.source, context.temp_allocator)
    // a comment and the same name in another package are no uses; a call, the program and `p.ABROAD` are
    testing.expect_value(t, strings.join(stylesUnused(editor, document, nil), " ", context.temp_allocator), "TEXT BOX SPARE")
    testing.expect_value(t, strings.join(stylesUnused(editor, document, ui.TextStyle), " ", context.temp_allocator), "TEXT SPARE")

    // one that is used is not deleted, whoever asks. The file that has nothing else loses its import: the compiler refuses one that is not used.
    styleDeleteRun(editor, "FAR NAMED ABROAD")
    testing.expect_value(t, editor.steps_done, 0)
    styleDeleteRun(editor, "TEXT BOX SPARE")
    testing.expect(t, !strings.contains(styles.source, "TEXT :=") && !strings.contains(styles.source, "BOX") && strings.contains(styles.source, "FAR := ") && strings.contains(styles.source, "ABROAD := "), styles.source)
    testing.expect(t, !strings.contains(spare.source, "SPARE :=") && !strings.contains(spare.source, "import"), spare.source)
    testing.expect(t, document.source == LAYOUT && len(stylesUnused(editor, document, nil)) == 0)
    testing.expect(t, EditorUndo(editor) && editor.steps_done == 0, "one undo")
    testing.expect(t, styles.source == before && spare.source == SPARE, styles.source)
}

// The canvas has the sizes of the source: the scale of the editor's own theme makes it bigger with the rest of the editor, once, and the one of the theme that is edited does not
@(test)
test_the_canvas_has_the_scale_of_the_editor_once :: proc(t: ^testing.T) {
    painter: ^ui_default.Painter = new(ui_default.Painter)
    editor: ^Editor = new(Editor)
    defer { EditorFree(editor); free(editor); free(painter) }
    EditorInit(editor, painter)
    canvasTheme(editor).scale = 3
    editor.zoom = 1.5
    painter.scale, painter.density, painter.theme.scale = 1, 2, 1.25
    canvasPainter(editor, painter)
    testing.expect_value(t, ui_default.PainterScale(&editor.canvas_painter), 2 * 1.25 * 1.5)
}
