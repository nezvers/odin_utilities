package ui_editor

// Runs a layout function from its source: walks the nodes and calls the real procs of the ui library, so what the editor shows is laid out and drawn by the code the program uses.
// The state of the function is a table of sample values by path ("title", "card.count", "items[2].name"). Every element the ui makes is noted with the node it came from.

import ui ".."
import "core:fmt"
import "core:mem"
import "core:odin/ast"
import "core:strconv"
import "core:strings"

// The bytes a text field edits
SampleText :: struct {
    bytes: [1024]u8,
    length: int,
}

// How many elements a slice or an array of the state has; the elements are entries of their own ("items[0]")
SampleList :: struct { count: int }

Value :: union { bool, f64, string, SampleList, ^SampleText, ^Native }

// A node of one of the documents
NodeRef :: struct {
    document: ^Document,
    node: int,
}

// A variable of a loop: a value, or a place in the state
@(private)
Local :: struct {
    name: string,
    value: Value,
    path: string,
}

LAYOUT_DEPTH :: 16          // a layout that calls itself stops here

Interpreter :: struct {
    project: ^Project,
    document: ^Document,                // the layout that is shown
    layout: string,
    state: map[string]Value,            // the sample state: read and written by the layout
    styles: map[string]any,             // the styles as values, made on first use; they live until StylesForget
    element_nodes: [dynamic]NodeRef,    // by element index of the frame
    element_owners: [dynamic]int,       // the same, as nodes of the layout that is shown: an element of a nested layout belongs to the call of it
    problem: string,                    // the first thing that could not be run in the last frame (memory of the frame)
    forced: int,                        // a node of the shown layout that is run although its conditions are false or its list is empty; 0 or NODE_NONE for none. The state stays as it is
    forced_hidden: int,                 // the outermost condition, loop or closed section or menu that had to give way for it in the last frame, NODE_NONE when it is there anyway

    // while it runs
    now: ^Document,
    function: ^LayoutFunction,
    prefix: string,                     // where the state of the running function is in the table: "" or "card"
    locals: [dynamic]Local,
    depth: int,
    top: int,                           // the call in the shown layout that a nested one runs for
    native: any,                        // the real state of the widget whose layout runs, nil for a layout of the program (widget_layouts.odin)
    opened: [dynamic]int,               // the sections and menus of the shown layout that were open in the last frame
    forced_seen: bool,                  // the forced node ran
    forced_wait: int,                   // loops around that have more elements to come: one of them may show the forced node by itself
    quiet: bool,                        // the elements belong to the call of the widget: they are not noted one by one
    replacements: [WidgetKind]Replacement,
}

InterpreterInit :: proc(interpreter: ^Interpreter, project: ^Project, layout_name: string, near: ^Document = nil) -> bool {
    document, layout := LayoutIn(project, near, layout_name)
    if layout == nil { return false }
    interpreter.project, interpreter.document = project, document
    delete(interpreter.layout)
    interpreter.layout = strings.clone(layout_name)
    StylesForget(interpreter)
    return true
}

// Gives a place of the sample state a value. The table owns its names and texts: the ones of the source are gone after the next edit.
StateSet :: proc(interpreter: ^Interpreter, path: string, value: Value) {
    kept: Value = value
    if text, is_text := value.(string); is_text { kept = strings.clone(text) }
    if old, found := &interpreter.state[path]; found {
        if before, both := old.(^SampleText); both && value == Value(before) { return }
        valueFree(old^)
        old^ = kept
        return
    }
    interpreter.state[strings.clone(path)] = kept
}

@(private)
valueFree :: proc(value: Value) {
    #partial switch held in value {
    case string: delete(held)
    case ^SampleText: free(held)
    case ^Native: nativeFree(held)
    }
}

StateClear :: proc(interpreter: ^Interpreter) {
    for path, value in interpreter.state {
        valueFree(value)
        delete(path)
    }
    clear(&interpreter.state)
}

// The source changed: the values of the styles are read again
StylesForget :: proc(interpreter: ^Interpreter) {
    for name, value in interpreter.styles {
        free(value.data)
        delete(name)
    }
    clear(&interpreter.styles)
}

InterpreterFree :: proc(interpreter: ^Interpreter) {
    StylesForget(interpreter)
    StateClear(interpreter)
    delete(interpreter.styles)
    delete(interpreter.state)
    delete(interpreter.element_nodes)
    delete(interpreter.element_owners)
    delete(interpreter.opened)
    delete(interpreter.locals)
    delete(interpreter.layout)
    interpreter^ = {}
}

// Declares the layout in a frame that is open (between UiBegin and UiEnd). Uses temporary memory, which has to live until UiRender.
InterpreterRun :: proc(interpreter: ^Interpreter, ctx: ^ui.Context) {
    interpreter.problem = ""
    interpreter.depth = 0
    interpreter.top = NODE_NONE
    interpreter.prefix = ""
    interpreter.quiet = false
    interpreter.forced_hidden, interpreter.forced_seen, interpreter.forced_wait = NODE_NONE, false, 0
    interpreter.native = nil
    clear(&interpreter.element_owners)
    clear(&interpreter.element_nodes)
    clear(&interpreter.opened)
    clear(&interpreter.locals)
    elementsNote(interpreter, ctx, {nil, NODE_NONE})
    layout: ^LayoutFunction = LayoutFind(interpreter.document, interpreter.layout)
    if layout == nil {
        problemSay(interpreter, interpreter.layout)
        return
    }
    // the widgets of the frame get the layouts of the project; the style is as it was afterwards, since these procs work only here
    kept: ui.WidgetLayouts = ctx.style.parts.layouts
    defer ctx.style.parts.layouts = kept
    replacementsFind(interpreter, layout)
    for entry, kind in WIDGETS { if interpreter.replacements[kind].layout != nil { entry.install(&ctx.style.parts.layouts) } }
    context.user_ptr = interpreter
    if kind, is_widget := WidgetKindOf(layout); is_widget { previewRun(interpreter, ctx, kind) } else { layoutRun(interpreter, ctx, interpreter.document, layout, "") }
}

@(private)
problemSay :: proc(interpreter: ^Interpreter, what: string) {
    if interpreter.problem == "" { interpreter.problem = what }
}

@(private)
layoutRun :: proc(interpreter: ^Interpreter, ctx: ^ui.Context, document: ^Document, layout: ^LayoutFunction, prefix: string, native: any = nil) {
    if interpreter.depth >= LAYOUT_DEPTH {
        problemSay(interpreter, fmt.tprintf("%s calls itself", layout.name))
        return
    }
    // the variables of the caller are not seen inside
    before_document, before_function, before_prefix := interpreter.now, interpreter.function, interpreter.prefix
    before_locals: [dynamic]Local = interpreter.locals
    before_native: any = interpreter.native
    interpreter.native = native
    interpreter.locals = make([dynamic]Local, context.temp_allocator)
    interpreter.now, interpreter.function, interpreter.prefix = document, layout, prefix
    interpreter.depth += 1
    childrenRun(interpreter, ctx, layout.root)
    interpreter.depth -= 1
    interpreter.now, interpreter.function, interpreter.prefix = before_document, before_function, before_prefix
    interpreter.locals = before_locals
    interpreter.native = before_native
}

// The elements declared since the last note came from this node
@(private)
elementsNote :: proc(interpreter: ^Interpreter, ctx: ^ui.Context, node: NodeRef) {
    if interpreter.quiet { return }
    for len(interpreter.element_nodes) < ctx.element_count {
        append(&interpreter.element_nodes, node)
        append(&interpreter.element_owners, interpreter.top if interpreter.top != NODE_NONE else node.node)
    }
}

// Has this condition, loop or closed section, which would leave the forced node out, to give way for it?
@(private)
forcedGives :: proc(interpreter: ^Interpreter, index: int, itself: bool = false) -> bool {
    // a window that is closed is not there itself: it opens for itself too (the node was seen just before it runs)
    if itself && index == interpreter.forced && interpreter.forced_wait == 0 && interpreter.depth == 1 && interpreter.now == interpreter.document && interpreter.native.data == nil {
        if interpreter.forced_hidden == NODE_NONE { interpreter.forced_hidden = index }
        return true
    }
    if interpreter.forced <= 0 || interpreter.forced_seen || interpreter.forced_wait > 0 { return false }
    // only in the shown layout itself, not in one that it calls
    if interpreter.depth != 1 || interpreter.now != interpreter.document || interpreter.native.data != nil { return false }
    if index == interpreter.forced || !nodeUnder(interpreter.document, interpreter.forced, index) { return false }
    if interpreter.forced_hidden == NODE_NONE { interpreter.forced_hidden = index }
    return true
}

// A section or a menu of the shown layout that is open now
@(private)
openedNote :: proc(call: ^Call) {
    if call.interpreter.depth == 1 && call.interpreter.now == call.interpreter.document { append(&call.interpreter.opened, call.index) }
}

@(private)
childrenRun :: proc(interpreter: ^Interpreter, ctx: ^ui.Context, parent: int) {
    nodes: []Node = interpreter.now.nodes[:]
    taken: bool             // the BRANCH before an OTHERWISE was taken
    for index := nodes[parent].first_child; index != NODE_NONE; index = nodes[index].next {
        node: ^Node = &nodes[index]
        if index == interpreter.forced && interpreter.depth == 1 && interpreter.now == interpreter.document { interpreter.forced_seen = true }
        switch node.kind {
        case .ROOT, .LOCKED:
        case .BRANCH:
            taken, _ = evaluate(interpreter, node.condition).(bool)
            if !taken {
                taken = forcedGives(interpreter, index)
            } else if node.next != NODE_NONE && nodes[node.next].kind == .OTHERWISE && forcedGives(interpreter, node.next) {
                taken = false
            }
            if taken { childrenRun(interpreter, ctx, index) }
        case .OTHERWISE:
            if !taken { childrenRun(interpreter, ctx, index) }
        case .LOOP:
            loopRun(interpreter, ctx, index)
        case .LAYOUT:
            document, layout := LayoutIn(interpreter.project, interpreter.now, node.procedure)
            if layout == nil {
                problemSay(interpreter, node.procedure)
                break
            }
            path, _ := statePath(interpreter, node.call.args[1])
            outer: bool = interpreter.top == NODE_NONE
            if outer { interpreter.top = index }
            layoutRun(interpreter, ctx, document, layout, path)
            if outer { interpreter.top = NODE_NONE }
        case .CONTAINER, .WIDGET:
            call: Call = {interpreter = interpreter, ctx = ctx, node = node, index = index}
            procedureFind(node.procedure).run(&call)
            elementsNote(interpreter, ctx, {interpreter.now, index})
            for target, i in node.targets {
                if i == 0 && call.native.data != nil {
                    path, _ := statePath(interpreter, target)
                    if native, is_native := interpreter.state[path].(^Native); is_native && native.value.id == call.native.id { mem.copy(native.value.data, call.native.data, type_info_of(call.native.id).size) }
                }
                if i >= len(call.results) || call.results[i] == nil { continue }
                if path, is_state := statePath(interpreter, target); is_state { StateSet(interpreter, path, call.results[i]) }
            }
        }
    }
}

@(private)
loopRun :: proc(interpreter: ^Interpreter, ctx: ^ui.Context, index: int) {
    node: Node = interpreter.now.nodes[index]
    first, end: int
    list: string
    if range, is_range := node.over.derived_expr.(^ast.Binary_Expr); is_range {
        first, end = int(number(interpreter, range.left)), int(number(interpreter, range.right))
        if range.op.kind == .Range_Full { end += 1 }
    } else {
        list, _ = statePath(interpreter, node.over)
        found, is_list := interpreter.state[list].(SampleList)
        if !is_list { problemSay(interpreter, list) }
        end = found.count
    }
    if end <= first && forcedGives(interpreter, index) { end = first + 1 }
    kept: int = len(interpreter.locals)
    end = min(end, first + 1000)
    for i in first ..< end {
        last: bool = i == end - 1
        if !last { interpreter.forced_wait += 1 }
        defer if !last { interpreter.forced_wait -= 1 }
        element: Local = {name = node.variables[0], value = f64(i)}
        if list != "" { element = {name = node.variables[0], path = fmt.tprintf("%s[%d]", list, i)} }
        append(&interpreter.locals, element)
        if node.variables[1] != "" { append(&interpreter.locals, Local{name = node.variables[1], value = f64(i - first)}) }
        childrenRun(interpreter, ctx, index)
        resize(&interpreter.locals, kept)
    }
}

// ------------------------------------------------------------------------------------------------------------------------
// Expressions: literals, places of the state, variables of loops, not, and, or, comparisons, arithmetic, UiFormat

// Is this a form the interpreter runs? (Names are looked up when it runs.)
@(private)
expressionKnown :: proc(expression: ^ast.Expr) -> bool {
    #partial switch value in expression.derived_expr {
    case ^ast.Basic_Lit, ^ast.Ident, ^ast.Implicit_Selector_Expr: return true
    case ^ast.Ternary_If_Expr: return expressionKnown(value.cond) && expressionKnown(value.x) && expressionKnown(value.y)
    case ^ast.Selector_Expr: return expressionKnown(value.expr)
    case ^ast.Index_Expr: return expressionKnown(value.expr) && expressionKnown(value.index)
    case ^ast.Paren_Expr: return expressionKnown(value.expr)
    case ^ast.Unary_Expr: return (value.op.kind == .Not || value.op.kind == .Sub) && expressionKnown(value.expr)
    case ^ast.Binary_Expr:
        #partial switch value.op.kind {
        case .Cmp_And, .Cmp_Or, .Cmp_Eq, .Not_Eq, .Lt, .Gt, .Lt_Eq, .Gt_Eq, .Add, .Sub, .Mul, .Quo, .Mod: return expressionKnown(value.left) && expressionKnown(value.right)
        }
    }
    return false
}

// The place in the table of `s.title`, `&s.card`, `item.name`, `s.items[i]`; false when it is no place of the state
@(private)
statePath :: proc(interpreter: ^Interpreter, expression: ^ast.Expr) -> (path: string, ok: bool) {
    #partial switch value in expression.derived_expr {
    case ^ast.Ident:
        #reverse for local in interpreter.locals {
            if local.name == value.name { return local.path, local.path != "" }
        }
        return interpreter.prefix, value.name == interpreter.function.state_name && interpreter.native.data == nil
    case ^ast.Selector_Expr:
        above: string
        above, ok = statePath(interpreter, value.expr)
        if !ok { return "", false }
        return value.field.name if above == "" else fmt.tprintf("%s.%s", above, value.field.name), true
    case ^ast.Index_Expr:
        above: string
        above, ok = statePath(interpreter, value.expr)
        return fmt.tprintf("%s[%d]", above, int(number(interpreter, value.index))), ok
    case ^ast.Slice_Expr: return statePath(interpreter, value.expr)
    case ^ast.Paren_Expr: return statePath(interpreter, value.expr)
    case ^ast.Unary_Expr:
        if value.op.kind == .And { return statePath(interpreter, value.expr) }
    }
    return "", false
}

// What `a if condition else b` is now; another expression is itself
@(private)
chosen :: proc(interpreter: ^Interpreter, expression: ^ast.Expr) -> ^ast.Expr {
    at: ^ast.Expr = expression
    for {
        #partial switch value in at.derived_expr {
        case ^ast.Paren_Expr: at = value.expr
        case ^ast.Ternary_If_Expr:
            truth, _ := evaluate(interpreter, value.cond).(bool)
            at = value.x if truth else value.y
        case: return at
        }
    }
}

@(private)
number :: proc(interpreter: ^Interpreter, expression: ^ast.Expr) -> f64 {
    result, _ := evaluate(interpreter, expression).(f64)
    return result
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
            result, _ := strconv.parse_f64(value.tok.text)
            return result
        }
    case ^ast.Ident:
        if value.name == "true" { return true }
        if value.name == "false" { return false }
        #reverse for local in interpreter.locals {
            if local.name == value.name { return local.value if local.path == "" else interpreter.state[local.path] }
        }
    case ^ast.Selector_Expr, ^ast.Index_Expr:
        if held, is_native := nativeAt(interpreter, expression); is_native { return nativeValue(held) }
        if path, ok := statePath(interpreter, expression); ok { return stateValue(interpreter, path) }
    case ^ast.Implicit_Selector_Expr: return value.field.name        // a choice of an enum is its name
    case ^ast.Ternary_If_Expr: return evaluate(interpreter, chosen(interpreter, expression))
    case ^ast.Paren_Expr:
        return evaluate(interpreter, value.expr)
    case ^ast.Call_Expr:
        // the names of a loop: ui.UiFormat(ctx, "row##%d", i)
        if lastName(value.expr) != "UiFormat" || len(value.args) < 2 { return nil }
        format, _ := evaluate(interpreter, value.args[1]).(string)
        arguments: [dynamic]any = make([dynamic]any, context.temp_allocator)
        for argument in value.args[2:] {
            #partial switch result in evaluate(interpreter, argument) {
            case bool: append(&arguments, any(new_clone(result, context.temp_allocator)^))
            case string: append(&arguments, any(new_clone(result, context.temp_allocator)^))
            case f64:
                // a whole number may be meant for %d
                if result == f64(int(result)) && !strings.contains(format, "f") { append(&arguments, any(new_clone(int(result), context.temp_allocator)^)) } else { append(&arguments, any(new_clone(result, context.temp_allocator)^)) }
            case: append(&arguments, any(new_clone(string("?"), context.temp_allocator)^))
            }
        }
        return fmt.tprintf(format, ..arguments[:])
    case ^ast.Unary_Expr:
        inner: Value = evaluate(interpreter, value.expr)
        #partial switch value.op.kind {
        case .Not:
            truth, _ := inner.(bool)
            return !truth
        case .Sub:
            result, _ := inner.(f64)
            return -result
        }
    case ^ast.Binary_Expr:
        left: Value = evaluate(interpreter, value.left)
        #partial switch value.op.kind {
        case .Cmp_And:
            a, _ := left.(bool)
            if !a { return false }
            b, _ := evaluate(interpreter, value.right).(bool)
            return b
        case .Cmp_Or:
            a, _ := left.(bool)
            if a { return true }
            b, _ := evaluate(interpreter, value.right).(bool)
            return b
        }
        right: Value = evaluate(interpreter, value.right)
        if _, is_choice := value.right.derived_expr.(^ast.Implicit_Selector_Expr); is_choice && left == nil { problemSay(interpreter, SpanText(interpreter.now, spanOf(value.left.expr_base))) }
        a, _ := left.(f64)
        b, _ := right.(f64)
        #partial switch value.op.kind {
        case .Cmp_Eq: return left == right
        case .Not_Eq: return left != right
        case .Lt: return a < b
        case .Gt: return a > b
        case .Lt_Eq: return a <= b
        case .Gt_Eq: return a >= b
        case .Add: return a + b
        case .Sub: return a - b
        case .Mul: return a * b
        case .Quo: return a / b if b != 0 else 0
        case .Mod: return f64(int(a) % int(b)) if int(b) != 0 else 0
        }
    }
    return nil
}
