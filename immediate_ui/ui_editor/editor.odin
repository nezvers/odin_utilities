package ui_editor

// The application: what is open, what is selected, and every change as a request that is carried out at the end of the frame, so nothing the frame is showing goes away under it.
// It draws through a ui.Context and a painter of the host (`EditorFrame`, then `EditorFinish`), so it runs on every framework the ui library has a glue for.

import ui ".."
import ui_default "../default_style"
import fb "../../file_browser"
import ui_tree "../widgets/tree"
import "core:fmt"
import "core:strings"

Command :: enum u8 {
    NONE,
    OPEN, RELOAD, RELOAD_NOW, SAVE, SAVE_ALL, SAVE_QUIT, SAVE_OPEN, PREFERENCES, PROJECT_SETTINGS, QUIT,
    UNDO, REDO, CUT, COPY, PASTE, DUPLICATE, DELETE,
    WRAP_ROW, WRAP_COLUMN, WRAP_BOX, WRAP_IF, WRAP_FOR, ADD_ELSE, UNWRAP, MOVE_UP, MOVE_DOWN, SELECT_PARENT, STYLE_OWN, STYLE_SHARE, THEME, THEME_APPLY, THEME_CLOSE,
    ZOOM_IN, ZOOM_OUT, ZOOM_FULL, ZOOM_FIT, INTERACT,
    BUILD, SHORTCUTS, ABOUT,
}

EditKind :: enum u8 { NONE, PROPERTY, RESET, STYLE, STYLE_RENAME, STYLE_DELETE, INSERT, ARGUMENT, ARGUMENT_RESET, ARGUMENT_FIELD, TEXT_SET, TEXT_ADD, TEXT_MOVE, TEXT_REMOVE, FLOW, FLOW_FIELD, RENAME, MOVE, THEME, THEME_RESET, THEME_OPEN, THEME_COPY, THEME_RENAME, THEME_DELETE, THEME_DEFAULT, THEME_SECTION, WIDGET_LAYOUT }

// A step of the undo of one file
EditorStep :: struct {
    file: int,
    joined: bool,           // one step with the one before it, in another file
    kept: bool,             // it leaves the elements where they are: what is marked stays marked
}

// One change that waits for the end of the frame
Edit :: struct {
    kind: EditKind,
    field: string,              // memory of the frame, as `text`
    text: string,
    place: int,                 // ARGUMENT, ARGUMENT_FIELD: the place of the argument; TEXT_...: which text; MOVE, INSERT: the node it goes before
    parent: int,                // MOVE, INSERT; ARGUMENT_FIELD, FLOW_FIELD: the loop whose element gets the field, NODE_NONE for the state; TEXT_MOVE: where it goes
    refer: int,                 // ARGUMENT: the loop + 1 whose element the widget writes into
    at: bool,                   // INSERT: at `parent` and `place`, not at the selection
    side: int,                  // PROPERTY, ARGUMENT: the one side or corner that was changed + 1, 0: all of it is meant (several.odin)
    type: typeid,
    bytes: [96]u8,              // PROPERTY: the value; ARGUMENT: the size
}

// A file that is open, with what can be undone in it
OpenFile :: struct {
    history: History,
    saved: string,              // the source as it is on the disk
}

// What is selected, by its place in the tree: it stays good over an edit that does not change the tree
Selection :: struct {
    path: [32]i16,
    depth: int,                 // 0: the layout itself
    part: [48]u8,               // "label", "" for the first of the element
    part_length: int,
}

Panel :: enum u8 { LAYERS, ADD, STATE }

Editor :: struct {
    project: Project,
    files: [dynamic]OpenFile,           // one for each document of the project
    program: [dynamic]ProgramFile,      // the sources of the program that has no layouts (the ones with layouts are in the project)
    folder: string,                     // of the project, "" when it was given as text
    contract: Contract,
    problems: [dynamic]Problem,
    interpreter: Interpreter,

    // the layout as the program shows it
    canvas: ui.Context,
    canvas_storage: ui.Storage(4096, 8192, 2048, 65536),
    canvas_style: ui.Style,
    canvas_plain: ui.PartStyles,        // the shared styles before the ones of the project
    canvas_painter: ui_default.Painter,
    canvas_size: ui.Vec2,               // of the screen it shows
    canvas_view: ui.Rect,               // where the canvas is in the window
    canvas_light: bool,
    canvas_themes: [2]ui_default.Theme, // dark and light, with what the project changes
    canvas_metrics: ui.Metrics,         // the ones of the style before the project
    zoom: f32,
    pan: ui.Vec2,
    panning: bool,                      // with the middle button
    pan_from: ui.Vec2,                  // the pan less the pointer, at the press
    fitted: bool,                       // the whole screen of the canvas is kept in view, until the person zooms or moves it
    widget_near: bool,                  // the layout of a widget was opened: the canvas goes near to it once
    interact: bool,                     // the widgets work, nothing is selected
    show_hidden: bool,                  // the selected element is on the canvas although its condition is false or its list is empty
    hover_element: int,                 // NODE_NONE for none

    selection: Selection,
    shared: bool,                       // the inspector changes the shared style, not the one of the element
    shared_only: bool,                  // because there is nothing else to change (sharedOnly)
    theme_open: bool,                   // the inspector shows the theme
    theme_shown: ui_default.Theme,      // the one that is edited, of this frame
    theme_metrics: ui.Metrics,
    style_naming: ui.Id,                       // the style a new name is typed for, by its name. 0: none
    theme_naming: ThemeNaming,                 // a name for a new one is typed
    theme_field: string,                // the one that is first there, a constant
    theme_color: ui.Role,               // whose picker is open
    border_side: int,                   // of the inspector: the side of the border whose color is shown + 1, 0: none
    state_shown: int,                   // of the inspector: 0 normal, else a ui.PartState + 1
    panel: int,
    find: [32]u8,                       // what is looked for in the Add panel
    find_length: int,
    clipboard: string,
    clipboard_count: int,               // the elements in it
    mark_count: int,                    // the elements to mark in the tree when it is made anew, from the selected one on: what an edit of several left together
    marks_kept: [dynamic]ui.Id,         // and the ones an edit leaves where they are, by their keys (several.odin)
    others: []OtherPart,                // memory of the frame: the other selected elements, for the inspector
    element_menu: bool,                   // the menu of the right button, over the layers and the canvas
    element_menu_at: ui.Vec2,
    problems_open: bool,


    // dragging on the canvas
    drag: CanvasDrag,
    frame_before: [dynamic]int,         // FRAME: what was selected before it, which stays
    drag_left: bool,                    // Escape took a drag back in this frame: it does nothing else then
    adding: [dynamic]u8,                // ADD: the name of the proc or the layout

    edit: Edit,
    command: Command,
    argument_typed: ui.Id,              // the argument that is typed as source though it has a control
    argument_focused: bool,             // its field got the keys
    argument_color: ui.Id,              // the color of a struct whose picker is open
    flow_made: bool,                    // a condition or a loop was just put around something: its list opens
    argument_fields: ui.Id,             // the list of the fields of the state that was opened for a plain value
    number_raw: f32,                    // of the number that is dragged, between two steps
    number_held: ui.Id,                 // the one that was pressed last
    number_press: f32,                  // where the pointer went down on it
    number_dragged: bool,               // it moved: else the press is a click, to type
    number_typing: ui.Id,               // the number that is typed, its text is in `fields`
    number_typed: bool,                 // and changed something
    gesture: ui.Id,                     // the edit that is going on: a slider that is dragged is one step of the undo
    gesture_focus: ui.Id,
    steps: [dynamic]EditorStep,         // in order, so undo goes back through all files
    steps_done: int,
    changed: bool,                      // the source changed: the canvas, the tree and the problems are made anew
    layout_wanted: string,
    place_wanted: int,                  // and what to select there: its place in the source + 1
    open_wanted: string,                // a folder
    problem_wanted: int,                // a problem that was clicked + 1

    tree: ui_tree.Tree,
    tree_view: ui_tree.TreeView,
    tree_layout: string,
    tree_closed: map[ui.Id]bool,
    fields: map[ui.Id]^TextEntry,       // texts that are being typed. One by one on the heap: the frame points into them, and a map moves what it holds when it grows

    browser: fb.FileBrowser,
    browser_entries: [4096]fb.Entry,
    browser_names: [262144]u8,
    browsing: bool,

    settings: Settings,
    dialog: Dialog,
    preference_page: int,
    save_anyway: bool,                  // the program breaks, the person knows
    save_over: bool,                    // the file on the disk changed, the person knows
    message: [512]u8,                   // the last thing that was done or did not work, in the bar at the bottom
    message_length: int,
    message_bad: bool,
    build: Build,
    no_disk: bool,                      // opens, saves and builds nothing: random input of a test must not reach the files of the person
    open_asked, open_sure: bool,        // `open_wanted` would drop changes: the person was asked, and said yes
    quit: bool,                         // the host closes the window
}

Dialog :: enum u8 { NONE, PREFERENCES, PROJECT, SHORTCUTS, ABOUT, SAVE_BROKEN, SAVE_CONFLICT, QUIT, OPEN, RELOAD }

@(private)
TextEntry :: struct {
    bytes: [512]u8,
    length: int,
}

ZOOM_LEAST :: 0.1
ZOOM_MOST :: 8.0

// `painter` is a painter of the host: its procs draw the canvas too
EditorInit :: proc(editor: ^Editor, painter: ^ui_default.Painter) {
    editor.canvas_painter = painter^
    editor.canvas_style = ui_default.StyleMake()
    editor.canvas_plain = editor.canvas_style.parts
    editor.canvas_metrics = editor.canvas_style.metrics
    themesMake(editor)
    ui.UiInit(&editor.canvas, &editor.canvas_storage, ui_default.Measure, &editor.canvas_painter)
    editor.canvas_size = {800, 600}
    editor.zoom = 1
    editor.hover_element = NODE_NONE
    ui_tree.TreeInit(&editor.tree)
    ui_tree.TreeViewInit(&editor.tree_view)
    fb.FileBrowserInit(&editor.browser, fb.IoPlatform(), editor.browser_entries[:], editor.browser_names[:])
}

EditorFree :: proc(editor: ^Editor) {
    EditorClose(editor)
    LibraryFree(&editor.project)        // another project that is opened uses it again
    delete(editor.project.documents)
    delete(editor.files)
    delete(editor.program)
    delete(editor.problems)
    delete(editor.steps)
    delete(editor.frame_before)
    delete(editor.adding)
    delete(editor.marks_kept)
    delete(editor.tree_closed)
    for _, entry in editor.fields { free(entry) }
    delete(editor.fields)
    delete(editor.clipboard)
    delete(editor.layout_wanted)
    delete(editor.open_wanted)
    delete(editor.tree_layout)
    InterpreterFree(&editor.interpreter)
    SettingsFree(&editor.settings)
    BuildFree(&editor.build)
}

// Closes what is open, saved or not
EditorClose :: proc(editor: ^Editor) {
    for &file in editor.files {
        HistoryFree(&file.history)
        delete(file.saved)
    }
    clear(&editor.files)
    for file in editor.program {
        delete(file.path)
        delete(file.source)
    }
    clear(&editor.program)
    problemsClear(editor)
    StylesForget(&editor.interpreter)
    StateClear(&editor.interpreter)
    editor.interpreter.document = nil
    for document in editor.project.documents {
        DocumentFree(document)
        free(document)
    }
    clear(&editor.project.documents)
    DraftFree(&editor.project.draft)
    editor.theme_open, editor.theme_naming = false, .NONE
    ContractFree(&editor.contract)
    clear(&editor.steps)
    editor.steps_done = 0
    delete(editor.folder)
    editor.folder = ""
    editor.selection = {}
    editor.changed = true
}

// Adds a source of the project: with layouts or styles in it it is opened, without it is only looked at for what it uses
EditorAdd :: proc(editor: ^Editor, path: string, source: string) {
    if !strings.contains(source, "//ui:") {
        append(&editor.program, ProgramFile{strings.clone(path), strings.clone(source)})
        return
    }
    ProjectAdd(&editor.project, path, source)
    append(&editor.files, OpenFile{saved = strings.clone(source)})
}

// After the sources were added: shows the first layout
EditorOpened :: proc(editor: ^Editor) {
    ContractTake(&editor.contract, &editor.project)
    for document in editor.project.documents {
        if first := layoutFirst(document); first != "" {
            EditorShow(editor, first)
            break
        }
    }
    editor.fitted = true
    editor.changed = true
}

// The first layout of a file that is one of the program, not of a widget
@(private)
layoutFirst :: proc(document: ^Document) -> string {
    for &layout in document.layouts {
        if _, is_widget := WidgetKindOf(&layout); !is_widget { return layout.name }
    }
    return ""
}

// Shows another layout. The sample values that both have stay.
EditorShow :: proc(editor: ^Editor, layout_name: string) -> bool {
    _, was_widget := WidgetKindOf(layoutNow(editor))
    if !InterpreterInit(&editor.interpreter, &editor.project, layout_name, editor.interpreter.document) { return false }
    SampleMake(&editor.interpreter)
    if _, is_widget := WidgetKindOf(layoutNow(editor)); is_widget { editor.widget_near = true } else if was_widget { editor.fitted = true }
    editor.selection = {}
    editor.shared = false
    editor.changed = true
    return true
}

EditorIsDirty :: proc(editor: ^Editor) -> bool {
    if themeChanged(editor) { return true }
    for document, i in editor.project.documents {
        if document.source != editor.files[i].saved { return true }
    }
    return false
}

@(private)
layoutNow :: proc(editor: ^Editor) -> ^LayoutFunction {
    return LayoutFind(editor.interpreter.document, editor.interpreter.layout) if editor.interpreter.document != nil else nil
}

@(private)
fileOf :: proc(editor: ^Editor, document: ^Document) -> int {
    for candidate, i in editor.project.documents {
        if candidate == document { return i }
    }
    return -1
}

@(private)
say :: proc(editor: ^Editor, format: string, args: ..any, bad: bool = false) {
    editor.message_length = len(fmt.bprintf(editor.message[:], format, ..args))
    editor.message_bad = bad
}

// ------------------------------------------------------------------------------------------------------------------------
// The selection

// The selected node; the nearest one above it when an edit took it away. NODE_NONE when nothing is shown.
SelectionNode :: proc(editor: ^Editor) -> int {
    layout: ^LayoutFunction = layoutNow(editor)
    if layout == nil { return NODE_NONE }
    nodes: []Node = editor.interpreter.document.nodes[:]
    at: int = layout.root
    for i in 0 ..< editor.selection.depth {
        child: int = nodes[at].first_child
        for _ in 0 ..< editor.selection.path[i] {
            if child == NODE_NONE { break }
            child = nodes[child].next
        }
        if child == NODE_NONE {
            editor.selection.depth = i
            editor.selection.part_length = 0
            break
        }
        at = child
    }
    return at
}

// Everything that is selected, for the edits of several: the marks of the tree (Ctrl or Shift and a click, there or on the canvas) in the order of the source, else the one node. Memory of the frame.
SelectionNodes :: proc(editor: ^Editor) -> []int {
    nodes: []int = selectionAll(editor)
    return NodesTop(editor.interpreter.document, nodes) if nodes != nil else nil
}

SelectNode :: proc(editor: ^Editor, node: int, part: string = "") {
    document: ^Document = editor.interpreter.document
    if document == nil || node < 0 || node >= len(document.nodes) { return }
    before: Selection = editor.selection
    editor.selection = {}
    for at := node; document.nodes[at].parent != NODE_NONE; at = document.nodes[at].parent { editor.selection.depth += 1 }
    if editor.selection.depth > len(editor.selection.path) {
        editor.selection = before
        return
    }
    level: int = editor.selection.depth
    for at := node; document.nodes[at].parent != NODE_NONE; at = document.nodes[at].parent {
        level -= 1
        for child := document.nodes[document.nodes[at].parent].first_child; child != at; child = document.nodes[child].next { editor.selection.path[level] += 1 }
    }
    editor.selection.part_length = copy(editor.selection.part[:], part)
    if editor.selection == before { return }
    editor.shared = false
    // changes of a theme stay in view until they are applied or dropped
    if editor.theme_open && !themeChanged(editor) { themeClose(editor) }
}

SelectionPart :: proc(editor: ^Editor) -> string {
    return string(editor.selection.part[:editor.selection.part_length])
}

// The first node that starts at a place of the source or after it: what was just put there
@(private)
selectPlace :: proc(editor: ^Editor, place: int) {
    layout: ^LayoutFunction = layoutNow(editor)
    if layout == nil { return }
    document: ^Document = editor.interpreter.document
    if node := nodeFrom(document, layout, place); node != NODE_NONE { SelectNode(editor, node) }
}

// The styles of the selected part, for the inspector
SelectedPart :: proc(editor: ^Editor) -> (part: PartRef, ok: bool) {
    node: int = SelectionNode(editor)
    if node == NODE_NONE { return }
    return nodePart(editor, node, SelectionPart(editor))
}

// The part of an element with a path, "" for its outer one
@(private)
nodePart :: proc(editor: ^Editor, node: int, wanted: string) -> (part: PartRef, ok: bool) {
    found, seen: bool
    for ref, i in editor.interpreter.element_nodes {
        if ref.node != node || ref.document != editor.interpreter.document { continue }
        candidate, has := PartOf(&editor.interpreter, &editor.canvas, i)
        seen ||= candidate.own != nil || candidate.base != nil
        if !has { continue }
        if !found { part, found = candidate, true }
        if wanted == "" || candidate.path == wanted { return candidate, true }
    }
    if !found && nodeIsRow(&editor.interpreter.document.nodes[node]) {
        // it has no style until something is set: then it becomes a box (rowToBox)
        style, _ := rowStyle(&editor.interpreter.document.nodes[node])
        return {from = {editor.interpreter.document, node}, element = elementOf(editor, node), type = ui.BoxStyle, widget_type = ui.BoxStyle, own = rawptr(new_clone(style, context.temp_allocator))}, true
    }
    if !found && !seen { part, found = PartUnseen(&editor.interpreter, &editor.canvas_style.parts, editor.interpreter.document, node) }
    if !found { return }
    // a part that is not on the screen now (the icon of a button without one)
    if wanted != "" && wanted != part.path { partChoose(editor, &part, wanted) }
    return part, true
}

// Another part of the same widget
@(private)
partChoose :: proc(editor: ^Editor, part: ^PartRef, path: string) {
    part.element = NODE_NONE
    if part.style_name != "" {
        if style := styleHeld(&editor.interpreter, part.from.document, part.style_name, part.widget_type); style != nil {
            if place := ValueAt(style, path); place != nil { part.own, part.type, part.path = place.data, place.id, path }
        }
    }
    if part.shared != "" {
        if place := ValueAt(ValueAt(editor.canvas_style.parts, part.shared), path); place != nil { part.base, part.type, part.path = place.data, place.id, path }
    }
}

// ------------------------------------------------------------------------------------------------------------------------
// Requests

// A property of the selected part gets a value
RequestProperty :: proc(editor: ^Editor, field: string, value: any) {
    size: int = type_info_of(value.id).size
    if size > len(editor.edit.bytes) { return }
    editor.edit = {kind = .PROPERTY, field = strings.clone(field, context.temp_allocator), type = value.id}
    copy(editor.edit.bytes[:size], (cast([^]u8)value.data)[:size])
}

// A field of the theme gets a value (theme.odin)
RequestTheme :: proc(editor: ^Editor, path: string, value: any) {
    RequestProperty(editor, path, value)
    editor.edit.kind = .THEME
}

RequestThemeReset :: proc(editor: ^Editor, path: string) {
    editor.edit = {kind = .THEME_RESET, field = strings.clone(path, context.temp_allocator)}
}

RequestArgumentReset :: proc(editor: ^Editor, name: string) {
    editor.edit = {kind = .ARGUMENT_RESET, field = strings.clone(name, context.temp_allocator)}
}

// Gives the selected elements a style of the source by its name, "" takes the one they have away
RequestStyle :: proc(editor: ^Editor, name: string) { editor.edit = {kind = .STYLE, text = strings.clone(name, context.temp_allocator)} }

// Another name for the style of the selected element, everywhere
// Styles that nothing uses go, their names with spaces between them (styles.odin)
RequestStyleDelete :: proc(editor: ^Editor, names: string) { editor.edit = {kind = .STYLE_DELETE, text = strings.clone(names, context.temp_allocator)} }

RequestStyleRename :: proc(editor: ^Editor, name: string) { editor.edit = {kind = .STYLE_RENAME, text = strings.clone(name, context.temp_allocator)} }

RequestReset :: proc(editor: ^Editor, field: string) {
    editor.edit = {kind = .RESET, field = strings.clone(field, context.temp_allocator)}
}

// A new element of a proc of the library, or a call of another layout: into the selected container, else after what is selected
RequestInsert :: proc(editor: ^Editor, procedure: string) {
    editor.edit = {kind = .INSERT, text = strings.clone(procedure, context.temp_allocator)}
}

// The same at a place: into `parent`, before one of its children (NODE_NONE: behind them)
RequestInsertAt :: proc(editor: ^Editor, procedure: string, parent: int, before: int) {
    RequestInsert(editor, procedure)
    editor.edit.at, editor.edit.parent, editor.edit.place = true, parent, before
}

RequestArgument :: proc(editor: ^Editor, place: int, name: string, text: string) {
    editor.edit = {kind = .ARGUMENT, place = place, field = strings.clone(name, context.temp_allocator), text = strings.clone(text, context.temp_allocator)}
}

RequestRename :: proc(editor: ^Editor, name: string) {
    editor.edit = {kind = .RENAME, text = strings.clone(name, context.temp_allocator)}
}

RequestMove :: proc(editor: ^Editor, parent: int, before: int) {
    editor.edit = {kind = .MOVE, parent = parent, place = before}
}

RequestCommand :: proc(editor: ^Editor, command: Command) { editor.command = command }

// Says how an edit of the structure ended
@(private)
sayError :: proc(editor: ^Editor, error: StructureError) {
    switch error {
    case .NONE: editor.message_length = 0
    case .NOT_POSSIBLE: say(editor, "That is not possible here", bad = true)
    case .LOOP_VARIABLE: say(editor, "It uses the variable of the loop it is in, so it has to stay there", bad = true)
    case .HAS_OTHERWISE: say(editor, "The condition has an else: remove the else first", bad = true)
    case .OTHER_FILE: say(editor, "The style is in another file: open a layout of that file to change it", bad = true)
    case .WIDGET_STATE: say(editor, "The layout of a widget has no state for that: only containers, texts and pictures go into it", bad = true)
    case .OTHER_PACKAGE: say(editor, "The theme is in another package, whose names are not known here", bad = true)
    case .SIBLINGS: say(editor, "Only elements of the same container can do that together", bad = true)
    case .UNKNOWN: say(editor, "The canvas cannot work that out: fields of the state, comparisons, && and ||, or a list or a range for a loop", bad = true)
    case .SOURCE: say(editor, "The source would not be valid, nothing was changed", bad = true)
    }
}

@(private)
stepsNote :: proc(editor: ^Editor, before: []int) {
    joined: bool            // what one edit did in several files is one step
    for &file, i in editor.files {
        steps: int = stepCount(&file.history)
        for _ in before[i] ..< steps {
            resize(&editor.steps, editor.steps_done)
            append(&editor.steps, EditorStep{file = i, joined = joined})
            editor.steps_done += 1
            joined = true
        }
        if steps != before[i] { editor.changed = true }
    }
}

@(private)
stepCount :: proc(history: ^History) -> (count: int) {
    for patch in history.patches[:history.done] {
        if !patch.joined { count += 1 }
    }
    return
}

@(private)
stepsTake :: proc(editor: ^Editor) -> []int {
    counts: []int = make([]int, len(editor.files), context.temp_allocator)
    for &file, i in editor.files { counts[i] = stepCount(&file.history) }
    return counts
}

EditorUndo :: proc(editor: ^Editor) -> bool {
    if editor.theme_open && editor.project.draft.done > 0 {
        editor.project.draft.done -= 1
        themesMake(editor)
        return true
    }
    if editor.steps_done == 0 { return false }
    if editor.steps[editor.steps_done - 1].kept { marksKeep(editor) }
    for {
        editor.steps_done -= 1
        step: EditorStep = editor.steps[editor.steps_done]
        Undo(editor.project.documents[step.file], &editor.files[step.file].history)
        if !step.joined || editor.steps_done == 0 { break }
    }
    editor.changed = true
    return true
}

EditorRedo :: proc(editor: ^Editor) -> bool {
    if editor.theme_open && editor.project.draft.done < len(editor.project.draft.edits) {
        editor.project.draft.done += 1
        themesMake(editor)
        return true
    }
    if editor.steps_done == len(editor.steps) { return false }
    if editor.steps[editor.steps_done].kept { marksKeep(editor) }
    for {
        step: EditorStep = editor.steps[editor.steps_done]
        editor.steps_done += 1
        Redo(editor.project.documents[step.file], &editor.files[step.file].history)
        if editor.steps_done == len(editor.steps) || !editor.steps[editor.steps_done].joined { break }
    }
    editor.changed = true
    return true
}

// The edit of this frame. A value that is dragged replaces the step it made in the frame before.
@(private)
editRun :: proc(editor: ^Editor, ctx: ^ui.Context) {
    // the last edit is over when nothing is held and the field it came from has lost the focus
    if editor.gesture != 0 && ctx.active == 0 && (editor.gesture_focus == 0 || ctx.focus != editor.gesture_focus) { editor.gesture = 0 }
    edit: Edit = editor.edit
    editor.edit = {}
    #partial switch edit.kind {
    case .NONE: return
    case .THEME, .THEME_RESET: if editor.theme_open { themeEdit(editor, ctx, &edit) }; return
    case .THEME_OPEN: ThemeShow(editor, "", edit.text); return
    case .THEME_COPY: themeWrite(editor, edit.text); return
    case .STYLE_DELETE: styleDeleteRun(editor, edit.text); editor.gesture = 0; return
    case .STYLE_RENAME: styleRenameRun(editor, edit.text); editor.gesture = 0; return
    case .THEME_RENAME: themeRenameRun(editor, edit.text); return
    case .THEME_DELETE: themeDeleteRun(editor); return
    case .THEME_DEFAULT: themeDefaultMake(editor, edit.text); return
    }
    document: ^Document = editor.interpreter.document
    layout: ^LayoutFunction = layoutNow(editor)
    if layout == nil { return }
    history: ^History = &editor.files[fileOf(editor, document)].history
    layout_name: string = strings.clone(layout.name, context.temp_allocator)
    node: int = SelectionNode(editor)

    // before the edit that goes on is taken back: then the canvas names a style that is gone
    part: PartRef
    part_found: bool
    if edit.kind == .PROPERTY || edit.kind == .RESET { part, part_found = SelectedPart(editor) }

    // a change of a value is one of all selected elements that have it
    keeps: bool = edit.kind == .PROPERTY || edit.kind == .RESET || edit.kind == .ARGUMENT || edit.kind == .ARGUMENT_RESET || edit.kind == .ARGUMENT_FIELD || edit.kind == .STYLE || (edit.kind >= .TEXT_SET && edit.kind <= .TEXT_REMOVE)
    others: []OtherEdit
    nodes: []int
    if keeps {
        marksKeep(editor)
        nodes = selectionAll(editor)
        if part_found && (edit.kind == .PROPERTY || edit.kind == .RESET) { others = othersEdit(editor, &edit, &part) }
    }

    gesture: ui.Id
    if edit.kind == .PROPERTY || edit.kind == .ARGUMENT || edit.kind == .TEXT_SET {
        gesture = ui.IdFromString(fmt.tprintf("%v %v %v %v %v", edit.kind, edit.field, edit.place, editor.shared, editor.selection.path[:editor.selection.depth]))
        if gesture == editor.gesture && editor.steps_done > 0 {
            EditorUndo(editor)
            resize(&editor.steps, editor.steps_done)
        }
    }
    before: []int = stepsTake(editor)
    first_step: int = editor.steps_done
    error: StructureError
    select: bool
    switch edit.kind {
    case .NONE, .STYLE_RENAME, .STYLE_DELETE, .THEME, .THEME_RESET, .THEME_OPEN, .THEME_COPY, .THEME_RENAME, .THEME_DELETE, .THEME_DEFAULT:
    case .THEME_SECTION:
        sectionApply(editor, document, history, layout_name, node, edit.text)
        editor.gesture = 0
        return
    case .PROPERTY:
        value: any = {&edit.bytes, edit.type}
        error = propertyApplyAll(editor, layout_name, node, part, edit.field, value, others) if part_found else .NOT_POSSIBLE
    case .RESET:
        error = propertyApplyAll(editor, layout_name, node, part, edit.field, nil, others) if part_found else .NOT_POSSIBLE
    case .STYLE:
        // the style they had stays, also when nothing has it now: it is in the list, to go back to
        if group, has := styleGroup(editor); !has { error = .NOT_POSSIBLE } else if edit.text == "" { error = StyleTakeOut(document, history, group.nodes) } else { error = StyleShare(editor, document, layout_name, group.nodes, edit.text, drop = false) }
    case .WIDGET_LAYOUT:
        error = widgetLayoutApply(editor, document, WidgetKind(edit.place), edit.text)
    case .INSERT:
        error = insertApply(editor, document, history, layout_name, edit.parent if edit.at else node, edit.text, edit.at, edit.place)
        select = error == .NONE
    case .ARGUMENT, .ARGUMENT_RESET:
        before_all: int = history.done
        if edit.refer > 0 { loopRefer(document, history, edit.refer - 1) }
        error = argumentApplyAll(editor, document, history, node, nodes, &edit)
        if error != .NONE { for history.done > before_all { Undo(document, history) } } else { stepJoin(history, before_all) }
    case .ARGUMENT_FIELD:
        before_all: int = history.done
        edit.text, error = ArgumentFieldAdd(&editor.project, document, history, layout_name, node, edit.place, edit.parent, edit.field)
        if error == .NONE && len(nodes) > 1 {
            // the others that are selected read the same one
            edit.kind = .ARGUMENT
            error = argumentApplyAll(editor, document, history, node, nodes, &edit)
            if error != .NONE { for history.done > before_all { Undo(document, history) } } else { stepJoin(history, before_all) }
        }
    case .TEXT_SET, .TEXT_ADD, .TEXT_MOVE, .TEXT_REMOVE:
        if node != NODE_NONE { error = TextsEdit(document, history, node, edit.field, edit.kind, edit.place, edit.parent, edit.text) }
    case .FLOW:
        if node == NODE_NONE { break }
        error = ConditionSet(document, history, node, edit.text) if document.nodes[node].kind == .BRANCH else LoopSet(document, history, layout_name, node, edit.text)
    case .FLOW_FIELD:
        if node == NODE_NONE { break }
        if document.nodes[node].kind == .LOOP {
            error = loopList(&editor.project, document, history, layout_name, node)
            break
        }
        text: string
        text, error = conditionField(&editor.project, document, history, layout_name, node, edit.parent)
        // what was there stays on the canvas
        if error == .NONE && edit.parent == NODE_NONE { StateSet(&editor.interpreter, text[strings.index_byte(text, '.') + 1:], true) }
    case .RENAME:
        error = NodeRename(document, history, node, edit.text)
    case .MOVE:
        count: int = history.done
        moving: []int = SelectionNodes(editor)
        error = NodesMove(document, history, moving, edit.parent, edit.place)
        select = error == .NONE && history.done > count
        if select && len(moving) > 1 { editor.mark_count = len(moving) }
    }
    stepsNote(editor, before)
    if keeps { for &step in editor.steps[first_step:editor.steps_done] { step.kept = true } }
    sayError(editor, error)
    if select { selectPlace(editor, history.place) }
    if gesture != 0 && error == .NONE { editor.gesture, editor.gesture_focus = gesture, ctx.focus } else { editor.gesture = 0 }
    if ctx.active == 0 && ctx.focus == 0 { editor.gesture = 0 }
}

// Sets a property of the selected part, or takes it out (nil), in its own style or in the shared one, in the file that style is in
@(private)
propertyApply :: proc(editor: ^Editor, layout_name: string, node: int, selected: PartRef, field: string, value: any) -> StructureError {
    part: PartRef = selected
    project: ^Project = &editor.project
    document: ^Document = editor.interpreter.document
    if field == "align_both" && value != nil {
        // both alignments with one click: one step
        both: [2]u8 = value.([2]u8)
        files: []int = make([]int, len(editor.files), context.temp_allocator)
        for &file, i in editor.files { files[i] = file.history.done }
        if error := propertyApply(editor, layout_name, node, part, "align_x", ui.PartAlignX(both[0])); error != .NONE { return error }
        if error := propertyApply(editor, layout_name, node, part, "align_y", ui.PartAlignY(both[1])); error != .NONE { return error }
        for &file, i in editor.files { stepJoin(&file.history, files[i]) }
        return .NONE
    }
    if editor.shared {
        holder, name := SharedStyleName(project, part.shared)
        if holder == nil { holder = document }
        if style_document, style := StyleIn(project, holder, name); style != nil { holder = style_document }
        history: ^History = &editor.files[fileOf(editor, holder)].history
        if value == nil { return .NONE if name != "" && StylePropertyReset(holder, history, strings.clone(name, context.temp_allocator), part.path, field) else .NOT_POSSIBLE }
        return SharedPropertySet(project, holder, history, &part, field, value)
    }
    // the name the source has now: an edit that goes on has just been taken back
    part.style_name = strings.clone(CallStyleName(&document.nodes[node]), context.temp_allocator)
    part.from = {document, node}
    if nodeIsRow(&document.nodes[node]) {
        history: ^History = &editor.files[fileOf(editor, document)].history
        if direction, is_direction := value.(ui.PartFlow); is_direction && field == "direction" { return ContainerDirectionSet(document, history, layout_name, node, direction == .HORIZONTAL) }
        before: int = history.done
        gap: f32 = editor.canvas.elements[part.element].decl.layout.gap if part.element != NODE_NONE else editor.canvas_style.metrics.gap
        style_name, error := rowToBox(document, history, LayoutFind(document, layout_name), node, gap)
        if error != .NONE { return error }
        if value == nil { StylePropertyReset(document, history, style_name, "", field) } else if !StylePropertySet(document, history, style_name, "", field, value) {
            for history.done > before { Undo(document, history) }
            return .SOURCE
        }
        stepJoin(history, before)
        return .NONE
    }
    if part.style_name != "" {
        holder, style := StyleIn(project, document, part.style_name)
        if style == nil { return .NOT_POSSIBLE }
        history: ^History = &editor.files[fileOf(editor, holder)].history
        if value == nil { return .NONE if StylePropertyReset(holder, history, part.style_name, part.path, field) else .NOT_POSSIBLE }
        return .NONE if StylePropertySet(holder, history, part.style_name, part.path, field, value) else .SOURCE
    }
    if value == nil { return .NOT_POSSIBLE }
    return PropertySet(document, &editor.files[fileOf(editor, document)].history, layout_name, &part, field, value)
}

@(private)
insertApply :: proc(editor: ^Editor, document: ^Document, history: ^History, layout_name: string, node: int, procedure: string, at: bool = false, place: int = NODE_NONE) -> StructureError {
    before_all: int = history.done
    parent, before: int = node, NODE_NONE
    if at {
        before = place
    } else if !NodeHolds(&document.nodes[node]) || document.nodes[node].kind == .OTHERWISE && document.nodes[node].body.end == 0 {
        parent, before = document.nodes[node].parent, afterOtherwise(document, document.nodes[node].next)
    }
    layout: ^LayoutFunction = LayoutFind(document, layout_name)
    if _, is_widget := WidgetKindOf(layout); is_widget {
        entry: ^Procedure = procedureFind(procedure)
        if _, made := WidgetKindMade(procedure); entry == nil || entry.field != "" || entry.result || made { return .WIDGET_STATE }
        // beside its box nothing belongs to the widget
        if document.nodes[parent].kind == .ROOT && document.nodes[parent].first_child != NODE_NONE { parent, before = document.nodes[parent].first_child, NODE_NONE }
        if !NodeHolds(&document.nodes[parent]) { return .NOT_POSSIBLE }
    }
    line: bool = procedure == "UiRow" || procedure == "UiColumn"          // a box with a style: a row or a column that can have a background
    text: string
    if procedureFind(procedure) != nil {
        if !line {
            error: StructureError = ElementInsert(&editor.project, document, history, layout_name, parent, before, procedure)
            // a new window is closed: it is looked at all the same
            if error == .NONE && procedureFind(procedure).family == WINDOW_FAMILY { editor.show_hidden = true }
            return error
        }
        text = boxText(document, layout)
    } else {
        // another layout: its state is a field of ours
        _, called := LayoutIn(&editor.project, document, procedure)
        if called == nil || called.name == layout_name || called.state_library { return .NOT_POSSIBLE }
        called_type: string = strings.clone(called.state_type, context.temp_allocator)
        _, state := StructIn(&editor.project, document, layout.state_type)
        if state == nil || StructFind(document, layout.state_type) == nil { return .OTHER_FILE }
        field: string = fieldNameFree(state, strings.to_lower(strings.trim_suffix(procedure, "Layout"), context.temp_allocator))
        if error := StateFieldAdd(document, history, strings.clone(layout.state_type, context.temp_allocator), field, called_type); error != .NONE { return error }
        layout = LayoutFind(document, layout_name)
        text = fmt.tprintf("%s(%s, &%s.%s)", procedure, layout.context_name, layout.state_name, field)
    }
    error: StructureError = NodeInsert(document, history, parent, before, text)
    if error == .NONE && line { error = boxStyled(document, history, layout_name, procedure == "UiRow", editor.canvas_style.metrics.gap) }
    if error != .NONE {
        for history.done > before_all { Undo(document, history) }
        return error
    }
    stepJoin(history, before_all)
    return .NONE
}

@(private)
fieldNameFree :: proc(state: ^StructType, wanted: string) -> string {
    name: string = wanted
    for i := 2; structHas(state.type, name); i += 1 { name = fmt.tprintf("%s_%d", wanted, i) }
    return name
}

@(private)
commandRun :: proc(editor: ^Editor, ctx: ^ui.Context) {
    command: Command = editor.command
    editor.command = .NONE
    if command == .NONE { return }
    editor.gesture = 0
    if editor.no_disk && (command == .OPEN || command == .RELOAD || command == .RELOAD_NOW || command == .SAVE || command == .SAVE_ALL || command == .SAVE_QUIT || command == .SAVE_OPEN || command == .BUILD) { return }
    switch command {
    case .NONE:
    case .OPEN:
        fb.FileBrowserOpenPath(&editor.browser, FILTERS[:])
        editor.browsing = true
        return
    case .RELOAD: if EditorIsDirty(editor) { editor.dialog = .RELOAD } else { EditorReload(editor) }; return
    case .RELOAD_NOW: EditorReload(editor); return
    case .SAVE, .SAVE_ALL: EditorSave(editor); return
    case .SAVE_QUIT: if EditorSave(editor) { editor.quit = true }; return
    case .SAVE_OPEN: if EditorSave(editor) { editor.open_sure = true }; return
    case .PREFERENCES: editor.dialog = .PREFERENCES; return
    case .PROJECT_SETTINGS: editor.dialog = .PROJECT; return
    case .SHORTCUTS: editor.dialog = .SHORTCUTS; return
    case .ABOUT: editor.dialog = .ABOUT; return
    case .QUIT:
        // the window can be closed over a dialog and over the list of files
        if editor.browsing {
            fb.FileBrowserCancel(&editor.browser)
            editor.browsing = false
        }
        if editor.dialog == .PREFERENCES || editor.dialog == .PROJECT { SettingsSave(editor) }
        if EditorIsDirty(editor) { editor.dialog = .QUIT } else { editor.quit = true }
        return
    case .BUILD: BuildStart(editor); return
    case .ZOOM_IN: zoomSet(editor, editor.zoom * 1.25, rectCenter(editor.canvas_view)); return
    case .ZOOM_OUT: zoomSet(editor, editor.zoom / 1.25, rectCenter(editor.canvas_view)); return
    case .ZOOM_FULL: editor.zoom, editor.pan, editor.fitted = 1, {}, false; return
    case .ZOOM_FIT: editor.fitted = true; return
    case .INTERACT: editor.interact = !editor.interact; return
    case .THEME: ThemeShow(editor); return
    case .THEME_APPLY: if themeChanged(editor) { themeWrite(editor) }; return
    case .THEME_CLOSE: themeClose(editor); return
    case .UNDO: if !EditorUndo(editor) { say(editor, "Nothing to undo") }; return
    case .REDO: if !EditorRedo(editor) { say(editor, "Nothing to redo") }; return
    case .CUT, .COPY, .PASTE, .DUPLICATE, .DELETE, .WRAP_ROW, .WRAP_COLUMN, .WRAP_BOX, .WRAP_IF, .WRAP_FOR, .ADD_ELSE, .UNWRAP, .MOVE_UP, .MOVE_DOWN, .SELECT_PARENT, .STYLE_OWN, .STYLE_SHARE:
    }
    document: ^Document = editor.interpreter.document
    layout: ^LayoutFunction = layoutNow(editor)
    node: int = SelectionNode(editor)
    if layout == nil || node == NODE_NONE { return }
    history: ^History = &editor.files[fileOf(editor, document)].history
    before: []int = stepsTake(editor)
    error: StructureError
    select: bool
    nodes: []int = SelectionNodes(editor)
    marks: int                                      // how many are selected afterwards, side by side
    keeps: bool                                     // the elements stay where they are, and marked
    #partial switch command {
    case .SELECT_PARENT:
        if editor.theme_open {
            // a key does not throw work away
            if themeChanged(editor) { say(editor, "The changes of the theme wait: Apply or Cancel", bad = true) } else { themeClose(editor) }
            return
        }
        if editor.selection.part_length > 0 { editor.selection.part_length = 0 } else if parent := document.nodes[node].parent; parent != NODE_NONE { SelectNode(editor, parent) }
        return
    case .COPY, .CUT:
        if document.nodes[nodes[0]].kind == .ROOT { error = .NOT_POSSIBLE; break }
        delete(editor.clipboard)
        editor.clipboard, editor.clipboard_count = strings.clone(NodesText(document, nodes)), len(nodes)
        ui.UiClipboardSet(ctx, editor.clipboard)
        if command == .CUT { error = removeRun(editor, document, history, nodes) }
    case .PASTE:
        text: string = editor.clipboard
        if text == "" { error = .NOT_POSSIBLE; break }
        parent, place: int = node, NODE_NONE
        if !NodeHolds(&document.nodes[node]) { parent, place = document.nodes[node].parent, afterOtherwise(document, document.nodes[node].next) }
        // it may come from another file: the imports of its widgets come with it
        start: int = history.done
        error = familiesOfText(document, history, text)
        if error == .NONE { error = lookImport(document, history, text) }
        if error == .NONE { error = NodeInsert(document, history, parent, place, text) }
        if error != .NONE { for history.done > start { Undo(document, history) } } else { stepJoin(history, start) }
        select, marks = error == .NONE, editor.clipboard_count
    case .DUPLICATE:
        error = NodesDuplicate(document, history, nodes)
        select, marks = error == .NONE, len(nodes)
    case .DELETE: error = removeRun(editor, document, history, nodes)
    case .WRAP_ROW, .WRAP_COLUMN, .WRAP_BOX:
        done: int = history.done
        layout_name: string = strings.clone(layout.name, context.temp_allocator)      // the edit frees the layout
        error = NodesWrap(document, history, nodes, ElementText(document, layout, "UiContainer") if command == .WRAP_BOX else boxText(document, layout))
        if error == .NONE && command != .WRAP_BOX {
            error = boxStyled(document, history, layout_name, command == .WRAP_ROW, editor.canvas_style.metrics.gap)
            if error != .NONE { for history.done > done { Undo(document, history) } }
        }
        select = error == .NONE
    case .WRAP_IF, .WRAP_FOR:
        error = NodesWrap(document, history, nodes, "if true {}") if command == .WRAP_IF else NodesRepeat(document, history, strings.clone(layout.name, context.temp_allocator), nodes)
        select = error == .NONE
        editor.flow_made = select
    case .ADD_ELSE:
        error = ElseAdd(&editor.project, document, history, strings.clone(layout.name, context.temp_allocator), node)
        select = error == .NONE
        // the condition may be true now: what was just made is looked at all the same
        if select { editor.show_hidden = true }
    case .UNWRAP:
        start: int = history.done
        used: []string = importsUsed(document)
        error = NodeUnwrap(document, history, node)
        if error == .NONE {
            length: int = len(document.source)
            if !importsDrop(document, history, used) { error = .SOURCE }
            history.place += len(document.source) - length          // the imports are above it
            stepJoin(history, start)
        }
        if error != .NONE { for history.done > start { Undo(document, history) } }
        select = error == .NONE
    case .MOVE_UP, .MOVE_DOWN:
        error = NodesMoveBy(document, history, nodes, command == .MOVE_DOWN)
        select, marks = error == .NONE, len(nodes)
    case .STYLE_OWN:
        // of the selected ones that have the same style: they keep sharing one
        group, has := styleGroup(editor)
        marksKeep(editor)
        error = StyleSplit(editor, document, strings.clone(layout.name, context.temp_allocator), group.alike) if has else .NOT_POSSIBLE
        editor.shared, keeps = false, true
    case .STYLE_SHARE:
        group, has := styleGroup(editor)
        marksKeep(editor)
        error = StyleShare(editor, document, strings.clone(layout.name, context.temp_allocator), group.nodes, group.style_name) if has && len(group.nodes) > 1 else .NOT_POSSIBLE
        editor.shared, keeps = false, true
    }
    first_step: int = editor.steps_done
    stepsNote(editor, before)
    if keeps { for &step in editor.steps[first_step:editor.steps_done] { step.kept = true } }
    sayError(editor, error)
    if select {
        selectPlace(editor, history.place)
        editor.mark_count = marks if marks > 1 else 0
    }
}

// Takes elements away. What comes after them is selected then, else what is before them, else their container
@(private)
removeRun :: proc(editor: ^Editor, document: ^Document, history: ^History, nodes: []int) -> StructureError {
    first: int = nodes[0]
    left: int               // of the siblings
    if parent := document.nodes[first].parent; parent != NODE_NONE {
        for child := document.nodes[parent].first_child; child != NODE_NONE; child = document.nodes[child].next {
            if !nodesHave(nodes, child) && !(document.nodes[child].kind == .OTHERWISE && nodesHave(nodes, nodeBefore(document, child))) { left += 1 }
        }
    }
    before: Selection = editor.selection
    SelectNode(editor, first)
    after: Selection = editor.selection
    start: int = history.done
    used: []string = importsUsed(document)
    error: StructureError = NodesRemove(document, history, nodes)
    if error == .NONE && !importsDrop(document, history, used) { error = .SOURCE }
    stepJoin(history, start)
    if error != .NONE {
        for history.done > start { Undo(document, history) }
        editor.selection = before
        return error
    }
    if after.depth > 0 {
        level: int = after.depth - 1
        if left == 0 { after.depth = level } else { after.path[level] = min(after.path[level], i16(left - 1)) }
    }
    after.part_length = 0
    editor.selection = after
    return .NONE
}

// ------------------------------------------------------------------------------------------------------------------------
// The frame

// Declares the editor in a frame of `ctx` that is open (after UiBegin). EditorFinish ends the frame.
EditorFrame :: proc(editor: ^Editor, ctx: ^ui.Context) {
    // something was opened between two frames
    if editor.changed {
        canvasPainter(editor, ui_default.PainterOf(ctx))
        changedLayout(editor)
    }
    sharedOnly(editor)
    treeSync(editor)
    // a right press closes it, and opens it again where there is an element
    if ctx.input.right_pressed && ctx.hover_root != ui.UiIdPath("element menu") { editor.element_menu = false }
    shortcutsRead(editor, ctx)
    if ui.UiPanel(ctx, "editor", {size = {ui.Fixed(ctx.screen.x), ui.Fixed(ctx.screen.y)}, direction = .TOP_TO_BOTTOM, exact = true}, false, &WINDOW) {
        menuRow(editor, ctx)
        toolbar(editor, ctx)
        if ui.UiSplit(ctx, "##left_split", min_first = 180, min_second = 420, first_size = 250) {
            if ui.UiSplitFirst(ctx) { leftPanel(editor, ctx) }
            if ui.UiSplitSecond(ctx) {
                if ui.UiSplit(ctx, "##right_split", min_first = 200, min_second = 260, first_size = max(ctx.screen.x - 250 - INSPECTOR_WIDTH, 200)) {
                    if ui.UiSplitFirst(ctx) { canvasPanel(editor, ctx) }
                    if ui.UiSplitSecond(ctx) { inspectorPanel(editor, ctx) }
                }
            }
        }
        if editor.problems_open { problemsPanel(editor, ctx) }
        statusRow(editor, ctx)
    }
    elementMenu(editor, ctx)
    dialogs(editor, ctx)
}

// Lays the frame out, draws the canvas and the editor over it, and then carries out what was asked for. In this order: the texts of the frame point into the source and into what was
// read from it, and an edit frees both.
EditorFinish :: proc(editor: ^Editor, ctx: ^ui.Context, painter: ^ui_default.Painter) {
    ui.UiEnd(ctx)
    // an Escape that closed no list, no menu and no dialog, and left no field
    leaving: bool = ctx.cancel_pending && !editor.browsing && editor.dialog == .NONE
    if editor.drag_left { ctx.cancel_pending, leaving, editor.drag_left = false, false, false }
    if leaving && !editor.interact && (editor.theme_open || editor.selection.depth > 0 || editor.selection.part_length > 0) {
        ctx.cancel_pending, leaving = false, false
        RequestCommand(editor, .SELECT_PARENT)
    }
    canvasPlace(editor, ctx)
    canvasPainter(editor, painter)
    canvasLayout(editor, canvasInput(editor, ctx), ctx.delta_time)
    canvasDraw(editor)
    ui.UiRender(ctx)
    // nothing is left to go out of but the editor: it asks, also when all is saved, since the key is pressed once too often easily. In use the widgets of the canvas come first
    if leaving && ctx.active == 0 && editor.canvas.active == 0 && (!editor.interact || editor.canvas.cancel_pending) {
        ctx.cancel_pending = false
        editor.dialog = .QUIT
    }

    BuildPoll(editor)
    editRun(editor, ctx)
    commandRun(editor, ctx)
    if editor.layout_wanted != "" {
        if editor.interpreter.layout != editor.layout_wanted || editor.place_wanted == 0 { EditorShow(editor, editor.layout_wanted) }
        delete(editor.layout_wanted)
        editor.layout_wanted = ""
        if editor.place_wanted > 0 {
            // from the list of a theme, which stays open
            name: string = strings.clone(editor.project.draft.name, context.temp_allocator)
            selectPlace(editor, editor.place_wanted - 1)
            if !editor.theme_open { ThemeShow(editor, "", name) }
            editor.place_wanted = 0
        }
    }
    if editor.open_wanted != "" {
        if !editor.open_sure && !editor.open_asked && EditorIsDirty(editor) {
            editor.dialog, editor.open_asked = .OPEN, true
        } else if editor.dialog != .OPEN {
            // still unsaved and not sure: the question was closed, or saving stopped at another one
            if !editor.no_disk && (editor.open_sure || !EditorIsDirty(editor)) { EditorOpenFolder(editor, editor.open_wanted) }
            delete(editor.open_wanted)
            editor.open_wanted, editor.open_sure, editor.open_asked = "", false, false
        }
    }
    if editor.problem_wanted > 0 {
        if editor.problem_wanted <= len(editor.problems) { problemShow(editor, editor.problems[editor.problem_wanted - 1]) }
        editor.problem_wanted = 0
    }
    if editor.changed { changedLayout(editor) }
}

// What the canvas has from before is about the old source: its elements name nodes and styles that are gone. It is laid out again, without the clicks of the frame.
@(private)
changedLayout :: proc(editor: ^Editor) {
    changedRead(editor)
    canvasLayout(editor, {mouse_position = {-10000, -10000}}, 0)
}

// The source is not what it was: the values of the styles, new fields of the state, the problems
@(private)
changedRead :: proc(editor: ^Editor) {
    editor.changed = false
    StylesForget(&editor.interpreter)
    editor.canvas_style.parts = editor.canvas_plain
    SharedApply(&editor.project, &editor.canvas_style.parts)
    if _, theme := ThemeIn(&editor.project, nil, editor.project.draft.name); theme == nil && editor.project.draft.done == 0 {
        // the theme that was edited is gone: an undo took it back
        kept: string = strings.clone(ThemeDefaultName(&editor.project))
        delete(editor.project.draft.name)
        editor.project.draft.name = kept
    }
    themesMake(editor)
    if layoutNow(editor) == nil && editor.interpreter.document != nil {
        // the layout got another name or is gone
        for document in editor.project.documents {
            if first := layoutFirst(document); first != "" && EditorShow(editor, strings.clone(first, context.temp_allocator)) { break }
        }
        editor.changed = false
    }
    if layoutNow(editor) != nil { SampleMake(&editor.interpreter) }
    delete(editor.tree_layout)
    editor.tree_layout = ""
    problemsClear(editor)
    program: [dynamic]ProgramFile = make([dynamic]ProgramFile, context.temp_allocator)
    for file in editor.program { append(&program, file) }
    for document in editor.project.documents { append(&program, ProgramFile{document.path, document.source}) }
    for problem in ProblemsFind(&editor.project, &editor.contract, program[:]) {
        kept: Problem = problem
        kept.path, kept.text, kept.layout = strings.clone(problem.path), strings.clone(problem.text), strings.clone(problem.layout)
        append(&editor.problems, kept)
    }
}

@(private)
problemsClear :: proc(editor: ^Editor) {
    for problem in editor.problems {
        delete(problem.path)
        delete(problem.text)
        delete(problem.layout)
    }
    clear(&editor.problems)
}

// Does the program lose something by what is in the source now?
@(private)
programBroken :: proc(editor: ^Editor) -> (count: int) {
    for problem in editor.problems {
        #partial switch problem.kind {
        case .RESULT_LOST, .ELEMENT_LOST, .LAYOUT_LOST, .SIGNATURE, .WIDGET_LOST, .WIDGET_LOOP: count += 1
        }
    }
    return
}

@(private)
counted :: proc(count: int, name: string) -> string { return fmt.tprintf("%d %s%s", count, name, "" if count == 1 else "s") }

@(private)
rectCenter :: proc(rect: ui.Rect) -> ui.Vec2 { return {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5} }
