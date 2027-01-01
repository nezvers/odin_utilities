#+build !js
package ui_editor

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
