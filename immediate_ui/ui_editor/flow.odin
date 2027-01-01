package ui_editor

// Conditions and loops around elements: put there by the menu, and what they ask and go over is chosen from the state, as the arguments of a widget are (fields.odin).

import ui ".."
import "core:fmt"
import "core:odin/ast"
import "core:odin/tokenizer"
import "core:strings"

@(private = "file")
SHOWN :: Argument{name = "shown", type = bool}

// A name that `text` and the loops and parameters around a node do not have: "card", "card_2"; "j" after "i"
@(private)
variableFree :: proc(document: ^Document, layout: ^LayoutFunction, node: int, text: string, wanted: string) -> string {
    taken :: proc(document: ^Document, layout: ^LayoutFunction, node: int, text: string, name: string) -> bool {
        return name == layout.context_name || name == layout.state_name || loopOf(document, document.nodes[node].parent, name) != NODE_NONE || wordIn(textsBlank(text), name)
    }
    if wanted == "i" { for name in ([]string{"i", "j", "k"}) { if !taken(document, layout, node, text, name) { return name } } }
    base: string = wanted if !isKeyword(wanted) else "item"
    name: string = base
    for i := 2; taken(document, layout, node, text, name); i += 1 { name = fmt.tprintf("%s_%d", base, i) }
    return name
}

// The source without what is in its texts: "item%d" uses no variable
@(private = "file")
textsBlank :: proc(source: string) -> string {
    bytes: []u8 = make([]u8, len(source), context.temp_allocator)
    quote: u8
    for i := 0; i < len(source); i += 1 {
        letter: u8 = source[i]
        bytes[i] = letter if quote == 0 else ' '
        if quote == 0 {
            if letter == '"' || letter == '`' { quote = letter }
        } else if letter == '\\' && quote == '"' && i + 1 < len(source) {
            i += 1
            bytes[i] = ' '
        } else if letter == quote { quote = 0 }
    }
    return string(bytes)
}

@(private)
isKeyword :: proc(name: string) -> bool {
    for kind in tokenizer.Token_Kind.B_Keyword_Begin ..= tokenizer.Token_Kind.B_Keyword_End { if tokenizer.tokens[kind] == name { return true } }
    return false
}

// Puts siblings into `for i in 0 ..< 3`. Every round needs names of its own: one element with a name gets the number in it, others go into a container that has it. One step.
NodesRepeat :: proc(document: ^Document, history: ^History, layout_name: string, nodes: []int) -> StructureError {
    if !nodesSiblings(document, nodes) { return .SIBLINGS }
    layout: ^LayoutFunction = LayoutFind(document, layout_name)
    library: string = libraryName(document)
    first: ^Node = &document.nodes[nodes[0]]
    index: string = variableFree(document, layout, nodes[0], NodesText(document, nodes), "i")
    opening: string = fmt.tprintf("for %s in 0 ..< 3 {{}}", index)
    before: int = history.done
    error: StructureError
    if len(nodes) == 1 && first.call != nil && first.name != "" && !NameShown(first) && !strings.contains_any(first.name, "%\\") {
        name: ^ast.Expr = nameArgument(first.call)
        if !SourceReplace(document, history, spanOf(name.expr_base), fmt.tprintf("%sUiFormat(%s, \"%s%%d\", %s)", library, layout.context_name, first.name, index)) { return .SOURCE }
        error = NodesWrap(document, history, nodes, opening)
    } else {
        error = NodesWrap(document, history, nodes, fmt.tprintf("if %sUiContainer(%s, %sUiFormat(%s, \"item%%d\", %s)) {{}}", library, layout.context_name, library, layout.context_name, index))
        if error == .NONE {
            box: int = nodeFrom(document, LayoutFind(document, layout_name), history.place)
            error = NodeWrap(document, history, box, box, opening) if box != NODE_NONE else .NOT_POSSIBLE
        }
    }
    if error != .NONE { for history.done > before { Undo(document, history) } } else { stepJoin(history, before) }
    return error
}

// What a condition asks. One the canvas cannot work out would become a piece of code that is only kept: it is refused.
ConditionSet :: proc(document: ^Document, history: ^History, node: int, text: string) -> StructureError {
    if document.nodes[node].kind != .BRANCH { return .NOT_POSSIBLE }
    if !SourceReplace(document, history, spanOf(document.nodes[node].condition.expr_base), text) { return .SOURCE }
    return flowKept(document, history, node, .BRANCH)
}

@(private = "file")
flowKept :: proc(document: ^Document, history: ^History, node: int, kind: NodeKind) -> StructureError {
    if node < len(document.nodes) && document.nodes[node].kind == kind { return .NONE }
    Undo(document, history)
    return .UNKNOWN
}

// The condition an else can be added to: the node itself or the one it is directly in. NODE_NONE: there is none, or it has an else.
@(private)
branchWithoutElse :: proc(document: ^Document, node: int) -> int {
    if node == NODE_NONE { return NODE_NONE }
    branch: int = node if document.nodes[node].kind == .BRANCH else document.nodes[node].parent
    if branch == NODE_NONE || document.nodes[branch].kind != .BRANCH || document.nodes[branch].body.end == 0 || elseOf(document, branch) != NODE_NONE { return NODE_NONE }
    return branch
}

@(private)
elseOf :: proc(document: ^Document, branch: int) -> int {
    next: int = document.nodes[branch].next
    return next if next != NODE_NONE && document.nodes[next].kind == .OTHERWISE else NODE_NONE
}

// Gives a condition an else with a text in it: an empty one would show nothing to go on with. One step.
ElseAdd :: proc(project: ^Project, document: ^Document, history: ^History, layout_name: string, node: int) -> StructureError {
    branch: int = branchWithoutElse(document, node)
    if branch == NODE_NONE { return .NOT_POSSIBLE }
    before: int = history.done
    at: int = document.nodes[branch].body.end + 1          // behind the brace, before a comment there
    text: string = strings.concatenate({" else {", lineEnding(document), indentAt(document, document.nodes[branch].span.start), "}"}, context.temp_allocator)
    if !SourceReplace(document, history, {at, at}, text) { return .SOURCE }
    // the else comes after the condition and what is in it: their indexes stay
    other: int = elseOf(document, branch)
    error: StructureError = ElementInsert(project, document, history, layout_name, other, NODE_NONE, "UiText") if other != NODE_NONE else .NOT_POSSIBLE
    if error != .NONE { for history.done > before { Undo(document, history) } } else { stepJoin(history, before) }
    return error
}

// What a loop goes over: a list of the state (`s.cards`) or a range (`0 ..< 3`). Its variables stay, where one becomes the other they get what they need: `for i in 0 ..< 3`, `for card, i in s.cards`.
LoopSet :: proc(document: ^Document, history: ^History, layout_name: string, node: int, over: string) -> StructureError {
    loop: Node = document.nodes[node]
    if loop.kind != .LOOP { return .NOT_POSSIBLE }
    layout: ^LayoutFunction = LayoutFind(document, layout_name)
    _, was_range := loop.over.derived_expr.(^ast.Binary_Expr)
    is_range: bool = strings.contains(over, "..")
    body: string = SpanText(document, loop.body)
    item, index: string = loop.variables[0], loop.variables[1]
    reference: bool = loop.by_reference
    if was_range && !is_range {
        last: string = over[strings.last_index_byte(over, '.') + 1:]
        index = item
        item = variableFree(document, layout, node, body, singular(last))
        if item == index { item = fmt.tprintf("%s_2", item) }
        reference = false
    } else if !was_range && is_range {
        if item != "_" && wordIn(textsBlank(body), item) { return .LOOP_VARIABLE }
        item, index = index if index != "" && index != "_" else variableFree(document, layout, node, body, "i"), ""
        reference = false
    }
    head: Span = {loop.variable_at - (1 if loop.by_reference else 0), spanOf(loop.over.expr_base).end}
    text: string = fmt.tprintf("%s%s%s%s in %s", "&" if reference else "", item, ", " if index != "" else "", index, over)
    if !SourceReplace(document, history, head, text) { return .SOURCE }
    return flowKept(document, history, node, .LOOP)
}

// A new field of the state (or of the element of a loop) for a condition
@(private)
conditionField :: proc(project: ^Project, document: ^Document, history: ^History, layout_name: string, node: int, loop: int) -> (text: string, error: StructureError) {
    // named after what it shows
    named: int = document.nodes[node].first_child if document.nodes[node].first_child != NODE_NONE else node
    before: int = history.done
    text, error = fieldMake(project, document, history, layout_name, loop, fieldNameFor(&document.nodes[named], SHOWN), "bool")
    if error == .NONE { error = ConditionSet(document, history, node, text) }
    if error != .NONE { for history.done > before { Undo(document, history) } } else { stepJoin(history, before) }
    return text, error
}

// A new list for a loop, with a struct of its own to put fields into: `Item :: struct {}` and `items: []Item`
@(private)
loopList :: proc(project: ^Project, document: ^Document, history: ^History, layout_name: string, node: int) -> StructureError {
    layout: ^LayoutFunction = LayoutFind(document, layout_name)
    holder, state := StructIn(project, document, layout.state_type)
    if state == nil || holder != document { return .OTHER_FILE }
    type: string = "Item"
    for i := 2; wordIn(document.source, type); i += 1 { type = fmt.tprintf("Item_%d", i) }
    before: int = history.done
    at: int = state.span.start
    // over the comment of the struct
    for at > 0 {
        above: int = lineStart(document, at - 1)
        if !strings.has_prefix(strings.trim_space(document.source[above:at]), "//") { break }
        at = above
    }
    ending: string = lineEnding(document)
    error: StructureError = .NONE if SourceReplace(document, history, {at, at}, fmt.tprintf("%s :: struct {{%s}}%s%s", type, ending, ending, ending)) else .SOURCE
    written: string
    if error == .NONE { written, error = fieldMake(project, document, history, layout_name, NODE_NONE, "items", fmt.tprintf("[]%s", type)) }
    if error == .NONE { error = LoopSet(document, history, layout_name, node, written) }
    if error != .NONE { for history.done > before { Undo(document, history) } } else { stepJoin(history, before) }
    return error
}

// The lists a loop can go over: those of the elements of the loops around it, then those of the state. Bytes are a text field, and lists of the families are not made of sample values.
@(private)
listsOffered :: proc(project: ^Project, document: ^Document, layout: ^LayoutFunction, node_index: int, options: ^[dynamic]FieldOption) {
    add :: proc(document: ^Document, held: ^StructType, variable: string, label: bool, options: ^[dynamic]FieldOption) {
        for field in held.type.fields.list {
            element: ^ast.Expr
            #partial switch list in field.type.derived_expr {
            case ^ast.Array_Type: element = list.elem
            case ^ast.Dynamic_Array_Type: element = list.elem
            }
            if element == nil || lastName(element) == "u8" || nativeEntry(document, element, true) != nil { continue }
            for field_name in field.names {
                source: string = fmt.tprintf("%s.%s", variable, lastName(field_name))
                append(options, FieldOption{label = source if label else lastName(field_name), source = source, loop = NODE_NONE})
            }
        }
    }
    for loop := document.nodes[node_index].parent; loop != NODE_NONE; loop = document.nodes[loop].parent {
        if document.nodes[loop].kind != .LOOP { continue }
        name: string = document.nodes[loop].variables[0]
        if name == "_" || loopOf(document, document.nodes[node_index].parent, name) != loop { continue }
        element: LoopElement = loopElement(project, document, layout, loop)
        if element.type == nil { continue }
        if holder, held := structOf(project, element.document, element.type); held != nil { add(holder, held, name, true, options) }
    }
    holder, state := StructIn(project, document, layout.state_type)
    if state == nil { return }
    add(holder, state, layout.state_name, false, options)
    if holder == document { append(options, FieldOption{label = "New list", loop = NODE_NONE, adds = true}) }
}

// The row of a condition or a loop
@(private)
flowRow :: proc(editor: ^Editor, ctx: ^ui.Context, node_index: int) {
    document: ^Document = editor.interpreter.document
    node: ^Node = &document.nodes[node_index]
    about: Argument = SHOWN
    options: [dynamic]FieldOption = make([dynamic]FieldOption, context.temp_allocator)
    source: string
    if node.kind == .BRANCH {
        source = SpanText(document, spanOf(node.condition.expr_base))
        append(&options, FieldOption{label = "always", source = "true", loop = NODE_NONE})
        found: [dynamic]FieldOption = make([dynamic]FieldOption, context.temp_allocator)
        fieldsOffered(&editor.project, document, layoutNow(editor), node_index, {node_index}, about, &found)
        for option in found {
            append(&options, option)
            if !option.adds { append(&options, FieldOption{label = fmt.tprintf("not %s", option.label), source = fmt.tprintf("!%s", option.source), loop = option.loop}) }
        }
    } else {
        about.name = "over"
        source = SpanText(document, spanOf(node.over.expr_base))
        listsOffered(&editor.project, document, layoutNow(editor), node_index, &options)
    }
    if !sectionOpen(editor, ctx, "Condition" if node.kind == .BRANCH else "Loop") { return }
    if row(ctx, "Shown when" if node.kind == .BRANCH else "For each of") {
        if editor.argument_typed == ui.UiId(ctx, ui.UiFormat(ctx, "##source_%s", about.name)) {
            if text, done := sourceTyped(editor, ctx, about, source); done { RequestFlow(editor, text) }
        } else {
            selected: int = optionOf(options[:], source)
            if selected < 0 {
                selected = 0
                inject_at(&options, 0, FieldOption{label = source, source = source})
            }
            labels: [dynamic]string = make([dynamic]string, context.temp_allocator)
            for option in options { append(&labels, option.label) }
            append(&labels, "Type source")
            before: int = selected
            if editor.flow_made {
                // it was just put there: what it is about is asked first
                editor.flow_made = false
                ui.UiOpenSet(ctx, ui.UiId(ctx, "##flow"), true)
            }
            if ui.UiDropdown(ctx, "##flow", labels[:], &selected, {ui.Grow(), {}}) && selected != before {
                if selected == len(options) { argumentTypeStart(editor, ctx, about) } else if options[selected].adds { editor.edit = {kind = .FLOW_FIELD, parent = options[selected].loop} } else { RequestFlow(editor, options[selected].source) }
            }
        }
    }
    if node.kind == .BRANCH {
        if row(ctx, "Otherwise") {
            other: int = elseOf(document, node_index)
            if other != NODE_NONE {
                if ui.UiButton(ctx, "Select else") { SelectNode(editor, other) }
            } else if ui.UiButton(ctx, "Show something else") { RequestCommand(editor, .ADD_ELSE) }
        }
    }
    if node.kind == .LOOP {
        names: string = node.variables[0] if node.variables[1] == "" else fmt.tprintf("%s, %s", node.variables[0], node.variables[1])
        if row(ctx, "Names") { ui.UiLabel(ctx, names) }
    }
}

// The row of an else: what it is the other side of, and the way there
@(private)
elseRow :: proc(editor: ^Editor, ctx: ^ui.Context, node_index: int) {
    document: ^Document = editor.interpreter.document
    branch: int = nodeBefore(document, node_index)
    if branch == NODE_NONE || document.nodes[branch].condition == nil { return }
    if !sectionOpen(editor, ctx, "Else") { return }
    ui.UiLabelDim(ctx, ui.UiFormat(ctx, "Shown when this is false: %s.", SpanText(document, spanOf(document.nodes[branch].condition.expr_base))), .WORDS)
    if ui.UiButton(ctx, "Select condition") { SelectNode(editor, branch) }
}

// Changes what the selected condition asks or what the selected loop goes over
RequestFlow :: proc(editor: ^Editor, text: string) { editor.edit = {kind = .FLOW, text = strings.clone(text, context.temp_allocator)} }
