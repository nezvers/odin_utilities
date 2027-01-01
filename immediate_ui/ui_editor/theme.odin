package ui_editor

// The themes of the project. A theme is a proc that changes the built in one (or, in a section, the one around it). A line of it sets one field, for both or, a color, for the dark or the light one:
//
//     //ui:theme
//     MainTheme :: proc(theme: ^ui_default.Theme, metrics: ^ui.Metrics) {
//         theme.max_radius = 4
//         if theme.dark { theme.accent = {90, 160, 250, 255} }
//     }
//
// Where they are applied is in the source too, so the program has what the editor shows:
//
//     //ui:theme_default
//     DefaultTheme :: MainTheme                                  // the program calls DefaultTheme(&painter.theme, &style.metrics)
//
//     if ui_default.UiThemed(ctx, WarningTheme) { ... }          // in a layout: this section has another one
//
// A theme can start from a built in one, whatever is around it (a light card in a dark program). Then it is the first line, and the others are changes of that:
//
//     theme^ = ui_default.THEME_LIGHT
//
// And it can have all of another theme of the package under its own lines (the accent and the radius of the program in that light card), above every line that sets a field:
//
//     MainTheme(theme, metrics)
//
// A field is named by its path: "theme.max_radius", "metrics.font_size"; what a theme starts from is THEME_BASE, the theme that is in it THEME_INCLUDE.

import ui ".."
import ui_default "../default_style"
import "core:fmt"
import "core:odin/ast"
import "core:strings"

TAG_THEME :: "ui:theme"
TAG_THEME_DEFAULT :: "ui:theme_default"
THEME_FIRST :: "MainTheme"          // what the first theme of a project is called
THEME_SECTION :: "UiThemed"

THEME_BASE :: "base"
THEME_INCLUDE :: "include"
THEME_DEPTH :: 8                    // themes in each other; more is one that has itself in it

ThemeMode :: enum u8 { BOTH, DARK, LIGHT }

// What a theme starts from
ThemeBase :: enum u8 { AROUND, LIGHT, DARK }

@(private, rodata)
THEME_BASES := [ThemeBase]string{.AROUND = "", .LIGHT = "THEME_LIGHT", .DARK = "THEME_DARK"}

ThemeSetting :: struct {
    path: string,
    mode: ThemeMode,
    value: ^ast.Expr,
    span: Span,             // of the statement that goes with it
}

ThemeFunction :: struct {
    name: string,
    parameters: [2]string,
    span: Span,
    docs_start: int,                    // of the comment with its tag
    name_end: int,
    open, close: int,                   // its braces
    base: ThemeBase,
    base_span: Span,                    // of the line that says it
    include: string,                    // the theme whose changes it has too, "" for none
    include_span: Span,
    settings: [dynamic]ThemeSetting,
    unknown: [dynamic]Span,             // lines that are kept and not shown
}

@(private)
themeRead :: proc(document: ^Document, declaration: ^ast.Value_Decl) {
    literal, is_procedure := declaration.values[0].derived_expr.(^ast.Proc_Lit)
    if !is_procedure || literal.body == nil { return }
    block, is_block := literal.body.derived_stmt.(^ast.Block_Stmt)
    if !is_block { return }
    theme: ThemeFunction = {name = lastName(declaration.names[0]), span = spanOf(declaration.node), docs_start = declaration.docs.list[0].pos.offset, name_end = declaration.names[0].end.offset, open = block.open.offset, close = block.close.offset}
    theme.settings, theme.unknown = make([dynamic]ThemeSetting), make([dynamic]Span)
    count: int
    for field in literal.type.params.list {
        for name in field.names {
            if count < 2 { theme.parameters[count] = lastName(name) }
            count += 1
        }
    }
    if count != 2 { return }
    for statement in block.stmts {
        if !themeLineRead(&theme, statement) { append(&theme.unknown, spanOf(statement.stmt_base)) }
    }
    append(&document.themes, theme)
}

// `DefaultTheme :: MainTheme`
@(private)
themeDefaultRead :: proc(document: ^Document, declaration: ^ast.Value_Decl) {
    if _, is_name := declaration.values[0].derived_expr.(^ast.Ident); !is_name { return }
    document.theme_alias = lastName(declaration.names[0])
    document.theme_default = lastName(declaration.values[0])
    document.theme_default_span = spanOf(declaration.values[0].expr_base)
}

@(private)
themeLineRead :: proc(theme: ^ThemeFunction, statement: ^ast.Stmt) -> bool {
    #partial switch value in statement.derived_stmt {
    case ^ast.Expr_Stmt: return themeIncludeRead(theme, value)
    case ^ast.Assign_Stmt:
        if themeBaseRead(theme, value) { return true }
        return themeSettingRead(theme, value, .BOTH, spanOf(value.node))
    case ^ast.If_Stmt:
        if value.init != nil || value.else_stmt != nil { return false }
        condition: ^ast.Expr = value.cond
        mode: ThemeMode = .DARK
        if negated, is_negated := condition.derived_expr.(^ast.Unary_Expr); is_negated && negated.op.kind == .Not { condition, mode = negated.expr, .LIGHT }
        if themePath(theme, condition) != "theme.dark" { return false }
        block, is_block := value.body.derived_stmt.(^ast.Block_Stmt)
        if !is_block { return false }
        for inner in block.stmts {
            assign, is_assign := inner.derived_stmt.(^ast.Assign_Stmt)
            if !is_assign || !themeSettingRead(theme, assign, mode, spanOf(value.node) if len(block.stmts) == 1 else spanOf(assign.node)) { return false }
        }
        return true
    }
    return false
}

// `theme^ = ui_default.THEME_LIGHT`. Below a line that sets a field it would take that back: such a one is not read.
@(private)
themeBaseRead :: proc(theme: ^ThemeFunction, assign: ^ast.Assign_Stmt) -> bool {
    if assign.op.kind != .Eq || len(assign.lhs) != 1 || len(assign.rhs) != 1 || len(theme.settings) > 0 || theme.include != "" || theme.base != .AROUND { return false }
    target, is_deref := assign.lhs[0].derived_expr.(^ast.Deref_Expr)
    if !is_deref || lastName(target.expr) != theme.parameters[0] { return false }
    name: string = lastName(assign.rhs[0])
    for known, base in THEME_BASES {
        if base == .AROUND || known != name { continue }
        theme.base, theme.base_span = base, spanOf(assign.node)
        return true
    }
    return false
}

// `MainTheme(theme, metrics)`, above the lines that set a field
@(private)
themeIncludeRead :: proc(theme: ^ThemeFunction, statement: ^ast.Expr_Stmt) -> bool {
    call, is_call := statement.expr.derived_expr.(^ast.Call_Expr)
    if !is_call || len(call.args) != 2 || len(theme.settings) > 0 || theme.include != "" { return false }
    callee, is_name := call.expr.derived_expr.(^ast.Ident)
    if !is_name { return false }
    for argument, i in call.args {
        given, is_parameter := argument.derived_expr.(^ast.Ident)
        if !is_parameter || given.name != theme.parameters[i] { return false }
    }
    theme.include, theme.include_span = callee.name, spanOf(statement.node)
    return true
}

@(private)
themeSettingRead :: proc(theme: ^ThemeFunction, assign: ^ast.Assign_Stmt, mode: ThemeMode, span: Span) -> bool {
    if assign.op.kind != .Eq || len(assign.lhs) != 1 || len(assign.rhs) != 1 { return false }
    path: string = themePath(theme, assign.lhs[0])
    if path == "" { return false }
    append(&theme.settings, ThemeSetting{path, mode, assign.rhs[0], span})
    return true
}

// "theme.accent" for `t.accent` when the parameter is called t
@(private)
themePath :: proc(theme: ^ThemeFunction, expression: ^ast.Expr) -> string {
    selector, is_selector := expression.derived_expr.(^ast.Selector_Expr)
    if !is_selector { return "" }
    holder, is_name := selector.expr.derived_expr.(^ast.Ident)
    if !is_name { return "" }
    switch holder.name {
    case theme.parameters[0]: return strings.concatenate({"theme.", selector.field.name})
    case theme.parameters[1]: return strings.concatenate({"metrics.", selector.field.name})
    }
    return ""
}

// The field of a path in a theme and its measures
ThemeValueAt :: proc(theme: ^ui_default.Theme, metrics: ^ui.Metrics, path: string) -> any {
    if strings.has_prefix(path, "theme.") { return ValueAt(theme^, path[len("theme."):]) }
    if strings.has_prefix(path, "metrics.") { return ValueAt(metrics^, path[len("metrics."):]) }
    return nil
}

// ------------------------------------------------------------------------------------------------------------------------
// The themes of a project, and what they make

ThemeFind :: proc(document: ^Document, name: string) -> ^ThemeFunction {
    for &theme in document.themes { if theme.name == name { return &theme } }
    return nil
}

ThemeIn :: proc(project: ^Project, near: ^Document, name: string) -> (^Document, ^ThemeFunction) { return inProject(project, near, name, ThemeFind) }

// The theme of the program: the one the project says, else its first. nil when it has none.
ThemeDefault :: proc(project: ^Project) -> (^Document, ^ThemeFunction) {
    for document in project.documents {
        if document.theme_default == "" { continue }
        if holder, theme := ThemeIn(project, document, document.theme_default); theme != nil { return holder, theme }
    }
    for document in project.documents { if len(document.themes) > 0 { return document, &document.themes[0] } }
    return nil, nil
}

ThemeDefaultName :: proc(project: ^Project) -> string {
    _, theme := ThemeDefault(project)
    return theme.name if theme != nil else ""
}

// Puts the theme of the program over a built in one and its measures, with the changes that are not applied yet. False when a line is not understood.
ThemeApply :: proc(project: ^Project, theme: ^ui_default.Theme, metrics: ^ui.Metrics, drafted: bool = true) -> bool {
    _, main := ThemeDefault(project)
    return ThemeFunctionApply(project, main, theme, metrics, drafted)
}

// The same for one of them. `change` may be nil: the theme the project does not have yet, of which there is only the draft.
ThemeFunctionApply :: proc(project: ^Project, change: ^ThemeFunction, theme: ^ui_default.Theme, metrics: ^ui.Metrics, drafted: bool = true, depth: int = 0) -> bool {
    ok: bool = true
    draft: ^ThemeDraft = &project.draft
    of_draft: bool = drafted && draft.name == (change.name if change != nil else "")
    #partial switch ThemeBaseOf(project, change, drafted) {
    case .LIGHT: theme^ = ui_default.THEME_LIGHT
    case .DARK: theme^ = ui_default.THEME_DARK
    }
    if included, named := ThemeIncluded(project, change, drafted); included != nil && depth < THEME_DEPTH {
        ok = ThemeFunctionApply(project, included, theme, metrics, drafted, depth + 1)
    } else if named { ok = false }
    if change != nil {
        for setting in change.settings {
            if !themeModeHas(setting.mode, theme.dark) || (of_draft && DraftLast(draft, setting.path, theme.dark) != nil) { continue }
            place: any = ThemeValueAt(theme, metrics, setting.path)
            if place.data == nil || !LiteralInto(place, setting.value) { ok = false }
        }
    }
    if !of_draft { return ok }
    for &edit in draft.edits[:draft.done] {
        if edit.reset || DraftLast(draft, edit.path, theme.dark) != &edit { continue }
        if place: any = ThemeValueAt(theme, metrics, edit.path); place.id == edit.type { copy((cast([^]u8)place.data)[:type_info_of(place.id).size], edit.bytes[:]) }
    }
    return ok
}

// What a theme starts from, with the change that is not applied yet
ThemeBaseOf :: proc(project: ^Project, theme: ^ThemeFunction, drafted: bool = true) -> ThemeBase {
    draft: ^ThemeDraft = &project.draft
    if drafted && draft.name == (theme.name if theme != nil else "") {
        if edit := DraftLast(draft, THEME_BASE, false); edit != nil { return (cast(^ThemeBase)&edit.bytes)^ }
    }
    return theme.base if theme != nil else .AROUND
}

// The theme whose changes a theme has too, with the change that is not applied yet. `named`: it says one, which may be gone.
ThemeIncluded :: proc(project: ^Project, theme: ^ThemeFunction, drafted: bool = true) -> (included: ^ThemeFunction, named: bool) {
    draft: ^ThemeDraft = &project.draft
    name: string = theme.include if theme != nil else ""
    if drafted && draft.name == (theme.name if theme != nil else "") {
        if edit := DraftLast(draft, THEME_INCLUDE, false); edit != nil { name = themeEditText(edit) }
    }
    if name == "" { return nil, false }
    _, included = ThemeIn(project, themeHolder(project, theme), name)
    return included, true
}

// Has the theme another one in it, or in one of those?
ThemeHas :: proc(project: ^Project, theme: ^ThemeFunction, other: ^ThemeFunction) -> bool {
    at: ^ThemeFunction = theme
    for _ in 0 ..< THEME_DEPTH {
        at, _ = ThemeIncluded(project, at)
        if at == nil { return false }
        if at == other { return true }
    }
    return false
}

@(private)
themeHolder :: proc(project: ^Project, theme: ^ThemeFunction) -> ^Document {
    for document in project.documents { for &other in document.themes { if &other == theme { return document } } }
    return nil
}

// Who gives a field that the lines of a theme do not set: a theme in it, or (`built_in`) the one that starts from a built in theme. nil: what is around it.
ThemeGivesBelow :: proc(project: ^Project, theme: ^ThemeFunction, path: string, dark: bool, depth: int = 0) -> (giver: ^ThemeFunction, built_in: bool) {
    if theme == nil || depth >= THEME_DEPTH { return nil, false }
    if included, _ := ThemeIncluded(project, theme); included != nil {
        if ThemeSettingFind(included, path, dark) != nil { return included, false }
        if giver, built_in = ThemeGivesBelow(project, included, path, dark, depth + 1); giver != nil { return }
    }
    if ThemeBaseOf(project, theme) != .AROUND && strings.has_prefix(path, "theme.") { return theme, true }
    return nil, false
}

// A theme as the program has it: the built in one, the one of the program and, for another one, its changes over that
ThemeMake :: proc(project: ^Project, plain: ui.Metrics, name: string, dark: bool, drafted: bool = true) -> (theme: ui_default.Theme, metrics: ui.Metrics) {
    theme, metrics = ui_default.THEME_DARK if dark else ui_default.THEME_LIGHT, plain
    ThemeApply(project, &theme, &metrics, drafted)
    if _, change := ThemeIn(project, nil, name); change != nil && name != ThemeDefaultName(project) { ThemeFunctionApply(project, change, &theme, &metrics, drafted) }
    return
}

@(private)
themeModeHas :: proc(mode: ThemeMode, dark: bool) -> bool { return mode == .BOTH || (mode == .DARK) == dark }

// The line that gives a field its value in a theme: the last one wins
ThemeSettingFind :: proc(theme: ^ThemeFunction, path: string, dark: bool) -> ^ThemeSetting {
    if theme == nil { return nil }
    #reverse for &setting in theme.settings {
        if setting.path == path && themeModeHas(setting.mode, dark) { return &setting }
    }
    return nil
}

// ------------------------------------------------------------------------------------------------------------------------
// Changes that wait for Apply: they are on the canvas and not in the source

ThemeEdit :: struct {
    path: string,
    dark: bool,             // of a color: the theme it is for
    reset: bool,            // the line goes
    type: typeid,
    bytes: [16]u8,          // a text has memory of its own
}

@(private)
themeEditText :: proc(edit: ^ThemeEdit) -> (text: string) {
    if edit.type == string { copy((cast([^]u8)&text)[:size_of(string)], edit.bytes[:]) }
    return
}

@(private)
themeEditFree :: proc(edit: ^ThemeEdit) {
    delete(edit.path)
    delete(themeEditText(edit))
}

ThemeDraft :: struct {
    name: string,                   // the theme that is edited, "" when the project has none
    edits: [dynamic]ThemeEdit,      // in order, the last one of a field counts
    done: int,                      // the rest were undone
}

DraftClear :: proc(draft: ^ThemeDraft) {
    for &edit in draft.edits { themeEditFree(&edit) }
    clear(&draft.edits)
    draft.done = 0
}

DraftFree :: proc(draft: ^ThemeDraft) {
    DraftClear(draft)
    delete(draft.edits)
    delete(draft.name)
    draft^ = {}
}

// `value` nil takes the line away. `again`: in place of the last one (a number that is dragged)
DraftAdd :: proc(draft: ^ThemeDraft, path: string, dark: bool, type: typeid, value: any, again: bool = false) {
    if again && draft.done > 0 { draft.done -= 1 }
    for &edit in draft.edits[draft.done:] { themeEditFree(&edit) }
    resize(&draft.edits, draft.done)
    edit: ThemeEdit = {path = strings.clone(path), dark = dark, reset = value == nil, type = type}
    if text, is_text := value.(string); is_text {
        kept: string = strings.clone(text)
        copy(edit.bytes[:], (cast([^]u8)&kept)[:size_of(string)])
    } else if value != nil { copy(edit.bytes[:], (cast([^]u8)value.data)[:type_info_of(value.id).size]) }
    append(&draft.edits, edit)
    draft.done += 1
}

// What was last said of a field in a theme, nil for nothing
DraftLast :: proc(draft: ^ThemeDraft, path: string, dark: bool) -> ^ThemeEdit {
    #reverse for &edit in draft.edits[:draft.done] {
        if edit.path == path && (edit.type != ui.Color || edit.dark == dark) { return &edit }
    }
    return nil
}

// Would applying it change something? Not when a number was put back to what it was.
DraftChanges :: proc(project: ^Project, plain: ui.Metrics) -> bool {
    draft: ^ThemeDraft = &project.draft
    if draft.done == 0 { return false }
    _, change := ThemeIn(project, nil, draft.name)
    if ThemeBaseOf(project, change) != ThemeBaseOf(project, change, false) { return true }
    if edit := DraftLast(draft, THEME_INCLUDE, false); edit != nil && themeEditText(edit) != (change.include if change != nil else "") { return true }
    for dark in ([2]bool{true, false}) {
        theme, metrics := ThemeMake(project, plain, draft.name, dark, false)
        for &edit in draft.edits[:draft.done] {
            if edit.path == THEME_BASE || edit.path == THEME_INCLUDE || edit.dark != dark || DraftLast(draft, edit.path, dark) != &edit { continue }
            if edit.reset {
                if ThemeSettingFind(change, edit.path, dark) != nil { return true }
                continue
            }
            place: any = ThemeValueAt(&theme, &metrics, edit.path)
            size: int = type_info_of(edit.type).size
            if place.id == edit.type && string((cast([^]u8)place.data)[:size]) != string(edit.bytes[:size]) { return true }
        }
    }
    return false
}

// Writes the changes into a theme of the source, one step of the undo with what was done since `from`
DraftWrite :: proc(document: ^Document, history: ^History, draft: ^ThemeDraft, name: string, from: int) -> StructureError {
    for &edit in draft.edits[:draft.done] {
        if DraftLast(draft, edit.path, edit.dark) != &edit { continue }
        error: StructureError
        if edit.path == THEME_BASE { error = ThemeBaseSet(document, history, name, (cast(^ThemeBase)&edit.bytes)^) } else if edit.path == THEME_INCLUDE { error = ThemeIncludeSet(document, history, name, themeEditText(&edit)) } else if edit.reset { ThemeReset(document, history, name, edit.path, edit.dark) } else { error = ThemeSet(document, history, name, edit.path, edit.dark, any{&edit.bytes, edit.type}) }
        if error != .NONE {
            for history.done > from { Undo(document, history) }
            return error
        }
    }
    stepJoin(history, from)
    return .NONE
}

// ------------------------------------------------------------------------------------------------------------------------
// Edits of the source

// Sets a field of a theme. A color is set for the dark or the light one: they have different ones.
ThemeSet :: proc(document: ^Document, history: ^History, name: string, path: string, dark: bool, value: any) -> StructureError {
    theme: ^ThemeFunction = ThemeFind(document, name)
    dot: int = strings.index_byte(path, '.')
    if theme == nil || dot < 0 { return .NOT_POSSIBLE }
    text: string = ValueSource(value)
    if setting := ThemeSettingFind(theme, path, dark); setting != nil { return .NONE if SourceReplace(document, history, spanOf(setting.value.expr_base), text) else .SOURCE }
    ending: string = lineEnding(document)
    line: string = fmt.tprintf("%s.%s = %s", theme.parameters[0] if path[:dot] == "theme" else theme.parameters[1], path[dot + 1:], text)
    if value.id == ui.Color { line = fmt.tprintf("if %s%s.dark %s %s %s", "" if dark else "!", theme.parameters[0], "{", line, "}") }
    line = strings.concatenate({INDENT, line, ending}, context.temp_allocator)
    close: int = lineStart(document, theme.close)
    if close <= theme.span.start { return .NONE if SourceReplace(document, history, {theme.close, theme.close}, strings.concatenate({ending, line}, context.temp_allocator)) else .SOURCE }
    return .NONE if SourceReplace(document, history, {close, close}, line) else .SOURCE
}

// Says what a theme starts from, in its first line
ThemeBaseSet :: proc(document: ^Document, history: ^History, name: string, base: ThemeBase) -> StructureError {
    theme: ^ThemeFunction = ThemeFind(document, name)
    if theme == nil { return .NOT_POSSIBLE }
    if theme.base == base { return .NONE }
    if base == .AROUND { return themeLineDrop(document, history, theme.base_span) }
    alias, change, needed, found := themeImport(document, libraryName(document))
    if !found { return .NOT_POSSIBLE }
    line: string = fmt.tprintf("%s^ = %s.%s", theme.parameters[0], alias, THEME_BASES[base])
    place: Span = theme.base_span
    if theme.base == .AROUND { place, line = themeLineAfter(document, theme.open + 1, line) }
    changes: []Change = {change, {place, line}} if needed else {{place, line}}
    return .NONE if ChangesApply(document, history, changes) else .SOURCE
}

// Says which other theme is in a theme, "" for none. Below what it starts from, above the rest.
ThemeIncludeSet :: proc(document: ^Document, history: ^History, name: string, include: string) -> StructureError {
    theme: ^ThemeFunction = ThemeFind(document, name)
    if theme == nil || include == name { return .NOT_POSSIBLE }
    if theme.include == include { return .NONE }
    if include == "" { return themeLineDrop(document, history, theme.include_span) }
    line: string = fmt.tprintf("%s(%s, %s)", include, theme.parameters[0], theme.parameters[1])
    place: Span = theme.include_span
    if theme.include == "" { place, line = themeLineAfter(document, theme.base_span.end if theme.base != .AROUND else theme.open + 1, line) }
    return .NONE if SourceReplace(document, history, place, line) else .SOURCE
}

// Where a new line goes that has to come right after `at`, and its text. A comment there stays where it is; the rest of a theme on one line comes after the new one.
@(private)
themeLineAfter :: proc(document: ^Document, at: int, line: string) -> (place: Span, text: string) {
    ending: string = lineEnding(document)
    rest: Span = lineSpan(document, {at, at})
    after: string = strings.trim_space(document.source[at:rest.end])
    if after == "" || strings.has_prefix(after, "//") { return {rest.end, rest.end}, strings.concatenate({INDENT, line, ending}, context.temp_allocator) }
    place = {at, at}
    for document.source[place.end] == ' ' || document.source[place.end] == ';' { place.end += 1 }
    return place, strings.concatenate({ending, INDENT, line, ending, INDENT if after != "}" else ""}, context.temp_allocator)
}

// Takes the line of a field out, so the theme has its own value again
ThemeReset :: proc(document: ^Document, history: ^History, name: string, path: string, dark: bool) -> StructureError {
    setting: ^ThemeSetting = ThemeSettingFind(ThemeFind(document, name), path, dark)
    if setting == nil { return .NOT_POSSIBLE }
    return themeLineDrop(document, history, setting.span)
}

// A statement, and its line when it is alone there
@(private)
themeLineDrop :: proc(document: ^Document, history: ^History, statement: Span) -> StructureError {
    span: Span = statement
    whole: Span = lineSpan(document, span)
    after: string = strings.trim_space(document.source[span.end:whole.end])
    if strings.trim_space(document.source[whole.start:span.start]) == "" && (after == "" || strings.has_prefix(after, "//")) { span = whole }
    return .NONE if SourceReplace(document, history, span, "") else .SOURCE
}

// A new theme: a copy of another one of the file right after it (`from`), else an empty one at the end of the file with the import it needs. `main`: the program gets it, by the name DefaultTheme.
ThemeAdd :: proc(document: ^Document, history: ^History, name: string, from: string = "", main: bool = false) -> StructureError {
    if document.failed { return .NOT_POSSIBLE }
    ending: string = lineEnding(document)
    if copied := ThemeFind(document, from); copied != nil {
        place: int = lineSpan(document, copied.span).end
        gap: string = ending if strings.has_suffix(document.source[:place], "\n") else strings.concatenate({ending, ending}, context.temp_allocator)
        text: string = strings.concatenate({gap, "//", TAG_THEME, ending, name, document.source[copied.name_end:copied.span.end], ending}, context.temp_allocator)
        return .NONE if SourceReplace(document, history, {place, place}, text) else .SOURCE
    }
    library: string = libraryName(document)
    alias, change, needed, found := themeImport(document, library)
    if !found { return .NOT_POSSIBLE }
    end: int = len(document.source)
    gap: string = ending if strings.has_suffix(document.source, "\n") else strings.concatenate({ending, ending}, context.temp_allocator)
    added: string = strings.concatenate({gap, "//", TAG_THEME, ending, name, " :: proc(theme: ^", alias, ".Theme, metrics: ^", library, "Metrics) {", ending, "}", ending}, context.temp_allocator)
    if main { added = strings.concatenate({added, ending, themeAlias(name, ending)}, context.temp_allocator) }
    changes: []Change = {change, {{end, end}, added}} if needed else {{{end, end}, added}}
    return .NONE if ChangesApply(document, history, changes) else .SOURCE
}

@(private)
themeAlias :: proc(name: string, ending: string) -> string {
    return strings.concatenate({"// The program calls it for its whole ui: DefaultTheme(&painter.theme, &style.metrics)", ending, "//", TAG_THEME_DEFAULT, ending, "DefaultTheme :: ", name, ending}, context.temp_allocator)
}

// Makes a theme the one of the program. `document` is the file that says which it is, else the one of the theme.
ThemeDefaultSet :: proc(document: ^Document, history: ^History, name: string) -> StructureError {
    if document.theme_default != "" { return .NONE if SourceReplace(document, history, document.theme_default_span, name) else .SOURCE }
    theme: ^ThemeFunction = ThemeFind(document, name)
    if theme == nil { return .NOT_POSSIBLE }
    place: int = lineSpan(document, theme.span).end
    ending: string = lineEnding(document)
    gap: string = ending if strings.has_suffix(document.source[:place], "\n") else strings.concatenate({ending, ending}, context.temp_allocator)
    return .NONE if SourceReplace(document, history, {place, place}, strings.concatenate({gap, themeAlias(name, ending)}, context.temp_allocator)) else .SOURCE
}

// "night shift" is NightShiftTheme; "" when nothing of it can be a name
ThemeNameOf :: proc(text: string) -> string {
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    start: bool = true
    for letter in transmute([]u8)text {
        small, big: bool = letter >= 'a' && letter <= 'z', letter >= 'A' && letter <= 'Z'
        digit: bool = letter >= '0' && letter <= '9' && strings.builder_len(builder) > 0
        if small || big || digit { strings.write_byte(&builder, letter - 32 if small && start else letter) }
        start = !(small || big || digit)
    }
    name: string = strings.to_string(builder)
    if name == "" || strings.has_suffix(name, "Theme") { return name if name != "Theme" else "" }
    return strings.concatenate({name, "Theme"}, context.temp_allocator)
}

// Are two files in one folder, so in one package? A name of another package is not known without its import.
@(private)
samePackage :: proc(a: string, b: string) -> bool { return a[:len(a) - len(fileName(a))] == b[:len(b) - len(fileName(b))] }

// ------------------------------------------------------------------------------------------------------------------------
// The sections of a layout

SectionChange :: enum u8 { NONE, NAMED, WRAPPED, UNWRAPPED }

// The theme a `UiThemed` names
@(private)
sectionName :: proc(node: ^Node) -> string { return lastName(node.call.args[1]) if node.procedure == THEME_SECTION && len(node.call.args) > 1 else "" }

// The section that is there for one element only: the element itself, or what is right around it and nothing else. For a layout what is around all of it. NODE_NONE for none.
SectionOf :: proc(document: ^Document, node: int) -> int {
    alone :: proc(document: ^Document, parent: int) -> bool { return document.nodes[parent].first_child != NODE_NONE && document.nodes[parent].first_child == document.nodes[parent].last_child }
    if document.nodes[node].procedure == THEME_SECTION { return node }
    if document.nodes[node].kind == .ROOT {
        child: int = document.nodes[node].first_child
        return child if alone(document, node) && document.nodes[child].procedure == THEME_SECTION else NODE_NONE
    }
    parent: int = document.nodes[node].parent
    return parent if parent != NODE_NONE && document.nodes[parent].procedure == THEME_SECTION && alone(document, parent) else NODE_NONE
}

// Gives an element, or a whole layout, a theme of its own; "" gives it the one around it again. One step of the undo.
SectionSet :: proc(document: ^Document, history: ^History, layout_name: string, node: int, name: string) -> (change: SectionChange, error: StructureError) {
    section: int = SectionOf(document, node)
    if section != NODE_NONE {
        if name != "" { return .NAMED, .NONE if SourceReplace(document, history, spanOf(document.nodes[section].call.args[1].expr_base), name) else .SOURCE }
        start: int = history.done
        used: []string = importsUsed(document)
        error = NodeUnwrap(document, history, section)
        if error == .NONE && !importsDrop(document, history, used) { error = .SOURCE }
        if error != .NONE { for history.done > start { Undo(document, history) } } else { stepJoin(history, start) }
        return .UNWRAPPED, error
    }
    if name == "" { return .NONE, .NONE }
    from: int = history.done
    alias, import_change, needed, found := themeImport(document, libraryName(document))
    if !found { return .NONE, .NOT_POSSIBLE }
    alias = strings.clone(alias, context.temp_allocator)
    if needed && !ChangesApply(document, history, {import_change}) { return .NONE, .SOURCE }
    first, last: int = node, node
    if document.nodes[node].kind == .ROOT {
        first, last = document.nodes[node].first_child, document.nodes[node].last_child
        // the else of a condition is a part of it
        for last != NODE_NONE && document.nodes[last].kind == .OTHERWISE { last = nodeBefore(document, last) }
    }
    error = .NOT_POSSIBLE
    if first != NODE_NONE && last != NODE_NONE {
        error = NodeWrap(document, history, first, last, fmt.tprintf("if %s.%s(%s, %s) %s", alias, THEME_SECTION, LayoutFind(document, layout_name).context_name, name, "{}"))
    }
    if error != .NONE {
        for history.done > from { Undo(document, history) }
        return .NONE, error
    }
    stepJoin(history, from)
    return .WRAPPED, .NONE
}

@(private)
themeImport :: proc(document: ^Document, library: string) -> (alias: string, change: Change, needed: bool, found: bool) { return libraryImport(document, library, "", "default_style", "ui_default") }

// The name the file has for a package in a folder of the ui library, or the import that has to be added: beside the one of the library
@(private)
libraryImport :: proc(document: ^Document, library: string, folder: string, base: string, wanted: string) -> (alias: string, change: Change, needed: bool, found: bool) {
    path: string                // of the library
    place: int                  // below it and the packages of its folders that are there
    for statement in document.file.decls {
        declaration, is_import := statement.derived_stmt.(^ast.Import_Decl)
        if !is_import { continue }
        if importIs(declaration, folder, base) { return importName(declaration), {}, false, true }
        own: string = strings.trim(declaration.relpath.text, "\"`")
        if library != "" && importName(declaration) == strings.trim_suffix(library, ".") {
            path = own
        } else if path == "" || !strings.has_prefix(own, path) || !strings.has_prefix(own[len(path):], "/") {
            continue
        }
        place = lineSpan(document, spanOf(declaration.node)).end
    }
    if path == "" { return }
    return wanted, {{place, place}, fmt.tprintf("import %s \"%s/%s%s\"%s", wanted, path, folder, base, lineEnding(document))}, true, true
}
