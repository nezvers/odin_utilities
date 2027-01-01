package ui_editor

// An argument that points at the state (`&s.volume`, `s.names[:]`) or reads a value of it (`s.busy`) is chosen from the fields of the state that have its type, or a new field is made for it.
// In a loop the fields of its element (`track.name`) come first.

import ui ".."
import "base:runtime"
import "core:fmt"
import "core:odin/ast"
import "core:reflect"
import "core:strings"

// Is it a place of the state by its type: a pointer or a list?
@(private)
argumentPoints :: proc(about: Argument) -> bool {
    #partial switch variant in reflect.type_info_base(type_info_of(about.type)).variant {
    case ^runtime.Type_Info_Pointer: return variant.elem != nil         // not a rawptr
    case ^runtime.Type_Info_Slice: return about.type != []ui.Icon       // chosen one by one (icon_rows.odin)
    }
    return false
}

// Is it a value the state can hold: a switch, a number, a text? Not what tells the element apart, and not a format, which has to fit its number.
@(private)
argumentReads :: proc(about: Argument) -> bool {
    if about.name == "name" || shortName(about.name) == "format" { return false }
    return about.type == bool || about.type == f32 || about.type == int || about.type == string
}

// What a call writes for a place of the state (`s.busy`, `track.name`), "" when the type of the field does not fit
@(private)
fieldSource :: proc(document: ^Document, about: Argument, type: ^ast.Expr, place: string) -> string {
    fits :: proc(document: ^Document, type: ^ast.Expr, wanted: typeid, list: typeid) -> bool {
        if SpanText(document, spanOf(type.expr_base)) == fmt.tprintf("%v", wanted) { return true }
        entry: ^NativeEntry = nativeEntry(document, type, list != nil)
        return entry != nil && entry.type == (list if list != nil else wanted)
    }
    if argumentReads(about) { return place if fits(document, type, about.type, nil) else "" }
    #partial switch variant in reflect.type_info_base(type_info_of(about.type)).variant {
    case ^runtime.Type_Info_Pointer:
        if fits(document, type, variant.elem.id, nil) { return fmt.tprintf("&%s", place) }
    case ^runtime.Type_Info_Slice:
        #partial switch value in type.derived_expr {
        case ^ast.Array_Type:
            if fits(document, value.elem, variant.elem.id, about.type) { return place if value.len == nil else fmt.tprintf("%s[:]", place) }
        case ^ast.Dynamic_Array_Type:
            if fits(document, value.elem, variant.elem.id, about.type) { return fmt.tprintf("%s[:]", place) }
        }
    }
    return ""
}

// The type a new field for an argument gets, as this file writes it. "" when it cannot be said.
@(private)
fieldType :: proc(document: ^Document, entry: ^Procedure, about: Argument) -> string {
    if argumentReads(about) { return fmt.tprintf("%v", about.type) }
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
        element: string = fmt.tprintf("%v", variant.elem.id)
        element = element[strings.last_index_byte(element, '.') + 1:]
        fits :: proc(type: string, element: string) -> bool { return strings.has_prefix(type, "[") && type[max(strings.index_byte(type, ']'), strings.last_index_byte(type, '.')) + 1:] == element }
        if fits(entry.field, element) { return familyText(document, entry.field, entry.family) }
        for extra in entry.more { if fits(extra[1], element) { return familyText(document, extra[1], entry.family) } }
        return ""
    }
    return ""
}

// A name for the field: the one of the element, with the argument when that is not the first place it points at ("bold_checked", "email_length", "login_disabled")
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
    about_name: string = shortName(about.name)
    if name == "" || name == about_name || (name[0] >= '0' && name[0] <= '9') { return about_name }
    if argumentReads(about) { return fmt.tprintf("%s_%s", name, about_name) }
    entry: ^Procedure = ProcedureOf(node)
    for place in 1 ..< about.place { if argumentPoints(ArgumentAt(entry, place)) { return fmt.tprintf("%s_%s", name, about_name) } }
    if about.optional { return fmt.tprintf("%s_%s", name, about_name) }
    if isKeyword(name) { return fmt.tprintf("%s_%s", name, about_name) }
    return name
}

// The struct a type names, also through a pointer, and the document it is in
@(private)
structOf :: proc(project: ^Project, document: ^Document, type: ^ast.Expr) -> (^Document, ^StructType) {
    #partial switch value in type.derived_expr {
    case ^ast.Ident: return StructIn(project, document, value.name)
    case ^ast.Pointer_Type: return structOf(project, document, value.elem)
    }
    return nil, nil
}

// The element of a loop over a list: its type and where the first one is among the sample values. nil for a range and for what is not known.
@(private)
LoopElement :: struct {
    document: ^Document,            // where the type is written
    type: ^ast.Expr,
    path: string,
}

@(private)
loopElement :: proc(project: ^Project, document: ^Document, layout: ^LayoutFunction, loop: int) -> LoopElement {
    over, is_field := document.nodes[loop].over.derived_expr.(^ast.Selector_Expr)
    if !is_field { return {} }
    path: string
    holder: ^Document
    held: ^StructType
    #partial switch base in over.expr.derived_expr {
    case ^ast.Ident:
        above: int = loopOf(document, document.nodes[loop].parent, base.name)
        if above != NODE_NONE {
            if document.nodes[above].variables[0] != base.name { return {} }        // its index
            outer: LoopElement = loopElement(project, document, layout, above)
            if outer.type == nil { return {} }
            holder, held = structOf(project, outer.document, outer.type)
            path = fmt.tprintf("%s.", outer.path)
        } else if base.name == layout.state_name {
            holder, held = StructIn(project, document, layout.state_type)
        }
    case ^ast.Selector_Expr:
        // `s.mixer.tracks`
        names: [dynamic]string = make([dynamic]string, context.temp_allocator)
        at: ^ast.Expr = over.expr
        for {
            selector, is_selector := at.derived_expr.(^ast.Selector_Expr)
            if !is_selector { break }
            append(&names, selector.field.name)
            at = selector.expr
        }
        if root, is_name := at.derived_expr.(^ast.Ident); !is_name || root.name != layout.state_name || loopOf(document, document.nodes[loop].parent, root.name) != NODE_NONE { return {} }
        holder, held = StructIn(project, document, layout.state_type)
        #reverse for name in names {
            type: ^ast.Expr = fieldTypeIn(held, name)
            if type == nil { return {} }
            holder, held = structOf(project, holder, type)
            path = fmt.tprintf("%s%s.", path, name)
        }
    }
    type: ^ast.Expr = fieldTypeIn(held, over.field.name)
    if type == nil { return {} }
    path = elementPath(fmt.tprintf("%s%s", path, over.field.name), 0)
    #partial switch list in type.derived_expr {
    case ^ast.Array_Type: return {holder, list.elem, path}
    case ^ast.Dynamic_Array_Type: return {holder, list.elem, path}
    }
    return {}
}

@(private)
fieldTypeIn :: proc(held: ^StructType, name: string) -> ^ast.Expr {
    if held == nil { return nil }
    for field in held.type.fields.list { for field_name in field.names { if lastName(field_name) == name { return field.type } } }
    return nil
}

// The loop a name is a variable of, looked for from `from` outwards
@(private)
loopOf :: proc(document: ^Document, from: int, name: string) -> int {
    for at := from; at != NODE_NONE; at = document.nodes[at].parent {
        node: ^Node = &document.nodes[at]
        if node.kind == .LOOP && (node.variables[0] == name || node.variables[1] == name) { return at }
    }
    return NODE_NONE
}

// One line of the list of a row
@(private)
FieldOption :: struct {
    label: string,
    source: string,             // what the call gets
    path: string,               // of the sample value
    loop: int,                  // the loop whose element it is in, NODE_NONE for the state
    adds: bool,                 // a new field
    refer: bool,                // the loop has to give its element by reference first
    plain: bool,                // texts that are written out in the call
}

// What fits an argument: the elements of the loops around it, the inner one first, then the state, then the new fields
@(private)
fieldsFitting :: proc(editor: ^Editor, node_index: int, about: Argument, options: ^[dynamic]FieldOption) {
    document: ^Document = editor.interpreter.document
    fieldsOffered(&editor.project, document, layoutNow(editor), node_index, selectionAll(editor), about, options)
}

@(private)
fieldsOffered :: proc(project: ^Project, document: ^Document, layout: ^LayoutFunction, node_index: int, nodes: []int, about: Argument, options: ^[dynamic]FieldOption) {
    points: bool = false
    if _, is_pointer := reflect.type_info_base(type_info_of(about.type)).variant.(^runtime.Type_Info_Pointer); is_pointer { points = true }
    makes: bool = fieldType(document, ProcedureOf(&document.nodes[node_index]), about) != ""
    added: [dynamic]FieldOption = make([dynamic]FieldOption, context.temp_allocator)
    loops: for loop := document.nodes[node_index].parent; loop != NODE_NONE; loop = document.nodes[loop].parent {
        node: ^Node = &document.nodes[loop]
        if node.kind != .LOOP { continue }
        // an element outside of the loop would not know the name
        for other in nodes { if !nodeUnder(document, other, loop) { continue loops } }
        seen :: proc(document: ^Document, from: int, name: string, loop: int) -> bool { return name != "" && name != "_" && loopOf(document, from, name) == loop }
        name: string = node.variables[0]
        if seen(document, node_index, name, loop) {
            element: LoopElement = loopElement(project, document, layout, loop)
            if element.type != nil {
                _, is_pointer := element.type.derived_expr.(^ast.Pointer_Type)
                if written := fieldSource(element.document, about, element.type, name); written != "" { append(options, FieldOption{label = name, source = written, path = element.path, loop = loop, refer = points && !node.by_reference}) }
                refer: bool = points && !node.by_reference && !is_pointer
                holder, held := structOf(project, element.document, element.type)
                if held != nil {
                    for field in held.type.fields.list {
                        for field_name in field.names {
                            place: string = fmt.tprintf("%s.%s", name, lastName(field_name))
                            if written := fieldSource(holder, about, field.type, place); written != "" { append(options, FieldOption{label = place, source = written, path = fmt.tprintf("%s.%s", element.path, lastName(field_name)), loop = loop, refer = refer}) }
                        }
                    }
                    if makes && holder == document { append(&added, FieldOption{label = fmt.tprintf("New field of %s", name), loop = loop, adds = true}) }
                }
            } else if _, is_range := node.over.derived_expr.(^ast.Binary_Expr); is_range && about.type == int {
                append(options, FieldOption{label = name, source = name, loop = loop})
            }
        }
        if index := node.variables[1]; about.type == int && seen(document, node_index, index, loop) { append(options, FieldOption{label = index, source = index, loop = loop}) }
    }
    holder, state := StructIn(project, document, layout.state_type)
    if state != nil {
        for field in state.type.fields.list {
            for field_name in field.names {
                name: string = lastName(field_name)
                if written := fieldSource(holder, about, field.type, fmt.tprintf("%s.%s", layout.state_name, name)); written != "" { append(options, FieldOption{label = name, source = written, path = name, loop = NODE_NONE}) }
            }
        }
        if makes && holder == document { append(&added, FieldOption{label = "New field", loop = NODE_NONE, adds = true}) }
    }
    append(options, ..added[:])
}

@(private)
optionOf :: proc(options: []FieldOption, source: string) -> int {
    for option, i in options { if !option.adds && option.source == source && source != "" { return i } }
    return -1
}

// A widget that writes into the element of a loop needs it by reference: `for item in s.items` becomes `for &item in s.items`
@(private)
loopRefer :: proc(document: ^Document, history: ^History, loop: int) {
    node: ^Node = &document.nodes[loop]
    if !node.by_reference { SourceReplace(document, history, {node.variable_at, node.variable_at}, "&") }
}

@(private)
fieldTake :: proc(editor: ^Editor, about: Argument, option: FieldOption) {
    if option.adds {
        editor.edit = {kind = .ARGUMENT_FIELD, field = strings.clone(about.name, context.temp_allocator), place = about.place, parent = option.loop}
        return
    }
    RequestArgument(editor, about.place, about.name, option.source)
    if option.refer { editor.edit.refer = option.loop + 1 }
}

// The row of a value that is a field of the state, or that one is looked for (`=`). False: it has another control.
@(private)
valueRow :: proc(editor: ^Editor, ctx: ^ui.Context, title: string, node_index: int, about: Argument, value: ^ast.Expr, source: string) -> bool {
    id: string = ui.UiFormat(ctx, "##field_%s", about.name)
    looked: bool = editor.argument_fields != 0 && editor.argument_fields == ui.UiId(ctx, id)
    if looked && !ui.UiIsOpen(ctx, ui.UiId(ctx, id)) {
        // closed without a choice
        editor.argument_fields, looked = 0, false
    }
    options: [dynamic]FieldOption = make([dynamic]FieldOption, context.temp_allocator)
    fieldsFitting(editor, node_index, about, &options)
    field: int = optionOf(options[:], source)
    if field < 0 && !looked { return false }
    labels: [dynamic]string = make([dynamic]string, context.temp_allocator)
    append(&labels, "Plain value" if field >= 0 else (source if value != nil else "default"))
    for option in options { append(&labels, option.label) }
    append(&labels, "Type source")
    selected: int = field + 1
    if row(ctx, title) {
        if ui.UiDropdown(ctx, id, labels[:], &selected, {ui.Grow(), {}}) && selected != field + 1 {
            editor.argument_fields = 0
            if selected > len(options) {
                argumentTypeStart(editor, ctx, about)
            } else if selected == 0 {
                // what it is now stays, in a loop what the first one has
                RequestArgument(editor, about.place, about.name, valueText(stateValue(&editor.interpreter, options[field].path), about))
            } else {
                fieldTake(editor, about, options[selected - 1])
            }
        }
        argumentMark(editor, ctx, about, value != nil, true, true, true)
    }
    return true
}

// A value of the state as the source writes it
@(private)
valueText :: proc(value: Value, about: Argument) -> string {
    #partial switch held in value {
    case bool: return "true" if held else "false"
    case string: return fmt.tprintf("%q", held)
    case f64: return numberText(f32(held)) if about.type == f32 else fmt.tprintf("%d", int(held))
    }
    switch about.type {
    case bool: return "false"
    case string: return `""`
    }
    return "0"
}

// The list of a row that points at the state: what the call has now, the fields that fit, nothing when it can be left out, and a new one
@(private)
fieldChoice :: proc(editor: ^Editor, ctx: ^ui.Context, id: string, node_index: int, about: Argument, source: string) {
    options: [dynamic]FieldOption = make([dynamic]FieldOption, context.temp_allocator)
    if about.optional { append(&options, FieldOption{label = "none"}) }
    if about.type == []string { append(&options, FieldOption{label = "Plain texts", plain = true}) }
    fieldsFitting(editor, node_index, about, &options)
    selected: int = optionOf(options[:], source)
    if about.optional && (source == "" || source == "nil") { selected = 0 }
    node: ^Node = &editor.interpreter.document.nodes[node_index]
    if textLiteral(about, ArgumentFind(node.call, about.place, about.name)) != nil { for option, i in options { if option.plain { selected = i } } }
    if selected < 0 && source != "" {
        // something else, such as `&s.items[0].done`
        selected = 0
        inject_at(&options, 0, FieldOption{label = source, source = source})
    }
    labels: []string = make([]string, len(options), context.temp_allocator)
    for option, i in options { labels[i] = option.label }
    before: int = selected
    if !ui.UiDropdown(ctx, id, labels, &selected, {ui.Grow(), {}}) || selected == before { return }
    option: FieldOption = options[selected]
    if option.plain {
        RequestArgument(editor, about.place, about.name, textsPlain(&editor.interpreter, options[before].path if before >= 0 else ""))
    } else if option.source == "" && !option.adds { RequestArgumentReset(editor, about.name) } else { fieldTake(editor, about, option) }
}

// Makes a field for an argument of an element and gives it to the call, as one step: in the state, or in the element of a loop around it. `name`: of a field of the argument ("card.folded").
ArgumentFieldAdd :: proc(project: ^Project, document: ^Document, history: ^History, layout_name: string, node: int, place: int, loop: int = NODE_NONE, name: string = "") -> (text: string, error: StructureError) {
    entry: ^Procedure = ProcedureOf(&document.nodes[node])
    layout: ^LayoutFunction = LayoutFind(document, layout_name)
    if layout == nil || place < 1 || place >= ArgumentCount(entry) { return "", .NOT_POSSIBLE }
    about: Argument = ArgumentAt(entry, place)
    if name != "" {
        known: bool
        about, known = argumentNamed(entry, name)
        if !known { return "", .NOT_POSSIBLE }
    }
    type: string = fieldType(document, entry, about)
    if type == "" { return "", .NOT_POSSIBLE }
    before: int = history.done
    written: string
    written, error = fieldMake(project, document, history, layout_name, loop, fieldNameFor(&document.nodes[node], about), type)
    if error != .NONE { return "", error }
    // the field moved the bytes, not the tree; the file says how the type is used: a list with a length is cut
    _, held := fieldHolder(project, document, LayoutFind(document, layout_name), loop)
    text = fieldSource(document, about, fieldTypeIn(held, written[strings.last_index_byte(written, '.') + 1:]), written)
    if loop != NODE_NONE && strings.has_prefix(text, "&") { loopRefer(document, history, loop) }
    error = ArgumentSet(document, history, node, place, about.name, text) if text != "" else .NOT_POSSIBLE
    if error != .NONE { for history.done > before { Undo(document, history) } } else { stepJoin(history, before) }
    return text, error
}

// The struct of the state, or of the element of a loop
@(private)
fieldHolder :: proc(project: ^Project, document: ^Document, layout: ^LayoutFunction, loop: int) -> (^Document, ^StructType) {
    if loop == NODE_NONE { return StructIn(project, document, layout.state_type) }
    element: LoopElement = loopElement(project, document, layout, loop)
    if element.type == nil { return nil, nil }
    return structOf(project, element.document, element.type)
}

// Adds a field to it and says how the layout writes it: `s.login_disabled`, `card.title_text`. The name gets a number when it is there already.
@(private)
fieldMake :: proc(project: ^Project, document: ^Document, history: ^History, layout_name: string, loop: int, wanted: string, type: string) -> (written: string, error: StructureError) {
    layout: ^LayoutFunction = LayoutFind(document, layout_name)
    holder, held := fieldHolder(project, document, layout, loop)
    if held == nil || holder != document { return "", .OTHER_FILE }
    variable: string = layout.state_name if loop == NODE_NONE else document.nodes[loop].variables[0]
    // memory of its own: the edit reads the document again
    field: string = strings.clone(fieldNameFree(held, wanted), context.temp_allocator)
    written = fmt.tprintf("%s.%s", variable, field)
    return written, StateFieldAdd(document, history, strings.clone(held.name, context.temp_allocator), field, type)
}
