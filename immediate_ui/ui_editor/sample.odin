package ui_editor

// Sample values for the state of a layout, made from the declaration of its struct: what the canvas shows until the person types something else.

import "core:fmt"
import "core:odin/ast"
import "core:strconv"
import "core:strings"

SAMPLE_ITEMS :: 3           // how many elements a list of the state gets

@(private)
clone :: proc(text: string) -> string { return strings.clone(text) }

@(private)
elementPath :: proc(path: string, index: int) -> string { return fmt.tprintf("%s[%d]", path, index) }

// Gives every field of the state that has no value yet a sample. A struct of a widget family is made by families.odin. A field whose type is not known here (a type of another package, a pointer to the program's data) is left out: a layout that
// reads it says so in Interpreter.problem.
SampleMake :: proc(interpreter: ^Interpreter) {
    layout: ^LayoutFunction = LayoutFind(interpreter.document, interpreter.layout)
    if layout == nil { return }
    document, type := StructIn(interpreter.project, interpreter.document, layout.state_type)
    if type != nil { structSample(interpreter, document, type.type, "", 0) }
}

@(private)
structSample :: proc(interpreter: ^Interpreter, document: ^Document, type: ^ast.Struct_Type, prefix: string, depth: int) {
    if depth > 6 { return }                     // a struct that holds itself through a slice
    for field in type.fields.list {
        for field_name in field.names {
            name: string = lastName(field_name)
            fieldSample(interpreter, document, field.type, name if prefix == "" else fmt.tprintf("%s.%s", prefix, name), name, depth)
        }
    }
}

@(private)
fieldSample :: proc(interpreter: ^Interpreter, document: ^Document, type: ^ast.Expr, path: string, name: string, depth: int) {
    known: bool = path in interpreter.state
    #partial switch value in type.derived_expr {
    case ^ast.Ident:
        switch value.name {
        case "bool", "b8", "b32": if !known { StateSet(interpreter, path, false) }
        case "string": if !known { StateSet(interpreter, path, readable(name)) }
        case "f16", "f32", "f64": if !known { StateSet(interpreter, path, f64(0.5)) }
        case "int", "uint", "i8", "i16", "i32", "i64", "u8", "u16", "u32", "u64": if !known { StateSet(interpreter, path, f64(0)) }
        case:
            in_document, found := StructIn(interpreter.project, document, value.name)
            if found != nil { structSample(interpreter, in_document, found.type, path, depth + 1) }
        }
    case ^ast.Selector_Expr:
        if entry := nativeEntry(document, type); entry != nil { nativeSample(interpreter, path, entry) }
    case ^ast.Pointer_Type:
        fieldSample(interpreter, document, value.elem, path, name, depth)
    case ^ast.Dynamic_Array_Type:
        if entry := nativeEntry(document, value.elem, true); entry != nil {
            nativeSample(interpreter, path, entry)
            return
        }
        listSample(interpreter, document, value.elem, path, name, depth, SAMPLE_ITEMS)
    case ^ast.Array_Type:
        if entry := nativeEntry(document, value.elem, true); entry != nil {
            nativeSample(interpreter, path, entry)
            return
        }
        // bytes are the buffer of a text field
        if lastName(value.elem) == "u8" {
            if !known { StateSet(interpreter, path, new(SampleText)) }
            return
        }
        count: int = SAMPLE_ITEMS
        if value.len != nil {
            if literal, is_literal := value.len.derived_expr.(^ast.Basic_Lit); is_literal { count = strconv.parse_int(literal.tok.text) or_else SAMPLE_ITEMS }
        }
        listSample(interpreter, document, value.elem, path, name, depth, min(count, 64))
    }
}

@(private)
listSample :: proc(interpreter: ^Interpreter, document: ^Document, element: ^ast.Expr, path: string, name: string, depth: int, count: int) {
    list, known := interpreter.state[path].(SampleList)
    if !known {
        list = {count}
        StateSet(interpreter, path, list)
    }
    // an empty list has the values of one element: what is in its loop can be shown (Interpreter.forced)
    for i in 0 ..< max(list.count, 1) {
        fieldSample(interpreter, document, element, elementPath(path, i), fmt.tprintf("%s_%d", singular(name), i + 1), depth + 1)
    }
}

@(private)
singular :: proc(name: string) -> string {
    if strings.has_suffix(name, "ies") { return fmt.tprintf("%sy", name[:len(name) - 3]) }
    return strings.trim_suffix(name, "s")
}

// "last_name" is shown as "Last name"
@(private)
readable :: proc(name: string) -> string {
    if name == "" { return "" }
    spaced, _ := strings.replace_all(name, "_", " ", context.temp_allocator)
    return fmt.tprintf("%s%s", strings.to_upper(spaced[:1], context.temp_allocator), spaced[1:])
}
