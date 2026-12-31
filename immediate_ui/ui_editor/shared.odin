package ui_editor

// The shared styles of a project: what its buttons, rows and panels have before a call gives them a style of their own. One proc of the source, which the program calls once with its style:
//
//     //ui:shared
//     SharedStyles :: proc(parts: ^ui.PartStyles) {
//         ui.UiStyleOver(&parts.button[.PRIMARY], &PRIMARY)
//     }

import ui ".."
import "core:fmt"
import "core:odin/ast"
import "core:strings"

TAG_SHARED :: "ui:shared"

// One line of the proc: a style of the source over a shared one
SharedStyle :: struct {
    path: string,           // "button[PRIMARY]"
    style_name: string,
}

@(private)
sharedRead :: proc(document: ^Document, declaration: ^ast.Value_Decl) {
    literal, is_procedure := declaration.values[0].derived_expr.(^ast.Proc_Lit)
    if !is_procedure || literal.body == nil { return }
    block, is_block := literal.body.derived_stmt.(^ast.Block_Stmt)
    if !is_block { return }
    document.shared_name = lastName(declaration.names[0])
    document.shared_span = spanOf(declaration.node)
    if fields := literal.type.params.list; len(fields) > 0 && len(fields[0].names) > 0 { document.shared_parameter = lastName(fields[0].names[0]) }
    document.shared_close = block.close.offset
    for statement in block.stmts {
        if assignment, is_assignment := statement.derived_stmt.(^ast.Assign_Stmt); is_assignment { widgetLayoutRead(document, assignment) }
        expression, is_expression := statement.derived_stmt.(^ast.Expr_Stmt)
        if !is_expression { continue }
        call, is_call := expression.expr.derived_expr.(^ast.Call_Expr)
        if !is_call || lastName(call.expr) != "UiStyleOver" || len(call.args) != 2 { continue }
        under, is_under := call.args[0].derived_expr.(^ast.Unary_Expr)
        over, is_over := call.args[1].derived_expr.(^ast.Unary_Expr)
        if !is_under || !is_over { continue }
        path: string
        #partial switch place in under.expr.derived_expr {
        case ^ast.Selector_Expr: path = place.field.name
        case ^ast.Index_Expr:
            variant, is_variant := place.index.derived_expr.(^ast.Implicit_Selector_Expr)
            if is_variant { path = fmt.aprintf("%s[%s]", lastName(place.expr), variant.field.name) }
        }
        if path != "" { append(&document.shared, SharedStyle{path, lastName(over.expr)}) }
    }
}

// Puts the shared styles of the project over the ones of a style: `parts` as the style made them. Run it again on a fresh copy after an edit.
SharedApply :: proc(project: ^Project, parts: ^ui.PartStyles) -> (problem: string) {
    for document in project.documents {
        for shared in document.shared {
            place: any = ValueAt(parts^, shared.path)
            _, style := StyleIn(project, document, shared.style_name)
            if place == nil || style == nil {
                problem = shared.style_name
                continue
            }
            // words, so every field is aligned
            value: rawptr = raw_data(make([]u64, type_info_of(place.id).size / 8 + 1, context.temp_allocator))
            if !LiteralInto({value, place.id}, style.literal) { problem = shared.style_name }
            ui.StyleOver(place.data, value, place.id)
        }
    }
    return
}

// The style of the source that goes over a shared one, "" when the project has none yet
SharedStyleName :: proc(project: ^Project, path: string) -> (document: ^Document, style_name: string) {
    for candidate in project.documents {
        for shared in candidate.shared {
            if shared.path == path { return candidate, shared.style_name }
        }
    }
    return nil, ""
}

// Sets a property of the shared style of a widget, so all of its kind follow. The style, its line and the proc are made in `document` when the project has none. One step of the undo.
SharedPropertySet :: proc(project: ^Project, document: ^Document, history: ^History, part: ^PartRef, field: string, value: any) -> StructureError {
    if part.shared == "" { return .NOT_POSSIBLE }
    before: int = history.done
    holder, name := SharedStyleName(project, part.shared)
    // the history is the one of a file: a style in another file is changed there
    if holder != nil && holder != document { return .OTHER_FILE }
    style_name: string = strings.clone(name, context.temp_allocator)
    path: string = part.path
    type: typeid = sharedType(part.shared)
    if style_name == "" {
        plain, _ := strings.replace_all(strings.trim_suffix(part.shared, "]"), "[", "_", context.temp_allocator)
        style_name = styleNameFree(document, fmt.tprintf("SHARED_%s", strings.trim_suffix(plain, "_PLAIN")))
        if !sharedAdd(document, history, part.shared, style_name, type) { return .SOURCE }
    }
    if !StylePropertySet(document, history, style_name, path, field, value) {
        for history.done > before { Undo(document, history) }
        return .SOURCE
    }
    stepJoin(history, before)
    return .NONE
}

@(private)
sharedType :: proc(path: string) -> typeid {
    @(static) parts: ui.PartStyles
    place: any = ValueAt(parts, path)
    return place.id if place != nil else nil
}

@(private)
sharedAdd :: proc(document: ^Document, history: ^History, path: string, style_name: string, type: typeid) -> bool {
    library: string = libraryName(document)
    ending: string = lineEnding(document)
    place: string = path
    if open := strings.index_byte(path, '['); open >= 0 { place = fmt.tprintf("%s[.%s", path[:open], path[open + 1:]) }
    style: string = strings.concatenate({"//", TAG_STYLE, ending, "@(rodata)", ending, style_name, " := ", library, fmt.tprint(type), "{}", ending, ending}, context.temp_allocator)
    return sharedLineAdd(document, history, style, fmt.tprintf("%sUiStyleOver(&PARTS.%s, &%s)", library, place, style_name))
}

// Adds a line at the end of the proc, and what it names (`above`) before it. PARTS in the line is what the proc calls its parameter; a line that starts with a field is one of it.
@(private)
sharedLineAdd :: proc(document: ^Document, history: ^History, above_text: string, wanted: string) -> bool {
    library: string = libraryName(document)
    ending: string = lineEnding(document)
    // a new proc calls its parameter parts
    parameter: string = "parts"
    if document.shared_name != "" { parameter = document.shared_parameter }
    text_line, _ := strings.replace_all(wanted, "PARTS", parameter, context.temp_allocator)
    if strings.has_prefix(wanted, "layouts.") { text_line = fmt.tprintf("%s.%s", parameter, wanted) }
    line: string = strings.concatenate({INDENT, text_line, ending}, context.temp_allocator)
    if document.shared_name != "" {
        above: int = declarationStart(document, document.shared_span.start)
        close: int = lineStart(document, document.shared_close)
        // `{}` on one line
        if close <= document.shared_span.start {
            return ChangesApply(document, history, {{{above, above}, above_text}, {{document.shared_close, document.shared_close}, strings.concatenate({ending, line}, context.temp_allocator)}})
        }
        return ChangesApply(document, history, {{{above, above}, above_text}, {{close, close}, line}})
    }
    // a new proc at the end of the file
    end: int = len(document.source)
    gap: string = ending if strings.has_suffix(document.source, "\n") else strings.concatenate({ending, ending}, context.temp_allocator)
    text: string = strings.concatenate({gap, above_text, "//", TAG_SHARED, ending, "SharedStyles :: proc(parts: ^", library, "PartStyles) {", ending, line, "}", ending}, context.temp_allocator)
    return SourceReplace(document, history, {end, end}, text)
}
