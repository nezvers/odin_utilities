package ui_editor

// Where a property of an element comes from: its own style, the shared style of the widget it is a part of, or the defaults of the theme. The program keeps none of that: an element has two pointers
// to styles, and which literal of the source each belongs to is found by its address in the interpreter's styles and in the tables of the style.

import ui ".."
import "base:runtime"
import "core:fmt"
import "core:odin/ast"
import "core:reflect"
import "core:strings"

Origin :: enum u8 {
    DEFAULT,        // of the theme, or of the layout
    SHARED,         // the style every widget of this kind has
    OWN,
}

// The styles behind one element
PartRef :: struct {
    from: NodeRef,
    element: int,               // on the canvas, NODE_NONE for a part that is not on the screen
    type: typeid,               // BoxStyle, TextStyle or IconStyle
    path: string,               // of the part in the style of its widget: "label"; "" when the style is the one of the part itself
    widget_type: typeid,        // ButtonStyle for the label of a button
    style_name: string,         // its own style in the source, "" when the call has none
    shared: string,             // where the shared style is in ui.PartStyles: "button[PLAIN]", "" when there is none
    own, base: rawptr,
}

// The styles of an element of the last frame. False for an element that has none (a plot, a widget that is drawn whole by a proc).
PartOf :: proc(interpreter: ^Interpreter, ctx: ^ui.Context, element_index: int) -> (part: PartRef, ok: bool) {
    if element_index < 0 || element_index >= min(ctx.element_count, len(interpreter.element_nodes)) { return }
    element: ^ui.Element = &ctx.elements[element_index]
    part.from, part.element = interpreter.element_nodes[element_index], element_index
    if part.from.document == nil { return }
    info: ui.PartInfo = element.text.config.part if element.is_text else element.decl.draw.part
    part.own, part.base = info.own, info.base
    parts: ^ui.PartStyles = &ctx.style.parts
    if element.is_text {
        part.type = ui.TextStyle
    } else {
        part.type = ui.BoxStyle
        #partial switch element.decl.draw.kind {
        case .PART_ICON: part.type = ui.IconStyle
        // looked up when they are drawn
        case .PANEL: part.base = &parts.panel[ui.PanelVariantOf(&element.decl.draw)]
        case .SEPARATOR: part.base = &parts.separator
        case .MENU_BAR: part.base = &parts.menu_bar
        case .TEXT_FIELD, .TEXT_AREA: part.base = &parts.field
        }
    }
    if part.base != nil { part.shared, part.path, part.widget_type = SharedPathOf(parts, part.base, part.type) }
    if part.own != nil {
        used: string = CallStyleName(&part.from.document.nodes[part.from.node])
        for name, value in interpreter.styles {
            offset: int = int(uintptr(part.own)) - int(uintptr(value.data))
            if offset < 0 || offset >= type_info_of(value.id).size { continue }
            // an element that the layout of the widget has with a style of its own: it is changed in that layout, not at the call
            if name != used { return part, false }
            part.style_name = name
            part.path, _ = fieldAt(type_info_of(value.id), offset, part.type)
            part.widget_type = value.id
            break
        }
    }
    if part.widget_type == nil { part.widget_type = part.type }
    if part.widget_type == ui.BoxStyle || part.widget_type == ui.TextStyle || part.widget_type == ui.IconStyle { part.path = "" }
    // an element that has no style at all (the text of a UiLabel) cannot be given one, and the box around the tabs of a bar is none of the parts of their style
    entry: ^Procedure = ProcedureOf(&part.from.document.nodes[part.from.node])
    return part, part.own != nil || part.base != nil || (entry != nil && entry.style == part.type)
}

// The path of the field of a type at an offset: "box", "label", "knob"
@(private)
fieldAt :: proc(info: ^runtime.Type_Info, offset: int, wanted: typeid) -> (path: string, ok: bool) {
    if info.id == wanted { return "", offset == 0 }
    structure, is_struct := reflect.type_info_base(info).variant.(^runtime.Type_Info_Struct)
    if !is_struct { return "", false }
    for i in 0 ..< int(structure.field_count) {
        start: int = int(structure.offsets[i])
        if offset < start || offset >= start + structure.types[i].size { continue }
        inner, found := fieldAt(structure.types[i], offset - start, wanted)
        if !found { return "", false }
        return structure.names[i] if inner == "" else fmt.tprintf("%s.%s", structure.names[i], inner), true
    }
    return "", false
}

// Where a pointer into the shared styles is: the style of the widget ("button[PLAIN]") and the part in it ("label")
SharedPathOf :: proc(parts: ^ui.PartStyles, at: rawptr, wanted: typeid) -> (shared: string, path: string, widget_type: typeid) {
    offset: int = int(uintptr(at)) - int(uintptr(parts))
    if offset < 0 || offset >= size_of(ui.PartStyles) { return }
    structure: ^runtime.Type_Info_Struct = reflect.type_info_base(type_info_of(ui.PartStyles)).variant.(^runtime.Type_Info_Struct)
    for i in 0 ..< int(structure.field_count) {
        start: int = int(structure.offsets[i])
        type: ^runtime.Type_Info = structure.types[i]
        if offset < start || offset >= start + type.size { continue }
        shared = structure.names[i]
        rest: int = offset - start
        if array, is_array := reflect.type_info_base(type).variant.(^runtime.Type_Info_Enumerated_Array); is_array {
            index: int = rest / array.elem_size
            rest -= index * array.elem_size
            shared = fmt.tprintf("%s[%s]", shared, enumName(array.index, i64(index) + i64(array.min_value)))
            type = array.elem
        }
        path, _ = fieldAt(type, rest, wanted)
        return shared, path, type.id
    }
    return
}

@(private)
enumName :: proc(type: ^runtime.Type_Info, number: i64) -> string {
    variant, is_enum := reflect.type_info_base(type).variant.(^runtime.Type_Info_Enum)
    if !is_enum { return "" }
    for value, i in variant.values {
        if i64(value) == number { return variant.names[i] }
    }
    return ""
}

// A place in a value by its path: "padding", "box.fill", "states.HOVER.fill", "button[PLAIN].label"
ValueAt :: proc(value: any, path: string) -> any {
    at: any = value
    rest: string = path
    for rest != "" {
        end: int = strings.index_any(rest, ".[]")
        head: string = rest if end < 0 else rest[:end]
        rest = "" if end < 0 else rest[end + 1:]
        if head == "" { continue }
        info: ^runtime.Type_Info = reflect.type_info_base(type_info_of(at.id))
        #partial switch variant in info.variant {
        case ^runtime.Type_Info_Struct:
            at = reflect.struct_field_value_by_name(at, head, true)
            if at.data == nil { return nil }
        case ^runtime.Type_Info_Enumerated_Array:
            index: i64 = -1
            names: ^runtime.Type_Info_Enum = reflect.type_info_base(variant.index).variant.(^runtime.Type_Info_Enum)
            for name, i in names.names {
                if name == head { index = i64(names.values[i]) - i64(variant.min_value) }
            }
            if index < 0 { return nil }
            at = {rawptr(uintptr(at.data) + uintptr(index) * uintptr(variant.elem_size)), variant.elem.id}
        case: return nil
        }
    }
    return at
}

// The flag that says that a zero of a field is meant
@(private)
zeroField :: proc(field: string) -> (ui.PartField, bool) {
    switch field {
    case "width": return .WIDTH, true
    case "height": return .HEIGHT, true
    case "padding": return .PADDING, true
    case "margin": return .MARGIN, true
    case "auto_margin": return .AUTO_MARGIN, true
    case "letter_spacing": return .LETTER_SPACING, true
    case "gap": return .GAP, true
    case "line_gap": return .LINE_GAP, true
    case "border_width": return .BORDER_WIDTH, true
    case "radius": return .RADIUS, true
    case "shadow": return .SHADOW, true
    case "opacity": return .OPACITY, true
    }
    return .WIDTH, false
}

// The field that says the same for each side or corner, or for all of them: in one style only one of the two counts
@(private)
twinField :: proc(field: string) -> string {
    switch field {
    case "border_width": return "border_widths"
    case "border_widths": return "border_width"
    case "radius": return "radii"
    case "radii": return "radius"
    }
    return ""
}

// Four numbers that a style may give as one: the sides of the border (left, right, top, bottom), the corners (left top, right top, right bottom, left bottom). `field` is the one of the two that
// is set (`all` when none is).
PropertyReadFour :: proc(part: ^PartRef, all: string) -> (values: [4]f32, field: string, origin: Origin) {
    each: string = twinField(all)
    for level in ([2]struct { style: any, origin: Origin }{{{part.own, part.type}, .OWN}, {{part.base, part.type}, .SHARED}}) {
        if setIn(level.style, each) {
            switch held in ValueAt(level.style, each) {
            case ui.Padding: values = {held.left, held.right, held.top, held.bottom}
            case ui.PartCorners: values = {held.left_top, held.right_top, held.right_bottom, held.left_bottom}
            }
            return values, each, level.origin
        }
        if setIn(level.style, all) {
            number: f32 = ValueAt(level.style, all).(f32)
            return {number, number, number, number}, all, level.origin
        }
    }
    return {}, all, .DEFAULT
}

// Does a style set a field, a zero that is meant counted?
@(private)
setIn :: proc(style: any, field: string) -> bool {
    if style.data == nil { return false }
    if flag, can := zeroField(field); can {
        if zero, has := ValueAt(style, "zero").(ui.PartFields); has && flag in zero { return true }
    }
    value: any = ValueAt(style, field)
    return value != nil && !isZero(value)
}

// The color of one side of the border: "border_colors.left"
@(private)
SIDE_COLORS :: "border_colors."

// The value of a field of a part and who gives it. DEFAULT: nobody set it, the value is zero and the theme or the layout decides.
PropertyRead :: proc(part: ^PartRef, field: string) -> (value: any, origin: Origin) {
    own, base: any = {part.own, part.type}, {part.base, part.type}
    if setIn(own, field) { return ValueAt(own, field), .OWN }
    // a border of its own is one for all sides, a gap one for the lines too: the ones of the shared style are under it
    covered: bool = (strings.has_prefix(field, SIDE_COLORS) && setIn(own, "border")) || (field == "line_gap" && setIn(own, "gap"))
    if setIn(base, field) && !covered { return ValueAt(base, field), .SHARED }
    @(static, rodata) box: ui.BoxStyle
    @(static, rodata) text: ui.TextStyle
    @(static, rodata) icon: ui.IconStyle
    switch part.type {
    case ui.TextStyle: return ValueAt(text, field), .DEFAULT
    case ui.IconStyle: return ValueAt(icon, field), .DEFAULT
    }
    return ValueAt(box, field), .DEFAULT
}

// ------------------------------------------------------------------------------------------------------------------------
// Values as source, and the edits of a property

// A value as Odin source, as short as a person would write it: fields that are zero are left out. Never a call (`ui.Fixed(120)`): a style is a constant of the program, which may not have one.
ValueSource :: proc(value: any) -> string {
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    valueWrite(&builder, value)
    return strings.to_string(builder)
}

@(private)
valueWrite :: proc(builder: ^strings.Builder, value: any) {
    info: ^runtime.Type_Info = reflect.type_info_base(type_info_of(value.id))
    #partial switch variant in info.variant {
    case ^runtime.Type_Info_Struct: structWrite(builder, value)
    case ^runtime.Type_Info_Array:
        strings.write_string(builder, "{")
        for i in 0 ..< variant.count {
            if i > 0 { strings.write_string(builder, ", ") }
            valueWrite(builder, {rawptr(uintptr(value.data) + uintptr(i * variant.elem_size)), variant.elem.id})
        }
        strings.write_string(builder, "}")
    case ^runtime.Type_Info_Enumerated_Array:
        strings.write_string(builder, "#partial {")
        count: int
        for i in 0 ..< variant.count {
            element: any = {rawptr(uintptr(value.data) + uintptr(i * variant.elem_size)), variant.elem.id}
            if isZero(element) { continue }
            if count > 0 { strings.write_string(builder, ", ") }
            fmt.sbprintf(builder, ".%s = ", enumName(variant.index, i64(i) + i64(variant.min_value)))
            valueWrite(builder, element)
            count += 1
        }
        strings.write_string(builder, "}")
    case ^runtime.Type_Info_Enum:
        number, _ := reflect.as_i64(value)
        fmt.sbprintf(builder, ".%s", enumName(info, number))
    case ^runtime.Type_Info_Bit_Set:
        strings.write_string(builder, "{")
        bits: u64
        runtime.mem_copy(&bits, value.data, min(info.size, 8))
        count: int
        for i in 0 ..< 64 {
            if bits & (1 << u64(i)) == 0 { continue }
            if count > 0 { strings.write_string(builder, ", ") }
            fmt.sbprintf(builder, ".%s", enumName(variant.elem, i64(i) + variant.lower))
            count += 1
        }
        strings.write_string(builder, "}")
    case ^runtime.Type_Info_String: fmt.sbprintf(builder, "%q", value)
    case: fmt.sbprint(builder, value)
    }
}

@(private)
structWrite :: proc(builder: ^strings.Builder, value: any) {
    structure: ^runtime.Type_Info_Struct = reflect.type_info_base(type_info_of(value.id)).variant.(^runtime.Type_Info_Struct)
    strings.write_string(builder, "{")
    count: int
    write :: proc(builder: ^strings.Builder, structure: ^runtime.Type_Info_Struct, data: rawptr, count: ^int) {
        for i in 0 ..< int(structure.field_count) {
            field: any = {rawptr(uintptr(data) + structure.offsets[i]), structure.types[i].id}
            if isZero(field) { continue }
            if .Using in structure.field_flags[i] {
                // `using paint`: its fields are written as the ones of the outer struct
                if inner, is_struct := reflect.type_info_base(structure.types[i]).variant.(^runtime.Type_Info_Struct); is_struct {
                    write(builder, inner, field.data, count)
                    continue
                }
            }
            if count^ > 0 { strings.write_string(builder, ", ") }
            fmt.sbprintf(builder, "%s = ", structure.names[i])
            valueWrite(builder, field)
            count^ += 1
        }
    }
    write(builder, structure, value.data, &count)
    strings.write_string(builder, "}")
}

// Sets a field of a style to a value. A zero is written as one that is meant (`zero = {.GAP}`), a value takes that mark away. One step of the undo.
StylePropertySet :: proc(document: ^Document, history: ^History, style_name: string, part: string, field: string, value: any) -> bool {
    before: int = history.done
    zero: bool = isZero(value)
    flag, can_be_zero := zeroField(field)
    path: string = field if part == "" else fmt.tprintf("%s.%s", part, field)
    if zero && !can_be_zero {
        // "not set" is the only zero it has
        StyleReset(document, history, style_name, path)
        return true
    }
    if zero { StyleReset(document, history, style_name, path) } else if !StyleSet(document, history, style_name, path, ValueSource(value)) { return false }
    if can_be_zero { zeroMark(document, history, style_name, part, flag, zero) }
    if twin := twinField(field); twin != "" { StylePropertyReset(document, history, style_name, part, twin) }
    stepJoin(history, before)
    return true
}

// Takes a field out of a style, with the mark of a zero that was meant
StylePropertyReset :: proc(document: ^Document, history: ^History, style_name: string, part: string, field: string) -> bool {
    before: int = history.done
    path: string = field if part == "" else fmt.tprintf("%s.%s", part, field)
    StyleReset(document, history, style_name, path)
    // the last side takes the empty braces with it
    if strings.has_prefix(field, SIDE_COLORS) {
        sides: string = path[:strings.last_index_byte(path, '.')]
        if style := StyleFind(document, style_name); style != nil {
            value, _, _ := StyleField(style, sides)
            if value != nil {
                if literal, is_literal := value.derived_expr.(^ast.Comp_Lit); is_literal && len(literal.elems) == 0 { StyleReset(document, history, style_name, sides) }
            }
        }
    }
    if flag, can_be_zero := zeroField(field); can_be_zero { zeroMark(document, history, style_name, part, flag, false) }
    stepJoin(history, before)
    return history.done > before
}

// The patches after `before` are one step
@(private)
stepJoin :: proc(history: ^History, before: int) {
    for i in before + 1 ..< history.done { history.patches[i].joined = true }
}

@(private)
zeroMark :: proc(document: ^Document, history: ^History, style_name: string, part: string, flag: ui.PartField, wanted: bool) {
    style: ^StyleValue = StyleFind(document, style_name)
    if style == nil { return }
    path: string = "zero" if part == "" else fmt.tprintf("%s.zero", part)
    marks: ui.PartFields
    if expression, _, _ := StyleField(style, path); expression != nil { LiteralInto(marks, expression) }
    if (flag in marks) == wanted { return }
    if wanted { marks += {flag} } else { marks -= {flag} }
    if marks == {} { StyleReset(document, history, style_name, path) } else { StyleSet(document, history, style_name, path, ValueSource(marks)) }
}

// Sets a property of the element itself. An element without a style of its own gets one first, unless `shared` says to change the style of all widgets of its kind.
PropertySet :: proc(document: ^Document, history: ^History, layout_name: string, part: ^PartRef, field: string, value: any) -> StructureError {
    before: int = history.done
    style_name: string = strings.clone(part.style_name, context.temp_allocator)
    if style_name == "" {
        error: StructureError
        style_name, error = NodeStyleOwn(document, history, LayoutFind(document, layout_name), part.from.node)
        if error != .NONE { return error }
    }
    if !StylePropertySet(document, history, style_name, part.path, field, value) {
        for history.done > before { Undo(document, history) }
        return .SOURCE
    }
    stepJoin(history, before)
    return .NONE
}

@(private)
isZero :: proc(value: any) -> bool {
    for byte in (cast([^]u8)value.data)[:type_info_of(value.id).size] {
        if byte != 0 { return false }
    }
    return true
}
