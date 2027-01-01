package ui_editor

// The choice of an icon: the ones the library names itself (`.CHECK`), then the other Lucide icons (`ui_default.LucideIcon(.SAVE)`), in a list with a search. And the pictures on the buttons
// of a window (`icons` of UiConfirm and UiWelcome): a row for each button.

import ui ".."
import ui_default "../default_style"
import ui_picker "../widgets/picker"
import icons "../../icon_font"
import "core:fmt"
import "core:odin/ast"
import "core:reflect"
import "core:strings"

LOOK_PACKAGE :: "ui_default."   // as the editor writes it; the edit puts the name there that the file has for it (lookText)

// What can be chosen, made once for a frame
@(private)
IconList :: struct {
    labels: [dynamic]string,
    icons: [dynamic]ui.Icon,
    sources: [dynamic]string,
}

@(private)
iconList :: proc() -> (list: IconList) {
    list = {make([dynamic]string, context.temp_allocator), make([dynamic]ui.Icon, context.temp_allocator), make([dynamic]string, context.temp_allocator)}
    add :: proc(list: ^IconList, name: string, icon: ui.Icon, source: string) {
        append(&list.labels, readable(strings.to_lower(name, context.temp_allocator)))
        append(&list.icons, icon)
        append(&list.sources, source)
    }
    named: [icons.Icon]bool
    for icon in ui.Icon {
        // where the icons of the program begin: it has no picture
        if icon == .USER { continue }
        named[ui_default.IconToLucide(icon)] = true
        name: string = reflect.enum_string(icon)
        add(&list, name, icon, fmt.tprintf(".%s", name))
    }
    for icon in icons.Icon {
        if icon == .NONE || named[icon] { continue }
        name: string = reflect.enum_string(icon)
        add(&list, name, ui_default.LucideIcon(icon), fmt.tprintf("%sLucideIcon(.%s)", LOOK_PACKAGE, name))
    }
    return
}

// The list for one icon, with its picture beside it. `known`: `icon` is what `source` says; an icon of the program is shown as it is written. True with the source of another one.
@(private)
iconChoice :: proc(ctx: ^ui.Context, id: string, list: IconList, icon: ui.Icon, known: bool, source: string) -> (text: string, changed: bool) {
    labels: [dynamic]string = list.labels
    selected: int = -1
    // by the picture: LucideIcon(.FOLDER) is the folder of the library
    if known { for candidate, i in list.icons { if candidate == icon || (icon != .NONE && candidate != .NONE && ui_default.IconToLucide(candidate) == ui_default.IconToLucide(icon)) { selected = i; break } } }
    if selected < 0 {
        labels = make([dynamic]string, context.temp_allocator)
        append(&labels, ..list.labels[:])
        append(&labels, source)
        selected = len(labels) - 1
    }
    before: int = selected
    if ui.UiCombo(ctx, id, labels[:], &selected, {ui.Fixed(160), {}}, 10, icons = list.icons[:]) && selected != before { text, changed = list.sources[selected], true }
    if known && icon != .NONE { ui.UiIcon(ctx, icon, 16) }
    return
}

// A text with the name this file has for the package of the looks
@(private)
lookText :: proc(document: ^Document, text: string) -> (string, StructureError) {
    if !strings.contains(text, LOOK_PACKAGE) { return text, .NONE }
    alias, _, _, found := themeImport(document, libraryName(document))
    if !found { return text, .NOT_POSSIBLE }
    result, _ := strings.replace_all(text, LOOK_PACKAGE, strings.concatenate({alias, "."}, context.temp_allocator), context.temp_allocator)
    return result, .NONE
}

// Adds the import of it when the text needs one
@(private)
lookImport :: proc(document: ^Document, history: ^History, text: string) -> StructureError {
    if !strings.contains(text, LOOK_PACKAGE) { return .NONE }
    _, change, needed, found := themeImport(document, libraryName(document))
    if !found { return .NOT_POSSIBLE }
    return .NONE if !needed || ChangesApply(document, history, {change}) else .SOURCE
}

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
    list: IconList = iconList()
    for button, i in buttons {
        icon: ui.Icon
        known: bool = i >= len(given) || LiteralInto(icon, given[i])
        if row(ctx, ui.UiFormat(ctx, "  %s", shortened(ui.IdSplitName(button), ICON_LABEL_MOST))) {
            if text, changed := iconChoice(ctx, ui.UiFormat(ctx, "##icon_%s_%d", about.name, i), list, icon, known, sources[i]); changed {
                sources[i] = text
                RequestIcons(editor, about, sources)
            }
        }
    }
    return true
}

// Writes the list without the empty places at its end, none at all when nothing is left
@(private)
RequestIcons :: proc(editor: ^Editor, about: Argument, sources: []string) {
    text: string = iconsText(sources)
    if text == "" { RequestArgumentReset(editor, about.name) } else { RequestArgument(editor, about.place, about.name, text) }
}

// "" when no button has an icon
@(private)
iconsText :: proc(sources: []string) -> string {
    count: int = len(sources)
    for count > 0 && strings.trim_prefix(sources[count - 1], "ui.Icon") == ".NONE" { count -= 1 }
    return fmt.tprintf("{{%s}}", strings.join(sources[:count], ", ", context.temp_allocator)) if count > 0 else ""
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
