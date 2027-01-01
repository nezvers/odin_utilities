package ui_editor

// A struct among the arguments of a call (`info` of UiAboutDialog, `card` of UiDeviceCard): a row for each of its fields, with the control an argument of that type has. A field is an
// Argument too, its name is the path ("info.title"), so what reads, sets and takes out an argument works for it. It is written into the literal of the call, by its name.

import ui ".."
import "base:runtime"
import "core:fmt"
import "core:odin/ast"
import "core:reflect"
import "core:strings"

// The fields of an argument that get rows, nil when it is another kind: a size has its own control, a layout of the library is shown with the rows of a container
@(private)
structOfArgument :: proc(about: Argument) -> ^runtime.Type_Info_Struct {
    named, is_named := type_info_of(about.type).variant.(^runtime.Type_Info_Named)
    if !is_named || named.pkg == "ui" { return nil }
    held, _ := named.base.variant.(^runtime.Type_Info_Struct)
    return held
}

@(private)
argumentField :: proc(about: Argument, held: ^runtime.Type_Info_Struct, i: int) -> Argument {
    type: ^runtime.Type_Info = held.types[i]
    field: Argument = {name = fmt.tprintf("%s.%s", about.name, held.names[i]), type = type.id, place = about.place, optional = true, default = "{}"}
    // what a field is that the literal leaves out
    #partial switch variant in reflect.type_info_base(type).variant {
    case ^runtime.Type_Info_Boolean: field.default = "false"
    case ^runtime.Type_Info_String: field.default = `""`
    case ^runtime.Type_Info_Float, ^runtime.Type_Info_Integer: field.default = "0"
    case ^runtime.Type_Info_Enum: for value, k in variant.values { if value == 0 { field.default = fmt.tprintf(".%s", variant.names[k]); break } }
    case ^runtime.Type_Info_Pointer, ^runtime.Type_Info_Slice: field.default = "nil"
    case ^runtime.Type_Info_Procedure: field.default, field.ignored = "nil", true       // the canvas has none of the program
    }
    return field
}

// The argument of a proc with this name, also a field of one ("card.disabled")
@(private)
argumentNamed :: proc(entry: ^Procedure, name: string) -> (Argument, bool) {
    outer, _, inner := strings.partition(name, ".")
    for place in 1 ..< ArgumentCount(entry) {
        about: Argument = ArgumentAt(entry, place)
        if about.name != outer { continue }
        if inner == "" { return about, true }
        held: ^runtime.Type_Info_Struct = structOfArgument(about)
        if held == nil { return {}, false }
        for i in 0 ..< int(held.field_count) { if held.names[i] == inner { return argumentField(about, held, i), true } }
        return {}, false
    }
    return {}, false
}

// "disabled" of "card.disabled"
@(private)
shortName :: proc(name: string) -> string { return name[strings.last_index_byte(name, '.') + 1:] }

// The rows. False when the struct is no literal with named fields: it is typed as source then.
@(private)
structRows :: proc(editor: ^Editor, ctx: ^ui.Context, node_index: int, about: Argument, value: ^ast.Expr) -> bool {
    held: ^runtime.Type_Info_Struct = structOfArgument(about)
    if held == nil { return false }
    if value != nil {
        literal, is_literal := value.derived_expr.(^ast.Comp_Lit)
        if !is_literal { return false }
        for element in literal.elems { if _, is_pair := element.derived_expr.(^ast.Field_Value); !is_pair { return false } }
    }
    if row(ctx, titleOf(about.name)) { argumentMark(editor, ctx, about, value != nil, true) }
    for i in 0 ..< int(held.field_count) {
        field: Argument = argumentField(about, held, i)
        given: ^ast.Expr = ArgumentFind(editor.interpreter.document.nodes[node_index].call, field.place, field.name)
        if field.ignored && given == nil { continue }
        argumentRow(editor, ctx, node_index, field, given)
    }
    return true
}

// Sets a field. A call that leaves the struct out gets one with this field only.
@(private)
structFieldSet :: proc(document: ^Document, history: ^History, node: int, place: int, name: string, text: string) -> StructureError {
    outer, _, inner := strings.partition(name, ".")
    call: ^ast.Call_Expr = document.nodes[node].call
    if call == nil { return .NOT_POSSIBLE }
    value: ^ast.Expr = ArgumentFind(call, place, outer)
    if value == nil { return ArgumentSet(document, history, node, place, outer, fmt.tprintf("{{%s = %s}}", inner, text)) }
    literal, is_literal := value.derived_expr.(^ast.Comp_Lit)
    if !is_literal { return .NOT_POSSIBLE }
    if pair := literalField(literal, inner); pair != nil { return .NONE if SourceReplace(document, history, spanOf(pair.value.expr_base), text) else .SOURCE }
    // names and places do not mix in a literal
    for element in literal.elems { if _, is_pair := element.derived_expr.(^ast.Field_Value); !is_pair { return .NOT_POSSIBLE } }
    return .NONE if literalAppend(document, history, literal, fmt.tprintf("%s = %s", inner, text)) else .SOURCE
}

// Takes a field out, and the struct with its last one when the call can do without it
@(private)
structFieldTakeOut :: proc(document: ^Document, history: ^History, node: int, name: string) -> StructureError {
    about, known := argumentNamed(ProcedureOf(&document.nodes[node]), name)
    call: ^ast.Call_Expr = document.nodes[node].call
    if !known || call == nil { return .NOT_POSSIBLE }
    outer, _, inner := strings.partition(name, ".")
    value: ^ast.Expr = ArgumentFind(call, about.place, outer)
    if value == nil { return .NOT_POSSIBLE }
    literal, is_literal := value.derived_expr.(^ast.Comp_Lit)
    if !is_literal { return .NOT_POSSIBLE }
    pair: ^ast.Field_Value = literalField(literal, inner)
    if pair == nil { return .NOT_POSSIBLE }
    if whole, _ := argumentNamed(ProcedureOf(&document.nodes[node]), outer); whole.optional && len(literal.elems) == 1 { return ArgumentTakeOut(document, history, node, outer) }
    return .NONE if literalTakeOut(document, history, literal, pair.value) else .SOURCE
}
