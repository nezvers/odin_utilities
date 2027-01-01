package ui_editor

// The arguments of a call in the inspector: a switch, a number, a size or a choice in place of the source, by the type the real proc has. What the call leaves out is shown with the default of
// the library. An argument that is no plain value (`s.busy`) is shown and typed as source.

import ui ".."
import "base:runtime"
import "core:fmt"
import "core:odin/ast"
import "core:reflect"
import "core:strconv"
import "core:strings"

// An argument of a proc of the library
Argument :: struct {
    name: string,
    type: typeid,
    place: int,                 // the context is 0
    optional: bool,
    default: string,            // as the library writes it
    ignored: bool,              // the interpreter does not read it
}

// How many arguments a proc has, with the context
ArgumentCount :: proc(entry: ^Procedure) -> int {
    if entry == nil || entry.signature == nil { return 0 }
    return len(argumentsOf(entry).types)
}

ArgumentAt :: proc(entry: ^Procedure, place: int) -> Argument {
    parameters: ^runtime.Type_Info_Parameters = argumentsOf(entry)
    result: Argument = {name = parameters.names[place], type = parameters.types[place].id, place = place}
    // the ones with a default are the last ones
    if at := place - (len(parameters.types) - len(entry.defaults)); at >= 0 { result.optional, result.default = true, entry.defaults[at] }
    for name in entry.ignored { if name == result.name { result.ignored = true } }
    return result
}

@(private)
argumentsOf :: proc(entry: ^Procedure) -> ^runtime.Type_Info_Parameters {
    return type_info_of(entry.signature).variant.(^runtime.Type_Info_Procedure).params.variant.(^runtime.Type_Info_Parameters)
}

// Takes an argument out of a call. The ones after it that were found by their place get their names.
ArgumentTakeOut :: proc(document: ^Document, history: ^History, node: int, name: string) -> StructureError {
    if strings.contains(name, ".") { return structFieldTakeOut(document, history, node, name) }
    call: ^ast.Call_Expr = document.nodes[node].call
    entry: ^Procedure = ProcedureOf(&document.nodes[node])
    count: int = ArgumentCount(entry)
    if call == nil || count == 0 { return .NOT_POSSIBLE }
    changes: [dynamic]Change = make([dynamic]Change, context.temp_allocator)
    for expression, i in call.args {
        pair, is_pair := expression.derived_expr.(^ast.Field_Value)
        if !is_pair && i >= count { return .NOT_POSSIBLE }
        if len(changes) > 0 {
            if !is_pair { append(&changes, Change{{expression.pos.offset, expression.pos.offset}, fmt.tprintf("%s = ", ArgumentAt(entry, i).name)}) }
            continue
        }
        if i == 0 || (lastName(pair.field) if is_pair else ArgumentAt(entry, i).name) != name { continue }
        append(&changes, Change{{call.args[i - 1].end.offset, expression.end.offset}, ""})
    }
    if len(changes) == 0 { return .NOT_POSSIBLE }
    return .NONE if ChangesApply(document, history, changes[:]) else .SOURCE
}

// ------------------------------------------------------------------------------------------------------------------------
// Values as text and back

// A default as the library writes it: a number, a bool, a text, a choice, `{}`, a list of numbers. False for the others ("nil", "-ui.INFINITE"), the value is zero then.
@(private)
defaultInto :: proc(target: any, text: string) -> bool {
    info: ^runtime.Type_Info = reflect.type_info_base(type_info_of(target.id))
    #partial switch variant in info.variant {
    case ^runtime.Type_Info_Struct: return text == "{}"
    case ^runtime.Type_Info_Boolean:
        (cast(^bool)target.data)^ = text == "true"
        return true
    case ^runtime.Type_Info_String:
        (cast(^string)target.data)^ = text[1:len(text) - 1]
        return true
    case ^runtime.Type_Info_Enum:
        for name, i in variant.names { if name == strings.trim_prefix(text, ".") { return bytesInto(target, i64(variant.values[i]), info.size) } }
    case ^runtime.Type_Info_Float, ^runtime.Type_Info_Integer:
        number, ok := strconv.parse_f64(text)
        if !ok { return false }
        if info.id == f32 { (cast(^f32)target.data)^ = f32(number) } else { return bytesInto(target, i64(number), info.size) }
        return true
    case ^runtime.Type_Info_Array:
        rest: string = strings.trim(text, "{}")
        i: int
        for part in strings.split_iterator(&rest, ",") {
            if i >= variant.count || !defaultInto({rawptr(uintptr(target.data) + uintptr(i * variant.elem_size)), variant.elem.id}, strings.trim_space(part)) { return false }
            i += 1
        }
        return true
    }
    return false
}

// A number as a person writes it: no zeros at the end
@(private)
numberText :: proc(value: f32) -> string {
    text: string = fmt.tprintf("%.3f", value)
    text = strings.trim_right(strings.trim_right(text, "0"), ".")
    return "0" if text == "-0" || text == "" else text
}

// The source of a text from what is in its field, where a line end is written as in the source: \n. What is no mark of the language stays a backslash.
@(private)
textSource :: proc(typed: string) -> string {
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    strings.write_byte(&builder, '"')
    for i := 0; i < len(typed); i += 1 {
        switch typed[i] {
        case '"': strings.write_string(&builder, `\"`)
        case '\\':
            length: int = escapeLength(typed[i:])
            if length == 0 { strings.write_string(&builder, `\\`) } else { strings.write_string(&builder, typed[i:i + length]) }
            i += max(length, 1) - 1
        case: strings.write_byte(&builder, typed[i])
        }
    }
    strings.write_byte(&builder, '"')
    return strings.to_string(builder)
}

@(private)
escapeLength :: proc(text: string) -> int {
    if len(text) < 2 { return 0 }
    digits: int
    switch text[1] {
    case 'a', 'b', 'e', 'f', 'n', 'r', 't', 'v', '\\', '"', '\'': return 2
    case 'x': digits = 2
    case 'u': digits = 4
    case 'U': digits = 8
    case: return 0
    }
    if len(text) < 2 + digits { return 0 }
    for i in 2 ..< 2 + digits {
        switch text[i] {
        case '0' ..= '9', 'a' ..= 'f', 'A' ..= 'F':
        case: return 0
        }
    }
    return 2 + digits
}

@(private)
sizeSource :: proc(size: ui.Size, library: string) -> string { return fmt.tprintf("{{%s, %s}}", axisSource(size.width, library), axisSource(size.height, library)) }

@(private)
axisSource :: proc(axis: ui.SizingAxis, library: string) -> string {
    limits: string = fmt.tprintf("%s, %s", numberText(axis.min), numberText(axis.max)) if axis.max != 0 else (numberText(axis.min) if axis.min != 0 else "")
    switch axis.kind {
    case .FIT: return fmt.tprintf("%sFit(%s)", library, limits) if limits != "" else "{}"
    case .GROW: return fmt.tprintf("%sGrow(%s)", library, limits)
    case .FIXED: return fmt.tprintf("%sFixed(%s)", library, numberText(axis.min))
    case .PERCENT: return fmt.tprintf("%sPercent(%s)", library, numberText(axis.percent))
    }
    return "{}"
}

// How fine a number is dragged: the numbers of a knob from 0 to 1 in hundredths, a frequency in whole ones
@(private)
numberStep :: proc(value: f32) -> f32 {
    size: f32 = abs(value)
    return 0.01 if size <= 2 else (0.1 if size <= 20 else 1)
}

// ------------------------------------------------------------------------------------------------------------------------
// The rows

@(private)
argumentRows :: proc(editor: ^Editor, ctx: ^ui.Context, node_index: int) {
    document: ^Document = editor.interpreter.document
    node: ^Node = &document.nodes[node_index]
    entry: ^Procedure = ProcedureOf(node)
    count: int = ArgumentCount(entry)
    for place in 1 ..< count {
        about: Argument = ArgumentAt(entry, place)
        value: ^ast.Expr = ArgumentFind(node.call, place, about.name)
        if (about.name == "name" && !NameShown(node)) || about.name == "style" || about.name == "base" { continue }
        if value == nil && (!argumentOffered(entry, about) || (about.name == "text" && place == 1)) { continue }
        // the style of the text decides: the call has no say in it then
        if about.name == "wrap" && node.procedure == "UiText" {
            if part, found := SelectedPart(editor); found && part.type == ui.TextStyle {
                if _, origin := PropertyRead(&part, "wrap"); origin != .DEFAULT { continue }
            }
        }
        argumentRow(editor, ctx, node_index, about, value)
    }
    if count > 0 { return }
    // a call of another layout of the project
    for expression, i in node.call.args {
        if i == 0 { continue }
        value: ^ast.Expr = expression
        name: string = "argument"
        if pair, is_pair := expression.derived_expr.(^ast.Field_Value); is_pair { name, value = lastName(pair.field), pair.value }
        if row(ctx, titleOf(name)) { argumentTyped(editor, ctx, {name = name, place = i}, SpanText(document, spanOf(value.expr_base))) }
    }
}

// What a call leaves out is shown when it does something and nothing else shows it: a widget with a style has its size there, a row has its layout in rows of its own
@(private)
argumentOffered :: proc(entry: ^Procedure, about: Argument) -> bool {
    if about.ignored { return false }
    if entry.family != "" { return true }
    if about.type == ui.Size { return entry.style == nil }
    info: ^runtime.Type_Info = reflect.type_info_base(type_info_of(about.type))
    #partial switch _ in info.variant {
    case ^runtime.Type_Info_Struct, ^runtime.Type_Info_Slice, ^runtime.Type_Info_Union: return false
    }
    // UiText: its style has it
    return !(entry.style == ui.TextStyle && about.name == "wrap")
}

@(private)
argumentRow :: proc(editor: ^Editor, ctx: ^ui.Context, node_index: int, about: Argument, value: ^ast.Expr) {
    document: ^Document = editor.interpreter.document
    node: ^Node = &document.nodes[node_index]
    source: string = SpanText(document, spanOf(value.expr_base)) if value != nil else ""
    id: string = ui.UiFormat(ctx, "##argument_%s", about.name)
    title: string = titleOf(about.name)
    if short := shortName(about.name); short != about.name { title = ui.UiFormat(ctx, "  %s", titleOf(short)) }
    typed: ui.Id = ui.UiId(ctx, ui.UiFormat(ctx, "##source_%s", about.name))
    if about.type == []ui.Icon && editor.argument_typed != typed && iconRows(editor, ctx, node_index, about, value) { return }
    if editor.argument_typed != typed && structRows(editor, ctx, node_index, about, value) { return }
    // a list that is written out in the call is no place of the state; one of texts has a row for each
    texts: ^ast.Comp_Lit = textLiteral(about, value)
    if argumentPoints(about) && editor.argument_typed != typed && (!strings.has_prefix(source, "{") || texts != nil) {
        if row(ctx, title) {
            fieldChoice(editor, ctx, id, node_index, about, source)
            argumentMark(editor, ctx, about, value != nil, true, true)
        }
        if texts != nil { textRows(editor, ctx, about, texts) }
        return
    }
    if argumentReads(about) && editor.argument_typed != typed && valueRow(editor, ctx, title, node_index, about, value, source) { return }
    // typed as source: chosen with the button of the row, or because it is no plain value
    info: ^runtime.Type_Info = reflect.type_info_base(type_info_of(about.type))
    data: [8]u64
    plain: bool = info.size <= size_of(data)
    held: any = {&data, about.type}
    known: bool
    if plain && info.id != string { known = LiteralInto(held, value) if value != nil else defaultInto(held, about.default) }
    #partial switch variant in info.variant {
    case ^runtime.Type_Info_Boolean, ^runtime.Type_Info_Enum:
    case ^runtime.Type_Info_String:
        plain = value == nil
        if value != nil { if literal, is_literal := value.derived_expr.(^ast.Basic_Lit); is_literal { plain = literal.tok.kind == .String } }
    case ^runtime.Type_Info_Float: plain = plain && info.id == f32
    case ^runtime.Type_Info_Integer: plain = plain && info.id == int
    case ^runtime.Type_Info_Struct:
        plain = plain && about.type == ui.Size
        if plain {
            // the controls have no place for these: they would be lost
            size: ^ui.Size = cast(^ui.Size)&data
            for axis in ([2]ui.SizingAxis{size.width, size.height}) { if axis.rest != 0 || axis.shrink != 0 { plain = false } }
        }
    case ^runtime.Type_Info_Array: plain = plain && ((variant.elem.id == f32 && variant.count == 2) || about.type == ui.Color)
    case: plain = false
    }
    if info.id != string && value != nil && !known { plain = false }
    if !plain || editor.argument_typed == typed {
        if row(ctx, title) {
            argumentTyped(editor, ctx, about, source)
            argumentMark(editor, ctx, about, value != nil, argumentReads(about) && editor.argument_typed != typed, true)
        }
        return
    }
    if about.type == ui.Size {
        argumentSize(editor, ctx, about, (cast(^ui.Size)&data)^, value != nil, id)
        return
    }
    if about.type == ui.Color {
        color: ui.Color = (cast(^ui.Color)&data)^
        picker: ui.Id = ui.UiId(ctx, id)
        if row(ctx, title) {
            if swatch(ctx, id, color, 42) { editor.argument_color = picker if editor.argument_color != picker else 0 }
            ui.UiTooltip(ctx, "Click to change the color")
            argumentMark(editor, ctx, about, value != nil, true)
        }
        if editor.argument_color == picker {
            if wanted, changed := colorPicker(ctx, ui.UiFormat(ctx, "##picker_%s", about.name), color if color != {} else {128, 128, 128, 255}); changed {
                RequestArgument(editor, about.place, about.name, fmt.tprintf("{{%d, %d, %d, %d}}", wanted.r, wanted.g, wanted.b, wanted.a))
            }
        }
        return
    }
    if row(ctx, title) {
        #partial switch variant in info.variant {
        case ^runtime.Type_Info_Boolean:
            on: bool = (cast(^bool)&data)^
            if ui.UiSwitch(ctx, id, &on) { argumentGive(editor, about, "true" if on else "false") }
        case ^runtime.Type_Info_String:
            shown: string = source if value != nil else about.default
            raw: bool = strings.has_prefix(shown, "`")
            if len(shown) >= 2 { shown = shown[1:len(shown) - 1] }
            // written while it is typed
            if text, changed, _ := textEntry(editor, ctx, id, shown, {ui.Grow(), {}}); changed {
                RequestArgument(editor, about.place, about.name, fmt.tprintf("`%s`", text) if raw && !strings.contains(text, "`") else textSource(text))
            }
        case ^runtime.Type_Info_Enum:
            if about.type == ui.Icon {
                if text, changed := iconChoice(ctx, id, iconList(), (cast(^ui.Icon)&data)^, true, source); changed { argumentGive(editor, about, text) }
                break
            }
            labels: []string = make([]string, len(variant.names), context.temp_allocator)
            selected: int = -1
            number, _ := reflect.as_i64(held)
            for &label, i in labels {
                label = readable(strings.to_lower(variant.names[i], context.temp_allocator))
                if i64(variant.values[i]) == number { selected = i }
            }
            if ui.UiDropdown(ctx, id, labels, &selected, {ui.Fixed(130), {}}) { argumentGive(editor, about, fmt.tprintf(".%s", variant.names[selected])) }
        case ^runtime.Type_Info_Integer:
            number: f32 = f32((cast(^int)&data)^)
            if numberDrag(editor, ctx, id, &number, 0.25, -NUMBER_MOST, NUMBER_MOST, "%.0f", 90) { RequestArgument(editor, about.place, about.name, numberText(number)) }
        case ^runtime.Type_Info_Float:
            number: f32 = (cast(^f32)&data)^
            short_name: string = shortName(about.name)
            step: f32 = numberStep(max(abs(number), argumentRange(node, about)) if short_name != "minimum" && short_name != "maximum" else number)
            if numberDrag(editor, ctx, id, &number, step * 0.5, -NUMBER_MOST, NUMBER_MOST, numberText(number) if known else "not set", 90, step, NUMBER_TYPED) { RequestArgument(editor, about.place, about.name, numberText(number)) }
        case ^runtime.Type_Info_Array:
            numbers: ^[2]f32 = cast(^[2]f32)&data
            changed: bool
            for &number, i in numbers {
                if numberDrag(editor, ctx, ui.UiFormat(ctx, "%s_%d", id, i), &number, numberStep(number) * 0.5, -NUMBER_MOST, NUMBER_MOST, numberText(number), 60, numberStep(number), NUMBER_TYPED) { changed = true }
            }
            if changed { RequestArgument(editor, about.place, about.name, fmt.tprintf("{{%s, %s}}", numberText(numbers[0]), numberText(numbers[1]))) }
        }
        argumentMark(editor, ctx, about, value != nil, true)
    }
}

NUMBER_MOST :: 1000000
NUMBER_TYPED :: 0.001           // what a number that is typed is rounded to, also where a drag goes in whole ones

// The range the widget of a call has, 0 when it says none: its other numbers are in it. That of a field is in the same struct.
@(private)
argumentRange :: proc(node: ^Node, of: Argument) -> f32 {
    entry: ^Procedure = ProcedureOf(node)
    most: f32
    for name in ([2]string{"minimum", "maximum"}) {
        about, has := argumentNamed(entry, strings.concatenate({of.name[:len(of.name) - len(shortName(of.name))], name}, context.temp_allocator))
        if !has { continue }
        value: f32
        if given := ArgumentFind(node.call, about.place, about.name); given != nil { LiteralInto(value, given) } else { defaultInto(value, about.default) }
        most = max(most, abs(value))
    }
    return most
}

// The rule and the number of each side. All zero is the size the widget has by itself.
@(private)
argumentSize :: proc(editor: ^Editor, ctx: ^ui.Context, about: Argument, now: ui.Size, given: bool, id: string) {
    size: ui.Size = now
    changed: int                // the side + 1
    measured, _ := selectionRect(editor)
    axes: [2]^ui.SizingAxis = {&size.width, &size.height}
    pixels: [2]f32 = {measured.z, measured.w}
    labels: [4]string = {"Default", "Grow", "Percent", "Fixed"}
    for axis, i in axes {
        if row(ctx, "Width" if i == 0 else "Height") {
            if sizeControls(editor, ctx, ui.UiFormat(ctx, "%s_%d", id, i), axis, pixels[i], labels[:]) { changed = i + 1 }
            if i == 0 { argumentMark(editor, ctx, about, given, true) }
        }
        if axis.kind == .GROW || (axis.kind == .FIT && (axis.min != 0 || axis.max != 0)) {
            if row(ctx, "  least, most") {
                if sizeLimits(editor, ctx, ui.UiFormat(ctx, "%s_%d", id, i), axis) { changed = i + 1 }
            }
        }
    }
    if changed > 0 { argumentSizeGive(editor, about, size, changed) }
}

// A size of which one side (1 the width, 2 the height) was changed: the others that are selected keep their other side
@(private)
argumentSizeGive :: proc(editor: ^Editor, about: Argument, size: ui.Size, side: int) {
    argumentGive(editor, about, sizeSource(size, libraryName(editor.interpreter.document)))
    editor.edit.side = side
    (cast(^ui.Size)&editor.edit.bytes)^ = size
}

// A value that was chosen. The default needs no argument.
@(private)
argumentGive :: proc(editor: ^Editor, about: Argument, text: string) {
    if about.optional && (text == about.default || (about.type == ui.Size && text == "{{}, {}}")) { RequestArgumentReset(editor, about.name) } else { RequestArgument(editor, about.place, about.name, text) }
}

// The source of an argument, written with Enter
@(private)
argumentTyped :: proc(editor: ^Editor, ctx: ^ui.Context, about: Argument, source: string) {
    if text, done := sourceTyped(editor, ctx, about, source); done { RequestArgument(editor, about.place, about.name, text) }
}

// The field for it. True when Enter gave another text.
@(private)
sourceTyped :: proc(editor: ^Editor, ctx: ^ui.Context, about: Argument, source: string) -> (string, bool) {
    name: string = ui.UiFormat(ctx, "##source_%s_%d", about.name, about.place)
    id: ui.Id = ui.UiId(ctx, name)
    text, _, submitted := textEntry(editor, ctx, name, source, {ui.Grow(), {}})
    wanted: bool = editor.argument_typed != 0 && editor.argument_typed == ui.UiId(ctx, ui.UiFormat(ctx, "##source_%s", about.name))
    if wanted && !editor.argument_focused {
        // the button opened it: the keys go here, and what is there is replaced
        entry: ^TextEntry = entryOf(editor, id)
        state: ^ui.WidgetState = ui.stateGet(ctx, id)
        state.anchor, state.cursor = 0, entry.length
        ctx.focus = id
        editor.argument_focused = true
    } else if submitted || (wanted && ctx.focus != id) {
        editor.argument_typed = 0
    }
    return text, submitted && strings.trim_space(text) != "" && text != source
}

@(private)
argumentTypeStart :: proc(editor: ^Editor, ctx: ^ui.Context, about: Argument) {
    editor.argument_typed = ui.UiId(ctx, ui.UiFormat(ctx, "##source_%s", about.name))
    editor.argument_focused = false
}

// The end of a row: `=` for a field of the state or typed source, and the way back to the default. `filled`: the control takes the row up to here; `bound`: it is the list of the fields.
@(private)
argumentMark :: proc(editor: ^Editor, ctx: ^ui.Context, about: Argument, given: bool, typing: bool, filled: bool = false, bound: bool = false) {
    quiet: bool = editor.argument_fields != 0        // the list of the fields is open: a tooltip would cover it
    // a text and a source do too
    if typing && !filled && about.type != string { ui.UiSpacer(ctx) }
    if typing {
        if ui.UiButton(ctx, ui.UiFormat(ctx, "=##type_%s", about.name), {{}, ui.Fixed(20)}, style = &MARK_SHARED) {
            // a value that is no field of the state yet: first the list of them, with typing at its end
            list: ui.Id = ui.UiId(ctx, ui.UiFormat(ctx, "##field_%s", about.name))
            if argumentReads(about) && !bound {
                editor.argument_fields = list
                ui.UiOpenSet(ctx, list, true)
            } else {
                argumentTypeStart(editor, ctx, about)
            }
        }
        if !quiet { ui.UiTooltip(ctx, "Take a field of the state, or type Odin source" if argumentReads(about) && !bound else "Type Odin source instead") }
    }
    if argumentMixed(editor, about) {
        ui.UiText(ctx, "mixed", "mixed", &MARK_TEXT)
        if !quiet { ui.UiTooltip(ctx, "The selected elements have different values here. A change gives all of them the same") }
        if !given { return }
    }
    if !about.optional { return }
    if given {
        if ui.UiButton(ctx, ui.UiFormat(ctx, "reset##argument_%s", about.name), {{}, ui.Fixed(20)}, style = &MARK_OWN) { RequestArgumentReset(editor, about.name) }
        if !quiet { ui.UiTooltip(ctx, "Given by the call. Click to leave it out, so the widget takes its default") }
    } else {
        ui.UiText(ctx, "origin", "default", &MARK_TEXT)
    }
}
