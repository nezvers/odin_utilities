package ui_editor

// The layouts of the library's own widgets. The library has one for each kind (`ui.ButtonLayout`), and a program can put another one in its place for all widgets of the kind:
//
//     //ui:shared
//     SharedStyles :: proc(parts: ^ui.PartStyles) {
//         parts.layouts.button = ButtonLayout
//     }
//
// The editor never changes the library: it copies the function into the project, where it is a layout like any other. On the canvas the real widget runs and gives its state to the function of the
// source, so what a widget does and what is in its state is the library's, and only the layout is interpreted.

import ui ".."
import "core:fmt"
import "core:odin/ast"
import "core:reflect"
import "core:strings"

// The files of the library its widget layouts are in
@(private, rodata)
LIBRARY_SOURCES := [?]string{#load("../part_style.odin", string), #load("../part_widgets.odin", string)}

WidgetKind :: enum u8 { BUTTON, TOGGLE, RADIO, SLIDER, PROGRESS, ROW, DROPDOWN, TAB, COLLAPSING, MENU, MENU_ITEM, WINDOW_TITLE }

WidgetEntry :: struct {
    field: string,                  // of ui.WidgetLayouts
    state: typeid,
    library: string,                // the name of the function in the library
    title: string,                  // for the person: "every button"
    procedures: []string,           // the calls that make one
    install: proc(layouts: ^ui.WidgetLayouts),
    preview: proc(interpreter: ^Interpreter, ctx: ^ui.Context),
}

// The line of the shared proc that gives a kind its layout
WidgetLayoutUse :: struct {
    field: string,
    layout_name: string,
    span: Span,                     // the whole statement
    value: Span,
}

// What the interpreter runs for a kind in this frame, nil: the library's own
@(private)
Replacement :: struct {
    document: ^Document,
    layout: ^LayoutFunction,
}

WIDGETS := [WidgetKind]WidgetEntry{
    .BUTTON = {
        "button", ui.ButtonState, "ButtonLayout", "button", {"UiButton"}, proc(layouts: ^ui.WidgetLayouts) { layouts.button = replaced(.BUTTON, ui.ButtonState) },
        proc(interpreter: ^Interpreter, ctx: ^ui.Context) {
            icon: ui.Icon = .FOLDER if sample(interpreter, "button.icon", true) else .NONE
            ui.UiButton(ctx, "##preview", icon = icon, disabled = sample(interpreter, "button.disabled", false), text = sample(interpreter, "button.text", "Button"))
        },
    },
    .TOGGLE = {
        "toggle", ui.ToggleState, "ToggleLayout", "check box", {"UiToggle"}, proc(layouts: ^ui.WidgetLayouts) { layouts.toggle = replaced(.TOGGLE, ui.ToggleState) },
        proc(interpreter: ^Interpreter, ctx: ^ui.Context) {
            on: bool = sample(interpreter, "toggle.on", true)
            if ui.UiToggle(ctx, "##preview", &on, disabled = sample(interpreter, "toggle.disabled", false), text = sample(interpreter, "toggle.text", "Check box")) { StateSet(interpreter, "toggle.on", on) }
        },
    },
    .RADIO = {
        "radio", ui.RadioState, "RadioLayout", "radio button", {"UiRadio"}, proc(layouts: ^ui.WidgetLayouts) { layouts.radio = replaced(.RADIO, ui.RadioState) },
        proc(interpreter: ^Interpreter, ctx: ^ui.Context) {
            chosen: int = 0 if sample(interpreter, "radio.on", true) else 1
            if ui.UiRadio(ctx, "##preview", &chosen, 0, text = sample(interpreter, "radio.text", "Choice")) { StateSet(interpreter, "radio.on", true) }
        },
    },
    .SLIDER = {
        "slider", ui.SliderState, "SliderLayout", "slider", {"UiSlider"}, proc(layouts: ^ui.WidgetLayouts) { layouts.slider = replaced(.SLIDER, ui.SliderState) },
        proc(interpreter: ^Interpreter, ctx: ^ui.Context) {
            value: f32 = f32(sample(interpreter, "slider.value", f64(0.4)))
            if ui.UiSlider(ctx, "##preview", &value, disabled = sample(interpreter, "slider.disabled", false), text = sample(interpreter, "slider.text", "Slider")) { StateSet(interpreter, "slider.value", f64(value)) }
        },
    },
    .PROGRESS = {
        "progress", ui.ProgressState, "ProgressLayout", "progress bar", {"UiProgress"}, proc(layouts: ^ui.WidgetLayouts) { layouts.progress = replaced(.PROGRESS, ui.ProgressState) },
        proc(interpreter: ^Interpreter, ctx: ^ui.Context) {
            ui.UiProgress(ctx, ui.UiFormat(ctx, "%s##preview", sample(interpreter, "progress.text", "Progress")), f32(sample(interpreter, "progress.value", f64(0.4))))
        },
    },
    .ROW = {
        "row", ui.RowState, "RowLayout", "row of a list", {"UiSelectable"}, proc(layouts: ^ui.WidgetLayouts) { layouts.row = replaced(.ROW, ui.RowState) },
        proc(interpreter: ^Interpreter, ctx: ^ui.Context) {
            selected: bool = sample(interpreter, "row.selected", false)
            name: string = ui.UiFormat(ctx, "%s##preview", sample(interpreter, "row.text", "Row"))
            if ui.UiSelectable(ctx, name, selected, disabled = sample(interpreter, "row.disabled", false)) { StateSet(interpreter, "row.selected", !selected) }
        },
    },
    .DROPDOWN = {
        "dropdown", ui.DropdownState, "DropdownLayout", "dropdown", {"UiDropdown"}, proc(layouts: ^ui.WidgetLayouts) { layouts.dropdown = replaced(.DROPDOWN, ui.DropdownState) },
        proc(interpreter: ^Interpreter, ctx: ^ui.Context) {
            selected: int = int(sample(interpreter, "dropdown.selected", f64(0)))
            if ui.UiDropdown(ctx, "##preview", PREVIEW_OPTIONS[:], &selected, disabled = sample(interpreter, "dropdown.disabled", false)) { StateSet(interpreter, "dropdown.selected", f64(selected)) }
        },
    },
    .TAB = {
        "tab", ui.TabState, "TabLayout", "tab", {"UiTabBar"}, proc(layouts: ^ui.WidgetLayouts) { layouts.tab = replaced(.TAB, ui.TabState) },
        proc(interpreter: ^Interpreter, ctx: ^ui.Context) {
            selected: int = int(sample(interpreter, "tab.selected", f64(0)))
            if ui.UiTabBar(ctx, "##preview", PREVIEW_OPTIONS[:], &selected) { StateSet(interpreter, "tab.selected", f64(selected)) }
        },
    },
    .COLLAPSING = {
        "collapsing", ui.CollapsingState, "CollapsingLayout", "section header", {"UiCollapsing"}, proc(layouts: ^ui.WidgetLayouts) { layouts.collapsing = replaced(.COLLAPSING, ui.CollapsingState) },
        proc(interpreter: ^Interpreter, ctx: ^ui.Context) {
            name: string = ui.UiFormat(ctx, "%s##preview", sample(interpreter, "collapsing.text", "Section"))
            open: bool = sample(interpreter, "collapsing.open", true)
            tree: bool = sample(interpreter, "collapsing.tree", false)
            // the widget keeps whether it is open: the sample is what counts, and follows a click
            state: ^ui.WidgetState = ui.stateGet(ctx, ui.UiId(ctx, name))
            state.open = open
            if ui.UiCollapsing(ctx, name, open, tree) { ui.UiLabelDim(ctx, "What is in the section") }
            if state.open != open { StateSet(interpreter, "collapsing.open", state.open) }
        },
    },
    .MENU = {
        "menu", ui.MenuState, "MenuLayout", "menu title", {"UiMenu"}, proc(layouts: ^ui.WidgetLayouts) { layouts.menu = replaced(.MENU, ui.MenuState) },
        proc(interpreter: ^Interpreter, ctx: ^ui.Context) {
            text: string = sample(interpreter, "menu.text", "Menu")
            enabled: bool = !sample(interpreter, "menu.disabled", false)
            if !sample(interpreter, "menu.opens_beside", false) {
                if ui.UiMenuBar(ctx) {
                    if ui.UiMenu(ctx, ui.UiFormat(ctx, "%s##preview", text), enabled) { ui.UiMenuItem(ctx, "Entry") }
                }
                return
            }
            // the entry of a menu that opens another one is only in a menu that is open: its state is made here
            metrics: ^ui.Metrics = &ctx.style.metrics
            shared: ^ui.MenuStyle = &ctx.style.parts.submenu
            state: ui.MenuState = {
                widget = {id = ui.UiId(ctx, "##preview"), kind = .MENU, name = text, fallback = {ui.Fixed(metrics.control_width), ui.Fixed(metrics.control_height * 0.9)}, disabled = !enabled, actual = 1},
                text = text, opens_beside = true, box = {base = &shared.box}, end = {base = &shared.end}, label = {base = &shared.label}, arrow = {base = &shared.arrow},
            }
            (ctx.style.parts.layouts.menu if ctx.style.parts.layouts.menu != nil else ui.MenuLayout)(ctx, &state)
        },
    },
    .MENU_ITEM = {
        "menu_item", ui.MenuItemState, "MenuItemLayout", "menu entry", {"UiMenuItem"}, proc(layouts: ^ui.WidgetLayouts) { layouts.menu_item = replaced(.MENU_ITEM, ui.MenuItemState) },
        proc(interpreter: ^Interpreter, ctx: ^ui.Context) {
            metrics: ^ui.Metrics = &ctx.style.metrics
            shared: ^ui.MenuItemStyle = &ctx.style.parts.menu_item
            text, shortcut: string = sample(interpreter, "menu_item.text", "Entry"), sample(interpreter, "menu_item.shortcut", "Ctrl+E")
            checked: bool = sample(interpreter, "menu_item.checked", true)
            state: ui.MenuItemState = {
                widget = {
                    id = ui.UiId(ctx, "##preview"), kind = .MENU_ITEM, name = text, text = shortcut, disabled = sample(interpreter, "menu_item.disabled", false), flags = {.ON} if checked else {},
                    fallback = {ui.Fixed(metrics.control_width), ui.Fixed(metrics.control_height * 0.9)},
                },
                text = text, shortcut_text = shortcut, checked = checked, box = {base = &shared.box}, slot = {base = &shared.slot}, end = {base = &shared.end},
                check = {base = &shared.check}, label = {base = &shared.label}, shortcut = {base = &shared.shortcut},
            }
            (ctx.style.parts.layouts.menu_item if ctx.style.parts.layouts.menu_item != nil else ui.MenuItemLayout)(ctx, &state)
        },
    },
    .WINDOW_TITLE = {
        "window_title", ui.WindowTitleState, "WindowTitleLayout", "title of a window", {}, proc(layouts: ^ui.WidgetLayouts) { layouts.window_title = replaced(.WINDOW_TITLE, ui.WindowTitleState) },
        proc(interpreter: ^Interpreter, ctx: ^ui.Context) {
            shared: ^ui.WindowTitleStyle = &ctx.style.parts.window_title
            text: string = sample(interpreter, "window_title.text", "Window")
            focused: bool = sample(interpreter, "window_title.focused", true)
            state: ui.WindowTitleState = {
                widget = {
                    id = ui.UiId(ctx, "##preview"), kind = .WINDOW_TITLE, name = text, fallback = {ui.Fixed(ctx.style.metrics.control_width * 1.5), ui.Fixed(ctx.style.metrics.control_height)},
                    flags = {.FOCUSED} if focused else {},
                },
                text = text, box = {base = &shared.box}, label = {base = &shared.label},
            }
            (ctx.style.parts.layouts.window_title if ctx.style.parts.layouts.window_title != nil else ui.WindowTitleLayout)(ctx, &state)
        },
    },
}

@(private, rodata)
PREVIEW_OPTIONS := [?]string{"First", "Second", "Third"}

// A sample value of a preview. It is made when it is asked for first, so the list of samples has it.
@(private)
sample :: proc(interpreter: ^Interpreter, path: string, first: $T) -> T {
    if value, held := interpreter.state[path].(T); held { return value }
    StateSet(interpreter, path, first)
    return first
}

// ------------------------------------------------------------------------------------------------------------------------
// Which layout is what

// The kind of widget a layout function is for, by the type of its state: `s: ^ui.ButtonState`
WidgetKindOf :: proc(layout: ^LayoutFunction) -> (kind: WidgetKind, ok: bool) {
    if layout == nil || !layout.state_library { return }
    for entry, candidate in WIDGETS {
        if fmt.tprint(entry.state) == layout.state_type { return candidate, true }
    }
    return
}

// The kind a call makes: "UiButton"
WidgetKindMade :: proc(procedure: string) -> (kind: WidgetKind, ok: bool) {
    for entry, candidate in WIDGETS {
        for name in entry.procedures { if name == procedure { return candidate, true } }
    }
    return
}

// The line of the project that gives a kind its layout, nil when it has the one of the library
WidgetLayoutFind :: proc(project: ^Project, kind: WidgetKind) -> (document: ^Document, use: ^WidgetLayoutUse) {
    for candidate in project.documents {
        // the last one counts, as it does in the program
        #reverse for &found in candidate.widget_layouts {
            if found.field == WIDGETS[kind].field { return candidate, &found }
        }
    }
    return nil, nil
}

// `parts.layouts.button = ButtonLayout`
@(private)
widgetLayoutRead :: proc(document: ^Document, statement: ^ast.Assign_Stmt) {
    if statement.op.kind != .Eq || len(statement.lhs) != 1 || len(statement.rhs) != 1 { return }
    field, is_field := statement.lhs[0].derived_expr.(^ast.Selector_Expr)
    if !is_field { return }
    table, is_table := field.expr.derived_expr.(^ast.Selector_Expr)
    if !is_table || table.field.name != "layouts" { return }
    append(&document.widget_layouts, WidgetLayoutUse{field.field.name, lastName(statement.rhs[0]), spanOf(statement.node), spanOf(statement.rhs[0].expr_base)})
}

// ------------------------------------------------------------------------------------------------------------------------
// Running one

// The proc that stands in a style for a layout of the source: it finds its interpreter in the context, since a proc of the library can be given nothing else
@(private)
replaced :: proc($KIND: WidgetKind, $S: typeid) -> proc(ctx: ^ui.Context, s: ^S) {
    return proc(ctx: ^ui.Context, s: ^S) { widgetRun(cast(^Interpreter)context.user_ptr, ctx, KIND, s^) }
}

// The layouts of the project for the frame. `shown` is the one that is looked at: the preview has it also when the program does not use it.
@(private)
replacementsFind :: proc(interpreter: ^Interpreter, shown: ^LayoutFunction) {
    for entry, kind in WIDGETS {
        interpreter.replacements[kind] = {}
        if document, use := WidgetLayoutFind(interpreter.project, kind); use != nil {
            in_document, layout := LayoutIn(interpreter.project, document, use.layout_name)
            if made, is_widget := WidgetKindOf(layout); is_widget && made == kind { interpreter.replacements[kind] = {in_document, layout} }
        }
        if made, is_widget := WidgetKindOf(shown); is_widget && made == kind { interpreter.replacements[kind] = {interpreter.document, shown} }
        _ = entry
    }
}

// Runs the layout of the source for one widget. `state` is the real one, on the stack of the widget.
@(private)
widgetRun :: proc(interpreter: ^Interpreter, ctx: ^ui.Context, kind: WidgetKind, state: any) {
    replacement: Replacement = interpreter.replacements[kind]
    if replacement.layout == nil { return }
    // in a layout that uses the widget its elements are the ones of the call; only the layout that is looked at has nodes of its own
    before: bool = interpreter.quiet
    shown: bool = interpreter.depth == 0 && replacement.document == interpreter.document && replacement.layout.name == interpreter.layout
    if shown { elementsNote(interpreter, ctx, {nil, NODE_NONE}) } else { interpreter.quiet = true }
    layoutRun(interpreter, ctx, replacement.document, replacement.layout, "", state)
    interpreter.quiet = before
}

// A widget on an empty canvas
@(private)
previewRun :: proc(interpreter: ^Interpreter, ctx: ^ui.Context, kind: WidgetKind) {
    if ui.UiColumn(ctx, {size = {ui.Grow(), ui.Grow()}, padding = ui.PaddingAll(24), exact = true}) { WIDGETS[kind].preview(interpreter, ctx) }
    elementsNote(interpreter, ctx, {nil, NODE_NONE})
}

// The place in the real state of a widget: `s.box`, `&s.widget`, `s.mark.own`
@(private)
nativeAt :: proc(interpreter: ^Interpreter, expression: ^ast.Expr) -> (place: any, ok: bool) {
    if interpreter.native.data == nil || expression == nil { return }
    #partial switch value in expression.derived_expr {
    case ^ast.Ident: return interpreter.native, value.name == interpreter.function.state_name
    case ^ast.Paren_Expr: return nativeAt(interpreter, value.expr)
    case ^ast.Unary_Expr: if value.op.kind == .And { return nativeAt(interpreter, value.expr) }
    case ^ast.Selector_Expr:
        above: any = nativeAt(interpreter, value.expr) or_return
        if !reflect.is_struct(type_info_of(above.id)) { return }
        place = reflect.struct_field_value_by_name(above, value.field.name, true)
        return place, place.data != nil
    }
    return
}

// A field of the state as a value: a choice of an enum is its name, as `.NONE` is
@(private)
nativeValue :: proc(place: any) -> Value {
    switch value in place {
    case bool: return value
    case string: return value
    case f32: return f64(value)
    case f64: return value
    case int: return f64(value)
    }
    if name, is_enum := reflect.enum_name_from_value_any(place); is_enum { return name }
    return nil
}

// ------------------------------------------------------------------------------------------------------------------------
// Editing

// A copy of the layout a kind has now as the source of a function of the project: the project's own with another name, else the one of the library with the names a project calls the library by
@(private)
widgetLayoutText :: proc(project: ^Project, document: ^Document, kind: WidgetKind, wanted: string) -> (text: string, ok: bool) {
    entry: WidgetEntry = WIDGETS[kind]
    if used_in, use := WidgetLayoutFind(project, kind); use != nil {
        in_document, layout := LayoutIn(project, used_in, use.layout_name)
        if layout != nil && samePackage(in_document.path, document.path) && libraryName(in_document) == libraryName(document) {
            span: Span = in_document.nodes[layout.root].span
            head: string = in_document.source[declarationStart(in_document, span.start):span.start]
            return sourceLines(strings.concatenate({head, wanted, SpanText(in_document, span)[len(layout.name):]}, context.temp_allocator), document), true
        }
    }
    for source in LIBRARY_SOURCES {
        library: Document
        defer DocumentFree(&library)
        if !DocumentRead(&library, "library", source) { continue }
        layout: ^LayoutFunction = LayoutFind(&library, entry.library)
        if layout == nil { continue }
        span: Span = library.nodes[layout.root].span
        // the names of the library in the function: its two types and what it calls
        places: [dynamic]int = make([dynamic]int, context.temp_allocator)
        for declaration in library.file.decls {
            value, is_value := declaration.derived_stmt.(^ast.Value_Decl)
            if !is_value || value.pos.offset != span.start { continue }
            literal: ^ast.Proc_Lit = value.values[0].derived_expr.(^ast.Proc_Lit)
            for field in literal.type.params.list {
                if pointer, is_pointer := field.type.derived_expr.(^ast.Pointer_Type); is_pointer { append(&places, pointer.elem.pos.offset) }
            }
        }
        for &node, i in library.nodes {
            if node.call != nil && nodeUnder(&library, i, layout.root) { append(&places, node.call.expr.pos.offset) }
        }
        builder: strings.Builder = strings.builder_make(context.temp_allocator)
        fmt.sbprintf(&builder, "//%s\n%s", TAG_LAYOUT, wanted)
        for at in span.start + len(entry.library) ..< span.end {
            for place in places { if place == at { strings.write_string(&builder, libraryName(document)) } }
            strings.write_byte(&builder, library.source[at])
        }
        return sourceLines(strings.to_string(builder), document), true
    }
    return "", false
}

// A text with the line ends of a file
@(private)
sourceLines :: proc(text: string, document: ^Document) -> string {
    plain, _ := strings.remove_all(text, "\r", context.temp_allocator)
    if ending := lineEnding(document); ending != "\n" { plain, _ = strings.replace_all(plain, "\n", ending, context.temp_allocator) }
    return plain
}

// The file a kind gets its layout in: where it has one now, else the one with the shared styles, else `document`
WidgetLayoutPlace :: proc(project: ^Project, document: ^Document, kind: WidgetKind) -> ^Document {
    if holder, use := WidgetLayoutFind(project, kind); use != nil { return holder }
    for candidate in project.documents { if candidate.shared_name != "" { return candidate } }
    return document
}

// Gives all widgets of a kind a layout of the project, or the one of the library ("") again; the function stays in the source then. `document` is the one WidgetLayoutPlace says.
WidgetLayoutSet :: proc(project: ^Project, document: ^Document, history: ^History, kind: WidgetKind, layout_name: string) -> StructureError {
    _, use := WidgetLayoutFind(project, kind)
    if use == nil {
        if layout_name == "" { return .NONE }
        return .NONE if sharedLineAdd(document, history, "", widgetLine(kind, layout_name)) else .SOURCE
    }
    if layout_name == "" {
        // with its line, when it has one of its own
        span: Span = lineSpan(document, use.span)
        if strings.trim_space(SpanText(document, span)) != SpanText(document, use.span) { span = use.span }
        return .NONE if SourceReplace(document, history, span, "") else .SOURCE
    }
    return .NONE if SourceReplace(document, history, use.value, layout_name) else .SOURCE
}

// Makes a copy of the layout a kind has and gives it to all of them. One step of the undo.
WidgetLayoutCopy :: proc(project: ^Project, document: ^Document, history: ^History, kind: WidgetKind, layout_name: string) -> StructureError {
    before: int = history.done
    text, ok := widgetLayoutText(project, document, kind, layout_name)
    if !ok { return .NOT_POSSIBLE }
    ending: string = lineEnding(document)
    _, use := WidgetLayoutFind(project, kind)
    if use == nil {
        if !sharedLineAdd(document, history, strings.concatenate({text, ending, ending}, context.temp_allocator), widgetLine(kind, layout_name)) { return .SOURCE }
        return .NONE
    }
    above: int = declarationStart(document, document.shared_span.start)
    if !ChangesApply(document, history, {{{above, above}, strings.concatenate({text, ending, ending}, context.temp_allocator)}, {use.value, layout_name}}) { return .SOURCE }
    stepJoin(history, before)
    return .NONE
}

@(private)
widgetLine :: proc(kind: WidgetKind, layout_name: string) -> string { return fmt.tprintf("layouts.%s = %s", WIDGETS[kind].field, layout_name) }

// A name for a layout that no file of the program declares
@(private)
widgetLayoutName :: proc(editor: ^Editor, kind: WidgetKind) -> string {
    declared :: proc(editor: ^Editor, name: string) -> bool {
        wanted: string = fmt.tprintf("%s ::", name)
        for document in editor.project.documents { if strings.contains(document.source, wanted) { return true } }
        for file in editor.program { if strings.contains(file.source, wanted) { return true } }
        return false
    }
    name: string = WIDGETS[kind].library
    for i := 2; declared(editor, name); i += 1 { name = fmt.tprintf("%s%d", WIDGETS[kind].library, i) }
    return name
}

// ------------------------------------------------------------------------------------------------------------------------
// In the editor

@(private) WIDGET_LAYOUT_NEW :: "+"

// All widgets of a kind get another layout: a name, "" for the built in one, WIDGET_LAYOUT_NEW for a copy, which is opened then
RequestWidgetLayout :: proc(editor: ^Editor, kind: WidgetKind, layout_name: string) {
    editor.edit = {kind = .WIDGET_LAYOUT, place = int(kind), text = strings.clone(layout_name, context.temp_allocator)}
}

// Opens the layout a kind has: a copy is made first when it is still the one of the library
RequestWidgetOpen :: proc(editor: ^Editor, kind: WidgetKind) {
    _, use := WidgetLayoutFind(&editor.project, kind)
    if use == nil {
        RequestWidgetLayout(editor, kind, WIDGET_LAYOUT_NEW)
        return
    }
    delete(editor.layout_wanted)
    editor.layout_wanted = strings.clone(use.layout_name)
}

@(private)
widgetLayoutApply :: proc(editor: ^Editor, document: ^Document, kind: WidgetKind, wanted: string) -> StructureError {
    holder: ^Document = WidgetLayoutPlace(&editor.project, document, kind)
    history: ^History = &editor.files[fileOf(editor, holder)].history
    if wanted != WIDGET_LAYOUT_NEW { return WidgetLayoutSet(&editor.project, holder, history, kind, wanted) }
    name: string = widgetLayoutName(editor, kind)
    if error := WidgetLayoutCopy(&editor.project, holder, history, kind, name); error != .NONE { return error }
    delete(editor.layout_wanted)
    editor.layout_wanted = strings.clone(name)
    return .NONE
}

// Is the selected node a part whose style the widget gives (`s.mark.own, s.mark.base`)? What is changed of it is changed for all widgets of the kind.
@(private)
partOfKind :: proc(editor: ^Editor) -> bool {
    layout: ^LayoutFunction = layoutNow(editor)
    if _, is_widget := WidgetKindOf(layout); !is_widget { return false }
    index: int = SelectionNode(editor)
    if index == NODE_NONE { return false }
    node: ^Node = &editor.interpreter.document.nodes[index]
    if node.procedure == "UiWidget" { return true }
    entry: ^Procedure = ProcedureOf(node)
    return entry != nil && entry.style != nil && CallStyleName(node) == "" && ArgumentFind(node.call, entry.style_argument, "style") != nil
}

// The row of the inspector: which layout all widgets of the selected kind have
@(private)
widgetLayoutRow :: proc(editor: ^Editor, ctx: ^ui.Context, node: ^Node) {
    document: ^Document = editor.interpreter.document
    if node.kind == .ROOT {
        kind, is_widget := WidgetKindOf(layoutNow(editor))
        if !is_widget { return }
        sectionOpen(editor, ctx, "Widget")
        _, use := WidgetLayoutFind(&editor.project, kind)
        if use != nil && use.layout_name == editor.interpreter.layout {
            ui.UiLabelDim(ctx, ui.UiFormat(ctx, "The layout of every %s of the program.", WIDGETS[kind].title), .WORDS)
            if ui.UiButton(ctx, "Use the built in one") { RequestWidgetLayout(editor, kind, "") }
        } else {
            ui.UiLabelDim(ctx, ui.UiFormat(ctx, "A layout for a %s. The program does not use it now.", WIDGETS[kind].title), .WORDS)
            if ui.UiButton(ctx, ui.UiFormat(ctx, "Use it for every %s##use", WIDGETS[kind].title)) { RequestWidgetLayout(editor, kind, editor.interpreter.layout) }
        }
        return
    }
    kind, is_widget := WidgetKindMade(node.procedure)
    if !is_widget || (node.kind != .WIDGET && node.kind != .CONTAINER) { return }
    holder, use := WidgetLayoutFind(&editor.project, kind)
    if holder == nil { holder = WidgetLayoutPlace(&editor.project, document, kind) }
    names: [dynamic]string = make([dynamic]string, context.temp_allocator)
    append(&names, "Built in")
    selected: int = 0 if use == nil else -1
    for other in editor.project.documents {
        if !samePackage(other.path, holder.path) { continue }
        for &layout in other.layouts {
            if of, fits := WidgetKindOf(&layout); !fits || of != kind { continue }
            if use != nil && use.layout_name == layout.name { selected = len(names) }
            append(&names, layout.name)
        }
    }
    append(&names, "New copy...")
    if row(ctx, "Made by") {
        if ui.UiDropdown(ctx, "##widget_layout", names[:], &selected, {ui.Grow(), {}}) {
            RequestWidgetLayout(editor, kind, "" if selected == 0 else (WIDGET_LAYOUT_NEW if selected == len(names) - 1 else names[selected]))
        }
        ui.UiTooltip(ctx, ui.UiFormat(ctx, "The layout every %s of the program has", WIDGETS[kind].title))
        if ui.UiButton(ctx, "edit##widget_layout", {{}, ui.Fixed(20)}, style = &MARK_SHARED) { RequestWidgetOpen(editor, kind) }
        ui.UiTooltip(ctx, "Opens this layout" if use != nil else "Copies the layout of the library into the project and opens the copy")
    }
}
