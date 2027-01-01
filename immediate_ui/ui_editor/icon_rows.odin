package ui_editor

// The pictures on the buttons of a window (`icons` of UiConfirm and UiWelcome): a row for each button with the choice of its icon.

import ui ".."
import ui_picker "../widgets/picker"
import "core:fmt"
import "core:odin/ast"
import "core:reflect"
import "core:strings"

ICON_LABEL_MOST :: 13           // letters of a button that fit before the choice

// False when the list or the buttons are decided by the program: the source is typed then
@(private)
iconRows :: proc(editor: ^Editor, ctx: ^ui.Context, node_index: int, about: Argument, value: ^ast.Expr) -> bool {
    document: ^Document = editor.interpreter.document
    given: []^ast.Expr
    if value != nil && lastName(value) != "nil" {
        literal, is_literal := value.derived_expr.(^ast.Comp_Lit)
        if !is_literal { return false }
        given = literal.elems
    }
    buttons: []string = buttonsOf(editor, &document.nodes[node_index])
    if len(buttons) == 0 { return false }
    // what is written for each button; what the list says for more of them stays
    sources: []string = make([]string, max(len(buttons), len(given)), context.temp_allocator)
    for &source, i in sources { source = SpanText(document, spanOf(given[i].expr_base)) if i < len(given) else ".NONE" }
    if row(ctx, titleOf(about.name)) { argumentMark(editor, ctx, about, value != nil, true) }
    names: []string = reflect.enum_field_names(ui.Icon)
    for button, i in buttons {
        icon: ui.Icon
        known: bool = i >= len(given) || LiteralInto(icon, given[i])
        selected: int = -1
        labels: [dynamic]string = make([dynamic]string, context.temp_allocator)
        for name, k in names {
            // the last one is where the icons of the program begin: it has no picture
            if name == "USER" { continue }
            if known && reflect.enum_field_values(ui.Icon)[k] == reflect.Type_Info_Enum_Value(icon) { selected = len(labels) }
            append(&labels, readable(strings.to_lower(name, context.temp_allocator)))
        }
        // an icon of the program is shown as it is written
        if selected < 0 {
            selected = len(labels)
            append(&labels, sources[i])
        }
        before: int = selected
        if row(ctx, ui.UiFormat(ctx, "  %s", shortened(ui.IdSplitName(button), ICON_LABEL_MOST))) {
            if ui.UiDropdown(ctx, ui.UiFormat(ctx, "##icon_%s_%d", about.name, i), labels[:], &selected, {ui.Fixed(130), {}}) && selected != before {
                sources[i] = fmt.tprintf(".%s", names[selected])
                RequestIcons(editor, about, sources)
            }
            if known && icon != .NONE { ui.UiIcon(ctx, icon, 16) }
        }
    }
    return true
}

// Writes the list without the empty places at its end, none at all when nothing is left
@(private)
RequestIcons :: proc(editor: ^Editor, about: Argument, sources: []string) {
    count: int = len(sources)
    for count > 0 && strings.trim_prefix(sources[count - 1], "ui.Icon") == ".NONE" { count -= 1 }
    if count == 0 { RequestArgumentReset(editor, about.name); return }
    RequestArgument(editor, about.place, about.name, fmt.tprintf("{{%s}}", strings.join(sources[:count], ", ", context.temp_allocator)))
}

// The texts of the buttons a call makes, nil when they are not known
@(private)
buttonsOf :: proc(editor: ^Editor, node: ^Node) -> []string {
    entry: ^Procedure = ProcedureOf(node)
    call: Call = {interpreter = &editor.interpreter, node = node}
    // what cannot be read was said by the canvas already
    said: string = editor.interpreter.problem
    defer editor.interpreter.problem = said
    for place in 1 ..< ArgumentCount(entry) {
        about: Argument = ArgumentAt(entry, place)
        expression: ^ast.Expr = ArgumentFind(node.call, place, about.name)
        if expression == nil { continue }
        if about.type == []string { return textsOf(&call, expression, about.name) }
        if about.type != ui_picker.WelcomeInfo { continue }
        literal, is_literal := expression.derived_expr.(^ast.Comp_Lit)
        if !is_literal { return nil }
        for element in literal.elems {
            if pair, is_pair := element.derived_expr.(^ast.Field_Value); is_pair && lastName(pair.field) == "actions" { return textsOf(&call, pair.value, "actions") }
        }
    }
    return nil
}

@(private)
shortened :: proc(text: string, most: int) -> string {
    count: int
    for _, at in text {
        if count == most { return fmt.tprintf("%s...", strings.trim_space(text[:at])) }
        count += 1
    }
    return text
}
