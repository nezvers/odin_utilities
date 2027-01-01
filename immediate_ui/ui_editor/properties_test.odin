#+build !js
package ui_editor

// Where properties come from and how they are changed, the shared styles, and what a changed layout breaks in a program.

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import ui ".."
import ui_default "../default_style"

@(private = "file")
Bench :: struct {
    storage: ui.Storage(128, 256, 64, 4096),
    ctx: ui.Context,
    style: ui.Style,
    project: Project,
    document: ^Document,
    history: History,
    interpreter: Interpreter,
}

@(private = "file")
benchMake :: proc(source: string, layout: string) -> ^Bench {
    bench: ^Bench = new(Bench)
    ui.UiInit(&bench.ctx, &bench.storage, proc(ctx: ^ui.Context, text: string, font_size: f32) -> ui.Vec2 { return {f32(len(text)) * 8, font_size} })
    bench.document = ProjectAdd(&bench.project, "login.odin", source)
    InterpreterInit(&bench.interpreter, &bench.project, layout)
    SampleMake(&bench.interpreter)
    show(bench)
    return bench
}

@(private = "file")
benchFree :: proc(bench: ^Bench) {
    HistoryFree(&bench.history)
    InterpreterFree(&bench.interpreter)
    ProjectFree(&bench.project)
    free(bench)
}

@(private = "file")
show :: proc(bench: ^Bench) {
    StylesForget(&bench.interpreter)
    bench.style = ui_default.StyleMake()
    SharedApply(&bench.project, &bench.style.parts)
    ui.UiBegin(&bench.ctx, {}, 1.0 / 60, {400, 300}, &bench.style)
    InterpreterRun(&bench.interpreter, &bench.ctx)
    ui.UiEnd(&bench.ctx)
}

// A part of a widget: its box, or its text
@(private = "file")
partAt :: proc(bench: ^Bench, text: bool, names: ..string) -> PartRef {
    node: int = NodePath(bench.document, LayoutFind(bench.document, bench.interpreter.layout), ..names)
    for ref, i in bench.interpreter.element_nodes {
        if ref.node == node && ref.document == bench.document && bench.ctx.elements[i].is_text == text {
            part, _ := PartOf(&bench.interpreter, &bench.ctx, i)
            return part
        }
    }
    return {}
}

@(private = "file")
expectOrigin :: proc(t: ^testing.T, part: PartRef, field: string, source: string, origin: Origin, loc := #caller_location) {
    looked: PartRef = part
    value, from := PropertyRead(&looked, field)
    testing.expect_value(t, from, origin, loc = loc)
    testing.expect_value(t, ValueSource(value), source, loc = loc)
}

@(test)
test_a_property_says_who_gives_it :: proc(t: ^testing.T) {
    bench: ^Bench = benchMake(EXAMPLE, "LoginLayout")
    defer benchFree(bench)
    login, label: PartRef = partAt(bench, false, "card", "actions", "login"), partAt(bench, true, "card", "actions", "login")
    testing.expect_value(t, login.style_name, "LOGIN")
    testing.expect_value(t, login.path, "box")
    testing.expect_value(t, login.shared, "button[PLAIN]")
    testing.expect_value(t, login.widget_type, typeid_of(ui.ButtonStyle))
    testing.expect_value(t, label.path, "label")
    testing.expect_value(t, label.style_name, "LOGIN")
    expectOrigin(t, login, "fill", "{role = .ACCENT}", .OWN)
    expectOrigin(t, login, "width", "{kind = .FIXED, min = 120, max = 120}", .OWN)
    expectOrigin(t, login, "direction", ".HORIZONTAL", .SHARED)
    expectOrigin(t, login, "radius", "0", .DEFAULT)
    expectOrigin(t, label, "ink", "{role = .ACCENT_TEXT}", .OWN)
    // without a style of its own: the names of the shared one
    cancel: PartRef = partAt(bench, true, "card", "actions", "cancel")
    testing.expect_value(t, cancel.style_name, "")
    testing.expect_value(t, cancel.path, "label")
    testing.expect_value(t, cancel.shared, "button[PLAIN]")
    card: PartRef = partAt(bench, false, "card")
    testing.expect_value(t, card.path, "")
    testing.expect_value(t, card.shared, "")
    expectOrigin(t, card, "gap", "8", .OWN)
    hint: PartRef = partAt(bench, true, "card", "hint")
    expectOrigin(t, hint, "size", "0", .DEFAULT)
}

@(private = "file")
EVERY_KIND :: `package p

import ui "../immediate_ui"

S :: struct { on: bool, choice: int, number: f32, text: [64]u8, text_length: int, options: []string, hidden: bool }

//ui:style
@(rodata)
BUTTON := ui.ButtonStyle{box = {gap = 3}, label = {size = 19}}

//ui:style
@(rodata)
BOX := ui.BoxStyle{gap = 5}

//ui:style
@(rodata)
WORDS := ui.TextStyle{size = 21}

//ui:style
@(rodata)
NEVER := ui.SliderStyle{label = {size = 22}}

//ui:layout
L :: proc(ctx: ^ui.Context, s: ^S) {
    if ui.UiContainer(ctx, "box", &BOX) { ui.UiText(ctx, "words", "Words", &WORDS) }
    if ui.UiContainer(ctx, "plain") { ui.UiText(ctx, "bare", "Words") }
    if ui.UiPanel(ctx, "card") { ui.UiLabel(ctx, "label") }
    if ui.UiPanel(ctx, "code", style = &BOX) { ui.UiLabel(ctx, "label") }
    ui.UiPicture(ctx, "picture", .FOLDER)
    ui.UiButton(ctx, "styled", text = "Button", style = &BUTTON)
    ui.UiButton(ctx, "button", text = "Button")
    ui.UiToggle(ctx, "toggle", &s.on, text = "Toggle")
    ui.UiRadio(ctx, "radio", &s.choice, 0, text = "Radio")
    ui.UiSlider(ctx, "slider", &s.number, 0, 1, text = "Slider")
    ui.UiProgress(ctx, "progress", s.number)
    ui.UiTextField(ctx, "field", s.text[:], &s.text_length)
    ui.UiDropdown(ctx, "dropdown", s.options, &s.choice)
    ui.UiSelectable(ctx, "row", s.on)
    ui.UiTabBar(ctx, "tabs", s.options, &s.choice)
    ui.UiSeparator(ctx)
    if s.hidden { ui.UiSlider(ctx, "unseen", &s.number, 0, 1, style = &NEVER) }
}
`

// What the call of an element says is what its element on the canvas says: so the ones that are not there can be trusted
@(test)
test_an_element_that_is_not_on_the_canvas_has_the_same_styles :: proc(t: ^testing.T) {
    bench: ^Bench = benchMake(EVERY_KIND, "L")
    defer benchFree(bench)
    testing.expect_value(t, bench.interpreter.problem, "")
    checked: int
    for &node, i in bench.document.nodes {
        if entry := ProcedureOf(&node); entry == nil || entry.style == nil { continue }
        unseen, ok := PartUnseen(&bench.interpreter, &bench.style.parts, bench.document, i)
        testing.expect(t, ok, node.name)
        if node.name == "unseen" {
            // its style has not been read by the canvas
            testing.expect(t, unseen.own != nil && unseen.shared == fmt.tprintf("slider[%v]", ui.BarVariant(0)) && "NEVER" not_in bench.interpreter.styles)
            continue
        }
        seen: PartRef
        found: bool
        for ref, place in bench.interpreter.element_nodes { if !found && ref.node == i && ref.document == bench.document { seen, found = PartOf(&bench.interpreter, &bench.ctx, place) } }
        if !testing.expect(t, found, node.procedure) { continue }
        kind: ui.StyleKind = bench.ctx.elements[seen.element].decl.draw.kind if !bench.ctx.elements[seen.element].is_text else .NONE
        name: string = node.procedure if node.name == "" else node.name
        testing.expectf(t, unseen.shared == seen.shared && unseen.path == seen.path && unseen.type == seen.type, "%s: %q %q %v, on the canvas %q %q %v", name, unseen.shared, unseen.path, unseen.type, seen.shared, seen.path, seen.type)
        testing.expectf(t, unseen.widget_type == seen.widget_type && unseen.style_name == seen.style_name && unseen.own == seen.own && unseen.base == seen.base, "%s: another style", name)
        if kind == .PANEL || kind == .SEPARATOR || kind == .TEXT_FIELD { testing.expectf(t, partKind(nil, &unseen) == kind, "%s: another kind of box", name) }
        checked += 1
    }
    testing.expect_value(t, checked, 18)
}

@(private = "file")
WIDGETS_WITH_ROOM :: `package p
S :: struct { on: bool, choice: int, number: f32, options: []string }
//ui:layout
L :: proc(ctx: ^ui.Context, s: ^S) {
    ui.UiButton(ctx, "button", text = "Button", style = &A)
    ui.UiButton(ctx, "picture", icon = .FOLDER, text = "Button", style = &B)
    ui.UiToggle(ctx, "toggle", &s.on, text = "Toggle", style = &C)
    ui.UiRadio(ctx, "radio", &s.choice, 0, text = "Radio", style = &D)
    ui.UiSlider(ctx, "slider", &s.number, 0, 1, text = "Slider", style = &E)
    ui.UiProgress(ctx, "progress", s.number, style = &F)
    ui.UiDropdown(ctx, "dropdown", s.options, &s.choice, style = &G)
    ui.UiSelectable(ctx, "row", s.on, style = &H)
    ui.UiTabBar(ctx, "tabs", s.options, &s.choice, style = &I)
}
//ui:style
A := ui.ButtonStyle{}
//ui:style
B := ui.ButtonStyle{}
//ui:style
C := ui.ToggleStyle{}
//ui:style
D := ui.RadioStyle{}
//ui:style
E := ui.SliderStyle{}
//ui:style
F := ui.ProgressStyle{}
//ui:style
G := ui.DropdownStyle{}
//ui:style
H := ui.RowStyle{}
//ui:style
I := ui.TabStyle{}
`

// Every box of every widget gets each direction and alignment: one that the inspector shows changes the canvas, one that it leaves out changes nothing
@(test)
test_what_is_about_children_is_shown_where_it_does_something :: proc(t: ^testing.T) {
    bench: ^Bench = benchMake(WIDGETS_WITH_ROOM, "L")
    defer benchFree(bench)
    StateSet(&bench.interpreter, "on", true)
    show(bench)
    testing.expect_value(t, bench.interpreter.problem, "")
    rects :: proc(bench: ^Bench) -> []ui.Rect {
        list: []ui.Rect = make([]ui.Rect, bench.ctx.element_count, context.temp_allocator)
        for &rect, i in list { rect = bench.ctx.elements[i].rect }
        return list
    }
    Value :: struct { field: string, value: any }
    values: []Value = {
        {"direction", ui.PartFlow.HORIZONTAL}, {"direction", ui.PartFlow.VERTICAL}, {"align_x", ui.PartAlignX.LEFT}, {"align_x", ui.PartAlignX.CENTER},
        {"align_x", ui.PartAlignX.RIGHT}, {"align_y", ui.PartAlignY.TOP}, {"align_y", ui.PartAlignY.CENTER}, {"align_y", ui.PartAlignY.BOTTOM},
        {"spread", ui.PartSpread.BETWEEN},
    }
    counted: [3]int
    for index in 0 ..< len(bench.document.nodes) {
        entry: ^Procedure = ProcedureOf(&bench.document.nodes[index])
        if entry == nil || entry.style == nil { continue }
        paths: [dynamic]string = make([dynamic]string, context.temp_allocator)
        partPaths(type_info_of(entry.style), "", &paths)
        for path in paths {
            if partType(entry.style, path) != ui.BoxStyle { continue }
            label: string = fmt.tprintf("%s %s", bench.document.nodes[index].name, path)
            // the source is read again after every change: the part too
            look :: proc(bench: ^Bench, index: int, path: string) -> PartRef {
                show(bench)
                part, _ := PartUnseen(&bench.interpreter, &bench.style.parts, bench.document, index)
                part.path, part.type = path, ui.BoxStyle
                part.own = ValueAt(styleHeld(&bench.interpreter, bench.document, part.style_name, part.widget_type), path).data
                part.base = ValueAt(ValueAt(bench.style.parts, part.shared), path).data
                return part
            }
            change :: proc(t: ^testing.T, bench: ^Bench, index: int, path: string, field: string, value: any, label: string) -> []ui.Rect {
                part: PartRef = look(bench, index, path)
                testing.expect_value(t, PropertySet(bench.document, &bench.history, "L", &part, field, value), StructureError.NONE)
                show(bench)
                testing.expect_value(t, bench.interpreter.problem, "")
                return rects(bench)
            }
            start: int = bench.history.done
            // room in which an alignment is seen
            change(t, bench, index, path, "width", ui.Fixed(200), label)
            plain: []ui.Rect = change(t, bench, index, path, "height", ui.Fixed(70), label)
            part: PartRef = look(bench, index, path)
            children: BoxChildren = PartChildren(&bench.interpreter, &bench.style.parts, &part)
            counted[children.count] += 1
            does: map[string]bool = make(map[string]bool, context.temp_allocator)
            aligned: [dynamic][]ui.Rect = make([dynamic][]ui.Rect, context.temp_allocator)
            for value in values {
                made: []ui.Rect = change(t, bench, index, path, value.field, value.value, label)
                if strings.has_prefix(value.field, "align") { append(&aligned, made) }
                // what an alignment does too is not missed
                same: bool = slice.equal(made, plain)
                if value.field == "spread" && children.count == 1 { for other in aligned { same |= slice.equal(made, other) } }
                if !same { does[value.field] = true }
                Undo(bench.document, &bench.history)
            }
            part = look(bench, index, path)
            for field in ([]string{"direction", "spread", "align_x", "align_y"}) {
                shown: bool = childrenProperty(&part, field, children)
                testing.expectf(t, does[field] == shown, "%s %s: shown %v, does something %v (%v)", label, field, shown, does[field], children)
            }
            for bench.history.done > start { Undo(bench.document, &bench.history) }
        }
    }
    testing.expect_value(t, counted, [3]int{5, 12, 4})      // boxes with no, one and several children
}

@(private = "file")
HIDDEN :: `package p
Item :: struct { name: string, on: bool }
S :: struct { a: bool, b: bool, items: []Item }
//ui:layout
L :: proc(ctx: ^ui.Context, s: ^S) {
    if s.a {
        ui.UiText(ctx, "first", "first")
        if s.b { ui.UiText(ctx, "inner", "inner") } else { ui.UiText(ctx, "inner_else", "inner_else") }
    } else {
        ui.UiText(ctx, "other", "other")
    }
    for item, i in s.items {
        ui.UiText(ctx, ui.UiFormat(ctx, "item%d", i), item.name)
        if item.on { ui.UiText(ctx, ui.UiFormat(ctx, "on%d", i), "on") }
    }
}
`

// The editor shows an element whose condition is false while it is selected: what is around it is as it would be then, and the state is not touched
@(test)
test_a_hidden_element_can_be_shown :: proc(t: ^testing.T) {
    bench: ^Bench = benchMake(HIDDEN, "L")
    defer benchFree(bench)
    texts :: proc(bench: ^Bench, label: string) -> string {
        bench.interpreter.forced = NODE_NONE
        for &node, i in bench.document.nodes {
            if label != "" && node.call != nil && strings.contains(SpanText(bench.document, spanOf(node.call.expr_base)), label) { bench.interpreter.forced = i }
        }
        show(bench)
        list: [dynamic]string = make([dynamic]string, context.temp_allocator)
        for element in bench.ctx.elements[:bench.ctx.element_count] { if element.is_text { append(&list, element.text.text) } }
        return strings.join(list[:], ",", context.temp_allocator)
    }
    hiddenKind :: proc(bench: ^Bench) -> NodeKind {
        return bench.document.nodes[bench.interpreter.forced_hidden].kind if bench.interpreter.forced_hidden != NODE_NONE else .ROOT
    }
    StateSet(&bench.interpreter, "items", SampleList{0})
    testing.expect_value(t, texts(bench, ""), "other")
    testing.expect_value(t, texts(bench, `"first"`), "first,inner_else")
    testing.expect_value(t, hiddenKind(bench), NodeKind.BRANCH)
    testing.expect_value(t, texts(bench, `"inner"`), "first,inner")
    // one that is there anyway changes nothing
    testing.expect_value(t, texts(bench, `"other"`), "other")
    testing.expect_value(t, hiddenKind(bench), NodeKind.ROOT)
    // an empty list shows one element
    testing.expect_value(t, texts(bench, `"item%d"`), "other,Name")
    testing.expect_value(t, hiddenKind(bench), NodeKind.LOOP)
    testing.expect_value(t, texts(bench, `"on%d"`), "other,Name,on")
    testing.expect_value(t, bench.interpreter.problem, "")

    StateSet(&bench.interpreter, "a", true)
    StateSet(&bench.interpreter, "b", true)
    testing.expect_value(t, texts(bench, `"other"`), "other")
    testing.expect_value(t, hiddenKind(bench), NodeKind.OTHERWISE)
    testing.expect_value(t, texts(bench, `"inner_else"`), "first,inner_else")
    testing.expect_value(t, texts(bench, ""), "first,inner")

    // in a list only the last element gives way, and none when one has it by itself
    StateSet(&bench.interpreter, "a", false)
    StateSet(&bench.interpreter, "items", SampleList{2})
    SampleMake(&bench.interpreter)
    testing.expect_value(t, texts(bench, `"on%d"`), "other,Name,Name,on")
    StateSet(&bench.interpreter, "items[0].on", true)
    testing.expect_value(t, texts(bench, `"on%d"`), "other,Name,on,Name")
    testing.expect_value(t, hiddenKind(bench), NodeKind.ROOT)
    on, _ := bench.interpreter.state["items[1].on"].(bool)
    testing.expect(t, !on)
}

@(private = "file")
CLOSED :: `package p
import ui_audio "utilities:immediate_ui/widgets/audio"
S :: struct { a: bool, folded: bool }
//ui:layout
L :: proc(ctx: ^ui.Context, s: ^S) {
    if ui.UiMenuBar(ctx) {
        if ui.UiMenu(ctx, "File") {
            ui.UiText(ctx, "open", "open")
            if ui.UiMenu(ctx, "Recent", false) { ui.UiText(ctx, "recent", "recent") }
        }
    }
    if ui.UiCollapsing(ctx, "Outer") {
        ui.UiText(ctx, "outer", "outer")
        if ui.UiCollapsing(ctx, "Inner") { if s.a { ui.UiText(ctx, "inner", "inner") } }
    }
    if ui.UiCollapsing(ctx, "Ready", true) { ui.UiText(ctx, "ready", "ready") }
    if ui_audio.UiDeviceCard(ctx, "card", {title = "Card", folded = &s.folded}) { ui.UiText(ctx, "body", "body") }
}
`

// A closed section or menu around the element opens for it, and is closed again when it is not selected any more
@(test)
test_what_a_closed_section_holds_can_be_shown :: proc(t: ^testing.T) {
    bench: ^Bench = benchMake(CLOSED, "L")
    defer benchFree(bench)
    StateSet(&bench.interpreter, "folded", true)
    there :: proc(bench: ^Bench, label: string) -> string {
        bench.interpreter.forced = NODE_NONE
        for &node, i in bench.document.nodes {
            if label != "" && (node.kind == .WIDGET || node.kind == .CONTAINER) && node.name == label { bench.interpreter.forced = i }
        }
        show(bench)
        list: [dynamic]string = make([dynamic]string, context.temp_allocator)
        for word in ([]string{"open", "recent", "outer", "inner", "ready", "body"}) {
            for element in bench.ctx.elements[:bench.ctx.element_count] { if element.is_text && element.text.text == word { append(&list, word) } }
        }
        return strings.join(list[:], ",", context.temp_allocator)
    }
    hidden :: proc(bench: ^Bench) -> string {
        return bench.document.nodes[bench.interpreter.forced_hidden].name if bench.interpreter.forced_hidden != NODE_NONE else ""
    }
    // the first frame too: a section that starts open is not closed by it
    testing.expect_value(t, there(bench, "ready"), "ready")
    testing.expect_value(t, hidden(bench), "")
    testing.expect_value(t, there(bench, "outer"), "outer,ready")
    testing.expect_value(t, hidden(bench), "Outer")
    testing.expect_value(t, there(bench, "inner"), "outer,inner,ready")
    testing.expect_value(t, hidden(bench), "Outer")
    testing.expect_value(t, there(bench, "Inner"), "outer,ready")
    testing.expect_value(t, there(bench, "Outer"), "ready")
    testing.expect_value(t, there(bench, "open"), "open,ready")
    testing.expect_value(t, hidden(bench), "File")
    // also in a menu that is switched off
    testing.expect_value(t, there(bench, "recent"), "open,recent,ready")
    testing.expect_value(t, there(bench, "body"), "ready,body")
    testing.expect_value(t, hidden(bench), "card")
    folded, _ := bench.interpreter.state["folded"].(bool)
    testing.expect(t, folded, "the value stays")
    testing.expect_value(t, there(bench, ""), "ready")
    testing.expect_value(t, bench.ctx.open_menu, ui.Id(0))
    testing.expect_value(t, len(bench.interpreter.opened), 1)
    testing.expect_value(t, bench.interpreter.problem, "")
}

@(test)
test_a_property_is_set_reset_and_set_to_zero :: proc(t: ^testing.T) {
    bench: ^Bench = benchMake(EXAMPLE, "LoginLayout")
    defer benchFree(bench)
    steps: int
    step :: proc(t: ^testing.T, bench: ^Bench, part: PartRef, field: string, value: any, holds: string, loc := #caller_location) {
        changed: PartRef = part
        testing.expect_value(t, PropertySet(bench.document, &bench.history, "LoginLayout", &changed, field, value), StructureError.NONE, loc = loc)
        testing.expect(t, sourceHolds(bench.document.source, holds), bench.document.source, loc = loc)
        show(bench)
        testing.expect_value(t, bench.interpreter.problem, "", loc = loc)
    }
    // a button without a style: one is made for it
    step(t, bench, partAt(bench, true, "card", "actions", "cancel"), "size", f32(18), "CANCEL := ui.ButtonStyle{label = {size = 18}}")
    cancel: PartRef = partAt(bench, true, "card", "actions", "cancel")
    testing.expect_value(t, cancel.style_name, "CANCEL")
    expectOrigin(t, cancel, "size", "18", .OWN)
    // a zero that is meant, then a value again
    step(t, bench, partAt(bench, false, "card"), "gap", f32(0), "    zero = {.GAP},\n}")
    expectOrigin(t, partAt(bench, false, "card"), "gap", "0", .OWN)
    step(t, bench, partAt(bench, false, "card"), "padding", ui.Padding{}, "    zero = {.PADDING, .GAP},\n}")
    step(t, bench, partAt(bench, false, "card"), "gap", f32(3), "    zero = {.PADDING},\n    gap = 3,\n}")
    // a state of a box
    step(t, bench, partAt(bench, false, "card", "actions", "cancel"), "states.HOVER.fill", ui.Paint{role = .DANGER}, "box = {states = #partial {.HOVER = {fill = {role = .DANGER}}}}")
    expectOrigin(t, partAt(bench, false, "card", "actions", "cancel"), "states.HOVER.fill", "{role = .DANGER}", .OWN)
    step(t, bench, partAt(bench, false, "card", "actions", "cancel"), "states.PRESS.fill", ui.Paint{color = {1, 2, 3, 255}}, "{.HOVER = {fill = {role = .DANGER}}, .PRESS = {fill = {color = {1, 2, 3, 255}}}}")
    // no call: the style is a constant of the program
    step(t, bench, partAt(bench, false, "card", "actions", "cancel"), "width", ui.Fixed(90), "width = {kind = .FIXED, min = 90, max = 90}")
    // the margin of a text, and one that is none on purpose
    step(t, bench, partAt(bench, true, "card", "actions", "cancel"), "margin", ui.Padding{left = 3, right = -2}, "label = {size = 18, margin = {left = 3, right = -2}}")
    step(t, bench, partAt(bench, true, "card", "actions", "cancel"), "margin", ui.Padding{}, "label = {size = 18, zero = {.MARGIN}}")
    expectOrigin(t, partAt(bench, true, "card", "actions", "cancel"), "margin", "{}", .OWN)
    testing.expect(t, StylePropertyReset(bench.document, &bench.history, "CANCEL", "label", "margin"))
    steps = 10
    testing.expect(t, StylePropertyReset(bench.document, &bench.history, "CARD", "", "padding"))
    show(bench)
    expectOrigin(t, partAt(bench, false, "card"), "padding", "{}", .DEFAULT)
    testing.expect(t, !strings.contains(bench.document.source, "zero ="))
    // each of them is one step
    for Undo(bench.document, &bench.history) { steps -= 1 }
    testing.expect_value(t, steps, -1)
    testing.expect(t, bench.document.source == EXAMPLE)
}

@(test)
test_a_drop_finds_the_line_of_a_row_that_wraps :: proc(t: ^testing.T) {
    children: []DropChild = {{1, {0, 0, 40, 20}}, {2, {50, 0, 40, 30}}, {3, {0, 40, 40, 20}}, {4, {50, 40, 40, 20}}}
    cases: []struct { point: ui.Vec2, place: int, after: bool } = {{{5, 5}, 0, false}, {{45, 25}, 1, false}, {{95, 10}, 2, true}, {{5, 35}, 2, false}, {{60, 50}, 3, false}, {{95, 50}, 4, true}, {{5, 90}, 2, false}}
    for entry in cases {
        place, after := dropPlace(children, true, entry.point)
        testing.expectf(t, place == entry.place && after == entry.after, "%v: %d %v", entry.point, place, after)
    }
    // a column has one line, also when its children have different places across
    place, after := dropPlace({{1, {50, 0, 40, 20}}, {2, {0, 30, 40, 20}}}, false, {0, 25})
    testing.expect(t, place == 1 && !after)
    // one that wraps has them side by side
    columns: []DropChild = {{1, {0, 0, 40, 20}}, {2, {0, 30, 60, 20}}, {3, {70, 0, 40, 20}}}
    for entry in ([]struct { point: ui.Vec2, place: int, after: bool }{{{10, 5}, 0, false}, {{10, 30}, 1, false}, {{50, 90}, 2, true}, {{80, 5}, 2, false}, {{80, 50}, 3, true}}) {
        place, after = dropPlace(columns, false, entry.point)
        testing.expectf(t, place == entry.place && after == entry.after, "a column, %v: %d %v", entry.point, place, after)
    }
}

@(test)
test_the_box_properties_of_css_are_set_and_reset :: proc(t: ^testing.T) {
    bench: ^Bench = benchMake(EXAMPLE, "LoginLayout")
    defer benchFree(bench)
    step :: proc(t: ^testing.T, bench: ^Bench, part: PartRef, field: string, value: any, holds: string, loc := #caller_location) {
        changed: PartRef = part
        testing.expect_value(t, PropertySet(bench.document, &bench.history, "LoginLayout", &changed, field, value), StructureError.NONE, loc = loc)
        testing.expect(t, sourceHolds(bench.document.source, holds), bench.document.source, loc = loc)
        show(bench)
        testing.expect_value(t, bench.interpreter.problem, "", loc = loc)
    }
    layoutOf :: proc(bench: ^Bench, part: PartRef) -> ui.Layout { return bench.ctx.elements[part.element].decl.layout }
    step(t, bench, partAt(bench, false, "card", "actions"), "spread", ui.PartSpread.BETWEEN, "gap = 6, spread = .BETWEEN}")
    step(t, bench, partAt(bench, false, "card", "actions"), "wrap", ui.PartWrap.YES, "spread = .BETWEEN, wrap = .YES}")
    step(t, bench, partAt(bench, false, "card", "actions"), "line_gap", f32(14), "wrap = .YES, line_gap = 14}")
    step(t, bench, partAt(bench, false, "card", "actions"), "auto_margin", ui.PartEdges{.LEFT, .RIGHT}, "line_gap = 14, auto_margin = {.LEFT, .RIGHT}}")
    actions: ui.Layout = layoutOf(bench, partAt(bench, false, "card", "actions"))
    testing.expect(t, actions.spread == .BETWEEN && actions.wrap && actions.line_gap == 14 && actions.auto_margin == {.LEFT, .RIGHT})
    step(t, bench, partAt(bench, false, "card", "actions"), "align_self", ui.PartAlignSelf.STRETCH, "align_self = .STRETCH}")
    step(t, bench, partAt(bench, false, "card", "actions"), "stretch", ui.PartSwitch.YES, "stretch = .YES}")
    actions = layoutOf(bench, partAt(bench, false, "card", "actions"))
    testing.expect(t, actions.align_self == .STRETCH && actions.stretch)
    step(t, bench, partAt(bench, false, "card", "actions"), "align_lines", ui.PartAlignLines.BETWEEN, "align_lines = .BETWEEN}")
    testing.expect_value(t, layoutOf(bench, partAt(bench, false, "card", "actions")).align_lines, ui.AlignLines.BETWEEN)
    testing.expect(t, StylePropertyReset(bench.document, &bench.history, "ACTIONS", "", "align_lines"))
    testing.expect(t, StylePropertyReset(bench.document, &bench.history, "ACTIONS", "", "align_self") && StylePropertyReset(bench.document, &bench.history, "ACTIONS", "", "stretch"))
    // none on purpose, also for a text
    step(t, bench, partAt(bench, false, "card", "actions"), "auto_margin", ui.PartEdges{}, "line_gap = 14, zero = {.AUTO_MARGIN}}")
    step(t, bench, partAt(bench, true, "card", "title"), "auto_margin", ui.PartEdges{.LEFT}, "margin = {bottom = 4}, auto_margin = {.LEFT}}")
    step(t, bench, partAt(bench, true, "card", "title"), "letter_spacing", f32(1.5), "auto_margin = {.LEFT}, letter_spacing = 1.5}")
    step(t, bench, partAt(bench, true, "card", "title"), "wrap", ui.PartTextWrap.WORDS, "letter_spacing = 1.5, wrap = .WORDS}")
    step(t, bench, partAt(bench, true, "card", "title"), "line_height", f32(1.4), "wrap = .WORDS, line_height = 1.4}")
    title: ui.TextConfig = bench.ctx.elements[partAt(bench, true, "card", "title").element].text.config
    testing.expect(t, title.letter_spacing == 1.5 && title.wrap == .WORDS && abs(title.line_height - 28) < 0.01)
    step(t, bench, partAt(bench, true, "card", "title"), "letter_spacing", f32(0), "zero = {.LETTER_SPACING}")
    testing.expect(t, StylePropertyReset(bench.document, &bench.history, "ACTIONS", "", "auto_margin"))
    testing.expect(t, sourceHolds(bench.document.source, "wrap = .YES, line_gap = 14}"), bench.document.source)
    for Undo(bench.document, &bench.history) {}
    testing.expect(t, bench.document.source == EXAMPLE)
}

@(test)
test_a_row_that_becomes_a_box_keeps_how_it_places_its_children :: proc(t: ^testing.T) {
    source: string = "package a\nimport ui \"../..\"\nState :: struct {}\n//ui:layout\nLoginLayout :: proc(ctx: ^ui.Context, s: ^State) {\n    if ui.UiRow(ctx, {wrap = true, spread = .AROUND, auto_margin = {.TOP}, gap = 4, line_gap = 9, align_lines = .END}) {\n        ui.UiText(ctx, \"a\", \"A\")\n    }\n}\n"
    bench: ^Bench = benchMake(source, "LoginLayout")
    defer benchFree(bench)
    layout: ^LayoutFunction = LayoutFind(bench.document, "LoginLayout")
    _, error := rowToBox(bench.document, &bench.history, layout, bench.document.nodes[layout.root].first_child, 4)
    testing.expect_value(t, error, StructureError.NONE)
    for wanted in ([]string{"wrap = .YES", "spread = .AROUND", "auto_margin = {.TOP}", "gap = 4", "line_gap = 9", "align_lines = .END"}) { testing.expect(t, strings.contains(bench.document.source, wanted), bench.document.source) }
}

@(test)
test_a_shared_style_changes_every_widget_of_its_kind :: proc(t: ^testing.T) {
    bench: ^Bench = benchMake(EXAMPLE, "LoginLayout")
    defer benchFree(bench)
    cancel: PartRef = partAt(bench, true, "card", "actions", "cancel")
    testing.expect_value(t, SharedPropertySet(&bench.project, bench.document, &bench.history, &cancel, "ink", ui.Paint{role = .DANGER}), StructureError.NONE)
    testing.expect(t, sourceHolds(bench.document.source, "//ui:style\n@(rodata)\nSHARED_BUTTON := ui.ButtonStyle{label = {ink = {role = .DANGER}}}\n\n//ui:shared\nSharedStyles :: proc(parts: ^ui.PartStyles) {\n    ui.UiStyleOver(&parts.button[.PLAIN], &SHARED_BUTTON)\n}\n"), bench.document.source)
    show(bench)
    expectOrigin(t, partAt(bench, true, "card", "actions", "cancel"), "ink", "{role = .DANGER}", .SHARED)
    expectOrigin(t, partAt(bench, true, "card", "actions", "login"), "ink", "{role = .ACCENT_TEXT}", .OWN)
    // the same one again, then one more
    testing.expect_value(t, SharedPropertySet(&bench.project, bench.document, &bench.history, &cancel, "size", f32(9)), StructureError.NONE)
    testing.expect_value(t, strings.count(bench.document.source, "UiStyleOver"), 1)
    login: PartRef = partAt(bench, false, "card", "actions", "login")
    login.shared, login.path = "panel[CARD]", ""
    testing.expect_value(t, SharedPropertySet(&bench.project, bench.document, &bench.history, &login, "gap", f32(2)), StructureError.NONE)
    testing.expect(t, sourceHolds(bench.document.source, "SHARED_BUTTON)\n    ui.UiStyleOver(&parts.panel[.CARD], &SHARED_PANEL_CARD)\n}"), bench.document.source)
    show(bench)
    testing.expect_value(t, bench.style.parts.panel[.CARD].gap, 2)
    for Undo(bench.document, &bench.history) {}
    testing.expect(t, bench.document.source == EXAMPLE)
}

@(private = "file")
MAIN :: "MainTheme"

@(test)
test_the_theme_of_a_project_is_changed_in_its_source :: proc(t: ^testing.T) {
    bench: ^Bench = benchMake(EXAMPLE, "LoginLayout")
    defer benchFree(bench)
    dark, light: ui_default.Theme = ui_default.THEME_DARK, ui_default.THEME_LIGHT
    metrics: ui.Metrics = ui.DEFAULT_METRICS
    apply :: proc(bench: ^Bench, dark: ^ui_default.Theme, light: ^ui_default.Theme, metrics: ^ui.Metrics) -> bool {
        dark^, light^, metrics^ = ui_default.THEME_DARK, ui_default.THEME_LIGHT, ui.DEFAULT_METRICS
        return ThemeApply(&bench.project, dark, metrics) && ThemeApply(&bench.project, light, metrics)
    }
    // the first theme of a project is the one of the program: with the name it is called by and the import it needs, one step
    testing.expect_value(t, ThemeAdd(bench.document, &bench.history, "MainTheme", "", true), StructureError.NONE)
    testing.expect(t, Undo(bench.document, &bench.history) && bench.document.source == EXAMPLE)
    testing.expect(t, Redo(bench.document, &bench.history))
    testing.expect_value(t, ThemeSet(bench.document, &bench.history, MAIN, "theme.max_radius", true, f32(4)), StructureError.NONE)
    testing.expect(t, sourceHolds(bench.document.source, "import ui \"../..\"\nimport ui_default \"../../default_style\"\n"), bench.document.source)
    testing.expect(t, sourceHolds(bench.document.source, "//ui:theme\nMainTheme :: proc(theme: ^ui_default.Theme, metrics: ^ui.Metrics) {\n    theme.max_radius = 4\n}\n"), bench.document.source)
    testing.expect(t, sourceHolds(bench.document.source, "//ui:theme_default\nDefaultTheme :: MainTheme\n"), bench.document.source)
    testing.expect(t, apply(bench, &dark, &light, &metrics) && dark.max_radius == 4 && light.max_radius == 4)
    // the same field again is the same line; a color is of one theme
    testing.expect_value(t, ThemeSet(bench.document, &bench.history, MAIN, "theme.max_radius", false, f32(0)), StructureError.NONE)
    testing.expect_value(t, ThemeSet(bench.document, &bench.history, MAIN, "theme.accent", true, ui.Color{1, 2, 3, 255}), StructureError.NONE)
    testing.expect_value(t, ThemeSet(bench.document, &bench.history, MAIN, "theme.accent", false, ui.Color{4, 5, 6, 255}), StructureError.NONE)
    testing.expect_value(t, ThemeSet(bench.document, &bench.history, MAIN, "metrics.padding", false, ui.Vec2{12, 0}), StructureError.NONE)
    testing.expect(t, sourceHolds(bench.document.source, "    theme.max_radius = 0\n    if theme.dark { theme.accent = {1, 2, 3, 255} }\n    if !theme.dark { theme.accent = {4, 5, 6, 255} }\n    metrics.padding = {12, 0}\n}"), bench.document.source)
    testing.expect(t, apply(bench, &dark, &light, &metrics))
    testing.expect_value(t, dark.max_radius, 0)
    testing.expect_value(t, dark.accent, ui.Color{1, 2, 3, 255})
    testing.expect_value(t, light.accent, ui.Color{4, 5, 6, 255})
    testing.expect_value(t, metrics.padding, ui.Vec2{12, 0})
    // taking one away leaves the other lines
    testing.expect_value(t, ThemeReset(bench.document, &bench.history, MAIN, "theme.accent", true), StructureError.NONE)
    testing.expect_value(t, ThemeReset(bench.document, &bench.history, MAIN, "theme.accent", true), StructureError.NOT_POSSIBLE)
    testing.expect(t, sourceHolds(bench.document.source, "    theme.max_radius = 0\n    if !theme.dark { theme.accent"), bench.document.source)
    // a program that never asks for it, and one that does
    contract: Contract
    defer ContractFree(&contract)
    ContractTake(&contract, &bench.project)
    count, _ := countOf(ProblemsFind(&bench.project, &contract, {{"main.odin", PROGRAM}}), .THEME_UNUSED)
    testing.expect_value(t, count, 1)
    with_call, _ := strings.replace_all(PROGRAM, "    print", "    login.DefaultTheme(&painter.theme, &style.metrics)\n    print", context.temp_allocator)
    testing.expect_value(t, len(ProblemsFind(&bench.project, &contract, {{"main.odin", with_call}})), 0)
    for Undo(bench.document, &bench.history) {}
    testing.expect(t, bench.document.source == EXAMPLE)
}

@(test)
test_changes_of_a_theme_wait_and_are_written_as_one_step :: proc(t: ^testing.T) {
    bench: ^Bench = benchMake(EXAMPLE, "LoginLayout")
    defer benchFree(bench)
    plain: ui.Metrics = ui.DEFAULT_METRICS
    testing.expect_value(t, ThemeAdd(bench.document, &bench.history, MAIN, "", true), StructureError.NONE)
    testing.expect_value(t, ThemeSet(bench.document, &bench.history, MAIN, "theme.max_radius", true, f32(4)), StructureError.NONE)
    source: string = strings.clone(bench.document.source, context.temp_allocator)
    draft: ^ThemeDraft = &bench.project.draft
    draft.name = strings.clone(MAIN)
    radius :: proc(bench: ^Bench) -> f32 {
        theme, _ := ThemeMake(&bench.project, ui.DEFAULT_METRICS, "", true)
        return theme.max_radius
    }
    set :: proc(draft: ^ThemeDraft, value: f32, again: bool = false) { DraftAdd(draft, "theme.max_radius", true, f32, value, again) }
    testing.expect(t, !DraftChanges(&bench.project, plain))
    set(draft, 9)
    set(draft, 12, true)
    testing.expect_value(t, draft.done, 1)
    testing.expect(t, DraftChanges(&bench.project, plain) && radius(bench) == 12 && bench.document.source == source)
    // back to what it is: nothing to apply
    set(draft, 4)
    testing.expect(t, !DraftChanges(&bench.project, plain))
    // the line taken away, then what is built in is set by hand: it is the last that counts
    DraftAdd(draft, "theme.max_radius", true, f32, nil)
    testing.expect(t, DraftChanges(&bench.project, plain))
    testing.expect_value(t, radius(bench), ui_default.THEME_DARK.max_radius)
    set(draft, 6)
    // a color is of the dark or of the light one
    DraftAdd(draft, "theme.accent", false, ui.Color, ui.Color{1, 2, 3, 255})
    dark, _ := ThemeMake(&bench.project, plain, "", true)
    light, _ := ThemeMake(&bench.project, plain, "", false)
    testing.expect_value(t, dark.accent, ui_default.THEME_DARK.accent)
    testing.expect_value(t, light.accent, ui.Color{1, 2, 3, 255})
    // written into a copy: the first one stays
    from: int = bench.history.done
    testing.expect_value(t, ThemeAdd(bench.document, &bench.history, "NightTheme", MAIN), StructureError.NONE)
    testing.expect_value(t, DraftWrite(bench.document, &bench.history, draft, "NightTheme", from), StructureError.NONE)
    DraftClear(draft)
    testing.expect(t, sourceHolds(bench.document.source, "    theme.max_radius = 4\n}\n\n//ui:theme\nNightTheme :: proc(theme: ^ui_default.Theme, metrics: ^ui.Metrics) {\n    theme.max_radius = 6\n    if !theme.dark { theme.accent = {1, 2, 3, 255} }\n}\n"), bench.document.source)
    testing.expect_value(t, radius(bench), 4)
    // the program gets the other one by the name it calls already
    testing.expect_value(t, ThemeDefaultSet(bench.document, &bench.history, "NightTheme"), StructureError.NONE)
    testing.expect(t, sourceHolds(bench.document.source, "DefaultTheme :: NightTheme\n") && radius(bench) == 6)
    Undo(bench.document, &bench.history)
    Undo(bench.document, &bench.history)
    testing.expect(t, bench.document.source == source)
    testing.expect_value(t, ThemeNameOf("night shift 2"), "NightShift2Theme")
    testing.expect_value(t, ThemeNameOf("DarkTheme"), "DarkTheme")
    testing.expect_value(t, ThemeNameOf(" 3-!"), "")
}

@(test)
test_a_theme_starts_from_a_built_in_one :: proc(t: ^testing.T) {
    bench: ^Bench = benchMake(EXAMPLE, "LoginLayout")
    defer benchFree(bench)
    plain: ui.Metrics = ui.DEFAULT_METRICS
    CARD :: "CardTheme"
    HEAD :: "CardTheme :: proc(theme: ^ui_default.Theme, metrics: ^ui.Metrics) {\n"
    testing.expect_value(t, ThemeAdd(bench.document, &bench.history, MAIN, "", true), StructureError.NONE)
    testing.expect_value(t, ThemeSet(bench.document, &bench.history, MAIN, "theme.max_radius", true, f32(4)), StructureError.NONE)
    testing.expect_value(t, ThemeSet(bench.document, &bench.history, MAIN, "metrics.gap", true, f32(3)), StructureError.NONE)
    testing.expect_value(t, ThemeAdd(bench.document, &bench.history, CARD), StructureError.NONE)
    source: string = strings.clone(bench.document.source, context.temp_allocator)

    // it waits like every change, and is seen at once: all of the theme is the built in one, the measures are those around it
    draft: ^ThemeDraft = &bench.project.draft
    draft.name = strings.clone(CARD)
    DraftAdd(draft, THEME_BASE, false, ThemeBase, ThemeBase.LIGHT)
    testing.expect(t, DraftChanges(&bench.project, plain))
    DraftAdd(draft, "theme.accent", false, ui.Color, ui.Color{1, 2, 3, 255})
    wanted: ui_default.Theme = ui_default.THEME_LIGHT
    wanted.accent = {1, 2, 3, 255}
    for dark in ([2]bool{true, false}) {
        theme, metrics := ThemeMake(&bench.project, plain, CARD, dark)
        testing.expect(t, theme == wanted)
        testing.expect_value(t, metrics.gap, 3)
        theme, _ = ThemeMake(&bench.project, plain, "", dark)
        testing.expect(t, theme.dark == dark && theme.max_radius == 4, "the one of the program stays")
    }
    from: int = bench.history.done
    testing.expect_value(t, DraftWrite(bench.document, &bench.history, draft, CARD, from), StructureError.NONE)
    DraftClear(draft)
    testing.expect(t, sourceHolds(bench.document.source, HEAD + "    theme^ = ui_default.THEME_LIGHT\n    if !theme.dark { theme.accent = {1, 2, 3, 255} }\n}\n"), bench.document.source)
    theme, _ := ThemeMake(&bench.project, plain, CARD, true)
    testing.expect(t, theme == wanted, "the source says the same")
    testing.expect_value(t, len(ThemeFind(bench.document, CARD).unknown), 0)

    // the other one, chosen and taken back: nothing to apply. Then it is written in the same line, and the line goes.
    DraftAdd(draft, THEME_BASE, false, ThemeBase, ThemeBase.DARK)
    testing.expect(t, DraftChanges(&bench.project, plain))
    DraftAdd(draft, THEME_BASE, false, ThemeBase, ThemeBase.LIGHT)
    testing.expect(t, !DraftChanges(&bench.project, plain))
    DraftClear(draft)
    testing.expect_value(t, ThemeBaseSet(bench.document, &bench.history, CARD, .DARK), StructureError.NONE)
    testing.expect(t, sourceHolds(bench.document.source, HEAD + "    theme^ = ui_default.THEME_DARK\n    if !theme.dark"), bench.document.source)
    theme, _ = ThemeMake(&bench.project, plain, CARD, false)
    testing.expect(t, theme == ui_default.THEME_DARK, "the color of the light one is not its")
    testing.expect_value(t, ThemeBaseSet(bench.document, &bench.history, CARD, .AROUND), StructureError.NONE)
    testing.expect(t, sourceHolds(bench.document.source, HEAD + "    if !theme.dark"), bench.document.source)
    for bench.document.source != source && Undo(bench.document, &bench.history) {}
    testing.expect(t, bench.document.source == source)
}

@(test)
test_a_theme_has_all_of_another_one :: proc(t: ^testing.T) {
    bench: ^Bench = benchMake(EXAMPLE, "LoginLayout")
    defer benchFree(bench)
    plain: ui.Metrics = ui.DEFAULT_METRICS
    CARD :: "CardTheme"
    HEAD :: "CardTheme :: proc(theme: ^ui_default.Theme, metrics: ^ui.Metrics) {\n"
    project: ^Project = &bench.project
    testing.expect_value(t, ThemeAdd(bench.document, &bench.history, MAIN, "", true), StructureError.NONE)
    testing.expect_value(t, ThemeSet(bench.document, &bench.history, MAIN, "theme.max_radius", true, f32(4)), StructureError.NONE)
    testing.expect_value(t, ThemeSet(bench.document, &bench.history, MAIN, "theme.accent", true, ui.Color{9, 9, 9, 255}), StructureError.NONE)
    testing.expect_value(t, ThemeSet(bench.document, &bench.history, MAIN, "theme.accent", false, ui.Color{1, 2, 3, 255}), StructureError.NONE)
    testing.expect_value(t, ThemeAdd(bench.document, &bench.history, CARD), StructureError.NONE)
    source: string = strings.clone(bench.document.source, context.temp_allocator)
    draft: ^ThemeDraft = &project.draft
    draft.name = strings.clone(CARD)

    // a light card with the radius and the light accent of the program, before and after it is written
    DraftAdd(draft, THEME_INCLUDE, false, string, MAIN)
    DraftAdd(draft, THEME_BASE, false, ThemeBase, ThemeBase.LIGHT)
    DraftAdd(draft, "theme.border_width", false, f32, f32(2))
    testing.expect(t, DraftChanges(project, plain))
    wanted: ui_default.Theme = ui_default.THEME_LIGHT
    wanted.max_radius, wanted.accent, wanted.border_width = 4, {1, 2, 3, 255}, 2
    made, _ := ThemeMake(project, plain, CARD, true)
    testing.expect(t, made == wanted)
    from: int = bench.history.done
    testing.expect_value(t, DraftWrite(bench.document, &bench.history, draft, CARD, from), StructureError.NONE)
    DraftClear(draft)
    testing.expect(t, sourceHolds(bench.document.source, HEAD + "    theme^ = ui_default.THEME_LIGHT\n    MainTheme(theme, metrics)\n    theme.border_width = 2\n}\n"), bench.document.source)
    made, _ = ThemeMake(project, plain, CARD, true)
    testing.expect(t, made == wanted)
    main, card: ^ThemeFunction = ThemeFind(bench.document, MAIN), ThemeFind(bench.document, CARD)
    testing.expect_value(t, len(card.unknown), 0)
    testing.expect(t, ThemeHas(project, card, main) && !ThemeHas(project, main, card))

    // who gives what
    giver, built_in := ThemeGivesBelow(project, card, "theme.max_radius", false)
    testing.expect(t, giver == main && !built_in)
    giver, built_in = ThemeGivesBelow(project, card, "theme.text", false)
    testing.expect(t, giver == card && built_in)
    giver, _ = ThemeGivesBelow(project, card, "metrics.gap", false)
    testing.expect(t, giver == nil)

    // the other theme changes: so does this one. Another name for it is one here too, and it is not deleted while it is needed.
    testing.expect_value(t, ThemeSet(bench.document, &bench.history, MAIN, "theme.max_radius", true, f32(6)), StructureError.NONE)
    made, _ = ThemeMake(project, plain, CARD, false)
    testing.expect_value(t, made.max_radius, 6)
    _, _, held := ThemeHeldBy(project, nil, bench.document, MAIN, true)
    testing.expect(t, held)
    testing.expect_value(t, ThemeRename(bench.document, &bench.history, MAIN, "BrandTheme"), StructureError.NONE)
    testing.expect_value(t, ThemeFind(bench.document, CARD).include, "BrandTheme")
    Undo(bench.document, &bench.history)

    // taken away, and back to where it was
    DraftAdd(draft, THEME_INCLUDE, false, string, "")
    testing.expect(t, DraftChanges(project, plain))
    DraftAdd(draft, THEME_INCLUDE, false, string, MAIN)
    testing.expect(t, !DraftChanges(project, plain))
    DraftClear(draft)
    testing.expect_value(t, ThemeIncludeSet(bench.document, &bench.history, CARD, ""), StructureError.NONE)
    testing.expect(t, sourceHolds(bench.document.source, HEAD + "    theme^ = ui_default.THEME_LIGHT\n    theme.border_width = 2\n}\n"), bench.document.source)
    for bench.document.source != source && Undo(bench.document, &bench.history) {}
    testing.expect(t, bench.document.source == source)
}

@(test)
test_a_theme_in_a_theme_that_is_gone_or_has_it_is_a_problem :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    HEAD :: " :: proc(t: ^d.Theme, m: ^ui.Metrics) {\n    "
    document: ^Document = ProjectAdd(&project, "p.odin", "package p\n//ui:theme\nA" + HEAD + "B(t, m)\n}\n//ui:theme\nB" + HEAD + "A(t, m)\n    t.rounding = 0.5\n}\n//ui:theme\nC" + HEAD + "GoneTheme(t, m)\n}\n//ui:theme\nD" + HEAD + "t.rounding = 0.1\n    A(t, m)\n}\n")
    count, line := countOf(ProblemsFind(&project), .THEME_LOOP)
    testing.expect_value(t, count, 2)
    testing.expect_value(t, line, 8)
    count, line = countOf(ProblemsFind(&project), .THEME_MISSING)
    testing.expect_value(t, count, 1)
    testing.expect_value(t, line, 13)
    testing.expect(t, ThemeFind(document, "D").include == "" && len(ThemeFind(document, "D").unknown) == 1, "it would take the line above back")
    // it ends all the same
    theme, _ := ThemeMake(&project, ui.DEFAULT_METRICS, "A", true)
    testing.expect_value(t, theme.rounding, 0.5)
    giver, _ := ThemeGivesBelow(&project, ThemeFind(document, "A"), "theme.hover", true)
    testing.expect(t, giver == nil)
}

@(test)
test_the_line_a_theme_starts_from_has_to_be_the_first :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    document: ^Document = ProjectAdd(&project, "p.odin", "package p\nimport ui \"ui\"\nimport d \"ui/default_style\"\n//ui:theme\nT :: proc(t: ^d.Theme, m: ^ui.Metrics) {\n    t.rounding = 0.5\n    t^ = d.THEME_LIGHT\n}\n//ui:theme\nShort :: proc(t: ^d.Theme, m: ^ui.Metrics) { t.rounding = 0.5 }\n//ui:theme\nNone :: proc(t: ^d.Theme, m: ^ui.Metrics) {}\n")
    testing.expect(t, ThemeFind(document, "T").base == .AROUND && len(ThemeFind(document, "T").unknown) == 1, "it would take the line above back")
    history: History
    defer HistoryFree(&history)
    testing.expect_value(t, ThemeBaseSet(document, &history, "Short", .LIGHT), StructureError.NONE)
    testing.expect_value(t, ThemeBaseSet(document, &history, "None", .DARK), StructureError.NONE)
    testing.expect(t, sourceHolds(document.source, "Metrics) {\n    t^ = d.THEME_LIGHT\n    t.rounding = 0.5 }\n") && sourceHolds(document.source, "Metrics) {\n    t^ = d.THEME_DARK\n}\n"), document.source)
    testing.expect(t, ThemeFind(document, "Short").base == .LIGHT && len(ThemeFind(document, "Short").settings) == 1 && ThemeFind(document, "None").base == .DARK)
}

@(test)
test_a_section_of_a_layout_gets_a_theme :: proc(t: ^testing.T) {
    bench: ^Bench = benchMake(EXAMPLE, "LoginLayout")
    defer benchFree(bench)
    testing.expect_value(t, ThemeAdd(bench.document, &bench.history, "WarningTheme"), StructureError.NONE)
    source: string = strings.clone(bench.document.source, context.temp_allocator)
    at :: proc(bench: ^Bench, names: ..string) -> int { return NodePath(bench.document, LayoutFind(bench.document, "LoginLayout"), ..names) }
    set :: proc(bench: ^Bench, node: int, name: string) -> SectionChange {
        change, error := SectionSet(bench.document, &bench.history, "LoginLayout", node, name)
        return change if error == .NONE else .NONE
    }
    // one of two buttons, by the names it had
    testing.expect_value(t, set(bench, at(bench, "card", "actions", "login"), "WarningTheme"), SectionChange.WRAPPED)
    testing.expect(t, sourceHolds(bench.document.source, "            if ui_default.UiThemed(ctx, WarningTheme) {\n                s.login = ui.UiButton("), bench.document.source)
    testing.expect(t, SectionOf(bench.document, at(bench, "card", "actions", "login")) != NODE_NONE)
    testing.expect_value(t, SectionOf(bench.document, at(bench, "card", "actions", "cancel")), NODE_NONE)
    count, _ := countOf(ProblemsFind(&bench.project), .THEME_MISSING)
    testing.expect_value(t, count, 0)
    testing.expect_value(t, set(bench, at(bench, "card", "actions", "login"), "GoneTheme"), SectionChange.NAMED)
    count, _ = countOf(ProblemsFind(&bench.project), .THEME_MISSING)
    testing.expect_value(t, count, 1)
    testing.expect_value(t, set(bench, at(bench, "card", "actions", "login"), ""), SectionChange.UNWRAPPED)
    testing.expect(t, bench.document.source == source, bench.document.source)
    // the whole layout
    root: int = LayoutFind(bench.document, "LoginLayout").root
    testing.expect_value(t, set(bench, root, "WarningTheme"), SectionChange.WRAPPED)
    testing.expect(t, sourceHolds(bench.document.source, "    if ui_default.UiThemed(ctx, WarningTheme) {\n        if ui.UiContainer(ctx, \"card\""), bench.document.source)
    testing.expect_value(t, set(bench, LayoutFind(bench.document, "LoginLayout").root, ""), SectionChange.UNWRAPPED)
    testing.expect(t, bench.document.source == source, bench.document.source)
    for Undo(bench.document, &bench.history) {}
    testing.expect(t, bench.document.source == EXAMPLE)
}

@(test)
test_a_line_of_the_theme_that_is_not_understood_is_kept_and_named :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    ProjectAdd(&project, "p.odin", "package p\n//ui:theme\nT :: proc(t: ^d.Theme, m: ^ui.Metrics) {\n    t.rounding = 0.5\n    t.press += 1\n    if t.dark { t.hover = 0.2; run() }\n}\n")
    theme: ui_default.Theme = ui_default.THEME_DARK
    metrics: ui.Metrics = ui.DEFAULT_METRICS
    testing.expect(t, ThemeApply(&project, &theme, &metrics))
    testing.expect_value(t, theme.rounding, 0.5)
    count, line := countOf(ProblemsFind(&project), .LOCKED)
    testing.expect_value(t, count, 2)
    testing.expect_value(t, line, 6)
}

@(test)
test_a_number_never_becomes_the_zero_below_zero :: proc(t: ^testing.T) {
    value: f32 = 1
    testing.expect(t, numberTake(&value, -0.2, 1))
    testing.expect(t, isZero(value))
    testing.expect(t, !numberTake(&value, -0.4, 1))
}

@(private = "file")
PROGRAM :: `package main

import ui "ui"
import login "login"

frame :: proc(ctx: ^ui.Context, style: ^ui.Style, app: ^App) {
    app.login.busy = app.waiting
    login.LoginLayout(ctx, &app.login)
    if app.login.login { start(app) }        // login is what it is about: "login"
    app.login.cancel = false
    ui.UiFocusSet(ctx, ui.UiIdPath("card", "actions", "cancel"))
    print("cancel")
}
`

@(private = "file")
countOf :: proc(problems: []Problem, kind: ProblemKind) -> (count: int, line: int) {
    for problem in problems {
        if problem.kind == kind {
            count += 1
            line = problem.line
        }
    }
    return
}

@(test)
test_what_the_program_loses_is_found :: proc(t: ^testing.T) {
    bench: ^Bench = benchMake(EXAMPLE, "LoginLayout")
    defer benchFree(bench)
    contract: Contract
    defer ContractFree(&contract)
    ContractTake(&contract, &bench.project)
    program: []ProgramFile = {{"main.odin", PROGRAM}}
    testing.expect_value(t, len(ProblemsFind(&bench.project, &contract, program)), 0)
    layout :: proc(bench: ^Bench) -> ^LayoutFunction { return LayoutFind(bench.document, "LoginLayout") }

    // the button goes: its result is read, its name is not used
    NodeRemove(bench.document, &bench.history, NodePath(bench.document, layout(bench), "card", "actions", "login"))
    problems: []Problem = ProblemsFind(&bench.project, &contract, program)
    count, line := countOf(problems, .RESULT_LOST)
    testing.expect_value(t, count, 1)
    testing.expect_value(t, line, 9)
    testing.expect_value(t, len(problems), 1)
    // through another name, in another file, and a field of the same name of something else
    other: string = "package main\nafter :: proc(state: ^login.LoginState, window: ^Window) {\n    again := state\n    if again.login {}\n    if window.login {}\n}\n"
    count, _ = countOf(ProblemsFind(&bench.project, &contract, {{"main.odin", PROGRAM}, {"other.odin", other}}), .RESULT_LOST)
    testing.expect_value(t, count, 2)
    Undo(bench.document, &bench.history)

    // the other one: its name is used, its result is only written by the program
    NodeRemove(bench.document, &bench.history, NodePath(bench.document, layout(bench), "card", "actions", "cancel"))
    problems = ProblemsFind(&bench.project, &contract, program)
    count, line = countOf(problems, .ELEMENT_LOST)
    testing.expect_value(t, count, 1)
    testing.expect_value(t, line, 11)
    testing.expect_value(t, len(problems), 1)
    Undo(bench.document, &bench.history)

    // the function gets another name, or another state
    replace :: proc(bench: ^Bench, old: string, new: string) {
        at: int = strings.index(bench.document.source, old)
        SourceReplace(bench.document, &bench.history, {at, at + len(old)}, new)
    }
    replace(bench, "LoginLayout ::", "EnterLayout ::")
    problems = ProblemsFind(&bench.project, &contract, program)
    count, line = countOf(problems, .LAYOUT_LOST)
    testing.expect_value(t, count, 1)
    testing.expect_value(t, line, 8)
    Undo(bench.document, &bench.history)
    replace(bench, "s: ^LoginState) {", "s: ^OtherState) {")
    count, _ = countOf(ProblemsFind(&bench.project, &contract, program), .SIGNATURE)
    testing.expect_value(t, count, 1)
    Undo(bench.document, &bench.history)

    // a shared style that the program never asks for
    cancel: PartRef = partAt(bench, true, "card", "actions", "cancel")
    SharedPropertySet(&bench.project, bench.document, &bench.history, &cancel, "size", f32(9))
    count, _ = countOf(ProblemsFind(&bench.project, &contract, program), .SHARED_UNUSED)
    testing.expect_value(t, count, 1)
    with_call, _ := strings.replace_all(PROGRAM, "    print", "    login.SharedStyles(&style.parts)\n    print", context.temp_allocator)
    testing.expect_value(t, len(ProblemsFind(&bench.project, &contract, {{"main.odin", with_call}})), 0)
}

@(test)
test_problems_inside_of_a_layout_are_found :: proc(t: ^testing.T) {
    project: Project
    defer ProjectFree(&project)
    ProjectAdd(&project, "p.odin", "package p\nS :: struct { on: bool }\n//ui:style\nT := ui.TextStyle{}\n//ui:layout\nL :: proc(c: ^ui.Context, s: ^S) {\n    s.off = ui.UiButton(c, \"a\", style = &T)\n    ui.UiButton(c, \"a\", style = &NONE)\n    if s.gone { OtherLayout(c, s) }\n    // s.comment\n    ui.UiText(c, \"x\", \"s.text\")\n    run()\n}\n")
    ProjectAdd(&project, "q.odin", "package p\nbroken :: proc( {")
    problems: []Problem = ProblemsFind(&project)
    expected: [ProblemKind][2]int = #partial {.SYNTAX = {1, 1}, .NAME_TWICE = {1, 8}, .LOCKED = {1, 12}, .STYLE_MISSING = {1, 8}, .STYLE_TYPE = {1, 7}, .FIELD_MISSING = {2, 9}, .LAYOUT_MISSING = {1, 9}}
    for kind in ProblemKind {
        count, line := countOf(problems, kind)
        testing.expectf(t, count == expected[kind][0] && line == expected[kind][1], "%v: %d, last on line %d", kind, count, line)
    }
}

// One number and the four of the sides are two fields of a style: setting one takes the other away, in one step
@(test)
test_sides_corners_and_opacity_are_set_and_reset :: proc(t: ^testing.T) {
    bench: ^Bench = benchMake(EXAMPLE, "LoginLayout")
    defer benchFree(bench)
    has :: proc(bench: ^Bench, text: string) -> bool { return strings.contains(bench.document.source, text) }
    before: string = strings.clone(bench.document.source, context.temp_allocator)
    testing.expect(t, StylePropertySet(bench.document, &bench.history, "CARD", "", "border_width", f32(2)))
    testing.expect(t, StylePropertySet(bench.document, &bench.history, "CARD", "", "border_widths", ui.Padding{top = 3}))
    testing.expect(t, has(bench, "border_widths = {top = 3}") && !has(bench, "border_width ="))
    testing.expect(t, StylePropertySet(bench.document, &bench.history, "CARD", "", "border_width", f32(0)))
    testing.expect(t, !has(bench, "border_widths") && has(bench, ".BORDER_WIDTH"))
    testing.expect(t, StylePropertySet(bench.document, &bench.history, "CARD", "", "radii", ui.PartCorners{8, 8, 0, 0}))
    testing.expect(t, has(bench, "radii = {left_top = 8, right_top = 8}"))
    testing.expect(t, StylePropertySet(bench.document, &bench.history, "CARD", "", "opacity", f32(0)))
    testing.expect(t, has(bench, ".OPACITY"))
    testing.expect(t, StylePropertySet(bench.document, &bench.history, "CARD", "", "opacity", f32(0.5)))
    testing.expect(t, has(bench, "opacity = 0.5") && !has(bench, ".OPACITY"))
    for Undo(bench.document, &bench.history) {}
    testing.expect_value(t, bench.document.source, before)

    own, base: ui.BoxStyle = {border_width = 2, zero = {.RADIUS}}, {border_widths = {1, 2, 3, 4}, radii = {5, 6, 7, 8}}
    part: PartRef = {type = ui.BoxStyle, own = &own, base = &base}
    values, field, origin := PropertyReadFour(&part, "border_width")
    testing.expect(t, values == {2, 2, 2, 2} && field == "border_width" && origin == .OWN)
    values, field, origin = PropertyReadFour(&part, "radius")
    testing.expect(t, values == {} && field == "radius" && origin == .OWN)
    part.own = nil
    values, field, origin = PropertyReadFour(&part, "radius")
    testing.expect(t, values == {5, 6, 7, 8} && field == "radii" && origin == .SHARED)
}

@(test)
test_a_side_of_the_border_gets_a_color :: proc(t: ^testing.T) {
    bench: ^Bench = benchMake(EXAMPLE, "LoginLayout")
    defer benchFree(bench)
    has :: proc(bench: ^Bench, text: string) -> bool { return strings.contains(bench.document.source, text) }
    before: string = strings.clone(bench.document.source, context.temp_allocator)
    testing.expect(t, StylePropertySet(bench.document, &bench.history, "CARD", "", "border_colors.top", ui.Paint{role = .ACCENT}))
    testing.expect(t, has(bench, "border_colors = {top = {role = .ACCENT}}"), bench.document.source)
    testing.expect(t, StylePropertySet(bench.document, &bench.history, "CARD", "", "border_colors.left", ui.Paint{color = {1, 2, 3, 255}}))
    testing.expect(t, has(bench, "border_colors = {top = {role = .ACCENT}, left = {color = {1, 2, 3, 255}}}"), bench.document.source)
    testing.expect(t, StylePropertyReset(bench.document, &bench.history, "CARD", "", "border_colors.top"))
    testing.expect(t, has(bench, "border_colors = {left = {color = {1, 2, 3, 255}}}"), bench.document.source)
    testing.expect(t, StylePropertyReset(bench.document, &bench.history, "CARD", "", "border_colors.left"))
    testing.expect(t, !has(bench, "border_colors"), bench.document.source)
    for Undo(bench.document, &bench.history) {}
    testing.expect_value(t, bench.document.source, before)

    own, base: ui.BoxStyle = {}, {border_colors = {top = {role = .ACCENT}}}
    part: PartRef = {type = ui.BoxStyle, own = &own, base = &base}
    _, origin := PropertyRead(&part, "border_colors.top")
    testing.expect_value(t, origin, Origin.SHARED)
    own.border = {role = .DANGER}
    _, origin = PropertyRead(&part, "border_colors.top")
    testing.expect_value(t, origin, Origin.DEFAULT)
    // the same for the gap between lines
    base.line_gap = 4
    _, origin = PropertyRead(&part, "line_gap")
    testing.expect_value(t, origin, Origin.SHARED)
    own.gap = 2
    _, origin = PropertyRead(&part, "line_gap")
    testing.expect_value(t, origin, Origin.DEFAULT)
}
