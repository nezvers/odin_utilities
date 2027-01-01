package ui_editor

// An element that is not on the canvas now: its condition is false, its list is empty, the section around it is closed. What it is made of is read from its call instead of from the canvas.

import ui ".."
import "core:fmt"
import "core:slice"
import "core:strings"

// Its outer part, as PartOf says it for an element that is there. False for one without a style, and for one whose style the program decides.
@(private)
PartUnseen :: proc(interpreter: ^Interpreter, parts: ^ui.PartStyles, document: ^Document, node: int) -> (part: PartRef, ok: bool) {
    called: ^Node = &document.nodes[node]
    entry: ^Procedure = ProcedureOf(called)
    if entry == nil || entry.style == nil || !styleIsOurs(interpreter.project, document, node) { return }
    part = {from = {document, node}, element = NODE_NONE, type = entry.style, widget_type = entry.style, style_name = CallStyleName(called), shared = sharedOfCall(called)}
    paths: [dynamic]string = make([dynamic]string, context.temp_allocator)
    partPaths(type_info_of(entry.style), "", &paths)
    if len(paths) == 0 { return }
    part.path, part.type = paths[0], partType(entry.style, paths[0])
    if part.shared != "" { part.base = ValueAt(ValueAt(parts^, part.shared), part.path).data }
    if part.style_name != "" {
        if value := styleHeld(interpreter, document, part.style_name, entry.style); value != nil { part.own = ValueAt(value, part.path).data }
    }
    return part, true
}

// A style of the source as a value. The canvas reads the ones of the elements it shows: another one is read here, into memory of the frame. nil when it is of another type.
@(private)
styleHeld :: proc(interpreter: ^Interpreter, document: ^Document, name: string, type: typeid) -> any {
    if value, has := interpreter.styles[name]; has { return value if value.id == type else nil }
    _, style := StyleIn(interpreter.project, document, name)
    if style == nil || style.type != fmt.tprint(type) { return nil }
    memory: rawptr = raw_data(make([]u64, type_info_of(type).size / 8 + 1, context.temp_allocator))
    LiteralInto({memory, type}, style.literal)
    return {memory, type}
}

// Where the style is that every widget of the kind has. A variant comes from a tag of the program, which a layout cannot give: the plain one.
@(private)
sharedOfCall :: proc(node: ^Node) -> string {
    switch node.procedure {
    case "UiButton": return fmt.tprintf("button[%v]", ui.ButtonVariant(0))
    case "UiToggle": return "toggle"
    case "UiRadio": return "radio"
    case "UiSlider": return fmt.tprintf("slider[%v]", ui.BarVariant(0))
    case "UiProgress": return fmt.tprintf("progress[%v]", ui.BarVariant(0))
    case "UiTextField": return "field"
    case "UiDropdown": return "dropdown"
    case "UiSelectable": return "row"
    case "UiTabBar": return "tab"
    case "UiSeparator": return "separator"
    case "UiPanel":
        info: ui.DrawInfo = {name = node.name}
        return fmt.tprintf("panel[%v]", ui.PanelVariantOf(&info))
    }
    return ""
}

// What kind of box a part is: the one on the canvas, else what its call makes
@(private)
partKind :: proc(editor: ^Editor, part: ^PartRef) -> ui.StyleKind {
    if part.element != NODE_NONE { return editor.canvas.elements[part.element].decl.draw.kind }
    if part.path != "" || part.from.document == nil { return .NONE }
    switch part.from.document.nodes[part.from.node].procedure {
    case "UiPanel": return .PANEL
    case "UiSeparator": return .SEPARATOR
    case "UiTextField": return .TEXT_FIELD
    }
    return .NONE
}

// Is a part that is not on the canvas the box of a widget, which has room of its own?
@(private)
widgetUnseen :: proc(part: ^PartRef) -> bool {
    if part.element != NODE_NONE || part.type != ui.BoxStyle || part.widget_type == ui.BoxStyle || part.widget_type == nil { return false }
    paths: [dynamic]string = make([dynamic]string, context.temp_allocator)
    partPaths(type_info_of(part.widget_type), "", &paths)
    return len(paths) > 0 && paths[0] == part.path
}

// Does this container leave out what is in it while it is closed?
@(private)
opensAndCloses :: proc(node: ^Node) -> bool {
    return isWindow(node) || node.procedure == "UiCollapsing" || node.procedure == "UiMenu" || node.procedure == "UiDeviceCard"
}

// Why the selected element is not on the canvas, and the way to the values that decide it
@(private)
unseenNote :: proc(editor: ^Editor, ctx: ^ui.Context, node: int) {
    document: ^Document = editor.interpreter.document
    if document.nodes[node].call == nil { return }
    _, shown := NodeRect(editor, node)
    // the outermost one that is not there decides
    hidden: int = NODE_NONE
    if shown {
        if editor.interpreter.forced != node || editor.interpreter.forced_hidden == NODE_NONE { return }
        hidden = editor.interpreter.forced_hidden
    } else {
        for at := node if isWindow(&document.nodes[node]) else document.nodes[node].parent; at != NODE_NONE; at = document.nodes[at].parent {
            _, above := NodeRect(editor, at)
            // a closed section is there itself, only what is in it is not
            if opensAndCloses(&document.nodes[at]) && !slice.contains(editor.interpreter.opened[:], at) { hidden = at }
            if above { break }
            #partial switch document.nodes[at].kind {
            case .BRANCH, .OTHERWISE, .LOOP: hidden = at
            }
        }
    }
    why: string = "Not on the canvas now. A change is seen when it is."
    if hidden != NODE_NONE {
        #partial switch document.nodes[hidden].kind {
        case .BRANCH:
            why = ui.UiFormat(ctx, "Shown here although this is false: %s." if shown else "Not on the canvas now: it is shown when %s.", SpanText(document, spanOf(document.nodes[hidden].condition.expr_base)))
        case .OTHERWISE:
            if before := nodeBefore(document, hidden); before != NODE_NONE && document.nodes[before].condition != nil {
                why = ui.UiFormat(ctx, "Shown here although this is true: %s." if shown else "Not on the canvas now: it is shown when this is false: %s.", SpanText(document, spanOf(document.nodes[before].condition.expr_base)))
            }
        case .CONTAINER, .WIDGET:
            if isWindow(&document.nodes[hidden]) {
                open: string = SpanText(document, spanOf(ArgumentFind(document.nodes[hidden].call, 2, "open").expr_base))
                why = ui.UiFormat(ctx, "Shown here although the window is closed: %s is false." if shown else "Not on the canvas now: the window is closed, %s is false.", strings.trim_prefix(open, "&"))
                break
            }
            what: string = "menu" if document.nodes[hidden].procedure == "UiMenu" else "card" if document.nodes[hidden].procedure == "UiDeviceCard" else "section"
            name, _, _ := strings.partition(document.nodes[hidden].name, "##")
            why = ui.UiFormat(ctx, "Shown here although the %s around it is closed: %s." if shown else "Not on the canvas now: the %s around it is closed: %s.", what, name if name != "" else "its name is made while it runs")
        case .LOOP: why = "Shown here although the list of the loop around it is empty." if shown else "Not on the canvas now: the list of the loop around it is empty."
        }
    }
    ui.UiLabelDim(ctx, why, .WORDS)
    if hidden == NODE_NONE { return }
    if row(ctx, "Show it") { ui.UiSwitch(ctx, "##show_hidden", &editor.show_hidden) }
    // whether a section or a menu is open is no value of the program
    if procedure := document.nodes[hidden].procedure; procedure == "UiCollapsing" || procedure == "UiMenu" { return }
    if ui.UiButton(ctx, "Sample values") { editor.panel = int(Panel.STATE) }
}
