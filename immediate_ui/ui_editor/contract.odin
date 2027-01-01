package ui_editor

// What a changed layout breaks in the program that uses it. The state struct is the whole contract: the program reads what the layout writes, calls the layout by its name and may name elements
// (UiIdPath, focus). The code of the program is read as source, never run; it is compared with what the layout was when it was opened or saved last.

import "core:fmt"
import "core:reflect"
import "core:mem/virtual"
import "core:odin/ast"
import "core:odin/parser"
import "core:odin/tokenizer"
import "core:strings"

ProblemKind :: enum u8 {
    SYNTAX,                 // the file does not parse
    NAME_TWICE,             // two elements of a container share a name, so they share an id
    LOCKED,                 // code the editor does not understand: it is not shown
    STYLE_MISSING,          // a call names a style that is not in the project
    STYLE_TYPE,             // or one of another type
    FIELD_MISSING,          // the layout uses a field its state does not have
    LAYOUT_MISSING,         // a call of a layout function that is not there
    RESULT_LOST,            // the program reads a field the layout wrote before and does not write any more
    ELEMENT_LOST,           // the program names an element that is gone
    LAYOUT_LOST,            // the program calls a layout function that is gone
    SIGNATURE,              // the parameters of a layout function changed
    SHARED_UNUSED,          // the shared styles are not given to the program's style
    THEME_UNUSED,           // the theme of the program is not given to its painter
    WIDGET_LOST,            // the layout of a widget has no box that takes the pointer
    WIDGET_LOOP,            // it has the widget in it that it is the layout of
    THEME_MISSING,          // a section or another theme names a theme that is not in the project
    THEME_LOOP,             // a theme has itself in it
}

Problem :: struct {
    kind: ProblemKind,
    path: string,           // the file
    line: int,              // from 1
    span: Span,             // in that file
    text: string,           // for the person
    layout: string,         // the layout it is about, "" for none
}

// What a layout offered to the program at one moment
@(private)
LayoutPromise :: struct {
    name: string,
    state_type: string,
    writes: []string,       // fields of the state it gives a value, by their last name: "login"
    names: []string,        // of its elements
}

// The promises of all layouts of a project, kept to compare with
Contract :: struct {
    arena: virtual.Arena,
    layouts: [dynamic]LayoutPromise,
}

ContractFree :: proc(contract: ^Contract) {
    virtual.arena_destroy(&contract.arena)
    contract^ = {}
}

// Notes what the layouts of the project offer now: when it is opened and after each save
ContractTake :: proc(contract: ^Contract, project: ^Project) {
    ContractFree(contract)
    if virtual.arena_init_growing(&contract.arena) != nil { return }
    context.allocator = virtual.arena_allocator(&contract.arena)
    contract.layouts = make([dynamic]LayoutPromise)
    for document in project.documents {
        for &layout in document.layouts { append(&contract.layouts, promiseMake(document, &layout)) }
    }
}

@(private)
promiseMake :: proc(document: ^Document, layout: ^LayoutFunction) -> LayoutPromise {
    writes: [dynamic]string = make([dynamic]string)
    names: [dynamic]string = make([dynamic]string)
    // the program calls the widget, not its layout
    if _, is_widget := WidgetKindOf(layout); is_widget { return {name = strings.clone(layout.name), state_type = strings.clone(layout.state_type)} }
    for &node, i in document.nodes {
        if !nodeUnder(document, i, layout.root) { continue }
        if node.name != "" && node.kind != .ROOT { append(&names, strings.clone(node.name)) }
        for target in node.targets {
            if field := lastName(target); field != "" { append(&writes, strings.clone(field)) }
        }
        // `&s.volume`: read and written
        if node.call == nil { continue }
        for argument in node.call.args {
            expression: ^ast.Expr = argument
            if pair, is_pair := expression.derived_expr.(^ast.Field_Value); is_pair { expression = pair.value }
            address, is_address := expression.derived_expr.(^ast.Unary_Expr)
            if !is_address || address.op.kind != .And { continue }
            if _, is_field := address.expr.derived_expr.(^ast.Selector_Expr); is_field { append(&writes, strings.clone(lastName(address.expr))) }
        }
    }
    return {strings.clone(layout.name), strings.clone(layout.state_type), writes[:], names[:]}
}

// A source file of the program that may use the layouts: the files of the project's packages, those with layouts too
ProgramFile :: struct {
    path: string,
    source: string,
}

// Looks at the layouts alone (`before` nil) or also at what the program loses. The result is temporary memory.
ProblemsFind :: proc(project: ^Project, before: ^Contract = nil, program: []ProgramFile = nil) -> []Problem {
    problems: [dynamic]Problem = make([dynamic]Problem, context.temp_allocator)
    for document in project.documents {
        if document.failed {
            append(&problems, Problem{kind = .SYNTAX, path = document.path, line = 1, text = "The file has a syntax error"})
            continue
        }
        for &layout in document.layouts { layoutProblems(&problems, project, document, &layout) }
        for use in document.widget_layouts {
            text: string
            _, layout := LayoutIn(project, document, use.layout_name)
            kind, is_widget := WidgetKindOf(layout)
            if layout == nil { text = fmt.tprintf("%s is no layout function of this project", use.layout_name) } else if !is_widget || WIDGETS[kind].field != use.field { text = fmt.tprintf("%s is no layout for a %s", use.layout_name, use.field) }
            if text != "" { append(&problems, Problem{kind = .LAYOUT_MISSING, path = document.path, line = lineOf(document.source, use.span.start), span = use.span, text = text}) }
        }
        for theme in document.themes { for span in theme.unknown {
            append(&problems, Problem{kind = .LOCKED, path = document.path, line = lineOf(document.source, span.start), span = span, text = fmt.tprintf("This code is kept but not shown: %s", firstLine(SpanText(document, span)))})
        } }
        for &theme in document.themes {
            included, named := ThemeIncluded(project, &theme, false)
            kind: ProblemKind = .THEME_MISSING
            text: string
            if named && included == nil { text = fmt.tprintf("The theme %s is not in this project", theme.include) } else if ThemeHas(project, &theme, &theme) { kind, text = .THEME_LOOP, fmt.tprintf("%s has itself in it: that would never end", theme.name) }
            if text != "" { append(&problems, Problem{kind = kind, path = document.path, line = lineOf(document.source, theme.include_span.start), span = theme.include_span, text = text}) }
        }
    }
    if before != nil { programProblems(&problems, project, before, program) }
    return problems[:]
}

@(private)
lineOf :: proc(source: string, offset: int) -> int { return strings.count(source[:offset], "\n") + 1 }

@(private)
problemAdd :: proc(problems: ^[dynamic]Problem, document: ^Document, layout: ^LayoutFunction, kind: ProblemKind, span: Span, format: string, args: ..any) {
    append(problems, Problem{kind, document.path, lineOf(document.source, span.start), span, fmt.tprintf(format, ..args), layout.name})
}

@(private)
layoutProblems :: proc(problems: ^[dynamic]Problem, project: ^Project, document: ^Document, layout: ^LayoutFunction) {
    state_document, state := StructIn(project, document, layout.state_type)
    kind, is_widget := WidgetKindOf(layout)
    has_box: bool
    for &node, i in document.nodes {
        if !nodeUnder(document, i, layout.root) { continue }
        if is_widget {
            has_box ||= node.procedure == "UiWidget"
            if made, makes := WidgetKindMade(node.procedure); makes && made == kind {
                problemAdd(problems, document, layout, .WIDGET_LOOP, node.span, "%s is the layout of every %s, and has one in it: that would never end", layout.name, WIDGETS[kind].title)
            }
            if node.kind != .LOCKED && node.kind != .ROOT && node.kind != .OTHERWISE {
                for field in fieldsOf(document.source, {node.span.start, node.body.start if node.body.start > 0 else node.span.end}, layout.state_name) {
                    if reflect.struct_field_by_name(WIDGETS[kind].state, field.name) == {} { problemAdd(problems, document, layout, .FIELD_MISSING, field.span, "%s has no field %s", layout.state_type, field.name) }
                }
            }
        }
        #partial switch node.kind {
        case .LOCKED:
            problemAdd(problems, document, layout, .LOCKED, node.span, "This code is kept but not shown: %s", firstLine(SpanText(document, node.span)))
        case .LAYOUT:
            if _, called := LayoutIn(project, document, node.procedure); called == nil { problemAdd(problems, document, layout, .LAYOUT_MISSING, node.span, "%s is no layout function of this project", node.procedure) }
        case .CONTAINER, .WIDGET:
            if node.procedure == THEME_SECTION {
                if _, theme := ThemeIn(project, document, sectionName(&node)); theme == nil { problemAdd(problems, document, layout, .THEME_MISSING, node.span, "The theme %s is not in this project", sectionName(&node)) }
            }
            style_name: string = CallStyleName(&node)
            if style_name != "" {
                _, style := StyleIn(project, document, style_name)
                entry: ^Procedure = procedureFind(node.procedure)
                if style == nil {
                    problemAdd(problems, document, layout, .STYLE_MISSING, node.span, "The style %s is not in this project", style_name)
                } else if style.type != fmt.tprint(type_info_of(entry.style)) {
                    problemAdd(problems, document, layout, .STYLE_TYPE, node.span, "%s is a %s, %s needs a %v", style_name, style.type, node.procedure, entry.style)
                }
            }
        }
        if state != nil && !is_widget && node.kind != .LOCKED {
            // every `s.field` of the statement itself, not of its children
            head: Span = {node.span.start, node.body.start if node.body.start > 0 else node.span.end}
            if node.kind == .ROOT || node.kind == .OTHERWISE { continue }
            for field in fieldsOf(document.source, head, layout.state_name) {
                if !structHas(state.type, field.name) {
                    problemAdd(problems, document, layout, .FIELD_MISSING, field.span, "%s has no field %s", layout.state_type, field.name)
                }
            }
        }
    }
    _ = state_document
    if is_widget && !has_box { problemAdd(problems, document, layout, .WIDGET_LOST, document.nodes[layout.root].span, "%s has no UiWidget any more: a %s is not seen and takes no click", layout.name, WIDGETS[kind].title) }
    if node, twice := NameDuplicate(document, layout); twice {
        problemAdd(problems, document, layout, .NAME_TWICE, document.nodes[node].span, "Two elements beside each other are named \"%s\"", document.nodes[node].name)
    }
}

@(private)
firstLine :: proc(text: string) -> string {
    end: int = strings.index_any(text, "\r\n")
    return text if end < 0 else text[:end]
}

@(private)
structHas :: proc(type: ^ast.Struct_Type, field_name: string) -> bool {
    for field in type.fields.list {
        for name in field.names {
            if lastName(name) == field_name { return true }
        }
        // `using common: Common` may have it: not looked up
        if .Using in field.flags { return true }
    }
    return false
}

@(private)
FieldUse :: struct { name: string, span: Span }

// The fields that are taken from a variable in a part of a source: `s.login`. By the tokens, so a text or a comment with the same letters is none.
@(private)
fieldsOf :: proc(source: string, span: Span, variable: string) -> []FieldUse {
    uses: [dynamic]FieldUse = make([dynamic]FieldUse, context.temp_allocator)
    scanner: tokenizer.Tokenizer
    tokenizer.init(&scanner, source[span.start:span.end], "", proc(pos: tokenizer.Pos, msg: string, args: ..any) {})
    last: [3]tokenizer.Token
    for {
        token: tokenizer.Token = tokenizer.scan(&scanner)
        if token.kind == .EOF { break }
        // `other.s.login` is another s
        if token.kind == .Ident && last[2].kind == .Period && last[1].kind == .Ident && last[1].text == variable && last[0].kind != .Period {
            append(&uses, FieldUse{token.text, {span.start + last[1].pos.offset, span.start + token.pos.offset + len(token.text)}})
        }
        last = {last[1], last[2], token}
    }
    return uses[:]
}

// ------------------------------------------------------------------------------------------------------------------------
// The program

@(private)
programProblems :: proc(problems: ^[dynamic]Problem, project: ^Project, before: ^Contract, program: []ProgramFile) {
    now: Contract
    ContractTake(&now, project)
    defer ContractFree(&now)
    promiseFind :: proc(contract: ^Contract, name: string) -> ^LayoutPromise {
        for &promise in contract.layouts {
            if promise.name == name { return &promise }
        }
        return nil
    }
    holds :: proc(list: []string, name: string) -> bool {
        for known in list {
            if known == name { return true }
        }
        return false
    }
    Lost :: struct { kind: ProblemKind, name: string, layout: string, state_type: string }
    lost: [dynamic]Lost = make([dynamic]Lost, context.temp_allocator)
    for old in before.layouts {
        promise: ^LayoutPromise = promiseFind(&now, old.name)
        if promise == nil {
            append(&lost, Lost{.LAYOUT_LOST, old.name, old.name, old.state_type})
            continue
        }
        if promise.state_type != old.state_type { append(&lost, Lost{.SIGNATURE, old.name, old.name, old.state_type}) }
        for field in old.writes {
            if !holds(promise.writes, field) { append(&lost, Lost{.RESULT_LOST, field, old.name, old.state_type}) }
        }
        for name in old.names {
            if holds(promise.names, name) { continue }
            // another layout may have it: a part of the screen was moved into a function of its own
            elsewhere: bool
            for other in now.layouts { elsewhere ||= holds(other.names, name) }
            if !elsewhere { append(&lost, Lost{.ELEMENT_LOST, name, old.name, old.state_type}) }
        }
    }
    uses_shared, has_shared, uses_theme: bool
    main_document, main := ThemeDefault(project)
    for document in project.documents { has_shared ||= document.shared_name != "" }
    arena: virtual.Arena
    if virtual.arena_init_growing(&arena) != nil { return }
    defer virtual.arena_destroy(&arena)
    uses: [][]UseOf = make([][]UseOf, len(program), context.temp_allocator)
    for file, i in program {
        context.allocator = virtual.arena_allocator(&arena)
        uses[i] = usesOf(project, file)
    }
    for file, i in program {
        calls: []UseOf = uses[i]
        for use in calls {
            if main != nil && use.kind == .CALL && use.name == main.name { uses_theme = true }
            for document in project.documents {
                if document.shared_name != "" && use.kind == .CALL && use.name == document.shared_name { uses_shared = true }
                if document.theme_alias != "" && use.kind == .CALL && use.name == document.theme_alias { uses_theme = true }
            }
            for gone in lost {
                text: string
                #partial switch gone.kind {
                case .RESULT_LOST: if use.kind == .FIELD && use.name == gone.name && holdsState(uses, use.of, gone.layout, gone.state_type, 0) { text = fmt.tprintf("%s does not set %s any more, and it is read here", gone.layout, gone.name) }
                case .ELEMENT_LOST: if use.kind == .TEXT && use.name == gone.name { text = fmt.tprintf("%s has no element \"%s\" any more, and it is named here", gone.layout, gone.name) }
                case .LAYOUT_LOST: if use.kind == .CALL && use.name == gone.name { text = fmt.tprintf("%s is gone, and it is called here", gone.layout) }
                case .SIGNATURE: if use.kind == .CALL && use.name == gone.name { text = fmt.tprintf("%s takes another state now, and it is called here", gone.layout) }
                }
                if text == "" { continue }
                known: bool
                for problem in problems { known ||= problem.kind == gone.kind && problem.path == file.path && problem.span == use.span }
                if !known { append(problems, Problem{gone.kind, file.path, lineOf(file.source, use.span.start), use.span, text, strings.clone(gone.layout, context.temp_allocator)}) }
            }
        }
    }
    if document := main_document; document != nil && !uses_theme && len(program) > 0 {
        append(problems, Problem{kind = .THEME_UNUSED, path = document.path, line = lineOf(document.source, main.span.start), span = main.span, text = fmt.tprintf("The program does not call %s(&painter.theme, &style.metrics), so it does not have its theme", themeCalled(project, main))})
    }
    if has_shared && !uses_shared && len(program) > 0 {
        for document in project.documents {
            if document.shared_name == "" { continue }
            append(problems, Problem{kind = .SHARED_UNUSED, path = document.path, line = lineOf(document.source, document.shared_span.start), span = document.shared_span, text = fmt.tprintf("The program does not call %s(&style.parts), so it does not have these styles", document.shared_name)})
        }
    }
}

// The name the program should call its theme by: the one that stays when another theme becomes the default
@(private)
themeCalled :: proc(project: ^Project, main: ^ThemeFunction) -> string {
    for document in project.documents { if document.theme_alias != "" { return document.theme_alias } }
    return main.name
}

// Does a name of the program hold the state of a layout? It is given to the layout, or declared with the type of the state, or made from a name that does
@(private)
holdsState :: proc(uses: [][]UseOf, name: string, layout: string, state_type: string, depth: int) -> bool {
    if name == "" || depth > 4 { return false }
    for file in uses {
        for use in file {
            #partial switch use.kind {
            case .CALL: if use.of == name && use.name == layout { return true }
            case .TYPED: if use.of == name && use.name == state_type { return true }
            case .ALIAS: if use.name == name && use.of != name && (use.of == state_type || holdsState(uses, use.of, layout, state_type, depth + 1)) { return true }
            }
        }
    }
    return false
}

@(private)
UseKind :: enum u8 { FIELD, TEXT, CALL, TYPED, ALIAS }

@(private)
UseOf :: struct {
    kind: UseKind,
    name: string,
    of: string,             // FIELD: what it is a field of (`login` of `app.login.pressed`), CALL: the second argument, TYPED: what has the type `name`, ALIAS: what `name` was made from
    span: Span,
}

// The last name of a place or a type: `login` of `&app.login`, `app.login^`, `LoginState` of `^login.LoginState` and of `login.LoginState{}`
@(private)
placeName :: proc(expression: ^ast.Expr) -> string {
    if expression == nil { return "" }
    #partial switch value in expression.derived_expr {
    case ^ast.Unary_Expr: return placeName(value.expr)
    case ^ast.Deref_Expr: return placeName(value.expr)
    case ^ast.Paren_Expr: return placeName(value.expr)
    case ^ast.Pointer_Type: return placeName(value.elem)
    case ^ast.Comp_Lit: return placeName(value.type)
    case ^ast.Index_Expr: return placeName(value.expr)
    }
    return lastName(expression)
}

// What a file of the program uses that a layout may have: fields that are read, names of elements in calls that take ids, procs that are called. The layout functions in it are left out.
@(private)
usesOf :: proc(project: ^Project, file: ProgramFile) -> []UseOf {
    Walk :: struct {
        uses: [dynamic]UseOf,
        skip: [dynamic]Span,
        writes: [dynamic]int,       // where fields are given a value: that is no use of what the layout wrote
    }
    walk: Walk
    walk.uses = make([dynamic]UseOf)
    walk.skip = make([dynamic]Span)
    walk.writes = make([dynamic]int)
    for document in project.documents {
        if document.path != file.path || document.source != file.source { continue }
        for layout in document.layouts { append(&walk.skip, document.nodes[layout.root].span) }
    }
    tree: ^ast.File = new(ast.File)
    tree.fullpath, tree.src = file.path, file.source
    reader: parser.Parser = parser.default_parser()
    quiet :: proc(pos: tokenizer.Pos, fmt: string, args: ..any) {}
    reader.err, reader.warn = quiet, quiet
    if !parser.parse_file(&reader, tree) { return nil }
    visitor: ast.Visitor = {data = &walk, visit = proc(visitor: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
        if node == nil { return nil }
        walk: ^Walk = cast(^Walk)visitor.data
        for span in walk.skip {
            if spanHolds(span, spanOf(node^)) { return nil }
        }
        #partial switch value in node.derived {
        case ^ast.Assign_Stmt:
            if value.op.kind == .Eq {
                for target in value.lhs {
                    if selector, is_selector := target.derived_expr.(^ast.Selector_Expr); is_selector { append(&walk.writes, selector.field.pos.offset) }
                }
            }
        case ^ast.Field:
            for name in value.names { append(&walk.uses, UseOf{.TYPED, placeName(value.type), lastName(name), {}}) }
        case ^ast.Value_Decl:
            for name, i in value.names {
                if value.type != nil { append(&walk.uses, UseOf{.TYPED, placeName(value.type), lastName(name), {}}) }
                if i < len(value.values) { append(&walk.uses, UseOf{.ALIAS, lastName(name), placeName(value.values[i]), {}}) }
            }
        case ^ast.Selector_Expr:
            for offset in walk.writes {
                if offset == value.field.pos.offset { return visitor }
            }
            append(&walk.uses, UseOf{.FIELD, value.field.name, placeName(value.expr), spanOf(value.node)})
        case ^ast.Call_Expr:
            called: string = lastName(value.expr)
            append(&walk.uses, UseOf{.CALL, called, placeName(value.args[1]) if len(value.args) > 1 else "", spanOf(value.node)})
            if !strings.has_prefix(called, "Ui") && !strings.has_prefix(called, "Id") { break }
            for argument in value.args {
                literal, is_literal := argument.derived_expr.(^ast.Basic_Lit)
                if is_literal && literal.tok.kind == .String { append(&walk.uses, UseOf{.TEXT, strings.trim(literal.tok.text, "\"`"), "", spanOf(literal.node)}) }
            }
        }
        return visitor
    }}
    for declaration in tree.decls { ast.walk(&visitor, declaration) }
    return walk.uses[:]
}
