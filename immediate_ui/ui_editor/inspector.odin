package ui_editor

// The panel on the right: the properties of the selected part, each with who gives its value. OWN: the style of this element; SHARED: the style of all widgets of its kind; THEME: nobody
// set it. A click on the mark of a shared value goes to the shared style; the cross takes the own value away.

import ui ".."
import ui_default "../default_style"
import ui_color "../widgets/color"
import "base:runtime"
import "core:fmt"
import "core:math"
import "core:reflect"
import "core:slice"
import "core:strconv"
import "core:strings"

LABEL_WIDTH :: 80
INSPECTOR_WIDTH :: 380          // the widest row with its mark fits

STATE_LABELS := [?]string{"Normal", "Hover", "Press", "Focus", "On", "Disabled", "Open"}

// Has the call no place for a style of its own? A menu, a dock, a window: how it looks is said for all of them. A row becomes a box when it needs one (rowToBox).
@(private)
styleless :: proc(node: ^Node) -> bool {
    entry: ^Procedure = ProcedureOf(node)
    return entry != nil && entry.style == nil && node.procedure != "UiWidget" && !nodeIsRow(node)
}

// Where only the shared style can be changed it is what the inspector is about, until something else is selected
@(private)
sharedOnly :: proc(editor: ^Editor) {
    index: int = SelectionNode(editor)
    only: bool = partOfKind(editor) || (index != NODE_NONE && styleless(&editor.interpreter.document.nodes[index]))
    if only { editor.shared = true } else if editor.shared_only { editor.shared = false }
    editor.shared_only = only
}

// The style of a part when the shared style is what is edited: what the project sets is OWN, what the library has is SHARED ("built in" on the mark)
@(private)
inspectedPart :: proc(editor: ^Editor) -> (part: PartRef, ok: bool) {
    sharedOnly(editor)
    part, ok = SelectedPart(editor)
    if !ok || !editor.shared { return }
    if part.shared == "" {
        editor.shared = false
        return
    }
    part.base = ValueAt(ValueAt(editor.canvas_plain, part.shared), part.path).data
    part.own = nil
    document, name := SharedStyleName(&editor.project, part.shared)
    part.style_name = name
    if name == "" { return }
    _, style := StyleIn(&editor.project, document, name)
    if style == nil { return }
    type: typeid = sharedType(part.shared)
    memory: rawptr = raw_data(make([]u64, type_info_of(type).size / 8 + 1, context.temp_allocator))
    LiteralInto({memory, type}, style.literal)
    part.own = ValueAt(any{memory, type}, part.path).data
    return
}

@(private)
inspectorPanel :: proc(editor: ^Editor, ctx: ^ui.Context) {
    if ui.UiPanel(ctx, "inspector", {size = {ui.Grow(), ui.Grow()}, direction = .TOP_TO_BOTTOM, exact = true}, true, &SIDE) {
        document: ^Document = editor.interpreter.document
        node_index: int = SelectionNode(editor)
        editor.others = nil
        if document == nil || node_index == NODE_NONE { return }
        if editor.theme_open {
            themeHead(editor, ctx)
            // a scroll of its own: it starts at the top, and the one of the element stays where it was (asked for, else it is forgotten)
            _ = ui.stateGet(ctx, ui.UiId(ctx, "##properties"))
            if ui.UiScroll(ctx, "##theme", {ui.Grow(), ui.Grow()}, {padding = ui.PaddingAll(12), gap = 8}) { themePanel(editor, ctx) }
            return
        }
        if ui.UiScroll(ctx, "##properties", {ui.Grow(), ui.Grow()}, {padding = ui.PaddingAll(12), gap = 8}) {
            node: ^Node = &document.nodes[node_index]
            count: int              // a condition or a loop has nothing to change
            for one in selectionAll(editor) { if document.nodes[one].call != nil { count += 1 } }
            if count > 1 { ui.UiLabelDim(ctx, ui.UiFormat(ctx, "%d elements are selected: a change is one of all that have the value. Name and text are those of %s.", count, NodeTitle(node)), .WORDS) }
            breadcrumbs(editor, ctx, node_index)
            unseenNote(editor, ctx, node_index)
            contentSection(editor, ctx, node_index)
            widgetLayoutRow(editor, ctx, node)
            sectionRow(editor, ctx, node_index)
            part, ok := inspectedPart(editor)
            #partial switch node.kind {
            case .LOCKED: ui.UiLabelDim(ctx, "This code is kept as it is. It is not shown on the canvas.", .WORDS)
            case .ROOT: ui.UiLabelDim(ctx, "Select an element on the canvas or in the list to change it.", .WORDS)
            }
            if ok {
                editor.others = othersOf(editor, &part)
                styleHead(editor, ctx, node, &part)
                switch part.type {
                case ui.BoxStyle: boxSections(editor, ctx, &part, node)
                case ui.TextStyle: textSection(editor, ctx, &part)
                case ui.IconStyle: iconSection(editor, ctx, &part)
                }
            }
        }
    }
}

// The way up: each parent can be clicked
@(private)
breadcrumbs :: proc(editor: ^Editor, ctx: ^ui.Context, node_index: int) {
    document: ^Document = editor.interpreter.document
    path: [32]int
    count: int
    for at := node_index; at != NODE_NONE && count < len(path); at = document.nodes[at].parent {
        path[count] = at
        count += 1
    }
    names: [dynamic]string = make([dynamic]string, context.temp_allocator)
    nodes: [dynamic]int = make([dynamic]int, context.temp_allocator)
    // the last four: a panel is not wide
    #reverse for at in path[:min(count, 4)] {
        append(&names, NodeTitle(&document.nodes[at]))
        append(&nodes, at)
    }
    if part := SelectionPart(editor); part != "" {
        append(&names, strings.clone(part, context.temp_allocator))         // a click in this frame may select another one
        append(&nodes, node_index)
    }
    if clicked := ui.UiBreadcrumbs(ctx, "##path", names[:], ui.Grow()); clicked >= 0 && clicked < len(nodes) { SelectNode(editor, nodes[clicked]) }
}

// What a node is called in lists
NodeTitle :: proc(node: ^Node) -> string {
    switch node.kind {
    case .ROOT: return node.name
    case .BRANCH: return "if"
    case .OTHERWISE: return "else"
    case .LOOP: return "for"
    case .LOCKED: return "code"
    case .LAYOUT: return node.procedure
    case .CONTAINER, .WIDGET:
        if node.procedure == THEME_SECTION { return fmt.tprintf("theme %s", sectionName(node)) }
    }
    if node.name == "" {
        // a box without a name is known by its style
        if style_name := CallStyleName(node); node.kind == .CONTAINER && style_name != "" { return readable(strings.to_lower(style_name, context.temp_allocator)) }
    }
    return node.name if node.name != "" else strings.trim_prefix(node.procedure, "Ui")
}

// ------------------------------------------------------------------------------------------------------------------------
// The content: the name, the arguments of the call, the field of the state

// A text that is typed: the field keeps it while it has the focus, else it shows what the source has. True with every change.
@(private)
textEntry :: proc(editor: ^Editor, ctx: ^ui.Context, name: string, current: string, size: ui.Size = {}) -> (text: string, changed: bool, submitted: bool) {
    id: ui.Id = ui.UiId(ctx, name)
    entry: ^TextEntry = entryOf(editor, id)
    if ctx.focus != id { entry.length = copy(entry.bytes[:], current) }
    changed, submitted = ui.UiTextField(ctx, name, entry.bytes[:], &entry.length, size)
    return string(entry.bytes[:entry.length]), changed, submitted
}

@(private)
typing :: proc(editor: ^Editor, ctx: ^ui.Context) -> bool {
    if ctx.focus == 0 { return false }
    if ctx.focus in editor.fields { return true }
    for &element in ctx.elements[:ctx.element_count] {
        if element.id == ctx.focus { return element.decl.draw.kind == .TEXT_FIELD || element.decl.draw.kind == .TEXT_AREA }
    }
    return false
}

@(private)
contentSection :: proc(editor: ^Editor, ctx: ^ui.Context, node_index: int) {
    document: ^Document = editor.interpreter.document
    node: ^Node = &document.nodes[node_index]
    if node.call == nil {
        if node.kind == .BRANCH || node.kind == .LOOP { flowRow(editor, ctx, node_index) } else if node.kind == .OTHERWISE { elseRow(editor, ctx, node_index) }
        return
    }
    if !sectionOpen(editor, ctx, "Element") { return }
    if node.procedure == THEME_SECTION { return }
    if node.procedure == "UiWidget" {
        ui.UiLabelDim(ctx, "The widget itself: the pointer and the keyboard use this box. What is in it are its parts.", .WORDS)
        return
    }
    if entry := ProcedureOf(node); (node.name != "" || (entry != nil && entry.named)) && !NameShown(node) {
        if row(ctx, "Name") {
            // the name is one step when Enter is pressed: half a name may be the one of another element
            if text, _, submitted := textEntry(editor, ctx, "##name", node.name, {ui.Grow(), {}}); submitted && text != node.name { RequestRename(editor, text) }
        }
    }
    argumentRows(editor, ctx, node_index)
    for target, i in node.targets {
        if row(ctx, "Result" if i == 0 else ("Submitted" if node.procedure == "UiTextField" else "Result 2")) { ui.UiLabel(ctx, SpanText(document, spanOf(target.expr_base))) }
    }
}

@(private)
titleOf :: proc(name: string) -> string { return readable(name) }

// ------------------------------------------------------------------------------------------------------------------------
// Rows

@(private, deferred_in = rowEnd)
row :: proc(ctx: ^ui.Context, label: string, width: f32 = LABEL_WIDTH, help: string = "") -> bool {
    ui.ElementOpen(ctx, {layout = {size = {ui.Grow(), {}}, direction = .LEFT_TO_RIGHT, gap = 6, align = {y = .CENTER}}})
    // what a word means is told at the word: over the number it would cover the rows under it
    id: ui.Id = ui.UiId(ctx, ui.UiFormat(ctx, "##help_%s", label)) if help != "" else 0
    ui.ElementOpen(ctx, {id = id, layout = {size = {ui.Fit(width), {}}}, hit = {.INTERACTIVE, .NO_FOCUS} if help != "" else {}})
    ui.UiLabelDim(ctx, label)
    ui.ElementClose(ctx)
    if help != "" {
        ctx.last_id = id
        ui.UiTooltip(ctx, help)
    }
    return true
}

@(private)
rowEnd :: proc(ctx: ^ui.Context, label: string, width: f32 = LABEL_WIDTH, help: string = "") { ui.ElementClose(ctx) }

@(private)
sectionOpen :: proc(editor: ^Editor, ctx: ^ui.Context, name: string) -> bool {
    ui.UiSeparator(ctx)
    ui.UiText(ctx, name, name, &SECTION)
    return true
}

// The mark at the end of a row: who gives the value, and the way there. `from`: the field of the theme that gives what nobody set, "" when it is no value of the theme.
@(private)
originMark :: proc(editor: ^Editor, ctx: ^ui.Context, part: ^PartRef, field: string, origin: Origin, from: string = "") {
    ui.UiSpacer(ctx)
    if len(editor.others) > 0 {
        own, mixed := othersRead(editor, part, field)
        if mixed {
            ui.UiText(ctx, "mixed", "mixed", &MARK_TEXT)
            ui.UiTooltip(ctx, "The selected elements have different values here. A change gives all of them the same")
        }
        if own && origin != .OWN {
            // set in one of the others
            if ui.UiButton(ctx, ui.UiFormat(ctx, "reset##%s", field), {{}, ui.Fixed(20)}, style = &MARK_OWN) { RequestReset(editor, field) }
            ui.UiTooltip(ctx, "Set in others that are selected. Click to take the value away there")
            return
        }
        if mixed && origin != .OWN { return }
    }
    switch origin {
    case .OWN:
        if ui.UiButton(ctx, ui.UiFormat(ctx, "reset##%s", field), {{}, ui.Fixed(20)}, style = &MARK_OWN) { RequestReset(editor, field) }
        ui.UiTooltip(ctx, "Set here. Click to take the value away, so it is inherited again" if !editor.shared else "Set by this project for all of them. Click to go back to the built in value")
    case .SHARED:
        if editor.shared {
            ui.UiText(ctx, "origin", "built in", &MARK_TEXT)
            break
        }
        if ui.UiButton(ctx, ui.UiFormat(ctx, "shared##%s", field), {{}, ui.Fixed(20)}, style = &MARK_SHARED) { editor.shared = true }
        ui.UiTooltip(ctx, ui.UiFormat(ctx, "Inherited from the style of every %s. Click to go there", sharedTitle(part.shared)))
    case .DEFAULT:
        if from == "" {
            ui.UiText(ctx, "origin", "default", &MARK_TEXT)
            break
        }
        if ui.UiButton(ctx, ui.UiFormat(ctx, "theme##%s", field), {{}, ui.Fixed(20)}, style = &MARK_SHARED) { themeShowGiving(editor, from) }
        ui.UiTooltip(ctx, "The theme gives this value. Click to change it there, for everything that has none of its own")
    }
}

// "button[PRIMARY]" is "primary button"
@(private)
sharedTitle :: proc(path: string) -> string {
    open: int = strings.index_byte(path, '[')
    plain: string = path if open < 0 else path[:open]
    plain, _ = strings.replace_all(plain, "_", " ", context.temp_allocator)
    if open < 0 { return plain }
    variant: string = strings.to_lower(path[open + 1:len(path) - 1], context.temp_allocator)
    variant, _ = strings.replace_all(variant, "_", " ", context.temp_allocator)
    return plain if variant == "plain" || variant == "normal" else fmt.tprintf("%s %s", variant, plain)
}

// Which style the element has, out of the ones of its kind, and another name for it
@(private)
styleNameRow :: proc(editor: ^Editor, ctx: ^ui.Context, part: ^PartRef) {
    document: ^Document = editor.interpreter.document
    now: string = CallStyleName(&document.nodes[SelectionNode(editor)])
    names: []string = stylesFor(editor, document, ProcedureOf(&document.nodes[SelectionNode(editor)]).style)
    options: [dynamic]string = make([dynamic]string, 0, len(names) + 2, context.temp_allocator)
    append(&options, "none yet")
    append(&options, ..names)
    selected: int
    for name, i in options { if i > 0 && name == now { selected = i } }
    if now != "" && selected == 0 {         // of another package
        append(&options, now)
        selected = len(options) - 1
    }
    // the open list says which ones nothing uses, and can take them away
    unused: []string
    values: []string = make([]string, len(options), context.temp_allocator)
    copy(values, options[:])
    if ui.stateGet(ctx, ui.UiId(ctx, "##style_name")).open {
        unused = stylesUnused(editor, document, ProcedureOf(&document.nodes[SelectionNode(editor)]).style)
        for &option in options { if slice.contains(unused, option) { option = ui.UiFormat(ctx, "%s (unused)", option) } }
        if len(unused) > 0 { append(&options, ui.UiFormat(ctx, "Delete %s", counted(len(unused), "unused style"))) }
    }
    naming: ui.Id = ui.IdFromString(now) if now != "" else 0
    opened: bool
    if row(ctx, "Name") {
        if ui.UiDropdown(ctx, "##style_name", options[:], &selected, {ui.Grow(), {}}) {
            if selected >= len(values) { RequestStyleDelete(editor, strings.join(unused, " ", context.temp_allocator)) } else { RequestStyle(editor, values[selected] if selected > 0 else "") }
        }
        if ui.UiButton(ctx, "Rename...##style_rename", {}, now == "") {
            opened = editor.style_naming != naming
            editor.style_naming = naming if opened else 0
        }
        // over the row under it the tip would cover what is typed
        if editor.style_naming != naming || naming == 0 { ui.UiTooltip(ctx, "Another name for the style, everywhere it is used" if now != "" else "There is no style yet: a change of a value makes one") }
    }
    if naming == 0 || editor.style_naming != naming { return }
    if row(ctx, "New name") {
        id: ui.Id = ui.UiId(ctx, "##style_new_name")
        entry: ^TextEntry = entryOf(editor, id)
        if opened {
            entry.length = copy(entry.bytes[:], now)
            // all of it is selected: typing replaces it
            state: ^ui.WidgetState = ui.stateGet(ctx, id)
            state.anchor, state.cursor = 0, entry.length
            ui.UiFocus(ctx, id)
        }
        _, submitted := ui.UiTextField(ctx, "##style_new_name", entry.bytes[:], &entry.length, {ui.Grow(), {}})
        name: string = StyleNameOf(string(entry.bytes[:entry.length]))
        if (ui.UiButton(ctx, "Rename##style_as", {}, name == "") || submitted) && name != "" { RequestStyleRename(editor, name) }
        if name != "" { ui.UiTooltip(ctx, ui.UiFormat(ctx, "It will be %s", name)) }
    }
}

// What is edited: the parts of the widget, this element or all of its kind, and how many share the style
@(private)
styleHead :: proc(editor: ^Editor, ctx: ^ui.Context, node: ^Node, part: ^PartRef) {
    // the parts of a widget: also the ones that are not on the screen now
    paths: [dynamic]string = make([dynamic]string, context.temp_allocator)
    partPaths(type_info_of(part.widget_type), "", &paths)
    sectionOpen(editor, ctx, "Style")
    // the row is there before the style is: the first change of a value must not move the rows under the pointer
    if !editor.shared {
        if _, ours := styleGroup(editor); ours { styleNameRow(editor, ctx, part) } else if row(ctx, "Name") { if part.style_name != "" { ui.UiLabel(ctx, part.style_name) } else { ui.UiLabelDim(ctx, "none yet, a change makes one") } }
    }
    // a part of the layout of a widget is an element of its own here, and always one of all of them; a widget without a style of its own has only the one of all
    of_kind: bool = partOfKind(editor)
    only: bool = editor.shared_only
    if only { ui.UiLabelDim(ctx, ui.UiFormat(ctx, "Every %s has it: a change is one of all.", sharedTitle(part.shared)), .WORDS) }
    if len(paths) > 1 && !of_kind {
        if row(ctx, "Part") {
            selected: int
            for path, i in paths { if path == part.path { selected = i } }
            if ui.UiDropdown(ctx, "##part", paths[:], &selected, {ui.Grow(), {}}) {
                shared: bool = editor.shared
                SelectNode(editor, SelectionNode(editor), paths[selected])
                editor.shared = shared
            }
        }
    }
    if part.shared != "" && !only {
        if row(ctx, "Applies to") {
            choice: int = 1 if editor.shared else 0
            if ui.UiSegmented(ctx, "##target", {"This one" if len(editor.others) == 0 else "Selected", ui.UiFormat(ctx, "All: %s", sharedTitle(part.shared))}, &choice) { editor.shared = choice == 1 }
        }
    }
    if editor.shared { return }
    group, _ := styleGroup(editor)
    if len(group.nodes) > 1 && !group.same {
        selected: int           // as the head of the inspector counts them, without conditions
        for one in selectionAll(editor) { if editor.interpreter.document.nodes[one].call != nil { selected += 1 } }
        whom: string = ui.UiFormat(ctx, "all %d", selected) if len(group.nodes) == selected else ui.UiFormat(ctx, "%d of the %d", len(group.nodes), selected)
        if ui.UiButton(ctx, ui.UiFormat(ctx, "Use %s for %s##style_share", group.style_name, whom) if group.style_name != "" else ui.UiFormat(ctx, "One new style for %s##style_share", whom)) { RequestCommand(editor, .STYLE_SHARE) }
        ui.UiTooltip(ctx, "They look the same and are changed together from then on. A style that nothing uses any more is taken out")
    }
    if part.style_name != "" {
        uses: int
        for document in editor.project.documents { uses += StyleUses(document, part.style_name) }
        if uses > 1 {
            ui.UiLabelDim(ctx, ui.UiFormat(ctx, "%s is used by %d elements: they all change.", part.style_name, uses), .WORDS)
            // when all that have it are selected there is nothing to part them from
            if len(group.alike) < uses && ui.UiButton(ctx, "Make own style here" if len(group.alike) < 2 else ui.UiFormat(ctx, "Make own style for these %d##Make own style here", len(group.alike))) { RequestCommand(editor, .STYLE_OWN) }
        }
    }
}

@(private)
partPaths :: proc(info: ^runtime.Type_Info, prefix: string, paths: ^[dynamic]string) {
    if info.id == ui.BoxStyle || info.id == ui.TextStyle || info.id == ui.IconStyle {
        append(paths, prefix)
        return
    }
    structure, is_struct := reflect.type_info_base(info).variant.(^runtime.Type_Info_Struct)
    if !is_struct { return }
    for i in 0 ..< int(structure.field_count) { partPaths(structure.types[i], structure.names[i] if prefix == "" else fmt.tprintf("%s.%s", prefix, structure.names[i]), paths) }
}

// A number that is dragged in whole steps, or typed after a click. `typed_step`: what a typed one is rounded to when that is finer. What the pointer moved within a step is kept while it is held, else a slow drag would never get anywhere.
@(private)
numberDrag :: proc(editor: ^Editor, ctx: ^ui.Context, name: string, value: ^f32, speed: f32, least: f32, most: f32, format: string, width: f32, step: f32 = 1, typed_step: f32 = 0) -> bool {
    id: ui.Id = ui.UiId(ctx, name)
    if editor.number_typing == id {
        if ctx.focus == id { return numberType(editor, ctx, name, id, value, least, most, width, typed_step if typed_step > 0 else step) }
        numberTyped(editor, ctx)
    }
    mouse: f32 = ctx.input.mouse_position.x
    held: bool = ctx.active == id
    if held && abs(mouse - editor.number_press) > CLICK_MOST { editor.number_dragged = true }
    clicked: bool = held && ctx.input.mouse_released && !editor.number_dragged && ctx.hover == id
    raw: f32 = editor.number_raw if held else value^
    // what the source has, not what the pointer has within a step. A format with a percent sign cannot be made beforehand.
    shown: string = fmt.tprintf(format, value^) if strings.contains_rune(format, '%') && !strings.contains(format, "%%") else format
    changed: bool = ui.UiDrag(ctx, name, &raw, speed, least, most, shown, {ui.Fixed(width), {}})
    // pressed in this frame
    if !held && ctx.active == id {
        editor.number_held, editor.number_raw, editor.number_press, editor.number_dragged = id, value^, mouse, false
        editor.gesture = 0          // a step of its own, also when the last one was made here
    }
    if clicked {
        entry: ^TextEntry = entryOf(editor, id)
        entry.length = copy(entry.bytes[:], numberText(value^)) if typed_step > 0 else len(fmt.bprintf(entry.bytes[:], "%.0f" if step >= 1 else ("%.1f" if step >= 0.1 else "%.2f"), value^))
        state: ^ui.WidgetState = ui.stateGet(ctx, id)
        state.anchor, state.cursor = 0, entry.length            // all of it is selected: typing replaces it
        ctx.focus = id
        editor.number_typing, editor.number_typed = id, false
        return false
    }
    // a hand that trembles in a click changes nothing; the keyboard has no press
    if !changed || (held && !editor.number_dragged) { return false }
    editor.number_raw = raw
    return numberTake(value, raw, step)
}

CLICK_MOST :: 3             // pixels a press may move and still be a click

@(private)
entryOf :: proc(editor: ^Editor, id: ui.Id) -> ^TextEntry {
    if id not_in editor.fields { editor.fields[id] = new(TextEntry) }
    return editor.fields[id]
}

@(private)
numberType :: proc(editor: ^Editor, ctx: ^ui.Context, name: string, id: ui.Id, value: ^f32, least: f32, most: f32, width: f32, step: f32) -> bool {
    entry: ^TextEntry = entryOf(editor, id)
    changed, submitted := ui.UiTextField(ctx, name, entry.bytes[:], &entry.length, {ui.Fixed(width), {}})
    if submitted {
        editor.number_typing = 0
        ui.stateGet(ctx, id).editing = false            // the number has the focus again, and its arrows
    } else if ctx.focus != id {
        numberTyped(editor, ctx)
        return false
    }
    if !changed { return false }
    number, ok := strconv.parse_f32(strings.trim_space(string(entry.bytes[:entry.length])))
    if !ok || number != number || !numberTake(value, clamp(number, least, most), step) { return false }
    editor.number_typed = true
    return true
}

// The field was left: Escape takes back what was typed, a click elsewhere keeps it
@(private)
numberTyped :: proc(editor: ^Editor, ctx: ^ui.Context) {
    if editor.number_typed && editor.gesture != 0 && (.ESCAPE in ctx.input.keys || .CANCEL in ctx.input.actions) { RequestCommand(editor, .UNDO) }
    ui.stateGet(ctx, editor.number_typing).editing = false
    editor.number_typing = 0
}

// The number in whole steps. Never the zero below zero: its bytes are not zero, so it would be taken for a value that is set.
@(private)
numberTake :: proc(value: ^f32, wanted: f32, step: f32) -> bool {
    stepped: f32 = math.round(wanted / step) * step
    if stepped == 0 { stepped = 0 }
    if stepped == value^ { return false }
    value^ = stepped
    return true
}

// Is the element of a part a widget of its own, with the room the library gives one?
@(private)
partIsWidget :: proc(editor: ^Editor, part: ^PartRef) -> bool {
    if part.element == NODE_NONE { return widgetUnseen(part) }
    if editor.canvas.elements[part.element].is_text { return false }
    #partial switch kind := editor.canvas.elements[part.element].decl.draw.kind; kind {
    case .PART_BOX, .PANEL, .SEPARATOR, .MENU_BAR, .TEXT_FIELD, .TEXT_AREA: return false
    case: return editor.canvas.elements[part.element].decl.draw.part.owner != 0
    }
}

// The room of a box nobody gave one: what the canvas has, when the element itself says nothing (the shared style may be what is looked at)
@(private)
layoutUnset :: proc(editor: ^Editor, part: ^PartRef, field: string) -> ^ui.Layout {
    if part.element == NODE_NONE || editor.canvas.elements[part.element].is_text { return nil }
    decl: ^ui.Decl = &editor.canvas.elements[part.element].decl
    return nil if setIn({decl.draw.part.own, part.type}, field) else &decl.layout
}

// The number the canvas draws where nobody set one, and the field of the theme it is from
@(private)
numberDefault :: proc(editor: ^Editor, part: ^PartRef, field: string) -> (value: f32, from: string) {
    theme, metrics := partTheme(editor, part)
    switch field {
    case "size": return metrics.font_size, "metrics.font_size"
    case "line_height", "opacity": return 1, ""
    case "border_width": return theme.border_width, "theme.border_width"
    case "radius": return radiusShown(editor, part, 0)
    case "gap":
        if partIsWidget(editor, part) { return ui.WIDGET_GAP, "" }
        layout: ^ui.Layout = layoutUnset(editor, part, field)
        if layout == nil { return 0, "" }
        return layout.gap, "metrics.gap" if !layout.exact && layout.gap == metrics.gap else ""
    case "line_gap":
        // the one of the children
        if held, origin := PropertyRead(part, "gap"); origin != .DEFAULT { return held.(f32), "" }
        return numberDefault(editor, part, "gap")
    }
    return 0, ""
}

@(private)
paddingDefault :: proc(editor: ^Editor, part: ^PartRef) -> (padding: ui.Padding, from: string) {
    _, metrics := partTheme(editor, part)
    if partIsWidget(editor, part) { return {left = metrics.padding.x, right = metrics.padding.x}, "metrics.padding" }
    layout: ^ui.Layout = layoutUnset(editor, part, "padding")
    if layout == nil { return }
    return layout.padding, "metrics.gap" if !layout.exact && layout.padding != {} else ""
}

// The radius that is drawn for one that is not set or below zero (less than the one of the theme), and the field of the theme that decides
@(private)
radiusShown :: proc(editor: ^Editor, part: ^PartRef, radius: f32) -> (f32, string) {
    theme, _ := partTheme(editor, part)
    held, _ := PropertyRead(part, "corner")
    corner: ui.PartCorner = held.(ui.PartCorner) or_else .INHERIT
    rect: ui.Rect = editor.canvas.elements[part.element].rect if part.element != NODE_NONE else {0, 0, 1000, 1000}
    rounding: f32 = theme.panel_rounding if corner == .PANEL else theme.rounding
    biggest: f32 = theme.panel_max_radius if corner == .PANEL else theme.max_radius
    from: string = "theme.panel_max_radius" if corner == .PANEL else "theme.max_radius"
    // a small box is as round as `rounding` says, before the biggest radius counts
    if rounding < 1 && min(rect.z, rect.w) * 0.5 * rounding < biggest { from = "theme.panel_rounding" if corner == .PANEL else "theme.rounding" }
    return ui_default.ThemeRadius(theme, rect, corner, radius), from
}

@(private)
numberRow :: proc(editor: ^Editor, ctx: ^ui.Context, part: ^PartRef, label: string, field: string, speed: f32 = 0.25, least: f32 = 0, most: f32 = 1000, format: string = "%.0f", step: f32 = 1, help: string = "") {
    held, origin := PropertyRead(part, field)
    value: f32 = held.(f32) or_else 0
    from: string
    if origin == .DEFAULT {
        value, from = numberDefault(editor, part, field)
    }
    if row(ctx, label, help = help) {
        if numberDrag(editor, ctx, ui.UiFormat(ctx, "##%s", field), &value, speed, least, most, format, 90, step) { RequestProperty(editor, field, value) }
        originMark(editor, ctx, part, field, origin, from)
    }
}

// A choice of an enum. Its first value is INHERIT and is not offered: the reset is that.
@(private)
choiceRow :: proc(editor: ^Editor, ctx: ^ui.Context, part: ^PartRef, label: string, field: string, segments: bool = true, help: string = "") {
    held, origin := PropertyRead(part, field)
    names: []string = reflect.enum_field_names(held.id)
    number, _ := reflect.as_i64(held)
    selected: int = int(number) - 1
    // what a box does when nobody says it
    if selected < 0 && (field == "align_x" || field == "align_y" || field == "place" || field == "spread" || field == "wrap" || field == "align_lines" || field == "stretch" || field == "align_self") { selected = 0 }
    // the call of a text may say it where the style does not
    if origin == .DEFAULT && part.type == ui.TextStyle && field == "wrap" && part.element != NODE_NONE {
        #partial switch editor.canvas.elements[part.element].text.config.wrap {
        case .WORDS: selected = int(ui.PartTextWrap.WORDS) - 1
        case .TRUNCATE: selected = int(ui.PartTextWrap.DOTS) - 1
        }
    }
    labels: []string = make([]string, len(names) - 1, context.temp_allocator)
    // an icon has a size: nothing stretches it
    if field == "align_self" && part.type == ui.IconStyle { labels = labels[:len(labels) - 1] }
    for &shown, i in labels { shown = readable(strings.to_lower(names[i + 1], context.temp_allocator)) }
    if row(ctx, label, help = help) {
        id: string = ui.UiFormat(ctx, "##%s", field)
        changed: bool = ui.UiSegmented(ctx, id, labels, &selected) if segments else ui.UiDropdown(ctx, id, labels, &selected, {ui.Fixed(130), {}})
        if changed {
            value: u8 = u8(selected + 1)
            RequestProperty(editor, field, any{&value, held.id})
        }
        originMark(editor, ctx, part, field, origin)
    }
}

// A color: a role of the theme, or one of its own with the picker under the row
@(private)
paintRow :: proc(editor: ^Editor, ctx: ^ui.Context, part: ^PartRef, label: string, field: string) {
    held, origin := PropertyRead(part, field)
    paint: ui.Paint = held.(ui.Paint) or_else {}
    names: []string = reflect.enum_field_names(ui.Role)
    options: []string = make([]string, len(names) + 1, context.temp_allocator)
    for name, i in names { options[i] = readable(strings.to_lower(name, context.temp_allocator)) }
    options[0] = "Inherited"
    options[len(names)] = "Own color"
    own: bool = paint.role == .INHERIT && paint.color != {}
    selected: int = len(names) if own else int(paint.role)
    from: string
    if origin == .DEFAULT {
        // what is drawn without a paint
        if field == "ink" { selected, from = int(ui.Role.TEXT), ROLE_PATHS[.TEXT] }
        if field == "states.FOCUS.border" && partIsWidget(editor, part) { selected, from = int(ui.Role.FOCUS), ROLE_PATHS[.FOCUS] }
    }
    if row(ctx, label) {
        if ui.UiDropdown(ctx, ui.UiFormat(ctx, "##%s", field), options, &selected, {ui.Fixed(130), {}}) {
            switch selected {
            case 0: if origin == .OWN { RequestReset(editor, field) }
            case len(names): RequestProperty(editor, field, ui.Paint{color = {128, 128, 128, 255}})
            case: RequestProperty(editor, field, ui.Paint{role = ui.Role(selected)})
            }
        }
        // the color of the role is one of the theme: from here to there
        if selected > int(ui.Role.NONE) && selected < len(names) {
            theme, _ := partTheme(editor, part)
            role: ui.Role = ui.Role(selected)
            if swatch(ctx, ui.UiFormat(ctx, "##color_%s", field), ui_default.RoleColor(theme, role), 28) { themeShowGiving(editor, ROLE_PATHS[role]) }
            ui.UiTooltip(ctx, ui.UiFormat(ctx, "%s of the theme. Click to change the color there", roleTitle(role)))
        }
        originMark(editor, ctx, part, field, origin, from)
    }
    if own && origin == .OWN {
        if color, changed := colorPicker(ctx, ui.UiFormat(ctx, "##picker_%s", field), paint.color); changed { RequestProperty(editor, field, ui.Paint{color = color}) }
    }
}

@(private, rodata)
SIDE_NAMES := [ui.PartEdge]string{.LEFT = "Left", .RIGHT = "Right", .TOP = "Top", .BOTTOM = "Bottom"}

// The color of each side of the border as it is drawn. A click opens the row of that side.
@(private)
sideColorRows :: proc(editor: ^Editor, ctx: ^ui.Context, part: ^PartRef) {
    theme, _ := partTheme(editor, part)
    all, _ := PropertyRead(part, "border")
    fields: [ui.PartEdge]string = {.LEFT = SIDE_COLORS + "left", .RIGHT = SIDE_COLORS + "right", .TOP = SIDE_COLORS + "top", .BOTTOM = SIDE_COLORS + "bottom"}
    if row(ctx, "  sides", help = HELP_BORDER_COLORS) {
        for side, i in AUTO_SIDES {
            held, origin := PropertyRead(part, fields[side])
            paint: ui.Paint = (held.(ui.Paint) or_else {}) if origin != .DEFAULT else (all.(ui.Paint) or_else {})
            color: ui.Color = paint.color if paint.role == .INHERIT else ui_default.RoleColor(theme, paint.role)
            if swatch(ctx, ui.UiFormat(ctx, "##border_side%d", i), color, 42) { editor.border_side = i + 1 if editor.border_side != i + 1 else 0 }
            ui.UiTooltip(ctx, SIDE_NAMES[side])
        }
    }
    if editor.border_side > 0 {
        side: ui.PartEdge = AUTO_SIDES[editor.border_side - 1]
        paintRow(editor, ctx, part, ui.UiFormat(ctx, "  %s", SIDE_NAMES[side]), fields[side])
    }
}

@(private)
colorPicker :: proc(ctx: ^ui.Context, name: string, color: ui.Color) -> (ui.Color, bool) {
    rgb: [3]f32 = {f32(color.r), f32(color.g), f32(color.b)} / 255
    alpha: f32 = f32(color.a) / 255
    if !ui_color.UiColorPicker(ctx, name, &rgb, &alpha, 150) { return color, false }
    // all zero is a color that is not set
    return {u8(rgb.r * 255 + 0.5), u8(rgb.g * 255 + 0.5), u8(rgb.b * 255 + 0.5), max(u8(alpha * 255 + 0.5), 1)}, true
}

SIZE_LABELS := [?]string{"Fit", "Grow", "Percent", "Fixed"}

// How wide or high a box is: its rule, and the numbers of that rule
@(private)
sizeRow :: proc(editor: ^Editor, ctx: ^ui.Context, part: ^PartRef, label: string, field: string) {
    held, origin := PropertyRead(part, field)
    axis: ui.SizingAxis = held.(ui.SizingAxis) or_else {}
    if origin == .DEFAULT && !partIsWidget(editor, part) {
        // the rule the canvas has: a line grows without being told
        if layout := layoutUnset(editor, part, field); layout != nil {
            axis = layout.size.width if field == "width" else layout.size.height
            if axis.max == ui.INFINITE { axis.max = 0 }
        }
    }
    id: string = ui.UiFormat(ctx, "##%s", field)
    if row(ctx, label) {
        measured, seen := selectionRect(editor)
        if !seen { measured = {0, 0, 120, 32} }         // a start for a fixed size, when there is none to take over
        if sizeControls(editor, ctx, id, &axis, measured.z if field == "width" else measured.w, SIZE_LABELS[:]) { RequestProperty(editor, field, axis) }
        from: string
        if origin == .DEFAULT && part.element != NODE_NONE && partIsWidget(editor, part) {
            _, metrics := partTheme(editor, part)
            rect: ui.Rect = editor.canvas.elements[part.element].rect
            if field == "height" && rect.w == metrics.control_height { from = "metrics.control_height" }
            if field == "width" && rect.z == metrics.control_width { from = "metrics.control_width" }
        }
        originMark(editor, ctx, part, field, origin, from)
    }
    if (axis.kind == .FIT || axis.kind == .GROW) && origin == .OWN {
        if row(ctx, "  least, most") {
            if sizeLimits(editor, ctx, id, &axis) { RequestProperty(editor, field, axis) }
        }
    }
}

// The rule of one side of a box, and the number of that rule. `pixels`: how big it is now, what a fixed one starts with.
@(private)
sizeControls :: proc(editor: ^Editor, ctx: ^ui.Context, id: string, axis: ^ui.SizingAxis, pixels: f32, labels: []string) -> (changed: bool) {
    kinds: [4]ui.SizingKind = {.FIT, .GROW, .PERCENT, .FIXED}
    selected: int
    for kind, i in kinds { if kind == axis.kind { selected = i } }
    if ui.UiDropdown(ctx, id, labels, &selected, {ui.Fixed(82), {}}) {
        switch kinds[selected] {
        case .FIT: axis^ = ui.Fit()
        case .GROW: axis^ = ui.Grow()
        case .PERCENT: axis^ = ui.Percent(0.5)
        case .FIXED: axis^ = ui.Fixed(max(math.round(pixels), 1))
        }
        changed = true
    }
    #partial switch axis.kind {
    case .FIXED:
        wanted: f32 = axis.min
        if numberDrag(editor, ctx, ui.UiFormat(ctx, "%s_pixels", id), &wanted, 0.5, 0, 4000, "%.0f", 64) {
            axis^ = ui.Fixed(wanted)
            changed = true
        }
    case .PERCENT:
        share: f32 = axis.percent * 100
        if numberDrag(editor, ctx, ui.UiFormat(ctx, "%s_percent", id), &share, 0.25, 0, 100, "%.0f %%", 64) {
            axis^ = ui.Percent(share / 100)
            changed = true
        }
    }
    return
}

@(private)
sizeLimits :: proc(editor: ^Editor, ctx: ^ui.Context, id: string, axis: ^ui.SizingAxis) -> bool {
    least, most: f32 = axis.min, axis.max
    a: bool = numberDrag(editor, ctx, ui.UiFormat(ctx, "%s_least", id), &least, 0.5, 0, 4000, "%.0f", 64)
    b: bool = numberDrag(editor, ctx, ui.UiFormat(ctx, "%s_most", id), &most, 0.5, 0, 4000, "%.0f", 64)
    if a || b { axis^ = ui.Fit(least, most) if axis.kind == .FIT else ui.Grow(least, most) }
    return a || b
}

// ------------------------------------------------------------------------------------------------------------------------
// The sections of a box

// Only what does something is offered: a line and a text field have no children, and the shared style of a panel only says how it is drawn
@(private)
boxSections :: proc(editor: ^Editor, ctx: ^ui.Context, part: ^PartRef, node: ^Node) {
    kind: ui.StyleKind = partKind(editor, part)
    if !(editor.shared && (kind == .PANEL || kind == .MENU_BAR)) { layoutSections(editor, ctx, part, node, kind == .SEPARATOR || kind == .TEXT_FIELD || kind == .TEXT_AREA) }

    sectionOpen(editor, ctx, "Paint")
    line: bool = kind == .SEPARATOR             // nothing happens to it
    if !line { ui.UiDropdown(ctx, "##state", STATE_LABELS[:], &editor.state_shown, {ui.Grow(), {}}) }
    if editor.state_shown == 0 || line {
        paintRow(editor, ctx, part, "Fill", "fill")
        paintRow(editor, ctx, part, "Border", "border")
        sideColorRows(editor, ctx, part)
        if !line { paintRow(editor, ctx, part, "Wash", "wash") }
        fourRows(editor, ctx, part, "Border width", "border_width", "  l, r, t, b", HELP_BORDER_SIDES, 0.05, 20, "%.1f", 0.5)
        fourRows(editor, ctx, part, "Radius", "radius", "  corners", HELP_CORNERS, 0.25, 200, "%.0f", 1)
        choiceRow(editor, ctx, part, "Corner", "corner")
        numberRow(editor, ctx, part, "Shadow", "shadow", 0.01, 0, 4, "%.2f", 0.05)
        // the shared style of these only says how the box is drawn, not what is in it
        if !(editor.shared && (kind == .PANEL || kind == .MENU_BAR)) { numberRow(editor, ctx, part, "Opacity", "opacity", 0.005, 0, 1, "%.2f", 0.05, HELP_OPACITY) }
        if !line { choiceRow(editor, ctx, part, "Focus ring", "ring") }
    } else {
        state: string = reflect.enum_string(ui.PartState(editor.state_shown - 1))
        paintRow(editor, ctx, part, "Fill", fmt.tprintf("states.%s.fill", state))
        paintRow(editor, ctx, part, "Border", fmt.tprintf("states.%s.border", state))
        paintRow(editor, ctx, part, "Wash", fmt.tprintf("states.%s.wash", state))
    }
}

@(private)
layoutSections :: proc(editor: ^Editor, ctx: ^ui.Context, part: ^PartRef, node: ^Node, alone: bool) {
    sectionOpen(editor, ctx, "Layout")
    if alone {
        sidesRows(editor, ctx, part, "Margin", "margin", -200, HELP_MARGIN)
    } else {
        directionRows(editor, ctx, part, node)
        if gapShown(part, node) { numberRow(editor, ctx, part, "Gap", "gap", help = "The free room between two children") }
        wrap, _ := PropertyRead(part, "wrap")
        if _, origin := PropertyRead(part, "line_gap"); origin == .OWN || (wrap.(ui.PartWrap) == .YES && gapShown(part, node)) { numberRow(editor, ctx, part, "Line gap", "line_gap", help = HELP_LINE_GAP) }
        if _, origin := PropertyRead(part, "align_lines"); origin == .OWN || (wrap.(ui.PartWrap) == .YES && gapShown(part, node)) { choiceRow(editor, ctx, part, "Align lines", "align_lines", false, HELP_ALIGN_LINES) }
        sidesRows(editor, ctx, part, "Padding", "padding", 0, "The free room between the edge of the box and what is in it")
        sidesRows(editor, ctx, part, "Margin", "margin", -200, HELP_MARGIN)
    }

    sectionOpen(editor, ctx, "Size")
    sizeRow(editor, ctx, part, "Width", "width")
    sizeRow(editor, ctx, part, "Height", "height")
    selfRow(editor, ctx, part)
    choiceRow(editor, ctx, part, "Place", "place")
    if held, _ := PropertyRead(part, "place"); held.(ui.PartPlace) == .OVER { choiceRow(editor, ctx, part, "Anchor", "anchor", false) }
}

// The gap is about the children of a container. A widget has none here: the room between its picture and its text is the gap of the box in its own layout ("Made by"), and the box of a
// section that opens or of a menu is its title. One that the source sets anyway is shown, so that it can be taken away.
@(private)
gapShown :: proc(part: ^PartRef, node: ^Node) -> bool {
    if holdsChildren(part, node) { return true }
    _, origin := PropertyRead(part, "gap")
    return origin == .OWN
}

@(private)
holdsChildren :: proc(part: ^PartRef, node: ^Node) -> bool { return node.kind == .CONTAINER && (part.path == "" || node.procedure == "UiWidget") }

HELP_SPREAD :: "Where the room goes that the children leave along the direction: after them, or between them (justify-content of CSS)"
HELP_SELF :: "Where this one sits across the direction of its container, whatever the container says (align-self of CSS). Start is the left in a column and the top in a row"
HELP_STRETCH :: "The children without a size of their own take all the room across the direction (align-items: stretch of CSS)"
HELP_WRAP :: "A child that has no room left starts a new line (flex-wrap of CSS). In a column the lines stand side by side: it needs a height, or a greatest one"
HELP_ALIGN_LINES :: "Where the lines are when they leave room in the container (align-content of CSS). Stretch: they share it"
HELP_LINE_GAP :: "The free room between two lines when it wraps (row-gap of CSS, in a column column-gap). Not set it is the gap"
HELP_AUTO :: "These sides of the margin take the room that is left in the container (margin: auto of CSS): left and right put it in the middle, left alone at the right end"
HELP_TEXT_WRAP :: "A text without the room for it: goes on, breaks between words, or is one line that ends in dots"
HELP_LINE_HEIGHT :: "From one line to the next, in sizes of the text (line-height of CSS)"
HELP_LETTER_SPACING :: "Pixels between the letters, below zero they move together (letter-spacing of CSS)"
HELP_BORDER_SIDES :: "The width of the border at the left, at the right, at the top and at the bottom (border-width of CSS). 0: none there"
HELP_BORDER_COLORS :: "The color of the border at the left, at the right, at the top and at the bottom (border-color of CSS). Click one to change it; without a color of its own a side has the one of the border"
HELP_CORNERS :: "The radius of the corners: left top, right top, right bottom, left bottom (border-radius of CSS)"
HELP_OPACITY :: "Of the box with everything in it: 1 as it is, 0 not seen (opacity of CSS)"
HELP_MARGIN :: "The free room around it, outside of its background and border. Below zero it is pulled over its neighbor"

// Does a property about the children of a box do something? To spread one child is to align it. One that the source sets anyway is shown, so that it can be taken away.
@(private)
childrenProperty :: proc(part: ^PartRef, field: string, children: BoxChildren) -> bool {
    if _, origin := PropertyRead(part, field); origin == .OWN { return true }
    flow, _ := PropertyRead(part, "direction")
    horizontal: bool = flow.(ui.PartFlow) == .HORIZONTAL
    switch field {
    case "align_x": return children.place_x && !(horizontal && children.auto_x)
    case "align_y": return children.place_y && !(!horizontal && children.auto_y)
    case "direction": return children.count > 1
    case "spread": return children.count > 1 && !(children.auto_x if horizontal else children.auto_y)
    }
    return false
}

@(private)
directionRows :: proc(editor: ^Editor, ctx: ^ui.Context, part: ^PartRef, node: ^Node) {
    children: BoxChildren = PartChildren(&editor.interpreter, &editor.canvas_style.parts, part, editor.shared)
    flow, flow_origin := PropertyRead(part, "direction")
    horizontal: bool = flow.(ui.PartFlow) == .HORIZONTAL
    if childrenProperty(part, "direction", children) {
        if row(ctx, "Direction") {
            // a box without a direction is a column
            choice: int = 0 if horizontal else 1
            if ui.UiSegmented(ctx, "##direction", {"Horizontal", "Vertical"}, &choice) { RequestProperty(editor, "direction", ui.PartFlow.HORIZONTAL if choice == 0 else ui.PartFlow.VERTICAL) }
            originMark(editor, ctx, part, "direction", flow_origin)
        }
    }
    held, _ := PropertyRead(part, "spread")
    spread: bool = held.(ui.PartSpread) > .TOGETHER
    align_x, align_y: bool = childrenProperty(part, "align_x", children), childrenProperty(part, "align_y", children)
    // children that are spread have no alignment along the direction
    if !spread && align_x && align_y { alignmentGrid(editor, ctx, part) }
    if align_x && (!spread || !horizontal) { choiceRow(editor, ctx, part, "Align X", "align_x") }
    if align_y && (!spread || horizontal) { choiceRow(editor, ctx, part, "Align Y", "align_y") }
    if _, origin := PropertyRead(part, "stretch"); origin == .OWN || holdsChildren(part, node) { choiceRow(editor, ctx, part, "Stretch", "stretch", help = HELP_STRETCH) }
    if childrenProperty(part, "spread", children) { choiceRow(editor, ctx, part, "Spread", "spread", false, HELP_SPREAD) }
    if _, origin := PropertyRead(part, "wrap"); origin == .OWN || children.count > 1 { choiceRow(editor, ctx, part, "Wrap", "wrap", help = HELP_WRAP) }
}

// Where the element sits across the direction of its container. What lies over its container has a place of its own there.
@(private)
selfRow :: proc(editor: ^Editor, ctx: ^ui.Context, part: ^PartRef) {
    if part.type == ui.BoxStyle {
        if place, _ := PropertyRead(part, "place"); place.(ui.PartPlace) == .OVER { return }
    }
    choiceRow(editor, ctx, part, "Align self", "align_self", false, HELP_SELF)
}

// Three by three places: both alignments with one click. The arrow in the middle of the head says which way the children go.
@(private)
alignmentGrid :: proc(editor: ^Editor, ctx: ^ui.Context, part: ^PartRef) {
    held_x, _ := PropertyRead(part, "align_x")
    held_y, _ := PropertyRead(part, "align_y")
    x, y: int = max(int(held_x.(ui.PartAlignX)) - 1, 0), max(int(held_y.(ui.PartAlignY)) - 1, 0)
    if row(ctx, "Alignment") {
        ui.ElementOpen(ctx, {id = ui.UiId(ctx, "##alignment"), layout = {direction = .TOP_TO_BOTTOM, gap = 2, exact = true}})
        for line in 0 ..< 3 {
            ui.ElementOpen(ctx, {layout = {direction = .LEFT_TO_RIGHT, gap = 2, exact = true}})
            for column in 0 ..< 3 {
                chosen: bool = column == x && line == y
                if ui.UiButton(ctx, ui.UiFormat(ctx, "##align%d%d", column, line), {ui.Fixed(26), ui.Fixed(20)}, style = &CELL_ON if chosen else &CELL) && !chosen {
                    // two properties, one step: the second waits in the request
                    editor.edit = {kind = .PROPERTY, field = "align_both", type = typeid_of([2]u8)}
                    editor.edit.bytes[0], editor.edit.bytes[1] = u8(column + 1), u8(line + 1)
                }
            }
            ui.ElementClose(ctx)
        }
        ui.ElementClose(ctx)
    }
}

// The four sides as they are shown: a padding nobody set is the one the canvas has
@(private)
sidesShown :: proc(editor: ^Editor, part: ^PartRef, field: string) -> (sides: ui.Padding, origin: Origin, from: string) {
    held: any
    held, origin = PropertyRead(part, field)
    sides = held.(ui.Padding) or_else {}
    if origin == .DEFAULT && field == "padding" { sides, from = paddingDefault(editor, part) }
    return
}

// The widths of the border or the corners, as they are drawn. `held`: which of the two fields they are in.
@(private)
fourShown :: proc(editor: ^Editor, part: ^PartRef, field: string) -> (values: [4]f32, held: string, origin: Origin, from: string) {
    values, held, origin = PropertyReadFour(part, field)
    if origin == .DEFAULT {
        number: f32
        number, from = numberDefault(editor, part, field)
        values = {number, number, number, number}
    } else if field == "radius" {
        // below zero is less than the theme: shown as what is drawn, and a round end as the half of the box it is
        for &value in values {
            if value < 0 { value, _ = radiusShown(editor, part, value) }
            if origin == .SHARED && part.element != NODE_NONE {
                rect: ui.Rect = editor.canvas.elements[part.element].rect
                value = min(value, min(rect.z, rect.w) * 0.5)
            }
        }
    }
    return
}

@(private)
sidesRows :: proc(editor: ^Editor, ctx: ^ui.Context, part: ^PartRef, label: string, field: string, least: f32, help: string) {
    sides, origin, from := sidesShown(editor, part, field)
    if row(ctx, label, help = help) {
        all: f32 = sides.left
        if numberDrag(editor, ctx, ui.UiFormat(ctx, "##%s_all", field), &all, 0.25, least, 200, "%.0f" if sides == ui.PaddingAll(all) else "mixed", 90) { RequestProperty(editor, field, ui.PaddingAll(all)) }
        originMark(editor, ctx, part, field, origin, from)
    }
    if row(ctx, "  l, r, t, b") {
        changed: int
        for side, i in ([4]^f32{&sides.left, &sides.right, &sides.top, &sides.bottom}) {
            if numberDrag(editor, ctx, ui.UiFormat(ctx, "##%s%d", field, i), side, 0.25, least, 200, "%.0f", 42) { changed = i + 1 }
        }
        if changed > 0 {
            RequestProperty(editor, field, sides)
            editor.edit.side = changed
        }
    }
    if field == "margin" { autoRow(editor, ctx, part) }
}

// A number for all sides (or corners) of the box, and one for each of them under it. Four that are the same are written as one.
@(private)
fourRows :: proc(editor: ^Editor, ctx: ^ui.Context, part: ^PartRef, label: string, field: string, each_label: string, help: string, speed: f32, most: f32, format: string, step: f32) {
    values, held, origin, from := fourShown(editor, part, field)
    if row(ctx, label) {
        all: f32 = values[0]
        if numberDrag(editor, ctx, ui.UiFormat(ctx, "##%s", field), &all, speed, 0, most, format if values == all else "mixed", 90, step) { RequestProperty(editor, field, all) }
        originMark(editor, ctx, part, held, origin, from)
    }
    if row(ctx, each_label, help = help) {
        changed: int
        for &value, i in values {
            if numberDrag(editor, ctx, ui.UiFormat(ctx, "##%s%d", field, i), &value, speed, 0, most, format, 42, step) { changed = i + 1 }
        }
        if changed > 0 {
            if values == values[0] {
                RequestProperty(editor, field, values[0])
            } else if field == "radius" {
                RequestProperty(editor, "radii", ui.PartCorners{values[0], values[1], values[2], values[3]})
            } else {
                RequestProperty(editor, "border_widths", ui.Padding{values[0], values[1], values[2], values[3]})
            }
            editor.edit.side = changed
        }
    }
}

@(private, rodata)
AUTO_SIDES := [4]ui.PartEdge{.LEFT, .RIGHT, .TOP, .BOTTOM}

// Which sides of the margin are `auto`, each under its number
@(private)
autoRow :: proc(editor: ^Editor, ctx: ^ui.Context, part: ^PartRef) {
    held, origin := PropertyRead(part, "auto_margin")
    edges: ui.PartEdges = held.(ui.PartEdges) or_else {}
    // what lies over its container has a place of its own there
    if part.type == ui.BoxStyle && origin != .OWN {
        if place, _ := PropertyRead(part, "place"); place.(ui.PartPlace) == .OVER { return }
    }
    if row(ctx, "  auto", help = HELP_AUTO) {
        names: [4]string = {"l", "r", "t", "b"}
        for side, i in AUTO_SIDES {
            if !ui.UiButton(ctx, ui.UiFormat(ctx, "%s##auto%d", names[i], i), {ui.Fixed(42), ui.Fixed(20)}, style = &CELL_ON if side in edges else &CELL) { continue }
            edges ~= {side}
            // none is what it is without a word, unless all of its kind have some
            above: PartRef = part^
            above.own = nil
            given, _ := PropertyRead(&above, "auto_margin")
            if edges == {} && given.(ui.PartEdges) == {} { RequestReset(editor, "auto_margin") } else { RequestProperty(editor, "auto_margin", edges) }
            editor.edit.side = i + 1
        }
        originMark(editor, ctx, part, "auto_margin", origin)
    }
}

@(private)
textSection :: proc(editor: ^Editor, ctx: ^ui.Context, part: ^PartRef) {
    sectionOpen(editor, ctx, "Text")
    choiceRow(editor, ctx, part, "Face", "face", false)
    numberRow(editor, ctx, part, "Size", "size", 0.1, 1, 200)
    choiceRow(editor, ctx, part, "Align", "align")
    choiceRow(editor, ctx, part, "Wrap", "wrap", help = HELP_TEXT_WRAP)
    numberRow(editor, ctx, part, "Line height", "line_height", 0.01, 0.1, 10, "%.2f", 0.05, HELP_LINE_HEIGHT)
    numberRow(editor, ctx, part, "Spacing", "letter_spacing", 0.05, -50, 200, "%.1f", 0.5, HELP_LETTER_SPACING)
    sidesRows(editor, ctx, part, "Margin", "margin", -200, HELP_MARGIN)
    selfRow(editor, ctx, part)
    inkRows(editor, ctx, part)
}

@(private)
iconSection :: proc(editor: ^Editor, ctx: ^ui.Context, part: ^PartRef) {
    sectionOpen(editor, ctx, "Icon")
    numberRow(editor, ctx, part, "Size", "size", 0.1, 1, 200)
    sidesRows(editor, ctx, part, "Margin", "margin", -200, HELP_MARGIN)
    selfRow(editor, ctx, part)
    inkRows(editor, ctx, part)
}

@(private)
inkRows :: proc(editor: ^Editor, ctx: ^ui.Context, part: ^PartRef) {
    ui.UiDropdown(ctx, "##state", STATE_LABELS[:], &editor.state_shown, {ui.Grow(), {}})
    paintRow(editor, ctx, part, "Color", "ink" if editor.state_shown == 0 else fmt.tprintf("states.%s", reflect.enum_string(ui.PartState(editor.state_shown - 1))))
}
