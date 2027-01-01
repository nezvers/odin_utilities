#+build !js
#+private file
package demo_common

// The host of the editor: a context with room for many rows, a painter, the keys the ui library has no action for, and what to open first.

import ui "../.."
import ui_default "../../default_style"
import ui_kit "../../kit"
import kit "../../../demo_kit"
import editor_lib ".."
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"

@(private = "package")
demo_editor: kit.Demo = {
    name = "ui editor",
    init = init,
    finit = finit,
    draw = draw,
    closing = proc(ctx: ^kit.Context) -> bool {
        editor_lib.RequestClose(&state.editor)
        return false        // draw ends the program when `quit` is set
    },
    script = script,
}

LOGIN :: #load("../example/login.odin", string)
SETTINGS :: #load("../example/settings.odin", string)
THEMES :: #load("../example/theme.odin", string)
PAGE :: #load("../example/page.odin", string)
DASHBOARD :: #load("../example/dashboard.odin", string)
// A program that uses the first layout: what it reads must not go away unnoticed
PROGRAM :: `package ui_editor_example

import ui "../.."
import ui_default "../../default_style"

programTheme :: proc(painter: ^ui_default.Painter, style: ^ui.Style) { DefaultTheme(&painter.theme, &style.metrics) }

programFrame :: proc(ctx: ^ui.Context, login: ^LoginState) {
    LoginLayout(ctx, login)
    if login.login { login.busy = true }
    if login.cancel { login.failed = false }
}
`

State :: struct {
    storage: ui.Storage(4096, 8192, 4096, 65536),
    ctx: ui.Context,
    painter: ui_default.Painter,
    style: ui.Style,
    editor: editor_lib.Editor,
    before: ui.Vec2,            // of the script: where the canvas was
    row: f32,                   // and of a number that is dragged: where it is, how much it was
    number: int,
    folder: string,             // of the script: a copy of the example that it may write
}

state: ^State
target: ui.Vec2

// A test keeps nothing on the computer of the person and does not read their settings
scripted :: proc(ctx: ^kit.Context) -> bool {
    when kit.DEMO_TEST { return true } else { return ctx.backend.name == "headless" }
}

init :: proc(ctx: ^kit.Context) {
    state = new(State)
    ui_kit.PainterInit(&state.painter)
    state.style = ui_default.StyleMake()
    ui.UiInit(&state.ctx, &state.storage, ui_default.Measure, &state.painter)
    editor_lib.EditorInit(&state.editor, &state.painter)
    state.editor.no_disk = scripted(ctx)
    if !scripted(ctx) {
        editor_lib.SettingsLoad(&state.editor)
        if len(os.args) <= 1 && exampleOpen() { return }
        if len(os.args) > 1 {
            folder, error := os.get_absolute_path(os.args[1], context.temp_allocator)
            if error == nil && editor_lib.EditorOpenFolder(&state.editor, folder) { return }
        }
    }
    editor_lib.EditorAdd(&state.editor, "login.odin", LOGIN)
    editor_lib.EditorAdd(&state.editor, "settings.odin", SETTINGS)
    editor_lib.EditorAdd(&state.editor, "theme.odin", THEMES)
    editor_lib.EditorAdd(&state.editor, "page.odin", PAGE)
    editor_lib.EditorAdd(&state.editor, "dashboard.odin", DASHBOARD)
    editor_lib.EditorAdd(&state.editor, "program.odin", PROGRAM)
    editor_lib.EditorOpened(&state.editor)
}

// The person works on a copy of the example that is kept, so what is saved is there the next time. It is beside the example: its imports hold and it can be compiled. Delete the folder to start again.
exampleOpen :: proc() -> bool {
    folder: string = #directory + "../my_example"
    if !os.exists(folder) {
        if !os.exists(#directory + "../example") { return false }          // the program runs somewhere else than it was built
        if os.make_directory_all(folder) != nil { return false }
        if !exampleWrite(folder) { return false }
    }
    path, error := os.get_absolute_path(folder, context.temp_allocator)
    return error == nil && editor_lib.EditorOpenFolder(&state.editor, path) && editor_lib.EditorShow(&state.editor, "LoginLayout")
}

exampleWrite :: proc(folder: string) -> bool {
    for file in ([][2]string{{"login.odin", LOGIN}, {"settings.odin", SETTINGS}, {"theme.odin", THEMES}, {"page.odin", PAGE}, {"dashboard.odin", DASHBOARD}, {"program.odin", PROGRAM}}) {
        if os.write_entire_file(fmt.tprintf("%s/%s", folder, file[0]), transmute([]u8)file[1]) != nil { return false }
    }
    return true
}

finit :: proc(ctx: ^kit.Context) {
    editor_lib.EditorFree(&state.editor)
    if state.folder != "" {
        for name in ([]string{"login.odin", "settings.odin", "theme.odin", "page.odin", "dashboard.odin", "program.odin"}) { os.remove(fmt.tprintf("%s/%s", state.folder, name)) }
        os.remove(state.folder)
        delete(state.folder)
    }
    free(state)
    state = nil
}

keysRead :: proc(ctx: ^kit.Context) {
    input: ^kit.Input = &ctx.input
    if !kit.CtrlDown(input) { return }
    pairs: [11]struct { key: kit.Key, command: editor_lib.Command } = {
        {.O, .OPEN}, {.S, .SAVE}, {.G, .WRAP_BOX}, {.U, .UNWRAP}, {.I, .INTERACT}, {.B, .BUILD}, {.EQUAL, .ZOOM_IN}, {.MINUS, .ZOOM_OUT}, {.N0, .ZOOM_FULL}, {.Q, .QUIT}, {.COMMA, .PREFERENCES},
    }
    for pair in pairs {
        if pair.key in input.keys_pressed { editor_lib.RequestKey(&state.editor, &state.ctx, pair.command) }
    }
}

draw :: proc(ctx: ^kit.Context) {
    editor: ^editor_lib.Editor = &state.editor
    state.painter.theme = ui_default.THEME_LIGHT if editor.settings.light else ui_default.THEME_DARK
    ctx.background = kit.Color(state.painter.theme.background)
    ctx.escape_taken = true         // Escape goes up in the tree: one too many asks, and does not end the editor
    ui_kit.Begin(&state.ctx, &state.painter, &state.style, ctx)
    keysRead(ctx)
    editor_lib.EditorFrame(editor, &state.ctx)
    editor_lib.EditorFinish(editor, &state.ctx, &state.painter)
    if problems := ui.UiProblems(&editor.canvas); problems != {} { kit.Emit(ctx, "canvas problem") }
    if editor.quit && !scripted(ctx) {
        editor_lib.EditorFree(editor)
        os.exit(0)
    }
}

// ------------------------------------------------------------------------------------------------------------------------
// The script

// Aims at a text of the editor, from the last one that is on the screen (a list that is open is drawn last)
text :: proc(wanted: string) -> bool {
    #reverse for &element in state.ctx.elements[:state.ctx.element_count] {
        if (element.text.text if element.is_text else element.decl.draw.name) != wanted { continue }
        center: ui.Vec2 = {element.rect.x + element.rect.z * 0.5, element.rect.y + element.rect.w * 0.5}
        if !ui.RectContains(element.clip_rect, center) { continue }
        target = center
        return true
    }
    return false
}

// Aims at a row of the layers: the list is declared before the inspector, which has the same names in its way up
row :: proc(name: string) -> bool {
    for &element in state.ctx.elements[:state.ctx.element_count] {
        label: string = element.text.text if element.is_text else element.decl.draw.name
        center: ui.Vec2 = {element.rect.x + element.rect.z * 0.5, element.rect.y + element.rect.w * 0.5}
        if !strings.has_prefix(label, name) || !ui.RectContains(element.clip_rect, center) { continue }
        target = center
        return true
    }
    return false
}

// Is there a row with this label, also one that is scrolled out of view?
hasRow :: proc(label: string) -> bool {
    for &element in state.ctx.elements[:state.ctx.element_count] { if element.is_text && element.text.text == label { return true } }
    return false
}

// Aims at a widget by the end of its name path: `row` is the text of the row it is in, `offset` how far right of that text it is
beside :: proc(wanted: string, offset: f32) -> bool {
    if !text(wanted) { return false }
    // from the left edge of the label, which is as wide for every row
    for &element in state.ctx.elements[:state.ctx.element_count] {
        if element.is_text && element.text.text == wanted && ui.RectContains(element.clip_rect, target) && ui.RectContains(element.rect, target) { target.x = element.rect.x + 94 + offset }
    }
    return true
}

both :: proc() -> bool { return len(editor_lib.SelectionNodes(&state.editor)) == 2 }

// The element of the row a label is in: a number by its look, a button by its name
inRow :: proc(label: string, kind: ui.StyleKind, name: string = "") -> ^ui.Element {
    if !text(label) { return nil }
    #reverse for &element in state.ctx.elements[:state.ctx.element_count] {
        if element.is_text || element.decl.draw.kind != kind { continue }
        if element.rect.x < target.x || abs(element.rect.y + element.rect.w * 0.5 - target.y) > 6 { continue }
        if name != "" && !strings.has_prefix(element.decl.draw.name, name) { continue }
        return &element
    }
    return nil
}

// The number of a row. What is aimed at stays.
numberIn :: proc(label: string) -> string {
    aimed: ui.Vec2 = target
    defer target = aimed
    element: ^ui.Element = inRow(label, .DRAG)
    return element.decl.draw.text if element != nil else ""
}

// Aims at the mark at the end of a row
markIn :: proc(label: string, name: string) -> bool {
    element: ^ui.Element = inRow(label, .BUTTON, name)
    if element == nil { return false }
    target = {element.rect.x + element.rect.z * 0.5, element.rect.y + element.rect.w * 0.5}
    return true
}

// Aims at a button with a picture in a row
chevronIn :: proc(label: string, icon: ui.Icon) -> bool {
    if !text(label) { return false }
    height: f32 = target.y
    for &element in state.ctx.elements[:state.ctx.element_count] {
        if element.is_text || element.decl.draw.kind != .PART_ICON || element.decl.draw.icon != icon || height < element.rect.y || height > element.rect.y + element.rect.w || element.rect.x < 1000 { continue }
        target = {element.rect.x + element.rect.z * 0.5, element.rect.y + element.rect.w * 0.5}
        return true
    }
    return false
}

// Aims into the field of the color picker of the inspector
colorAim :: proc() -> bool {
    for &element in state.ctx.elements[:state.ctx.element_count] {
        if element.is_text || element.decl.draw.kind != .COLOR_FIELD || element.rect.x < 900 { continue }
        target = {element.rect.x + element.rect.z * 0.7, element.rect.y + element.rect.w * 0.3}
        return true
    }
    return false
}

nodeFind :: proc(name: string) -> int {
    document := state.editor.interpreter.document
    for &node, i in document.nodes {
        if node.name == name { return i }
    }
    return editor_lib.NODE_NONE
}

// The section that the script adds, the text in it and where that is on the canvas
sectionNode :: proc() -> int {
    for &node, i in state.editor.interpreter.document.nodes { if node.procedure == "UiCollapsing" { return i } }
    return editor_lib.NODE_NONE
}

sectionText :: proc() -> int {
    section: int = sectionNode()
    return state.editor.interpreter.document.nodes[section].first_child if section != editor_lib.NODE_NONE else section
}

// The row "Text" of an element, which is over the one of the theme: a section has that name too
besideText :: proc() -> bool {
    found: bool = beside("Theme", 8)
    target.y -= 36
    return found
}

sectionTextRect :: proc() -> ui.Rect {
    rect, _ := editor_lib.NodeRect(&state.editor, sectionText())
    return rect
}

// Aims at an element of the canvas
element :: proc(name: string, at: ui.Vec2 = {0.5, 0.5}) -> bool {
    rect, found := editor_lib.NodeRect(&state.editor, nodeFind(name))
    if !found { return false }
    shown: ui.Rect = editor_lib.CanvasToWindow(&state.editor, rect)
    target = {shown.x + shown.z * at.x, shown.y + shown.w * at.y}
    return true
}

rectOf :: proc(name: string) -> ui.Rect {
    rect, _ := editor_lib.NodeRect(&state.editor, nodeFind(name))
    return rect
}

// The first and the last card of the page on the canvas: one call in a loop makes them all
cardEnds :: proc() -> (first: ui.Rect, last: ui.Rect) {
    node: int = state.editor.interpreter.document.nodes[nodeFind("title")].parent
    for owner, i in state.editor.interpreter.element_owners {
        if owner != node || i >= state.editor.canvas.element_count || state.editor.canvas.elements[i].is_text { continue }
        if first == {} { first = state.editor.canvas.elements[i].rect }
        last = state.editor.canvas.elements[i].rect
    }
    return
}

cardsTop :: proc() -> f32 {
    first, _ := cardEnds()
    return first.y
}

source :: proc(wanted: string) -> bool { return strings.contains(state.editor.interpreter.document.source, wanted) }

// Has a widget of the layout a format of its own?
@(private = "package")
formatTyped :: proc() -> bool { return source("format = \"") }

// The same in the file with the themes
themes :: proc(wanted: string) -> bool {
    for document in state.editor.project.documents { if strings.has_suffix(document.path, "theme.odin") { return strings.contains(document.source, wanted) } }
    return false
}

// Aims at a button that can be pressed
enabled :: proc(name: string) -> bool {
    #reverse for &element in state.ctx.elements[:state.ctx.element_count] {
        if element.is_text || element.decl.draw.kind != .BUTTON || element.decl.draw.name != name { continue }
        target = {element.rect.x + element.rect.z * 0.5, element.rect.y + element.rect.w * 0.5}
        return .DISABLED not_in element.decl.draw.flags
    }
    return false
}

// The theme of the first section of the canvas
sectionTheme :: proc() -> ui_default.Theme {
    canvas: ^ui.Context = &state.editor.canvas
    for &element in canvas.elements[:canvas.element_count] {
        if element.decl.draw.section == 0 { continue }
        theme, _ := ui_default.SectionTheme(canvas, element.decl.draw.section)
        return theme^
    }
    return {}
}

// The light theme with what the theme of the program changes
lightWithMain :: proc() -> bool {
    wanted: ui_default.Theme = ui_default.THEME_LIGHT
    wanted.max_radius = state.editor.canvas_themes[1].max_radius
    return wanted.max_radius != ui_default.THEME_LIGHT.max_radius && sectionTheme() == wanted
}

selected :: proc(name: string) -> bool {
    node: int = editor_lib.SelectionNode(&state.editor)
    return node != editor_lib.NODE_NONE && state.editor.interpreter.document.nodes[node].name == name
}

// Puts the example into a folder of this run and opens it there
folderOpen :: proc() -> bool {
    state.editor.no_disk = false
    base, _ := os.temp_dir(context.temp_allocator)
    state.folder = fmt.aprintf("%s/odin_ui_editor_demo_%d", base, os.get_pid())
    if !os.exists(state.folder) && os.make_directory_all(state.folder) != nil { return false }
    if !exampleWrite(state.folder) { return false }
    return editor_lib.EditorOpenFolder(&state.editor, state.folder) && editor_lib.EditorShow(&state.editor, "LoginLayout")
}

// The number of the margin after a move of the pointer: more than before, in the row it was in. The next move is 8 further.
marginGrows :: proc(ctx: ^kit.Context) -> bool {
    number: int = strconv.parse_int(numberIn("Margin")) or_else 0
    aimed: ui.Vec2 = target
    defer target = aimed + {8, 0}
    if !text("Margin") || abs(target.y - state.row) > 1 || number <= state.number { return false }
    state.number = number
    return true
}

onDisk :: proc(wanted: string, file: string = "login.odin") -> bool {
    data, error := os.read_entire_file(fmt.tprintf("%s/%s", state.folder, file), context.temp_allocator)
    return error == nil && strings.contains(string(data), wanted)
}

script: []kit.Step = {
    kit.Never("canvas problem", "the layout on the canvas has no problem"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.interpreter.problem == "" && element("login") }, "the example is shown"),
    kit.Capture("editor_start"),
    kit.Wait(2),

    // a press on the text of a button selects its label, Escape the button, and once more the container
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected("login") && editor_lib.SelectionPart(&state.editor) == "label" }, "a click on the text of a button selects the label"),
    kit.Capture("editor_label"),
    kit.Wait(2),
    kit.Tap(.ESCAPE),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected("login") && editor_lib.SelectionPart(&state.editor) == "" && hasRow("Padding") && !hasRow("Gap") }, "Escape selects the button, which has no children and no gap"),
    kit.Tap(.ESCAPE),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected("actions") && hasRow("Gap") && rectOf("login").x < rectOf("cancel").x }, "and once more the container of the button"),

    // direction and alignment
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Vertical") }, "the switch of the direction"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("direction = .VERTICAL") && rectOf("login").y < rectOf("cancel").y }, "Vertical puts the buttons under each other"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("Alignment", 26 + 2 + 26 + 2 + 13) }, "the right column of the grid of alignments"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("align_x = .RIGHT") && rectOf("cancel").x > rectOf("login").x }, "the grid sets the alignment of the children"),
    kit.Capture("editor_container"),
    kit.Wait(2),
    kit.KeyDownStep(.LEFT_CTRL),
    kit.Tap(.Z),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("align_x = .RIGHT") && source("direction = .VERTICAL") }, "one undo takes both alignments back"),
    kit.Tap(.Z),
    kit.KeyUpStep(.LEFT_CTRL),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.interpreter.document.source == LOGIN }, "the next one the direction: every byte is as it was"),

    // the padding of the card, by dragging its number
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("card", {0.5, 0.02}) }, "the card"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected("card") && beside("Padding", 40) }, "the padding of the card"),
    kit.MoveAt(&target),
    kit.MouseDownStep(),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target.x += 40; return true }, "the pointer goes right"),
    kit.MoveAt(&target),
    kit.Wait(3),
    kit.MouseUpStep(),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("padding = {16, 16, 12, 12}") && state.editor.steps_done == 1 }, "a drag changes the padding in one step"),

    // adding and removing
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Add") }, "the tab Add"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Toggle") }, "Toggle can be added"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("ui.UiToggle(ctx, \"toggle\", &s.toggle") && source("toggle: bool") && selected("toggle") }, "it is in the card, with a field of the state, and selected"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Layers") }, "the tab Layers"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Capture("editor_added"),
    kit.Wait(2),
    kit.Tap(.DELETE),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("UiToggle") }, "Delete removes it"),

    // dragging an element to another place
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("title") }, "the title"),
    kit.MoveAt(&target),
    kit.MouseDownStep(),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("card", {0.3, 0.98}) }, "the bottom of the card"),
    kit.MoveAt(&target),
    kit.Wait(3),
    kit.Capture("editor_drop"),
    kit.Wait(2),
    kit.MouseUpStep(),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected("title") && rectOf("title").y > rectOf("actions").y }, "the title went under the buttons"),

    // the shared style: all buttons at once
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("cancel") }, "the second button"),
    kit.ClickAt(&target),
    kit.Wait(2),
    kit.Tap(.ESCAPE),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("All: button") }, "the choice of all buttons"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.shared }, "the inspector is about all buttons now"),
    kit.Capture("editor_shared"),
    kit.Wait(2),

    // the alignment of a text is a property of its own, not the one of the grid
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("title") }, "the title again"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected("title") && text("Right") }, "the alignments of a text"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("align = .RIGHT") }, "the text is aligned"),

    // a number nobody set shows what the canvas has, follows the pointer from there and stops at zero
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("login", {0.03, 0.5}) }, "the box of the button"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected("login") && text("Made by") }, "its properties"),
    kit.MoveAt(&target),
    kit.Scroll(-30),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editor_lib.SelectionPart(&state.editor) == "" && numberIn("Radius") == "8" && markIn("Radius", "theme") }, "the radius shows the one of the theme"),
    kit.Capture("editor_theme_mark"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("Radius", 45) }, "the number"),
    kit.MoveAt(&target),
    kit.MouseDownStep(),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target.x += 16; return true }, "a little to the right"),
    kit.MoveAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("radius = 12") && numberIn("Radius") == "12" }, "it goes on from the value of the theme"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target.x -= 90; return true }, "far to the left"),
    kit.MoveAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("zero = {.RADIUS}") && !source("radius =") && numberIn("Radius") == "0" }, "it stops at a zero that is set"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target.x -= 9; return true }, "and further"),
    kit.MoveAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("zero = {.RADIUS}") && numberIn("Radius") == "0" }, "it stays there"),
    kit.MouseUpStep(),
    kit.Wait(3),

    // a click on a number types it
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("Radius", 45) }, "the number again"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Type("5"),
    kit.Wait(3),
    kit.Tap(.ENTER),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("radius = 5") && !source("zero =") && numberIn("Radius") == "5" }, "what is typed is the radius"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("Radius", 45) }, "once more"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Type("77"),
    kit.Wait(3),
    kit.Tap(.ESCAPE),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("radius = 5") && selected("login") && numberIn("Radius") == "5" }, "Escape takes what was typed back"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return markIn("Radius", "reset") }, "the mark of a value that is set"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("radius =") && markIn("Radius", "theme") }, "a click on it gives the one of the theme back"),

    // the mark of the theme leads to the field that gives the value
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.theme_open && numberIn("Radius") == "8" }, "the theme is open at its radius"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !enabled("Apply") && enabled("Back") && !text("Cancel") }, "nothing to apply yet"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("Radius", 50 + 45) }, "the number of the theme"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Type("3"),
    kit.Tap(.ENTER),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return enabled("Apply") && enabled("Cancel") && !text("Back") && themes("theme.max_radius = 8") && state.editor.canvas_themes[0].max_radius == 3 }, "the canvas has the change, the source not yet"),
    kit.Capture("editor_theme"),
    kit.Wait(2),
    kit.Tap(.ESCAPE),
    kit.Wait(3),
    kit.Tap(.ESCAPE),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.theme_open && enabled("Cancel") }, "Escape does not throw it away"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.editor.theme_open && selected("login") && numberIn("Radius") == "8" && markIn("Radius", "theme") }, "Cancel drops it and goes back to the button"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("Radius", 50 + 45) }, "once more"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Type("3"),
    kit.Tap(.ENTER),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return enabled("Apply") }, "Apply"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return themes("theme.max_radius = 3") && state.editor.theme_open && !enabled("Apply") && enabled("Back") && numberIn("Radius") == "3" }, "it is in the source, and Cancel is Back again"),

    // a new theme from this one, which stays as it is
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("Radius", 50 + 45) }, "the number"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Type("5"),
    kit.Tap(.ENTER),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return enabled("Apply as new...") }, "Apply as new"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("New name", 40) }, "its name"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Type("night"),
    kit.Tap(.ENTER),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return themes("theme.max_radius = 3") && themes("NightTheme ::") && themes("theme.max_radius = 5") && state.editor.project.draft.name == "NightTheme" && enabled("Back") }, "the new theme has the change, the first one not"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.canvas_themes[0].max_radius == 3 && enabled("Make it the default") }, "it is used nowhere yet"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return themes("DefaultTheme :: NightTheme") && state.editor.canvas_themes[0].max_radius == 5 }, "the program gets the new one"),
    kit.Tap(.ESCAPE),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.editor.theme_open && selected("login") && numberIn("Radius") == "5" }, "Escape goes back to the button, which follows the theme"),

    // a theme for one element
    kit.MoveAt(&target),
    kit.Scroll(30),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("The one around it") }, "it has the theme around it"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("MixerTheme") }, "another one is chosen"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("if ui_default.UiThemed(ctx, MixerTheme) {") && selected("login") && state.editor.canvas_painter.sections[0].theme.max_radius == 2 && rectOf("login").w == 24 }, "the button has the shapes of that theme and is still selected"),
    kit.Capture("editor_section"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return markIn("Theme", "edit") }, "from there to the theme"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.project.draft.name == "MixerTheme" && text("MixerLayout: master and more") }, "it says where it is used"),
    kit.Capture("editor_theme_places"),
    kit.Wait(2),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.interpreter.layout == "MixerLayout" && selected("master") && state.editor.theme_open }, "a click goes there"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        editor_lib.RequestCommand(&state.editor, .THEME_CLOSE)
        return editor_lib.EditorShow(&state.editor, "LoginLayout")
    }, "back to the first layout"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("login", {0.03, 0.5}) }, "and its button"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected("login") && text("MixerTheme") }, "the theme of it"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("The one around it") }, "is taken away"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("UiThemed") && selected("login") }, "the section is gone"),

    // the middle button moves the canvas
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.before = state.editor.pan; return element("card", {0.5, 0.02}) }, "the card"),
    kit.MoveAt(&target),
    kit.MouseDownStep(.MIDDLE),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target += {60, -25}; return true }, "it is dragged"),
    kit.MoveAt(&target),
    kit.Wait(3),
    kit.MouseUpStep(.MIDDLE),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.pan == state.before + {60, -25} && selected("login") }, "the canvas went with the pointer, the selection stays"),
    kit.MoveTo({700, 300}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.pan == state.before + {60, -25} }, "and it is let go"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.RequestCommand(&state.editor, .ZOOM_FIT); return true }, "back to the middle"),
    kit.Wait(3),

    // using the layout: the widgets work and nothing is selected
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Use") }, "the switch to use the layout"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.interact && text("Edit") }, "it is used"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.editor.interact = false; return true }, "back to editing"),
    kit.Wait(2),

    // the menus
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("File") }, "the menu File"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Capture("editor_menu"),
    kit.Wait(2),
    kit.Tap(.ESCAPE),
    kit.Wait(3),

    // saving, and a program that would break
    kit.Check(proc(ctx: ^kit.Context) -> bool { return folderOpen() }, "a copy of the example is opened from its folder"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !editor_lib.EditorIsDirty(&state.editor) && element("cancel", {0.1, 0.5}) }, "nothing is changed yet"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Tap(.DELETE),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return len(state.editor.problems) == 1 && state.editor.problems[0].kind == .RESULT_LOST }, "the program reads the click of the button that is gone"),
    kit.KeyDownStep(.LEFT_CTRL),
    kit.Tap(.S),
    kit.KeyUpStep(.LEFT_CTRL),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.editor.problems_open = true; return state.editor.dialog == .SAVE_BROKEN && onDisk("\"cancel\"") }, "saving asks first"),
    kit.Wait(3),
    kit.Capture("editor_broken"),
    kit.Wait(2),
    kit.Tap(.ESCAPE),
    kit.Wait(4),
    kit.KeyDownStep(.LEFT_CTRL),
    kit.Tap(.Z),
    kit.KeyUpStep(.LEFT_CTRL),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return len(state.editor.problems) == 0 && element("actions", {0.99, 0.5}) }, "undo brings the button back and the problem goes"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Tap(.ESCAPE),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.SelectNode(&state.editor, nodeFind("actions")); return true }, "the buttons are selected"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Vertical") }, "the switch of the direction"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.KeyDownStep(.LEFT_CTRL),
    kit.Tap(.S),
    kit.KeyUpStep(.LEFT_CTRL),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !editor_lib.EditorIsDirty(&state.editor) && onDisk("direction = .VERTICAL") }, "saving writes the file"),

    // the theme of a project on the disk: Apply is a step of the undo, Save writes the files
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Horizontal") }, "a change of the layout"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.RequestCommand(&state.editor, .THEME); return source("direction = .HORIZONTAL") }, "and the theme"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("Radius", 50 + 45) }, "its radius"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Type("6"),
    kit.Tap(.ENTER),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return enabled("Apply") && onDisk("theme.max_radius = 8", "theme.odin") }, "Apply"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return themes("theme.max_radius = 6") && onDisk("theme.max_radius = 8", "theme.odin") && onDisk("direction = .VERTICAL") && !enabled("Apply") && text("Not saved: login.odin, theme.odin") }, "it is in the theme, no file is written"),
    kit.KeyDownStep(.LEFT_CTRL), kit.Tap(.Z), kit.KeyUpStep(.LEFT_CTRL),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return themes("theme.max_radius = 8") && state.editor.canvas_themes[0].max_radius == 8 && numberIn("Radius") == "8" && state.editor.theme_open && text("Not saved: login.odin") }, "undo takes it back, in the panel and on the canvas"),
    kit.KeyDownStep(.LEFT_CTRL), kit.Tap(.Y), kit.KeyUpStep(.LEFT_CTRL),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return themes("theme.max_radius = 6") && numberIn("Radius") == "6" && onDisk("theme.max_radius = 8", "theme.odin") }, "redo gives it again"),
    kit.KeyDownStep(.LEFT_CTRL),
    kit.Tap(.S),
    kit.KeyUpStep(.LEFT_CTRL),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !editor_lib.EditorIsDirty(&state.editor) && onDisk("direction = .HORIZONTAL") && onDisk("theme.max_radius = 6", "theme.odin") }, "Save writes both"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        place: string = fmt.tprintf("theme.odin:9  in %s", state.folder)
        place, _ = strings.replace_all(place, "\\", "/", context.temp_allocator)
        return text(place)
    }, "the theme says where it is"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        folder: string = strings.clone(state.folder, context.temp_allocator)
        return editor_lib.EditorOpenFolder(&state.editor, folder) && editor_lib.EditorShow(&state.editor, "LoginLayout")
    }, "opened again, as by the next start"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.canvas_themes[0].max_radius == 6 && !editor_lib.EditorIsDirty(&state.editor) }, "the theme is as it was left"),
    kit.Wait(3),

    // a new theme for one element
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.SelectNode(&state.editor, nodeFind("card")); return true }, "the card is selected"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("The one around it") }, "it has the theme around it"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("New theme...") }, "a new one"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return source("    if ui_default.UiThemed(ctx, CardTheme) {") && source("//ui:theme") && source("CardTheme :: proc(") && state.editor.theme_open && state.editor.project.draft.name == "CardTheme" && len(state.editor.problems) == 0
    }, "the section and its theme are made, and the theme is open"),
    // a light card in the dark program
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.theme_shown.dark && text("The theme around it") }, "it has what is around it"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Built in, light") }, "the built in ones are offered"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return sectionTheme() == ui_default.THEME_LIGHT && !state.editor.canvas_light && !state.editor.theme_shown.dark && !source("THEME_LIGHT") && enabled("Apply") }, "the card is light at once, and nothing is written"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("No other theme") }, "and it can have the changes of the program"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("MainTheme") }, "the other theme"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return lightWithMain() && !source("MainTheme(theme") && enabled("Apply") }, "its radius is that of the program now"),
    // no picture here: the panel says the folder the project is in
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("    theme^ = ui_default.THEME_LIGHT") && source("    MainTheme(theme, metrics)") && lightWithMain() && len(state.editor.problems) == 0 && !enabled("Apply") }, "it is in the source"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editor_lib.EditorUndo(&state.editor) && !source("THEME_LIGHT") }, "and taken back"),
    kit.Wait(3),
    kit.Tap(.ESCAPE),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.editor.theme_open && selected("card") }, "back at the card"),
    kit.KeyDownStep(.LEFT_CTRL),
    kit.Tap(.Z),
    kit.KeyUpStep(.LEFT_CTRL),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("CardTheme") && !source("UiThemed") }, "one undo takes both away"),

    // another layout, with a list and a layout in it
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editor_lib.EditorShow(&state.editor, "SettingsLayout") }, "the other layout"),
    kit.Wait(4),
    kit.Capture("editor_settings"),
    kit.Wait(2),

    // the line: it has no children, so nothing about them is offered. A value that is dragged from nothing goes up frame by frame, and its row stays under the pointer.
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        for &node, i in state.editor.interpreter.document.nodes { if node.procedure == "UiSeparator" { editor_lib.SelectNode(&state.editor, i) } }
        return true
    }, "the line is selected"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !text("Gap") && !text("Padding") && !text("Alignment") && text("none yet") && beside("Margin", 45) }, "it has a margin, no gap"),
    kit.MoveAt(&target), kit.MouseDownStep(), kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.row, state.number = target.y, 0; target.x += 8; return true }, "the pointer goes right"),
    kit.MoveAt(&target), kit.Wait(2), kit.Check(marginGrows, "the margin grows"),
    kit.MoveAt(&target), kit.Wait(2), kit.Check(marginGrows, "and grows"),
    kit.MoveAt(&target), kit.Wait(2), kit.Check(marginGrows, "and grows, no frame without it"),
    kit.MoveAt(&target), kit.Wait(2), kit.Check(marginGrows, "to the end"),
    kit.MouseUpStep(), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("SEPARATOR := ui.BoxStyle{margin = {left = ") && !text("none yet") && state.editor.steps_done == 1 }, "one step, with a style"),
    kit.Capture("editor_margin"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Margin") }, "the word"),
    kit.MoveAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text(editor_lib.HELP_MARGIN) }, "tells what it is"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editor_lib.EditorUndo(&state.editor) && !editor_lib.EditorIsDirty(&state.editor) }, "it is taken back"),
    kit.Wait(3),

    // a title with a background: the column around it is a box like any other
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.EditorShow(&state.editor, "LoginLayout"); editor_lib.SelectNode(&state.editor, nodeFind("title")); editor_lib.RequestCommand(&state.editor, .WRAP_COLUMN); return true }, "a column around the title"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("COLUMN := ui.BoxStyle{direction = .VERTICAL, gap = ") && source("if ui.UiContainer(ctx, \"\", style = &COLUMN) {") && text("Alignment") }, "it is a box with a style"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        editor_lib.RequestProperty(&state.editor, "fill", ui.Paint{role = .ACCENT_SOFT})
        return true
    }, "a color"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.RequestProperty(&state.editor, "padding", ui.PaddingAll(8)); return source("fill = {role = .ACCENT_SOFT}") }, "and room"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("padding = {left = 8, right = 8, top = 8, bottom = 8}") && state.editor.interpreter.problem == "" && len(state.editor.problems) == 0 }, "nothing of the program is lost"),
    kit.Capture("editor_background"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { for editor_lib.EditorUndo(&state.editor) {}; return !editor_lib.EditorIsDirty(&state.editor) }, "all of it is undone"),
    kit.Wait(3),

    // several layers: all of the card go into one container
    kit.Check(proc(ctx: ^kit.Context) -> bool { return row("title") }, "the row of the title"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyDownStep(.LEFT_SHIFT),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return row("actions") }, "the row of the buttons"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyUpStep(.LEFT_SHIFT),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return len(editor_lib.SelectionNodes(&state.editor)) == 3 && row("title") }, "Shift takes everything between"),
    kit.ClickAt(&target, .RIGHT), kit.Wait(4),
    kit.Capture("editor_layer_menu"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.element_menu && text("Wrap in a column") }, "the right button opens the menu for them"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        document := state.editor.interpreter.document
        box: int = editor_lib.SelectionNode(&state.editor)
        return !state.editor.element_menu && document.nodes[document.nodes[box].parent].name == "card" && document.nodes[box].next == editor_lib.NODE_NONE && document.nodes[nodeFind("title")].parent == box && document.nodes[nodeFind("actions")].parent == box
    }, "one column holds them all"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editor_lib.EditorUndo(&state.editor) && !editor_lib.EditorIsDirty(&state.editor) }, "one undo"),
    kit.Wait(3),
    // moved down together, still selected, and deleted
    kit.Check(proc(ctx: ^kit.Context) -> bool { return row("title") }, "the title"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyDownStep(.LEFT_CTRL),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return row("actions") }, "and the buttons"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyUpStep(.LEFT_CTRL),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.RequestCommand(&state.editor, .DUPLICATE); return len(editor_lib.SelectionNodes(&state.editor)) == 2 }, "are copied"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("\"title_2\"") && source("\"actions_2\"") && len(editor_lib.SelectionNodes(&state.editor)) == 2 && selected("title_2") }, "the copies are selected"),
    kit.Tap(.DELETE), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("\"title_2\"") && !source("\"actions_2\"") && selected("actions") }, "and go, both"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { for editor_lib.EditorUndo(&state.editor) {}; return !editor_lib.EditorIsDirty(&state.editor) }, "all of it is undone"),
    kit.Wait(3),

    // the same on the canvas
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("title") }, "the title on the canvas"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyDownStep(.LEFT_CTRL),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // the buttons fill their container: only what is between them is the container itself
        left, right: ui.Rect = rectOf("login"), rectOf("cancel")
        middle: f32 = (left.x + left.z + right.x) * 0.5
        return selected("title") && element("actions", {(middle - rectOf("actions").x) / rectOf("actions").z, 0.5})
    }, "is selected"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyUpStep(.LEFT_CTRL),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return len(editor_lib.SelectionNodes(&state.editor)) == 2 && selected("actions") && element("title") }, "Ctrl takes the buttons too"),
    kit.Wait(3),
    kit.ClickAt(&target, .RIGHT), kit.Wait(4),
    kit.Capture("editor_canvas_menu"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return len(editor_lib.SelectionNodes(&state.editor)) == 2 && text("Wrap in a column") }, "the menu is for both"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        document := state.editor.interpreter.document
        return !state.editor.element_menu && document.nodes[nodeFind("title")].parent == editor_lib.SelectionNode(&state.editor) && document.nodes[nodeFind("actions")].parent == editor_lib.SelectionNode(&state.editor)
    }, "one column holds both"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editor_lib.EditorUndo(&state.editor) && !editor_lib.EditorIsDirty(&state.editor) }, "one undo"),
    kit.Wait(3),
    // Shift takes one out again
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("login") }, "a button"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyDownStep(.LEFT_SHIFT),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("cancel") }, "and the other"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return len(editor_lib.SelectionNodes(&state.editor)) == 2 }, "are two"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return len(editor_lib.SelectionNodes(&state.editor)) == 1 && selected("login") && element("cancel") }, "one again"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyUpStep(.LEFT_SHIFT),
    // a drag of one of them moves both, above the title
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("login") }, "take hold of one"),
    kit.MoveAt(&target), kit.Wait(2), kit.MouseDownStep(), kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("title", {0.5, 0.1}) }, "to the title"),
    kit.MoveAt(&target), kit.Wait(3), kit.MouseUpStep(), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        document := state.editor.interpreter.document
        login, cancel, title: int = nodeFind("login"), nodeFind("cancel"), nodeFind("title")
        return document.nodes[login].parent == nodeFind("card") && document.nodes[login].next == cancel && document.nodes[cancel].next == title && len(editor_lib.SelectionNodes(&state.editor)) == 2
    }, "both are before it"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editor_lib.EditorUndo(&state.editor) && !editor_lib.EditorIsDirty(&state.editor) }, "undone at once"),
    kit.Wait(3),
    // a click on one of several is that one, and its name is changed from the menu
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("title") }, "the title"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.editor.panel = int(editor_lib.Panel.STATE); return len(editor_lib.SelectionNodes(&state.editor)) == 1 && element("title") }, "alone"),
    kit.Wait(3),
    kit.ClickAt(&target, .RIGHT), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Rename") }, "Rename"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Type("heading"), kit.Wait(2), kit.Tap(.ENTER), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("ctx, \"heading\"") && selected("heading") }, "is done in its row"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { for editor_lib.EditorUndo(&state.editor) {}; return !editor_lib.EditorIsDirty(&state.editor) }, "all of it is undone"),
    kit.Wait(3),

    // a change of a value is one of all that are selected: one step, and they stay selected
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("login") }, "a button"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyDownStep(.LEFT_CTRL),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("cancel") }, "and the other"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyUpStep(.LEFT_CTRL),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return both() && selected("cancel") && beside("Disabled", 15) }, "both are selected"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("text = \"Log in\", disabled = true") && source("text = \"Cancel\", disabled = true") && state.editor.steps_done == 1 && both() }, "both are disabled, in one step"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editor_lib.EditorUndo(&state.editor) && source("disabled = s.busy") && !editor_lib.EditorIsDirty(&state.editor) }, "one undo"),
    kit.Wait(4),
    // a value is read from a field of the state: one there is, a new one, and back to a plain value
    kit.Check(proc(ctx: ^kit.Context) -> bool { return markIn("Disabled", "=") }, "where it comes from"),
    kit.ClickAt(&target), kit.Wait(6),
    kit.Capture("editor_value_fields"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Type source") && text("New field") && text("busy") }, "the switches of the state"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return strings.count(state.editor.interpreter.document.source, "disabled = s.busy") == 2 && state.editor.steps_done == 1 && both() && beside("Disabled", 8) }, "both read it"),
    kit.ClickAt(&target), kit.Wait(6),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("New field") }, "a new one"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return source("    cancel_disabled: bool,") && strings.count(state.editor.interpreter.document.source, "disabled = s.cancel_disabled") == 2 && state.editor.steps_done == 2 && both() && beside("Disabled", 8)
    }, "is one step for both"),
    kit.ClickAt(&target), kit.Wait(6),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Plain value") }, "no field"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        plain: bool = strings.count(state.editor.interpreter.document.source, "disabled = false") == 2
        for editor_lib.EditorUndo(&state.editor) {}
        return plain && !editor_lib.EditorIsDirty(&state.editor)
    }, "what it was is written out, and all of it is undone"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target = {state.ctx.screen.x - 150, state.ctx.screen.y * 0.7}; return both() && selected("cancel") }, "they are still selected"),
    kit.MoveAt(&target), kit.Scroll(-15), kit.Wait(4),
    kit.Capture("editor_several"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return hasRow("mixed") && markIn("Width", "reset") && beside("Padding", 45) }, "their padding"),
    kit.ClickAt(&target), kit.Wait(3), kit.Type("9"), kit.Tap(.ENTER), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return strings.count(state.editor.interpreter.document.source, "padding = {left = 9, right = 9, top = 9, bottom = 9}") == 2 && state.editor.steps_done == 1 && both() }, "is set in both"),
    // one side of one of them, then the same side of both: the rest stays what it is in each
    kit.Check(proc(ctx: ^kit.Context) -> bool { return row("login") }, "one alone"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { aimed: bool = !both() && beside("Padding", 20); target.y += 36; return aimed }, "its left side"),
    kit.ClickAt(&target), kit.Wait(3), kit.Type("30"), kit.Tap(.ENTER), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("padding = {left = 30, right = 9, top = 9, bottom = 9}") }, "is wider"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return row("login") }, "it again"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyDownStep(.LEFT_CTRL),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("cancel") }, "with the other"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyUpStep(.LEFT_CTRL),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.row = f32(state.editor.steps_done); aimed: bool = both() && beside("Padding", 68); target.y += 36; return aimed }, "the right side of both"),
    kit.MoveAt(&target), kit.Wait(1), kit.MouseDownStep(), kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target.x += 12; return true }, "it is dragged"), kit.MoveAt(&target), kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target.x += 12; return true }, "it is dragged"), kit.MoveAt(&target), kit.Wait(2),
    kit.MouseUpStep(), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return source("padding = {left = 30, right = 15, top = 9, bottom = 9}") && source("padding = {left = 9, right = 15, top = 9, bottom = 9}") && f32(state.editor.steps_done) == state.row + 1 && both()
    }, "each keeps its other sides, and the drag is one step"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return markIn("Padding", "reset") }, "taken away"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("right = 15") && both() }, "from both"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { for editor_lib.EditorUndo(&state.editor) {}; return !editor_lib.EditorIsDirty(&state.editor) }, "all of it is undone"),
    kit.Wait(3),
    // a text and a button: the margin is the one of the whole button, the size the one of its label
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("cancel") }, "a button"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyDownStep(.LEFT_CTRL),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("title") }, "and a text"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyUpStep(.LEFT_CTRL),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target = {state.ctx.screen.x - 150, state.ctx.screen.y * 0.7}; return both() && selected("title") }, "are selected"),
    kit.MoveAt(&target), kit.Scroll(30), kit.Wait(4), kit.Scroll(-30), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("Margin", 45) }, "the margin"),
    kit.ClickAt(&target), kit.Wait(3), kit.Type("7"), kit.Tap(.ENTER), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("size = 20, margin = {left = 7, right = 7, top = 7, bottom = 7}") && source("CANCEL := ui.ButtonStyle{box = {margin = {left = 7, right = 7, top = 7, bottom = 7}}}") }, "of the button is around it"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("Size", 45) }, "the size"),
    kit.ClickAt(&target), kit.Wait(3), kit.Type("18"), kit.Tap(.ENTER), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("size = 18, margin") && source("label = {size = 18}") && both() }, "is the one of its label"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { for editor_lib.EditorUndo(&state.editor) {}; return !editor_lib.EditorIsDirty(&state.editor) }, "undone"),
    kit.Wait(3),
    // a container and one that is inside of it: both are meant. One corner of the radius: the others stay.
    kit.Check(proc(ctx: ^kit.Context) -> bool { return row("card") }, "the card"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyDownStep(.LEFT_CTRL),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return row("actions") }, "and the buttons in it"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyUpStep(.LEFT_CTRL),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.RequestProperty(&state.editor, "gap", f32(11)); return hasRow("mixed") }, "have different gaps"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return strings.count(state.editor.interpreter.document.source, "gap = 11") == 2 && !hasRow("Result") }, "and one after the change"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        editor_lib.RequestProperty(&state.editor, "radii", ui.PartCorners{1, 2, 3, 4})
        state.editor.edit.side = 3
        return true
    }, "a corner"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return source("radii = {left_top = 1, right_top = 2, right_bottom = 3, left_bottom = 4}") && strings.count(state.editor.interpreter.document.source, "right_bottom = 3") == 2 && strings.count(state.editor.interpreter.document.source, "right_top = 2") == 1
    }, "is changed in both, the others are not"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.RequestReset(&state.editor, "radii"); return true }, "it goes"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("radii") && strings.count(state.editor.interpreter.document.source, "gap = 11") == 2 }, "from both"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { for editor_lib.EditorUndo(&state.editor) {}; return !editor_lib.EditorIsDirty(&state.editor) }, "all of it is undone"),
    kit.Wait(3),

    // one style for several: the one of the first that has one, here the shown button has none
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("login") }, "a button"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyDownStep(.LEFT_CTRL),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("cancel") }, "and another"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyUpStep(.LEFT_CTRL),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target = {state.ctx.screen.x - 150, state.ctx.screen.y * 0.6}; return true }, "the style in the inspector"),
    kit.MoveAt(&target), kit.Scroll(30), kit.Wait(12), kit.Scroll(-4), kit.Wait(12),
    kit.Capture("editor_share_style"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected("cancel") && text("Use LOGIN for all 2") }, "it says which one"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("text = \"Cancel\", style = &LOGIN)") && rectOf("cancel").z == 120 && state.editor.steps_done == 1 && both() && !text("Use LOGIN for all 2") && !text("Make own style here") }, "both have it, in one step"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.RequestProperty(&state.editor, "radius", f32(3)); return true }, "a change"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return strings.count(state.editor.interpreter.document.source, "radius = 3") == 1 && both() }, "is written once"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("cancel") }, "one alone"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target = {state.ctx.screen.x - 150, state.ctx.screen.y * 0.6}; return true }, "the style in the inspector"),
    kit.MoveAt(&target), kit.Scroll(30), kit.Wait(12), kit.Scroll(-4), kit.Wait(12),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !both() && text("LOGIN is used by 2 elements: they all change.") && text("Make own style here") }, "says that it shares"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("CANCEL := ui.ButtonStyle{") && source("style = &CANCEL)") && strings.count(state.editor.interpreter.document.source, "radius = 3") == 2 }, "a copy of its own"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { for editor_lib.EditorUndo(&state.editor) {}; return !editor_lib.EditorIsDirty(&state.editor) }, "all of it is undone"),
    kit.Wait(3),
    // the shown one has a style: the other gets it, and what nothing uses any more is taken out
    kit.Check(proc(ctx: ^kit.Context) -> bool { return row("error") }, "a text"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyDownStep(.LEFT_CTRL),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return row("title") }, "and another"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyUpStep(.LEFT_CTRL),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target = {state.ctx.screen.x - 150, state.ctx.screen.y * 0.6}; return true }, "the style in the inspector"),
    kit.MoveAt(&target), kit.Scroll(30), kit.Wait(12), kit.Scroll(-4), kit.Wait(12),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected("title") && text("Use TITLE for all 2") }, "the one of the shown text"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("or password\", &TITLE)") && !source("ERROR") && state.editor.interpreter.problem == "" && state.editor.steps_done == 1 && both() }, "is the one of both"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editor_lib.EditorUndo(&state.editor) && source("ERROR := ui.TextStyle") && !editor_lib.EditorIsDirty(&state.editor) }, "one undo"),
    kit.Wait(3),
    // none has one: a new one, by the menu
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.SelectNode(&state.editor, nodeFind("cancel")); editor_lib.RequestCommand(&state.editor, .DUPLICATE); return true }, "a copy of a button"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("cancel") }, "it"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyDownStep(.LEFT_CTRL),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("cancel_2") }, "and another"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.KeyUpStep(.LEFT_CTRL),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target = {state.ctx.screen.x - 150, state.ctx.screen.y * 0.6}; return true }, "the style in the inspector"),
    kit.MoveAt(&target), kit.Scroll(30), kit.Wait(12), kit.Scroll(-4), kit.Wait(12),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return both() && text("One new style for all 2") && element("cancel_2") }, "have no style"),
    kit.ClickAt(&target, .RIGHT), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Share one style") }, "the menu has it too"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("BUTTON := ui.ButtonStyle{}") && strings.count(state.editor.interpreter.document.source, "style = &BUTTON)") == 2 && both() }, "one for both"),
    // three share it: two of them get one of their own, together
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.RequestCommand(&state.editor, .DUPLICATE); return true }, "two more"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target = {state.ctx.screen.x - 150, state.ctx.screen.y * 0.6}; return true }, "the style in the inspector"),
    kit.MoveAt(&target), kit.Scroll(30), kit.Wait(12), kit.Scroll(-4), kit.Wait(12),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return both() && text("Make own style for these 2") }, "are parted from the others"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return strings.count(state.editor.interpreter.document.source, "style = &BUTTON)") == 2 && strings.count(state.editor.interpreter.document.source, "style = &CANCEL_3)") == 2 && both() && state.editor.interpreter.problem == "" }, "and share the new one"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { for editor_lib.EditorUndo(&state.editor) {}; return !editor_lib.EditorIsDirty(&state.editor) }, "all of it is undone"),
    kit.Wait(3),

    // a style by its name, out of the ones a button can have
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("cancel") }, "a button"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target = {state.ctx.screen.x - 150, state.ctx.screen.y * 0.6}; return true }, "the style in the inspector"),
    kit.MoveAt(&target), kit.Scroll(30), kit.Wait(12), kit.Scroll(-4), kit.Wait(12),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !both() && text("none yet") }, "has none"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("LOGIN") && !text("CARD") && !text("TITLE") }, "the styles of buttons are in the list"),
    kit.Capture("editor_style_list"),
    kit.Wait(2),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("text = \"Cancel\", style = &LOGIN)") && selected("cancel") && state.editor.steps_done == 1 && enabled("Rename...") }, "it has the one of the other button"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Type("primary button"), kit.Wait(3),
    kit.Capture("editor_style_rename"),
    kit.Wait(2),
    kit.Tap(.ENTER), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("PRIMARY_BUTTON := ui.ButtonStyle{") && strings.count(state.editor.interpreter.document.source, "style = &PRIMARY_BUTTON)") == 2 && !source("LOGIN") && state.editor.steps_done == 2 && text("PRIMARY_BUTTON") && !hasRow("New name") && state.editor.interpreter.problem == "" }, "another name, for both"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("none yet") }, "no style"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("text = \"Cancel\")") && source("PRIMARY_BUTTON := ") && state.editor.steps_done == 3 }, "the style stays for the other"),
    // the other one gives it back too: nothing uses it, and the list can take it away
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("login") }, "the other button"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected("login") && text("PRIMARY_BUTTON") }, "has it still"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !text("Delete 1 unused style") && text("none yet") }, "one that is used is not offered"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.steps_done == 4 && source("PRIMARY_BUTTON := ") && text("none yet") }, "nothing has it"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Capture("editor_style_unused"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("PRIMARY_BUTTON (unused)") && text("Delete 1 unused style") }, "the list says so"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("PRIMARY_BUTTON") && state.editor.steps_done == 5 && selected("login") && text("PRIMARY_BUTTON is deleted") && len(state.editor.problems) == 0 && state.editor.interpreter.problem == "" }, "it is gone from the source"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editor_lib.EditorUndo(&state.editor) && source("PRIMARY_BUTTON := ") }, "one undo brings it back"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target = {71, 13}; return true }, "the menu Edit has them too"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Delete unused styles") }, "by their names"),
    kit.ClickAt(&target), kit.Wait(6),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("PRIMARY_BUTTON") }, "the one"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("PRIMARY_BUTTON") && state.editor.steps_done == 5 && selected("login") }, "gone again"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { for editor_lib.EditorUndo(&state.editor) {}; return !editor_lib.EditorIsDirty(&state.editor) }, "all of it is undone"),
    kit.Wait(3),

    // a text whose condition is false has a style too: it is there when the text comes
    kit.Check(proc(ctx: ^kit.Context) -> bool { return row("error") }, "the text of a refused try"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target = {state.ctx.screen.x - 150, state.ctx.screen.y * 0.6}; return selected("error") && rectOf("error") == {} }, "is not on the canvas"),
    kit.MoveAt(&target), kit.Scroll(30), kit.Wait(12),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Not on the canvas now: it is shown when s.failed && !s.busy.") && hasRow("Face") && beside("Size", 45) }, "says why, and has its style"),
    kit.Capture("editor_unseen"),
    kit.Wait(2),
    kit.ClickAt(&target), kit.Wait(3), kit.Type("26"), kit.Tap(.ENTER), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("ERROR := ui.TextStyle{ink = {role = .DANGER}, size = 26}") && state.editor.steps_done == 1 && beside("Show it", 8) }, "its size"),
    // it can be on the canvas while it is selected, and the values stay
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        failed, _ := state.editor.interpreter.state["failed"].(bool)
        return !failed && rectOf("error").w >= 26 && rectOf("hint") == {} && text("Shown here although this is false: s.failed && !s.busy.")
    }, "it is shown in the place of the hint"),
    kit.Capture("editor_shown"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.SelectNode(&state.editor, nodeFind("title")); return true }, "another one"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        gone: bool = rectOf("error") == {} && rectOf("hint") != {} && !text("Show it")
        editor_lib.SelectNode(&state.editor, nodeFind("error"))
        return gone
    }, "only while it is selected"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return rectOf("error") != {} && beside("Show it", 8) }, "it is back"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return rectOf("error") == {} && !state.editor.show_hidden && text("Sample values") }, "until it is switched off"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.StateSet(&state.editor.interpreter, "failed", true); return state.editor.panel == int(editor_lib.Panel.STATE) }, "the values of the canvas"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return rectOf("error").w > 25.9 && !text("Sample values") }, "it is as it was made"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.StateSet(&state.editor.interpreter, "failed", false); state.editor.panel = int(editor_lib.Panel.LAYERS); for editor_lib.EditorUndo(&state.editor) {}; return !editor_lib.EditorIsDirty(&state.editor) }, "all of it is undone"),
    kit.Wait(3),

    // what a closed section holds: it opens for it
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.RequestInsertAt(&state.editor, "UiCollapsing", nodeFind("card"), nodeFind("actions")); return true }, "a section"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.RequestInsertAt(&state.editor, "UiText", sectionNode(), editor_lib.NODE_NONE); return sectionNode() != editor_lib.NODE_NONE }, "with a text"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        there: bool = sectionText() != editor_lib.NODE_NONE && sectionTextRect() != {}
        for &element in state.editor.canvas.elements[:state.editor.canvas.element_count] { if ui.UiIsOpen(&state.editor.canvas, element.decl.id) { ui.UiOpenSet(&state.editor.canvas, element.decl.id, false) } }
        editor_lib.SelectNode(&state.editor, sectionText())
        return there
    }, "the section is closed"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        note: bool = text(fmt.tprintf("Not on the canvas now: the section around it is closed: %s.", state.editor.interpreter.document.nodes[sectionNode()].name))
        return note && sectionTextRect() == {} && !text("Sample values") && beside("Show it", 8)
    }, "says so"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return sectionTextRect() != {} && state.editor.show_hidden }, "it opens for the text"),
    kit.Capture("editor_shown_section"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.SelectNode(&state.editor, nodeFind("title")); return true }, "another one"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        closed: bool = sectionTextRect() == {}
        state.editor.show_hidden = false
        for editor_lib.EditorUndo(&state.editor) {}
        return closed && !editor_lib.EditorIsDirty(&state.editor)
    }, "it is closed again, and all of it is undone"),
    kit.Wait(3),

    // what an argument points at is chosen from the fields of the state, or a new one is made
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.RequestInsertAt(&state.editor, "UiMenuItem", nodeFind("card"), nodeFind("actions")); return true }, "a menu item"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("none") && beside("Checked", 8) }, "its mark points at nothing"),
    kit.ClickAt(&target), kit.Wait(6),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return hasRow("Part") && !hasRow("Applies to") }, "a menu item has the parts of the style of all, and no style of its own"),
    kit.Capture("editor_field_choice"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("busy") && text("New field") }, "the fields that fit, and a new one"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        source: string = state.editor.interpreter.document.source
        return strings.contains(source, "    menuitem_checked: bool,") && strings.contains(source, `"menuitem", checked = &s.menuitem_checked)`) && text("menuitem_checked") && beside("Checked", 8)
    }, "the field is in the state and in the call"),
    kit.ClickAt(&target), kit.Wait(6),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("none") }, "the list again"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        taken: bool = !strings.contains(state.editor.interpreter.document.source, "checked =")
        for editor_lib.EditorUndo(&state.editor) {}
        return taken && !editor_lib.EditorIsDirty(&state.editor)
    }, "none takes it out of the call, and all of it is undone"),
    kit.Wait(3),

    // in a loop the fields of its element are in the list, and get new ones
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editor_lib.EditorShow(&state.editor, "PageLayout") }, "a layout with a list"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.SelectNode(&state.editor, nodeFind("title")); return nodeFind("title") != editor_lib.NODE_NONE }, "the title of a card"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("card.title") && besideText() }, "is the one of the element"),
    kit.ClickAt(&target), kit.Wait(6),
    kit.Capture("editor_loop_fields"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("about") && text("New field of card") && text("card.words") }, "what the element has, then the state"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("\"title\", card.words, &CARD_TITLE)") && text("card.words") && besideText() }, "another field"),
    kit.ClickAt(&target), kit.Wait(6),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("New field of card") }, "a new one"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("    title_text: string,") && source("\"title\", card.title_text, &CARD_TITLE)") && state.editor.interpreter.problem == "" && besideText() }, "is in the struct of the element"),
    kit.ClickAt(&target), kit.Wait(6),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Plain value") }, "no field"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        plain: bool = source("\"title\", \"Title text\", &CARD_TITLE)")
        for editor_lib.EditorUndo(&state.editor) {}
        return plain && !editor_lib.EditorIsDirty(&state.editor) && editor_lib.EditorShow(&state.editor, "LoginLayout")
    }, "what the first one shows is written out, and all of it is undone"),
    kit.Wait(3),

    // a condition and a loop are put around an element, and the list of what they are about opens
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.SelectNode(&state.editor, nodeFind("title")); editor_lib.RequestCommand(&state.editor, .WRAP_IF); return true }, "show it only when..."),
    kit.Wait(6),
    kit.Capture("editor_condition"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("if true {") && text("Shown when") && text("always") && text("not busy") }, "the switches of the state"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("        if !s.busy {") && source("            ui.UiText(ctx, \"title\"") && rectOf("title") != {} && beside("Shown when", 8) }, "the title is there while it is not busy"),
    kit.ClickAt(&target), kit.Wait(6),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("New field") }, "a switch of its own"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("    title_shown: bool,") && source("if s.title_shown {") && rectOf("title") != {} }, "is on, so the title stays there"),
    // what is shown when it is off: a text to go on with, on the canvas although the switch is on
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Show something else") }, "nothing is shown otherwise"),
    kit.ClickAt(&target), kit.Wait(6),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("        } else {") && selected("text") && rectOf("text") != {} && rectOf("title") == {} && text("Show it") }, "a text in the place of the title"),
    kit.Capture("editor_else"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        document: ^editor_lib.Document = state.editor.interpreter.document
        editor_lib.SelectNode(&state.editor, document.nodes[nodeFind("text")].parent)
        state.editor.show_hidden = false
        return true
    }, "the else around it"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return rectOf("title") != {} && text("Shown when this is false: s.title_shown.") && text("Select condition") }, "says what it is the other side of"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Shown when") && text("Select else") }, "and back to the condition"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { for editor_lib.EditorUndo(&state.editor) {}; return !editor_lib.EditorIsDirty(&state.editor) }, "all of it is undone"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.SelectNode(&state.editor, nodeFind("actions")); editor_lib.RequestCommand(&state.editor, .WRAP_FOR); return true }, "repeat it"),
    kit.Wait(6),
    kit.Capture("editor_loop"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("for i in 0 ..< 3 {") && source("ui.UiFormat(ctx, \"actions%d\", i)") && text("For each of") && text("New list") }, "three times, with names of their own"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("Item :: struct {") && source("    items: []Item,") && source("for item, i in s.items {") && state.editor.interpreter.problem == "" && text("item, i") }, "a new list with a struct for its fields"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { for editor_lib.EditorUndo(&state.editor) {}; return !editor_lib.EditorIsDirty(&state.editor) }, "all of it is undone"),
    kit.Wait(3),

    // a button without a picture has one text to place, a container has children in a direction
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.SelectNode(&state.editor, nodeFind("login")); target = {state.ctx.screen.x - 150, state.ctx.screen.y * 0.6}; return true }, "a button"),
    kit.Wait(3),
    kit.MoveAt(&target), kit.Scroll(30), kit.Wait(12), kit.Scroll(-4), kit.Wait(12),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return hasRow("Alignment") && hasRow("Padding") && !hasRow("Direction") && !hasRow("Spread") }, "only what does something for it"),
    kit.Capture("editor_one_child"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.SelectNode(&state.editor, nodeFind("actions")); return true }, "the container around it"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return hasRow("Alignment") && hasRow("Direction") }, "has a direction"),
    kit.Scroll(30), kit.Wait(12),

    // a frame from beside the card: a widget it touches, a container that is in it as a whole
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        editor_lib.SelectNode(&state.editor, nodeFind("title"))
        return element("card", {-0.1, 0.02})
    }, "beside the card"),
    kit.Wait(3),
    kit.MoveAt(&target), kit.Wait(2), kit.MouseDownStep(), kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("title", {0.1, 0.5}) }, "to the title"),
    kit.MoveAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return len(editor_lib.SelectionNodes(&state.editor)) == 1 && selected("title") }, "the title is in it, the card around it is not"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("login") }, "down to a button"),
    kit.MoveAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        nodes: []int = editor_lib.SelectionNodes(&state.editor)
        return len(nodes) >= 3 && slice.contains(nodes, nodeFind("title")) && slice.contains(nodes, nodeFind("login")) && !slice.contains(nodes, nodeFind("actions")) && !slice.contains(nodes, nodeFind("cancel"))
    }, "everything down to it, and one of the two buttons"),
    kit.Capture("editor_frame"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("card", {0.99, 0.97}) }, "and around the row of the buttons"),
    kit.MoveAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return slice.contains(editor_lib.SelectionNodes(&state.editor), nodeFind("actions")) && !slice.contains(editor_lib.SelectionNodes(&state.editor), nodeFind("login")) }, "which is one then"),
    kit.Tap(.ESCAPE), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.drag.kind == .NONE && len(editor_lib.SelectionNodes(&state.editor)) <= 1 && state.editor.dialog == .NONE }, "Escape takes it back"),
    kit.MouseUpStep(), kit.Wait(3),
    // Ctrl starts one on an element too, and what was selected stays
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.SelectNode(&state.editor, nodeFind("title")); return element("login", {0.1, 0.2}) }, "the title, then from a button"),
    kit.Wait(3),
    kit.KeyDownStep(.LEFT_CTRL),
    kit.MoveAt(&target), kit.Wait(2), kit.MouseDownStep(), kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected("title") && element("cancel", {0.3, 0.7}) }, "to the other"),
    kit.MoveAt(&target), kit.Wait(3), kit.MouseUpStep(), kit.Wait(3),
    kit.KeyUpStep(.LEFT_CTRL),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        nodes: []int = editor_lib.SelectionNodes(&state.editor)
        return len(nodes) == 3 && slice.contains(nodes, nodeFind("title")) && slice.contains(nodes, nodeFind("login")) && slice.contains(nodes, nodeFind("cancel")) && !editor_lib.EditorIsDirty(&state.editor)
    }, "all three"),

    // an element is dragged from the list to its place
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.editor.panel = int(editor_lib.Panel.ADD); return true }, "what can be added"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Find") }, "by its name"),
    kit.ClickAt(&target), kit.Wait(3), kit.Type("toggle"), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Toggle") }, "a check box"),
    kit.MoveAt(&target), kit.Wait(2), kit.MouseDownStep(), kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("title", {0.5, 0.1}) }, "above the title"),
    kit.MoveAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.drag.kind == .ADD && state.editor.drag.parent == nodeFind("card") && state.editor.drag.before == nodeFind("title") }, "a line shows where"),
    kit.Capture("editor_add_drag"),
    kit.Wait(2),
    kit.Tap(.ESCAPE), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.drag.kind == .NONE && !state.ctx.drag.active && state.editor.dialog == .NONE }, "Escape lets go of it"),
    kit.MouseUpStep(), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !editor_lib.EditorIsDirty(&state.editor) && len(editor_lib.SelectionNodes(&state.editor)) == 3 && text("Toggle") }, "nothing was added"),
    kit.MoveAt(&target), kit.Wait(2), kit.MouseDownStep(), kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("title", {0.5, 0.1}) }, "again"),
    kit.MoveAt(&target), kit.Wait(3), kit.MouseUpStep(), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        document := state.editor.interpreter.document
        added: int = editor_lib.SelectionNode(&state.editor)
        return document.nodes[added].procedure == "UiToggle" && document.nodes[added].next == nodeFind("title") && document.nodes[added].parent == nodeFind("card") && state.editor.steps_done == 1 && state.editor.interpreter.problem == ""
    }, "it is before the title, and selected"),
    // let go beside the canvas it is nothing
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editor_lib.EditorUndo(&state.editor) && text("Toggle") }, "one undo"),
    kit.Wait(3),
    kit.MoveAt(&target), kit.Wait(2), kit.MouseDownStep(), kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target = {state.ctx.screen.x - 150, state.ctx.screen.y * 0.7}; return true }, "over the inspector"),
    kit.MoveAt(&target), kit.Wait(3), kit.MouseUpStep(), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.editor.panel, state.editor.find_length = int(editor_lib.Panel.LAYERS), 0; return !editor_lib.EditorIsDirty(&state.editor) && state.editor.drag.kind == .NONE }, "nothing happens"),
    kit.Wait(3),

    // a theme gets another name and goes, in the files that name it: one step of the undo each
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        shown: bool = editor_lib.EditorShow(&state.editor, "MixerLayout")
        editor_lib.SelectNode(&state.editor, nodeFind("master"))
        editor_lib.ThemeShow(&state.editor, "", "MixerTheme")
        return shown
    }, "the theme of the mixer"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return enabled("Delete") && enabled("Rename...") }, "Rename"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Type("desk"),
    kit.Wait(3),
    kit.Tap(.ENTER),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return themes("DeskTheme ::") && !themes("MixerTheme") && source("UiThemed(ctx, DeskTheme)") && state.editor.project.draft.name == "DeskTheme" && len(state.editor.problems) == 0 && !text("New name") }, "it has the new name in both files"),
    kit.KeyDownStep(.LEFT_CTRL), kit.Tap(.Z), kit.KeyUpStep(.LEFT_CTRL),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return themes("MixerTheme ::") && source("UiThemed(ctx, MixerTheme)") && !editor_lib.EditorIsDirty(&state.editor) }, "one undo takes it back in both"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.theme_open && state.editor.project.draft.name == "MainTheme" && !enabled("Delete") }, "the theme of the program cannot go"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.ThemeShow(&state.editor, "", "MixerTheme"); return true }, "the other one"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return enabled("Delete") }, "Delete"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !themes("MixerTheme") && !source("UiThemed") && !source("import ui_default") && selected("master") && state.editor.theme_open && state.editor.project.draft.name == "MainTheme" && len(state.editor.problems) == 0 }, "the theme and its section are gone, the element is still selected"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.RequestCommand(&state.editor, .RELOAD); return true }, "read again from the disk"),
    kit.Wait(3),
    kit.Tap(.ESCAPE),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.RequestCommand(&state.editor, .RELOAD); return state.editor.dialog == .NONE && !themes("MixerTheme") }, "asks first"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return enabled("Read again") }, "Read again"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return themes("MixerTheme") && !editor_lib.EditorIsDirty(&state.editor) && state.editor.interpreter.layout == "MixerLayout" }, "it is as on the disk"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editor_lib.EditorShow(&state.editor, "SettingsLayout") }, "the settings again"),
    kit.Wait(3),

    // the layout of the widgets themselves: a copy of the one of the library, for every button of the program
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.EditorShow(&state.editor, "LoginLayout"); editor_lib.SelectNode(&state.editor, nodeFind("login")); return true }, "the login button"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Built in") && markIn("Made by", "edit") }, "its layout is the one of the library"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.interpreter.layout == "ButtonLayout" && source("//ui:layout") && source("parts.layouts.button = ButtonLayout") && source("ui.UiWidget(ctx, &s.widget, s.box)") && state.editor.interpreter.problem == "" }, "a copy is in the project, and open"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("label") }, "its label"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected("label") && text("Every button has it: a change is one of all.") && !text("Applies to") }, "is an element of its own"),
    kit.Capture("widget_layout"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { document := state.editor.interpreter.document; editor_lib.SelectNode(&state.editor, document.nodes[nodeFind("label")].parent); editor_lib.RequestCommand(&state.editor, .MOVE_UP); return rectOf("icon").x < rectOf("label").x }, "the text is moved before the picture"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return rectOf("label").x < rectOf("icon").x }, "and is there"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        for &node, i in state.editor.interpreter.document.nodes { if node.procedure == "UiWidget" { editor_lib.SelectNode(&state.editor, i) } }
        return true
    }, "the box around both"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return hasRow("Gap") }, "has the gap between them"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.SelectNode(&state.editor, nodeFind("label")); editor_lib.RequestProperty(&state.editor, "size", f32(20)); return true }, "its size"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("SHARED_BUTTON") && rectOf("label").w >= 20 && source("s.label.own, s.label.base") }, "is the one of every button"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.SelectNode(&state.editor, 0 + nodeFind("label")); editor_lib.RequestInsert(&state.editor, "UiToggle"); return true }, "a check box in a button"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("UiToggle") && state.editor.message_bad }, "cannot be"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.RequestInsert(&state.editor, "UiContainer"); return true }, "a box"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("if ui.UiContainer(ctx, \"container\")") && state.editor.interpreter.problem == "" }, "can"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editor_lib.EditorShow(&state.editor, "LoginLayout") }, "the layout with the buttons"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.SelectNode(&state.editor, nodeFind("cancel")); return state.editor.interpreter.problem == "" && rectOf("cancel").z > 0 }, "its buttons are made by it"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("Made by", 60) }, "which one"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Built in") }, "Built in"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("parts.layouts.button") && source("ButtonLayout ::") }, "the library again, and the function stays"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { for editor_lib.EditorUndo(&state.editor) {}; return !editor_lib.EditorIsDirty(&state.editor) && editor_lib.EditorShow(&state.editor, "SettingsLayout") }, "all of it is undone"),
    kit.Wait(3),

    // nothing that is not saved is lost without a question: the close button of the window, another project
    kit.CloseWindow(),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { closed: bool = state.editor.quit && state.editor.dialog == .NONE; state.editor.quit = false; return closed }, "saved: the window closes"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.SelectNode(&state.editor, nodeFind("quality")); return true }, "something is selected"),
    kit.Wait(3),
    kit.Tap(.ESCAPE), kit.Wait(3), kit.Tap(.ESCAPE), kit.Wait(3), kit.Tap(.ESCAPE), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.dialog == .NONE && state.editor.selection.depth == 0 }, "Escape goes up"),
    kit.Tap(.ESCAPE), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.editor.quit && text("Everything is saved.") && !text("Save and quit") }, "at the top it asks, also when all is saved"),
    kit.Tap(.ESCAPE), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.editor.quit && state.editor.dialog == .NONE }, "the next one closes the question"),
    kit.Tap(.ESCAPE), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return enabled("Quit") }, "Quit"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { closed: bool = state.editor.quit && state.editor.dialog == .NONE; state.editor.quit = false; return closed }, "ends it"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.RequestCommand(&state.editor, .INTERACT); return true }, "in use"),
    kit.Wait(3), kit.Tap(.ESCAPE), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.dialog == .QUIT }, "it asks too"),
    kit.Tap(.ESCAPE), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.RequestCommand(&state.editor, .INTERACT); return state.editor.dialog == .NONE }, "back to editing"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.SelectNode(&state.editor, nodeFind("quality")); return true }, "the quality"),
    kit.Wait(3),
    kit.Tap(.DELETE),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return editor_lib.EditorIsDirty(&state.editor) }, "is taken away"),
    kit.CloseWindow(),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.editor.quit && text("Some changes are not saved.") && text("Save and quit") }, "not saved: it asks"),
    kit.CloseWindow(),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.editor.quit && text("Save and quit") }, "and stays when the window is closed again"),
    kit.Tap(.ESCAPE),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.editor.quit && state.editor.dialog == .NONE && editor_lib.EditorIsDirty(&state.editor) }, "Escape goes on working"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.editor.open_wanted = strings.clone(state.folder); return true }, "another project"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Save and open") }, "asks too"),
    kit.Tap(.ESCAPE),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.open_wanted == "" && editor_lib.EditorIsDirty(&state.editor) }, "it was not opened"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.editor.open_wanted = strings.clone(state.folder); return true }, "once more"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Save and open") }, "Save and open"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.open_wanted == "" && !editor_lib.EditorIsDirty(&state.editor) && !onDisk(`"quality"`, "settings.odin") }, "saved, and opened"),

    // a page as of the web, in a narrow window: the cards wrap, and what is auto and spread can be changed
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.editor.canvas_size = {420, 560}; return editor_lib.EditorShow(&state.editor, "PageLayout") }, "the page is opened"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.SelectNode(&state.editor, nodeFind("cards")); return state.editor.interpreter.problem == "" }, "the cards"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Own size") && hasRow("Wrap") && hasRow("Alignment") && rectOf("cards").w > 90 }, "they are a row that wraps"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target = {state.ctx.screen.x - 150, state.ctx.screen.y * 0.7}; return true }, "the inspector"),
    kit.MoveAt(&target), kit.Scroll(30), kit.Wait(4), kit.Scroll(-3), kit.Wait(4),
    kit.Capture("editor_page"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.row = rectOf("cards").w; return text("No") }, "No for the wrapping"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("wrap = .NO") && rectOf("cards").w < state.row }, "puts them in one line"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Yes") }, "Yes"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("wrap = .YES") && rectOf("cards").w == state.row }, "wraps them again"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target = {state.ctx.screen.x - 150, state.ctx.screen.y * 0.7}; return true }, "the inspector"),
    kit.MoveAt(&target), kit.Scroll(-3), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return numberIn("Gap") == "10" && numberIn("Line gap") == "16" && beside("Line gap", 45) }, "the lines are further apart than the cards"),
    kit.ClickAt(&target), kit.Wait(3), kit.Type("30"), kit.Tap(.ENTER), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("line_gap = 30") && abs(rectOf("cards").w - state.row - 14) < 0.1 }, "more room between them"),
    kit.Capture("editor_line_gap"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return markIn("Line gap", "reset") }, "without one"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("line_gap") && numberIn("Line gap") == "10" && abs(rectOf("cards").w - state.row + 6) < 0.1 }, "it is the gap"),

    // higher than its lines: they share the room until one says where they are, and as a column the cards go on beside each other
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.RequestProperty(&state.editor, "height", ui.Fixed(300)); return true }, "a height"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.row = cardsTop(); return hasRow("Align lines") && beside("Align lines", 60) }, "the lines leave room"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("End") }, "End"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("align_lines = .END") && cardsTop() > state.row + 10 }, "they are at the end"),
    kit.Capture("editor_align_lines"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.RequestProperty(&state.editor, "height", ui.Fixed(150)); return true }, "less height"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.RequestProperty(&state.editor, "direction", ui.PartFlow.VERTICAL); return true }, "and a column"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { first, last := cardEnds(); return hasRow("Wrap") && last.x >= first.x + first.z + 5 && last.y < first.y + first.w }, "goes on beside itself"),
    kit.Capture("editor_columns"),
    kit.Wait(2),
    kit.KeyDownStep(.LEFT_CTRL), kit.Tap(.Z), kit.Wait(3), kit.Tap(.Z), kit.Wait(3), kit.Tap(.Z), kit.Wait(3), kit.Tap(.Z), kit.KeyUpStep(.LEFT_CTRL), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("align_lines") && !source("height = {kind = .FIXED, min = 150") && abs(rectOf("cards").w - 300) > 1 }, "as it was"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.SelectNode(&state.editor, nodeFind("foot")); return true }, "the foot"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !hasRow("Alignment") && !hasRow("Align X") && hasRow("Align Y") && beside("Spread", 60) }, "children that are spread have no alignment along the row"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Evenly") }, "Evenly"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("spread = .EVENLY") && rectOf("left").x > rectOf("foot").x + 10 }, "leaves room before the first one too"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target = {state.ctx.screen.x - 150, state.ctx.screen.y * 0.7}; return true }, "the inspector"),
    kit.MoveAt(&target), kit.Scroll(-4), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return rectOf("foot").y > 400 && markIn("  auto", "t") }, "the foot is at the end of the page"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("auto_margin = {.TOP}") && rectOf("foot").y < 400 }, "without the margin above it follows the cards"),

    // the paragraph: where it breaks, the room between its lines and its letters
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        editor_lib.StateSet(&state.editor.interpreter, "about", "Boxes, colors and texts of a page are changed here, and the source of the program says the same a moment later.")
        editor_lib.SelectNode(&state.editor, nodeFind("about"))
        return true
    }, "the paragraph"),
    kit.Wait(3), kit.Scroll(30), kit.Wait(4), kit.Scroll(-2), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.row = rectOf("about").w; return state.row > 40 && numberIn("Line height") == "1.50" && numberIn("Spacing") == "0.0" }, "it has several lines"),
    kit.Capture("editor_text"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Dots") }, "Dots"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("wrap = .DOTS, line_height = 1.5") && rectOf("about").w < state.row * 0.6 }, "cut it to one line"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Words") }, "Words"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return rectOf("about").w == state.row && markIn("Line height", "reset") }, "break it again"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("line_height") && abs(rectOf("about").w - state.row / 1.5) < 1 && numberIn("Line height") == "1.00" }, "without a line height the lines are as close as the font says"),

    // the box of a card: a width for each side, a radius for each corner, and how much is seen of it
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        editor_lib.SelectNode(&state.editor, state.editor.interpreter.document.nodes[nodeFind("title")].parent)
        target = {state.ctx.screen.x - 150, state.ctx.screen.y * 0.7}
        return true
    }, "a card"),
    kit.Wait(3), kit.MoveAt(&target), kit.Scroll(30), kit.Wait(4), kit.Scroll(-30), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return numberIn("Border width") == "mixed" && numberIn("Radius") == "mixed" && numberIn("Opacity") == "1.00" }, "its sides and corners differ"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("Opacity", 45) }, "the opacity"),
    kit.ClickAt(&target), kit.Wait(3), kit.Type("0.5"), kit.Tap(.ENTER), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("3, 3}, opacity = 0.5}") && numberIn("Opacity") == "0.50" }, "half of the cards is seen"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("  corners", 20) }, "the left top corner"),
    kit.ClickAt(&target), kit.Wait(3), kit.Type("20"), kit.Tap(.ENTER), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("radii = {left_top = 20, right_top = 12, right_bottom = 3, left_bottom = 3}") }, "is rounder"),
    kit.Capture("editor_paint"),
    kit.Wait(2),
    // the left side of the border gets a color of its own: the swatches are the sides, the one that is clicked has a row
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // wide, to see how two colors meet
        editor_lib.RequestProperty(&state.editor, "border_widths", ui.Padding{8, 1, 4, 1})
        return !text("  Left")
    }, "no side is open"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("  sides", 20) }, "the left side"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("  Left", 45) }, "has a row now"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Warning") }, "the colors of the theme"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("border_colors = {top = {role = .ACCENT}, left = {role = .WARNING}}") }, "the left side is in another color"),
    kit.Capture("editor_border_colors"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return markIn("  Left", "reset") }, "and back"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        state.editor.border_side = 0
        editor_lib.RequestProperty(&state.editor, "border_widths", ui.Padding{1, 1, 4, 1})
        return source("border_colors = {top = {role = .ACCENT}}")
    }, "it has the one of the border"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("Radius", 45) }, "the radius of all"),
    kit.ClickAt(&target), kit.Wait(3), kit.Type("6"), kit.Tap(.ENTER), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("radius = 6") && !source("radii") && numberIn("Radius") == "6" }, "takes the place of the four"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return markIn("Border width", "reset") }, "the border"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("top = 4, bottom = 1}") && markIn("Border width", "theme") }, "is the one of the theme again"),

    // cards of one line: as high as the highest, and one that goes its own way
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        editor_lib.StateSet(&state.editor.interpreter, "cards[0].words", "More words than the card beside it has")
        editor_lib.SelectNode(&state.editor, nodeFind("cards"))
        return true
    }, "the cards again"),
    kit.Wait(3), kit.Check(proc(ctx: ^kit.Context) -> bool { target = {state.ctx.screen.x - 150, state.ctx.screen.y * 0.7}; return true }, "the inspector"),
    kit.MoveAt(&target), kit.Scroll(30), kit.Wait(4), kit.Scroll(-3), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.row = rectOf("cards").w; return hasRow("Stretch") && source("stretch = .YES") }, "they are stretched"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        editor_lib.SelectNode(&state.editor, state.editor.interpreter.document.nodes[nodeFind("title")].parent)
        target = {state.ctx.screen.x - 150, state.ctx.screen.y * 0.7}
        return true
    }, "a card"),
    kit.Wait(3), kit.MoveAt(&target), kit.Scroll(30), kit.Wait(4), kit.Scroll(-11), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("Align self", 45) }, "Align self"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("End") }, "End"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("align_self = .END") && rectOf("cards").w == state.row }, "puts it at the end of its line"),
    kit.Capture("editor_self"),
    kit.Wait(2),

    // the widget families: a layout with some of them, one more is added with its import, and goes with it
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !editor_lib.EditorShow(&state.editor, "DashboardLayout") { return false }
        editor_lib.SelectNode(&state.editor, nodeFind("board"))
        return true
    }, "the dashboard is opened"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.interpreter.problem == "" && rectOf("sales").w == 160 && text("Add") && !source("ui_audio") }, "its widgets are shown"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Find") }, "the list of what can be added"),
    kit.ClickAt(&target), kit.Wait(3), kit.Type("kno"), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !text("Containers") && text("Knob") }, "Knob is found"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return source("import ui_audio \"../../widgets/audio\"") && source("knob: f32") && source("ui_audio.UiKnob(ctx, \"knob\", &s.knob, 0, 1)") && selected("knob") && state.editor.interpreter.problem == ""
    }, "it is in the layout, with the import and a field of the state"),
    kit.Capture("editor_family"),
    kit.Wait(2),
    // its arguments: a choice and a number for the size, a number that is dragged, a switch, and the way back
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("Width", 45) }, "its size is the one of the library"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Fixed") }, "Fixed"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("&s.knob, 0, 1, size = {ui.Fixed(") && beside("Width", 120) }, "starts as wide as it is"),
    kit.ClickAt(&target), kit.Wait(3), kit.Type("90"), kit.Tap(.ENTER), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("&s.knob, 0, 1, size = {ui.Fixed(90), {}})") && rectOf("knob").z == 90 && numberIn("Width") == "90" }, "a number is typed"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.row = f32(state.editor.steps_done); return beside("Maximum", 45) }, "the maximum"),
    kit.MoveAt(&target), kit.Wait(1), kit.MouseDownStep(), kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target.x += 20; return true }, "it is dragged"), kit.MoveAt(&target), kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target.x += 20; return true }, "it is dragged"), kit.MoveAt(&target), kit.Wait(1),
    kit.MouseUpStep(), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("&s.knob, 0, 1,") && f32(state.editor.steps_done) == state.row + 1 }, "is dragged, as one step"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("Disabled", 15) }, "a switch"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source(", disabled = true)") && beside("Disabled", 15) }, "is on"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("disabled =") && markIn("Disabled", "=") }, "the default needs no argument"),
    kit.ClickAt(&target), kit.Wait(6),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Type source") }, "no field of the state"),
    kit.ClickAt(&target), kit.Wait(3), kit.Type("s.knob > 1"), kit.Tap(.ENTER), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source(", disabled = s.knob > 1)") && state.editor.interpreter.problem == "" && markIn("Disabled", "reset") }, "what the program decides is typed as source"),
    kit.Capture("editor_arguments"),
    kit.Wait(2), kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("disabled =") && markIn("Width", "reset") }, "and taken out"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("size = {ui.Fixed(90)") && hasRow("Width") }, "so is the size"),
    kit.Tap(.ESCAPE), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("knob") }, "the knob"),
    kit.ClickAt(&target), kit.Wait(3), kit.Tap(.DELETE), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("UiKnob") && !source("ui_audio") }, "Delete takes the import with it"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.RequestCommand(&state.editor, .INTERACT); return element("tint", {0.3, 0.2}) }, "Use the layout"),
    kit.Wait(3), kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        red, _ := state.editor.interpreter.state["tint[0]"].(f64)
        blue, _ := state.editor.interpreter.state["tint[2]"].(f64)
        editor_lib.RequestCommand(&state.editor, .INTERACT)
        return red != blue
    }, "a click chooses a color"),
    kit.Wait(2),

    // a window of the picker family: closed in the state, shown while it is selected, and what is beside it can be clicked as if it was not there
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        state.editor.canvas_size, state.editor.fitted = {800, 560}, true
        editor_lib.SelectNode(&state.editor, nodeFind("board"))
        editor_lib.RequestInsert(&state.editor, "UiPreferences")
        return true
    }, "Preferences is added"),
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        open, _ := state.editor.interpreter.state["preferences"].(bool)
        return source("import ui_picker \"../../widgets/picker\"") && source("preferences_page: int") && selected("preferences") && !open && rectOf("preferences").z > 200 && state.editor.interpreter.problem == ""
    }, "it is on the canvas although it is closed"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return hasRow("Show it") }, "and the inspector says so"),
    kit.Capture("editor_window"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("since") }, "a date beside it"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected("since") && rectOf("preferences") == {} }, "is selected, and the window is gone"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        editor_lib.SelectNode(&state.editor, nodeFind("sales"))
        editor_lib.RequestInsert(&state.editor, "UiShortcutEditor")
        return true
    }, "a shortcut editor is added"),
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("shortcuteditor_key_name: proc(key: u16) -> string,") && selected("shortcuteditor") && rectOf("shortcuteditor").w > 100 && state.editor.interpreter.problem == "" }, "it has sample commands"),
    kit.Capture("editor_shortcuts"),
    kit.Wait(2),

    // the widgets that work on data of the program: a graph and a dock with samples, the inspector with the elements of the canvas
    kit.KeyDownStep(.LEFT_CTRL), kit.Tap(.Z), kit.KeyUpStep(.LEFT_CTRL), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        gone: bool = !source("shortcuteditor")
        editor_lib.SelectNode(&state.editor, nodeFind("sales"))
        editor_lib.RequestInsert(&state.editor, "UiGraphCanvas")
        return gone
    }, "the shortcut editor is undone, and a graph is added"),
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("graphcanvas_view: ui_graph.GraphView") && selected("graphcanvas") && rectOf("graphcanvas").w > 100 && state.editor.interpreter.problem == "" }, "it has sample nodes"),
    kit.Capture("editor_graph"),
    kit.Wait(2),
    kit.KeyDownStep(.LEFT_CTRL), kit.Tap(.Z), kit.KeyUpStep(.LEFT_CTRL), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        editor_lib.SelectNode(&state.editor, nodeFind("sales"))
        editor_lib.RequestInsert(&state.editor, "UiDock")
        return true
    }, "a dock is added"),
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("dock_content: ui_dock.DockContentProc") && selected("dock") && rectOf("dock").w > 100 && state.editor.interpreter.problem == "" }, "it has sample panels"),
    // it has no style of its own: what is said about all of them is the only choice, and its size is an argument
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.editor.shared && text("Every card panel has it: a change is one of all.") && !text("Applies to") && !text("none yet, a change makes one") }, "only the style of all is offered"),
    kit.Capture("editor_dock"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return element("dock", {1, 0.5}) }, "its right handle"),
    kit.MoveAt(&target), kit.Wait(2), kit.MouseDownStep(), kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { target.x -= 75; return true }, "is dragged"),
    kit.MoveAt(&target), kit.Wait(3), kit.MouseUpStep(), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("s.dock_content, size = {ui.Fixed(672), ui.Fixed(240)})") && rectOf("dock").z == 672 && !source("PANEL") }, "and the size in the call is changed"),
    kit.KeyDownStep(.LEFT_CTRL), kit.Tap(.Z), kit.KeyUpStep(.LEFT_CTRL), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("size = {ui.Grow(), ui.Fixed(240)})") && element("dock") }, "one undo brings it back"),
    // together with its container, which has a style: a change is for that one
    kit.Check(proc(ctx: ^kit.Context) -> bool { editor_lib.SelectNode(&state.editor, nodeFind("board")); return true }, "the board"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.editor.shared }, "has its own style to change"),
    kit.KeyDownStep(.LEFT_CTRL), kit.ClickAt(&target), kit.KeyUpStep(.LEFT_CTRL), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        both: int = len(editor_lib.SelectionNodes(&state.editor))
        editor_lib.SelectNode(&state.editor, nodeFind("board"))
        editor_lib.RequestProperty(&state.editor, "radius", f32(7))
        return both == 1                // the one around the other
    }, "the dock is marked too"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("radius = 7") && !state.editor.message_bad }, "the change is made"),
    kit.KeyDownStep(.LEFT_CTRL), kit.Tap(.Z), kit.KeyUpStep(.LEFT_CTRL), kit.Wait(3),
    kit.KeyDownStep(.LEFT_CTRL), kit.Tap(.Z), kit.KeyUpStep(.LEFT_CTRL), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        editor_lib.SelectNode(&state.editor, nodeFind("sales"))
        editor_lib.RequestInsert(&state.editor, "UiInspector")
        return true
    }, "an inspector is added"),
    kit.Wait(5),
    // no picture of it: it shows times, which are others in every run
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("import ui_inspect \"../../widgets/inspect\"") && selected("inspector") && rectOf("inspector").w > 100 && state.editor.interpreter.problem == "" }, "it is on the canvas"),

    // the pictures on the buttons of a question: a row for each of them
    kit.KeyDownStep(.LEFT_CTRL), kit.Tap(.Z), kit.KeyUpStep(.LEFT_CTRL), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        editor_lib.SelectNode(&state.editor, nodeFind("sales"))
        editor_lib.RequestInsert(&state.editor, "UiConfirm")
        return true
    }, "a question is added"),
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected("confirm") && hasRow("Show it") }, "it is selected"),
    kit.MoveTo({1080, 400}), kit.Wait(2), kit.Scroll(-9), kit.Wait(12),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Icons") }, "its icons are further down"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("  Cancel", 20) }, "each button has a row for its icon"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Close") }, "the icons to choose from"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source(`{"OK", "Cancel"}, icons = {.NONE, .CLOSE})`) && beside("  OK", 20) && state.editor.interpreter.problem == "" }, "the second has one, the first none"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Check") }, "another one"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("icons = {.CHECK, .CLOSE})") }, "for the first"),
    kit.MoveTo({600, 700}), kit.Wait(3),
    kit.Capture("editor_button_icons"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("  Cancel", 20) }, "the second again"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("None") }, "has no icon"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("icons = {.CHECK})") && markIn("Icons", "reset") }, "an empty place at the end is not written"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source(`{"OK", "Cancel"})`) && !source("icons =") && !source("ui_default") && beside("  OK", 20) }, "reset takes the list out"),

    // one of Lucide is found by typing, and the file gets the import for it
    kit.ClickAt(&target), kit.Wait(4), kit.Type("sa"), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("Save") && !text("Check") }, "the list is narrowed"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.ctx.time = 0; return true }, "the caret is shown"),
    kit.Capture("editor_icon_search"),
    kit.Wait(2),
    kit.Type("ve"), kit.Wait(3), kit.Tap(.ENTER), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("icons = {ui_default.LucideIcon(.SAVE)})") && source("import ui_default \"../../default_style\"") && state.editor.interpreter.problem == "" }, "it is in the source and on the canvas"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected("confirm") && hasRow("Save") }, "and the row says it"),
    kit.KeyDownStep(.LEFT_CTRL), kit.Tap(.Z), kit.KeyUpStep(.LEFT_CTRL), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source("icons =") && !source("ui_default") }, "one undo takes both out"),

    // the about window gets a struct: each of its fields has a row
    kit.KeyDownStep(.LEFT_CTRL), kit.Tap(.Z), kit.KeyUpStep(.LEFT_CTRL), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        editor_lib.SelectNode(&state.editor, nodeFind("sales"))
        editor_lib.RequestInsert(&state.editor, "UiAboutDialog")
        return true
    }, "an about window is added"),
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected("aboutdialog") && hasRow("Info") && hasRow("  Name") && hasRow("  Credits") && hasRow("  Icon") }, "its texts have a row each"),
    kit.MoveTo({1080, 400}), kit.Wait(2), kit.Scroll(-6), kit.Wait(12),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("  Copyright", 40) }, "an empty one"),
    kit.ClickAt(&target), kit.Wait(3), kit.Type("2026 Me"), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source(`description = "What it does.", copyright = "2026 Me"}`) && state.editor.interpreter.problem == "" }, "is written while it is typed"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("  Icon", 20) }, "the picture"),
    kit.ClickAt(&target), kit.Wait(4), kit.Type("save"), kit.Wait(3), kit.Tap(.ENTER), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source(`copyright = "2026 Me", icon = ui_default.LucideIcon(.SAVE)}`) && source("import ui_default \"../../default_style\"") && state.editor.interpreter.problem == "" }, "is chosen from the list"),
    kit.MoveTo({600, 700}), kit.Wait(3),
    kit.Capture("editor_struct"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return markIn("  Version", "reset") }, "a field that is given"),
    kit.ClickAt(&target), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source(`{name = "Program", description = `) && !source("version = ") && hasRow("  Version") }, "can be left out"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return markIn("  Description", "=") }, "a text can be one of the program"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text("New field") }, "in a new field of the state"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source("description = s.aboutdialog_description") && source("aboutdialog_description: string") && state.editor.interpreter.problem == "" }, "the struct reads it"),

    // the buttons of a question are a list of texts: a row for each
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        editor_lib.SelectNode(&state.editor, nodeFind("sales"))
        editor_lib.RequestInsert(&state.editor, "UiConfirm")
        return true
    }, "another question"),
    kit.Wait(5), kit.MoveTo({1080, 400}), kit.Wait(2), kit.Scroll(-5), kit.Wait(12),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return hasRow("Buttons") && text("Plain texts") && text("Add a text") }, "its buttons are written out"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source(`{"OK", "Cancel", "Text"}`) && beside("  3", 60) }, "one more"),
    kit.ClickAt(&target), kit.Wait(2), kit.Tap(.END), kit.Type("s"), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source(`{"OK", "Cancel", "Texts"}`) && state.editor.interpreter.problem == "" }, "is written while it is typed"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return chevronIn("  3", .CHEVRON_UP) }, "its place"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source(`{"OK", "Texts", "Cancel"}`) }, "is before the other now"),
    kit.MoveTo({600, 700}), kit.Wait(3),
    kit.Capture("editor_texts"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return chevronIn("  1", .CLOSE) }, "the first"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source(`{"Texts", "Cancel"}`) && !hasRow("  3") && state.editor.interpreter.problem == "" }, "is taken out"),
    kit.KeyDownStep(.LEFT_CTRL), kit.Tap(.Z), kit.KeyUpStep(.LEFT_CTRL), kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source(`{"OK", "Texts", "Cancel"}`) }, "one undo brings it back"),

    // a color of a struct
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        editor_lib.SelectNode(&state.editor, nodeFind("sales"))
        editor_lib.RequestInsert(&state.editor, "UiTrackHeader")
        return true
    }, "a track"),
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return beside("  Color", 20) }, "has a color"),
    kit.ClickAt(&target), kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return colorAim() }, "the picker is under it"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return source(", color = {") && state.editor.interpreter.problem == "" && markIn("  Color", "reset") }, "a click in it sets the color"),
    kit.ClickAt(&target), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !source(", color = {") }, "reset takes it out"),
}
