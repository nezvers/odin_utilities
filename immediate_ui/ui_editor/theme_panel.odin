package ui_editor

// The themes in the inspector: one of them is edited, its changes are seen on the canvas at once and wait for Apply, which writes them into the source: a step of the undo like any other edit, that Save writes to the disk.

import ui ".."
import ui_default "../default_style"
import "core:fmt"
import "core:strings"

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
HELP_THEME_INCLUDE :: "Everything that theme sets is set here too, and follows it when it changes: the accent and the radius of the program in a light card. What is set here wins"
HELP_THEME_BASE :: "A built in theme gives all colors and shapes that are not set here, whatever is around: a light card in a dark program. Text sizes and gaps stay those around it"

// The field of the theme a role takes its color from
@(private, rodata)
ROLE_PATHS := [ui.Role]string{
    .INHERIT = "", .NONE = "", .BACKGROUND = "theme.background", .SURFACE = "theme.panel", .SURFACE_HIGH = "theme.surface_high", .CONTROL = "theme.control", .TRACK = "theme.track",
    .TRACK_STRONG = "theme.track_strong", .BORDER = "theme.border", .BORDER_SOFT = "theme.border_soft", .TEXT = "theme.text", .TEXT_DIM = "theme.text_dim", .ACCENT = "theme.accent",
    .ACCENT_TEXT = "theme.accent_text", .ACCENT_SOFT = "theme.accent_soft", .ACCENT_SOFT_TEXT = "theme.accent_soft_text", .FOCUS = "theme.focus", .DANGER = "theme.danger",
    .DANGER_TEXT = "theme.danger_text", .WARNING = "theme.warning", .SUCCESS = "theme.success",
}

// Opens a theme in the inspector, the one of the program without a name, with one of its fields first. `path` is a constant: it is kept.
ThemeShow :: proc(editor: ^Editor, path: string = "", name: string = "") {
    draft: ^ThemeDraft = &editor.project.draft
    wanted: string = name if name != "" else ThemeDefaultName(&editor.project)
    if wanted != draft.name || !editor.theme_open {
        if themeChanged(editor) {
            say(editor, "Apply or cancel the changes of %s first", draft.name if draft.name != "" else THEME_FIRST, bad = true)
            return
        }
        DraftClear(draft)
        kept: string = strings.clone(wanted)
        delete(draft.name)
        draft.name = kept
        editor.theme_naming = .NONE
    }
    editor.theme_open = true
    editor.theme_field = path
    editor.theme_color = {}
    for role in ui.Role { if path != "" && ROLE_PATHS[role] == path { editor.theme_color = role } }
}

// Changes that are not applied go with it
@(private)
themeClose :: proc(editor: ^Editor) {
    DraftClear(&editor.project.draft)
    editor.theme_open, editor.theme_naming = false, .NONE
    themesMake(editor)
}

@(private)
themeChanged :: proc(editor: ^Editor) -> bool { return editor.theme_open && DraftChanges(&editor.project, editor.canvas_metrics) }

// The themes of the canvas with what the project changes, dark first, and the measures
@(private)
themesMake :: proc(editor: ^Editor) {
    for &theme, i in editor.canvas_themes { theme, editor.canvas_style.metrics = ThemeMake(&editor.project, editor.canvas_metrics, "", i == 0) }
}

@(private)
canvasTheme :: proc(editor: ^Editor) -> ^ui_default.Theme { return &editor.canvas_themes[1 if editor.canvas_light else 0] }

// The theme and the measures the selected part is drawn with: the ones of its section
@(private)
partTheme :: proc(editor: ^Editor, part: ^PartRef) -> (^ui_default.Theme, ^ui.Metrics) {
    if part.element == NODE_NONE || part.element >= editor.canvas.element_count { return canvasTheme(editor), &editor.canvas_style.metrics }
    return ui_default.SectionTheme(&editor.canvas, editor.canvas.elements[part.element].decl.draw.section)
}

// Opens the theme that gives the selected element the value of a field: the nearest section around it that sets it, else the one of the program
@(private)
themeShowGiving :: proc(editor: ^Editor, path: string) {
    document: ^Document = editor.interpreter.document
    part, selected := SelectedPart(editor)
    dark: bool = canvasTheme(editor).dark
    if selected {
        drawn, _ := partTheme(editor, &part)
        dark = drawn.dark
    }
    for at := SelectionNode(editor); at != NODE_NONE; at = document.nodes[at].parent {
        name: string = sectionName(&document.nodes[at])
        if name == "" { continue }
        if _, theme := ThemeIn(&editor.project, document, name); theme != nil && show(editor, theme, path, dark) { return }
    }
    if _, main := ThemeDefault(&editor.project); main != nil && show(editor, main, path, dark) { return }
    ThemeShow(editor, path)

    // the theme itself, or one that is in it
    show :: proc(editor: ^Editor, theme: ^ThemeFunction, path: string, dark: bool) -> bool {
        giver: ^ThemeFunction = theme
        if ThemeSettingFind(theme, path, dark) == nil { giver, _ = ThemeGivesBelow(&editor.project, theme, path, dark) }
        if giver == nil { return false }
        ThemeShow(editor, path, giver.name)
        return true
    }
}

// ------------------------------------------------------------------------------------------------------------------------
// What the buttons do, at the end of the frame

// Is the theme in the panel a dark one? The canvas decides, unless the theme (or the one of the program) starts from a built in one.
@(private)
themeIsDark :: proc(editor: ^Editor) -> bool {
    theme, _ := ThemeMake(&editor.project, editor.canvas_metrics, editor.project.draft.name, !editor.canvas_light)
    return theme.dark
}

@(private)
themeEdit :: proc(editor: ^Editor, ctx: ^ui.Context, edit: ^Edit) {
    gesture: ui.Id = ui.IdFromString(fmt.tprintf("theme %v", edit.field)) if edit.kind == .THEME else 0
    value: any = any{&edit.bytes, edit.type} if edit.kind == .THEME else nil
    theme: ui_default.Theme
    metrics: ui.Metrics
    DraftAdd(&editor.project.draft, edit.field, edit.field != THEME_BASE && themeIsDark(editor), value.id if value != nil else ThemeValueAt(&theme, &metrics, edit.field).id, value, gesture != 0 && gesture == editor.gesture)
    editor.gesture, editor.gesture_focus = gesture, ctx.focus
    if ctx.active == 0 && ctx.focus == 0 { editor.gesture = 0 }
    themesMake(editor)
}

// Writes the changes into the source. With a name they become a new theme, a copy of this one with them; this one stays as it was.
@(private)
themeWrite :: proc(editor: ^Editor, new_name: string = "") -> bool {
    project: ^Project = &editor.project
    draft: ^ThemeDraft = &project.draft
    holder, theme := ThemeIn(project, nil, draft.name)
    first: bool = theme == nil
    if first { holder = editor.interpreter.document }
    if holder == nil { return false }
    if new_name != "" && !themeNameFree(editor, holder, new_name) { return false }
    before: []int = stepsTake(editor)
    history: ^History = &editor.files[fileOf(editor, holder)].history
    from: int = history.done
    name: string = strings.clone(new_name if new_name != "" else (THEME_FIRST if first else draft.name))
    error: StructureError
    if first || new_name != "" { error = ThemeAdd(holder, history, name, "" if first else draft.name, first) }
    if error == .NONE { error = DraftWrite(holder, history, draft, name, from) }
    stepsNote(editor, before)
    sayError(editor, error)
    if error != .NONE {
        delete(name)
        return false
    }
    DraftClear(draft)
    delete(draft.name)
    draft.name = name
    editor.theme_naming = .NONE
    editor.gesture = 0
    changedRead(editor)
    editor.changed = true
    return true
}

// Is there `name ::` or `name :` at the start of a line?
@(private)
declared :: proc(source: string, name: string) -> bool {
    rest: string = source
    for line in strings.split_lines_iterator(&rest) {
        if strings.has_prefix(line, name) && strings.has_prefix(strings.trim_space(line[len(name):]), ":") { return true }
    }
    return false
}

@(private)
themeDefaultMake :: proc(editor: ^Editor, name: string) {
    project: ^Project = &editor.project
    holder, theme := ThemeIn(project, nil, name)
    if theme == nil { return }
    file: ^Document = holder
    for document in project.documents { if document.theme_default != "" { file = document } }
    if !samePackage(file.path, holder.path) {
        sayError(editor, .OTHER_PACKAGE)
        return
    }
    before: []int = stepsTake(editor)
    error: StructureError = ThemeDefaultSet(file, &editor.files[fileOf(editor, file)].history, strings.clone(name, context.temp_allocator))
    stepsNote(editor, before)
    sayError(editor, error)
}

SECTION_NEW :: "new"            // no name of a theme: they end in Theme

// The theme of the selected element. The selection stays on it, though its place in the tree changes.
@(private)
sectionApply :: proc(editor: ^Editor, document: ^Document, history: ^History, layout_name: string, node: int, wanted: string) {
    name: string = wanted
    made: bool = wanted == SECTION_NEW
    before: []int = stepsTake(editor)
    from: int = history.done
    error: StructureError
    if made {
        base: string = document.nodes[node].name if document.nodes[node].name != "" else NodeTitle(&document.nodes[node])
        base = strings.trim_suffix(base, "Layout")
        plain: string = ThemeNameOf(base)
        if plain == "" { plain = "SectionTheme" }
        name = strings.clone(plain, context.temp_allocator)
        taken :: proc(editor: ^Editor, name: string) -> bool {
            for other in editor.project.documents { if declared(other.source, name) { return true } }
            for file in editor.program { if declared(file.source, name) { return true } }
            return false
        }
        for i := 2; taken(editor, name); i += 1 { name = fmt.tprintf("%s%dTheme", strings.trim_suffix(plain, "Theme"), i) }
        // a program has a theme before a part of it has another one
        if ThemeDefaultName(&editor.project) == "" { error = ThemeAdd(document, history, THEME_FIRST, "", true) }
        if error == .NONE { error = ThemeAdd(document, history, name) }
    } else if name != "" {
        holder, theme := ThemeIn(&editor.project, document, name)
        if theme == nil { error = .NOT_POSSIBLE } else if !samePackage(holder.path, document.path) { error = .OTHER_PACKAGE }
    }
    change: SectionChange
    itself: bool = document.nodes[node].procedure == THEME_SECTION
    root: bool = document.nodes[node].kind == .ROOT
    if error == .NONE { change, error = SectionSet(document, history, layout_name, node, name) }
    if error != .NONE { for history.done > from { Undo(document, history) } } else { stepJoin(history, from) }
    stepsNote(editor, before)
    sayError(editor, error)
    if error != .NONE { return }
    selection: ^Selection = &editor.selection
    #partial switch change {
    case .WRAPPED:
        if !root && selection.depth < len(selection.path) {
            selection.path[selection.depth] = 0
            selection.depth += 1
        }
    case .UNWRAPPED:
        if !root && !itself {
            selection.depth -= 1
            selection.path[selection.depth] = 0
        }
    }
    if made {
        changedRead(editor)
        editor.changed = true
        ThemeShow(editor, "", name)
    }
}

// ------------------------------------------------------------------------------------------------------------------------
// The panel

// Above the scroll, so the buttons are always there
@(private)
themeHead :: proc(editor: ^Editor, ctx: ^ui.Context) {
    draft: ^ThemeDraft = &editor.project.draft
    changed: bool = themeChanged(editor)
    main: string = ThemeDefaultName(&editor.project)
    if ui.UiColumn(ctx, {size = {ui.Grow(), {}}, padding = {12, 12, 12, 4}, gap = 8}) {
        if row(ctx, "Theme") {
            values: [dynamic]string = make([dynamic]string, context.temp_allocator)
            names: [dynamic]string = make([dynamic]string, context.temp_allocator)
            selected: int = -1
            for document in editor.project.documents {
                for theme in document.themes {
                    if theme.name == draft.name { selected = len(values) }
                    append(&values, theme.name)
                    append(&names, fmt.tprintf("%s (default)", theme.name) if theme.name == main else theme.name)
                }
            }
            if len(names) == 0 {
                append(&names, THEME_FIRST + " (default)")
                append(&values, "")
                selected = 0
            }
            if ui.UiDropdown(ctx, "##theme_shown", names[:], &selected, {ui.Grow(), {}}, changed) { editor.edit = {kind = .THEME_OPEN, text = values[selected]} }
        }
        if row(ctx, "Location") { ui.UiLabelTruncated(ctx, themeLocation(editor)) }
        if ui.UiRow(ctx, {gap = 8}) {
            if ui.UiTagged(ctx, "primary") { if ui.UiButton(ctx, "Apply", {}, !changed) { RequestCommand(editor, .THEME_APPLY) } }
            ui.UiTooltip(ctx, "Puts the changes into the theme. Save writes the file")
            if ui.UiButton(ctx, "Cancel" if changed else "Back") { RequestCommand(editor, .THEME_CLOSE) }
            ui.UiTooltip(ctx, "Drops the changes" if changed else "To the element")
        }
        naming: ThemeNaming = editor.theme_naming
        _, theme := ThemeIn(&editor.project, nil, draft.name)
        if ui.UiRow(ctx, {gap = 8}) {
            if ui.UiButton(ctx, "Apply as new...") { naming = .COPY if naming != .COPY else .NONE }
            ui.UiTooltip(ctx, "Keeps this theme as it was and makes another one with the changes")
            if ui.UiButton(ctx, "Rename...", {}, changed || theme == nil) { naming = .RENAME if naming != .RENAME else .NONE }
            ui.UiTooltip(ctx, "Apply or cancel the changes first" if changed else "Another name, also where the theme is used")
            if ui.UiButton(ctx, "Delete", {}, changed || theme == nil || draft.name == main) { editor.edit = {kind = .THEME_DELETE} }
            ui.UiTooltip(ctx, "The program has this theme: make another one the default first" if draft.name == main else ("Apply or cancel the changes first" if changed else "Takes the theme out of the source. Its sections get the theme around them"))
        }
        opened: bool = naming != editor.theme_naming
        editor.theme_naming = naming
        if naming != .NONE {
            if row(ctx, "New name") {
                entry: ^TextEntry = entryOf(editor, ui.UiId(ctx, "##theme_name"))
                if opened {
                    entry.length = copy(entry.bytes[:], draft.name) if naming == .RENAME else 0
                    // all of it is selected: typing replaces it
                    id: ui.Id = ui.UiId(ctx, "##theme_name")
                    state: ^ui.WidgetState = ui.stateGet(ctx, id)
                    state.anchor, state.cursor = 0, entry.length
                    ui.UiFocus(ctx, id)
                }
                _, submitted := ui.UiTextField(ctx, "##theme_name", entry.bytes[:], &entry.length, {ui.Grow(), {}})
                name: string = ThemeNameOf(string(entry.bytes[:entry.length]))
                if (ui.UiButton(ctx, "Add##theme_as" if naming == .COPY else "Rename##theme_as", {}, name == "") || submitted) && name != "" { editor.edit = {kind = .THEME_COPY if naming == .COPY else .THEME_RENAME, text = name} }
                if name != "" { ui.UiTooltip(ctx, ui.UiFormat(ctx, "Makes %s in the source" if naming == .COPY else "It will be %s", name)) }
            }
        }
    }
}

// The file and the line of the theme that is edited. The file first: a long path is cut at its end, and the pointer over it shows all of it.
@(private)
themeLocation :: proc(editor: ^Editor) -> string {
    document, theme := ThemeIn(&editor.project, nil, editor.project.draft.name)
    if theme == nil {
        if editor.interpreter.document == nil { return "" }
        return fmt.tprintf("%s, made by Apply", fileName(editor.interpreter.document.path))
    }
    place: string = fmt.tprintf("%s:%d", fileName(document.path), lineOf(document.source, theme.span.start))
    if editor.folder == "" { return fmt.tprintf("%s, only in memory", place) }
    folder, _ := strings.replace_all(strings.trim_right(document.path[:len(document.path) - len(fileName(document.path))], "/\\"), "\\", "/", context.temp_allocator)
    return fmt.tprintf("%s  in %s", place, folder)
}

@(private)
themePanel :: proc(editor: ^Editor, ctx: ^ui.Context) {
    editor.theme_shown, editor.theme_metrics = ThemeMake(&editor.project, editor.canvas_metrics, editor.project.draft.name, !editor.canvas_light)
    baseRow(editor, ctx)
    includeRow(editor, ctx)
    whereSection(editor, ctx)
    first: string = editor.theme_field
    if first != "" {
        sectionOpen(editor, ctx, "Gives the value you clicked")
        themeRow(editor, ctx, first)
    }
    sectionOpen(editor, ctx, "Shapes and sizes")
    for entry in THEME_NUMBERS { if entry.path != first { themeRow(editor, ctx, entry.path) } }
    if first != "metrics.padding" { themeRow(editor, ctx, "metrics.padding") }
    sectionOpen(editor, ctx, "Colors of the dark theme" if editor.theme_shown.dark else "Colors of the light theme")
    for path in ROLE_PATHS { if path != "" && path != first { themeRow(editor, ctx, path) } }
}

// What the theme starts from
@(private)
baseRow :: proc(editor: ^Editor, ctx: ^ui.Context) {
    name: string = editor.project.draft.name
    _, theme := ThemeIn(&editor.project, nil, name)
    main: bool = name == ThemeDefaultName(&editor.project)
    if row(ctx, "Starts from", THEME_LABEL_WIDTH, HELP_THEME_BASE) {
        names: []string = {"What the program chose" if main else "The theme around it", "Built in, light", "Built in, dark"}
        selected: int = int(ThemeBaseOf(&editor.project, theme))
        if ui.UiDropdown(ctx, "##theme_base", names, &selected, {ui.Grow(), {}}) { RequestTheme(editor, THEME_BASE, ThemeBase(selected)) }
    }
}

// The theme of the project that is in it, out of the ones that would not have it in them
@(private)
includeRow :: proc(editor: ^Editor, ctx: ^ui.Context) {
    project: ^Project = &editor.project
    holder, theme := ThemeIn(project, nil, project.draft.name)
    if theme == nil { return }
    included, named := ThemeIncluded(project, theme)
    names: [dynamic]string = make([dynamic]string, context.temp_allocator)
    append(&names, "No other theme")
    selected: int
    for document in project.documents {
        if !samePackage(document.path, holder.path) { continue }
        for &other in document.themes {
            if &other == theme || (&other != included && ThemeHas(project, &other, theme)) { continue }
            if &other == included { selected = len(names) }
            append(&names, other.name)
        }
    }
    if named && included == nil {           // one that is gone
        append(&names, themeEditText(DraftLast(&project.draft, THEME_INCLUDE, false)) if DraftLast(&project.draft, THEME_INCLUDE, false) != nil else theme.include)
        selected = len(names) - 1
    }
    if len(names) == 1 { return }
    if row(ctx, "With all of", THEME_LABEL_WIDTH, HELP_THEME_INCLUDE) {
        if ui.UiDropdown(ctx, "##theme_include", names[:], &selected, {ui.Grow(), {}}) { RequestTheme(editor, THEME_INCLUDE, names[selected] if selected > 0 else "") }
    }
}

// Where the theme is applied: the whole program, and the sections of the layouts that name it
@(private)
whereSection :: proc(editor: ^Editor, ctx: ^ui.Context) {
    name: string = editor.project.draft.name
    main: bool = name == ThemeDefaultName(&editor.project)
    sectionOpen(editor, ctx, "Used in")
    count: int
    if main { ui.UiLabelDim(ctx, "The whole program: everything that sets no value of its own, outside of the sections with another theme.", .WORDS) }
    for document in editor.project.documents {
        for &node, i in document.nodes {
            if name == "" || sectionName(&node) != name { continue }
            root: int = i
            for document.nodes[root].parent != NODE_NONE { root = document.nodes[root].parent }
            inside: string = NodeTitle(&document.nodes[node.first_child]) if node.first_child != NODE_NONE else "nothing"
            if node.first_child != node.last_child { inside = fmt.tprintf("%s and more", inside) }
            if ui.UiSelectable(ctx, ui.UiFormat(ctx, "%s: %s##place%d_%d", document.nodes[root].name, inside, fileOf(editor, document), i), false, {ui.Grow(), {}}) {
                delete(editor.layout_wanted)
                editor.layout_wanted = strings.clone(document.nodes[root].name)
                editor.place_wanted = (document.nodes[node.first_child].span.start if node.first_child != NODE_NONE else node.span.start) + 1
            }
            count += 1
        }
    }
    for document in editor.project.documents {
        for &theme in document.themes {
            if theme.include != name || name == "" { continue }
            if ui.UiSelectable(ctx, ui.UiFormat(ctx, "%s has all of it##included_%s", theme.name, theme.name), false, {ui.Grow(), {}}, themeChanged(editor)) { editor.edit = {kind = .THEME_OPEN, text = theme.name} }
            count += 1
        }
    }
    if main { return }
    if count == 0 { ui.UiLabelDim(ctx, "Nothing yet. Select an element, or a whole layout, and choose this theme there.", .WORDS) }
    if ui.UiButton(ctx, "Make it the default") { editor.edit = {kind = .THEME_DEFAULT, text = name} }
    ui.UiTooltip(ctx, "The whole program gets this theme")
}

// Of an element or a layout in the inspector: the theme of its section
@(private)
sectionRow :: proc(editor: ^Editor, ctx: ^ui.Context, node_index: int) {
    document: ^Document = editor.interpreter.document
    node: ^Node = &document.nodes[node_index]
    #partial switch node.kind {
    case .LOCKED, .BRANCH, .OTHERWISE: return
    }
    section: int = SectionOf(document, node_index)
    now: string = sectionName(&document.nodes[section]) if section != NODE_NONE else ""
    names: [dynamic]string = make([dynamic]string, context.temp_allocator)
    append(&names, "The one of the program" if node.kind == .ROOT else "The one around it")
    selected: int = 0 if now == "" else -1
    for other in editor.project.documents {
        if !samePackage(other.path, document.path) { continue }
        for theme in other.themes {
            if theme.name == now { selected = len(names) }
            append(&names, theme.name)
        }
    }
    append(&names, "New theme...")
    if row(ctx, "Theme") {
        if ui.UiDropdown(ctx, "##section_theme", names[:], &selected, {ui.Grow(), {}}) {
            editor.edit = {kind = .THEME_SECTION, text = "" if selected == 0 else (SECTION_NEW if selected == len(names) - 1 else names[selected])}
        }
        if now != "" {
            if ui.UiButton(ctx, "edit##section_theme", {{}, ui.Fixed(20)}, style = &MARK_SHARED) { ThemeShow(editor, "", now) }
            ui.UiTooltip(ctx, "Opens this theme")
        }
    }
}

@(private)
themeRow :: proc(editor: ^Editor, ctx: ^ui.Context, path: string) {
    value: any = ThemeValueAt(&editor.theme_shown, &editor.theme_metrics, path)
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
    dark: bool = editor.theme_shown.dark
    draft: ^ThemeDraft = &editor.project.draft
    _, theme := ThemeIn(&editor.project, nil, draft.name)
    set: bool = ThemeSettingFind(theme, path, dark) != nil
    if edit := DraftLast(draft, path, dark); edit != nil { set = !edit.reset }
    if !set {
        main_name: string = ThemeDefaultName(&editor.project)
        _, main := ThemeIn(&editor.project, nil, main_name)
        giver, built_in := ThemeGivesBelow(&editor.project, theme, path, dark)
        origin: string = "built in"
        if giver != nil {
            if !built_in { origin = giver.name }
        } else if draft.name != main_name {
            giver, built_in = ThemeGivesBelow(&editor.project, main, path, dark)
            if ThemeSettingFind(main, path, dark) != nil || (giver != nil && !built_in) { origin = "default theme" }
        }
        ui.UiText(ctx, "origin", origin, &MARK_TEXT)
        return
    }
    if ui.UiButton(ctx, ui.UiFormat(ctx, "reset##%s", path), {{}, ui.Fixed(20)}, style = &MARK_OWN) { RequestThemeReset(editor, path) }
    ui.UiTooltip(ctx, "Set by this theme. Click to take the line away")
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
