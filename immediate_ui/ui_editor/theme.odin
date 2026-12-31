package ui_editor

// What the project changes of the theme and of the measures: the values of everything that sets none of its own. One proc of the source, which the program calls once with its painter's theme
// and its style. A line of it sets one field, for both themes or, a color, for the dark or the light one:
//
//     //ui:theme
//     ThemeStyles :: proc(theme: ^ui_default.Theme, metrics: ^ui.Metrics) {
//         theme.max_radius = 4
//         if theme.dark { theme.accent = {90, 160, 250, 255} }
//     }
//
// A field is named by its path: "theme.max_radius", "metrics.font_size".

import ui ".."
import ui_default "../default_style"
import "core:fmt"
import "core:odin/ast"
import "core:strings"

TAG_THEME :: "ui:theme"

ThemeMode :: enum u8 { BOTH, DARK, LIGHT }

ThemeSetting :: struct {
    path: string,
    mode: ThemeMode,
    value: ^ast.Expr,
    span: Span,             // of the statement that goes with it
}

@(private)
themeRead :: proc(document: ^Document, declaration: ^ast.Value_Decl) {
    literal, is_procedure := declaration.values[0].derived_expr.(^ast.Proc_Lit)
    if !is_procedure || literal.body == nil { return }
    block, is_block := literal.body.derived_stmt.(^ast.Block_Stmt)
    if !is_block { return }
    count: int
    for field in literal.type.params.list {
        for name in field.names {
            if count < 2 { document.theme_parameters[count] = lastName(name) }
            count += 1
        }
    }
    if count != 2 { return }
    document.theme_name = lastName(declaration.names[0])
    document.theme_span = spanOf(declaration.node)
    document.theme_close = block.close.offset
    for statement in block.stmts {
        if !themeLineRead(document, statement) { append(&document.theme_unknown, spanOf(statement.stmt_base)) }
    }
}

@(private)
themeLineRead :: proc(document: ^Document, statement: ^ast.Stmt) -> bool {
    #partial switch value in statement.derived_stmt {
    case ^ast.Assign_Stmt: return themeSettingRead(document, value, .BOTH, spanOf(value.node))
    case ^ast.If_Stmt:
        if value.init != nil || value.else_stmt != nil { return false }
        condition: ^ast.Expr = value.cond
        mode: ThemeMode = .DARK
        if negated, is_negated := condition.derived_expr.(^ast.Unary_Expr); is_negated && negated.op.kind == .Not { condition, mode = negated.expr, .LIGHT }
        if themePath(document, condition) != "theme.dark" { return false }
        block, is_block := value.body.derived_stmt.(^ast.Block_Stmt)
        if !is_block { return false }
        for inner in block.stmts {
            assign, is_assign := inner.derived_stmt.(^ast.Assign_Stmt)
            if !is_assign || !themeSettingRead(document, assign, mode, spanOf(value.node) if len(block.stmts) == 1 else spanOf(assign.node)) { return false }
        }
        return true
    }
    return false
}

@(private)
themeSettingRead :: proc(document: ^Document, assign: ^ast.Assign_Stmt, mode: ThemeMode, span: Span) -> bool {
    if assign.op.kind != .Eq || len(assign.lhs) != 1 || len(assign.rhs) != 1 { return false }
    path: string = themePath(document, assign.lhs[0])
    if path == "" { return false }
    append(&document.theme, ThemeSetting{path, mode, assign.rhs[0], span})
    return true
}

// "theme.accent" for `t.accent` when the parameter is called t
@(private)
themePath :: proc(document: ^Document, expression: ^ast.Expr) -> string {
    selector, is_selector := expression.derived_expr.(^ast.Selector_Expr)
    if !is_selector { return "" }
    holder, is_name := selector.expr.derived_expr.(^ast.Ident)
    if !is_name { return "" }
    switch holder.name {
    case document.theme_parameters[0]: return strings.concatenate({"theme.", selector.field.name})
    case document.theme_parameters[1]: return strings.concatenate({"metrics.", selector.field.name})
    }
    return ""
}

// The field of a path in a theme and its measures
ThemeValueAt :: proc(theme: ^ui_default.Theme, metrics: ^ui.Metrics, path: string) -> any {
    if strings.has_prefix(path, "theme.") { return ValueAt(theme^, path[len("theme."):]) }
    if strings.has_prefix(path, "metrics.") { return ValueAt(metrics^, path[len("metrics."):]) }
    return nil
}

// Puts what the project changes over a theme and its measures. False when a line is not understood.
ThemeApply :: proc(project: ^Project, theme: ^ui_default.Theme, metrics: ^ui.Metrics) -> bool {
    ok: bool = true
    for document in project.documents {
        for setting in document.theme {
            if !themeModeHas(setting.mode, theme.dark) { continue }
            place: any = ThemeValueAt(theme, metrics, setting.path)
            if place.data == nil || !LiteralInto(place, setting.value) { ok = false }
        }
    }
    return ok
}

@(private)
themeModeHas :: proc(mode: ThemeMode, dark: bool) -> bool { return mode == .BOTH || (mode == .DARK) == dark }

// The line that gives a field its value in a theme: the last one wins
ThemeSettingFind :: proc(document: ^Document, path: string, dark: bool) -> ^ThemeSetting {
    #reverse for &setting in document.theme {
        if setting.path == path && themeModeHas(setting.mode, dark) { return &setting }
    }
    return nil
}

// The file with the proc, nil when the project has none
ThemeDocument :: proc(project: ^Project) -> ^Document {
    for document in project.documents { if document.theme_name != "" { return document } }
    return nil
}

// Sets a field of the theme. A color is set for the theme that is shown only: the dark and the light one have different ones. The proc is made in `document` when it has none. One step of the undo.
ThemeSet :: proc(document: ^Document, history: ^History, path: string, dark: bool, value: any) -> StructureError {
    library: string = libraryName(document)
    text: string = ValueSource(value, library)
    if setting := ThemeSettingFind(document, path, dark); setting != nil {
        return .NONE if SourceReplace(document, history, spanOf(setting.value.expr_base), text) else .SOURCE
    }
    parameters: [2]string = document.theme_parameters if document.theme_name != "" else {"theme", "metrics"}
    dot: int = strings.index_byte(path, '.')
    if dot < 0 { return .NOT_POSSIBLE }
    ending: string = lineEnding(document)
    line: string = fmt.tprintf("%s.%s = %s", parameters[0] if path[:dot] == "theme" else parameters[1], path[dot + 1:], text)
    if value.id == ui.Color { line = fmt.tprintf("if %s%s.dark %s %s %s", "" if dark else "!", parameters[0], "{", line, "}") }
    line = strings.concatenate({INDENT, line, ending}, context.temp_allocator)
    if document.theme_name != "" {
        close: int = lineStart(document, document.theme_close)
        if close <= document.theme_span.start { return .NONE if SourceReplace(document, history, {document.theme_close, document.theme_close}, strings.concatenate({ending, line}, context.temp_allocator)) else .SOURCE }
        return .NONE if SourceReplace(document, history, {close, close}, line) else .SOURCE
    }

    // a new proc at the end of the file, and the import of the theme it names
    alias, change, needed, found := themeImport(document, library)
    if !found { return .NOT_POSSIBLE }
    end: int = len(document.source)
    gap: string = ending if strings.has_suffix(document.source, "\n") else strings.concatenate({ending, ending}, context.temp_allocator)
    added: string = strings.concatenate({gap, "//", TAG_THEME, ending, "ThemeStyles :: proc(theme: ^", alias, ".Theme, metrics: ^", library, "Metrics) {", ending, line, "}", ending}, context.temp_allocator)
    changes: []Change = {change, {{end, end}, added}} if needed else {{{end, end}, added}}
    return .NONE if ChangesApply(document, history, changes) else .SOURCE
}

// The name the file has for the default style, or the import that has to be added: beside the one of the ui library
@(private)
themeImport :: proc(document: ^Document, library: string) -> (alias: string, change: Change, needed: bool, found: bool) {
    for statement in document.file.decls {
        declaration, is_import := statement.derived_stmt.(^ast.Import_Decl)
        if !is_import { continue }
        path: string = strings.trim(declaration.relpath.text, "\"`")
        base: string = path[max(strings.last_index_byte(path, '/'), strings.last_index_byte(path, ':')) + 1:]
        name: string = declaration.name.text if declaration.name.text != "" else base
        if base == "default_style" { return name, {}, false, true }
        if name != strings.trim_suffix(library, ".") || library == "" { continue }
        place: int = lineSpan(document, spanOf(declaration.node)).end
        change = {{place, place}, fmt.tprintf("import ui_default \"%s/default_style\"%s", path, lineEnding(document))}
        alias, needed, found = "ui_default", true, true
    }
    return
}

// Takes the line of a field out, so the theme has its own value again
ThemeReset :: proc(document: ^Document, history: ^History, path: string, dark: bool) -> StructureError {
    setting: ^ThemeSetting = ThemeSettingFind(document, path, dark)
    if setting == nil { return .NOT_POSSIBLE }
    span: Span = setting.span
    whole: Span = lineSpan(document, span)
    after: string = strings.trim_space(document.source[span.end:whole.end])
    if strings.trim_space(document.source[whole.start:span.start]) == "" && (after == "" || strings.has_prefix(after, "//")) { span = whole }
    return .NONE if SourceReplace(document, history, span, "") else .SOURCE
}

// ------------------------------------------------------------------------------------------------------------------------
// The inspector of the theme

@(private)
ThemeRow :: struct {
    path: string,
    label: string,
    speed, least, most, step: f32,
    format: string,
}

@(private, rodata)
THEME_NUMBERS := [?]ThemeRow{
    {"theme.max_radius", "Radius", 0.25, 0, 200, 1, "%.0f"},
    {"theme.panel_max_radius", "Radius of panels", 0.25, 0, 200, 1, "%.0f"},
    {"theme.rounding", "Rounding", 0.01, 0, 1, 0.05, "%.2f"},
    {"theme.panel_rounding", "Rounding of panels", 0.01, 0, 1, 0.05, "%.2f"},
    {"theme.border_width", "Border width", 0.05, 0, 20, 0.5, "%.1f"},
    {"theme.hover", "Hover strength", 0.005, 0, 1, 0.01, "%.2f"},
    {"theme.press", "Press strength", 0.005, 0, 1, 0.01, "%.2f"},
    {"metrics.font_size", "Text size", 0.1, 4, 100, 1, "%.0f"},
    {"metrics.gap", "Gap", 0.1, 0, 100, 1, "%.0f"},
    {"metrics.control_height", "Control height", 0.1, 8, 200, 1, "%.0f"},
    {"metrics.control_width", "Control width", 0.5, 8, 1000, 1, "%.0f"},
}

THEME_LABEL_WIDTH :: 130

// The field of the theme a role takes its color from
@(private, rodata)
ROLE_PATHS := [ui.Role]string{
    .INHERIT = "", .NONE = "", .BACKGROUND = "theme.background", .SURFACE = "theme.panel", .SURFACE_HIGH = "theme.surface_high", .CONTROL = "theme.control", .TRACK = "theme.track",
    .TRACK_STRONG = "theme.track_strong", .BORDER = "theme.border", .BORDER_SOFT = "theme.border_soft", .TEXT = "theme.text", .TEXT_DIM = "theme.text_dim", .ACCENT = "theme.accent",
    .ACCENT_TEXT = "theme.accent_text", .ACCENT_SOFT = "theme.accent_soft", .ACCENT_SOFT_TEXT = "theme.accent_soft_text", .FOCUS = "theme.focus", .DANGER = "theme.danger",
    .DANGER_TEXT = "theme.danger_text", .WARNING = "theme.warning", .SUCCESS = "theme.success",
}

// Opens the theme in the inspector with one of its fields first. `path` is a constant: it is kept.
ThemeShow :: proc(editor: ^Editor, path: string = "") {
    editor.theme_open = true
    editor.theme_field = path
    editor.theme_color = {}
    for role in ui.Role { if path != "" && ROLE_PATHS[role] == path { editor.theme_color = role } }
}

// The themes of the canvas with what the project changes, dark first, and the measures
@(private)
themesMake :: proc(editor: ^Editor) {
    editor.canvas_themes = {ui_default.THEME_DARK, ui_default.THEME_LIGHT}
    for &theme in editor.canvas_themes {
        editor.canvas_style.metrics = editor.canvas_metrics
        ThemeApply(&editor.project, &theme, &editor.canvas_style.metrics)
    }
}

@(private)
canvasTheme :: proc(editor: ^Editor) -> ^ui_default.Theme { return &editor.canvas_themes[1 if editor.canvas_light else 0] }

@(private)
themePanel :: proc(editor: ^Editor, ctx: ^ui.Context) {
    if row(ctx, "Theme") {
        if ui.UiButton(ctx, "Back to the element") { editor.theme_open = false }
    }
    ui.UiLabelDim(ctx, "What everything has that sets no value of its own. A change here is seen everywhere.", .WORDS)
    first: string = editor.theme_field
    if first != "" {
        sectionOpen(editor, ctx, "Gives the value you clicked")
        themeRow(editor, ctx, first)
    }
    sectionOpen(editor, ctx, "Shapes and sizes")
    for entry in THEME_NUMBERS { if entry.path != first { themeRow(editor, ctx, entry.path) } }
    if first != "metrics.padding" { themeRow(editor, ctx, "metrics.padding") }
    sectionOpen(editor, ctx, "Colors of the light theme" if editor.canvas_light else "Colors of the dark theme")
    for path in ROLE_PATHS { if path != "" && path != first { themeRow(editor, ctx, path) } }
}

@(private)
themeRow :: proc(editor: ^Editor, ctx: ^ui.Context, path: string) {
    value: any = ThemeValueAt(canvasTheme(editor), &editor.canvas_style.metrics, path)
    switch held in value {
    case f32:
        for entry in THEME_NUMBERS {
            if entry.path != path { continue }
            if row(ctx, entry.label, THEME_LABEL_WIDTH) {
                number: f32 = held
                if numberDrag(editor, ctx, ui.UiFormat(ctx, "##%s", path), &number, entry.speed, entry.least, entry.most, entry.format, 90, entry.step) { RequestTheme(editor, path, number) }
                themeMark(editor, ctx, path)
            }
        }
    case ui.Vec2:
        if row(ctx, "Padding x, y", THEME_LABEL_WIDTH) {
            numbers: ui.Vec2 = held
            x: bool = numberDrag(editor, ctx, ui.UiFormat(ctx, "##%s_x", path), &numbers.x, 0.1, 0, 100, "%.0f", 50)
            y: bool = numberDrag(editor, ctx, ui.UiFormat(ctx, "##%s_y", path), &numbers.y, 0.1, 0, 100, "%.0f", 50)
            if x || y { RequestTheme(editor, path, numbers) }
            themeMark(editor, ctx, path)
        }
    case ui.Color:
        role: ui.Role
        for candidate, i in ROLE_PATHS { if candidate == path { role = i } }
        if row(ctx, roleTitle(role), THEME_LABEL_WIDTH) {
            if swatch(ctx, ui.UiFormat(ctx, "##swatch_%s", path), held, 90) { editor.theme_color = {} if editor.theme_color == role else role }
            themeMark(editor, ctx, path)
        }
        if editor.theme_color == role {
            if color, changed := colorPicker(ctx, ui.UiFormat(ctx, "##picker_%s", path), held); changed { RequestTheme(editor, path, color) }
        }
    }
}

@(private)
themeMark :: proc(editor: ^Editor, ctx: ^ui.Context, path: string) {
    ui.UiSpacer(ctx)
    document: ^Document = ThemeDocument(&editor.project)
    if document == nil || ThemeSettingFind(document, path, !editor.canvas_light) == nil {
        ui.UiText(ctx, "origin", "built in", &MARK_TEXT)
        return
    }
    if ui.UiButton(ctx, ui.UiFormat(ctx, "reset##%s", path), {{}, ui.Fixed(20)}, style = &MARK_OWN) { RequestThemeReset(editor, path) }
    ui.UiTooltip(ctx, "Set by this project. Click to go back to the built in value")
}

@(private)
roleTitle :: proc(role: ui.Role) -> string { return readable(strings.to_lower(fmt.tprint(role), context.temp_allocator)) }

// A color that can be clicked
@(private)
swatch :: proc(ctx: ^ui.Context, name: string, color: ui.Color, width: f32) -> bool {
    // read again when it is drawn: it lives as long as the frame
    style: ^ui.ButtonStyle = new(ui.ButtonStyle, context.temp_allocator)
    style.box = {fill = {color = color}, border = {role = .BORDER}, radius = 4, padding = {left = 1, right = 1}}
    return ui.UiButton(ctx, name, {ui.Fixed(width), ui.Fixed(20)}, style = style)
}
