package ui_editor

// An argument that points at the state (`&s.volume`, `s.names[:]`) is chosen from the fields of the state that have its type, or a new field is made for it.

import ui ".."
import "base:runtime"
import "core:fmt"
import "core:odin/ast"
import "core:odin/tokenizer"
import "core:reflect"
import "core:strings"

// Is it a place of the state by its type: a pointer or a list?
@(private)
argumentPoints :: proc(about: Argument) -> bool {
    #partial switch variant in reflect.type_info_base(type_info_of(about.type)).variant {
    case ^runtime.Type_Info_Pointer: return variant.elem != nil         // not a rawptr
    case ^runtime.Type_Info_Slice: return true
    }
    return false
}

// What a call writes for a field of the state, "" when the type of the field does not fit
@(private)
fieldSource :: proc(document: ^Document, about: Argument, type: ^ast.Expr, state: string, field: string) -> string {
    fits :: proc(document: ^Document, type: ^ast.Expr, wanted: typeid, list: typeid) -> bool {
        if SpanText(document, spanOf(type.expr_base)) == fmt.tprintf("%v", wanted) { return true }
        entry: ^NativeEntry = nativeEntry(document, type, list != nil)
        return entry != nil && entry.type == (list if list != nil else wanted)
    }
    #partial switch variant in reflect.type_info_base(type_info_of(about.type)).variant {
    case ^runtime.Type_Info_Pointer:
        if fits(document, type, variant.elem.id, nil) { return fmt.tprintf("&%s.%s", state, field) }
    case ^runtime.Type_Info_Slice:
        #partial switch value in type.derived_expr {
        case ^ast.Array_Type:
            if fits(document, value.elem, variant.elem.id, about.type) { return fmt.tprintf("%s.%s" if value.len == nil else "%s.%s[:]", state, field) }
        case ^ast.Dynamic_Array_Type:
            if fits(document, value.elem, variant.elem.id, about.type) { return fmt.tprintf("%s.%s[:]", state, field) }
        }
    }
    return ""
}

// The type a new field for an argument gets, as this file writes it. "" when it cannot be said.
@(private)
fieldType :: proc(document: ^Document, entry: ^Procedure, about: Argument) -> string {
    #partial switch variant in reflect.type_info_base(type_info_of(about.type)).variant {
    case ^runtime.Type_Info_Pointer:
        if _, is_named := variant.elem.variant.(^runtime.Type_Info_Named); !is_named { return fmt.tprintf("%v", variant.elem.id) }
        for &native in NATIVES {
            if native.list || native.type != variant.elem.id { continue }
            if alias, imported := familyAlias(document, native.family); imported { return fmt.tprintf("%s.%s", alias, native.name) }
        }
    case ^runtime.Type_Info_Slice:
        if variant.elem.id == string { return "[]string" }
        // the list a widget is made of: what a new one gets ("[64]u8")
        return familyText(document, entry.field, entry.family) if strings.has_prefix(entry.field, "[") else ""
    }
    return ""
}

// A name for the field: the one of the element, with the argument when that is not the first place it points at ("bold_checked", "email_length")
@(private)
fieldNameFor :: proc(node: ^Node, about: Argument) -> string {
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    shown, _, _ := strings.partition(node.name, "##")
    for letter in transmute([]u8)shown {
        switch letter {
        case 'a' ..= 'z', '0' ..= '9': strings.write_byte(&builder, letter)
        case 'A' ..= 'Z': strings.write_byte(&builder, letter + 'a' - 'A')
        case: if text := strings.to_string(builder); text != "" && !strings.has_suffix(text, "_") { strings.write_byte(&builder, '_') }
        }
    }
    name: string = strings.trim_suffix(strings.to_string(builder), "_")
    if name == "" || (name[0] >= '0' && name[0] <= '9') { return about.name }
    entry: ^Procedure = ProcedureOf(node)
    for place in 1 ..< about.place { if argumentPoints(ArgumentAt(entry, place)) { return fmt.tprintf("%s_%s", name, about.name) } }
    if about.optional { return fmt.tprintf("%s_%s", name, about.name) }
    for kind in tokenizer.Token_Kind.B_Keyword_Begin ..= tokenizer.Token_Kind.B_Keyword_End {
        if tokenizer.tokens[kind] == name { return fmt.tprintf("%s_%s", name, about.name) }
    }
    return name
}

// The list of a row: what the call has now, the fields that fit, nothing when it can be left out, and a new one
@(private)
fieldChoice :: proc(editor: ^Editor, ctx: ^ui.Context, id: string, node: ^Node, about: Argument, source: string) {
    document: ^Document = editor.interpreter.document
    layout: ^LayoutFunction = layoutNow(editor)
    state_document, state := StructIn(&editor.project, document, layout.state_type)
    labels: [dynamic]string = make([dynamic]string, context.temp_allocator)
    sources: [dynamic]string = make([dynamic]string, context.temp_allocator)
    selected: int = -1
    if about.optional {
        append(&labels, "none")
        append(&sources, "")
        if source == "" || source == "nil" { selected = 0 }
    }
    if state != nil {
        for field in state.type.fields.list {
            for field_name in field.names {
                written: string = fieldSource(state_document, about, field.type, layout.state_name, lastName(field_name))
                if written == "" { continue }
                if written == source { selected = len(labels) }
                append(&labels, lastName(field_name))
                append(&sources, written)
            }
        }
    }
    if selected < 0 && source != "" {
        // something else, such as `&item.done` of a loop
        selected = len(labels)
        append(&labels, source)
        append(&sources, source)
    }
    fields: int = len(labels)
    if state != nil && state_document == document && fieldType(document, ProcedureOf(node), about) != "" { append(&labels, "New field") }
    before: int = selected
    if !ui.UiDropdown(ctx, id, labels[:], &selected, {ui.Grow(), {}}) || selected == before { return }
    if selected == fields {
        editor.edit = {kind = .ARGUMENT_FIELD, field = strings.clone(about.name, context.temp_allocator), place = about.place}
    } else if sources[selected] == "" {
        RequestArgumentReset(editor, about.name)
    } else {
        RequestArgument(editor, about.place, about.name, sources[selected])
    }
}

// Makes a field of the state for an argument of an element and gives it to the call: one step
ArgumentFieldAdd :: proc(project: ^Project, document: ^Document, history: ^History, layout_name: string, node: int, place: int) -> StructureError {
    entry: ^Procedure = ProcedureOf(&document.nodes[node])
    layout: ^LayoutFunction = LayoutFind(document, layout_name)
    if layout == nil || place < 1 || place >= ArgumentCount(entry) { return .NOT_POSSIBLE }
    about: Argument = ArgumentAt(entry, place)
    type: string = fieldType(document, entry, about)
    if type == "" { return .NOT_POSSIBLE }
    _, state := StructIn(project, document, layout.state_type)
    if state == nil || StructFind(document, layout.state_type) == nil { return .OTHER_FILE }
    field: string = fieldNameFree(state, fieldNameFor(&document.nodes[node], about))
    state_name: string = strings.clone(layout.state_name, context.temp_allocator)
    before: int = history.done
    if error := StateFieldAdd(document, history, strings.clone(layout.state_type, context.temp_allocator), field, type); error != .NONE { return error }
    // the field moved the bytes, not the tree; the file says how the type is used: a list with a length is cut
    text: string
    for known in StructFind(document, LayoutFind(document, layout_name).state_type).type.fields.list {
        for name in known.names { if lastName(name) == field { text = fieldSource(document, about, known.type, state_name, field) } }
    }
    error: StructureError = ArgumentSet(document, history, node, place, about.name, text) if text != "" else .NOT_POSSIBLE
    if error != .NONE { for history.done > before { Undo(document, history) } } else { stepJoin(history, before) }
    return error
}
