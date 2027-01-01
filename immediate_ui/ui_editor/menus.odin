package ui_editor

// The menu row, the bar of tools, the panel on the left (layers, what can be added, the sample state), the problems and the dialogs

import ui ".."
import ui_picker "../widgets/picker"
import ui_date "../widgets/date"
import ui_tree "../widgets/tree"
import fb "../../file_browser"
import "core:fmt"
import "core:strings"

@(private) WINDOW := ui.BoxStyle{fill = {role = .NONE}, border = {role = .NONE}, zero = {.SHADOW, .RADIUS, .PADDING, .GAP}, radius = 0}
@(private) SIDE := ui.BoxStyle{fill = {role = .SURFACE}, border = {role = .BORDER_SOFT}, border_width = 1, zero = {.SHADOW, .RADIUS}}
@(private) SECTION := ui.TextStyle{face = .STRONG, ink = {role = .TEXT}}
@(private) MARK_TEXT := ui.TextStyle{size = 11, ink = {role = .TEXT_DIM}}
@(private) MARK_OWN := ui.ButtonStyle{box = {fill = {role = .ACCENT_SOFT}, border = {role = .NONE}, padding = {left = 6, right = 6}, radius = 6}, label = {size = 11, ink = {role = .ACCENT_SOFT_TEXT}}}
@(private) MARK_SHARED := ui.ButtonStyle{box = {fill = {role = .NONE}, padding = {left = 6, right = 6}, radius = 6}, label = {size = 11, ink = {role = .ACCENT}}}
@(private) CELL := ui.ButtonStyle{box = {radius = 3, padding = {left = 1, right = 1}, fill = {role = .TRACK}}}
@(private) CELL_ON := ui.ButtonStyle{box = {radius = 3, padding = {left = 1, right = 1}, fill = {role = .ACCENT}, border = {role = .ACCENT}}}

@(private)
FILTERS := [?]fb.Filter{{name = "Odin source", extensions = {"odin"}}}

// What the keys do, for the menus and the list of shortcuts. The host turns the keys the ui does not know (Ctrl + S) into RequestCommand.
Shortcut :: struct {
    command: Command,
    keys: string,
    text: string,
}

SHORTCUTS := [?]Shortcut{
    {.OPEN, "Ctrl+O", "Open a project"}, {.SAVE, "Ctrl+S", "Save all files"}, {.UNDO, "Ctrl+Z", "Undo"}, {.REDO, "Ctrl+Y", "Redo"}, {.CUT, "Ctrl+X", "Cut"}, {.COPY, "Ctrl+C", "Copy"},
    {.PASTE, "Ctrl+V", "Paste into the container, or after the element"}, {.DUPLICATE, "Ctrl+D", "Duplicate"}, {.DELETE, "Delete", "Delete"}, {.WRAP_BOX, "Ctrl+G", "Put a box around it"},
    {.UNWRAP, "Ctrl+U", "Take the container away, keep its children"}, {.MOVE_UP, "Alt+Left", "Earlier among its siblings"}, {.MOVE_DOWN, "Alt+Right", "Later among its siblings"},
    {.SELECT_PARENT, "Escape", "Select the parent"}, {.INTERACT, "Ctrl+I", "Use the layout / edit it"}, {.ZOOM_IN, "Ctrl++", "Zoom in"}, {.ZOOM_OUT, "Ctrl+-", "Zoom out"}, {.ZOOM_FULL, "Ctrl+0", "Zoom 100 %"},
    {.BUILD, "Ctrl+B", "Build the program"}, {.PREFERENCES, "Ctrl+,", "Preferences"}, {.QUIT, "Ctrl+Q", "Quit"},
}

@(private)
keysOf :: proc(command: Command) -> string {
    for shortcut in SHORTCUTS {
        if shortcut.command == command { return shortcut.keys }
    }
    return ""
}

// The keys the ui library has actions for
@(private)
shortcutsRead :: proc(editor: ^Editor, ctx: ^ui.Context) {
    if editor.browsing || editor.dialog != .NONE || typing(editor, ctx) || editor.tree_view.renaming != {} || editor.interact { return }
    actions: ui.Actions = ctx.input.actions
    pairs: [9]struct { action: ui.Action, command: Command } = {
        {.UNDO, .UNDO}, {.REDO, .REDO}, {.COPY, .COPY}, {.CUT, .CUT}, {.PASTE, .PASTE}, {.DUPLICATE, .DUPLICATE}, {.TEXT_DELETE, .DELETE}, {.ROTATE_LEFT, .MOVE_UP}, {.ROTATE_RIGHT, .MOVE_DOWN},
    }
    for pair in pairs {
        if pair.action in actions { RequestCommand(editor, pair.command) }
    }
}

// The host's window is about to close: the editor asks when something is not saved, and sets `quit` when the host may close it.
RequestClose :: proc(editor: ^Editor) { RequestCommand(editor, .QUIT) }

// A key of the host: not while something is typed or asked. Saving, opening and quitting work from a text field too.
RequestKey :: proc(editor: ^Editor, ctx: ^ui.Context, command: Command) {
    if editor.browsing || editor.dialog != .NONE { return }
    anywhere: bool = command == .SAVE || command == .OPEN || command == .QUIT || command == .PREFERENCES || command == .INTERACT
    if !anywhere && typing(editor, ctx) { return }
    RequestCommand(editor, command)
}

@(private)
menuCommand :: proc(editor: ^Editor, ctx: ^ui.Context, name: string, command: Command, enabled: bool = true) {
    if ui.UiMenuItem(ctx, name, keysOf(command), enabled = enabled) { RequestCommand(editor, command) }
}

// What can be done with the selected elements: in the menu Edit and in the one of the right button
@(private)
elementCommands :: proc(editor: ^Editor, ctx: ^ui.Context) {
    document: ^Document = editor.interpreter.document
    node: int = SelectionNode(editor)
    kind: NodeKind = document.nodes[node].kind if node != NODE_NONE else .ROOT
    selected: bool = node != NODE_NONE && kind != .ROOT
    single: bool = len(SelectionNodes(editor)) == 1
    menuCommand(editor, ctx, "Cut", .CUT, selected)
    menuCommand(editor, ctx, "Copy", .COPY, selected)
    menuCommand(editor, ctx, "Paste", .PASTE, editor.clipboard != "" && node != NODE_NONE)
    menuCommand(editor, ctx, "Duplicate", .DUPLICATE, selected)
    menuCommand(editor, ctx, "Delete", .DELETE, selected)
    ui.UiSeparator(ctx)
    menuCommand(editor, ctx, "Wrap in a row", .WRAP_ROW, selected)
    menuCommand(editor, ctx, "Wrap in a column", .WRAP_COLUMN, selected)
    menuCommand(editor, ctx, "Wrap in a box", .WRAP_BOX, selected)
    menuCommand(editor, ctx, "Show only when...", .WRAP_IF, selected)
    menuCommand(editor, ctx, "Add an else", .ADD_ELSE, single && branchWithoutElse(document, node) != NODE_NONE)
    menuCommand(editor, ctx, "Repeat for each...", .WRAP_FOR, selected)
    menuCommand(editor, ctx, "Unwrap", .UNWRAP, single && (kind == .CONTAINER || kind == .BRANCH || kind == .LOOP))
    group, _ := styleGroup(editor)
    menuCommand(editor, ctx, "Share one style", .STYLE_SHARE, len(group.nodes) > 1 && !group.same)
    ui.UiSeparator(ctx)
    menuCommand(editor, ctx, "Move up", .MOVE_UP, selected)
    menuCommand(editor, ctx, "Move down", .MOVE_DOWN, selected)
    menuCommand(editor, ctx, "Select parent", .SELECT_PARENT, selected)
}

// The menu of the right button, over the layers and the canvas. Declared after everything else: a menu that is closed is an empty element, which would take a gap in the panel
@(private)
elementMenu :: proc(editor: ^Editor, ctx: ^ui.Context) {
    document: ^Document = editor.interpreter.document
    if document == nil || editor.dialog != .NONE || editor.browsing { editor.element_menu = false }
    if ui.UiContextMenu(ctx, "element menu", &editor.element_menu, editor.element_menu_at) {
        node: int = SelectionNode(editor)
        named: bool
        if node != NODE_NONE { _, named = nameSpan(document, node) }
        if ui.UiMenuItem(ctx, "Rename", "F2", enabled = named && len(SelectionNodes(editor)) == 1) {
            // in the row of it, wherever the menu was opened
            editor.panel, editor.tree_view.list.reveal = int(Panel.LAYERS), true
            ui_tree.TreeViewRename(&editor.tree, &editor.tree_view, editor.tree_view.selected)
        }
        ui.UiSeparator(ctx)
        elementCommands(editor, ctx)
    }
}

@(private)
menuRow :: proc(editor: ^Editor, ctx: ^ui.Context) {
    document: ^Document = editor.interpreter.document
    if ui.UiMenuBar(ctx) {
        if ui.UiMenu(ctx, "File") {
            menuCommand(editor, ctx, "Open project...", .OPEN)
            if ui.UiMenu(ctx, "Open recent", len(editor.settings.recent) > 0) {
                for path, i in editor.settings.recent {
                    if ui.UiMenuItem(ctx, ui.UiFormat(ctx, "%s##recent%d", path, i)) { delete(editor.open_wanted); editor.open_wanted = strings.clone(path) }
                }
            }
            menuCommand(editor, ctx, "Read again from the disk", .RELOAD, editor.folder != "")
            ui.UiSeparator(ctx)
            menuCommand(editor, ctx, "Save", .SAVE, EditorIsDirty(editor))
            ui.UiSeparator(ctx)
            menuCommand(editor, ctx, "Project settings...", .PROJECT_SETTINGS, editor.folder != "")
            menuCommand(editor, ctx, "Preferences...", .PREFERENCES)
            ui.UiSeparator(ctx)
            menuCommand(editor, ctx, "Quit", .QUIT)
        }
        if ui.UiMenu(ctx, "Edit") {
            menuCommand(editor, ctx, "Undo", .UNDO, editor.steps_done > 0 || editor.project.draft.done > 0)
            menuCommand(editor, ctx, "Redo", .REDO, editor.steps_done < len(editor.steps) || editor.project.draft.done < len(editor.project.draft.edits))
            ui.UiSeparator(ctx)
            elementCommands(editor, ctx)
            ui.UiSeparator(ctx)
            if ui.UiMenu(ctx, "Layout of a widget", document != nil) {
                for entry, widget in WIDGETS {
                    _, use := WidgetLayoutFind(&editor.project, widget)
                    own: bool = use != nil
                    if ui.UiMenuItem(ctx, titleOf(entry.title), checked = &own) { RequestWidgetOpen(editor, widget) }
                }
            }
            unused: []string = stylesUnused(editor, document, nil) if document != nil else nil
            if ui.UiMenu(ctx, "Delete unused styles", len(unused) > 0) {
                for name in unused { if ui.UiMenuItem(ctx, name) { RequestStyleDelete(editor, name) } }
                if len(unused) > 1 {
                    ui.UiSeparator(ctx)
                    if ui.UiMenuItem(ctx, ui.UiFormat(ctx, "All %d", len(unused))) { RequestStyleDelete(editor, strings.join(unused, " ", context.temp_allocator)) }
                }
            }
            menuCommand(editor, ctx, "Themes...", .THEME, document != nil)
        }
        if ui.UiMenu(ctx, "Insert", document != nil) {
            if ui.UiMenu(ctx, "Container") {
                for entry in PROCEDURES {
                    if entry.container && !entry.apart && ui.UiMenuItem(ctx, strings.trim_prefix(entry.name, "Ui")) { RequestInsert(editor, entry.name) }
                }
            }
            if ui.UiMenu(ctx, "Widget") {
                for entry in PROCEDURES {
                    if !entry.container && ui.UiMenuItem(ctx, strings.trim_prefix(entry.name, "Ui")) { RequestInsert(editor, entry.name) }
                }
            }
            for entry, i in FAMILY_PROCEDURES {
                if i > 0 && FAMILY_PROCEDURES[i - 1].family == entry.family { continue }
                if ui.UiMenu(ctx, titleOf(entry.family)) {
                    for other in FAMILY_PROCEDURES {
                        if other.family == entry.family && ui.UiMenuItem(ctx, strings.trim_prefix(other.name, "Ui")) { RequestInsert(editor, other.name) }
                    }
                }
            }
            if ui.UiMenu(ctx, "Layout") {
                for other in editor.project.documents {
                    for layout in other.layouts {
                        if layout.state_library { continue }
                        if ui.UiMenuItem(ctx, layout.name, enabled = layout.name != editor.interpreter.layout) { RequestInsert(editor, layout.name) }
                    }
                }
            }
        }
        if ui.UiMenu(ctx, "View") {
            menuCommand(editor, ctx, "Zoom in", .ZOOM_IN)
            menuCommand(editor, ctx, "Zoom out", .ZOOM_OUT)
            menuCommand(editor, ctx, "100 %", .ZOOM_FULL)
            menuCommand(editor, ctx, "Fit", .ZOOM_FIT)
            ui.UiSeparator(ctx)
            ui.UiMenuItem(ctx, "Light canvas", checked = &editor.canvas_light)
            ui.UiMenuItem(ctx, "Problems", checked = &editor.problems_open)
            ui.UiMenuItem(ctx, "Use the layout", keysOf(.INTERACT), &editor.interact)
        }
        if ui.UiMenu(ctx, "Build", editor.folder != "") { menuCommand(editor, ctx, "Build the program", .BUILD, projectBuild(editor) != "") }
        if ui.UiMenu(ctx, "Help") {
            menuCommand(editor, ctx, "Keyboard shortcuts...", .SHORTCUTS)
            menuCommand(editor, ctx, "About...", .ABOUT)
        }
    }
}

@(private)
SCREENS := [?]struct { name: string, size: ui.Vec2 }{{"1920 x 1080", {1920, 1080}}, {"1280 x 720", {1280, 720}}, {"800 x 600", {800, 600}}, {"400 x 300", {400, 300}}, {"Phone 390 x 844", {390, 844}}}

@(private)
toolbar :: proc(editor: ^Editor, ctx: ^ui.Context) {
    if ui.UiPanel(ctx, "tools", {size = {ui.Grow(), {}}, direction = .LEFT_TO_RIGHT, padding = ui.PaddingXY(10, 6), gap = 8, align = {y = .CENTER}}, true, &SIDE) {
        names: [dynamic]string = make([dynamic]string, context.temp_allocator)
        selected: int = -1
        for document in editor.project.documents {
            for layout in document.layouts {
                if document == editor.interpreter.document && layout.name == editor.interpreter.layout { selected = len(names) }
                append(&names, layout.name)
            }
        }
        if ui.UiDropdown(ctx, "##layout", names[:], &selected, {ui.Fixed(220), {}}, len(names) == 0) {
            delete(editor.layout_wanted)
            editor.layout_wanted = strings.clone(names[selected])
        }
        mode: int = 1 if editor.interact else 0
        if ui.UiSegmented(ctx, "##mode", {"Edit", "Use"}, &mode) { editor.interact = mode == 1 }
        ui.UiSpacer(ctx)
        sizes: [len(SCREENS) + 1]string           // the last one is offered only while the numbers beside are none of the others
        size: int = len(SCREENS)
        sizes[size] = "Own size"
        for screen, i in SCREENS {
            sizes[i] = screen.name
            if screen.size == editor.canvas_size { size = i }
        }
        if ui.UiDropdown(ctx, "##screen", sizes[:max(len(SCREENS), size + 1)], &size, {ui.Fixed(150), {}}) && size < len(SCREENS) {
            editor.canvas_size = SCREENS[size].size
            RequestCommand(editor, .ZOOM_FIT)
        }
        numberDrag(editor, ctx, "##canvas_width", &editor.canvas_size.x, 1, 50, 4000, "%.0f", 64)
        numberDrag(editor, ctx, "##canvas_height", &editor.canvas_size.y, 1, 50, 4000, "%.0f", 64)
        if ui.UiButton(ctx, "-##zoom_out", {ui.Fixed(28), {}}) { RequestCommand(editor, .ZOOM_OUT) }
        if ui.UiButton(ctx, "##zoom", {ui.Fixed(64), {}}, text = ui.UiFormat(ctx, "%.0f %%", editor.zoom * 100)) { RequestCommand(editor, .ZOOM_FULL) }
        if ui.UiButton(ctx, "+##zoom_in", {ui.Fixed(28), {}}) { RequestCommand(editor, .ZOOM_IN) }
    }
}

// ------------------------------------------------------------------------------------------------------------------------
// The left panel

@(private)
leftPanel :: proc(editor: ^Editor, ctx: ^ui.Context) {
    if ui.UiPanel(ctx, "left", {size = {ui.Grow(), ui.Grow()}, direction = .TOP_TO_BOTTOM, padding = ui.PaddingAll(8), gap = 8}, true, &SIDE) {
        ui.UiTabBar(ctx, "##panels", {"Layers", "Add", "State"}, &editor.panel)
        if editor.interpreter.document == nil { return }
        switch Panel(editor.panel) {
        case .LAYERS: layersPanel(editor, ctx)
        case .ADD: addPanel(editor, ctx)
        case .STATE: statePanel(editor, ctx)
        }
    }
}

// A node of the tree of the layout in the tree of the widget
@(private)
treeUser :: proc(node: int) -> rawptr { return rawptr(uintptr(node + 1)) }

@(private)
treeNodeOf :: proc(node: ^ui_tree.TreeNode) -> int { return int(uintptr(node.user)) - 1 }

@(private)
treeKey :: proc(document: ^Document, node: int) -> ui.Id {
    // by the place among its siblings: it holds over an edit that does not move it
    key: u32 = 17
    for at := node; document.nodes[at].parent != NODE_NONE; at = document.nodes[at].parent {
        place: u32
        for child := document.nodes[document.nodes[at].parent].first_child; child != at; child = document.nodes[child].next { place += 1 }
        key = key * 31 + place + 1
    }
    return ui.IdFromIndex(key, ui.IdFromString(document.path))
}

// Makes the rows anew when the source changed, and selects the row of the selection
@(private)
treeSync :: proc(editor: ^Editor) {
    layout: ^LayoutFunction = layoutNow(editor)
    if layout == nil {
        ui_tree.TreeInit(&editor.tree)
        return
    }
    document: ^Document = editor.interpreter.document
    if editor.tree_layout != layout.name {
        ui_tree.TreeInit(&editor.tree)
        treeFill(editor, document, layout.root, {})
        delete(editor.tree_layout)
        editor.tree_layout = strings.clone(layout.name)
        editor.tree_view.selected = {}
    }
    wanted: int = SelectionNode(editor)
    current: ^ui_tree.TreeNode = ui_tree.TreeGet(&editor.tree, editor.tree_view.selected)
    if current != nil && treeNodeOf(current) == wanted {
        clear(&editor.marks_kept)           // an edit that changed nothing
        return
    }
    // something else was selected than the tree says: on the canvas, by an edit
    ui_tree.TreeMarkClear(&editor.tree)
    if at := treeHandleOf(editor, wanted); at != {} {
        treeSelect(editor, at)
        marksBack(editor)
        for sibling := ui_tree.TreeGet(&editor.tree, at); sibling != nil && editor.mark_count > 0; sibling = ui_tree.TreeGet(&editor.tree, sibling.next) {
            if document.nodes[treeNodeOf(sibling)].kind == .OTHERWISE { continue }
            sibling.marked = true
            editor.mark_count -= 1
        }
    }
    editor.mark_count = 0
    clear(&editor.marks_kept)
}

// The row of a node, scrolled into view
@(private)
treeSelect :: proc(editor: ^Editor, row: ui_tree.TreeHandle) {
    editor.tree_view.selected, editor.tree_view.anchor = row, row
    editor.tree_view.list.reveal = true
    ui_tree.TreeReveal(&editor.tree, row)
}

@(private)
treeHandleOf :: proc(editor: ^Editor, wanted: int) -> ui_tree.TreeHandle {
    for at := editor.tree.first; at != {}; {
        node: ^ui_tree.TreeNode = ui_tree.TreeGet(&editor.tree, at)
        if treeNodeOf(node) == wanted { return at }
        // in the order of the rows
        next: ui_tree.TreeHandle = node.first_child
        for next == {} && node != nil {
            next = node.next
            if next == {} { node = ui_tree.TreeGet(&editor.tree, node.parent) }
        }
        at = next
    }
    return {}
}

@(private)
treeFill :: proc(editor: ^Editor, document: ^Document, node_index: int, parent: ui_tree.TreeHandle) {
    node: ^Node = &document.nodes[node_index]
    title: string = NodeTitle(node)
    icon: ui.Icon = .NONE
    #partial switch node.kind {
    case .BRANCH: title = fmt.tprintf("if %s", SpanText(document, spanOf(node.condition.expr_base)))
    case .LOOP: title = fmt.tprintf("for %s", SpanText(document, spanOf(node.over.expr_base)))
    case .LOCKED: title = firstLine(SpanText(document, node.span))
    case .WIDGET:
        if node.name != "" && !NameShown(node) { title = fmt.tprintf("%s  (%s)", node.name, strings.trim_prefix(node.procedure, "Ui")) }
        icon = .TEXT if node.procedure == "UiText" || node.procedure == "UiLabel" else (.IMAGE if node.procedure == "UiPicture" else .NONE)
    }
    handle, ok := ui_tree.TreeAdd(&editor.tree, parent, title, treeUser(node_index), NodeHolds(node), icon)
    if !ok { return }
    ui_tree.TreeExpand(&editor.tree, handle, !editor.tree_closed[treeKey(document, node_index)])
    for child := node.first_child; child != NODE_NONE; child = document.nodes[child].next { treeFill(editor, document, child, handle) }
}

@(private)
layersPanel :: proc(editor: ^Editor, ctx: ^ui.Context) {
    view: ^ui_tree.TreeView = &editor.tree_view
    document: ^Document = editor.interpreter.document
    ui_tree.UiTree(ctx, "##tree", &editor.tree, view, {ui.Grow(), ui.Grow()}, 24)
    if node := ui_tree.TreeGet(&editor.tree, view.toggled); node != nil { editor.tree_closed[treeKey(document, treeNodeOf(node))] = !node.expanded }
    if view.context_node != {} {
        editor.element_menu, editor.element_menu_at = true, ctx.input.mouse_position
    }
    if view.changed && view.moved == {} {
        // a mark was taken away: one of the others is the selected one
        if node := ui_tree.TreeGet(&editor.tree, view.selected); node != nil && !node.marked {
            first: [1]ui_tree.TreeHandle
            if ui_tree.TreeMarked(&editor.tree, first[:]) > 0 { view.selected = first[0] }
        }
        if node := ui_tree.TreeGet(&editor.tree, view.selected); node != nil { SelectNode(editor, treeNodeOf(node)) }
    }
    if view.activated {
        if node := ui_tree.TreeGet(&editor.tree, view.selected); node != nil && document.nodes[treeNodeOf(node)].kind == .LAYOUT {
            delete(editor.layout_wanted)
            editor.layout_wanted = strings.clone(document.nodes[treeNodeOf(node)].procedure)
        }
    }
    if renamed := ui_tree.TreeGet(&editor.tree, view.renamed); renamed != nil {
        SelectNode(editor, treeNodeOf(renamed))
        // the row shows the kind of the widget too: only what is before it is the name
        text: string = ui_tree.TreeName(renamed)
        if at := strings.index(text, "  ("); at > 0 { text = text[:at] }
        RequestRename(editor, text)
        delete(editor.tree_layout)
        editor.tree_layout = ""
    }
    // the widget has moved its row already: the source follows, and the rows are made anew from it
    if moved := ui_tree.TreeGet(&editor.tree, view.moved); moved != nil {
        node: int = treeNodeOf(moved)
        parent: ^ui_tree.TreeNode = ui_tree.TreeGet(&editor.tree, moved.parent)
        next: ^ui_tree.TreeNode = ui_tree.TreeGet(&editor.tree, moved.next)
        for next != nil && moved.marked && next.marked { next = ui_tree.TreeGet(&editor.tree, next.next) }     // the others that moved with it
        SelectNode(editor, node)
        if parent != nil { RequestMove(editor, treeNodeOf(parent), treeNodeOf(next) if next != nil else NODE_NONE) }
        delete(editor.tree_layout)
        editor.tree_layout = ""
    }
}

@(private)
addPanel :: proc(editor: ^Editor, ctx: ^ui.Context) {
    ui.UiLabelDim(ctx, "A click adds it in or after what is selected, a drag puts it anywhere.", .WORDS)
    ui.UiTextField(ctx, "Find##add_find", editor.find[:], &editor.find_length, {ui.Grow(), {}})
    if ui.UiScroll(ctx, "##add", {ui.Grow(), ui.Grow()}, {gap = 4}) {
        head: string
        for pass in 0 ..< 2 {
            for entry in PROCEDURES {
                if entry.container == (pass == 0) && !entry.apart { addRow(editor, ctx, "Containers" if pass == 0 else "Widgets", &head, strings.trim_prefix(entry.name, "Ui"), entry.name) }
            }
        }
        for entry in FAMILY_PROCEDURES { addRow(editor, ctx, titleOf(entry.family), &head, strings.trim_prefix(entry.name, "Ui"), entry.name) }
        for document in editor.project.documents {
            for layout in document.layouts {
                if layout.name != editor.interpreter.layout && !layout.state_library { addRow(editor, ctx, "Layouts of the project", &head, layout.name, layout.name) }
            }
        }
        if head == "" { ui.UiLabelDim(ctx, "Nothing has that name", .WORDS) }
    }
}

// One thing that can be added, when it is looked for: by its name or by the one of its group ("audio")
@(private)
addRow :: proc(editor: ^Editor, ctx: ^ui.Context, group: string, head: ^string, title: string, procedure: string) {
    wanted: string = string(editor.find[:editor.find_length])
    if wanted != "" && !ui.UiMatchText(title, wanted) && !ui.UiMatchText(group, wanted) { return }
    if head^ != group {
        head^ = group
        ui.UiText(ctx, "head", group, &SECTION)
    }
    if ui.UiSelectable(ctx, ui.UiFormat(ctx, "%s##add_%s", title, procedure), false, {ui.Grow(), {}}) { RequestInsert(editor, procedure) }
    dragged: bool = ctx.drag.active
    if ui.UiDragSource(ctx, ADD_DRAG, nil) {
        if !dragged {
            clear(&editor.adding)
            append(&editor.adding, procedure)
        }
        ui.UiDragPreview(ctx, title)
    }
}

// The sample values the canvas shows. They are of the editor, not of the source.
@(private)
statePanel :: proc(editor: ^Editor, ctx: ^ui.Context) {
    ui.UiLabelDim(ctx, "Sample values for the canvas. They are not saved into the program.", .WORDS)
    paths: [dynamic]string = make([dynamic]string, context.temp_allocator)
    for path in editor.interpreter.state { append(&paths, path) }
    // a map has no order: by name, so the rows stay where they are
    for i in 1 ..< len(paths) {
        for j := i; j > 0 && paths[j] < paths[j - 1]; j -= 1 { paths[j], paths[j - 1] = paths[j - 1], paths[j] }
    }
    if ui.UiScroll(ctx, "##state", {ui.Grow(), ui.Grow()}, {gap = 5}) {
        for path in paths {
            id: string = ui.UiFormat(ctx, "##value_%s", path)
            if row(ctx, path) {
                switch value in editor.interpreter.state[path] {
                case bool:
                    on: bool = value
                    if ui.UiSwitch(ctx, id, &on) { StateSet(&editor.interpreter, path, on) }
                case f64:
                    number: f32 = f32(value)
                    if ui.UiDrag(ctx, id, &number, 0.02, format = "%.2f", size = {ui.Grow(), {}}) { StateSet(&editor.interpreter, path, f64(number)) }
                case string:
                    if text, changed, _ := textEntry(editor, ctx, id, value, {ui.Grow(), {}}); changed { StateSet(&editor.interpreter, path, text) }
                case SampleList:
                    count: int = value.count
                    if ui.UiInputInt(ctx, id, &count) {
                        StateSet(&editor.interpreter, path, SampleList{clamp(count, 0, 64)})
                        editor.changed = true
                    }
                case ^SampleText: ui.UiLabelDim(ctx, "typed on the canvas")
                case ^Native:
                    // the widget itself changes it, with Use the layout
                    if date := StateNative(&editor.interpreter, path, ui_date.Date); date != nil { ui_date.UiDateField(ctx, id, date, {ui.Grow(), {}}) } else { ui.UiLabelDim(ctx, ui.UiFormat(ctx, "sample of %v", value.value.id)) }
                }
            }
        }
    }
}

// ------------------------------------------------------------------------------------------------------------------------
// The bottom

@(private)
problemsPanel :: proc(editor: ^Editor, ctx: ^ui.Context) {
    if ui.UiPanel(ctx, "problems", {size = {ui.Grow(), ui.Fixed(150)}, direction = .TOP_TO_BOTTOM, padding = ui.PaddingAll(8), gap = 4}, true, &SIDE) {
        if ui.UiScroll(ctx, "##problems", {ui.Grow(), ui.Grow()}, {gap = 2}) {
            if len(editor.problems) == 0 && len(editor.build.lines) == 0 { ui.UiLabelDim(ctx, "No problems") }
            for problem, i in editor.problems {
                if ui.UiSelectable(ctx, ui.UiFormat(ctx, "%s:%d  %s##problem%d", fileName(problem.path), problem.line, problem.text, i), false, {ui.Grow(), {}}) { editor.problem_wanted = i + 1 }
            }
            for line, i in editor.build.lines { ui.UiSelectable(ctx, ui.UiFormat(ctx, "%s##build%d", line, i), false, {ui.Grow(), {}}) }
        }
    }
}

// Selects the element a problem is about
@(private)
problemShow :: proc(editor: ^Editor, problem: Problem) {
    if problem.layout == "" { return }
    if problem.layout != editor.interpreter.layout {
        if !EditorShow(editor, strings.clone(problem.layout, context.temp_allocator)) { return }
    }
    if editor.interpreter.document.path == problem.path { selectPlace(editor, problem.span.start) }
}

@(private)
fileName :: proc(path: string) -> string {
    at: int = max(strings.last_index_byte(path, '/'), strings.last_index_byte(path, '\\'))
    return path[at + 1:]
}

@(private)
statusRow :: proc(editor: ^Editor, ctx: ^ui.Context) {
    if ui.UiPanel(ctx, "status", {size = {ui.Grow(), {}}, direction = .LEFT_TO_RIGHT, padding = ui.PaddingXY(10, 4), gap = 10, align = {y = .CENTER}}, true, &SIDE) {
        broken: int = programBroken(editor)
        text: string = counted(len(editor.problems), "problem") if broken == 0 else ui.UiFormat(ctx, "%s, %d in the program", counted(len(editor.problems), "problem"), broken)
        if ui.UiButton(ctx, "##problems_open", text = text, style = nil) { editor.problems_open = !editor.problems_open }
        if editor.message_length > 0 {
            if editor.message_bad { ui.UiLabelColored(ctx, string(editor.message[:editor.message_length]), {230, 110, 90, 255}) } else { ui.UiLabelDim(ctx, string(editor.message[:editor.message_length])) }
        }
        ui.UiSpacer(ctx)
        if editor.interpreter.problem != "" { ui.UiLabelColored(ctx, ui.UiFormat(ctx, "Not known here: %s", editor.interpreter.problem), {230, 170, 70, 255}) }
        if document := editor.interpreter.document; document != nil { ui.UiLabelDim(ctx, fileName(document.path) if !EditorIsDirty(editor) else unsaved(editor)) }
    }
}

// ------------------------------------------------------------------------------------------------------------------------
// Dialogs

@(private)
dialogs :: proc(editor: ^Editor, ctx: ^ui.Context) {
    if editor.browsing {
        open: bool = true
        if ui.UiModal(ctx, "Open a source file of the project", &open, {ui.Fixed(640), ui.Fixed(480)}) {
            result: fb.Result = fb.UiFileBrowser(ctx, &editor.browser)
            #partial switch result.kind {
            case .OPENED:
                delete(editor.open_wanted)
                editor.open_wanted = strings.clone(fb.PathDirectory(result.path))
                editor.browsing = false
            case .CANCELLED: editor.browsing = false
            }
        }
        if !open {
            fb.FileBrowserCancel(&editor.browser)
            editor.browsing = false
        }
    }
    open: bool = editor.dialog == .SHORTCUTS
    if ui.UiModal(ctx, "Keyboard shortcuts", &open, {ui.Fixed(460), {}}) {
        for shortcut in SHORTCUTS { if row(ctx, shortcut.keys) { ui.UiLabel(ctx, shortcut.text) } }
        if ui.UiButton(ctx, "Close##shortcuts") { open = false }
    }
    if editor.dialog == .SHORTCUTS && !open { editor.dialog = .NONE }

    open = editor.dialog == .ABOUT
    ui_picker.UiAboutDialog(ctx, "About", &open, {name = "ui_editor", version = "1", description = "Opens the layout functions of a program from their source, shows them with the immediate_ui library and writes the changes back."})
    if editor.dialog == .ABOUT && !open { editor.dialog = .NONE }

    open = editor.dialog == .PREFERENCES
    if ui_picker.UiPreferences(ctx, "Preferences", &open, {"Look", "Saving"}, &editor.preference_page, {ui.Fixed(560), ui.Fixed(320)}) {
        switch editor.preference_page {
        case 0:
            ui.UiToggle(ctx, "light", &editor.settings.light, text = "Light editor")
            ui.UiToggle(ctx, "canvas", &editor.canvas_light, text = "Light canvas")
        case 1:
            ui.UiToggle(ctx, "build", &editor.settings.build_after_save, text = "Build the program after saving")
        }
    }
    if editor.dialog == .PREFERENCES && !open {
        editor.dialog = .NONE
        SettingsSave(editor)
    }

    open = editor.dialog == .PROJECT
    if ui.UiModal(ctx, "Project settings", &open, {ui.Fixed(560), {}}) {
        ui.UiLabelDim(ctx, editor.folder)
        if row(ctx, "Build") {
            if text, changed, _ := textEntry(editor, ctx, "##build_command", projectBuild(editor), {ui.Grow(), {}}); changed { projectBuildSet(editor, text) }
        }
        ui.UiLabelDim(ctx, "A command that runs in the folder of the project: odin build . -debug", .WORDS)
        if ui.UiButton(ctx, "Close##project") { open = false }
    }
    if editor.dialog == .PROJECT && !open {
        editor.dialog = .NONE
        SettingsSave(editor)
    }

    ask(editor, ctx, .SAVE_BROKEN, "The program would break", ui.UiFormat(ctx, "It uses %s that the layouts do not have any more: see Problems. Save anyway?", counted(programBroken(editor), "thing")), {"Save", "Cancel"}, proc(editor: ^Editor, button: int) {
        if button == 0 {
            editor.save_anyway = true
            RequestCommand(editor, .SAVE)
        } else { editor.problems_open = true }
    })
    ask(editor, ctx, .SAVE_CONFLICT, "The file is not what it was", "A file was changed on the disk by another program since it was opened. Saving would lose that change.", {"Overwrite", "Read it again", "Cancel"}, proc(editor: ^Editor, button: int) {
        if button == 0 {
            editor.save_over = true
            editor.save_anyway = true
            RequestCommand(editor, .SAVE)
        } else if button == 1 { RequestCommand(editor, .RELOAD_NOW) }
    })
    dirty: bool = EditorIsDirty(editor)
    ask(editor, ctx, .QUIT, "Quit", "Some changes are not saved." if dirty else "Everything is saved.", {"Save and quit", "Quit", "Cancel"} if dirty else {"Quit", "Cancel"}, proc(editor: ^Editor, button: int) {
        if !EditorIsDirty(editor) {
            editor.quit = button == 0
            return
        }
        switch button {
        case 0: RequestCommand(editor, .SAVE_QUIT)
        case 1: editor.quit = true
        }
    })
    ask(editor, ctx, .RELOAD, "Read again from the disk", "The changes that are not saved would be lost.", {"Read again", "Cancel"}, proc(editor: ^Editor, button: int) {
        if button == 0 { RequestCommand(editor, .RELOAD_NOW) }
    })
    ask(editor, ctx, .OPEN, "Open another project", "Some changes are not saved.", {"Save and open", "Open", "Cancel"}, proc(editor: ^Editor, button: int) {
        switch button {
        case 0: RequestCommand(editor, .SAVE_OPEN)
        case 1: editor.open_sure = true
        }
    })
}

// Which files wait for Save: a theme and the layout that is shown are often in two
@(private)
unsaved :: proc(editor: ^Editor) -> string {
    holder: ^Document
    if themeChanged(editor) {
        holder, _ = ThemeIn(&editor.project, nil, editor.project.draft.name)
        if holder == nil { holder = editor.interpreter.document }
    }
    count: int
    names: string
    for document, i in editor.project.documents {
        if document.source == editor.files[i].saved && document != holder { continue }
        count += 1
        names = fileName(document.path) if count == 1 else fmt.tprintf("%s, %s", names, fileName(document.path))
    }
    return fmt.tprintf("Not saved: %s", names if count < 4 else counted(count, "file"))
}

@(private)
ask :: proc(editor: ^Editor, ctx: ^ui.Context, dialog: Dialog, title: string, message: string, buttons: []string, answer: proc(editor: ^Editor, button: int)) {
    open: bool = editor.dialog == dialog
    clicked: int = ui_picker.UiConfirm(ctx, title, &open, message, buttons)
    if editor.dialog != dialog { return }
    if clicked >= 0 {
        editor.dialog = .NONE
        answer(editor, clicked)
    } else if !open { editor.dialog = .NONE }
}
