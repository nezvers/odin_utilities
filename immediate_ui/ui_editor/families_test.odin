#+build !js
package ui_editor

// The widget families: every one is added to a layout by the editor, the source that comes out is an example that is compiled, and both show the same.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:reflect"
import "core:strings"
import "core:testing"
import ui ".."
import ui_default "../default_style"
import icons "../../icon_font"
import ui_chart "../widgets/chart"
import ui_date "../widgets/date"
import ui_dock "../widgets/dock"
import ui_graph "../widgets/graph"
import ui_inspect "../widgets/inspect"
import example "example"

ADDED :: #load("example/added.odin", string)
DASHBOARD :: #load("example/dashboard.odin", string)

// Writes example/added.odin anew after a change of the table: odin test . -define:ADDED_WRITE=true, then look at it and run the tests again
ADDED_WRITE :: #config(ADDED_WRITE, false)

@(private = "file")
EMPTY :: `package ui_editor_example

// One of every widget of the families, as the editor adds it (families_test.odin writes and compares this file).

import ui "../.."

AddedState :: struct {
}

//ui:layout
AddedLayout :: proc(ctx: ^ui.Context, s: ^AddedState) {
    if ui.UiContainer(ctx, "all") {}
}
`

@(private = "file")
FamilyBench :: struct {
    storage: ui.Storage(1024, 2048, 256, 16384),
    ctx: ui.Context,
    style: ui.Style,
    painter: ui_default.Painter,
}

@(private = "file")
familyBenchMake :: proc() -> ^FamilyBench {
    bench: ^FamilyBench = new(FamilyBench)
    bench.style = ui_default.StyleMake()
    bench.painter.theme = ui_default.THEME_DARK
    ui.UiInit(&bench.ctx, &bench.storage, proc(ctx: ^ui.Context, text: string, font_size: f32) -> ui.Vec2 { return {f32(len(text)) * font_size * 0.5, font_size} }, &bench.painter)
    return bench
}

// The sample values of the editor as the state of the program
@(private = "file")
stateInto :: proc(interpreter: ^Interpreter, program: any) {
    for field in reflect.struct_fields_zipped(program.id) {
        path: string = field.name
        place: any = reflect.struct_field_value(program, field)
        switch &value in place {
        case bool: value, _ = interpreter.state[path].(bool)
        case int: value = int(interpreter.state[path].(f64) or_else 0)
        case u16: value = u16(interpreter.state[path].(f64) or_else 0)
        case f32: value = f32(interpreter.state[path].(f64) or_else 0)
        case []string:
            list, _ := interpreter.state[path].(SampleList)
            value = make([]string, list.count, context.temp_allocator)
            for &text, i in value { text, _ = interpreter.state[elementPath(path, i)].(string) }
        case:
            if native, is_native := interpreter.state[path].(^Native); is_native {
                mem.copy(place.data, native.value.data, field.type.size)
            } else if array, is_array := field.type.variant.(^runtime.Type_Info_Array); is_array && array.elem.id == f32 {
                for i in 0 ..< array.count { (cast([^]f32)place.data)[i] = f32(interpreter.state[elementPath(path, i)].(f64) or_else 0) }
            }
        }
    }
}

@(private = "file")
Run :: struct($T: typeid) {
    program: ^T,
    layout: proc(ctx: ^ui.Context, s: ^T),
    interpreter: ^Interpreter,
    compiled, interpreted: ^FamilyBench,
}

@(private = "file")
frameBoth :: proc(t: ^testing.T, run: ^Run($T), input: ui.Input) {
    ui.UiBegin(&run.compiled.ctx, input, 0.4, {900, 5000}, &run.compiled.style)
    run.layout(&run.compiled.ctx, run.program)
    ui.UiEnd(&run.compiled.ctx)
    ui.UiBegin(&run.interpreted.ctx, input, 0.4, {900, 5000}, &run.interpreted.style)
    InterpreterRun(run.interpreter, &run.interpreted.ctx)
    ui.UiEnd(&run.interpreted.ctx)
    expectSame(t, &run.compiled.ctx, &run.interpreted.ctx)
    testing.expect_value(t, run.interpreter.problem, "")
    testing.expect(t, run.compiled.ctx.problems == {}, "the frame has a problem")
}

// Presses and lets go in the middle of an element, then a frame to settle
@(private = "file")
clickBoth :: proc(t: ^testing.T, run: ^Run($T), id: ui.Id, place: ui.Vec2 = {0.5, 0.5}) {
    rect, found := ui.UiElementRect(&run.compiled.ctx, id)
    testing.expect(t, found, "the element to click is not there")
    point: ui.Vec2 = {rect.x + rect.z * place.x, rect.y + rect.w * place.y}
    for step in 0 ..< 4 { frameBoth(t, run, {mouse_position = point, mouse_down = step == 1, mouse_pressed = step == 1, mouse_released = step == 2}) }
}

@(test)
test_every_family_widget_is_added_as_it_compiles_and_shown_the_same :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    document: ^Document = ProjectAdd(&project, "added.odin", EMPTY)
    history: History
    defer HistoryFree(&history)
    for &entry in FAMILY_PROCEDURES {
        done: int = history.done
        before: string = strings.clone(document.source, context.temp_allocator)
        error: StructureError = ElementInsert(&project, document, &history, "AddedLayout", NodePath(document, LayoutFind(document, "AddedLayout"), "all"), NODE_NONE, entry.name)
        testing.expectf(t, error == .NONE, "%s: %v", entry.name, error)
        after: string = strings.clone(document.source, context.temp_allocator)
        // one step
        Undo(document, &history)
        testing.expect_value(t, history.done, done)
        testing.expect_value(t, document.source, before)
        Redo(document, &history)
        testing.expect_value(t, document.source, after)
    }
    for node in document.nodes { testing.expect(t, node.kind != .LOCKED, "a widget came out as code") }
    if ADDED_WRITE { _ = os.write_entire_file(#directory + "example/added.odin", transmute([]u8)document.source) }
    stored, _ := strings.remove_all(ADDED, "\r", context.temp_allocator)
    testing.expect(t, document.source == stored, "example/added.odin is not what the editor writes: see ADDED_WRITE")

    interpreter: Interpreter
    testing.expect(t, InterpreterInit(&interpreter, &project, "AddedLayout"))
    defer InterpreterFree(&interpreter)
    SampleMake(&interpreter)
    program: ^example.AddedState = new(example.AddedState)
    defer free(program)
    stateInto(&interpreter, program^)
    program.shortcuteditor_key_name = sampleKeyName
    program.dock_content = sampleDockContent
    run: Run(example.AddedState) = {program, example.AddedLayout, &interpreter, familyBenchMake(), familyBenchMake()}
    defer { free(run.compiled); free(run.interpreted) }
    // the time a frame took is another one in each
    ui_inspect.UiInspectorFixedTime(&run.compiled.ctx, 0.25)
    ui_inspect.UiInspectorFixedTime(&run.interpreted.ctx, 0.25)
    for _ in 0 ..< 3 { frameBoth(t, &run, {}) }
    // what the widgets change arrives in the state
    clickBoth(t, &run, ui.UiIdPath("all", "trackheader", "M##m"))
    testing.expect(t, program.trackheader_mute, "the click reaches the button")
    mute, _ := interpreter.state["trackheader_mute"].(bool)
    testing.expect_value(t, mute, true)
    clickBoth(t, &run, ui.UiIdPath("all", "xypad"), {0.25, 0.25})
    testing.expect(t, program.xypad[0] < 0.4, "the pad moved")
    for value, i in program.xypad { testing.expect_value(t, f32(interpreter.state[elementPath("xypad", i)].(f64) or_else -1), value) }
    clickBoth(t, &run, ui.UiIdPath("all", "stepgrid"), {0.05, 0.1})
    testing.expect(t, program.stepgrid[0] == 0, "the step is off")
    testing.expect_value(t, f32(interpreter.state["stepgrid[0]"].(f64) or_else -1), 0)
    clickBoth(t, &run, ui.UiIdPath("all", "shortcuteditor"), {0.5, 0.04})
    testing.expect(t, !program.shortcuteditor_listening, "the filter is no chord")
    // the second tab of the right place of the dock, and a node of the graph that is pressed
    dock_id: ui.Id = ui.UiIdPath("all", "dock")
    place: int = ui_dock.DockLeafOf(&program.dock, 2)
    testing.expect_value(t, program.dock.nodes[place].active, StateNative(&interpreter, "dock", ui_dock.Dock).nodes[place].active)
    shown: int = program.dock.nodes[place].active
    clickBoth(t, &run, ui.IdFromIndex(u32(program.dock.nodes[place].panels[1 - shown]), ui.IdFromString("tab", dock_id)))
    testing.expect_value(t, program.dock.nodes[place].active, 1 - shown)
    testing.expect_value(t, StateNative(&interpreter, "dock", ui_dock.Dock).nodes[place].active, 1 - shown)
    clickBoth(t, &run, ui.UiIdPath("all", "graphcanvas"), {(20 + 30) / f32(900), (30 + 10) / f32(240)})
    testing.expect_value(t, ui_graph.GraphSelectedCount(&program.graphcanvas), 1)
    testing.expect_value(t, ui_graph.GraphSelectedCount(StateNative(&interpreter, "graphcanvas", ui_graph.Graph)), 1)

    // the windows, one after the other: open they are the same, and a button in them, or a click outside, closes both
    for window in ([]struct { open: ^bool, path: string, id: ui.Id }{
        {&program.picker_open, "picker_open", ui.IdFromIndex(1, ui.UiIdPath("all", "picker"))},
        {&program.confirm, "confirm", ui.UiIdPath("all", "confirm", "OK")},
        {&program.aboutdialog, "aboutdialog", ui.UiIdPath("all", "aboutdialog", "Close")},
        {&program.welcome, "welcome", ui.UiIdPath("all", "welcome", "Open...")},
        {&program.progressdialog, "progressdialog", ui.UiIdPath("all", "progressdialog", "Cancel")},
        {&program.preferences, "preferences", ui.UiIdPath("all", "preferences", "Close")},
        {&program.whatsnew, "whatsnew", ui.UiIdPath("all", "whatsnew", "Close")},
    }) {
        count: int = run.compiled.ctx.element_count
        window.open^ = true
        StateSet(&interpreter, window.path, true)
        for _ in 0 ..< 3 { frameBoth(t, &run, {}) }
        testing.expectf(t, run.interpreted.ctx.element_count > count, "%s is open", window.path)
        clickBoth(t, &run, window.id)
        open, _ := interpreter.state[window.path].(bool)
        testing.expectf(t, open == window.open^ && open == (window.path == "progressdialog"), "%s is closed by the click", window.path)
        window.open^ = false
        StateSet(&interpreter, window.path, false)
        for _ in 0 ..< 2 { frameBoth(t, &run, {}) }
        testing.expect_value(t, run.interpreted.ctx.element_count, count)
    }
}

@(private = "file")
WINDOWS :: `package p

import ui "utilities:immediate_ui"
import ui_picker "utilities:immediate_ui/widgets/picker"

S :: struct { sure, prefs, on: bool, page, clicked: int }

//ui:layout
L :: proc(ctx: ^ui.Context, s: ^S) {
    if ui.UiContainer(ctx, "box") {
        ui.UiToggle(ctx, "under", &s.on)
        s.clicked = ui_picker.UiConfirm(ctx, "Sure?", &s.sure, "Words", {"Yes", "No"})
        if ui_picker.UiPreferences(ctx, "Prefs", &s.prefs, {"One", "Two"}, &s.page) {
            if s.page == 1 { ui.UiToggle(ctx, "second", &s.on) }
        }
    }
}
`

// The pictures on the buttons come from the list of the call; one the editor cannot read is said and leaves the others
@(test)
test_the_icons_of_the_buttons_of_a_window :: proc(t: ^testing.T) {
    shown :: proc(t: ^testing.T, icons: string) -> (pictures: [2]ui.Icon, problem: string) {
        source, _ := strings.replace(WINDOWS, `{"Yes", "No"}`, fmt.tprintf(`{{"Yes", "No"}}, icons = %s`, icons), 1, context.temp_allocator)
        project: Project
        defer ProjectFree(&project)
        ProjectAdd(&project, "p.odin", source)
        interpreter: Interpreter
        testing.expect(t, InterpreterInit(&interpreter, &project, "L"))
        defer InterpreterFree(&interpreter)
        SampleMake(&interpreter)
        StateSet(&interpreter, "sure", true)
        bench: ^FamilyBench = familyBenchMake()
        defer free(bench)
        for _ in 0 ..< 2 {
            ui.UiBegin(&bench.ctx, {}, 0.1, {800, 600}, &bench.style)
            InterpreterRun(&interpreter, &bench.ctx)
            ui.UiEnd(&bench.ctx)
        }
        for name, i in ([]string{"Yes", "No"}) {
            button, found := ui.UiElementRect(&bench.ctx, ui.UiIdPath("box", "Sure?", name))
            testing.expect(t, found, name)
            for &element in bench.ctx.elements[:bench.ctx.element_count] {
                if element.is_text || element.decl.draw.kind != .PART_ICON || !ui.RectContains(button, {element.rect.x + 1, element.rect.y + 1}) { continue }
                pictures[i] = element.decl.draw.icon
            }
        }
        return pictures, strings.clone(interpreter.problem, context.temp_allocator)
    }
    pictures, problem := shown(t, "{.CHECK, .CLOSE}")
    testing.expect_value(t, pictures, [2]ui.Icon{.CHECK, .CLOSE})
    testing.expect_value(t, problem, "")
    pictures, problem = shown(t, "{.FILE}")
    testing.expect_value(t, pictures, [2]ui.Icon{.FILE, .NONE})
    testing.expect_value(t, problem, "")
    pictures, problem = shown(t, "{ui_default.LucideIcon(.SAVE), .CLOSE}")
    testing.expect_value(t, pictures, [2]ui.Icon{ui_default.LucideIcon(.SAVE), .CLOSE})
    testing.expect_value(t, problem, "")
    pictures, problem = shown(t, "{MINE, .CLOSE}")
    testing.expect_value(t, pictures, [2]ui.Icon{.NONE, .CLOSE})
    testing.expect_value(t, problem, "MINE")
}

// An icon of Lucide is read from its call, each one of the list is what its source says, and the file gets the import with the first one
@(test)
test_an_icon_of_lucide_is_chosen_with_its_import :: proc(t: ^testing.T) {
    list: IconList = iconList()
    testing.expect(t, len(list.icons) > 180 && len(list.icons) == len(list.sources) && len(list.icons) == len(list.labels))
    seen: map[icons.Icon]bool = make(map[icons.Icon]bool, context.temp_allocator)
    for icon, i in list.icons {
        picture: icons.Icon = ui_default.IconToLucide(icon)
        testing.expectf(t, i == 0 || (picture != .NONE && !seen[picture]), "%s is there once, with a picture", list.labels[i])
        seen[picture] = true
    }
    source: string = "package p\n\nimport ui \"utilities:immediate_ui\"\n\nS :: struct { a: bool }\n\n//ui:layout\nL :: proc(ctx: ^ui.Context, s: ^S) {\n    if ui.UiContainer(ctx, \"box\") {\n        s.a = ui.UiButton(ctx, \"save\")\n    }\n}\n"
    editor: ^Editor = new(Editor)
    defer free(editor)
    defer ProjectFree(&editor.project)
    document: ^Document = ProjectAdd(&editor.project, "p.odin", source)
    history: History
    defer HistoryFree(&history)
    for wanted, i in list.icons {
        node: int = NodePath(document, LayoutFind(document, "L"), "box", "save")
        edit: Edit = {kind = .ARGUMENT, place = 4, field = "icon", text = list.sources[i]}
        testing.expect_value(t, argumentApplyAll(editor, document, &history, node, {node}, &edit), StructureError.NONE)
        testing.expect_value(t, strings.contains(document.source, "import ui_default \"utilities:immediate_ui/default_style\""), strings.contains(list.sources[i], "ui_default"))
        icon: ui.Icon = .USER
        testing.expect(t, LiteralInto(icon, ArgumentFind(document.nodes[NodePath(document, LayoutFind(document, "L"), "box", "save")].call, 4, "icon")), list.sources[i])
        testing.expect_value(t, icon, wanted)
        Undo(document, &history)
        testing.expect(t, document.source == source, "one step")
    }
    // the name the file has for the package
    named, _ := strings.replace(source, "\n\nS ::", "\nimport look \"utilities:immediate_ui/default_style\"\n\nS ::", 1, context.temp_allocator)
    given, error := lookText(ProjectAdd(&editor.project, "q.odin", named), "{.CHECK, ui_default.LucideIcon(.SAVE)}")
    testing.expect_value(t, error, StructureError.NONE)
    testing.expect_value(t, given, "{.CHECK, look.LucideIcon(.SAVE)}")
}

// The rows of the icons are those of the buttons, wherever the call has them
@(test)
test_the_buttons_of_a_window_are_known :: proc(t: ^testing.T) {
    source, _ := strings.replace(WINDOWS, `s.clicked = ui_picker.UiConfirm(ctx, "Sure?", &s.sure, "Words", {"Yes", "No"})`, `ui_picker.UiWelcome(ctx, "Hello", &s.sure, {headline = "P", actions = {"New", "Open...", "Import"}})`, 1, context.temp_allocator)
    for text, i in ([]string{WINDOWS, source}) {
        editor: ^Editor = new(Editor)
        defer free(editor)
        defer ProjectFree(&editor.project)
        document: ^Document = ProjectAdd(&editor.project, "p.odin", text)
        testing.expect(t, InterpreterInit(&editor.interpreter, &editor.project, "L"))
        defer InterpreterFree(&editor.interpreter)
        box: int = NodePath(document, LayoutFind(document, "L"), "box")
        buttons: []string = buttonsOf(editor, &document.nodes[document.nodes[document.nodes[box].first_child].next])
        wanted: []string = {"New", "Open...", "Import"} if i == 1 else {"Yes", "No"}
        if !testing.expect_value(t, len(buttons), len(wanted)) { continue }
        for button, k in buttons { testing.expect_value(t, button, wanted[k]) }
    }
    testing.expect_value(t, shortened("Don't save", ICON_LABEL_MOST), "Don't save")
    testing.expect_value(t, shortened("Save all and quit", ICON_LABEL_MOST), "Save all and...")
}

// A closed window is shown while it is selected, or something in it, and the state stays; what it is over can be picked beside it
@(test)
test_a_closed_window_is_shown_while_it_is_selected :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    document: ^Document = ProjectAdd(&project, "p.odin", WINDOWS)
    interpreter: Interpreter
    testing.expect(t, InterpreterInit(&interpreter, &project, "L"))
    defer InterpreterFree(&interpreter)
    SampleMake(&interpreter)
    bench: ^FamilyBench = familyBenchMake()
    defer free(bench)
    layout: ^LayoutFunction = LayoutFind(document, "L")
    box: int = NodePath(document, layout, "box")
    confirm: int = document.nodes[document.nodes[box].first_child].next
    prefs: int = document.nodes[confirm].next
    second: int = document.nodes[document.nodes[prefs].first_child].first_child
    there :: proc(interpreter: ^Interpreter, bench: ^FamilyBench, forced: int) -> (sizes: [3]bool) {
        interpreter.forced = forced
        for _ in 0 ..< 2 {
            ui.UiBegin(&bench.ctx, {}, 0.1, {800, 600}, &bench.style)
            InterpreterRun(interpreter, &bench.ctx)
            ui.UiEnd(&bench.ctx)
        }
        for name, i in ([]ui.Id{ui.UiIdPath("box", "Sure?"), ui.UiIdPath("box", "Prefs"), ui.UiIdPath("box", "Prefs", "second")}) { _, sizes[i] = ui.UiElementRect(&bench.ctx, name) }
        return
    }
    testing.expect_value(t, there(&interpreter, bench, NODE_NONE), [3]bool{false, false, false})
    for owner in interpreter.element_owners { testing.expect(t, owner != confirm && owner != prefs, "a closed window has nothing on the canvas") }
    testing.expect_value(t, there(&interpreter, bench, confirm), [3]bool{true, false, false})
    testing.expect_value(t, interpreter.forced_hidden, confirm)
    for owner, i in interpreter.element_owners {
        if bench.ctx.elements[i].decl.draw.kind == .BACKDROP { testing.expect_value(t, owner, NODE_NONE) }
    }
    testing.expect_value(t, there(&interpreter, bench, prefs), [3]bool{false, true, false})
    testing.expect_value(t, there(&interpreter, bench, second), [3]bool{false, true, true})
    testing.expect_value(t, interpreter.forced_hidden, prefs)
    for path in ([]string{"sure", "prefs"}) {
        open, _ := interpreter.state[path].(bool)
        testing.expect(t, !open, "the value stays")
    }
    // one that is open needs no force
    StateSet(&interpreter, "sure", true)
    testing.expect_value(t, there(&interpreter, bench, confirm), [3]bool{true, false, false})
    testing.expect_value(t, interpreter.forced_hidden, NODE_NONE)
    testing.expect_value(t, interpreter.problem, "")
}

@(test)
test_a_dashboard_is_shown_the_same_and_its_values_change :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    document: ^Document = ProjectAdd(&project, "dashboard.odin", DASHBOARD)
    for node in document.nodes { testing.expect(t, node.kind != .LOCKED, "all of it is understood") }
    interpreter: Interpreter
    testing.expect(t, InterpreterInit(&interpreter, &project, "DashboardLayout"))
    defer InterpreterFree(&interpreter)
    SampleMake(&interpreter)
    program: example.DashboardState
    stateInto(&interpreter, program)
    run: Run(example.DashboardState) = {&program, example.DashboardLayout, &interpreter, familyBenchMake(), familyBenchMake()}
    defer { free(run.compiled); free(run.interpreted) }
    for _ in 0 ..< 3 { frameBoth(t, &run, {}) }
    // a field of a value of the library is read by the layout
    count: int = run.compiled.ctx.element_count
    program.until.year = 2020
    StateNative(&interpreter, "until", ui_date.Date).year = 2020
    frameBoth(t, &run, {})
    testing.expect_value(t, run.interpreted.ctx.element_count, count + 1)
    // the month opens, and its arrow shows another one
    clickBoth(t, &run, ui.UiIdPath("board", "dates", "since"))
    testing.expect(t, run.interpreted.ctx.element_count > count + 30, "the month is open")
    clickBoth(t, &run, ui.UiIdPath("board", "dates", "since"))
    // a bar is picked: a struct and a bool come back
    clickBoth(t, &run, ui.UiIdPath("board", "sales"), {0.56, 0.8})
    testing.expect(t, program.sales_view.picked.series != ui_chart.CHART_NONE, "a bar was picked")
    testing.expect_value(t, StateNative(&interpreter, "sales_view", ui_chart.ChartView).picked, program.sales_view.picked)
    testing.expect_value(t, StateNative(&interpreter, "hit", ui_chart.ChartHit)^, program.hit)
}

// A layout that calls a proc with the name of a widget is not run as one, a family under another name is, and what an edit no longer needs goes
@(test)
test_a_family_is_known_by_its_import :: proc(t: ^testing.T) {
    source :: proc(imports: string, call: string) -> string {
        return fmt.tprintf("package p\n\nimport ui \"utilities:immediate_ui\"\n%s\nS :: struct {{ value: f32 }}\n\n//ui:layout\nL :: proc(ctx: ^ui.Context, s: ^S) {{\n    if ui.UiContainer(ctx, \"box\") {{\n        %s(ctx, \"one\", &s.value)\n    }}\n}}\n", imports, call)
    }
    for wanted in ([]struct { imports, call: string, known: bool }{
        {"", "UiKnob", false},
        {"", "ui_audio.UiKnob", false},
        {"import mine \"../mine\"\nimport ui_audio \"utilities:immediate_ui/widgets/audio\"\n", "mine.UiKnob", false},
        {"import ui_audio \"utilities:immediate_ui/widgets/audio\"\n", "ui_audio.UiKnob", true},
        {"import sound \"utilities:immediate_ui/widgets/audio\"\n", "sound.UiKnob", true},
    }) {
        project: Project
        defer ProjectFree(&project)
        document: ^Document = ProjectAdd(&project, "p.odin", source(wanted.imports, wanted.call))
        box: int = NodePath(document, LayoutFind(document, "L"), "box")
        testing.expectf(t, (document.nodes[document.nodes[box].first_child].kind == .WIDGET) == wanted.known, "%s", wanted.call)
        history: History
        defer HistoryFree(&history)
        testing.expect_value(t, ElementInsert(&project, document, &history, "L", box, NODE_NONE, "UiFader"), StructureError.NONE)
        // the name the file has, and one import
        alias: string = "sound" if strings.has_prefix(wanted.call, "sound") else "ui_audio"
        testing.expect(t, strings.contains(document.source, fmt.tprintf("%s.UiFader(ctx, \"fader\", &s.fader, 0, 1)", alias)), document.source)
        testing.expect_value(t, strings.count(document.source, "immediate_ui/widgets/audio\""), 1)
        // statements of another file bring the import they need, once; it goes when nothing uses it
        for _ in 0 ..< 2 { testing.expect_value(t, familiesOfText(document, &history, "ui_date.UiDateField(ctx, \"day\", &s.day)"), StructureError.NONE) }
        testing.expect_value(t, strings.count(document.source, "import ui_date \"utilities:immediate_ui/widgets/date\""), 1)
        testing.expect(t, importsDrop(document, &history, {"ui_date"}) && !strings.contains(document.source, "ui_date"), document.source)
    }
}

// A picture of the program is not there in the editor: the window has an empty box in its place, as big as the source says, and the call is understood
@(test)
test_a_window_with_a_picture_of_the_program :: proc(t: ^testing.T) {
    wanted: []ui.Vec2 = {{160, 90}, {40, 20}, {}}
    for image, i in ([]string{"s.preview", "{texture = s.number, size = {40, 20}, corners = .RADIUS, radius = 6}", `{size = {40, 20}, name = "a preview"}`}) {
        call: string = fmt.tprintf(`{{"Yes", "No"}}, image = %s`, image)
        about: string = fmt.tprintf("    }\n    ui_picker.UiAboutDialog(ctx, \"About\", &s.prefs, {{name = \"P\", image = %s})\n}", image)
        source, _ := strings.replace(WINDOWS, `{"Yes", "No"}`, call, 1, context.temp_allocator)
        source, _ = strings.replace(source, "page, clicked: int }", "page, clicked: int, preview: ui.Image, number: u32 }", 1, context.temp_allocator)
        source, _ = strings.replace(source, "    }\n}", about, 1, context.temp_allocator)
        project: Project
        defer ProjectFree(&project)
        document: ^Document = ProjectAdd(&project, "p.odin", source)
        testing.expect(t, !document.failed, source)
        interpreter: Interpreter
        testing.expect(t, InterpreterInit(&interpreter, &project, "L"))
        defer InterpreterFree(&interpreter)
        SampleMake(&interpreter)
        for window in ([]string{"sure", "prefs"}) {
            StateSet(&interpreter, "sure", window == "sure")
            StateSet(&interpreter, "prefs", window == "prefs")
            bench: ^FamilyBench = familyBenchMake()
            defer free(bench)
            for _ in 0 ..< 2 {
                ui.UiBegin(&bench.ctx, {}, 0.1, {800, 600}, &bench.style)
                InterpreterRun(&interpreter, &bench.ctx)
                ui.UiEnd(&bench.ctx)
            }
            drawn: ui.Vec2
            for command in ui.UiCommands(&bench.ctx) { if command.kind == .DRAW && command.info.kind == .IMAGE { drawn = {command.info.rect.z, command.info.rect.w} } }
            if i == 1 {
                for command in ui.UiCommands(&bench.ctx) { if command.kind == .DRAW && command.info.kind == .IMAGE { testing.expect(t, command.info.cursor == int(ui.ImageCorners.RADIUS) && command.info.actual == 6) } }
            }
            size: ui.Vec2 = {72, 41} if i == 0 && window == "prefs" else {152, 86} if i == 0 else wanted[i]          // the room of each window
            testing.expectf(t, drawn == size, "%s with %s: %v", window, image, drawn)
            testing.expectf(t, interpreter.problem == "", "%s with %s: %s", window, image, interpreter.problem)
        }
    }
}
