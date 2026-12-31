package ui_editor

// Runs a layout function from its source: walks the nodes and calls the real procs of the ui library, so what the editor shows is laid out and drawn by the code the program uses.
// The state of the function is a table of sample values by field name. Every element the ui makes is noted with the node it came from.

import ui ".."
import "core:odin/ast"
import "core:strconv"
import "core:strings"

Value :: union { bool, f64, string }

Interpreter :: struct {
    document: ^Document,
    layout: ^LayoutFunction,
    state: map[string]Value,            // the sample state: read and written by the layout
    styles: map[string]rawptr,          // the styles of the document as values, made on first use; they live until StylesForget
    element_nodes: [dynamic]int,        // by element index of the frame: the node, NODE_NONE for none
    problem: string,                    // the first thing that could not be run in the last frame
}

InterpreterInit :: proc(interpreter: ^Interpreter, document: ^Document, layout_name: string) -> bool {
    interpreter.document = document
    interpreter.layout = LayoutFind(document, layout_name)
    StylesForget(interpreter)
    return interpreter.layout != nil
}

// Gives a field of the sample state a value. The table owns its names and texts: the ones of the source are gone after the next edit.
StateSet :: proc(interpreter: ^Interpreter, field: string, value: Value) {
    kept: Value = value
    if text, is_text := value.(string); is_text { kept = strings.clone(text) }
    if old, found := &interpreter.state[field]; found {
        if text, is_text := old.(string); is_text { delete(text) }
        old^ = kept
        return
    }
    interpreter.state[strings.clone(field)] = kept
}

// The source changed: the values of the styles are read again
StylesForget :: proc(interpreter: ^Interpreter) {
    for _, value in interpreter.styles { free(value) }
    clear(&interpreter.styles)
}

InterpreterFree :: proc(interpreter: ^Interpreter) {
    StylesForget(interpreter)
    delete(interpreter.styles)
    for field, value in interpreter.state {
        if text, is_text := value.(string); is_text { delete(text) }
        delete(field)
    }
    delete(interpreter.state)
    delete(interpreter.element_nodes)
    interpreter^ = {}
}

// Declares the layout in a frame that is open (between UiBegin and UiEnd)
InterpreterRun :: proc(interpreter: ^Interpreter, ctx: ^ui.Context) {
    interpreter.problem = ""
    clear(&interpreter.element_nodes)
    elementsNote(interpreter, ctx, NODE_NONE)
    childrenRun(interpreter, ctx, interpreter.layout.root)
}

// The elements declared since the last note came from this node
@(private)
elementsNote :: proc(interpreter: ^Interpreter, ctx: ^ui.Context, node: int) {
    for len(interpreter.element_nodes) < ctx.element_count { append(&interpreter.element_nodes, node) }
}

@(private)
childrenRun :: proc(interpreter: ^Interpreter, ctx: ^ui.Context, parent: int) {
    nodes: []Node = interpreter.document.nodes[:]
    taken: bool             // the BRANCH before an OTHERWISE was taken
    for index := nodes[parent].first_child; index != NODE_NONE; index = nodes[index].next {
        node: ^Node = &nodes[index]
        switch node.kind {
        case .ROOT, .LOCKED:
        case .BRANCH:
            taken, _ = evaluate(interpreter, node.condition).(bool)
            if taken { childrenRun(interpreter, ctx, index) }
        case .OTHERWISE:
            if !taken { childrenRun(interpreter, ctx, index) }
        case .CONTAINER, .WIDGET:
            call: Call = {interpreter, ctx, node}
            entry: ^Procedure = procedureFind(node.procedure)
            result: Value = entry.run(&call)
            elementsNote(interpreter, ctx, index)
            if node.kind == .CONTAINER {
                childrenRun(interpreter, ctx, index)
                ui.ElementClose(ctx)
            } else if node.target != nil && result != nil {
                if selector, is_field := node.target.derived_expr.(^ast.Selector_Expr); is_field { StateSet(interpreter, selector.field.name, result) }
            }
        }
    }
}

// ------------------------------------------------------------------------------------------------------------------------
// The procs of the library a layout may call

Call :: struct {
    interpreter: ^Interpreter,
    ctx: ^ui.Context,
    node: ^Node,
}

Procedure :: struct {
    name: string,
    container: bool,                    // it opens an element whose children follow
    style: typeid,
    style_argument: int,                // the place of the style among the arguments
    run: proc(call: ^Call) -> Value,
}

@(private)
PROCEDURES := [?]Procedure{
    {"UiContainer", true, ui.BoxStyle, 2, proc(call: ^Call) -> Value {
        // the deferred close would run at the end of this proc: the element is opened as UiContainer does and closed by childrenRun
        ui.UiContainerOpen(call.ctx, argument(call, 1, "name", string), argumentStyle(call, 2, ui.BoxStyle))
        return nil
    }},
    {"UiText", false, ui.TextStyle, 3, proc(call: ^Call) -> Value {
        ui.UiText(call.ctx, argument(call, 1, "name", string), argument(call, 2, "text", string), argumentStyle(call, 3, ui.TextStyle))
        return nil
    }},
    {"UiButton", false, ui.ButtonStyle, 6, proc(call: ^Call) -> Value {
        return ui.UiButton(call.ctx, argument(call, 1, "name", string), disabled = argument(call, 3, "disabled", bool), text = argument(call, 5, "text", string), style = argumentStyle(call, 6, ui.ButtonStyle))
    }},
}

@(private)
procedureFind :: proc(name: string) -> ^Procedure {
    for &entry in PROCEDURES {
        if entry.name == name { return &entry }
    }
    return nil
}

// The argument at a place or with a name (`disabled = s.busy`), nil when the call does not give it
ArgumentFind :: proc(call: ^ast.Call_Expr, place: int, name: string) -> ^ast.Expr {
    for expression, i in call.args {
        if field, is_field := expression.derived_expr.(^ast.Field_Value); is_field {
            if lastName(field.field) == name { return field.value }
        } else if i == place {
            return expression
        }
    }
    return nil
}

@(private)
argument :: proc(call: ^Call, place: int, name: string, $T: typeid) -> T {
    expression: ^ast.Expr = ArgumentFind(call.node.call, place, name)
    if expression == nil { return {} }
    value, ok := evaluate(call.interpreter, expression).(T)
    if !ok { call.interpreter.problem = SpanText(call.interpreter.document, spanOf(expression.expr_base)) }
    return value
}

// The name of the style a call uses: "LOGIN" of `style = &LOGIN`
CallStyleName :: proc(node: ^Node) -> string {
    entry: ^Procedure = procedureFind(node.procedure)
    if entry == nil { return "" }
    expression: ^ast.Expr = ArgumentFind(node.call, entry.style_argument, "style")
    if expression == nil { return "" }
    address, is_address := expression.derived_expr.(^ast.Unary_Expr)
    if !is_address || address.op.kind != .And { return "" }
    return lastName(address.expr)
}

@(private)
argumentStyle :: proc(call: ^Call, place: int, $T: typeid) -> ^T {
    name: string = CallStyleName(call.node)
    if name == "" { return nil }
    interpreter: ^Interpreter = call.interpreter
    if value, found := interpreter.styles[name]; found { return cast(^T)value }
    style: ^StyleValue = StyleFind(interpreter.document, name)
    if style == nil {
        interpreter.problem = name
        return nil
    }
    value: ^T = new(T)
    if !LiteralInto(value^, style.literal) { interpreter.problem = name }
    interpreter.styles[name] = value
    return value
}

// ------------------------------------------------------------------------------------------------------------------------
// Expressions: literals, fields of the state, not, and, or, comparisons

@(private)
expressionKnown :: proc(expression: ^ast.Expr) -> bool {
    #partial switch value in expression.derived_expr {
    case ^ast.Basic_Lit: return true
    case ^ast.Ident: return value.name == "true" || value.name == "false"
    case ^ast.Selector_Expr:
        _, plain := value.expr.derived_expr.(^ast.Ident)
        return plain
    case ^ast.Paren_Expr: return expressionKnown(value.expr)
    case ^ast.Unary_Expr: return (value.op.kind == .Not || value.op.kind == .Sub) && expressionKnown(value.expr)
    case ^ast.Binary_Expr:
        #partial switch value.op.kind {
        case .Cmp_And, .Cmp_Or, .Cmp_Eq, .Not_Eq, .Lt, .Gt, .Lt_Eq, .Gt_Eq: return expressionKnown(value.left) && expressionKnown(value.right)
        }
    }
    return false
}

@(private)
evaluate :: proc(interpreter: ^Interpreter, expression: ^ast.Expr) -> Value {
    #partial switch value in expression.derived_expr {
    case ^ast.Basic_Lit:
        #partial switch value.tok.kind {
        case .String:
            text, _, error := strconv.unquote_string(value.tok.text, allocator = context.temp_allocator)
            return text if error == nil else strings.trim(value.tok.text, "\"`")
        case .Integer, .Float:
            number, _ := strconv.parse_f64(value.tok.text)
            return number
        }
    case ^ast.Ident:
        if value.name == "true" { return true }
        if value.name == "false" { return false }
    case ^ast.Selector_Expr:
        if lastName(value.expr) == interpreter.layout.state_name { return interpreter.state[value.field.name] }
    case ^ast.Paren_Expr:
        return evaluate(interpreter, value.expr)
    case ^ast.Unary_Expr:
        inner: Value = evaluate(interpreter, value.expr)
        #partial switch value.op.kind {
        case .Not:
            truth, _ := inner.(bool)
            return !truth
        case .Sub:
            number, _ := inner.(f64)
            return -number
        }
    case ^ast.Binary_Expr:
        left: Value = evaluate(interpreter, value.left)
        #partial switch value.op.kind {
        case .Cmp_And:
            a, _ := left.(bool)
            b, _ := evaluate(interpreter, value.right).(bool)
            return a && b
        case .Cmp_Or:
            a, _ := left.(bool)
            b, _ := evaluate(interpreter, value.right).(bool)
            return a || b
        }
        right: Value = evaluate(interpreter, value.right)
        a, _ := left.(f64)
        b, _ := right.(f64)
        #partial switch value.op.kind {
        case .Cmp_Eq: return left == right
        case .Not_Eq: return left != right
        case .Lt: return a < b
        case .Gt: return a > b
        case .Lt_Eq: return a <= b
        case .Gt_Eq: return a >= b
        }
    }
    return nil
}
