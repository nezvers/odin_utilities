package ui_default

// Themes of sections. A program has one theme, the one of its painter; a section of its ui may change it:
//
//     WarningTheme :: proc(theme: ^ui_default.Theme, metrics: ^ui.Metrics) { theme.accent = {210, 90, 60, 255} }
//
//     if ui_default.UiThemed(ctx, WarningTheme) { ... }
//
// What is declared inside has the theme around it with these changes: its colors, its shapes and its measures, also a popup that is opened there. Sections may be in each other. A theme is made
// once a frame for each place in another section it is used in, so a dark theme that becomes a light one is followed.
// Limits: a section keeps the scale (`Theme.scale`) and the size of titles (`Theme.title_size`) of the program, the whole ui has one; THEME_SECTIONS different ones in a frame, what comes after that has the theme around it; the width of the scroll bars is the one of the program.

import ui ".."

THEME_SECTIONS :: #config(UI_THEME_SECTIONS, 16)

// What changes a theme. A program calls its first one with the theme of its painter and the measures of its style, for everything.
ThemeProc :: #type proc(theme: ^Theme, metrics: ^ui.Metrics)

ThemeSection :: struct {
    key: rawptr,            // what it was made from
    parent: u8,             // the section around it: its number + 1, 0 for none
    theme: Theme,
    metrics: ui.Metrics,
}

@(deferred_in = UiThemedEnd)
UiThemed :: proc(ctx: ^ui.Context, change: ThemeProc) -> bool {
    ThemeSectionBegin(ctx, rawptr(change), proc(data: rawptr, theme: ^Theme, metrics: ^ui.Metrics) { (cast(ThemeProc)data)(theme, metrics) }, rawptr(change))
    return true
}

UiThemedEnd :: proc(ctx: ^ui.Context, change: ThemeProc) { ThemeSectionEnd(ctx) }

// The same with a whole theme that the program has made (a page in sepia, a preview of another theme). It lives until UiRender.
@(deferred_in = UiThemedAsEnd)
UiThemedAs :: proc(ctx: ^ui.Context, theme: ^Theme) -> bool {
    ThemeSectionBegin(ctx, theme, proc(data: rawptr, theme: ^Theme, metrics: ^ui.Metrics) { theme^ = (cast(^Theme)data)^ }, theme)
    return true
}

UiThemedAsEnd :: proc(ctx: ^ui.Context, theme: ^Theme) { ThemeSectionEnd(ctx) }

// The same for a theme that is not a proc of the program (the ui editor reads it from the source): `key` tells the themes of a frame apart, `change` gets `data`
ThemeSectionBegin :: proc(ctx: ^ui.Context, key: rawptr, change: proc(data: rawptr, theme: ^Theme, metrics: ^ui.Metrics), data: rawptr) {
    painter: ^Painter = painterOf(ctx)
    outer: u8 = ctx.section
    if ctx.section_depth < len(painter.section_stack) { painter.section_stack[ctx.section_depth] = outer }
    ctx.section_depth += 1
    if ctx.section_depth > len(painter.section_stack) { return }
    if outer == 0 { painter.section_metrics = ctx.style.metrics }
    found: int = -1
    for &section, i in painter.sections[:ctx.section_count] {
        if section.key == key && section.parent == outer { found = i }
    }
    if found < 0 {
        if ctx.section_count >= THEME_SECTIONS { return }
        found = ctx.section_count
        ctx.section_count += 1
        section: ^ThemeSection = &painter.sections[found]
        section^ = {key = key, parent = outer, theme = painter.theme if outer == 0 else painter.sections[outer - 1].theme, metrics = ctx.style.metrics}
        scale, title_size: f32 = section.theme.scale, section.theme.title_size
        change(data, &section.theme, &section.metrics)
        section.theme.scale = scale         // the layout and the pointer of the frame have one scale: another one while a section is drawn would put it elsewhere
        section.theme.title_size = title_size       // a text is measured with the theme of the program
    }
    ctx.section = u8(found + 1)
    ctx.style.metrics = painter.sections[found].metrics
}

ThemeSectionEnd :: proc(ctx: ^ui.Context) {
    painter: ^Painter = painterOf(ctx)
    ctx.section_depth -= 1
    if ctx.section_depth >= len(painter.section_stack) || ctx.section == painter.section_stack[ctx.section_depth] { return }
    ctx.section = painter.section_stack[ctx.section_depth]
    ctx.style.metrics = painter.section_metrics if ctx.section == 0 else painter.sections[ctx.section - 1].metrics
}

// The theme and the measures an element was declared with (its `decl.draw.section`), until the next frame of the context
SectionTheme :: proc(ctx: ^ui.Context, section: u8) -> (^Theme, ^ui.Metrics) {
    painter: ^Painter = painterOf(ctx)
    if section == 0 || int(section) > ctx.section_count { return &painter.theme, &ctx.style.metrics }
    return &painter.sections[section - 1].theme, &painter.sections[section - 1].metrics
}

// Style.before_draw: the theme of the painter and the measures of the style are the ones of the section the command was declared in
@(private)
sectionBefore :: proc(ctx: ^ui.Context, info: ^ui.DrawInfo) {
    painter: ^Painter = painterOf(ctx)
    if info.section == painter.section_now { return }
    if painter.section_now == 0 { painter.section_theme, painter.section_metrics = painter.theme, ctx.style.metrics }
    painter.section_now = info.section
    if info.section == 0 {
        painter.theme, ctx.style.metrics = painter.section_theme, painter.section_metrics
    } else {
        painter.theme, ctx.style.metrics = painter.sections[info.section - 1].theme, painter.sections[info.section - 1].metrics
    }
}

@(private)
sectionLeave :: proc(ctx: ^ui.Context) {
    none: ui.DrawInfo
    sectionBefore(ctx, &none)
}
