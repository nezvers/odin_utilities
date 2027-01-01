package ui_editor

// Edits of the tree: add, remove, unwrap, wrap, move, duplicate, paste, rename. Each is one step of the undo, works on whole statements with the comments above them, keeps every other byte,
// and leaves the names of a container unique.

import ui ".."
import "core:fmt"
import "core:odin/ast"
import "core:strings"

INDENT :: "    "

StructureError :: enum u8 {
    NONE,
    NOT_POSSIBLE,           // this node cannot do that (a child of a widget, a move into itself)
    LOOP_VARIABLE,          // it uses the variable of the loop it would leave
    HAS_OTHERWISE,          // the condition has an else: which children stay is not clear
    OTHER_FILE,             // the style is in another file: it is changed there
    WIDGET_STATE,           // the layout of a widget has no state of the program for it
    OTHER_PACKAGE,          // the theme is in another package
    SIBLINGS,               // elements of several containers cannot go into one new one
    UNKNOWN,                // a condition or a loop the canvas cannot work out
    SOURCE,                 // the result does not parse: nothing was changed
}

// A text put in place of a span; several of them are one step
Change :: struct {
    span: Span,
    text: string,
}

// Makes changes that do not overlap as one step of the undo
ChangesApply :: proc(document: ^Document, history: ^History, changes: []Change) -> bool {
    // in the order of the source
    ordered: []Change = make([]Change, len(changes), context.temp_allocator)
    copy(ordered, changes)
    for i in 1 ..< len(ordered) {
        for j := i; j > 0 && ordered[j].span.start < ordered[j - 1].span.start; j -= 1 { ordered[j], ordered[j - 1] = ordered[j - 1], ordered[j] }
    }
    if len(ordered) == 0 { return true }
    first, last: int = ordered[0].span.start, ordered[len(ordered) - 1].span.end
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    at: int = first
    for change in ordered {
        strings.write_string(&builder, document.source[at:change.span.start])
        strings.write_string(&builder, change.text)
        at = change.span.end
    }
    return SourceReplace(document, history, {first, last}, strings.to_string(builder))
}

@(private)
lineEnding :: proc(document: ^Document) -> string {
    return "\r\n" if strings.contains(document.source, "\r\n") else "\n"
}

@(private)
lineStart :: proc(document: ^Document, offset: int) -> int {
    return strings.last_index_byte(document.source[:offset], '\n') + 1
}

// The white space a line starts with
@(private)
indentAt :: proc(document: ^Document, offset: int) -> string {
    start: int = lineStart(document, offset)
    end: int = start
    for end < len(document.source) && (document.source[end] == ' ' || document.source[end] == '\t') { end += 1 }
    return document.source[start:end]
}

// The whole lines of a statement with the comment lines right above it. A statement that shares its line with others (`if x { a; b }`) is only its own bytes: `whole` is false.
NodeLines :: proc(document: ^Document, node: int) -> (span: Span, whole: bool) {
    source: string = document.source
    span = document.nodes[node].span
    start: int = lineStart(document, span.start)
    if strings.trim_space(source[start:span.start]) != "" { return span, false }
    end: int = span.end
    for end < len(source) && source[end] != '\n' { end += 1 }
    rest: string = strings.trim_space(source[span.end:end])
    if rest != "" && !strings.has_prefix(rest, "//") { return span, false }
    if end < len(source) { end += 1 }
    for start > 0 {
        above: int = lineStart(document, start - 1)
        if !strings.has_prefix(strings.trim_space(source[above:start]), "//") { break }
        start = above
    }
    return {start, end}, true
}

// Can children be put in it?
NodeHolds :: proc(node: ^Node) -> bool {
    #partial switch node.kind {
    case .ROOT, .CONTAINER, .BRANCH, .LOOP: return true
    case .OTHERWISE: return node.body.end > 0            // not of an `else if`
    }
    return false
}

// The change that puts statements into a container: before one of its children, or at its end (NODE_NONE). `text` is the statements with no indent of their own, lines ended by \n
@(private)
insertChange :: proc(document: ^Document, parent: int, before: int, text: string) -> Change {
    ending: string = lineEnding(document)
    body: Span = document.nodes[parent].body
    if before != NODE_NONE {
        lines, whole := NodeLines(document, before)
        if whole { return {{lines.start, lines.start}, indented(text, indentAt(document, document.nodes[before].span.start), ending)} }
        return {{lines.start, lines.start}, fmt.tprintf("%s; ", strings.trim_space(text))}
    }
    outer: string = indentAt(document, document.nodes[parent].span.start)
    inner: string = strings.concatenate({outer, INDENT}, context.temp_allocator)
    line: int = lineStart(document, body.end)
    if line > body.start {
        // the closing brace has a line of its own
        return {{line, line}, indented(text, inner, ending)}
    }
    // `{}` or `{ a }` on one line: it becomes lines
    existing: string = strings.trim_space(document.source[body.start:body.end])
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    strings.write_string(&builder, ending)
    if existing != "" { strings.write_string(&builder, indented(existing, inner, ending)) }
    strings.write_string(&builder, indented(text, inner, ending))
    strings.write_string(&builder, outer)
    return {body, strings.to_string(builder)}
}

// Every line with an indent in front, an ending behind
@(private)
indented :: proc(text: string, indent: string, ending: string) -> string {
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    rest: string = strings.trim_right(text, "\r\n ")
    for line in strings.split_lines_iterator(&rest) {
        if strings.trim_space(line) != "" {
            strings.write_string(&builder, indent)
            strings.write_string(&builder, line)
        }
        strings.write_string(&builder, ending)
    }
    return strings.to_string(builder)
}

// The statements of a node without the indent they have in the source: what copy keeps
NodeText :: proc(document: ^Document, node: int) -> string {
    span, whole := NodeLines(document, node)
    if !whole { return document.source[span.start:span.end] }
    return dedented(document.source[span.start:span.end], indentAt(document, document.nodes[node].span.start))
}

@(private)
dedented :: proc(text: string, indent: string) -> string {
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    rest: string = text
    for line in strings.split_lines_iterator(&rest) {
        strings.write_string(&builder, strings.trim_prefix(line, indent))
        strings.write_string(&builder, "\n")
    }
    return strings.to_string(builder)
}

// ------------------------------------------------------------------------------------------------------------------------
// Names

// The container whose names a new child of `parent` has to differ from: conditions, loops and containers without a name are looked through
@(private)
nameScope :: proc(document: ^Document, parent: int) -> int {
    at: int = parent
    for {
        node: ^Node = &document.nodes[at]
        if node.kind == .ROOT || (node.kind == .CONTAINER && node.name != "") { return at }
        at = node.parent
    }
}

@(private)
nameUsed :: proc(document: ^Document, scope: int, name: string, except: int) -> bool {
    for child := document.nodes[scope].first_child; child != NODE_NONE; child = document.nodes[child].next {
        node: ^Node = &document.nodes[child]
        if child == except { continue }
        if node.name == name { return true }
        if node.kind == .BRANCH || node.kind == .OTHERWISE || node.kind == .LOOP || (node.kind == .CONTAINER && node.name == "") {
            if nameUsed(document, child, name, except) { return true }
        }
    }
    return false
}

// `wanted`, or `wanted_2`, `wanted_3`... when a child of the container has it already. A name that is also the text on the screen (`shown`) gets its number where nobody sees it: "Save##2"
NameUnique :: proc(document: ^Document, parent: int, wanted: string, except: int = NODE_NONE, shown: bool = false) -> string {
    scope: int = nameScope(document, parent)
    if !nameUsed(document, scope, wanted, except) { return wanted }
    separator: string = "##" if shown else "_"
    base: string = wanted
    if at := strings.last_index(wanted, separator); at > 0 && at + len(separator) < len(wanted) && strings.trim_left(wanted[at + len(separator):], "0123456789") == "" { base = wanted[:at] }
    for i in 2 ..< 10000 {
        candidate: string = fmt.tprintf("%s%s%d", base, separator, i)
        if !nameUsed(document, scope, candidate, except) { return candidate }
    }
    return wanted
}

// Two children of a container with one name share an id: the first pair that is found
NameDuplicate :: proc(document: ^Document, layout: ^LayoutFunction) -> (node: int, found: bool) {
    for candidate, i in document.nodes {
        if candidate.name == "" || candidate.kind == .ROOT || candidate.parent == NODE_NONE || !nodeUnder(document, i, layout.root) { continue }
        // a text is told apart only in the source, but the branches of a condition may both have the name: one of them is shown
        if candidate.kind == .WIDGET && (candidate.procedure == "UiText" || candidate.procedure == "UiPicture" || candidate.procedure == "UiLabel") { continue }
        if nameClash(document, nameScope(document, candidate.parent), candidate.name, i) { return i, true }
    }
    return NODE_NONE, false
}

// A node before `node` in the same scope with its name, that can be shown at the same time
@(private)
nameClash :: proc(document: ^Document, scope: int, name: string, node: int) -> bool {
    for other in 0 ..< node {
        candidate: ^Node = &document.nodes[other]
        if candidate.name != name || candidate.parent == NODE_NONE || candidate.kind == .ROOT || nameScope(document, candidate.parent) != scope { continue }
        if !eitherOr(document, other, node) && !eitherOr(document, node, other) { return true }
    }
    return false
}

// Is one in a condition and the other in its else?
@(private)
eitherOr :: proc(document: ^Document, a: int, b: int) -> bool {
    for above := document.nodes[b].parent; above != NODE_NONE; above = document.nodes[above].parent {
        if document.nodes[above].kind != .OTHERWISE { continue }
        condition: int = nodeBefore(document, above)
        if condition != NODE_NONE && nodeUnder(document, a, condition) { return true }
    }
    return false
}

@(private)
nodeBefore :: proc(document: ^Document, node: int) -> int {
    previous: int = NODE_NONE
    for child := document.nodes[document.nodes[node].parent].first_child; child != node && child != NODE_NONE; child = document.nodes[child].next { previous = child }
    return previous
}

// Is `node` the other one or inside of it?
@(private)
nodeUnder :: proc(document: ^Document, node: int, above: int) -> bool {
    for at := node; at != NODE_NONE; at = document.nodes[at].parent {
        if at == above { return true }
    }
    return false
}

@(private)
nameSpan :: proc(document: ^Document, node: int) -> (span: Span, ok: bool) {
    call: ^ast.Call_Expr = document.nodes[node].call
    if call == nil || len(call.args) < 2 || nameArgument(call) == nil { return {}, false }
    if document.nodes[node].name == "" {
        entry: ^Procedure = ProcedureOf(&document.nodes[node])
        if entry == nil || !entry.named { return {}, false }
    }
    return spanOf(nameArgument(call).expr_base), true
}

NodeRename :: proc(document: ^Document, history: ^History, node: int, wanted: string) -> StructureError {
    span, ok := nameSpan(document, node)
    if !ok || wanted == "" { return .NOT_POSSIBLE }
    unique: string = NameUnique(document, document.nodes[node].parent, wanted, node, NameShown(&document.nodes[node]))
    return .NONE if SourceReplace(document, history, span, fmt.tprintf("%q", unique)) else .SOURCE
}

// ------------------------------------------------------------------------------------------------------------------------
// Add and remove

// Puts statements into a container, before a child or at its end (NODE_NONE). Names in them that the container has already are changed.
NodeInsert :: proc(document: ^Document, history: ^History, parent: int, before: int, text: string) -> StructureError {
    if !NodeHolds(&document.nodes[parent]) { return .NOT_POSSIBLE }
    change: Change = insertChange(document, parent, before, text)
    if !ChangesApply(document, history, {change}) { return .SOURCE }
    history.place = change.span.start
    namesSettle(document, history, {change.span.start, change.span.start + len(change.text)})
    return .NONE
}

// Is the name of the call also what it shows?
NameShown :: proc(node: ^Node) -> bool {
    switch node.procedure {
    case "UiLabel", "UiMenu", "UiMenuItem", "UiSelectable", "UiCollapsing", "UiValueBar": return true
    case "UiButton": return ArgumentFind(node.call, 5, "text") == nil
    case "UiToggle", "UiRadio": return ArgumentFind(node.call, 5, "text") == nil
    case "UiSlider": return ArgumentFind(node.call, 9, "text") == nil
    }
    return false
}

// Statements came to a new place: their names that meet one that is there already get a number, as part of the same step. Names inside of a container that came along stay: they are apart.
@(private)
namesSettle :: proc(document: ^Document, history: ^History, span: Span) {
    came: Span = span
    renaming: for {
        for &node, i in document.nodes {
            if node.name == "" || node.parent == NODE_NONE || !spanHolds(came, node.span) { continue }
            scope: int = nameScope(document, node.parent)
            if spanHolds(came, document.nodes[scope].span) && document.nodes[scope].kind != .ROOT { continue }
            clash: bool
            for &other, k in document.nodes {
                if k == i || other.name != node.name || other.parent == NODE_NONE || nameScope(document, other.parent) != scope { continue }
                // two that came together and are the same: the later one is changed
                if spanHolds(came, other.span) && k > i { continue }
                if !eitherOr(document, k, i) && !eitherOr(document, i, k) { clash = true; break }
            }
            if !clash { continue }
            place, ok := nameSpan(document, i)
            if !ok { continue }
            length: int = len(document.source)
            if !SourceReplace(document, history, place, fmt.tprintf("%q", NameUnique(document, node.parent, node.name, i, NameShown(&node)))) { return }
            history.patches[history.done - 1].joined = true
            came.end += len(document.source) - length
            continue renaming
        }
        return
    }
}

@(private)
spanHolds :: proc(outer: Span, inner: Span) -> bool {
    return outer.start <= inner.start && inner.end <= outer.end
}

// The source of a new element of a proc of the library ("UiToggle"). `field` is the field of the state it reads and writes, or that keeps its result; "" for none.
ElementText :: proc(document: ^Document, layout: ^LayoutFunction, procedure: string, field: string = "") -> string {
    entry: ^Procedure = procedureFind(procedure)
    if entry == nil { return "" }
    package_name: string = libraryName(document)
    state: string = fmt.tprintf("%s.%s", layout.state_name, field)
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    if entry.container { strings.write_string(&builder, "if ") }
    if entry.result && field != "" {
        results, _ := strings.replace_all(entry.results if entry.results != "" else "%s", "%s", state, context.temp_allocator)
        fmt.sbprintf(&builder, "%s = ", results)
    }
    fmt.sbprintf(&builder, "%s%s(%s", package_name if entry.family == "" else familyText(document, strings.concatenate({"ui_", entry.family, "."}, context.temp_allocator), entry.family), entry.name, layout.context_name)
    if entry.named && entry.name_at == 0 { fmt.sbprintf(&builder, ", \"%s\"", strings.to_lower(strings.trim_prefix(entry.name, "Ui"), context.temp_allocator)) }
    if entry.template != "" {
        arguments, _ := strings.replace_all(entry.template, "%s", state, context.temp_allocator)
        if package_name != "ui." { arguments, _ = strings.replace_all(arguments, "ui.", package_name, context.temp_allocator) }
        fmt.sbprintf(&builder, ", %s", arguments)
    }
    strings.write_string(&builder, ") {}" if entry.container else ")")
    return strings.to_string(builder)
}

// Puts a new element of the library into a container of a layout, before a child or at its end (NODE_NONE), with what it needs: the import of its family and fields of the state. One step of
// the undo.
ElementInsert :: proc(project: ^Project, document: ^Document, history: ^History, layout_name: string, parent: int, before: int, procedure: string) -> StructureError {
    entry: ^Procedure = procedureFind(procedure)
    layout: ^LayoutFunction = LayoutFind(document, layout_name)
    if entry == nil || layout == nil { return .NOT_POSSIBLE }
    before_all: int = history.done
    error: StructureError = elementInsert(project, document, history, layout_name, parent, before, entry)
    if error != .NONE { for history.done > before_all { Undo(document, history) } } else { stepJoin(history, before_all) }
    return error
}

@(private)
elementInsert :: proc(project: ^Project, document: ^Document, history: ^History, layout_name: string, parent: int, before: int, entry: ^Procedure) -> StructureError {
    if error := FamilyImport(document, history, entry.family); error != .NONE { return error }
    // where, by the place in the tree: an import and a new field of the state move the bytes, not the tree
    layout: ^LayoutFunction = LayoutFind(document, layout_name)
    state_type: string = strings.clone(layout.state_type, context.temp_allocator)
    field: string
    type: string = entry.field if entry.field != "" else ("bool" if entry.result else "")
    _, state := StructIn(project, document, state_type)
    if type != "" && state != nil && StructFind(document, state_type) != nil {
        field = fieldNameFree(state, strings.to_lower(strings.trim_prefix(entry.name, "Ui"), context.temp_allocator))
        if error := StateFieldAdd(document, history, state_type, field, familyText(document, type, entry.family)); error != .NONE { return error }
        // what else its arguments name
        for extra in entry.more {
            extra_type: string = familyText(document, extra[1], entry.family)
            if strings.has_prefix(extra_type, "ui.") { extra_type = strings.concatenate({libraryName(document), extra_type[len("ui."):]}, context.temp_allocator) }
            StateFieldAdd(document, history, state_type, fmt.tprintf("%s%s", field, extra[0]), extra_type)
        }
    } else if entry.field != "" {
        return .OTHER_FILE
    }
    return NodeInsert(document, history, parent, before, ElementText(document, LayoutFind(document, layout_name), entry.name, field))
}

// What the file calls the library: "ui." from the first call or style in it, "" inside of the library itself
@(private)
libraryName :: proc(document: ^Document) -> string {
    for node in document.nodes {
        if node.call == nil || node.kind == .LAYOUT || node.procedure == THEME_SECTION || procedureFind(node.procedure).family != "" { continue }
        if selector, is_selector := node.call.expr.derived_expr.(^ast.Selector_Expr); is_selector { return fmt.tprintf("%s.", lastName(selector.expr)) }
        return ""
    }
    for style in document.styles {
        if selector, is_selector := style.literal.type.derived_expr.(^ast.Selector_Expr); is_selector { return fmt.tprintf("%s.", lastName(selector.expr)) }
        return ""
    }
    return "ui."
}

// The bytes that go when a node is removed. An else goes from the brace before it.
@(private)
removeChange :: proc(document: ^Document, node: int) -> (Change, bool) {
    if document.nodes[node].kind == .ROOT { return {}, false }
    if document.nodes[node].kind == .OTHERWISE {
        condition: int = nodeBefore(document, node)
        if condition == NODE_NONE { return {}, false }
        return {{document.nodes[condition].body.end + 1, document.nodes[node].span.end}, ""}, true
    }
    span, whole := NodeLines(document, node)
    if !whole {
        // with the separator behind it
        for span.end < len(document.source) && (document.source[span.end] == ';' || document.source[span.end] == ' ') { span.end += 1 }
    }
    return {span, ""}, true
}

// ------------------------------------------------------------------------------------------------------------------------
// Several nodes at once

// The nodes an edit of several is about: in the order of the source, without the ones that go along with another one (what is inside of it, the else of its condition)
NodesTop :: proc(document: ^Document, nodes: []int) -> []int {
    top: [dynamic]int = make([dynamic]int, context.temp_allocator)
    next: for node in nodes {
        for other in nodes {
            if other != node && nodeUnder(document, node, other) { continue next }
            if document.nodes[node].kind == .OTHERWISE && other == nodeBefore(document, node) { continue next }
        }
        append(&top, node)
        for i := len(top) - 1; i > 0 && document.nodes[top[i]].span.start < document.nodes[top[i - 1]].span.start; i -= 1 { top[i], top[i - 1] = top[i - 1], top[i] }
    }
    return top[:]
}

@(private)
nodesHave :: proc(nodes: []int, node: int) -> bool {
    for other in nodes { if other == node { return true } }
    return false
}

// Is `node` one of them or inside of one?
@(private)
nodesHold :: proc(document: ^Document, nodes: []int, node: int) -> bool {
    for other in nodes { if nodeUnder(document, node, other) { return true } }
    return false
}

@(private)
nodesSiblings :: proc(document: ^Document, nodes: []int) -> bool {
    for node in nodes { if document.nodes[node].parent != document.nodes[nodes[0]].parent { return false } }
    return true
}

// Siblings with nothing between them
@(private)
nodesTouch :: proc(document: ^Document, nodes: []int) -> bool {
    for i in 1 ..< len(nodes) { if afterOtherwise(document, document.nodes[nodes[i - 1]].next) != nodes[i] { return false } }
    return true
}

// Their statements one after the other: what copy keeps
NodesText :: proc(document: ^Document, nodes: []int) -> string {
    if len(nodes) == 1 { return NodeText(document, nodes[0]) }
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    for node in nodes {
        text: string = NodeText(document, node)
        strings.write_string(&builder, text)
        if !strings.has_suffix(text, "\n") { strings.write_string(&builder, "\n") }
    }
    return strings.to_string(builder)
}

// Removes an element with its children
NodeRemove :: proc(document: ^Document, history: ^History, node: int) -> StructureError { return NodesRemove(document, history, {node}) }

NodesRemove :: proc(document: ^Document, history: ^History, nodes: []int) -> StructureError {
    changes: [dynamic]Change = make([dynamic]Change, context.temp_allocator)
    for node in nodes {
        change, ok := removeChange(document, node)
        if !ok { return .NOT_POSSIBLE }
        append(&changes, change)
    }
    return .NONE if ChangesApply(document, history, changes[:]) else .SOURCE
}

// Removes only the container: its children take its place
NodeUnwrap :: proc(document: ^Document, history: ^History, node: int) -> StructureError {
    container: Node = document.nodes[node]
    #partial switch container.kind {
    case .CONTAINER:
    case .BRANCH:
        if container.next != NODE_NONE && document.nodes[container.next].kind == .OTHERWISE { return .HAS_OTHERWISE }
    case .LOOP:
        for variable in container.variables {
            if variable != "" && wordIn(SpanText(document, container.body), variable) { return .LOOP_VARIABLE }
        }
    case: return .NOT_POSSIBLE
    }
    span, whole := NodeLines(document, node)
    if !whole { return .NOT_POSSIBLE }
    outer: string = indentAt(document, container.span.start)
    body: string = strings.trim_left(SpanText(document, container.body), "\r\n")
    body = strings.trim_right_space(body)
    text: string
    if first := container.first_child; first != NODE_NONE {
        inner: string = indentAt(document, document.nodes[first].span.start)
        // children on the line of the brace have the indent of that line
        text = dedented(body, inner) if lineStart(document, document.nodes[first].span.start) != lineStart(document, container.span.start) else strings.trim_space(body)
    }
    children: string = indented(text, outer, lineEnding(document)) if text != "" else ""
    if !ChangesApply(document, history, {{span, children}}) { return .SOURCE }
    history.place = span.start
    namesSettle(document, history, {span.start, span.start + len(children)})
    return .NONE
}

@(private)
wordIn :: proc(text: string, word: string) -> bool {
    letter :: proc(c: u8) -> bool { return c == '_' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') }
    at: int
    for {
        found: int = strings.index(text[at:], word)
        if found < 0 { return false }
        start: int = at + found
        end: int = start + len(word)
        if (start == 0 || (!letter(text[start - 1]) && text[start - 1] != '.')) && (end == len(text) || !letter(text[end])) { return true }
        at = end
    }
}

// Puts a container around siblings, from `first` to `last`. `opening` is the source of the empty container, as ElementText makes it: `if ui.UiRow(ctx) {}`
NodeWrap :: proc(document: ^Document, history: ^History, first: int, last: int, opening: string) -> StructureError {
    if document.nodes[first].parent != document.nodes[last].parent || document.nodes[first].parent == NODE_NONE { return .NOT_POSSIBLE }
    if document.nodes[first].kind == .OTHERWISE || !strings.has_suffix(opening, "{}") { return .NOT_POSSIBLE }
    from, whole_from := NodeLines(document, first)
    to, whole_to := NodeLines(document, last)      // the else of a condition is in its span
    if !whole_from || !whole_to || to.end < from.end { return .NOT_POSSIBLE }
    outer: string = indentAt(document, document.nodes[first].span.start)
    ending: string = lineEnding(document)
    children: string = dedented(document.source[from.start:to.end], outer)
    text: string = strings.concatenate({
        indented(strings.trim_suffix(opening, "}"), outer, ending),
        indented(children, strings.concatenate({outer, INDENT}, context.temp_allocator), ending),
        outer, "}", ending,
    }, context.temp_allocator)
    if !ChangesApply(document, history, {{{from.start, to.end}, text}}) { return .SOURCE }
    history.place = from.start
    namesSettle(document, history, {from.start, from.start + len(text)})
    return .NONE
}

// The same for any siblings: the ones with others between them come together at the place of the first
NodesWrap :: proc(document: ^Document, history: ^History, nodes: []int, opening: string) -> StructureError {
    if !nodesSiblings(document, nodes) { return .SIBLINGS }
    if nodesTouch(document, nodes) { return NodeWrap(document, history, nodes[0], nodes[len(nodes) - 1], opening) }
    changes: [dynamic]Change = make([dynamic]Change, context.temp_allocator)
    for node in nodes {
        lines, whole := NodeLines(document, node)
        if !whole || document.nodes[node].kind == .OTHERWISE || document.nodes[node].kind == .ROOT { return .NOT_POSSIBLE }
        append(&changes, Change{lines, ""})
    }
    if !strings.has_suffix(opening, "{}") { return .NOT_POSSIBLE }
    outer: string = indentAt(document, document.nodes[nodes[0]].span.start)
    ending: string = lineEnding(document)
    text: string = strings.concatenate({
        indented(strings.trim_suffix(opening, "}"), outer, ending),
        indented(NodesText(document, nodes), strings.concatenate({outer, INDENT}, context.temp_allocator), ending),
        outer, "}", ending,
    }, context.temp_allocator)
    changes[0].text = text
    start: int = changes[0].span.start
    if !ChangesApply(document, history, changes[:]) { return .SOURCE }
    history.place = start
    namesSettle(document, history, {start, start + len(text)})
    return .NONE
}

// ------------------------------------------------------------------------------------------------------------------------
// Move, duplicate, paste

// Moves an element before a child of a container, or to its end (NODE_NONE). Its own container is fine too: that is how the order changes.
NodeMove :: proc(document: ^Document, history: ^History, node: int, parent: int, before: int) -> StructureError { return NodesMove(document, history, {node}, parent, before) }

// The same for several, in the order of the source: they are together then
NodesMove :: proc(document: ^Document, history: ^History, nodes: []int, parent: int, before: int) -> StructureError {
    if !NodeHolds(&document.nodes[parent]) { return .NOT_POSSIBLE }
    for node in nodes {
        if document.nodes[node].kind == .ROOT || document.nodes[node].kind == .OTHERWISE || nodeUnder(document, parent, node) { return .NOT_POSSIBLE }
    }
    // not before one that moves too
    place: int = before
    for place != NODE_NONE && nodesHave(nodes, place) { place = afterOtherwise(document, document.nodes[place].next) }
    if document.nodes[nodes[0]].parent == parent && nodesSiblings(document, nodes) && nodesTouch(document, nodes) && afterOtherwise(document, document.nodes[nodes[len(nodes) - 1]].next) == place { return .NONE }
    if place != NODE_NONE && document.nodes[place].kind == .OTHERWISE { return .NOT_POSSIBLE }
    // out of a loop whose variable it uses
    for node in nodes {
        text: string = NodeText(document, node)
        for above := document.nodes[node].parent; above != NODE_NONE; above = document.nodes[above].parent {
            if document.nodes[above].kind != .LOOP || nodeUnder(document, parent, above) { continue }
            for variable in document.nodes[above].variables {
                if variable != "" && wordIn(text, variable) { return .LOOP_VARIABLE }
            }
        }
    }
    changes: [dynamic]Change = make([dynamic]Change, context.temp_allocator)
    insertion: Change = insertChange(document, parent, place, NodesText(document, nodes))
    append(&changes, insertion)
    start: int = insertion.span.start
    for node in nodes {
        removal, removable := removeChange(document, node)
        if !removable { return .NOT_POSSIBLE }
        // a body on one line is written anew: when the node comes out of it the two changes would meet
        if insertion.span.start < removal.span.end && removal.span.start < insertion.span.end { return .NOT_POSSIBLE }
        if removal.span.start < insertion.span.start { start -= removal.span.end - removal.span.start }
        append(&changes, removal)
    }
    if !ChangesApply(document, history, changes[:]) { return .SOURCE }
    history.place = start
    namesSettle(document, history, {start, start + len(insertion.text)})
    return .NONE
}

// One place up or down among its siblings
NodeMoveBy :: proc(document: ^Document, history: ^History, node: int, down: bool) -> StructureError { return NodesMoveBy(document, history, {node}, down) }

NodesMoveBy :: proc(document: ^Document, history: ^History, nodes: []int, down: bool) -> StructureError {
    if !nodesSiblings(document, nodes) { return .SIBLINGS }
    first, last: int = nodes[0], nodes[len(nodes) - 1]
    parent: int = document.nodes[first].parent
    if parent == NODE_NONE || document.nodes[first].kind == .OTHERWISE { return .NOT_POSSIBLE }
    // an else belongs to its condition: it is stepped over
    before: int
    if down {
        next: int = afterOtherwise(document, document.nodes[last].next)
        if next == NODE_NONE { return .NOT_POSSIBLE }
        before = afterOtherwise(document, document.nodes[next].next)
    } else {
        before = nodeBefore(document, first)
        if before != NODE_NONE && document.nodes[before].kind == .OTHERWISE { before = nodeBefore(document, before) }
        if before == NODE_NONE { return .NOT_POSSIBLE }
    }
    return NodesMove(document, history, nodes, parent, before)
}

@(private)
afterOtherwise :: proc(document: ^Document, node: int) -> int {
    at: int = node
    for at != NODE_NONE && document.nodes[at].kind == .OTHERWISE { at = document.nodes[at].next }
    return at
}

NodeDuplicate :: proc(document: ^Document, history: ^History, node: int) -> StructureError { return NodesDuplicate(document, history, {node}) }

NodesDuplicate :: proc(document: ^Document, history: ^History, nodes: []int) -> StructureError {
    if !nodesSiblings(document, nodes) { return .SIBLINGS }
    for node in nodes { if document.nodes[node].kind == .ROOT || document.nodes[node].kind == .OTHERWISE { return .NOT_POSSIBLE } }
    last: int = nodes[len(nodes) - 1]
    return NodeInsert(document, history, document.nodes[last].parent, afterOtherwise(document, document.nodes[last].next), NodesText(document, nodes))
}

// ------------------------------------------------------------------------------------------------------------------------
// Arguments, styles, the direction of a container, fields of the state

// Gives an argument of the call another text, or adds it by name when the call does not have it
ArgumentSet :: proc(document: ^Document, history: ^History, node: int, place: int, name: string, text: string) -> StructureError {
    if strings.contains(name, ".") { return structFieldSet(document, history, node, place, name, text) }
    change, ok := argumentChange(document, node, place, name, text)
    if !ok { return .NOT_POSSIBLE }
    return .NONE if ChangesApply(document, history, {change}) else .SOURCE
}

@(private)
argumentChange :: proc(document: ^Document, node: int, place: int, name: string, text: string) -> (Change, bool) {
    call: ^ast.Call_Expr = document.nodes[node].call
    if call == nil || len(call.args) == 0 { return {}, false }
    if value := ArgumentFind(call, place, name); value != nil { return {spanOf(value.expr_base), text}, true }
    end: int = call.args[len(call.args) - 1].end.offset
    return {{end, end}, fmt.tprintf(", %s = %s", name, text)}, true
}

// A name for a style that nothing in the file has: "LOGIN", "LOGIN_2"
@(private)
styleNameFree :: proc(document: ^Document, wanted: string) -> string {
    upper: string = strings.to_upper(wanted, context.temp_allocator)
    upper, _ = strings.replace_all(upper, " ", "_", context.temp_allocator)
    candidate: string = upper
    for i := 2; wordIn(document.source, candidate); i += 1 { candidate = fmt.tprintf("%s_%d", upper, i) }
    return candidate
}

// Gives an element a style of its own: a new constant before the layout function, empty or a copy of the shared one it uses now, and the call uses it. The name of the style comes back.
// `fields` is what a new one says ("gap = 8"), `wanted` what it is called when the element has no name, `called` whatever its name is.
NodeStyleOwn :: proc(document: ^Document, history: ^History, layout: ^LayoutFunction, node: int, fields: string = "", wanted: string = "", called: string = "") -> (style_name: string, error: StructureError) {
    entry: ^Procedure = ProcedureOf(&document.nodes[node])
    if entry == nil || entry.style == nil { return "", .NOT_POSSIBLE }
    ending: string = lineEnding(document)
    base: string = document.nodes[node].name if document.nodes[node].name != "" else (wanted if wanted != "" else strings.trim_prefix(entry.name, "Ui"))
    style_name = styleNameFree(document, called if called != "" else base)
    literal: string = fmt.tprintf("%s%v{{%s}}", libraryName(document), entry.style, fields)
    if now := StyleFind(document, CallStyleName(&document.nodes[node])); now != nil { literal = SpanText(document, spanOf(now.literal.expr_base)) }
    // before the function, above its own comments and its tag
    start: int = declarationStart(document, document.nodes[layout.root].span.start)
    declaration: Change = {{start, start}, strings.concatenate({"//", TAG_STYLE, ending, "@(rodata)", ending, style_name, " := ", literal, ending, ending}, context.temp_allocator)}
    use, ok := argumentChange(document, node, entry.style_argument, "style", fmt.tprintf("&%s", style_name))
    if !ok { return "", .NOT_POSSIBLE }
    if !ChangesApply(document, history, {declaration, use}) { return "", .SOURCE }
    return style_name, .NONE
}

// The source of an empty box without a name: it is no scope, so the paths of the elements that come into it stay (`UiIdPath("card", "login")`). Its style tells it apart.
@(private)
boxText :: proc(document: ^Document, layout: ^LayoutFunction) -> string { return fmt.tprintf("if %sUiContainer(%s, \"\") {{}}", libraryName(document), layout.context_name) }

// The first node that starts at a place of the source or after it: what was just put there
@(private)
nodeFrom :: proc(document: ^Document, layout: ^LayoutFunction, place: int) -> int {
    best: int = NODE_NONE
    for node, i in document.nodes {
        if i == layout.root || node.span.start < place || !nodeUnder(document, i, layout.root) { continue }
        if best == NODE_NONE || node.span.start < document.nodes[best].span.start { best = i }
    }
    return best
}

// The box that was just put into the source becomes a row or a column with a style, in the same step
@(private)
boxStyled :: proc(document: ^Document, history: ^History, layout_name: string, horizontal: bool, gap: f32) -> StructureError {
    before: int = history.done
    layout: ^LayoutFunction = LayoutFind(document, layout_name)
    node: int = nodeFrom(document, layout, history.place)
    if node == NODE_NONE { return .SOURCE }
    _, error := NodeStyleOwn(document, history, layout, node, fmt.tprintf("direction = %s, gap = %v", ".HORIZONTAL" if horizontal else ".VERTICAL", gap), "row" if horizontal else "column")
    if error != .NONE { return error }
    history.patches[before].joined = true
    history.place = document.nodes[node].span.start       // the style came before it
    return .NONE
}

// UiRow and UiColumn draw nothing and have no style: what they have of a layout, as a style
@(private)
nodeIsRow :: proc(node: ^Node) -> bool { return node.kind == .CONTAINER && (node.procedure == "UiRow" || node.procedure == "UiColumn") }

@(private)
rowStyle :: proc(node: ^Node) -> (style: ui.BoxStyle, ok: bool) {
    layout: ui.Layout
    ok = true
    if argument := ArgumentFind(node.call, 1, "layout"); argument != nil { ok = LiteralInto(layout, argument) && !layout.narrow }
    style = {direction = .HORIZONTAL if node.procedure == "UiRow" else .VERTICAL, width = layout.size.width, height = layout.size.height, padding = layout.padding, margin = layout.margin, gap = layout.gap, line_gap = max(layout.line_gap, 0), auto_margin = layout.auto_margin}
    if layout.wrap { style.wrap = .YES }
    if layout.align_lines != .STRETCH { style.align_lines = ui.PartAlignLines(int(layout.align_lines) + 1) }
    if layout.stretch { style.stretch = .YES }
    if layout.align_self != .AUTO { style.align_self = ui.PartAlignSelf(int(layout.align_self) + 1) }
    switch layout.spread {
    case .NONE:
    case .BETWEEN: style.spread = .BETWEEN
    case .AROUND: style.spread = .AROUND
    case .EVENLY: style.spread = .EVENLY
    }
    switch layout.align.x {
    case .LEFT:
    case .CENTER: style.align_x = .CENTER
    case .RIGHT: style.align_x = .RIGHT
    }
    switch layout.align.y {
    case .TOP:
    case .CENTER: style.align_y = .CENTER
    case .BOTTOM: style.align_y = .BOTTOM
    }
    if layout.exact && layout.gap == 0 { style.zero = {.GAP} }
    if layout.line_gap < 0 { style.zero += {.LINE_GAP} }
    return
}

// Makes a box with a style of a UiRow or a UiColumn, so it can have a background and all the rest. `gap` is what the canvas has between its children: the call may have left it to the theme.
@(private)
rowToBox :: proc(document: ^Document, history: ^History, layout: ^LayoutFunction, node: int, gap: f32) -> (style_name: string, error: StructureError) {
    style, ok := rowStyle(&document.nodes[node])
    if !ok { return "", .NOT_POSSIBLE }
    if style.gap == 0 && .GAP not_in style.zero { style.gap = gap }
    literal: string = ValueSource(style)
    wanted: string = "row" if style.direction == .HORIZONTAL else "column"
    before: int = history.done
    text: string = boxText(document, layout)
    if !SourceReplace(document, history, spanOf(document.nodes[node].call.expr_base), text[len("if "):len(text) - len(" {}")]) { return "", .SOURCE }
    style_name, error = NodeStyleOwn(document, history, layoutOfNode(document, node), node, literal[1:len(literal) - 1], wanted)
    if error != .NONE {
        for history.done > before { Undo(document, history) }
        return
    }
    stepJoin(history, before)
    return
}

@(private)
layoutOfNode :: proc(document: ^Document, node: int) -> ^LayoutFunction {
    for &layout in document.layouts { if nodeUnder(document, node, layout.root) { return &layout } }
    return nil
}

// Where a declaration starts with the comments, tags and attributes above it
@(private)
declarationStart :: proc(document: ^Document, offset: int) -> int {
    start: int = lineStart(document, offset)
    for start > 0 {
        above: int = lineStart(document, start - 1)
        line: string = strings.trim_space(document.source[above:start])
        if !strings.has_prefix(line, "//") && !strings.has_prefix(line, "@(") { break }
        start = above
    }
    return start
}

// How many calls of the file use a style: an edit of it changes them all
StyleUses :: proc(document: ^Document, style_name: string) -> int {
    count: int
    for &node in document.nodes {
        if (node.kind == .WIDGET || node.kind == .CONTAINER) && CallStyleName(&node) == style_name { count += 1 }
    }
    return count
}

// Removes a style that nothing uses any more
StyleRemove :: proc(document: ^Document, history: ^History, style_name: string) -> StructureError {
    style: ^StyleValue = StyleFind(document, style_name)
    if style == nil || StyleUses(document, style_name) > 0 { return .NOT_POSSIBLE }
    span: Span = lineSpan(document, style.span)
    span.start = declarationStart(document, span.start)
    // and the empty line behind it
    if span.end < len(document.source) && (document.source[span.end] == '\n' || document.source[span.end] == '\r') { span.end = lineSpan(document, {span.end, span.end}).end }
    return .NONE if ChangesApply(document, history, {{span, ""}}) else .SOURCE
}

// Side by side or one under the other. A row or a column, whose direction is its name, becomes the other one; a container gets it in its style (made when it has none: two steps joined in one).
ContainerDirectionSet :: proc(document: ^Document, history: ^History, layout_name: string, node: int, horizontal: bool) -> StructureError {
    container: Node = document.nodes[node]
    if container.kind != .CONTAINER { return .NOT_POSSIBLE }
    switch container.procedure {
    case "UiRow", "UiColumn":
        #partial switch callee in container.call.expr.derived_expr {
        case ^ast.Selector_Expr: return .NONE if SourceReplace(document, history, spanOf(callee.field.expr_base), "UiRow" if horizontal else "UiColumn") else .SOURCE
        case ^ast.Ident: return .NONE if SourceReplace(document, history, spanOf(callee.expr_base), "UiRow" if horizontal else "UiColumn") else .SOURCE
        }
        return .NOT_POSSIBLE
    }
    return NodeStyleSet(document, history, layout_name, node, "direction", ".HORIZONTAL" if horizontal else ".VERTICAL")
}

// Sets a field of the style of an element, giving it a style of its own first when it has none. One step of the undo.
NodeStyleSet :: proc(document: ^Document, history: ^History, layout_name: string, node: int, path: string, text: string) -> StructureError {
    style_name: string = strings.clone(CallStyleName(&document.nodes[node]), context.temp_allocator)
    made: bool
    if style_name == "" {
        error: StructureError
        style_name, error = NodeStyleOwn(document, history, LayoutFind(document, layout_name), node)
        if error != .NONE { return error }
        made = true
    }
    if !StyleSet(document, history, style_name, path, text) {
        if made { Undo(document, history) }
        return .SOURCE
    }
    if made { history.patches[history.done - 1].joined = true }
    return .NONE
}

// Adds a field to a struct of the source, the state of a layout
StateFieldAdd :: proc(document: ^Document, history: ^History, struct_name: string, field: string, type: string) -> StructureError {
    found: ^StructType = StructFind(document, struct_name)
    if found == nil { return .NOT_POSSIBLE }
    for known in found.type.fields.list {
        for name in known.names {
            if lastName(name) == field { return .NOT_POSSIBLE }
        }
    }
    close: int = found.type.end.offset - 1
    for close > 0 && document.source[close] != '}' { close -= 1 }
    line: int = lineStart(document, close)
    text: string = fmt.tprintf("%s: %s,", field, type)
    if line > found.type.pos.offset {
        outer: string = indentAt(document, found.span.start)
        return .NONE if SourceReplace(document, history, {line, line}, strings.concatenate({outer, INDENT, text, lineEnding(document)}, context.temp_allocator)) else .SOURCE
    }
    // `struct {}` or fields on one line
    before: string = strings.trim_right_space(document.source[:close])
    separator: string = " " if strings.has_suffix(before, ",") || strings.has_suffix(before, "{") else ", "
    return .NONE if SourceReplace(document, history, {len(before), close}, strings.concatenate({separator, text, " "}, context.temp_allocator)) else .SOURCE
}
