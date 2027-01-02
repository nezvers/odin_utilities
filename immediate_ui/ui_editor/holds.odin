package ui_editor

// How many children a box of a widget has: the knob of a slider has none, the mark of a check box one. What is about children (direction, alignment, spread, wrap, stretch) is only in the
// inspector where it does something. The layout of the widget says it, the one of the library or the one the project has in its place.

import ui ".."
import "core:odin/ast"

// What is laid out in a box
BoxChildren :: struct {
    count: int,                 // at most; 2 stands for several
    place_x, place_y: bool,     // one of them leaves room in the box: an alignment can be seen
    auto_x, auto_y: bool,       // one of them has a margin that takes that room: nothing is left to align or to spread in the direction of the box
}

// Also for what the source does not say
@(private)
ANY_CHILDREN :: BoxChildren{count = 2, place_x = true, place_y = true}

// The children of a box of a widget; what lies over the box (`place = .OVER`) is not laid out in it. A container of a layout can always get more: ANY_CHILDREN.
// `shared`: of all widgets of the kind, not only of this one.
PartChildren :: proc(interpreter: ^Interpreter, parts: ^ui.PartStyles, part: ^PartRef, shared: bool = false) -> BoxChildren {
    if part.type != ui.BoxStyle || part.path == "" || part.from.document == nil { return ANY_CHILDREN }
    call: ^Node = &part.from.document.nodes[part.from.node]
    // a box of a layout that is edited itself
    if call.procedure == "UiContainer" || call.procedure == "UiWidget" || call.procedure == "UiPanel" { return ANY_CHILDREN }
    kind, is_widget := widgetKindStyled(part.widget_type)
    if !is_widget { return ANY_CHILDREN }
    document, layout := interpreter.replacements[kind].document, interpreter.replacements[kind].layout
    if layout == nil { document, layout = libraryLayout(interpreter.project, WIDGETS[kind].library) }
    if layout == nil { return ANY_CHILDREN }
    box: int = boxFind(document, layout.root, part.path)
    if box == NODE_NONE { return ANY_CHILDREN }
    holder: BoxHolder = {document = document, shared = ValueAt(parts^, part.shared) if part.shared != "" else nil}
    if !shared {
        if part.style_name != "" { holder.own = styleHeld(interpreter, part.from.document, part.style_name, part.widget_type) }
        holder.no_icon = call.procedure == "UiButton" && ArgumentFind(call.call, 4, "icon") == nil
    }
    childrenCount(&holder, box)
    return holder.children
}

@(private = "file")
BoxHolder :: struct {
    document: ^Document,
    shared, own: any,       // the style of the widget
    no_icon: bool,          // the call gives none
    children: BoxChildren,
}

@(private = "file")
widgetKindStyled :: proc(style: typeid) -> (kind: WidgetKind, ok: bool) {
    switch style {
    case ui.ButtonStyle: return .BUTTON, true
    case ui.ToggleStyle: return .TOGGLE, true
    case ui.RadioStyle: return .RADIO, true
    case ui.SliderStyle: return .SLIDER, true
    case ui.ProgressStyle: return .PROGRESS, true
    case ui.RowStyle: return .ROW, true
    case ui.DropdownStyle: return .DROPDOWN, true
    case ui.TabStyle: return .TAB, true
    case ui.CollapsingStyle: return .COLLAPSING, true
    case ui.MenuStyle: return .MENU, true
    case ui.MenuItemStyle: return .MENU_ITEM, true
    case ui.WindowTitleStyle: return .WINDOW_TITLE, true
    }
    return
}

// The layouts of the library are read once, when they are asked for first
@(private = "file")
libraryLayout :: proc(project: ^Project, name: string) -> (^Document, ^LayoutFunction) {
    if len(project.library) == 0 {
        for source in LIBRARY_SOURCES {
            document: ^Document = new(Document)
            DocumentRead(document, "library", source)
            append(&project.library, document)
        }
    }
    for document in project.library {
        if layout := LayoutFind(document, name); layout != nil { return document, layout }
    }
    return nil, nil
}

// The part a box takes its look from: "mark" of `s.mark.own` and of `s.mark`, "" for another style
@(private = "file")
boxPart :: proc(node: ^Node) -> string {
    expression: ^ast.Expr
    switch node.procedure {
    case "UiContainer": expression = ArgumentFind(node.call, 2, "style")
    case "UiWidget": expression = ArgumentFind(node.call, 2, "box")
    }
    if expression == nil { return "" }
    field, is_field := expression.derived_expr.(^ast.Selector_Expr)
    if !is_field { return "" }
    if field.field.name == "own" {
        if field, is_field = field.expr.derived_expr.(^ast.Selector_Expr); !is_field { return "" }
    }
    return field.field.name
}

@(private = "file")
boxFind :: proc(document: ^Document, parent: int, part: string) -> int {
    for at := document.nodes[parent].first_child; at != NODE_NONE; at = document.nodes[at].next {
        if document.nodes[at].kind == .CONTAINER && boxPart(&document.nodes[at]) == part { return at }
        if inside := boxFind(document, at, part); inside != NODE_NONE { return inside }
    }
    return NODE_NONE
}

@(private = "file")
childrenCount :: proc(holder: ^BoxHolder, parent: int) {
    nodes: []Node = holder.document.nodes[:]
    children: ^BoxChildren = &holder.children
    for at := nodes[parent].first_child; at != NODE_NONE; at = nodes[at].next {
        switch nodes[at].kind {
        case .ROOT:
        case .BRANCH, .OTHERWISE: childrenCount(holder, at)
        case .LOOP, .LAYOUT, .LOCKED: children^ = ANY_CHILDREN
        case .WIDGET:
            if holder.no_icon && nodes[at].name == "icon" { continue }
            children.count, children.place_x, children.place_y = min(children.count + 1, 2), true, true
        case .CONTAINER:
            part: string = boxPart(&nodes[at])
            if place, _ := styled(holder, part, "place").(ui.PartPlace); place == .OVER { continue }
            children.count = min(children.count + 1, 2)
            margins, _ := styled(holder, part, "auto_margin").(ui.PartEdges)
            if margins & {.LEFT, .RIGHT} != {} { children.auto_x = true }
            if margins & {.TOP, .BOTTOM} != {} { children.auto_y = true }
            // one that takes all the room has no place in it
            if !grows(holder, part, "width") { children.place_x = true }
            if !grows(holder, part, "height") { children.place_y = true }
        }
    }
}

// A property of another part of the widget, nil when no style gives it
@(private = "file")
styled :: proc(holder: ^BoxHolder, part: string, field: string) -> any {
    if part == "" { return nil }
    for style in ([]any{holder.own, holder.shared}) {
        if style.data == nil { continue }
        if box := ValueAt(style, part); box.id == ui.BoxStyle && setIn(box, field) { return ValueAt(box, field) }
    }
    return nil
}

@(private = "file")
grows :: proc(holder: ^BoxHolder, part: string, field: string) -> bool {
    size, _ := styled(holder, part, field).(ui.SizingAxis)
    return size.kind == .GROW && size.max == 0
}
