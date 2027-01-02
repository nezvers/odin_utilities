package ui_editor

// The procs of the library a layout may call: how the interpreter calls each, and what the editor knows of it when it adds one or shows its properties.

import ui ".."
import ui_default "../default_style"
import "core:odin/ast"
import "core:strings"

Call :: struct {
    interpreter: ^Interpreter,
    ctx: ^ui.Context,
    node: ^Node,
    index: int,
    results: [2]Value,          // what the proc returned
    native: any,                // the first result when it is a struct of the library
}

Procedure :: struct {
    name: string,
    container: bool,            // it opens an element whose children follow
    named: bool,                // its first argument after the context is a name
    style: typeid,              // of its `style` argument, nil when it has none
    style_argument: int,        // the place of the style among the arguments, the context is 0
    run: proc(call: ^Call),
    template: string,           // the arguments after the name of a new one; %s is the field of the state it gets
    field: string,              // the type of that field, "" when it needs none
    apart: bool,                // it is not in the lists of what can be added
    result: bool,               // it returns what was done with it: the new one keeps that in a field
    results: string,            // the fields that keep it, "%s" when empty
    more: [][2]string,          // the other fields a new one needs: what is put behind the name of the field, and the type
    name_at: int,               // where the name is among the arguments when it is not the first; -1: it has none
    family: string,             // the folder in `widgets/` it is from, "" for the core (families.odin)
    signature: typeid,          // of the proc: the names and the types of its arguments
    defaults: []string,         // of its last arguments, as the library writes them: the ones a call may leave out
    ignored: []string,          // arguments `run` does not read
}

PROCEDURES := [?]Procedure{
    {name = "UiContainer", container = true, named = true, style = ui.BoxStyle, style_argument = 2, signature = type_of(ui.UiContainer), defaults = {"nil", "nil", "{}"}, run = proc(call: ^Call) {
        if ui.UiContainer(call.ctx, name(call), argumentStyle(call, ui.BoxStyle), argumentBase(call, 3, ui.BoxStyle), argument(call, 4, "size", ui.Size)) { inside(call) }
    }},
    // the outer box of a widget, in the layout of one
    {name = "UiWidget", container = true, apart = true, signature = type_of(ui.UiWidget), run = proc(call: ^Call) {
        widget, is_widget := argumentNative(call, 1, "widget").(ui.WidgetPart)
        box, is_box := argumentNative(call, 2, "box").(ui.BoxPart)
        if !is_widget || !is_box {
            problemSay(call.interpreter, SpanText(call.interpreter.now, spanOf(call.node.call.expr_base)))
            inside(call)
            return
        }
        if ui.UiWidget(call.ctx, &widget, box) { inside(call) }
    }},
    {name = "UiPanel", container = true, named = true, style = ui.BoxStyle, style_argument = 4, signature = type_of(ui.UiPanel), defaults = {"\"\"", "{}", "true", "nil"}, run = proc(call: ^Call) {
        if ui.UiPanel(call.ctx, name(call), argument(call, 2, "layout", ui.Layout), argument(call, 3, "blocks_pointer", bool, true), argumentStyle(call, ui.BoxStyle)) { inside(call) }
    }},
    {name = "UiRow", container = true, signature = type_of(ui.UiRow), defaults = {"{}"}, run = proc(call: ^Call) {
        if ui.UiRow(call.ctx, argument(call, 1, "layout", ui.Layout)) { inside(call) }
    }},
    {name = "UiColumn", container = true, signature = type_of(ui.UiColumn), defaults = {"{}"}, run = proc(call: ^Call) {
        if ui.UiColumn(call.ctx, argument(call, 1, "layout", ui.Layout)) { inside(call) }
    }},
    {name = "UiScroll", container = true, named = true, template = "{ui.Grow(), ui.Grow()}", signature = type_of(ui.UiScroll), defaults = {"{}", "{}"}, run = proc(call: ^Call) {
        if ui.UiScroll(call.ctx, name(call), argument(call, 2, "size", ui.Size), argument(call, 3, "layout", ui.Layout)) { inside(call) }
    }},
    {name = "UiCollapsing", container = true, named = true, template = "true", signature = type_of(ui.UiCollapsing), defaults = {"false", "false"}, run = proc(call: ^Call) {
        id: ui.Id = ui.UiId(call.ctx, name(call))
        default_open: bool = argument(call, 2, "default_open", bool)
        before, known := ui.UiOpenSet(call.ctx, id, true)
        if !known { before = default_open }
        // open for what is shown in it, in this frame only: behind the block it is closed again
        forced: bool = !before && forcedGives(call.interpreter, call.index)
        if !forced { ui.UiOpenSet(call.ctx, id, before) }
        if ui.UiCollapsing(call.ctx, name(call), default_open, argument(call, 3, "tree", bool)) {
            if !forced { openedNote(call) }
            inside(call)
        }
        if forced { ui.UiOpenSet(call.ctx, id, false) }
    }},
    {name = "UiThemed", container = true, apart = true, run = proc(call: ^Call) {
        // the theme of the source, with the changes that are not applied yet
        Themed :: struct { project: ^Project, theme: ^ThemeFunction }
        wanted: string = sectionName(call.node)
        _, theme := ThemeIn(call.interpreter.project, call.interpreter.now, wanted)
        if theme == nil {
            problemSay(call.interpreter, wanted)
            inside(call)
            return
        }
        themed: ^Themed = new_clone(Themed{call.interpreter.project, theme}, context.temp_allocator)
        ui_default.ThemeSectionBegin(call.ctx, theme, proc(data: rawptr, theme: ^ui_default.Theme, metrics: ^ui.Metrics) {
            themed: ^Themed = cast(^Themed)data
            ThemeFunctionApply(themed.project, themed.theme, theme, metrics)
        }, themed)
        inside(call)
        ui_default.ThemeSectionEnd(call.ctx)
    }},
    {name = "UiMenuBar", container = true, signature = type_of(ui.UiMenuBar), run = proc(call: ^Call) {
        if ui.UiMenuBar(call.ctx) { inside(call) }
    }},
    {name = "UiMenu", container = true, named = true, signature = type_of(ui.UiMenu), defaults = {"true"}, run = proc(call: ^Call) {
        id: ui.Id = ui.UiId(call.ctx, name(call))
        enabled: bool = argument(call, 2, "enabled", bool, true)
        // one in the bar is open when the ui says so, one in another menu by itself
        in_bar: bool = call.ctx.menu_depth == 0
        bar_menu: ui.Id = call.ctx.open_menu
        forced: bool = !(bar_menu == id if in_bar else ui.UiIsOpen(call.ctx, id) && enabled) && forcedGives(call.interpreter, call.index)
        if forced {
            enabled = true
            if in_bar { call.ctx.open_menu = id } else { ui.UiOpenSet(call.ctx, id, true) }
        }
        if ui.UiMenu(call.ctx, name(call), enabled) {
            if !forced { openedNote(call) }
            inside(call)
        }
        if forced {
            if in_bar { call.ctx.open_menu = bar_menu } else { ui.UiOpenSet(call.ctx, id, false) }
        }
    }},
    {name = "UiText", named = true, style = ui.TextStyle, style_argument = 3, template = "\"Text\"", signature = type_of(ui.UiText), defaults = {"nil", "nil", ".NONE"}, run = proc(call: ^Call) {
        ui.UiText(call.ctx, name(call), argument(call, 2, "text", string), argumentStyle(call, ui.TextStyle), argumentBase(call, 4, ui.TextStyle), argument(call, 5, "wrap", ui.TextWrap, .NONE))
    }},
    {name = "UiLabel", named = true, signature = type_of(ui.UiLabel), defaults = {".NONE", ".LEFT"}, run = proc(call: ^Call) {
        ui.UiLabel(call.ctx, name(call), argument(call, 2, "wrap", ui.TextWrap, .NONE), argument(call, 3, "align", ui.TextAlign))
    }},
    {name = "UiPicture", named = true, style = ui.IconStyle, style_argument = 3, template = ".FOLDER", signature = type_of(ui.UiPicture), defaults = {"nil", "nil"}, run = proc(call: ^Call) {
        ui.UiPicture(call.ctx, name(call), argument(call, 2, "icon", ui.Icon), argumentStyle(call, ui.IconStyle), argumentBase(call, 4, ui.IconStyle))
    }},
    {name = "UiButton", named = true, style = ui.ButtonStyle, style_argument = 6, template = "text = \"Button\"", result = true, signature = type_of(ui.UiButton), defaults = {"{}", "false", ".NONE", "\"\"", "nil"}, run = proc(call: ^Call) {
        call.results[0] = ui.UiButton(call.ctx, name(call), argument(call, 2, "size", ui.Size), argument(call, 3, "disabled", bool), argument(call, 4, "icon", ui.Icon), argument(call, 5, "text", string), argumentStyle(call, ui.ButtonStyle))
    }},
    {name = "UiToggle", named = true, style = ui.ToggleStyle, style_argument = 6, template = "&%s, text = \"Toggle\"", field = "bool", signature = type_of(ui.UiToggle), defaults = {"{}", "false", "\"\"", "nil"}, run = proc(call: ^Call) {
        value: bool = place(call, 2, "value", bool)
        call.results[0] = ui.UiToggle(call.ctx, name(call), &value, argument(call, 3, "size", ui.Size), argument(call, 4, "disabled", bool), argument(call, 5, "text", string), argumentStyle(call, ui.ToggleStyle))
        placeSet(call, 2, "value", value)
    }},
    {name = "UiRadio", named = true, style = ui.RadioStyle, style_argument = 6, template = "&%s, 0, text = \"Choice\"", field = "int", signature = type_of(ui.UiRadio), defaults = {"{}", "\"\"", "nil"}, run = proc(call: ^Call) {
        value: int = int(place(call, 2, "value", f64))
        call.results[0] = ui.UiRadio(call.ctx, name(call), &value, int(argument(call, 3, "option", f64)), argument(call, 4, "size", ui.Size), argument(call, 5, "text", string), argumentStyle(call, ui.RadioStyle))
        placeSet(call, 2, "value", f64(value))
    }},
    {name = "UiSlider", named = true, style = ui.SliderStyle, style_argument = 10, template = "&%s, 0, 1", field = "f32", signature = type_of(ui.UiSlider), defaults = {"0", "1", "{}", "\"%.2f\"", "false", "nil", "\"\"", "nil"}, ignored = {"default_value"}, run = proc(call: ^Call) {
        value: f32 = f32(place(call, 2, "value", f64))
        before: f32 = value
        call.results[0] = ui.UiSlider(
            call.ctx, name(call), &value, f32(argument(call, 3, "minimum", f64, 0)), f32(argument(call, 4, "maximum", f64, 1)), argument(call, 5, "size", ui.Size), argument(call, 6, "format", string, "%.2f"),
            argument(call, 7, "disabled", bool), text = argument(call, 9, "text", string), style = argumentStyle(call, ui.SliderStyle),
        )
        if value != before { placeSet(call, 2, "value", f64(value)) }
    }},
    {name = "UiProgress", named = true, style = ui.ProgressStyle, style_argument = 7, template = "%s", field = "f32", signature = type_of(ui.UiProgress), defaults = {"0", "1", "{}", "\"%.0f\"", "nil"}, run = proc(call: ^Call) {
        ui.UiProgress(
            call.ctx, name(call), f32(argument(call, 2, "value", f64)), f32(argument(call, 3, "minimum", f64, 0)), f32(argument(call, 4, "maximum", f64, 1)), argument(call, 5, "size", ui.Size),
            argument(call, 6, "format", string, "%.0f"), argumentStyle(call, ui.ProgressStyle),
        )
    }},
    {name = "UiTextField", named = true, style = ui.BoxStyle, style_argument = 7, template = "%s[:], &%s_length", field = "[64]u8", more = {{"_length", "int"}}, signature = type_of(ui.UiTextField), defaults = {"{}", "false", "false", "nil"}, run = proc(call: ^Call) {
        path, ok := argumentPath(call, 2, "buffer")
        text, is_text := call.interpreter.state[path].(^SampleText)
        if !ok || !is_text {
            problemSay(call.interpreter, path)
            return
        }
        changed, submitted := ui.UiTextField(call.ctx, name(call), text.bytes[:], &text.length, argument(call, 4, "size", ui.Size), argument(call, 5, "disabled", bool), argument(call, 6, "read_only", bool), argumentStyle(call, ui.BoxStyle))
        call.results = {changed, submitted}
        placeSet(call, 3, "length", f64(text.length))
    }},
    {name = "UiDropdown", named = true, style = ui.DropdownStyle, style_argument = 6, template = "%s_options, &%s", field = "int", more = {{"_options", "[]string"}}, signature = type_of(ui.UiDropdown), defaults = {"{}", "false", "nil"}, run = proc(call: ^Call) {
        value: int = int(place(call, 3, "selected", f64))
        call.results[0] = ui.UiDropdown(call.ctx, name(call), argumentTexts(call, 2, "options"), &value, argument(call, 4, "size", ui.Size), argument(call, 5, "disabled", bool), argumentStyle(call, ui.DropdownStyle))
        placeSet(call, 3, "selected", f64(value))
    }},
    {name = "UiSelectable", named = true, style = ui.RowStyle, style_argument = 5, template = "false", result = true, signature = type_of(ui.UiSelectable), defaults = {"{}", "false", "nil"}, run = proc(call: ^Call) {
        call.results[0] = ui.UiSelectable(call.ctx, name(call), argument(call, 2, "selected", bool), argument(call, 3, "size", ui.Size), argument(call, 4, "disabled", bool), argumentStyle(call, ui.RowStyle))
    }},
    {name = "UiTabBar", named = true, style = ui.TabStyle, style_argument = 4, template = "%s_labels, &%s", field = "int", more = {{"_labels", "[]string"}}, signature = type_of(ui.UiTabBar), defaults = {"nil"}, run = proc(call: ^Call) {
        value: int = int(place(call, 3, "selected", f64))
        call.results[0] = ui.UiTabBar(call.ctx, name(call), argumentTexts(call, 2, "labels"), &value, argumentStyle(call, ui.TabStyle))
        placeSet(call, 3, "selected", f64(value))
    }},
    {name = "UiMenuItem", named = true, result = true, signature = type_of(ui.UiMenuItem), defaults = {"\"\"", "nil", "true"}, run = proc(call: ^Call) {
        checked: ^bool
        value: bool
        if ArgumentFind(call.node.call, 3, "checked") != nil {
            value = place(call, 3, "checked", bool)
            checked = &value
        }
        call.results[0] = ui.UiMenuItem(call.ctx, name(call), argument(call, 2, "shortcut", string), checked, argument(call, 4, "enabled", bool, true))
        if checked != nil { placeSet(call, 3, "checked", value) }
    }},
    {name = "UiSeparator", style = ui.BoxStyle, style_argument = 1, signature = type_of(ui.UiSeparator), defaults = {"nil"}, run = proc(call: ^Call) { ui.UiSeparator(call.ctx, argumentStyle(call, ui.BoxStyle)) }},
    {name = "UiSpacer", signature = type_of(ui.UiSpacer), defaults = {"{}"}, run = proc(call: ^Call) { ui.UiSpacer(call.ctx, argument(call, 1, "size", ui.Size)) }},
}

@(private)
procedureFind :: proc(name: string) -> ^Procedure {
    for &entry in PROCEDURES {
        if entry.name == name { return &entry }
    }
    for &entry in FAMILY_PROCEDURES {
        if entry.name == name { return &entry }
    }
    return nil
}

ProcedureOf :: proc(node: ^Node) -> ^Procedure {
    return procedureFind(node.procedure) if node.kind == .CONTAINER || node.kind == .WIDGET else nil
}

// The children of a container, while its element is open
@(private)
inside :: proc(call: ^Call) {
    elementsNote(call.interpreter, call.ctx, {call.interpreter.now, call.index})
    childrenRun(call.interpreter, call.ctx, call.index)
}

// The argument at a place or with a name (`disabled = s.busy`), nil when the call does not give it
ArgumentFind :: proc(call: ^ast.Call_Expr, place: int, name: string) -> ^ast.Expr {
    if dot := strings.index_byte(name, '.'); dot >= 0 {
        // a field of a struct ("card.disabled")
        value: ^ast.Expr = ArgumentFind(call, place, name[:dot])
        if value == nil { return nil }
        literal, is_literal := value.derived_expr.(^ast.Comp_Lit)
        if !is_literal { return nil }
        pair: ^ast.Field_Value = literalField(literal, name[dot + 1:])
        return pair.value if pair != nil else nil
    }
    for expression, i in call.args {
        if field, is_field := expression.derived_expr.(^ast.Field_Value); is_field {
            if lastName(field.field) == name { return field.value }
        } else if i == place {
            return expression
        }
    }
    return nil
}

@(private)
name :: proc(call: ^Call) -> string {
    return argument(call, 1, "name", string)
}

// The value of an argument: bool, f64 and string are computed, other types (sizes, layouts, icons) are literals
@(private)
argument :: proc(call: ^Call, position: int, name: string, $T: typeid, default: T = {}) -> T {
    expression: ^ast.Expr = ArgumentFind(call.node.call, position, name)
    if expression == nil && name == "name" { expression = ArgumentFind(call.node.call, position, "text") }      // a label is its own name
    if expression == nil { return default }
    expression = chosen(call.interpreter, expression)
    result: T = default
    ok: bool
    when T == bool || T == f64 || T == string {
        result, ok = evaluate(call.interpreter, expression).(T)
    } else {
        held, is_native := nativeAt(call.interpreter, expression)
        if is_native { result, ok = held.(T) } else { ok = LiteralInto(result, expression) }
    }
    if !ok { problemSay(call.interpreter, SpanText(call.interpreter.now, spanOf(expression.expr_base))) }
    return result
}

@(private)
argumentPath :: proc(call: ^Call, position: int, name: string) -> (string, bool) {
    expression: ^ast.Expr = ArgumentFind(call.node.call, position, name)
    if expression == nil { return "", false }
    return statePath(call.interpreter, expression)
}

// What `&s.volume` points at
@(private)
place :: proc(call: ^Call, position: int, name: string, $T: typeid) -> T {
    path, ok := argumentPath(call, position, name)
    result, found := call.interpreter.state[path].(T)
    if !ok || !found { problemSay(call.interpreter, path if path != "" else name) }
    return result
}

@(private)
placeSet :: proc(call: ^Call, position: int, name: string, value: Value) {
    if path, ok := argumentPath(call, position, name); ok { StateSet(call.interpreter, path, value) }
}

// A list of texts: a slice of the state, or a literal
@(private)
argumentTexts :: proc(call: ^Call, position: int, name: string) -> []string {
    expression: ^ast.Expr = ArgumentFind(call.node.call, position, name)
    return textsOf(call, expression, name) if expression != nil else nil
}

// The pictures of a row of buttons, a literal. One that only the program knows (an icon of its own) is not drawn, and the editor says so.
@(private)
argumentIcons :: proc(call: ^Call, position: int, name: string) -> []ui.Icon {
    expression: ^ast.Expr = ArgumentFind(call.node.call, position, name)
    if expression == nil || lastName(expression) == "nil" { return nil }
    literal, is_literal := expression.derived_expr.(^ast.Comp_Lit)
    if !is_literal {
        problemSay(call.interpreter, SpanText(call.interpreter.now, spanOf(expression.expr_base)))
        return nil
    }
    icons: []ui.Icon = make([]ui.Icon, len(literal.elems), context.temp_allocator)
    for element, i in literal.elems {
        if !LiteralInto(icons[i], element) { problemSay(call.interpreter, SpanText(call.interpreter.now, spanOf(element.expr_base))) }
    }
    return icons
}

// A picture of the program (`ui.Image`). The editor does not have it: the canvas shows an empty box in its place (`canvasPainter` draws no textures), in the size the source says, else in one of its own.
@(private)
argumentImage :: proc(call: ^Call, position: int, name: string) -> ui.Image {
    expression: ^ast.Expr = ArgumentFind(call.node.call, position, name)
    if expression == nil { return {} }
    image, ok := imageOf(call, expression)
    if !ok { problemSay(call.interpreter, SpanText(call.interpreter.now, spanOf(expression.expr_base))) }
    return image
}

@(private)
IMAGE_UNKNOWN :: ui.Vec2{160, 90}

@(private)
imageOf :: proc(call: ^Call, expression: ^ast.Expr) -> (image: ui.Image, ok: bool) {
    if _, is_place := statePath(call.interpreter, expression); is_place { return {texture = 1, size = IMAGE_UNKNOWN}, true }
    literal, is_literal := expression.derived_expr.(^ast.Comp_Lit)
    if !is_literal { return {}, false }
    ok = true
    for element in literal.elems {
        pair, is_pair := element.derived_expr.(^ast.Field_Value)
        if !is_pair { return {}, false }
        _, is_place := statePath(call.interpreter, pair.value)
        switch lastName(pair.field) {
        case "texture": image.texture = 1
        case "name": image.name, _ = evaluate(call.interpreter, pair.value).(string)
        case "size": ok = ok && (LiteralInto(image.size, pair.value) || is_place)
        case "corners": ok = ok && (LiteralInto(image.corners, pair.value) || is_place)
        case "radius": ok = ok && (LiteralInto(image.radius, pair.value) || is_place)
        case "source": ok = ok && (LiteralInto(image.source, pair.value) || is_place)
        case: ok = false
        }
    }
    if image.texture != 0 && ui.ImageSize(image) == {} { image.size = IMAGE_UNKNOWN }
    return
}

@(private)
textsOf :: proc(call: ^Call, expression: ^ast.Expr, name: string) -> []string {
    if literal, is_literal := expression.derived_expr.(^ast.Comp_Lit); is_literal {
        texts: []string = make([]string, len(literal.elems), context.temp_allocator)
        for element, i in literal.elems { texts[i], _ = evaluate(call.interpreter, element).(string) }
        return texts
    }
    path, _ := statePath(call.interpreter, expression)
    list, is_list := call.interpreter.state[path].(SampleList)
    if !is_list {
        problemSay(call.interpreter, path if path != "" else name)
        return nil
    }
    texts: []string = make([]string, list.count, context.temp_allocator)
    for &text, i in texts { text, _ = call.interpreter.state[elementPath(path, i)].(string) }
    return texts
}

// The name of the style a call uses: "LOGIN" of `style = &LOGIN`
CallStyleName :: proc(node: ^Node) -> string {
    entry: ^Procedure = procedureFind(node.procedure)
    if entry == nil || entry.style == nil { return "" }
    expression: ^ast.Expr = ArgumentFind(node.call, entry.style_argument, "style")
    if expression == nil { return "" }
    address, is_address := expression.derived_expr.(^ast.Unary_Expr)
    if !is_address || address.op.kind != .And { return "" }
    return lastName(address.expr)
}

// An argument that is a place in the real state of a widget, nil when it is none
@(private)
argumentNative :: proc(call: ^Call, position: int, name: string) -> any {
    expression: ^ast.Expr = ArgumentFind(call.node.call, position, name)
    held, _ := nativeAt(call.interpreter, expression)
    return held
}

// The style a part falls back to: `s.mark.base`
@(private)
argumentBase :: proc(call: ^Call, position: int, $T: typeid) -> ^T {
    style, _ := argumentNative(call, position, "base").(^T)
    return style
}

@(private)
argumentStyle :: proc(call: ^Call, $T: typeid) -> ^T {
    if style, is_native := argumentNative(call, procedureFind(call.node.procedure).style_argument, "style").(^T); is_native { return style }
    style_name: string = CallStyleName(call.node)
    if style_name == "" { return nil }
    interpreter: ^Interpreter = call.interpreter
    if value, found := interpreter.styles[style_name]; found { return cast(^T)value.data }
    _, style := StyleIn(interpreter.project, interpreter.now, style_name)
    if style == nil {
        problemSay(interpreter, style_name)
        return nil
    }
    value: ^T = new(T)
    if !LiteralInto(value^, style.literal) { problemSay(interpreter, style_name) }
    interpreter.styles[clone(style_name)] = any(value^)
    return value
}
