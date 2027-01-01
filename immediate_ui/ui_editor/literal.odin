package ui_editor

// A composite literal of the source as a value of its type, by reflection: `ui.BoxStyle{padding = {8, 8, 4, 4}, fill = {role = .ACCENT}}` fills a BoxStyle. One proc for every style, so a
// field that is added to a style needs nothing here.

import ui ".."
import ui_default "../default_style"
import icons "../../icon_font"
import "base:runtime"
import "core:odin/ast"
import "core:reflect"
import "core:strconv"

// Fills `target` from an expression; what the literal does not name stays as it was. False when a part of it is not understood (the rest is filled).
LiteralInto :: proc(target: any, expression: ^ast.Expr) -> bool {
    // the helpers for sizes and paddings are a call
    if call, is_call := expression.derived_expr.(^ast.Call_Expr); is_call { return helperInto(target, call) }
    info: ^runtime.Type_Info = reflect.type_info_base(type_info_of(target.id))
    #partial switch variant in info.variant {
    case ^runtime.Type_Info_Struct:
        literal, is_literal := expression.derived_expr.(^ast.Comp_Lit)
        if !is_literal { return false }
        ok: bool = true
        for element, i in literal.elems {
            if pair, is_pair := element.derived_expr.(^ast.Field_Value); is_pair {
                field: any = reflect.struct_field_value_by_name(target, lastName(pair.field), true)
                if field.data == nil || !LiteralInto(field, pair.value) { ok = false }
            } else if i < int(variant.field_count) {
                field: any = {rawptr(uintptr(target.data) + variant.offsets[i]), variant.types[i].id}
                if !LiteralInto(field, element) { ok = false }
            } else {
                ok = false
            }
        }
        return ok
    case ^runtime.Type_Info_Array:
        literal, is_literal := expression.derived_expr.(^ast.Comp_Lit)
        if !is_literal || len(literal.elems) > variant.count { return false }
        for element, i in literal.elems {
            if !LiteralInto({rawptr(uintptr(target.data) + uintptr(i * variant.elem_size)), variant.elem.id}, element) { return false }
        }
        return true
    case ^runtime.Type_Info_Enumerated_Array:
        literal, is_literal := expression.derived_expr.(^ast.Comp_Lit)
        if !is_literal { return false }
        ok: bool = true
        for element in literal.elems {
            pair, is_pair := element.derived_expr.(^ast.Field_Value)
            if !is_pair { return false }
            index, found := enumNumber(variant.index, pair.field)
            place: i64 = index - i64(variant.min_value)
            if !found || place < 0 || place >= i64(variant.count) || !LiteralInto({rawptr(uintptr(target.data) + uintptr(place) * uintptr(variant.elem_size)), variant.elem.id}, pair.value) { ok = false }
        }
        return ok
    case ^runtime.Type_Info_Enum:
        number, found := enumNumber(info, expression)
        return found && bytesInto(target, number, variant.base.size)
    case ^runtime.Type_Info_Bit_Set:
        literal, is_literal := expression.derived_expr.(^ast.Comp_Lit)
        if !is_literal { return false }
        bits: i64
        for element in literal.elems {
            number, found := enumNumber(variant.elem, element)
            if !found { return false }
            bits |= 1 << u64(number - variant.lower)
        }
        return bytesInto(target, bits, info.size)
    case ^runtime.Type_Info_Boolean:
        name: string = lastName(expression)
        if name != "true" && name != "false" { return false }
        (cast(^bool)target.data)^ = name == "true"
        return true
    case ^runtime.Type_Info_Float, ^runtime.Type_Info_Integer:
        number, found := literalNumber(expression)
        if !found { return false }
        if _, is_float := info.variant.(^runtime.Type_Info_Float); is_float {
            switch info.size {
            case 4: (cast(^f32)target.data)^ = f32(number)
            case 8: (cast(^f64)target.data)^ = number
            case: return false
            }
            return true
        }
        return bytesInto(target, i64(number), info.size)
    }
    return false
}

@(private)
literalNumber :: proc(expression: ^ast.Expr) -> (f64, bool) {
    #partial switch value in expression.derived_expr {
    case ^ast.Basic_Lit: return strconv.parse_f64(value.tok.text)
    case ^ast.Unary_Expr:
        if value.op.kind != .Sub { return 0, false }
        number, ok := literalNumber(value.expr)
        return -number, ok
    }
    return 0, false
}

@(private)
enumNumber :: proc(type: ^runtime.Type_Info, expression: ^ast.Expr) -> (i64, bool) {
    name: string = lastName(expression)
    if implicit, is_implicit := expression.derived_expr.(^ast.Implicit_Selector_Expr); is_implicit { name = implicit.field.name }
    base: ^runtime.Type_Info = reflect.type_info_base(type)
    variant, is_enum := base.variant.(^runtime.Type_Info_Enum)
    if !is_enum { return 0, false }
    for candidate, i in variant.names {
        if candidate == name { return i64(variant.values[i]), true }
    }
    return 0, false
}

// The low bytes of a number (little endian, as every target the editor runs on)
@(private)
bytesInto :: proc(target: any, number: i64, size: int) -> bool {
    if size > 8 { return false }
    bytes: [8]u8 = transmute([8]u8)number
    runtime.mem_copy(target.data, &bytes, size)
    return true
}

@(private)
helperInto :: proc(target: any, call: ^ast.Call_Expr) -> bool {
    if target.id == ui.Icon {
        // ui_default.LucideIcon(.SAVE)
        picture: icons.Icon
        if lastName(call.expr) != "LucideIcon" || len(call.args) != 1 || !LiteralInto(picture, call.args[0]) { return false }
        (cast(^ui.Icon)target.data)^ = ui_default.LucideIcon(picture)
        return true
    }
    numbers: [2]f32
    for expression, i in call.args {
        place: int = i
        value: ^ast.Expr = expression
        if pair, is_pair := expression.derived_expr.(^ast.Field_Value); is_pair {
            place = 1 if lastName(pair.field) == "max" || lastName(pair.field) == "y" else 0
            value = pair.value
        }
        number, ok := literalNumber(value)
        if !ok || place >= len(numbers) { return false }
        numbers[place] = f32(number)
    }
    switch &value in target {
    case ui.SizingAxis:
        switch lastName(call.expr) {
        case "Fit": value = ui.Fit(numbers[0], numbers[1])
        case "Grow": value = ui.Grow(numbers[0], numbers[1])
        case "Fixed": value = ui.Fixed(numbers[0])
        case "Percent": value = ui.Percent(numbers[0])
        case: return false
        }
        return true
    case ui.Padding:
        switch lastName(call.expr) {
        case "PaddingAll": value = ui.PaddingAll(numbers[0])
        case "PaddingXY": value = ui.PaddingXY(numbers[0], numbers[1])
        case: return false
        }
        return true
    }
    return false
}
