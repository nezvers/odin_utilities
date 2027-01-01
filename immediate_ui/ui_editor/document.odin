package ui_editor

// A source file with layout functions, as the editor sees it: the tagged functions as trees of nodes, the tagged styles, and for each the bytes of the source it came from.
// The source is the only truth. An edit replaces bytes (patch.odin) and the file is read again; nodes are indices, valid until the next edit, and NodePath finds one again by its names.

@(require) import "core:mem"         // only in a test
import "core:mem/virtual"
import "core:odin/ast"
import "core:odin/parser"
import "core:odin/tokenizer"
import "core:strings"

TAG_LAYOUT :: "ui:layout"
TAG_STYLE :: "ui:style"

NodeKind :: enum u8 {
    ROOT,           // the body of the function
    CONTAINER,      // `if ui.UiContainer(...) { ... }`
    WIDGET,         // a call without children, its result maybe kept in the state
    BRANCH,         // `if condition { ... }`
    OTHERWISE,      // the else of a BRANCH
    LOOP,           // `for i in 0 ..< s.count { ... }`, `for item, i in s.items { ... }`
    LAYOUT,         // a call of another layout function: `CardLayout(ctx, &s.card)`
    LOCKED,         // code the editor does not understand: shown, never run, never changed
}

NODE_NONE :: -1

// A range of bytes of the source
Span :: struct { start, end: int }

Node :: struct {
    kind: NodeKind,
    parent, first_child, last_child, next: int,
    procedure: string,          // "UiButton"
    name: string,               // the name argument: "login"; empty when the call has none or makes it while it runs
    span: Span,                 // the whole statement
    body: Span,                 // between the braces
    call: ^ast.Call_Expr,
    condition: ^ast.Expr,
    targets: []^ast.Expr,       // `s.login` of `s.login = ui.UiButton(...)`, two for a text field
    variables: [2]string,       // of a LOOP: the element, its index
    over: ^ast.Expr,            // what a LOOP goes over
    variable_at: int,           // where the name of its element is
    by_reference: bool,         // `for &item in`: a widget can write into the element
}

LayoutFunction :: struct {
    name: string,
    context_name: string,       // the names of the two parameters
    state_name: string,
    state_type: string,
    state_library: bool,        // the type is one of another package (`ui.ButtonState`)
    root: int,
}

StyleValue :: struct {
    name: string,
    type: string,               // "ButtonStyle"
    literal: ^ast.Comp_Lit,
    span: Span,
}

// A struct of the source: the state of a layout, or a part of one
StructType :: struct {
    name: string,
    type: ^ast.Struct_Type,
    span: Span,
}

Document :: struct {
    path: string,
    source: string,
    arena: virtual.Arena,       // everything read from the source, freed as one at the next read
    file: ^ast.File,
    layouts: [dynamic]LayoutFunction,
    styles: [dynamic]StyleValue,
    structs: [dynamic]StructType,
    nodes: [dynamic]Node,
    shared: [dynamic]SharedStyle,       // shared.odin
    widget_layouts: [dynamic]WidgetLayoutUse,       // widget_layouts.odin
    shared_name: string,                // of the proc, "" without one
    shared_parameter: string,
    shared_span: Span,
    shared_close: int,                  // its last brace
    themes: [dynamic]ThemeFunction,     // theme.odin
    theme_alias: string,                // the name the program calls its theme by, "" when this file does not say it
    theme_default: string,              // the theme that is
    theme_default_span: Span,
    failed: bool,               // the source has a syntax error: the trees are empty
}

// Reads a source. The document keeps a copy of it. False when it does not parse.
DocumentRead :: proc(document: ^Document, path: string, source: string) -> bool {
    arenaFree(document)
    document^ = {}
    if virtual.arena_init_growing(&document.arena) != nil { return false }
    context.allocator = virtual.arena_allocator(&document.arena)
    document.path = strings.clone(path)
    document.source = strings.clone(source)
    file: ^ast.File = new(ast.File)
    file.fullpath, file.src = document.path, document.source
    reader: parser.Parser = parser.default_parser()
    quiet :: proc(pos: tokenizer.Pos, fmt: string, args: ..any) {}
    reader.err, reader.warn = quiet, quiet
    document.file = file
    if !parser.parse_file(&reader, file) || file.syntax_error_count > 0 {
        document.failed = true
        return false
    }
    for statement in file.decls {
        declaration, is_value := statement.derived_stmt.(^ast.Value_Decl)
        if !is_value || len(declaration.names) != 1 || len(declaration.values) != 1 { continue }
        if type, is_struct := declaration.values[0].derived_expr.(^ast.Struct_Type); is_struct {
            append(&document.structs, StructType{lastName(declaration.names[0]), type, spanOf(declaration.node)})
        }
        if hasTag(declaration.docs, TAG_LAYOUT) { layoutRead(document, declaration) }
        if hasTag(declaration.docs, TAG_SHARED) { sharedRead(document, declaration) }
        if hasTag(declaration.docs, TAG_THEME) { themeRead(document, declaration) }
        if hasTag(declaration.docs, TAG_THEME_DEFAULT) { themeDefaultRead(document, declaration) }
        if hasTag(declaration.docs, TAG_STYLE) { styleRead(document, declaration) }
    }
    return true
}

@(private)
arenaFree :: proc(document: ^Document) {
    // the system gives the same place out again: in a test what was there is made unreadable first, so a pointer that was kept is noticed
    when ODIN_TEST {
        for block := document.arena.curr_block; block != nil; block = block.prev { mem.set(block.base, 0xDD, int(block.used)) }
    }
    virtual.arena_destroy(&document.arena)
}

DocumentFree :: proc(document: ^Document) {
    arenaFree(document)
    document^ = {}
}

LayoutFind :: proc(document: ^Document, name: string) -> ^LayoutFunction {
    for &layout in document.layouts {
        if layout.name == name { return &layout }
    }
    return nil
}

StyleFind :: proc(document: ^Document, name: string) -> ^StyleValue {
    for &style in document.styles {
        if style.name == name { return &style }
    }
    return nil
}

StructFind :: proc(document: ^Document, name: string) -> ^StructType {
    for &type in document.structs {
        if type.name == name { return &type }
    }
    return nil
}

// The node at the end of a path of names ("card", "actions", "login"); branches, loops and containers without a name are looked through, as the ids of the library do. NODE_NONE when there is none.
NodePath :: proc(document: ^Document, layout: ^LayoutFunction, names: ..string) -> int {
    at: int = layout.root
    for name in names {
        at = nodeNamed(document, at, name)
        if at == NODE_NONE { break }
    }
    return at
}

@(private)
nodeNamed :: proc(document: ^Document, parent: int, name: string) -> int {
    for child := document.nodes[parent].first_child; child != NODE_NONE; child = document.nodes[child].next {
        node: ^Node = &document.nodes[child]
        if node.kind == .BRANCH || node.kind == .OTHERWISE || node.kind == .LOOP || (node.kind == .CONTAINER && node.name == "") {
            found: int = nodeNamed(document, child, name)
            if found != NODE_NONE { return found }
        } else if node.name == name && name != "" {
            return child
        }
    }
    return NODE_NONE
}

SpanText :: proc(document: ^Document, span: Span) -> string {
    return document.source[span.start:span.end]
}

@(private)
spanOf :: proc(node: ast.Node) -> Span {
    return {node.pos.offset, node.end.offset}
}

@(private)
hasTag :: proc(docs: ^ast.Comment_Group, tag: string) -> bool {
    if docs == nil { return false }
    for comment in docs.list {
        if strings.trim_space(strings.trim_prefix(comment.text, "//")) == tag { return true }
    }
    return false
}

// The last name of `ui.UiButton` or `UiButton`
@(private)
lastName :: proc(expression: ^ast.Expr) -> string {
    if expression == nil { return "" }
    #partial switch value in expression.derived_expr {
    case ^ast.Ident: return value.name
    case ^ast.Selector_Expr: return value.field.name
    }
    return ""
}

@(private)
styleRead :: proc(document: ^Document, declaration: ^ast.Value_Decl) {
    literal, is_literal := declaration.values[0].derived_expr.(^ast.Comp_Lit)
    if !is_literal { return }
    append(&document.styles, StyleValue{name = lastName(declaration.names[0]), type = lastName(literal.type), literal = literal, span = spanOf(declaration.node)})
}

@(private)
layoutRead :: proc(document: ^Document, declaration: ^ast.Value_Decl) {
    literal, is_procedure := declaration.values[0].derived_expr.(^ast.Proc_Lit)
    if !is_procedure || literal.body == nil { return }
    layout: LayoutFunction = {name = lastName(declaration.names[0])}
    parameter: int
    for field in literal.type.params.list {
        for name in field.names {
            switch parameter {
            case 0: layout.context_name = lastName(name)
            case 1:
                layout.state_name = lastName(name)
                if pointer, is_pointer := field.type.derived_expr.(^ast.Pointer_Type); is_pointer {
                    layout.state_type = lastName(pointer.elem)
                    _, layout.state_library = pointer.elem.derived_expr.(^ast.Selector_Expr)
                }
            }
            parameter += 1
        }
    }
    layout.root = nodeAdd(document, NODE_NONE, {kind = .ROOT, name = layout.name, span = spanOf(declaration.node)})
    blockRead(document, layout.root, literal.body)
    append(&document.layouts, layout)
}

@(private)
nodeAdd :: proc(document: ^Document, parent: int, node: Node) -> int {
    index: int = len(document.nodes)
    added: Node = node
    added.parent, added.first_child, added.last_child, added.next = parent, NODE_NONE, NODE_NONE, NODE_NONE
    append(&document.nodes, added)
    if parent != NODE_NONE {
        above: ^Node = &document.nodes[parent]
        if above.first_child == NODE_NONE { above.first_child = index } else { document.nodes[above.last_child].next = index }
        above.last_child = index
    }
    return index
}

@(private)
blockRead :: proc(document: ^Document, parent: int, body: ^ast.Stmt) {
    block, is_block := body.derived_stmt.(^ast.Block_Stmt)
    if !is_block { return }
    document.nodes[parent].body = {block.open.offset + 1, block.close.offset}
    for statement in block.stmts { statementRead(document, parent, statement) }
}

// A call the editor can run. One of a widget family has to be of the package the file imports: a program may have a UiChart of its own.
@(private)
knownCall :: proc(document: ^Document, expression: ^ast.Expr, container: bool) -> (^ast.Call_Expr, bool) {
    call, is_call := expression.derived_expr.(^ast.Call_Expr)
    if !is_call { return nil, false }
    entry := procedureFind(lastName(call.expr))
    if entry == nil || entry.container != container { return call, false }
    if entry.family == "" { return call, true }
    selector, is_selector := call.expr.derived_expr.(^ast.Selector_Expr)
    alias, imported := familyAlias(document, entry.family)
    return call, is_selector && imported && lastName(selector.expr) == alias
}

// The argument that is the name, nil when the call has none
@(private)
nameArgument :: proc(call: ^ast.Call_Expr) -> ^ast.Expr {
    entry: ^Procedure = procedureFind(lastName(call.expr))
    place: int = entry.name_at if entry != nil && entry.name_at != 0 else 1
    if place == 1 { return call.args[1] if len(call.args) > 1 else nil }
    return ArgumentFind(call, place, "name") if place > 0 else nil
}

@(private)
callName :: proc(call: ^ast.Call_Expr) -> string {
    expression: ^ast.Expr = nameArgument(call)
    if expression == nil { return "" }
    literal, is_literal := expression.derived_expr.(^ast.Basic_Lit)
    if !is_literal || literal.tok.kind != .String { return "" }
    return strings.trim(literal.tok.text, "\"`")
}

@(private)
statementRead :: proc(document: ^Document, parent: int, statement: ^ast.Stmt) {
    span: Span = spanOf(statement.stmt_base)
    #partial switch value in statement.derived_stmt {
    case ^ast.Expr_Stmt:
        if call, known := knownCall(document, value.expr, false); known {
            nodeAdd(document, parent, {kind = .WIDGET, procedure = lastName(call.expr), name = callName(call), span = span, call = call})
            return
        }
        if call, is_layout := layoutCall(value.expr); is_layout {
            nodeAdd(document, parent, {kind = .LAYOUT, procedure = lastName(call.expr), span = span, call = call})
            return
        }
    case ^ast.Assign_Stmt:
        if len(value.rhs) != 1 || value.op.kind != .Eq { break }
        if call, known := knownCall(document, value.rhs[0], false); known {
            nodeAdd(document, parent, {kind = .WIDGET, procedure = lastName(call.expr), name = callName(call), span = span, call = call, targets = value.lhs})
            return
        }
    case ^ast.If_Stmt:
        if value.init != nil || value.label != nil { break }
        if call, known := knownCall(document, value.cond, true); known && value.else_stmt == nil {
            index: int = nodeAdd(document, parent, {kind = .CONTAINER, procedure = lastName(call.expr), name = callName(call), span = span, call = call})
            blockRead(document, index, value.body)
            return
        }
        if !expressionKnown(value.cond) { break }
        index: int = nodeAdd(document, parent, {kind = .BRANCH, span = span, condition = value.cond})
        blockRead(document, index, value.body)
        if value.else_stmt != nil {
            other: int = nodeAdd(document, parent, {kind = .OTHERWISE, span = spanOf(value.else_stmt.stmt_base)})
            if _, chained := value.else_stmt.derived_stmt.(^ast.If_Stmt); chained {
                statementRead(document, other, value.else_stmt)
            } else {
                blockRead(document, other, value.else_stmt)
            }
        }
        return
    case ^ast.Range_Stmt:
        if value.label != nil || value.reverse || value.unroll || value.init != nil || len(value.vals) == 0 || len(value.vals) > 2 || !loopKnown(value.expr) { break }
        node: Node = {kind = .LOOP, span = span, over = value.expr}
        for variable, i in value.vals {
            name: ^ast.Expr = variable
            address, is_address := name.derived_expr.(^ast.Unary_Expr)
            if is_address { name = address.expr }           // `for &item in s.items`
            if i == 0 { node.variable_at, node.by_reference = name.pos.offset, is_address }
            node.variables[i] = lastName(name)
        }
        index: int = nodeAdd(document, parent, node)
        blockRead(document, index, value.body)
        return
    }
    nodeAdd(document, parent, {kind = .LOCKED, span = span})
}

// `CardLayout(ctx, &s.card)`: a proc that is not one of the library and takes the context and a state. Whether it is a layout of the project is known when it runs.
@(private)
layoutCall :: proc(expression: ^ast.Expr) -> (^ast.Call_Expr, bool) {
    call, is_call := expression.derived_expr.(^ast.Call_Expr)
    if !is_call || len(call.args) != 2 { return nil, false }
    _, is_context := call.args[0].derived_expr.(^ast.Ident)
    state: ^ast.Expr = call.args[1]
    if address, is_address := state.derived_expr.(^ast.Unary_Expr); is_address && address.op.kind == .And { state = address.expr }
    #partial switch _ in state.derived_expr {
    case ^ast.Ident, ^ast.Selector_Expr, ^ast.Index_Expr:
        return call, is_context && strings.has_suffix(lastName(call.expr), "Layout")
    }
    return nil, false
}

// A range of numbers, or a list of the state
@(private)
loopKnown :: proc(over: ^ast.Expr) -> bool {
    if range, is_range := over.derived_expr.(^ast.Binary_Expr); is_range && (range.op.kind == .Range_Half || range.op.kind == .Range_Full) {
        return expressionKnown(range.left) && expressionKnown(range.right)
    }
    _, is_field := over.derived_expr.(^ast.Selector_Expr)
    return is_field
}
