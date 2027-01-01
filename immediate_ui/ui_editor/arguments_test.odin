#+build !js
package ui_editor

// The arguments of a call: the table against the source of the library, taking one out, the values as source, and that every widget lives with any number.

import ui ".."
import ui_default "../default_style"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

// The sources of the library, to compare the table with
@(private = "file") CORE := #load_directory("..")
@(private = "file") AUDIO := #load_directory("../widgets/audio")
@(private = "file") CHART := #load_directory("../widgets/chart")
@(private = "file") COLOR := #load_directory("../widgets/color")
@(private = "file") DATE := #load_directory("../widgets/date")
@(private = "file") DOCK := #load_directory("../widgets/dock")
@(private = "file") GRAPH := #load_directory("../widgets/graph")
@(private = "file") INSPECT := #load_directory("../widgets/inspect")
@(private = "file") PICKER := #load_directory("../widgets/picker")
@(private = "file") RICH := #load_directory("../widgets/rich")
@(private = "file") SHORTCUT := #load_directory("../widgets/shortcut")
@(private = "file") TERMINAL := #load_directory("../widgets/terminal")
@(private = "file") TEXT := #load_directory("../widgets/text")
@(private = "file") TIMELINE := #load_directory("../widgets/timeline")
@(private = "file") TREE := #load_directory("../widgets/tree")

@(private = "file")
sourcesOf :: proc(family: string) -> []runtime.Load_Directory_File {
    switch family {
    case "audio": return AUDIO
    case "chart": return CHART
    case "color": return COLOR
    case "date": return DATE
    case "dock": return DOCK
    case "graph": return GRAPH
    case "inspect": return INSPECT
    case "picker": return PICKER
    case "rich": return RICH
    case "shortcut": return SHORTCUT
    case "terminal": return TERMINAL
    case "text": return TEXT
    case "timeline": return TIMELINE
    case "tree": return TREE
    }
    return CORE
}

// The arguments between the brackets, apart: "size: Size = {}"
@(private = "file")
parametersOf :: proc(files: []runtime.Load_Directory_File, name: string) -> []string {
    head: string = fmt.tprintf("\n%s :: proc(", name)
    result: [dynamic]string = make([dynamic]string, context.temp_allocator)
    for file in files {
        text: string = string(file.data)
        found: int = strings.index(text, head)
        if found < 0 { continue }
        text = text[found + len(head):]
        depth, start: int
        quoted: bool
        for i := 0; i < len(text); i += 1 {
            switch text[i] {
            case '\\': i += 1
            case '"': quoted = !quoted
            case '(', '{', '[': if !quoted { depth += 1 }
            case ')', '}', ']':
                if quoted { continue }
                depth -= 1
                if depth < 0 {
                    append(&result, strings.trim_space(text[start:i]))
                    return result[:]
                }
            case ',':
                if quoted || depth > 0 { continue }
                append(&result, strings.trim_space(text[start:i]))
                start = i + 1
            }
        }
    }
    return nil
}

@(private = "file")
tableCheck :: proc(t: ^testing.T, table: []Procedure) {
    for &entry in table {
        if entry.signature == nil {
            testing.expect(t, entry.apart, entry.name)
            continue
        }
        parameters: []string = parametersOf(sourcesOf(entry.family), entry.name)
        if !testing.expectf(t, len(parameters) == ArgumentCount(&entry), "%s is not found in the library", entry.name) { continue }
        for parameter, place in parameters {
            about: Argument = ArgumentAt(&entry, place)
            testing.expectf(t, strings.has_prefix(parameter, fmt.tprintf("%s: ", about.name)), "%s: %s is not %s", entry.name, parameter, about.name)
            at: int = strings.index(parameter, " = ")
            testing.expectf(t, about.optional == (at >= 0) && about.default == (parameter[at + 3:] if at >= 0 else ""), "%s: %s, the table has %q", entry.name, parameter, about.default)
        }
        for ignored in entry.ignored {
            found: bool
            for place in 1 ..< ArgumentCount(&entry) { if ArgumentAt(&entry, place).name == ignored { found = true } }
            testing.expectf(t, found, "%s has no argument %s", entry.name, ignored)
        }
        if entry.style != nil { testing.expectf(t, ArgumentAt(&entry, entry.style_argument).name == "style", "%s: the place of the style", entry.name) }
    }
}

@(test)
test_the_table_of_the_procs_has_the_defaults_of_the_library :: proc(t: ^testing.T) {
    tableCheck(t, PROCEDURES[:])
    tableCheck(t, FAMILY_PROCEDURES[:])
}

@(private = "file")
KNOBS :: `package a
import ui "../.."
import ui_audio "../../widgets/audio"
State :: struct { gain: f32 }
//ui:layout
L :: proc(ctx: ^ui.Context, s: ^State) {
    if ui.UiContainer(ctx, "all") {
        ui_audio.UiKnob(ctx, "gain", &s.gain, 0, 10, 5, {ui.Fixed(60), {}}, "%.1f", disabled = true)
    }
}
`

@(test)
test_an_argument_is_taken_out_and_the_others_keep_their_meaning :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    document: ^Document = ProjectAdd(&project, "knobs.odin", KNOBS)
    history: History
    defer HistoryFree(&history)
    take :: proc(t: ^testing.T, document: ^Document, history: ^History, name: string, wanted: string, loc := #caller_location) {
        testing.expect_value(t, ArgumentTakeOut(document, history, NodePath(document, LayoutFind(document, "L"), "all", "gain"), name), StructureError.NONE, loc = loc)
        testing.expect(t, strings.contains(document.source, wanted), document.source, loc = loc)
        Undo(document, history)
        testing.expect(t, document.source == KNOBS, "one step", loc = loc)
    }
    take(t, document, &history, "disabled", `&s.gain, 0, 10, 5, {ui.Fixed(60), {}}, "%.1f")`)
    take(t, document, &history, "format", `&s.gain, 0, 10, 5, {ui.Fixed(60), {}}, disabled = true)`)
    // the ones behind it are found by their place: they need their names then
    take(t, document, &history, "maximum", `&s.gain, 0, default_value = 5, size = {ui.Fixed(60), {}}, format = "%.1f", disabled = true)`)
    take(t, document, &history, "default_value", `&s.gain, 0, 10, size = {ui.Fixed(60), {}}, format = "%.1f", disabled = true)`)
    node: int = NodePath(document, LayoutFind(document, "L"), "all", "gain")
    testing.expect_value(t, ArgumentTakeOut(document, &history, node, "nothing"), StructureError.NOT_POSSIBLE)
}

@(test)
test_values_of_arguments_are_written_as_a_person_would :: proc(t: ^testing.T) {
    testing.expect_value(t, numberText(0.3), "0.3")
    testing.expect_value(t, numberText(-0.0001), "0")
    testing.expect_value(t, numberText(100), "100")
    testing.expect_value(t, numberText(-2.25), "-2.25")
    testing.expect_value(t, sizeSource({ui.Fixed(90), {}}, "ui."), "{ui.Fixed(90), {}}")
    testing.expect_value(t, sizeSource({ui.Grow(0, 300), ui.Percent(0.5)}, "gui."), "{gui.Grow(0, 300), gui.Percent(0.5)}")
    testing.expect_value(t, sizeSource({ui.Grow(20), ui.Fit(0, 5)}, ""), "{Grow(20), Fit(0, 5)}")
    // the marks of the language stay, what is none stays a backslash
    testing.expect_value(t, textSource(`# Title\n\x1b[32m`), `"# Title\n\x1b[32m"`)
    testing.expect_value(t, textSource(`C:\dir "a" \x1`), `"C:\\dir \"a\" \\x1"`)
    testing.expect_value(t, textSource(`end\`), `"end\\"`)
    pair: ui.Vec2
    testing.expect(t, defaultInto(pair, "{0.5, 0.25}") && pair == {0.5, 0.25})
    number: f32
    testing.expect(t, !defaultInto(number, "-ui.INFINITE") && defaultInto(number, "-1") && number == -1)
}

// The arguments of a proc behind the context, with the fields of the structs among them
@(private = "file")
argumentsAll :: proc(entry: ^Procedure) -> []Argument {
    all: [dynamic]Argument = make([dynamic]Argument, context.temp_allocator)
    for place in 1 ..< ArgumentCount(entry) {
        about: Argument = ArgumentAt(entry, place)
        append(&all, about)
        if held := structOfArgument(about); held != nil { for i in 0 ..< int(held.field_count) { append(&all, argumentField(about, held, i)) } }
    }
    return all[:]
}

// Says each number before it is tried: which one stops the program
@(private = "file")
TRACE_NUMBERS :: #config(TRACE_NUMBERS, false)

// A number that is dragged passes zero, the negative ones and big ones: no widget may stop the editor
@(test)
test_every_widget_lives_with_any_number :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    document: ^Document = ProjectAdd(&project, "numbers.odin", "package a\nimport ui \"../..\"\nState :: struct {\n}\n//ui:layout\nL :: proc(ctx: ^ui.Context, s: ^State) {\n    if ui.UiContainer(ctx, \"all\") {}\n}\n")
    history: History
    defer HistoryFree(&history)
    names: [dynamic]string = make([dynamic]string, context.temp_allocator)
    for table in ([][]Procedure{PROCEDURES[:], FAMILY_PROCEDURES[:]}) {
        for &entry in table {
            numbers: bool
            for about in argumentsAll(&entry) {
                if (about.type == f32 || about.type == int) && !about.ignored { numbers = true }
            }
            if !numbers || entry.apart { continue }
            error: StructureError = ElementInsert(&project, document, &history, "L", NodePath(document, LayoutFind(document, "L"), "all"), NODE_NONE, entry.name)
            testing.expectf(t, error == .NONE, "%s: %v", entry.name, error)
            append(&names, entry.name)
        }
    }
    testing.expect(t, len(names) > 12)
    storage: ^ui.Storage(1024, 2048, 256, 16384) = new(ui.Storage(1024, 2048, 256, 16384))
    defer free(storage)
    ctx: ^ui.Context = new(ui.Context)
    defer free(ctx)
    style: ui.Style = ui_default.StyleMake()
    painter: ui_default.Painter = {
        theme = ui_default.THEME_DARK, fill_rect = proc(painter: ^ui_default.Painter, rect: ui.Rect, color: ui.Color) {}, fill_polygon = proc(painter: ^ui_default.Painter, points: []ui.Vec2, color: ui.Color) {},
        draw_text = proc(painter: ^ui_default.Painter, text: string, position: ui.Vec2, size: f32, color: ui.Color) {},
        measure_text = proc(painter: ^ui_default.Painter, text: string, size: f32) -> ui.Vec2 { return {f32(len(text)) * size * 0.5, size} },
    }
    ui.UiInit(ctx, storage, proc(ctx: ^ui.Context, text: string, font_size: f32) -> ui.Vec2 { return {f32(len(text)) * font_size * 0.5, font_size} }, &painter)
    for name in names {
        entry: ^Procedure = procedureFind(name)
        for about in argumentsAll(entry) {
            if (about.type != f32 && about.type != int) || about.ignored { continue }
            for number in ([]string{"0", "-1", "-5000", "0.001", "1", "1000000"}) {
                if about.type == int && number == "0.001" { continue }
                node: int = NODE_NONE
                for &candidate, i in document.nodes { if candidate.procedure == name { node = i } }
                testing.expect_value(t, ArgumentSet(document, &history, node, about.place, about.name, number), StructureError.NONE)
                if TRACE_NUMBERS { fmt.println(name, about.name, number) }
                interpreter: Interpreter
                testing.expect(t, InterpreterInit(&interpreter, &project, "L"))
                SampleMake(&interpreter)
                for frame in 0 ..< 3 {
                    ui.UiBegin(ctx, {mouse_position = {60, f32(40 + frame * 30)}, mouse_down = frame == 1, mouse_pressed = frame == 1}, 0.016, {800, 6000}, &style)
                    InterpreterRun(&interpreter, ctx)
                    ui.UiEnd(ctx)
                    ui.UiRender(ctx)
                }
                InterpreterFree(&interpreter)
                Undo(document, &history)
            }
        }
    }
}

// Writes what the test below makes of every widget, to compile it by hand: a file in a folder beside this one (`-define:FIELDS_WRITE=<path>`)
@(private = "file")
FIELDS_WRITE :: #config(FIELDS_WRITE, "")

// A new field for each pointer, each list and each plain value of every widget: the source names it in the right form, the canvas can show it, and it is one step
@(test)
test_every_pointer_and_value_can_get_a_new_field :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    document: ^Document = ProjectAdd(&project, "fields.odin", "package fields\nimport ui \"../..\"\nState :: struct {\n}\n//ui:layout\nL :: proc(ctx: ^ui.Context, s: ^State) {\n    if ui.UiContainer(ctx, \"all\") {}\n}\n")
    history: History
    defer HistoryFree(&history)
    made: int
    for table in ([][]Procedure{PROCEDURES[:], FAMILY_PROCEDURES[:]}) {
        for &entry in table {
            if entry.apart || entry.signature == nil { continue }
            inserted: bool
            for about in argumentsAll(&entry) {
                if about.ignored || about.name == "style" || about.name == "base" || !(argumentPoints(about) || argumentReads(about)) { continue }
                if !inserted { testing.expect_value(t, ElementInsert(&project, document, &history, "L", NodePath(document, LayoutFind(document, "L"), "all"), NODE_NONE, entry.name), StructureError.NONE) }
                inserted = true
                node: int = NODE_NONE
                for &candidate, i in document.nodes { if candidate.procedure == entry.name { node = i } }
                before: string = strings.clone(document.source, context.temp_allocator)
                steps: int = history.done
                _, error := ArgumentFieldAdd(&project, document, &history, "L", node, about.place, name = about.name)
                testing.expectf(t, error == .NONE, "%s %s: %v", entry.name, about.name, error)
                for patch in history.patches[steps + 1:history.done] { testing.expect(t, patch.joined, entry.name) }
                after: string = strings.clone(document.source, context.temp_allocator)
                for history.done > steps { Undo(document, &history) }
                testing.expect(t, document.source == before, entry.name)
                for history.done < len(history.patches) { Redo(document, &history) }
                testing.expect(t, document.source == after, entry.name)
                made += 1
            }
        }
    }
    testing.expect(t, made > 130, fmt.tprint(made))
    if FIELDS_WRITE != "" { testing.expect(t, os.write_entire_file(FIELDS_WRITE, transmute([]u8)document.source) == nil) }
    fieldsRun(t, &project)
}

// Draws the layout and expects no complaint of the interpreter
@(private = "file")
fieldsRun :: proc(t: ^testing.T, project: ^Project) {
    storage: ^ui.Storage(1024, 2048, 256, 16384) = new(ui.Storage(1024, 2048, 256, 16384))
    defer free(storage)
    ctx: ^ui.Context = new(ui.Context)
    defer free(ctx)
    style: ui.Style = ui_default.StyleMake()
    ui.UiInit(ctx, storage, proc(ctx: ^ui.Context, text: string, font_size: f32) -> ui.Vec2 { return {f32(len(text)) * font_size * 0.5, font_size} })
    interpreter: Interpreter
    defer InterpreterFree(&interpreter)
    testing.expect(t, InterpreterInit(&interpreter, project, "L"))
    SampleMake(&interpreter)
    for _ in 0 ..< 2 {
        ui.UiBegin(ctx, {}, 0.016, {800, 6000}, &style)
        InterpreterRun(&interpreter, ctx)
        ui.UiEnd(ctx)
        testing.expect_value(t, interpreter.problem, "")
    }
}

@(private = "file")
STATE_FIELDS :: `package a
import ui "../.."
import ui_date "../../widgets/date"
State :: struct {
    bold, italic: bool,
    size: f32,
    names: []string,
    more: [4]string,
    grown: [dynamic]string,
    day: ui_date.Date,
}
//ui:layout
L :: proc(ctx: ^ui.Context, s: ^State) {
    ui.UiMenuItem(ctx, "Bold text##2")
    ui.UiMenuItem(ctx, "for")
    ui.UiToggle(ctx, "switch", &s.bold)
    ui.UiTextField(ctx, "email", nil, nil)
}
`

@(test)
test_the_fields_that_fit_an_argument :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    document: ^Document = ProjectAdd(&project, "state.odin", STATE_FIELDS)
    history: History
    defer HistoryFree(&history)
    fitting :: proc(document: ^Document, procedure: string, name: string) -> string {
        entry: ^Procedure = procedureFind(procedure)
        about: Argument
        for place in 1 ..< ArgumentCount(entry) { if one := ArgumentAt(entry, place); one.name == name { about = one } }
        found: [dynamic]string = make([dynamic]string, context.temp_allocator)
        for field in StructFind(document, "State").type.fields.list {
            for field_name in field.names { if source := fieldSource(document, about, field.type, fmt.tprintf("s.%s", lastName(field_name))); source != "" { append(&found, source) } }
        }
        return strings.join(found[:], " ", context.temp_allocator)
    }
    testing.expect_value(t, fitting(document, "UiMenuItem", "checked"), "&s.bold &s.italic")
    testing.expect_value(t, fitting(document, "UiSlider", "value"), "&s.size")
    testing.expect_value(t, fitting(document, "UiDropdown", "options"), "s.names s.more[:] s.grown[:]")
    testing.expect_value(t, fitting(document, "UiDateField", "date"), "&s.day")
    testing.expect_value(t, fitting(document, "UiTextField", "buffer"), "")
    testing.expect_value(t, fitting(document, "UiButton", "disabled"), "s.bold s.italic")
    testing.expect_value(t, fitting(document, "UiSlider", "maximum"), "s.size")
    testing.expect_value(t, fitting(document, "UiSlider", "format"), "")
    // the names
    first: int = LayoutFind(document, "L").root
    first = document.nodes[first].first_child
    checked: Argument = ArgumentAt(procedureFind("UiMenuItem"), 3)
    value: Argument = ArgumentAt(procedureFind("UiToggle"), 2)
    testing.expect_value(t, fieldNameFor(&document.nodes[first], checked), "bold_text_checked")
    testing.expect_value(t, fieldNameFor(&document.nodes[document.nodes[first].next], value), "for_value")
    email: ^Node = &document.nodes[NodePath(document, LayoutFind(document, "L"), "email")]
    testing.expect_value(t, fieldNameFor(email, ArgumentAt(procedureFind("UiTextField"), 2)), "email")
    testing.expect_value(t, fieldNameFor(email, ArgumentAt(procedureFind("UiTextField"), 3)), "email_length")
    _, error := ArgumentFieldAdd(&project, document, &history, "L", first, 3)
    testing.expect_value(t, error, StructureError.NONE)
    testing.expect(t, strings.contains(document.source, "    bold_text_checked: bool,\n}") && strings.contains(document.source, `"Bold text##2", checked = &s.bold_text_checked)`), document.source)
    // a value is read, not pointed at
    _, error = ArgumentFieldAdd(&project, document, &history, "L", first, 2)
    testing.expect(t, error == .NONE && strings.contains(document.source, "    bold_text_shortcut: string,\n}") && strings.contains(document.source, "shortcut = s.bold_text_shortcut"), document.source)
    _, error = ArgumentFieldAdd(&project, document, &history, "L", first, 1)
    testing.expect_value(t, error, StructureError.NOT_POSSIBLE)
    // and is written out again as it was
    for pair in ([]struct { value: Value, type: typeid, text: string }{{true, bool, "true"}, {nil, bool, "false"}, {f64(0.25), f32, "0.25"}, {f64(3), int, "3"}, {"a \"b\"", string, `"a \"b\""`}, {nil, string, `""`}, {nil, int, "0"}}) {
        testing.expect_value(t, valueText(pair.value, {type = pair.type}), pair.text)
    }
}

@(private = "file")
LOOPS :: `package a
import ui "../.."
Part :: struct { label: string, on: bool }
Track :: struct {
    name: string,
    mute: bool,
    parts: [dynamic]Part,
}
Inner :: struct { tracks: []Track }
State :: struct {
    title: string,
    names: []string,
    inner: Inner,
}
//ui:layout
L :: proc(ctx: ^ui.Context, s: ^State) {
    for track, i in s.inner.tracks {
        ui.UiText(ctx, "a", "A")
        ui.UiToggle(ctx, "b", nil, text = "B")
        for &part, i in track.parts {
            ui.UiText(ctx, "c", "C")
        }
    }
    for name in s.names {
        ui.UiText(ctx, "d", "D")
    }
    for row in 0 ..< 3 {
        ui.UiRadio(ctx, "e", nil, 0)
    }
    ui.UiText(ctx, "f", "F")
}
`

// In a loop its element is offered first, where its name is known, and a widget that writes into it gets it by reference
@(test)
test_the_fields_of_the_element_of_a_loop :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    document: ^Document = ProjectAdd(&project, "loops.odin", LOOPS)
    history: History
    defer HistoryFree(&history)
    named :: proc(document: ^Document, name: string) -> int {
        for &node, i in document.nodes { if node.name == name { return i } }
        return NODE_NONE
    }
    argument :: proc(document: ^Document, node: int, name: string) -> Argument {
        entry: ^Procedure = ProcedureOf(&document.nodes[node])
        for place in 1 ..< ArgumentCount(entry) { if one := ArgumentAt(entry, place); one.name == name { return one } }
        return {}
    }
    offered :: proc(project: ^Project, document: ^Document, name: string, about: string, others: ..string) -> string {
        node: int = named(document, name)
        nodes: [dynamic]int = make([dynamic]int, context.temp_allocator)
        append(&nodes, node)
        for other in others { append(&nodes, named(document, other)) }
        options: [dynamic]FieldOption = make([dynamic]FieldOption, context.temp_allocator)
        fieldsOffered(project, document, LayoutFind(document, "L"), node, nodes[:], argument(document, node, about), &options)
        texts: [dynamic]string = make([dynamic]string, context.temp_allocator)
        for option in options { append(&texts, option.label if option.adds else (fmt.tprintf("%s (by reference)", option.source) if option.refer else option.source)) }
        return strings.join(texts[:], ", ", context.temp_allocator)
    }
    testing.expect_value(t, offered(&project, document, "a", "text"), "track.name, s.title, New field of track, New field")
    testing.expect_value(t, offered(&project, document, "b", "value"), "&track.mute (by reference), New field of track, New field")
    testing.expect_value(t, offered(&project, document, "c", "text"), "part.label, track.name, s.title, New field of part, New field of track, New field")
    testing.expect_value(t, offered(&project, document, "d", "text"), "name, s.title, New field")
    testing.expect_value(t, offered(&project, document, "e", "option"), "row, New field")
    testing.expect_value(t, offered(&project, document, "f", "text"), "s.title, New field")
    // a name of a loop only for what is all in it
    testing.expect_value(t, offered(&project, document, "c", "text", "a"), "track.name, s.title, New field of track, New field")
    testing.expect_value(t, offered(&project, document, "a", "text", "f"), "s.title, New field")
    // where the sample value is
    node: int = named(document, "c")
    testing.expect_value(t, loopElement(&project, document, LayoutFind(document, "L"), document.nodes[node].parent).path, "inner.tracks[0].parts[0]")

    // a new field in the element, and the loop gives it by reference: one step
    node = named(document, "b")
    text, error := ArgumentFieldAdd(&project, document, &history, "L", node, 2, document.nodes[node].parent)
    testing.expect_value(t, error, StructureError.NONE)
    testing.expect_value(t, text, "&track.b")
    testing.expect(t, strings.contains(document.source, "    b: bool,\n}\nInner") && strings.contains(document.source, "for &track, i in s.inner.tracks") && strings.contains(document.source, `"b", &track.b, text`), document.source)
    for &patch in history.patches[1:history.done] { testing.expect(t, patch.joined) }
    testing.expect_value(t, offered(&project, document, "b", "value"), "&track.mute, &track.b, New field of track, New field")
    for history.done > 0 { Undo(document, &history) }
    testing.expect(t, document.source == LOOPS)
    // one that is only read leaves the loop as it is
    node = named(document, "a")
    _, error = ArgumentFieldAdd(&project, document, &history, "L", node, 2, document.nodes[node].parent)
    testing.expect(t, error == .NONE && strings.contains(document.source, "for track, i in") && strings.contains(document.source, `"a", track.a_text)`), document.source)
}
